"""Account: merge a guest into a signed-in account, and delete an account (Apple requires in-app deletion)."""
from __future__ import annotations

import logging

from . import apple, auth, credits, db
from .auth import User
from .errors import APIError, bad_request
from .storage import storage

log = logging.getLogger("lumo.account")


def merge(user: User, guest_token: str, *, verify=auth.verify) -> dict:
    """Moves the guest's purchased credits and jobs to `user` once (ledger ref `merge:<guest>`), then deletes the
    guest. Daily credits are not moved. Repeating the call does nothing."""
    if user.is_guest:
        raise APIError(403, "guest_cannot_merge", "Sign in first")
    if not guest_token:
        raise bad_request("guest_token is required")
    guest = verify(guest_token)
    if not guest.is_guest:
        raise APIError(400, "not_a_guest", "guest_token must belong to a guest account")
    if guest.id == user.id:
        raise bad_request("Can't merge an account into itself")
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("select 1 from app.credit_ledger where ref = %s", (f"merge:{guest.id}",))
        if cur.fetchone():
            return {"merged": False, "moved_purchased_credits": 0, "moved_jobs": 0}
        cur.execute("select id from auth.users where id = %s and is_anonymous", (guest.id,))
        if not cur.fetchone():
            raise APIError(404, "guest_not_found", "That guest account no longer exists")
        # Lock both profiles in a fixed order (no deadlock with a concurrent merge the other way).
        first, second = sorted([user.id, guest.id])
        rows = {first: credits.lock_profile(cur, first), second: credits.lock_profile(cur, second)}
        moved = rows[guest.id]["purchased_credits"]
        credits.ledger(cur, user.id, 0, moved, "merge", f"merge:{guest.id}")
        cur.execute("update app.profiles set purchased_credits = purchased_credits + %s, updated_at = now() "
                    "where user_id = %s", (moved, user.id))
        cur.execute("update app.profiles set purchased_credits = 0, updated_at = now() where user_id = %s", (guest.id,))
        cur.execute("update app.jobs set user_id = %s, updated_at = now() where user_id = %s", (user.id, guest.id))
        moved_jobs = cur.rowcount
        cur.execute("delete from auth.users where id = %s", (guest.id,))
    log.info("merged guest into account moved_credits=%s moved_jobs=%s", moved, moved_jobs)
    return {"merged": True, "moved_purchased_credits": moved, "moved_jobs": moved_jobs}


def delete(user: User, *, revoke=None) -> dict:
    """Revokes the user's Apple token (if any; Apple failing doesn't stop deletion), deletes their S3 objects
    (inputs, results, library), then the auth user (cascades to every app row)."""
    revoke = revoke or apple.revoke_for_user   # resolved at call time (tests swap it)
    with db.conn().cursor() as cur:
        apple_revoked = revoke(cur, user.id)
    removed = 0
    for prefix in ("inputs", "results", "library"):
        removed += storage().delete_prefix(f"{prefix}/{user.id}/")
    with db.conn().cursor() as cur:   # moved jobs keep result keys under the guest's prefix: delete those too
        cur.execute("select result_key from app.jobs where user_id = %s and result_key is not null "
                    "and result_key not like %s", (user.id, f"results/{user.id}/%"))
        for row in cur.fetchall():
            storage().delete(row["result_key"])
            removed += 1
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("delete from auth.users where id = %s", (user.id,))
    return {"deleted": True, "objects_removed": removed, "apple_revoked": apple_revoked}
