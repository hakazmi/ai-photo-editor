"""Cloud history for signed-in users: library/<user>/ objects + `creations` rows. Guests have none (403).
Switched off by CLOUD_LIBRARY_ENABLED=false (the default): the endpoints answer 404 `feature_disabled`, the worker
writes nothing to library/, and `promote_recent` does nothing. The code and tables stay for later."""
from __future__ import annotations

import base64
import io
import uuid
from datetime import datetime, timedelta, timezone

from PIL import Image

from . import config, db, images
from .auth import User
from .errors import APIError, bad_request, not_found
from .jobs import check_upload
from .storage import storage


def require_enabled() -> None:
    if not config.CLOUD_LIBRARY_ENABLED:
        raise APIError(404, "feature_disabled", "The cloud library is off")


def require_signed_in(user: User) -> None:
    require_enabled()
    if user.is_guest:
        raise APIError(403, "guest_no_cloud", "Sign in to keep your creations in the cloud")


def is_guest_in_db(cur, user_id: str) -> bool:
    """Whether the auth user is (still) anonymous right now (a user can sign in while a job runs)."""
    cur.execute("select is_anonymous from auth.users where id = %s", (user_id,))
    row = cur.fetchone()
    return True if row is None else bool(row["is_anonymous"])


def library_key(user_id: str, name: str) -> str:
    return f"library/{user_id}/{name}"


def insert_creation(cur, user_id: str, look_id: str, image_key: str, width: int | None, height: int | None,
                    job_id: str | None = None, client_id: str | None = None, created_at=None,
                    source: str = "job") -> dict | None:
    cur.execute(
        "insert into app.creations (user_id, job_id, client_id, look_id, image_key, width, height, source, created_at) "
        "values (%s, %s, %s, %s, %s, %s, %s, %s, coalesce(%s, now())) on conflict do nothing returning *",
        (user_id, job_id, client_id, look_id, image_key, width, height, source, created_at))
    return cur.fetchone()


def view(row: dict) -> dict:
    return {"id": str(row["id"]), "look_id": row["look_id"], "job_id": str(row["job_id"]) if row["job_id"] else None,
            "client_id": row["client_id"], "width": row["width"], "height": row["height"],
            "created_at": row["created_at"].isoformat(),
            "url": storage().presign_get(row["image_key"], config.RESULT_URL_SECONDS)}


def list_creations(user: User, cursor: str | None, limit: int) -> dict:
    require_signed_in(user)
    limit = min(max(limit, 1), 100)
    params: list = [user.id]
    where = ""
    if cursor:
        try:
            ts, cid = base64.urlsafe_b64decode(cursor.encode()).decode().split("|")
            where = "and (created_at, id) < (%s, %s)"
            params += [datetime.fromisoformat(ts), str(uuid.UUID(cid))]
        except Exception:
            raise bad_request("Invalid cursor")
    with db.conn().cursor() as cur:
        cur.execute(f"select * from app.creations where user_id = %s and deleted_at is null {where} "
                    f"order by created_at desc, id desc limit %s", (*params, limit + 1))
        rows = cur.fetchall()
    page, more = rows[:limit], len(rows) > limit
    next_cursor = None
    if more:
        last = page[-1]
        next_cursor = base64.urlsafe_b64encode(f"{last['created_at'].isoformat()}|{last['id']}".encode()).decode()
    return {"creations": [view(r) for r in page], "next_cursor": next_cursor}


def delete_creation(user: User, creation_id: str) -> None:
    require_signed_in(user)
    try:
        uuid.UUID(creation_id)
    except ValueError:
        raise not_found("Creation not found")
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("update app.creations set deleted_at = now() where id = %s and user_id = %s "
                    "and deleted_at is null returning image_key", (creation_id, user.id))
        row = cur.fetchone()
    if not row:
        raise not_found("Creation not found")
    storage().delete(row["image_key"])


def import_creation(user: User, upload_key: str, look_id: str, created_at: str | None, client_id: str) -> tuple[dict, bool]:
    """A creation made as a guest, uploaded after sign-in: re-encoded (no EXIF/GPS) into library/. Idempotent by
    client_id; at most 200 imports per user per day."""
    require_signed_in(user)
    if not client_id or len(client_id) > 128:
        raise bad_request("client_id is required (≤ 128 characters)")
    if not look_id or len(look_id) > 64:
        raise bad_request("look_id is required")
    when = _parse_time(created_at)
    c = db.conn()
    with c.cursor() as cur:
        cur.execute("select * from app.creations where user_id = %s and client_id = %s", (user.id, client_id))
        existing = cur.fetchone()
    if existing:
        return view(existing), False
    with c.cursor() as cur:
        cur.execute("select count(*) as n from app.creations where user_id = %s and source = 'import' "
                    "and inserted_at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc'", (user.id,))
        if cur.fetchone()["n"] >= config.MAX_IMPORTS_PER_DAY:
            raise APIError(429, "import_limit", "Too many imports today")
    check_upload(user, upload_key)
    try:
        clean, width, height = images.reencode(storage().get(upload_key))
    except images.BadImage:
        raise bad_request("The upload is not a readable image")
    key = library_key(user.id, f"import-{uuid.uuid4()}.jpg")
    storage().put(key, clean, "image/jpeg")
    with c.transaction(), c.cursor() as cur:
        row = insert_creation(cur, user.id, look_id, key, width, height, client_id=client_id, created_at=when,
                              source="import")
        if row is None:   # a concurrent import with the same client_id won
            cur.execute("select * from app.creations where user_id = %s and client_id = %s", (user.id, client_id))
            row = cur.fetchone()
            storage().delete(key)
            return view(row), False
    storage().delete(upload_key)
    return view(row), True


def promote_recent(user: User) -> int:
    """After linking Apple/Google: this user's finished jobs (last 24 h) still in results/ get library copies and
    creation rows. Idempotent (one creation per job). With the cloud library off it does nothing (returns 0)."""
    if not config.CLOUD_LIBRARY_ENABLED:
        return 0
    require_signed_in(user)
    with db.conn().cursor() as cur:
        cur.execute(
            "select j.* from app.jobs j left join app.creations c on c.job_id = j.id where j.user_id = %s "
            "and j.status = 'done' and j.result_key like 'results/%%' and j.finished_at > now() - interval '24 hours' "
            "and c.id is null order by j.finished_at", (user.id,))
        jobs = cur.fetchall()
    promoted = 0
    for job in jobs:
        if storage().size(job["result_key"]) is None:
            continue
        key = library_key(user.id, job["result_key"].rsplit("/", 1)[-1])
        storage().copy(job["result_key"], key)
        width, height = _dimensions(storage().get(key))
        with db.conn().transaction(), db.conn().cursor() as cur:
            if insert_creation(cur, user.id, job["look_id"], key, width, height, job_id=str(job["id"]),
                               created_at=job["finished_at"]):
                promoted += 1
    return promoted


def _dimensions(data: bytes) -> tuple[int | None, int | None]:
    try:
        with Image.open(io.BytesIO(data)) as img:
            return img.width, img.height
    except Exception:
        return None, None


def _parse_time(value: str | None):
    if not value:
        return None
    try:
        when = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        raise bad_request("created_at must be ISO 8601")
    if when.tzinfo is None:
        when = when.replace(tzinfo=timezone.utc)
    now = datetime.now(timezone.utc)
    return min(when, now + timedelta(minutes=5))
