"""Sign in with Apple server side: client secret JWT, code exchange, token storage, revoke on account deletion.
Apple's endpoints are faked (no real calls); the signing key is a throwaway P-256 key made here."""
import jwt
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from fastapi.testclient import TestClient

from helpers import make_user
from lumo import account, api, apple, auth, config, db
from lumo.errors import APIError


@pytest.fixture()
def p8(monkeypatch):
    """A throwaway .p8-style key (PKCS#8 PEM) and the Team/Key IDs."""
    key = ec.generate_private_key(ec.SECP256R1())
    pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                            serialization.NoEncryption()).decode()
    monkeypatch.setattr(config, "APPLE_TEAM_ID", "TEAM123456")
    monkeypatch.setattr(config, "APPLE_KEY_ID", "KEY1234567")
    monkeypatch.setattr(config, "APPLE_CLIENT_ID", "com.syarix.lumo")
    monkeypatch.setattr(apple, "_secret", lambda: apple.client_secret(key=pem))
    return key


class FakeApple:
    """Records calls to Apple's token / revoke endpoints and answers with canned responses."""

    def __init__(self, token_status=200, revoke_status=200):
        self.calls: list[tuple[str, dict]] = []
        self.token_status, self.revoke_status = token_status, revoke_status

    def __call__(self, url, fields):
        self.calls.append((url, fields))
        if url == apple.TOKEN_URL:
            if self.token_status != 200:
                return self.token_status, {"error": "invalid_grant"}
            return 200, {"access_token": "at", "refresh_token": f"rt-{fields['code']}", "id_token": "x"}
        if url == apple.REVOKE_URL:
            return self.revoke_status, ({} if self.revoke_status == 200 else {"error": "invalid_client"})
        raise AssertionError(f"unexpected URL {url}")


@pytest.fixture()
def fake_apple(monkeypatch):
    fake = FakeApple()
    monkeypatch.setattr(apple, "HTTP", fake)
    return fake


def stored_token(user_id):
    with db.conn().cursor() as cur:
        cur.execute("select refresh_token from app.apple_tokens where user_id = %s", (user_id,))
        row = cur.fetchone()
    return row and row["refresh_token"]


def test_client_secret_claims_and_header(p8):
    token = apple.client_secret(now=1_800_000_000, key=p8.private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode())
    header = jwt.get_unverified_header(token)
    assert header == {"alg": "ES256", "kid": "KEY1234567", "typ": "JWT"}
    claims = jwt.decode(token, p8.public_key(), algorithms=["ES256"], audience="https://appleid.apple.com",
                        options={"verify_exp": False, "verify_iat": False})
    assert claims["iss"] == "TEAM123456"
    assert claims["sub"] == "com.syarix.lumo"
    assert claims["aud"] == "https://appleid.apple.com"
    assert claims["iat"] == 1_800_000_000
    assert 0 < claims["exp"] - claims["iat"] <= 3600, "short expiry"


def test_exchange_sends_the_code_and_a_client_secret(p8, fake_apple):
    assert apple.exchange_code("c-1") == "rt-c-1"
    url, fields = fake_apple.calls[0]
    assert url == "https://appleid.apple.com/auth/token"
    assert fields["grant_type"] == "authorization_code" and fields["code"] == "c-1"
    assert fields["client_id"] == "com.syarix.lumo"
    assert jwt.decode(fields["client_secret"], p8.public_key(), algorithms=["ES256"],
                      audience="https://appleid.apple.com")["iss"] == "TEAM123456"


def test_store_code_keeps_the_refresh_token_and_replaces_it(env, p8, fake_apple):
    u = make_user(is_guest=False)
    assert apple.store_code(u, "first") == {"stored": True}
    assert stored_token(u.id) == "rt-first"
    apple.store_code(u, "second")
    assert stored_token(u.id) == "rt-second"


def test_store_code_guest_and_apple_failure(env, p8, monkeypatch):
    with pytest.raises(APIError) as e:
        apple.store_code(make_user(is_guest=True), "c")
    assert e.value.status == 403
    monkeypatch.setattr(apple, "HTTP", FakeApple(token_status=400))
    u = make_user(is_guest=False)
    with pytest.raises(APIError) as e:
        apple.store_code(u, "bad")
    assert e.value.code == "apple_exchange_failed"
    assert stored_token(u.id) is None


def test_delete_account_revokes_apple_token_first(env, p8, fake_apple):
    u = make_user(is_guest=False)
    apple.store_code(u, "c")
    result = account.delete(u)
    assert result["apple_revoked"] is True
    url, fields = fake_apple.calls[-1]
    assert url == "https://appleid.apple.com/auth/revoke"
    assert fields["token"] == "rt-c" and fields["token_type_hint"] == "refresh_token"
    assert stored_token(u.id) is None, "row gone with the user"


def test_delete_account_still_deletes_when_apple_fails(env, p8, monkeypatch):
    fake = FakeApple(revoke_status=500)
    monkeypatch.setattr(apple, "HTTP", fake)
    u = make_user(is_guest=False)
    apple.store_code(u, "c")
    assert account.delete(u) == {"deleted": True, "objects_removed": 0, "apple_revoked": False}
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from auth.users where id = %s", (u.id,))
        assert cur.fetchone()["n"] == 0


def test_delete_account_without_apple_token_makes_no_call(env, p8, fake_apple):
    u = make_user(is_guest=True)
    assert account.delete(u)["apple_revoked"] is False
    assert fake_apple.calls == []


def test_endpoint(env, p8, fake_apple, monkeypatch):
    signed_in, guest = make_user(is_guest=False), make_user(is_guest=True)
    users = {signed_in.id: signed_in, guest.id: guest}
    monkeypatch.setattr(auth, "verify", lambda token, **_: users[token])
    c = TestClient(api.app)

    def h(user):
        return {"Authorization": f"Bearer {user.id}"}

    r = c.post("/v1/account/apple", json={"authorization_code": "abc"}, headers=h(signed_in))
    assert r.status_code == 200 and r.json() == {"stored": True}
    assert stored_token(signed_in.id) == "rt-abc"
    assert "rt-abc" not in r.text, "the refresh token never leaves the server"
    r = c.post("/v1/account/apple", json={"authorization_code": "abc"}, headers=h(guest))
    assert r.status_code == 403 and r.json()["error"]["code"] == "guest_no_apple"
    r = c.post("/v1/account/apple", json={}, headers=h(signed_in))
    assert r.status_code in (400, 422)
