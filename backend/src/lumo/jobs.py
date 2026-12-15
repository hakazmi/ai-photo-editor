"""Jobs: create (spend + enqueue, idempotent), read, complete, fail + refund."""
from __future__ import annotations

import logging
import uuid

from . import config, credits, db, looks
from .auth import User
from .errors import APIError, bad_request, not_found
from .queue import queue
from .storage import storage

log = logging.getLogger("lumo.jobs")
TEST_OUTCOMES = {"fail", "blocked", "retry"}


def input_prefix(user_id: str) -> str:
    return f"inputs/{user_id}/"


def check_upload(user: User, key: str) -> int:
    """The object exists, is this user's and is ≤ 8 MB. Returns its size."""
    if not isinstance(key, str) or not key.startswith(input_prefix(user.id)) or ".." in key:
        raise not_found("Upload not found")
    size = storage().size(key)
    if size is None:
        raise not_found("Upload not found")
    if size > config.MAX_UPLOAD_BYTES:
        storage().delete(key)
        raise APIError(413, "upload_too_large", "The photo is larger than 8 MB")
    return size


def create(user: User, look_id: str, input_key: str, idempotency_key: str, gender: str = "women",
           test_outcome: str | None = None) -> tuple[dict, bool]:
    """Returns (job, created). A repeated idempotency key returns the same job with no extra charge."""
    if not idempotency_key or len(idempotency_key) > 128:
        raise bad_request("idempotency_key is required (≤ 128 characters)")
    if gender not in ("women", "men"):
        raise bad_request("gender must be women or men")
    if test_outcome is not None and (not config.TEST_MODE or test_outcome not in TEST_OUTCOMES):
        raise bad_request("test_outcome is not allowed")
    c = db.conn()
    existing = _by_idempotency(c, user.id, idempotency_key)
    if existing:
        return existing, False
    look = looks.get(look_id)
    if look is None:
        raise not_found("Look not found")
    check_upload(user, input_key)
    with c.transaction(), c.cursor() as cur:
        profile = credits.lock_profile(cur, user.id)
        cur.execute("select * from app.jobs where user_id = %s and idempotency_key = %s", (user.id, idempotency_key))
        again = cur.fetchone()
        if again:   # a concurrent request with the same key won the lock
            return again, False
        if config.MAX_ACTIVE_JOBS_PER_USER > 0:
            cur.execute("select count(*) as n from app.jobs where user_id = %s and status in ('queued', 'processing')",
                        (user.id,))
            if cur.fetchone()["n"] >= config.MAX_ACTIVE_JOBS_PER_USER:
                raise APIError(429, "too_many_active_jobs", "Wait for your current creations to finish")
        split = credits.split_spend(profile["daily_credits"], profile["purchased_credits"], look.cost)
        if split is None:
            raise APIError(402, "insufficient_credits", "Not enough credits")
        from_daily, from_purchased = split
        job_id = str(uuid.uuid4())
        cur.execute(
            "insert into app.jobs (id, user_id, look_id, gender, cost, spent_daily, spent_purchased, input_key, "
            "idempotency_key, provider) values (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s) returning *",
            (job_id, user.id, look.id, gender, look.cost, from_daily, from_purchased, input_key, idempotency_key,
             config.IMAGE_PROVIDER_MODE))
        job = cur.fetchone()
        cur.execute(
            "update app.profiles set daily_credits = daily_credits - %s, purchased_credits = purchased_credits - %s, "
            "updated_at = now() where user_id = %s", (from_daily, from_purchased, user.id))
        credits.ledger(cur, user.id, -from_daily, -from_purchased, "spend", f"spend:{job_id}")
    message = {"job_id": job_id}
    if test_outcome:
        message["test_outcome"] = test_outcome
    try:
        queue().send(message)
    except Exception:
        log.exception("enqueue failed job=%s", job_id)
        fail_and_refund(job_id, "queue_error")
        raise APIError(503, "unavailable", "Couldn't start the job. Your credits were refunded.")
    return job, True


def get(user: User, job_id: str) -> dict:
    """The caller's job (404 for anyone else's, or a malformed id)."""
    try:
        uuid.UUID(job_id)
    except ValueError:
        raise not_found("Job not found")
    with db.conn().cursor() as cur:
        cur.execute("select * from app.jobs where id = %s and user_id = %s", (job_id, user.id))
        job = cur.fetchone()
    if not job:
        raise not_found("Job not found")
    return job


def view(user: User, job: dict) -> dict:
    out = {"job_id": str(job["id"]), "status": job["status"], "look_id": job["look_id"],
           "error_code": job["error_code"], "cost": job["cost"], "refunded": job["refunded"],
           "created_at": _iso(job["created_at"]), "finished_at": _iso(job["finished_at"])}
    if job["status"] == "done" and job["result_key"]:
        key = job["result_key"]
        if not user.is_guest:
            with db.conn().cursor() as cur:
                cur.execute("select image_key from app.creations where job_id = %s and user_id = %s "
                            "and deleted_at is null", (job["id"], user.id))
                row = cur.fetchone()
            if row:
                key = row["image_key"]
        out["result_url"] = storage().presign_get(key, config.RESULT_URL_SECONDS)
        out["result_expires_in"] = config.RESULT_URL_SECONDS
    return out


def fail_and_refund(job_id: str, error_code: str) -> bool:
    """Marks the job failed (unless it is already done) and refunds it once. True when this call failed it."""
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("select * from app.jobs where id = %s for update", (job_id,))
        job = cur.fetchone()
        if not job or job["status"] == "done":
            return False
        changed = job["status"] != "failed"
        if changed:
            cur.execute("update app.jobs set status = 'failed', error_code = %s, finished_at = now(), "
                        "updated_at = now() where id = %s", (error_code, job_id))
        credits.refund_job(cur, job)
        return changed


def _by_idempotency(c, user_id: str, key: str) -> dict | None:
    with c.cursor() as cur:
        cur.execute("select * from app.jobs where user_id = %s and idempotency_key = %s", (user_id, key))
        return cur.fetchone()


def _iso(value):
    return value.isoformat() if value is not None else None
