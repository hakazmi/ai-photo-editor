"""HTTP API (/v1, JSON; errors as {"error": {"code", "message"}}). `GET /v1/looks` lists ids, kinds, genders and cost
only: no endpoint returns prompts, model ids or reference images."""
from __future__ import annotations

import json
import logging
import time
import uuid
from datetime import timedelta
from typing import Literal

from fastapi import Depends, FastAPI, Header, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
from starlette.exceptions import HTTPException as StarletteHTTPException

from . import account, apple, auth, catalog, config, credits, db, jobs, library, revenuecat
from .errors import APIError
from .storage import storage

log = logging.getLogger("lumo.api")
app = FastAPI(title="Lumo", docs_url=None, redoc_url=None, openapi_url=None)


def error(status: int, code: str, message: str) -> JSONResponse:
    return JSONResponse(status_code=status, content={"error": {"code": code, "message": message}})


@app.exception_handler(APIError)
async def _api_error(_: Request, e: APIError):
    return error(e.status, e.code, e.message)


@app.exception_handler(RequestValidationError)
async def _validation(_: Request, e: RequestValidationError):
    fields = ", ".join(".".join(str(p) for p in err["loc"][1:]) for err in e.errors()) or "body"
    return error(400, "bad_request", f"Invalid request: {fields}")


@app.exception_handler(StarletteHTTPException)
async def _http(_: Request, e: StarletteHTTPException):
    return error(e.status_code, "not_found" if e.status_code == 404 else "http_error", str(e.detail))


@app.exception_handler(Exception)
async def _unexpected(_: Request, e: Exception):
    log.error("unhandled %s", type(e).__name__)   # type only: messages can carry data
    return error(500, "internal", "Something went wrong")


_last_seen: dict[str, float] = {}   # per warm container: user id → when last_seen_at was last written


def current_user(authorization: str | None = Header(default=None)) -> auth.User:
    user = auth.user_from_header(authorization)
    touch_last_seen(user.id)
    return user


def touch_last_seen(user_id: str) -> None:
    """Activity for the daily cleanup: profiles.last_seen_at, written at most once an hour per user (the check is
    in SQL too, so many containers still write rarely). Best effort: never fails the request."""
    now = time.time()
    if now - _last_seen.get(user_id, 0) < config.LAST_SEEN_INTERVAL_SECONDS:
        return
    _last_seen[user_id] = now
    try:
        with db.conn().cursor() as cur:
            cur.execute("update app.profiles set last_seen_at = now() where user_id = %s "
                        "and last_seen_at < now() - make_interval(secs => %s)",
                        (user_id, config.LAST_SEEN_INTERVAL_SECONDS))
    except Exception:
        log.warning("last_seen update failed")


# ── Core ──────────────────────────────────────────────────────────────────────────────────────────────────────

@app.get("/v1/health")
def health():
    return {"ok": True}


@app.get("/v1/looks")
def looks_list():
    """Public: which looks exist, for which genders, at what cost (from catalog/index.json). The app hides or
    disables a gender a look doesn't support."""
    return {"looks": [{"id": l.id, "kind": l.kind, "genders": list(l.genders), "cost": l.cost}
                      for l in catalog.index().values()]}


@app.get("/v1/me")
def me(user: auth.User = Depends(current_user)):
    with db.conn().transaction(), db.conn().cursor() as cur:
        p = credits.lock_profile(cur, user.id)
    return {"user_id": user.id, "is_guest": user.is_guest, "tier": p["tier"],
            "tier_expires_at": p["tier_expires_at"].isoformat() if p["tier_expires_at"] else None,
            "daily_credits": p["daily_credits"], "purchased_credits": p["purchased_credits"],
            "total_credits": p["daily_credits"] + p["purchased_credits"],
            "starter_pack_eligible": not p["starter_pack_used"],
            "ai_consent_version": p["ai_consent_version"],
            "ai_consent_at": p["ai_consent_at"].isoformat() if p["ai_consent_at"] else None,
            # Payments (RevenueCat): the same plan under its new names, plus renewal and the Starter offer.
            "plan": p["tier"],
            "expires_at": p["tier_expires_at"].isoformat() if p["tier_expires_at"] else None,
            "will_renew": bool(p["plan_will_renew"]) if p["tier"] != "none" else False,
            "total": p["daily_credits"] + p["purchased_credits"],
            "starter_available": not p["starter_pack_used"]}


class ConsentIn(BaseModel):
    version: int = Field(ge=1, le=1000)


@app.put("/v1/me/consent")
def give_consent(body: ConsentIn, user: auth.User = Depends(current_user)):
    """The app's AI consent screen (Apple 5.1.2(i)): when and which text version the user agreed to."""
    with db.conn().transaction(), db.conn().cursor() as cur:
        credits.lock_profile(cur, user.id)
        cur.execute("update app.profiles set ai_consent_at = now(), ai_consent_version = %s, updated_at = now() "
                    "where user_id = %s", (body.version, user.id))
    return me(user)


@app.delete("/v1/me/consent")
def withdraw_consent(user: auth.User = Depends(current_user)):
    with db.conn().transaction(), db.conn().cursor() as cur:
        credits.lock_profile(cur, user.id)
        cur.execute("update app.profiles set ai_consent_at = null, ai_consent_version = null, updated_at = now() "
                    "where user_id = %s", (user.id,))
    return me(user)


class UploadIn(BaseModel):
    content_length: int | None = Field(default=None, gt=0, le=config.MAX_UPLOAD_BYTES)


@app.post("/v1/uploads")
def uploads(body: UploadIn | None = None, user: auth.User = Depends(current_user)):
    key = f"{jobs.input_prefix(user.id)}{uuid.uuid4()}.jpg"
    length = body.content_length if body else None
    url = storage().presign_put(key, "image/jpeg", config.UPLOAD_URL_SECONDS, length)
    headers = {"Content-Type": "image/jpeg"}
    if length:
        headers["Content-Length"] = str(length)
    return {"upload_url": url, "method": "PUT", "headers": headers, "key": key,
            "expires_in": config.UPLOAD_URL_SECONDS, "max_bytes": config.MAX_UPLOAD_BYTES}


class JobIn(BaseModel):
    look_id: str = Field(min_length=1, max_length=64)
    input_key: str = Field(min_length=1, max_length=256)
    idempotency_key: str = Field(min_length=1, max_length=128)
    gender: Literal["women", "men"] = "women"
    test_outcome: Literal["fail", "blocked", "retry"] | None = None   # TEST_MODE only (staging hook)


@app.post("/v1/jobs")
def create_job(body: JobIn, user: auth.User = Depends(current_user)):
    job, created = jobs.create(user, body.look_id, body.input_key, body.idempotency_key, body.gender,
                               body.test_outcome)
    return JSONResponse(status_code=201 if created else 200,
                        content={"job_id": str(job["id"]), "status": job["status"], "created": created})


# Declared before /v1/jobs/{job_id} so "undelivered" isn't read as a job id.
@app.get("/v1/jobs/undelivered")
def undelivered_jobs(user: auth.User = Depends(current_user)):
    return {"jobs": jobs.undelivered(user)}


@app.get("/v1/jobs/{job_id}")
def get_job(job_id: str, user: auth.User = Depends(current_user)):
    return jobs.view(user, jobs.get(user, job_id))


@app.delete("/v1/jobs/{job_id}/result")
def delete_job_result(job_id: str, user: auth.User = Depends(current_user)):
    return jobs.delete_result(user, job_id)


@app.delete("/v1/results")
def delete_results(include_active: bool = False, user: auth.User = Depends(current_user)):
    return jobs.delete_results(user, include_active)


# ── Cloud history (signed-in only; 404 feature_disabled while CLOUD_LIBRARY_ENABLED is false) ────────────────────────────────────────────────────────────────────────────

@app.get("/v1/creations")
def list_creations(cursor: str | None = None, limit: int = 20, user: auth.User = Depends(current_user)):
    return library.list_creations(user, cursor, limit)


@app.delete("/v1/creations/{creation_id}")
def delete_creation(creation_id: str, user: auth.User = Depends(current_user)):
    library.delete_creation(user, creation_id)
    return {"deleted": True}


class ImportIn(BaseModel):
    upload_key: str = Field(min_length=1, max_length=256)
    look_id: str = Field(min_length=1, max_length=64)
    created_at: str | None = None
    client_id: str = Field(min_length=1, max_length=128)


@app.post("/v1/creations/import")
def import_creation(body: ImportIn, user: auth.User = Depends(current_user)):
    creation, created = library.import_creation(user, body.upload_key, body.look_id, body.created_at, body.client_id)
    return JSONResponse(status_code=201 if created else 200, content={"creation": creation, "created": created})


class AppleCodeIn(BaseModel):
    authorization_code: str = Field(min_length=1, max_length=2048)


@app.post("/v1/account/apple")
def account_apple(body: AppleCodeIn, user: auth.User = Depends(current_user)):
    return apple.store_code(user, body.authorization_code)


@app.post("/v1/account/linked")
def account_linked(user: auth.User = Depends(current_user)):
    return {"promoted": library.promote_recent(user)}


# ── Account ───────────────────────────────────────────────────────────────────────────────────────────────────

class MergeIn(BaseModel):
    guest_token: str = Field(min_length=10)


@app.post("/v1/account/merge")
def account_merge(body: MergeIn, user: auth.User = Depends(current_user)):
    return account.merge(user, body.guest_token)


@app.delete("/v1/account")
def account_delete(user: auth.User = Depends(current_user)):
    return account.delete(user)


# ── RevenueCat webhook (no user auth: the shared Authorization value from SSM) ──────────────────────────────────

@app.post("/v1/webhooks/revenuecat")
async def revenuecat_webhook(request: Request, authorization: str | None = Header(default=None)):
    try:
        revenuecat.check_auth(authorization)
    except revenuecat.Unauthorized:
        return error(401, "unauthorized", "Unauthorized")
    try:
        payload = json.loads(await request.body())
    except ValueError:
        return error(400, "bad_request", "Invalid JSON")
    return {"ok": True, "result": revenuecat.handle(db.conn(), payload)}


# ── App events (counts only) ─────────────────────────────────────────────────────────────────────────────────

class SessionReplacedIn(BaseModel):
    reason: Literal["invalid_session", "dismissed_prompt", "apple_after_expiry"]


@app.post("/v1/events/session-replaced")
def session_replaced(body: SessionReplacedIn, user: auth.User = Depends(current_user)):
    """The app replaced its Supabase session (the old one was permanently invalid). Logged as a count with the reason;
    no user id, nothing stored. CloudWatch Logs Insights: `filter event = "session_replaced" | stats count() by reason`."""
    log.info(json.dumps({"event": "session_replaced", "reason": body.reason, "guest": user.is_guest}))
    return {"ok": True}


class DownloadFailedIn(BaseModel):
    status: int | None = Field(default=None, ge=100, le=599)
    error: str = Field(min_length=1, max_length=40, pattern=r"^[a-z]+(:-?[0-9]{1,6})?$")


@app.post("/v1/events/download-failed")
def download_failed(body: DownloadFailedIn, user: auth.User = Depends(current_user)):
    """The app couldn't download a result (one attempt). Logged as a count: the HTTP status and an error type only
    (e.g. "http" 403, "network:-1009", "undecodable"); no URLs, job or user ids, nothing stored.
    Logs Insights: `filter event = "download_failed" | stats count() by error, status`."""
    log.info(json.dumps({"event": "download_failed", "status": body.status, "error": body.error}))
    return {"ok": True}


# ── Dev endpoints (TEST_MODE only; the caller's own profile) ──────────────────────────────────────────────────

def test_mode_only():
    """Dev endpoints don't exist without TEST_MODE (prod): 404 before auth, so even an unauthenticated call can't
    tell them apart from an unknown path."""
    if not config.TEST_MODE:
        raise APIError(404, "not_found", "Not Found")


def require_dev_user(user: auth.User = Depends(current_user)):
    """TEST_MODE on: only callers on the allowlist (SSM `dev_user_ids`). Everyone else: 404."""
    if not config.TEST_MODE or user.id not in config.dev_user_ids():
        raise APIError(404, "not_found", "Not Found")


DEV_ONLY = [Depends(test_mode_only), Depends(require_dev_user)]


class DevCreditsIn(BaseModel):
    purchased: int | None = Field(default=None, ge=0, le=100000)
    daily: int | None = Field(default=None, ge=0, le=1000)
    # The app's mock Starter pack purchase marks the one-time offer as used (until real payments).
    starter_pack_used: bool | None = None


@app.post("/v1/dev/credits", dependencies=DEV_ONLY)
def dev_credits(body: DevCreditsIn, user: auth.User = Depends(current_user)):
    with db.conn().transaction(), db.conn().cursor() as cur:
        p = credits.lock_profile(cur, user.id)
        purchased = p["purchased_credits"] if body.purchased is None else body.purchased
        daily = p["daily_credits"] if body.daily is None else body.daily
        starter = p["starter_pack_used"] if body.starter_pack_used is None else body.starter_pack_used
        cur.execute("update app.profiles set purchased_credits = %s, daily_credits = %s, starter_pack_used = %s, "
                    "updated_at = now() where user_id = %s", (purchased, daily, starter, user.id))
        credits.ledger(cur, user.id, daily - p["daily_credits"], purchased - p["purchased_credits"], "dev_set",
                       f"dev:{uuid.uuid4()}")
    return me(user)


@app.get("/v1/dev/jobs/{job_id}/request-shape", dependencies=DEV_ONLY)
def dev_request_shape(job_id: str, user: auth.User = Depends(current_user)):
    """TestMode: what the worker sent the provider for the caller's job (model id, prompt length + hash, images,
    aspect ratio; never prompt text or image bytes) and the token usage."""
    job = jobs.get(user, job_id)
    return {"job_id": str(job["id"]), "request_shape": job.get("request_shape"),
            "usage": {"input_tokens": job.get("input_tokens"), "output_tokens": job.get("output_tokens"),
                      "thinking_tokens": job.get("thinking_tokens"),
                      "est_cost_usd": float(job["est_cost_usd"]) if job.get("est_cost_usd") is not None else None}}


class DevTierIn(BaseModel):
    tier: Literal["none", "plus", "gold"]
    days: int | None = Field(default=None, ge=1, le=3650)


@app.post("/v1/dev/tier", dependencies=DEV_ONLY)
def dev_tier(body: DevTierIn, user: auth.User = Depends(current_user)):
    now = credits.utc_now()
    with db.conn().transaction(), db.conn().cursor() as cur:
        p = credits.lock_profile(cur, user.id, now)
        expires = now + timedelta(days=body.days or 30) if body.tier != "none" else None
        before = credits.Balance(p["tier"], p["tier_expires_at"], p["daily_credits"], p["daily_reset_on"],
                                 p["purchased_credits"])
        after = credits.with_tier(before, body.tier, expires, now)
        credits.save_balance(cur, user.id, after)
        credits.ledger(cur, user.id, after.daily_credits - before.daily_credits, 0, f"dev_tier:{body.tier}",
                       f"dev:{uuid.uuid4()}")
    return me(user)
