#!/usr/bin/env python3
"""Deployed smoke test against the lumo-staging Function URL (fake provider; 0 Gemini calls).
Prints PASS/FAIL per step; never prints tokens, keys or the DB URL. Cleans up every user it creates.
Run via scripts/smoke.sh."""
from __future__ import annotations

import io
import json
import os
import pathlib
import re
import secrets
import sys
import time
import urllib.error
import urllib.request
import uuid

import boto3
from PIL import Image

BACKEND = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(BACKEND / "src"))
os.environ.setdefault("STAGE", "dev")
from lumo import db  # noqa: E402

PROFILE, REGION, STACK = "lumo", "us-east-1", "lumo-staging"
session = boto3.Session(profile_name=PROFILE, region_name=REGION)
outputs = {o["OutputKey"]: o["OutputValue"] for o in
           session.client("cloudformation").describe_stacks(StackName=STACK)["Stacks"][0]["Outputs"]}
API = outputs["FunctionUrl"].rstrip("/")
BUCKET = outputs["BucketName"]


def staging_env() -> dict:
    env = {}
    for line in (BACKEND.parent / ".env.staging").read_text().splitlines():
        m = re.match(r"\s*(?:export\s+)?([A-Z_][A-Z0-9_]*)=(.*)", line)
        if m:
            env[m.group(1)] = m.group(2).strip().strip('"').strip("'")
    return env


ENV = staging_env()
AUTH = ENV["SUPABASE_URL"].rstrip("/") + "/auth/v1"
results: list[tuple[str, bool, str]] = []
created_users: list[str] = []


def step(name: str, ok: bool, detail: str = "") -> bool:
    results.append((name, ok, detail))
    print(f"{'PASS' if ok else 'FAIL'}  {name}{('  — ' + detail) if detail else ''}", flush=True)
    return ok


def http(method: str, url: str, body=None, token: str | None = None, headers=None, raw: bytes | None = None):
    h = dict(headers or {})
    data = raw
    if body is not None:
        data = json.dumps(body).encode()
        h["Content-Type"] = "application/json"
    if token:
        h["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, data=data, method=method, headers=h)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            payload = r.read()
            status = r.status
    except urllib.error.HTTPError as e:
        payload, status = e.read(), e.code
    try:
        return status, json.loads(payload) if payload else None
    except ValueError:
        return status, payload


def api(method, path, token=None, body=None):
    return http(method, API + path, body=body, token=token)


def signup_guest() -> tuple[str, str]:
    status, body = http("POST", AUTH + "/signup", body={}, headers={"apikey": ENV["SUPABASE_ANON_KEY"]})
    if status != 200:
        print(f"anonymous sign-up failed (HTTP {status}): turn on anonymous sign-ins in the staging project")
        sys.exit(2)
    created_users.append(body["user"]["id"])
    return body["user"]["id"], body["access_token"]


def gps_jpeg(width=900, height=1200) -> bytes:
    img = Image.new("RGB", (width, height), (90, 140, 200))
    exif = Image.Exif()
    exif[0x010F] = "SmokeCam"
    exif[0x8825] = {1: "N", 2: (37.0, 46.0, 30.0), 3: "W", 4: (122.0, 25.0, 10.0)}
    out = io.BytesIO()
    img.save(out, format="JPEG", exif=exif.tobytes())
    return out.getvalue()


def upload(token: str, data: bytes) -> str:
    status, body = api("POST", "/v1/uploads", token, {})
    assert status == 200, status
    put_status, _ = http("PUT", body["upload_url"], raw=data, headers=body["headers"])
    assert put_status == 200, put_status
    return body["key"]


def create_job(token, key, idem=None, look="bg-cleaner", **extra):
    return api("POST", "/v1/jobs", token, {"look_id": look, "input_key": key,
                                           "idempotency_key": idem or str(uuid.uuid4()), **extra})


def wait_job(token, job_id, timeout=90):
    start = time.monotonic()
    while time.monotonic() - start < timeout:
        status, body = api("GET", f"/v1/jobs/{job_id}", token)
        if body and body.get("status") in ("done", "failed"):
            return body, time.monotonic() - start
        time.sleep(0.5)
    return body, time.monotonic() - start


def me(token):
    return api("GET", "/v1/me", token)[1]


def s3_keys(prefix: str) -> list[str]:
    s3 = session.client("s3")
    return [o["Key"] for p in s3.get_paginator("list_objects_v2").paginate(Bucket=BUCKET, Prefix=prefix)
            for o in p.get("Contents", [])]


def make_signed_in(user_id: str) -> str:
    """Turns the anonymous user into an email+password user via SQL (email confirmed; no email is sent), then
    signs in with the password grant: same user id (sub), is_anonymous=false."""
    email, password = f"smoke+{user_id[:8]}@example.com", secrets.token_urlsafe(18)
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("update auth.users set email = %s, encrypted_password = extensions.crypt(%s, extensions.gen_salt('bf')), "
                    "email_confirmed_at = now(), is_anonymous = false, updated_at = now() where id = %s",
                    (email, password, user_id))
        cur.execute("insert into auth.identities (provider_id, user_id, identity_data, provider, last_sign_in_at, "
                    "created_at, updated_at) values (%s, %s, %s, 'email', now(), now(), now()) "
                    "on conflict do nothing",
                    (user_id, user_id, json.dumps({"sub": user_id, "email": email, "email_verified": True})))
    status, body = http("POST", AUTH + "/token?grant_type=password", body={"email": email, "password": password},
                        headers={"apikey": ENV["SUPABASE_ANON_KEY"]})
    assert status == 200, f"password sign-in HTTP {status}"
    assert body["user"]["id"] == user_id
    return body["access_token"]


def main() -> int:
    status, body = api("GET", "/v1/health")
    step("health", status == 200 and body == {"ok": True})

    a_id, a_tok = signup_guest()
    m = me(a_tok)
    step("me: fresh guest has 100 credits, is_guest", m["is_guest"] is True and m["purchased_credits"] == 100
         and m["total_credits"] == 100, f"total={m['total_credits']}")

    key = upload(a_tok, gps_jpeg())
    idem = str(uuid.uuid4())
    status, job = create_job(a_tok, key, idem)
    t0 = time.monotonic()
    done, waited = wait_job(a_tok, job["job_id"])
    job_seconds = time.monotonic() - t0
    ok = status == 201 and done["status"] == "done"
    exif_clean = False
    if ok:
        _, img_bytes = http("GET", done["result_url"])
        img = Image.open(io.BytesIO(img_bytes))
        exif_clean = not img.getexif() and not img.getexif().get_ifd(0x8825)
        with db.conn().cursor() as cur:   # the stored (re-encoded) input path is what the provider saw
            cur.execute("select extract(epoch from finished_at - created_at) s from app.jobs where id = %s",
                        (job["job_id"],))
            server_seconds = float(cur.fetchone()["s"])
    step("upload GPS photo → job done, result has no EXIF/GPS", ok and exif_clean,
         f"created→done {server_seconds:.1f}s server, {job_seconds:.1f}s polled" if ok else str(done)[:120])

    status2, again = create_job(a_tok, key, idem)
    step("same idempotency key → same job, no extra charge", status2 == 200 and again["job_id"] == job["job_id"]
         and me(a_tok)["purchased_credits"] == 99)

    status, body = api("GET", "/v1/creations", a_tok)
    step("creations as guest → 403 guest_no_cloud", status == 403 and body["error"]["code"] == "guest_no_cloud")

    api("POST", "/v1/dev/credits", a_tok, {"purchased": 0})
    status, body = create_job(a_tok, upload(a_tok, gps_jpeg()))
    step("credits 0 → new job 402 insufficient_credits", status == 402 and body["error"]["code"] == "insufficient_credits")
    api("POST", "/v1/dev/credits", a_tok, {"purchased": 10})

    for outcome, code in (("fail", "provider_failed"), ("blocked", "blocked")):
        before = me(a_tok)["total_credits"]
        status, j = create_job(a_tok, upload(a_tok, gps_jpeg()), test_outcome=outcome)
        res, _ = wait_job(a_tok, j["job_id"])
        after = me(a_tok)["total_credits"]
        step(f"forced {outcome} → failed '{code}', refunded", res["status"] == "failed" and res["error_code"] == code
             and res["refunded"] and after == before, f"credits {before}→{after}")

    m = api("POST", "/v1/dev/tier", a_tok, {"tier": "gold", "days": 7})[1]
    step("dev tier gold → me shows 10 daily credits", me(a_tok)["daily_credits"] == 10 and m["tier"] == "gold")
    status, j = create_job(a_tok, upload(a_tok, gps_jpeg()))
    res, _ = wait_job(a_tok, j["job_id"])
    m = me(a_tok)
    step("job spends a daily credit first", res["status"] == "done" and m["daily_credits"] == 9
         and m["purchased_credits"] == 10, f"daily={m['daily_credits']} purchased={m['purchased_credits']}")

    b_id, b_tok = signup_guest()
    status, body = api("GET", f"/v1/jobs/{job['job_id']}", b_tok)
    step("another user can't read the job (404)", status == 404)

    a_tok = make_signed_in(a_id)
    m = me(a_tok)
    step("guest → signed-in (email+password via SQL, password sign-in): same user", m["user_id"] == a_id
         and m["is_guest"] is False and m["purchased_credits"] == 10)
    status, body = api("POST", "/v1/account/linked", a_tok)
    promoted = body.get("promoted") if body else None
    status, listed = api("GET", "/v1/creations", a_tok)
    n_listed = len(listed["creations"]) if status == 200 else -1
    step("account/linked promotes recent results → creations lists them", promoted == 2 and n_listed == 2,
         f"promoted={promoted} listed={n_listed}")
    status, again = api("POST", "/v1/account/linked", a_tok)
    step("account/linked again → nothing new (idempotent)", again.get("promoted") == 0)
    status, imp = api("POST", "/v1/creations/import", a_tok, {"upload_key": upload(a_tok, gps_jpeg()),
                      "look_id": "bg-cleaner", "created_at": "2026-12-01T10:00:00Z", "client_id": "smoke-phone-1"})
    _, img_bytes = http("GET", imp["creation"]["url"]) if status == 201 else (0, b"")
    step("import a guest-made image → in library, EXIF stripped", status == 201 and len(api("GET", "/v1/creations",
         a_tok)[1]["creations"]) == 3 and not Image.open(io.BytesIO(img_bytes)).getexif())
    victim = imp["creation"]["id"]
    lib_before = len(s3_keys(f"library/{a_id}/"))
    status, _ = api("DELETE", f"/v1/creations/{victim}", a_tok)
    ids = [c["id"] for c in api("GET", "/v1/creations", a_tok)[1]["creations"]]
    step("delete a creation → gone from list and S3", status == 200 and victim not in ids
         and len(s3_keys(f"library/{a_id}/")) == lib_before - 1)

    c_id, c_tok = signup_guest()
    api("POST", "/v1/dev/credits", c_tok, {"purchased": 40})
    before = me(a_tok)["purchased_credits"]
    status, merged = api("POST", "/v1/account/merge", a_tok, {"guest_token": c_tok})
    after = me(a_tok)["purchased_credits"]
    status2, merged2 = api("POST", "/v1/account/merge", a_tok, {"guest_token": c_tok})
    after2 = me(a_tok)["purchased_credits"]
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from auth.users where id = %s", (c_id,))
        guest_gone = cur.fetchone()["n"] == 0
    step("merge guest with 40 credits → moved once, guest deleted, repeat does nothing",
         status == 200 and merged["merged"] and after == before + 40 and status2 == 200
         and not merged2["merged"] and after2 == after and guest_gone, f"purchased {before}→{after}→{after2}")

    status, _ = api("DELETE", "/v1/account", a_tok)
    left = sum(len(s3_keys(f"{p}/{a_id}/")) for p in ("inputs", "results", "library"))
    with db.conn().cursor() as cur:
        counts = {}
        for t in ("app.profiles", "app.jobs", "app.creations", "app.credit_ledger"):
            cur.execute(f"select count(*) n from {t} where user_id = %s", (a_id,))
            counts[t] = cur.fetchone()["n"]
        cur.execute("select count(*) n from auth.users where id = %s", (a_id,))
        auth_left = cur.fetchone()["n"]
    step("DELETE /v1/account → S3 objects and DB rows gone", status == 200 and left == 0 and auth_left == 0
         and not any(counts.values()), f"s3_left={left} rows={counts}")

    api("DELETE", "/v1/account", b_tok)   # clean up guest B through the API too
    return 0


def cleanup_and_checks() -> None:
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("delete from auth.users where id = any(%s::uuid[])", (created_users,))
        cur.execute("select count(*) n from auth.users where id = any(%s::uuid[])", (created_users,))
        remaining = cur.fetchone()["n"]
    step("all smoke users cleaned up", remaining == 0, f"{len(created_users)} created, {remaining} left")
    sqs = session.client("sqs")
    attrs = sqs.get_queue_attributes(QueueUrl=outputs["DLQUrl"], AttributeNames=[
        "ApproximateNumberOfMessages", "ApproximateNumberOfMessagesNotVisible"])["Attributes"]
    n = int(attrs["ApproximateNumberOfMessages"]) + int(attrs["ApproximateNumberOfMessagesNotVisible"])
    step("DLQ is empty", n == 0, f"{n} message(s)")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:   # noqa: BLE001
        step("smoke run", False, f"stopped: {type(e).__name__}: {str(e)[:120]}")
    finally:
        cleanup_and_checks()
    failed = [r for r in results if not r[1]]
    print(f"\nsmoke: {len(results) - len(failed)}/{len(results)} passed")
    sys.exit(1 if failed else 0)
