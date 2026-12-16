"""DB integration tests against the Supabase STAGING project (never prod). Throwaway users come from anonymous
sign-up; all are deleted from auth.users afterwards. S3/SQS are in-memory fakes; no Gemini.
Run: AWS_PROFILE=lumo AWS_REGION=us-east-1 .venv/bin/python -m pytest tests/integration -m staging"""
from __future__ import annotations

import json
import os
import pathlib
import re
import threading
import urllib.request

import pytest

import helpers
from lumo import auth, config, credits, db, jobs
from lumo.errors import APIError

pytestmark = pytest.mark.staging
ROOT = pathlib.Path(__file__).resolve().parents[3]


def staging_env() -> dict:
    env = {}
    for line in (ROOT / ".env.staging").read_text().splitlines():
        m = re.match(r"\s*(?:export\s+)?([A-Z_][A-Z0-9_]*)=(.*)", line)
        if m:
            env[m.group(1)] = m.group(2).strip().strip('"').strip("'")
    return env


ENV = staging_env()


def anonymous_signup() -> tuple[str, str]:
    """(user_id, access_token) of a new anonymous user. Never prints the token or the anon key."""
    req = urllib.request.Request(f"{ENV['SUPABASE_URL'].rstrip('/')}/auth/v1/signup", data=b"{}", method="POST",
                                 headers={"apikey": ENV["SUPABASE_ANON_KEY"], "Content-Type": "application/json"})
    try:
        body = json.load(urllib.request.urlopen(req, timeout=15))
    except Exception as e:
        pytest.exit(f"Anonymous sign-up failed ({type(e).__name__}): turn on anonymous sign-ins in the staging "
                    "project (Authentication → Sign In / Providers → Allow anonymous sign-ins).", returncode=2)
    return body["user"]["id"], body["access_token"]


@pytest.fixture(scope="module")
def staging(request):
    if os.environ.get("LUMO_AWS_PROFILE") != "lumo":
        pytest.skip("needs AWS_PROFILE=lumo (staging DB URL from SSM /lumo/dev)")
    os.environ["AWS_PROFILE"] = "lumo"
    db.use_dsn(None)
    config.SUPABASE_URL = ENV["SUPABASE_URL"].rstrip("/")
    created: list[str] = []
    yield created
    with db.conn().transaction(), db.conn().cursor() as cur:   # clean up every throwaway user
        cur.execute("delete from auth.users where id = any(%s::uuid[])", (created,))
        cur.execute("select count(*) n from auth.users where id = any(%s::uuid[])", (created,))
        assert cur.fetchone()["n"] == 0


@pytest.fixture()
def fakes(staging):
    s, q = helpers.FakeStorage(), helpers.FakeQueue()
    from lumo import queue, storage
    storage.use(s)
    queue.use(q)
    yield s, q
    storage.use(None)
    queue.use(None)


def new_user(staging) -> tuple[auth.User, str]:
    uid, token = anonymous_signup()
    staging.append(uid)
    return auth.verify(token), token   # real JWKS (ES256) verification


def test_real_token_verifies_as_guest(staging):
    user, _ = new_user(staging)
    assert user.is_guest and len(user.id) == 36


def test_profile_created_with_starter_credits(staging, fakes):
    user, _ = new_user(staging)
    with db.conn().transaction(), db.conn().cursor() as cur:
        p = credits.lock_profile(cur, user.id)
    assert p["purchased_credits"] == config.STARTER_TEST_CREDITS and p["tier"] == "none"


def _parallel(n, fn):
    results, barrier = [None] * n, threading.Barrier(n)

    def run(i):
        barrier.wait()
        try:
            results[i] = fn(i)
        except Exception as e:   # noqa: BLE001
            results[i] = e
        finally:
            db.conn().close()

    threads = [threading.Thread(target=run, args=(i,)) for i in range(n)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    return results


def test_concurrent_spends_cannot_overspend(staging, fakes):
    s, _ = fakes
    user, _ = new_user(staging)
    with db.conn().transaction(), db.conn().cursor() as cur:
        credits.lock_profile(cur, user.id)
        cur.execute("update app.profiles set purchased_credits = 1, ai_consent_at = now(), ai_consent_version = 1 "
                    "where user_id = %s", (user.id,))
    keys = [helpers.upload(s, user) for _ in range(2)]
    results = _parallel(2, lambda i: jobs.create(user, "test-look", keys[i], f"conc-{i}"))
    ok = [r for r in results if isinstance(r, tuple)]
    refused = [r for r in results if isinstance(r, APIError) and r.status == 402]
    assert len(ok) == 1 and len(refused) == 1, results
    with db.conn().cursor() as cur:
        cur.execute("select purchased_credits from app.profiles where user_id = %s", (user.id,))
        assert cur.fetchone()["purchased_credits"] == 0


def test_concurrent_same_idempotency_key_charges_once(staging, fakes):
    s, _ = fakes
    user, _ = new_user(staging)
    with db.conn().transaction(), db.conn().cursor() as cur:
        credits.lock_profile(cur, user.id)
        cur.execute("update app.profiles set ai_consent_at = now(), ai_consent_version = 1 where user_id = %s",
                    (user.id,))
    key = helpers.upload(s, user)
    results = _parallel(2, lambda i: jobs.create(user, "test-look", key, "same-key"))
    ids = {str(r[0]["id"]) for r in results if isinstance(r, tuple)}
    assert len(ids) == 1, results
    with db.conn().cursor() as cur:
        cur.execute("select purchased_credits from app.profiles where user_id = %s", (user.id,))
        assert cur.fetchone()["purchased_credits"] == config.STARTER_TEST_CREDITS - 1


def test_delete_auth_user_cascades(staging, fakes):
    user, _ = new_user(staging)
    with db.conn().transaction(), db.conn().cursor() as cur:
        credits.lock_profile(cur, user.id)
    with db.conn().transaction(), db.conn().cursor() as cur:
        cur.execute("delete from auth.users where id = %s", (user.id,))
        cur.execute("select count(*) n from app.profiles where user_id = %s", (user.id,))
        assert cur.fetchone()["n"] == 0
