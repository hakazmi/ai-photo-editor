"""Sign in with Apple server side: exchange the app's authorization code for a refresh token (stored in
app.apple_tokens), and revoke it when the account is deleted (Apple requires revocation on account deletion).
The client secret is a short-lived ES256 JWT signed with the .p8 key from SSM. Never logs tokens or the key."""
from __future__ import annotations

import json
import logging
import time
import urllib.error
import urllib.parse
import urllib.request
from typing import Callable

import jwt

from . import config, db
from .auth import User
from .errors import APIError, bad_request

log = logging.getLogger("lumo.apple")

APPLE_AUDIENCE = "https://appleid.apple.com"
TOKEN_URL = "https://appleid.apple.com/auth/token"
REVOKE_URL = "https://appleid.apple.com/auth/revoke"
SECRET_LIFETIME = 300   # seconds; Apple allows up to 6 months, we sign one per call

# (url, form fields) -> (HTTP status, parsed JSON or {}); replaced in tests (no real calls to Apple).
Poster = Callable[[str, dict], tuple[int, dict]]


class AppleError(Exception):
    """Apple answered with an error (or couldn't be reached). The message never holds tokens."""


def _post(url: str, fields: dict) -> tuple[int, dict]:
    """The real HTTPS call (only used when `HTTP` isn't replaced)."""
    data = urllib.parse.urlencode(fields).encode()
    req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/x-www-form-urlencoded"})
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            body = resp.read()
            return resp.status, (json.loads(body) if body else {})
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}
    except (urllib.error.URLError, TimeoutError) as e:
        raise AppleError(f"Apple unreachable: {type(e).__name__}") from None


# Swapped in tests: no real calls to Apple and no SSM key.
HTTP: Poster = _post


def _secret() -> str:
    return client_secret()


def client_secret(now: float | None = None, key: str | None = None) -> str:
    """ES256 JWT: iss = Team ID, iat/exp (short), aud = https://appleid.apple.com, sub = client id; kid = Key ID."""
    now = int(time.time() if now is None else now)
    claims = {"iss": config.APPLE_TEAM_ID, "iat": now, "exp": now + SECRET_LIFETIME, "aud": APPLE_AUDIENCE,
              "sub": config.APPLE_CLIENT_ID}
    private_key = key if key is not None else config.secret("apple_siwa_private_key")
    return jwt.encode(claims, private_key, algorithm="ES256", headers={"kid": config.APPLE_KEY_ID})


def exchange_code(code: str, post: Poster | None = None, secret: Callable[[], str] | None = None) -> str:
    """authorization_code → refresh_token (Apple's /auth/token)."""
    post, secret = post or HTTP, secret or _secret
    status, body = post(TOKEN_URL, {"client_id": config.APPLE_CLIENT_ID, "client_secret": secret(),
                                    "code": code, "grant_type": "authorization_code"})
    token = body.get("refresh_token") if status == 200 else None
    if not token:
        raise AppleError(f"token exchange failed: HTTP {status} {body.get('error', '')}".strip())
    return token


def revoke(refresh_token: str, post: Poster | None = None, secret: Callable[[], str] | None = None) -> None:
    post, secret = post or HTTP, secret or _secret
    status, body = post(REVOKE_URL, {"client_id": config.APPLE_CLIENT_ID, "client_secret": secret(),
                                     "token": refresh_token, "token_type_hint": "refresh_token"})
    if status != 200:
        raise AppleError(f"revoke failed: HTTP {status} {body.get('error', '')}".strip())


def store_code(user: User, code: str, post: Poster | None = None, secret: Callable[[], str] | None = None) -> dict:
    """`POST /v1/account/apple`: keeps the refresh token for revocation. Signed-in (Apple) users only."""
    if user.is_guest:
        raise APIError(403, "guest_no_apple", "Sign in with Apple first")
    if not code or len(code) > 2048:
        raise bad_request("authorization_code is required")
    try:
        token = exchange_code(code, post, secret)
    except AppleError as e:
        log.warning("apple code exchange: %s", e)
        raise APIError(502, "apple_exchange_failed", "Couldn't confirm the Apple sign-in. Try again.")
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("insert into app.apple_tokens (user_id, refresh_token) values (%s, %s) "
                    "on conflict (user_id) do update set refresh_token = excluded.refresh_token, updated_at = now()",
                    (user.id, token))
    return {"stored": True}


def revoke_for_user(cur, user_id: str, post: Poster | None = None, secret: Callable[[], str] | None = None) -> bool:
    """Account deletion: revokes the user's Apple token, if any. Apple failing is logged, never blocks deletion."""
    cur.execute("select refresh_token from app.apple_tokens where user_id = %s", (user_id,))
    row = cur.fetchone()
    if not row:
        return False
    try:
        revoke(row["refresh_token"], post, secret)
        return True
    except Exception as e:   # noqa: BLE001 - deletion must go on
        log.warning("apple revoke on account deletion failed: %s", e if isinstance(e, AppleError) else type(e).__name__)
        return False
