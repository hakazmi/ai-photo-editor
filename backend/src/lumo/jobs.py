"""Jobs: create (consent + spend + enqueue, idempotent), read (3-day expiry), undelivered results, fail + refund,
server-side result deletion. The input photo is deleted as soon as a job ends (done, failed, deleted)."""
from __future__ import annotations

import logging
import uuid

from . import catalog, config, credits, db
from .auth import User
from .errors import APIError, bad_request, not_found
from .queue import queue
from .storage import storage

log = logging.getLogger("lumo.jobs")
TEST_OUTCOMES = {"fail", "blocked", "retry"}
ACTIVE = ("queued", "processing")
FINISHED = ("done", "failed", "expired", "deleted")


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
    look = catalog.info(look_id)
    if look is None:
        raise APIError(404, "unknown_look", "This look doesn't exist")
    if gender not in look.genders:
        raise APIError(400, "gender_unavailable", "This look isn't available for that gender")
    check_upload(user, input_key)
    with c.transaction(), c.cursor() as cur:
        profile = credits.lock_profile(cur, user.id)
        cur.execute("select * from app.jobs where user_id = %s and idempotency_key = %s", (user.id, idempotency_key))
        again = cur.fetchone()
        if again:   # a concurrent request with the same key won the lock
            return again, False
        if profile["ai_consent_at"] is None:   # the app asks first (Apple 5.1.2(i)); the server enforces it
            raise APIError(403, "consent_required", "Agree to how your photo is processed first")
        if config.IMAGE_PROVIDER_MODE == "gemini" and config.GLOBAL_DAILY_JOB_CAP > 0:
            # One lock for every real job creation, so concurrent requests can't overshoot the cap.
            cur.execute("select pg_advisory_xact_lock(7311)")
            cur.execute("select count(*) as n from app.jobs where provider = 'gemini' "
                        "and created_at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc'")
            if cur.fetchone()["n"] >= config.GLOBAL_DAILY_JOB_CAP:
                raise APIError(503, "daily_capacity_reached", "We've reached today's limit. Try again tomorrow.")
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
    """The job for the app. A done job whose result object is gone (3-day lifecycle) becomes `expired` here
    (no refund: the result was made)."""
    out = {"job_id": str(job["id"]), "status": job["status"], "look_id": job["look_id"],
           "error_code": job["error_code"], "cost": job["cost"], "refunded": job["refunded"],
           "created_at": _iso(job["created_at"]), "finished_at": _iso(job["finished_at"])}
    if job["status"] == "done" and job["result_key"]:
        key = job["result_key"]
        if config.CLOUD_LIBRARY_ENABLED and not user.is_guest:
            with db.conn().cursor() as cur:
                cur.execute("select image_key from app.creations where job_id = %s and user_id = %s "
                            "and deleted_at is null", (job["id"], user.id))
                row = cur.fetchone()
            if row:
                key = row["image_key"]
        if storage().size(key) is None:
            mark_expired(str(job["id"]))
            out.update(status="expired", error_code="expired")
            return out
        out["result_url"] = storage().presign_get(key, config.RESULT_URL_SECONDS)
        out["result_expires_in"] = config.RESULT_URL_SECONDS
    return out


def mark_expired(job_id: str) -> None:
    with db.conn().cursor() as cur:
        cur.execute("update app.jobs set status = 'expired', error_code = 'expired', updated_at = now() "
                    "where id = %s and status = 'done'", (job_id,))


def undelivered(user: User, limit: int = 50) -> list[dict]:
    """`GET /v1/jobs/undelivered`: this user's done jobs from the last 3 days whose result still exists, newest
    first. The app downloads the ones it doesn't have (matched by job id). Nothing is deleted on download."""
    with db.conn().cursor() as cur:
        cur.execute("select * from app.jobs where user_id = %s and status = 'done' and result_key is not null "
                    "and finished_at > now() - make_interval(days => %s) order by finished_at desc limit %s",
                    (user.id, config.RESULT_RETENTION_DAYS, limit))
        rows = cur.fetchall()
    views = [view(user, row) for row in rows]
    return [v for v in views if v["status"] == "done"]


def delete_input(key: str | None) -> None:
    """Best effort: the input photo goes as soon as the job ends (the 3-day lifecycle rule is the backup)."""
    if not key:
        return
    try:
        storage().delete(key)
    except Exception:
        log.warning("input delete failed (lifecycle rule will remove it)")


def delete_results(user: User, include_active: bool = False) -> dict:
    """`DELETE /v1/results` (Delete my data / Clear all): removes the user's result objects and inputs, and marks
    finished jobs `deleted` so `/v1/jobs/undelivered` no longer returns them. Running jobs are left alone (their
    inputs too) unless `include_active` (Delete my data): then they're stopped, marked `deleted` and refunded."""
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("update app.jobs set status = 'deleted', updated_at = now() where user_id = %s and status = 'done'",
                    (user.id,))
        marked = cur.rowcount
        cur.execute("select * from app.jobs where user_id = %s and status in ('queued', 'processing') for update",
                    (user.id,))
        active = cur.fetchall()
        if include_active:
            for job in active:
                cur.execute("update app.jobs set status = 'deleted', error_code = 'deleted', finished_at = now(), "
                            "updated_at = now() where id = %s", (job["id"],))
                credits.refund_job(cur, job)
            marked += len(active)
            keep: set[str] = set()
        else:
            keep = {job["input_key"] for job in active}
    removed = storage().delete_prefix(f"results/{user.id}/")
    for key in storage().keys(input_prefix(user.id)):
        if key not in keep:
            storage().delete(key)
            removed += 1
    return {"deleted": True, "jobs_marked": marked, "objects_removed": removed}


def delete_result(user: User, job_id: str) -> dict:
    """`DELETE /v1/jobs/{id}/result` (one creation deleted on the phone): its result object goes if it still
    exists; a done job becomes `deleted`. Running jobs are refused (409)."""
    job = get(user, job_id)
    if job["status"] in ACTIVE:
        raise APIError(409, "job_running", "This look is still being made")
    if job["result_key"]:
        storage().delete(job["result_key"])
    delete_input(job["input_key"])
    with db.conn().cursor() as cur:
        cur.execute("update app.jobs set status = 'deleted', updated_at = now() where id = %s and status = 'done'",
                    (job_id,))
    return {"deleted": True}


def fail_and_refund(job_id: str, error_code: str) -> bool:
    """Marks the job failed (unless it already ended another way) and refunds it once; deletes the input photo.
    True when this call failed it."""
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("select * from app.jobs where id = %s for update", (job_id,))
        job = cur.fetchone()
        if not job:
            return False
        if job["status"] in ("done", "expired", "deleted"):
            changed = False
        else:
            changed = job["status"] != "failed"
            if changed:
                cur.execute("update app.jobs set status = 'failed', error_code = %s, finished_at = now(), "
                            "updated_at = now() where id = %s", (error_code, job_id))
            credits.refund_job(cur, job)
    delete_input(job["input_key"])
    return changed


def _by_idempotency(c, user_id: str, key: str) -> dict | None:
    with c.cursor() as cur:
        cur.execute("select * from app.jobs where user_id = %s and idempotency_key = %s", (user_id, key))
        return cur.fetchone()


def _iso(value):
    return value.isoformat() if value is not None else None
