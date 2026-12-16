"""Shared test helpers: in-memory S3/SQS fakes, users in the stub (or staging) auth.users, a JPEG with GPS EXIF."""
from __future__ import annotations

import uuid

from lumo import db


class FakeStorage:
    def __init__(self):
        self.objects: dict[str, tuple[bytes, str]] = {}

    def presign_put(self, key, content_type, expires, content_length=None):
        return f"https://s3.test/{key}?put"

    def presign_get(self, key, expires):
        return f"https://s3.test/{key}?get"

    def size(self, key):
        return len(self.objects[key][0]) if key in self.objects else None

    def get(self, key):
        return self.objects[key][0]

    def put(self, key, data, content_type):
        self.objects[key] = (data, content_type)

    def copy(self, source, dest):
        self.objects[dest] = self.objects[source]

    def delete(self, key):
        self.objects.pop(key, None)

    def keys(self, prefix):
        return [k for k in self.objects if k.startswith(prefix)]

    def delete_prefix(self, prefix):
        keys = [k for k in self.objects if k.startswith(prefix)]
        for k in keys:
            del self.objects[k]
        return len(keys)


class FakeQueue:
    def __init__(self):
        self.messages: list[dict] = []

    def send(self, body):
        self.messages.append(body)


def make_user(is_guest: bool = True, consent: bool = True):
    """A user in the stub auth.users. `consent` creates the profile (starter credits) with AI consent given, like the
    app does before the first job; `consent=False` leaves no profile."""
    from lumo import credits
    from lumo.auth import User

    uid = str(uuid.uuid4())
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("insert into auth.users (id, is_anonymous) values (%s, %s)", (uid, is_guest))
        if consent:
            credits.ensure_profile(cur, uid)
            cur.execute("update app.profiles set ai_consent_at = now(), ai_consent_version = 1 where user_id = %s",
                        (uid,))
    return User(id=uid, is_guest=is_guest)


def jpeg_with_gps(width=1200, height=1600) -> bytes:
    """A JPEG with EXIF GPS + orientation tags."""
    import io

    from PIL import Image

    img = Image.new("RGB", (width, height), (200, 100, 50))
    exif = Image.Exif()
    exif[0x0112] = 6   # orientation: rotate 90
    exif[0x010F] = "TestCam"
    gps = {1: "N", 2: (37.0, 46.0, 30.0), 3: "W", 4: (122.0, 25.0, 10.0)}
    exif[0x8825] = gps
    out = io.BytesIO()
    img.save(out, format="JPEG", exif=exif.tobytes())
    return out.getvalue()


def upload(storage_fake: FakeStorage, user, data: bytes | None = None) -> str:
    key = f"inputs/{user.id}/{uuid.uuid4()}.jpg"
    storage_fake.put(key, data or jpeg_with_gps(), "image/jpeg")
    return key
