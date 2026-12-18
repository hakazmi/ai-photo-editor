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


def create_job(token, key, idem=None, look="bg-cleaner", **extra):   # gender defaults to women
    return api("POST", "/v1/jobs", token, {"look_id": look, "input_key": key,
                                           "idempotency_key": idem or str(uuid.uuid4()), **extra})


def wait_job(token, job_id, timeout=90):
    start = time.monotonic()
    while time.monotonic() - start < timeout:
        status, body = api("GET", f"/v1/jobs/{job_id}", token)
        if body and body.get("status") in ("done", "failed", "expired", "deleted"):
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
    step("me: fresh guest has 100 credits, is_guest, no AI consent", m["is_guest"] is True
         and m["purchased_credits"] == 100 and m["total_credits"] == 100 and m["ai_consent_version"] is None,
         f"total={m['total_credits']}")

    status, body = create_job(a_tok, upload(a_tok, gps_jpeg()))
    step("job without AI consent → 403 consent_required, nothing spent", status == 403
         and body["error"]["code"] == "consent_required" and me(a_tok)["purchased_credits"] == 100)
    api("PUT", "/v1/me/consent", a_tok, {"version": 1})

    key = upload(a_tok, gps_jpeg())
    idem = str(uuid.uuid4())
    status, job = create_job(a_tok, key, idem)
    t0 = time.monotonic()
    done, waited = wait_job(a_tok, job["job_id"])
    job_seconds = time.monotonic() - t0
    ok = status == 201 and done["status"] == "done"
    exif_clean = False
    server_seconds = 0.0
    if ok:
        _, img_bytes = http("GET", done["result_url"])
        img = Image.open(io.BytesIO(img_bytes))
        exif_clean = not img.getexif() and not img.getexif().get_ifd(0x8825)
        with db.conn().cursor() as cur:
            cur.execute("select extract(epoch from finished_at - created_at) s from app.jobs where id = %s",
                        (job["job_id"],))
            server_seconds = float(cur.fetchone()["s"])
    step("upload GPS photo → job done, result has no EXIF/GPS", ok and exif_clean,
         f"created→done {server_seconds:.1f}s server, {job_seconds:.1f}s polled" if ok else str(done)[:120])
    step("input photo deleted as soon as the job ended", key not in s3_keys(f"inputs/{a_id}/"))

    status, und = api("GET", "/v1/jobs/undelivered", a_tok)
    und_ids = [j["job_id"] for j in und.get("jobs", [])] if status == 200 else []
    step("undelivered returns the finished job (with a fresh URL)", job["job_id"] in und_ids
         and all(j.get("result_url") for j in und["jobs"]))

    status2, again = create_job(a_tok, upload(a_tok, gps_jpeg()), idem)
    step("same idempotency key → same job, no extra charge", status2 == 200 and again["job_id"] == job["job_id"]
         and me(a_tok)["purchased_credits"] == 99)

    status, body = api("GET", "/v1/creations", a_tok)
    step("cloud library off → /v1/creations 404 feature_disabled", status == 404
         and body["error"]["code"] == "feature_disabled")

    api("POST", "/v1/dev/credits", a_tok, {"purchased": 0})
    status, body = create_job(a_tok, upload(a_tok, gps_jpeg()))
    step("credits 0 → new job 402 insufficient_credits", status == 402 and body["error"]["code"] == "insufficient_credits")
    api("POST", "/v1/dev/credits", a_tok, {"purchased": 10})

    for outcome, code in (("fail", "provider_failed"), ("blocked", "blocked")):
        before = me(a_tok)["total_credits"]
        fkey = upload(a_tok, gps_jpeg())
        status, j = create_job(a_tok, fkey, test_outcome=outcome)
        res, _ = wait_job(a_tok, j["job_id"])
        after = me(a_tok)["total_credits"]
        step(f"forced {outcome} → failed '{code}', refunded, input deleted", res["status"] == "failed"
             and res["error_code"] == code and res["refunded"] and after == before
             and fkey not in s3_keys(f"inputs/{a_id}/"), f"credits {before}→{after}")

    m = api("POST", "/v1/dev/tier", a_tok, {"tier": "gold", "days": 7})[1]
    step("dev tier gold → me shows 10 daily credits", me(a_tok)["daily_credits"] == 10 and m["tier"] == "gold")
    status, j2 = create_job(a_tok, upload(a_tok, gps_jpeg()))
    res, _ = wait_job(a_tok, j2["job_id"])
    m = me(a_tok)
    step("job spends a daily credit first", res["status"] == "done" and m["daily_credits"] == 9
         and m["purchased_credits"] == 10, f"daily={m['daily_credits']} purchased={m['purchased_credits']}")

    b_id, b_tok = signup_guest()
    status, body = api("GET", f"/v1/jobs/{job['job_id']}", b_tok)
    step("another user can't read the job (404)", status == 404)

    # ── Look catalog (S3 catalog/; expectations from the local build, hashed: no prompt text printed) ──
    local = {l["id"]: l for l in json.loads((BACKEND.parent / "server" / "catalog-build" / "catalog.json").read_text())["looks"]}
    def phash(text):
        import hashlib
        return hashlib.sha256(text.encode()).hexdigest()[:8]
    status, listed = http("GET", API + "/v1/looks")
    text = json.dumps(listed)
    step("/v1/looks: every look, ids/kinds/genders/cost only, no prompts or model names", status == 200
         and len(listed["looks"]) == len(local) and all(set(l) == {"id", "kind", "genders", "cost"} for l in listed["looks"])
         and "prompt" not in text and "nano-banana" not in text, f"{len(listed.get('looks', []))} looks")
    status, body = create_job(a_tok, upload(a_tok, gps_jpeg()), look="no-such-look")
    step("unknown look → 404 unknown_look", status == 404 and body["error"]["code"] == "unknown_look")

    def shape_of(look_id, gender):
        status, j = create_job(a_tok, upload(a_tok, gps_jpeg()), look=look_id, gender=gender)
        wait_job(a_tok, j["job_id"])
        return api("GET", f"/v1/dev/jobs/{j['job_id']}/request-shape", a_tok)[1]["request_shape"]
    plain = shape_of("bg-cleaner", "women")
    step("look without references → request has 1 image (the photo), the look's model, 2K",
         plain["image_count"] == 1 and plain["images"][0]["role"] == "photo"
         and plain["model_id"] == local["bg-cleaner"]["model_id"] and plain["image_size"] == "2K"
         and plain["aspect_ratio"] == "3:4", f"aspect {plain['aspect_ratio']}")
    refs = local["day-flash"]["references"]["women"]
    women = shape_of("day-flash", "women")
    step("look with references → photo + references, the look's model, the women's prompt",
         women["image_count"] == 1 + len(refs) and [i["role"] for i in women["images"]] == ["photo"] + ["reference"] * len(refs)
         and women["model_id"] == local["day-flash"]["model_id"]
         and women["prompt_hash"] == phash(local["day-flash"]["prompts"]["women"]), f"{women['image_count']} images")
    men = shape_of("day-flash", "men")
    step("men's request → the men's prompt (hash), same shared reference",
         men["prompt_hash"] == phash(local["day-flash"]["prompts"]["men"]) and men["prompt_hash"] != women["prompt_hash"]
         and men["image_count"] == women["image_count"])
    api("POST", "/v1/dev/credits", a_tok, {"purchased": 10})
    status, body = api("POST", "/v1/events/session-replaced", b_tok, {"reason": "invalid_session"})
    step("session-replaced event is accepted (logged as a count)", status == 200 and body == {"ok": True})

    # 3-day expiry: remove the result object as the lifecycle rule would.
    session.client("s3").delete_object(Bucket=BUCKET, Key=f"results/{a_id}/{j2['job_id']}.jpg")
    before = me(a_tok)["total_credits"]
    status, exp = api("GET", f"/v1/jobs/{j2['job_id']}", a_tok)
    step("result gone after 3 days → job expired, no refund", status == 200 and exp["status"] == "expired"
         and "result_url" not in exp and me(a_tok)["total_credits"] == before)

    status, _ = api("DELETE", f"/v1/jobs/{job['job_id']}/result", a_tok)
    und_ids = [j["job_id"] for j in api("GET", "/v1/jobs/undelivered", a_tok)[1]["jobs"]]
    step("delete one result → object gone, job not undelivered", status == 200 and job["job_id"] not in und_ids
         and f"results/{a_id}/{job['job_id']}.jpg" not in s3_keys(f"results/{a_id}/"))

    status, j3 = create_job(a_tok, upload(a_tok, gps_jpeg()))
    wait_job(a_tok, j3["job_id"])
    upload(a_tok, gps_jpeg())   # a stray upload
    status, deleted = api("DELETE", "/v1/results", a_tok)
    left = len(s3_keys(f"results/{a_id}/")) + len(s3_keys(f"inputs/{a_id}/"))
    und = api("GET", "/v1/jobs/undelivered", a_tok)[1]["jobs"]
    step("DELETE /v1/results → results and inputs gone, nothing undelivered", status == 200 and left == 0
         and und == [], f"left={left} undelivered={len(und)}")

    a_tok = make_signed_in(a_id)
    m = me(a_tok)
    step("guest → signed-in (email+password via SQL, password sign-in): same user", m["user_id"] == a_id
         and m["is_guest"] is False and m["purchased_credits"] == 10)
    status, body = api("POST", "/v1/account/linked", a_tok)
    step("account/linked succeeds and promotes nothing (library off)", status == 200 and body.get("promoted") == 0
         and not s3_keys(f"library/{a_id}/"))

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


def main_no_jobs() -> int:
    """`smoke.sh --no-jobs`: only steps that can't create a job (safe on the gemini-mode stack: 0 generations)."""
    params = {p["ParameterKey"]: p["ParameterValue"] for p in
              session.client("cloudformation").describe_stacks(StackName=STACK)["Stacks"][0]["Parameters"]}
    step("stack: gemini mode with the spend caps", params.get("ImageProviderMode") == "gemini"
         and params.get("StarterTestCredits") == "0" and params.get("MaxActiveJobsPerUser") == "3"
         and params.get("GlobalDailyJobCap") == "150" and params.get("OutputImageSize") == "2K",
         f"mode={params.get('ImageProviderMode')} starter={params.get('StarterTestCredits')} "
         f"active={params.get('MaxActiveJobsPerUser')} daily={params.get('GlobalDailyJobCap')} "
         f"output={params.get('OutputImageSize')}")
    status, body = api("GET", "/v1/health")
    step("health", status == 200 and body == {"ok": True})
    status, body = api("GET", "/v1/me")
    step("no token → 401", status == 401 and body["error"]["code"] == "unauthorized")
    status, body = api("GET", "/v1/me", "not-a-jwt")
    step("bad token → 401", status == 401)

    g_id, g_tok = signup_guest()
    m = me(g_tok)
    step("new guest starts with 0 credits (StarterTestCredits=0)", m["is_guest"] and m["total_credits"] == 0,
         f"total={m['total_credits']}")
    status, listed = http("GET", API + "/v1/looks")
    text = json.dumps(listed)
    step("/v1/looks: ids/kinds/genders/cost only, no prompts or model names", status == 200
         and all(set(l) == {"id", "kind", "genders", "cost"} for l in listed["looks"])
         and "prompt" not in text and "nano-banana" not in text, f"{len(listed.get('looks', []))} looks")
    status, body = create_job(g_tok, upload(g_tok, gps_jpeg()))
    step("job without AI consent → 403 consent_required (no job)", status == 403
         and body["error"]["code"] == "consent_required")
    status, body = create_job(g_tok, upload(g_tok, gps_jpeg()), look="no-such-look")
    step("unknown look → 404 unknown_look (no job)", status == 404 and body["error"]["code"] == "unknown_look")
    status, body = api("POST", "/v1/dev/credits", g_tok, {"purchased": 50})
    status2, _ = api("GET", f"/v1/dev/jobs/{uuid.uuid4()}/request-shape", g_tok)
    step("dev endpoints → 404 for a user not on the allowlist", status == 404 and status2 == 404
         and me(g_tok)["total_credits"] == 0)
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from app.jobs where user_id = any(%s::uuid[])", (created_users,))
        n = cur.fetchone()["n"]
    step("no jobs were created by this run (0 generations)", n == 0, f"{n} job(s)")
    api("DELETE", "/v1/account", g_tok)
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
        main_no_jobs() if "--no-jobs" in sys.argv else main()
    except Exception as e:   # noqa: BLE001
        step("smoke run", False, f"stopped: {type(e).__name__}: {str(e)[:120]}")
    finally:
        cleanup_and_checks()
    failed = [r for r in results if not r[1]]
    print(f"\nsmoke: {len(results) - len(failed)}/{len(results)} passed")
    sys.exit(1 if failed else 0)
