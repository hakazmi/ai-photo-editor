"""Supabase access-token verification (JWKS, cached; ES256/RS256). HS256 with the legacy JWT secret is supported
only when LEGACY_JWT_SECRET=true (the staging project uses ES256, so it is off)."""
from __future__ import annotations

import os
from dataclasses import dataclass

import jwt
from jwt import PyJWKClient

from . import config
from .errors import APIError

ASYMMETRIC = ["ES256", "RS256"]
CLOCK_SKEW_SECONDS = 30   # small clock differences between Supabase Auth and the verifier
_jwks: PyJWKClient | None = None


@dataclass(frozen=True)
class User:
    id: str
    is_guest: bool


def _jwks_client() -> PyJWKClient:
    global _jwks
    if _jwks is None:
        _jwks = PyJWKClient(f"{config.SUPABASE_URL}/auth/v1/.well-known/jwks.json", cache_keys=True, lifespan=3600)
    return _jwks


def _issuer() -> str:
    return f"{config.SUPABASE_URL}/auth/v1"


def verify(token: str, *, key_resolver=None) -> User:
    """Checks signature, exp, aud=authenticated and iss; returns the user (sub, is_anonymous).
    `key_resolver(token) -> (key, algorithms)` is for tests."""
    try:
        if key_resolver is not None:
            key, algorithms = key_resolver(token)
        else:
            header = jwt.get_unverified_header(token)
            if header.get("alg") == "HS256":
                if os.environ.get("LEGACY_JWT_SECRET", "false") != "true":
                    raise APIError(401, "unauthorized", "Invalid token")
                key, algorithms = config.secret("supabase_jwt_secret"), ["HS256"]
            else:
                key, algorithms = _jwks_client().get_signing_key_from_jwt(token).key, ASYMMETRIC
        claims = jwt.decode(token, key, algorithms=algorithms, audience="authenticated", issuer=_issuer(),
                            leeway=CLOCK_SKEW_SECONDS, options={"require": ["exp", "sub", "aud", "iss"]})
    except APIError:
        raise
    except jwt.ExpiredSignatureError:
        raise APIError(401, "token_expired", "Token expired")
    except Exception:
        raise APIError(401, "unauthorized", "Invalid token")
    return User(id=str(claims["sub"]), is_guest=bool(claims.get("is_anonymous", False)))


def user_from_header(authorization: str | None) -> User:
    if not authorization or not authorization.lower().startswith("bearer "):
        raise APIError(401, "unauthorized", "Missing bearer token")
    user = verify(authorization.split(" ", 1)[1].strip())
    # ── App Check hook (NOT enforced in the testing phase) ───────────────────────────────────────────────
    # When payments go live, verify the App Attest / App Check token from the request header here and
    # reject requests without a valid one. Until Haider gives the green signal for payments, do nothing.
    # ─────────────────────────────────────────────────────────────────────────────────────────────────────
    return user
