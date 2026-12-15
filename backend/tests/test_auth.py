"""JWT verification: good, expired, wrong audience, wrong issuer, bad signature, guest vs signed-in."""
import time

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import ec

from lumo import auth
from lumo.errors import APIError

KEY = ec.generate_private_key(ec.SECP256R1())
OTHER = ec.generate_private_key(ec.SECP256R1())
ISS = "https://testref.supabase.co/auth/v1"


def token(key=KEY, **overrides):
    claims = {"sub": "11111111-1111-1111-1111-111111111111", "aud": "authenticated", "iss": ISS,
              "exp": int(time.time()) + 600, "iat": int(time.time()), "role": "authenticated", "is_anonymous": True}
    claims.update(overrides)
    return jwt.encode(claims, key, algorithm="ES256", headers={"kid": "test"})


def resolver(_token):
    return KEY.public_key(), ["ES256", "RS256"]


def test_good_guest_token():
    user = auth.verify(token(), key_resolver=resolver)
    assert user.id == "11111111-1111-1111-1111-111111111111" and user.is_guest


def test_signed_in_token_is_not_guest():
    assert auth.verify(token(is_anonymous=False), key_resolver=resolver).is_guest is False


def test_missing_is_anonymous_means_signed_in():
    t = token()
    claims = jwt.decode(t, options={"verify_signature": False})
    claims.pop("is_anonymous")
    assert auth.verify(jwt.encode(claims, KEY, algorithm="ES256"), key_resolver=resolver).is_guest is False


@pytest.mark.parametrize("overrides, code", [
    ({"exp": int(time.time()) - 60}, "token_expired"),
    ({"aud": "anon"}, "unauthorized"),
    ({"iss": "https://other.supabase.co/auth/v1"}, "unauthorized"),
])
def test_rejected_claims(overrides, code):
    with pytest.raises(APIError) as e:
        auth.verify(token(**overrides), key_resolver=resolver)
    assert e.value.status == 401 and e.value.code == code


def test_bad_signature():
    with pytest.raises(APIError) as e:
        auth.verify(token(key=OTHER), key_resolver=resolver)
    assert e.value.code == "unauthorized"


def test_hs256_rejected_without_legacy_secret():
    t = jwt.encode({"sub": "x", "aud": "authenticated", "iss": ISS, "exp": int(time.time()) + 60}, "s" * 32,
                   algorithm="HS256")
    with pytest.raises(APIError):
        auth.verify(t)


def test_missing_header():
    with pytest.raises(APIError) as e:
        auth.user_from_header(None)
    assert e.value.status == 401
