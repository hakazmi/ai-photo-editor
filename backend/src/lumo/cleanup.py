"""Daily cleanup (EventBridge, 03:00 UTC), separate from the 10-minute sweeper.

- Job records older than JOB_RETENTION_DAYS (90) are deleted; their credit_ledger rows stay (no foreign key).
- Guests (auth.users.is_anonymous) with no activity for GUEST_INACTIVE_DAYS (90) and signed-in users with none for
  USER_INACTIVE_DAYS (365) are deleted through the account-delete path (S3 objects, Apple token revocation, auth user
  → cascade). Activity = profiles.last_seen_at (last authenticated request, written at most once an hour).
- Never deletes anyone with purchased credits > 0 or an active tier, in any mode.
- CLEANUP_DRY_RUN (default true on staging): counts what would be deleted and deletes nothing.
Works in batches; logs counts only (never user ids)."""
from __future__ import annotations

import json
import logging

from . import account, config, db
from .auth import User

log = logging.getLogger("lumo.cleanup")
log.setLevel(logging.INFO)

BATCH = 100
MAX_BATCHES = 20   # ≤ 2000 per category per run; the next day continues

# Who may be deleted: no purchased credits, no active tier. Used for both guests and signed-in users.
PROTECTED = ("(p.purchased_credits > 0 or (p.tier <> 'none' and "
             "(p.tier_expires_at is null or p.tier_expires_at > now())))")
INACTIVE = ("from app.profiles p join auth.users u on u.id = p.user_id where u.is_anonymous = %s "
            "and p.last_seen_at < now() - make_interval(days => %s) and not " + PROTECTED)


def _count(sql: str, params: tuple) -> int:
    with db.conn().cursor() as cur:
        cur.execute(f"select count(*) as n {sql}", params)
        return cur.fetchone()["n"]


def old_jobs(dry_run: bool, days: int) -> int:
    where = "from app.jobs where created_at < now() - make_interval(days => %s) and status not in ('queued', 'processing')"
    if dry_run:
        return _count(where, (days,))
    deleted = 0
    for _ in range(MAX_BATCHES):
        with db.conn().cursor() as cur:
            cur.execute(f"delete from app.jobs where id in (select id {where} limit %s)", (days, BATCH))
            n = cur.rowcount
        deleted += n
        if n < BATCH:
            break
    return deleted


def inactive_users(dry_run: bool, guests: bool, days: int) -> tuple[int, int]:
    """(deleted or would delete, protected and kept)."""
    kept = _count(INACTIVE.replace("and not " + PROTECTED, "and " + PROTECTED), (guests, days))
    if dry_run:
        return _count(INACTIVE, (guests, days)), kept
    deleted = 0
    for _ in range(MAX_BATCHES):
        with db.conn().cursor() as cur:
            cur.execute(f"select p.user_id {INACTIVE} order by p.last_seen_at limit %s", (guests, days, BATCH))
            ids = [str(r["user_id"]) for r in cur.fetchall()]
        for user_id in ids:
            try:
                account.delete(User(id=user_id, is_guest=guests))
                deleted += 1
            except Exception as e:   # noqa: BLE001 - one bad account must not stop the run
                log.warning("cleanup: account delete failed (%s)", type(e).__name__)
        if len(ids) < BATCH:
            break
    return deleted, kept


def run(dry_run: bool | None = None) -> dict:
    dry = config.CLEANUP_DRY_RUN if dry_run is None else dry_run
    jobs_n = old_jobs(dry, config.JOB_RETENTION_DAYS)
    guests_n, guests_kept = inactive_users(dry, True, config.GUEST_INACTIVE_DAYS)
    users_n, users_kept = inactive_users(dry, False, config.USER_INACTIVE_DAYS)
    counts = {"event": "cleanup", "dry_run": dry, "jobs": jobs_n, "guests": guests_n, "users": users_n,
              "kept_paying_guests": guests_kept, "kept_paying_users": users_kept,
              "job_retention_days": config.JOB_RETENTION_DAYS, "guest_inactive_days": config.GUEST_INACTIVE_DAYS,
              "user_inactive_days": config.USER_INACTIVE_DAYS}
    log.info(json.dumps(counts))
    return counts


def handler(event, context=None):
    return run()
