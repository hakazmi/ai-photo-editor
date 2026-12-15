"""Jobs + worker against a local Postgres: idempotency, 402, refund split once, library only for signed-in users,
EXIF/GPS stripped, retries, sweeper, and the Gemini guard (fake mode never reaches GeminiProvider)."""
import io

import pytest
from PIL import Image

from lumo import credits, db, jobs, sweeper, worker
from lumo.errors import APIError
from lumo.providers import gemini
from helpers import jpeg_with_gps, make_user, upload


def balance(user):
    with db.conn().transaction(), db.conn().cursor() as cur:
        p = credits.lock_profile(cur, user.id)
    return p["daily_credits"], p["purchased_credits"]


def job_row(job_id):
    with db.conn().cursor() as cur:
        cur.execute("select * from app.jobs where id = %s", (job_id,))
        return cur.fetchone()


def test_new_profile_gets_starter_credits_once(env):
    u = make_user()
    assert balance(u) == (0, 100)
    assert balance(u) == (0, 100)
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from app.credit_ledger where user_id = %s and reason = 'starter'", (u.id,))
        assert cur.fetchone()["n"] == 1


def test_idempotency_returns_same_job_without_extra_charge(env):
    s, q = env
    u = make_user()
    key = upload(s, u)
    a, created_a = jobs.create(u, "test-look", key, "idem-1")
    b, created_b = jobs.create(u, "test-look", key, "idem-1")
    assert created_a and not created_b and a["id"] == b["id"]
    assert balance(u) == (0, 99) and len(q.messages) == 1


def test_insufficient_credits_is_402(env):
    s, _ = env
    u = make_user()
    with db.conn().cursor() as cur:
        credits.ensure_profile(cur, u.id)
        cur.execute("update app.profiles set purchased_credits = 2 where user_id = %s", (u.id,))
    with pytest.raises(APIError) as e:
        jobs.create(u, "pricey", upload(s, u), "k")
    assert e.value.status == 402 and e.value.code == "insufficient_credits"
    assert balance(u) == (0, 2)


def test_someone_elses_upload_is_not_found(env):
    s, _ = env
    a, b = make_user(), make_user()
    with pytest.raises(APIError) as e:
        jobs.create(b, "test-look", upload(s, a), "k")
    assert e.value.status == 404


def test_refund_goes_back_to_both_buckets_exactly_once(env):
    s, _ = env
    u = make_user()
    with db.conn().transaction(), db.conn().cursor() as cur:
        credits.lock_profile(cur, u.id)
        cur.execute("update app.profiles set tier = 'plus', tier_expires_at = now() + interval '1 day', "
                    "daily_credits = 1, purchased_credits = 5, daily_reset_on = (now() at time zone 'utc')::date "
                    "where user_id = %s", (u.id,))
    job, _ = jobs.create(u, "pricey", upload(s, u), "k")
    assert (job["spent_daily"], job["spent_purchased"]) == (1, 2)
    assert balance(u) == (0, 3)
    assert jobs.fail_and_refund(str(job["id"]), "provider_failed")
    assert not jobs.fail_and_refund(str(job["id"]), "provider_failed")
    assert balance(u) == (1, 5)
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from app.credit_ledger where ref = %s", (f"refund:{job['id']}",))
        assert cur.fetchone()["n"] == 1


def run(q, receive_count=1):
    msg = q.messages[-1]
    return worker.process(msg, receive_count)


def test_guest_job_done_without_library_and_exif_stripped(env):
    s, q = env
    u = make_user(is_guest=True)
    raw = jpeg_with_gps()
    assert Image.open(io.BytesIO(raw)).getexif().get_ifd(0x8825), "fixture has GPS"
    job, _ = jobs.create(u, "test-look", upload(s, u, raw), "k")
    assert run(q) == "done"
    row = job_row(job["id"])
    assert row["status"] == "done" and row["result_key"] == f"results/{u.id}/{job['id']}.jpg"
    assert not any(k.startswith("library/") for k in s.objects)
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from app.creations where user_id = %s", (u.id,))
        assert cur.fetchone()["n"] == 0
    result = Image.open(io.BytesIO(s.get(row["result_key"])))
    assert not result.getexif() and result.width > result.height   # orientation 6: 1200×1600 stored → landscape upright


def test_signed_in_job_writes_library_and_creation(env):
    s, q = env
    u = make_user(is_guest=False)
    job, _ = jobs.create(u, "test-look", upload(s, u), "k")
    assert run(q) == "done"
    assert f"library/{u.id}/{job['id']}.jpg" in s.objects
    with db.conn().cursor() as cur:
        cur.execute("select image_key, width, height from app.creations where job_id = %s", (job["id"],))
        c = cur.fetchone()
    assert c["image_key"].startswith(f"library/{u.id}/") and c["width"] and c["height"]


def test_worker_skips_finished_jobs(env):
    s, q = env
    u = make_user()
    jobs.create(u, "test-look", upload(s, u), "k")
    assert run(q) == "done"
    assert run(q) == "skipped"


@pytest.mark.parametrize("outcome, code", [("blocked", "blocked"), ("fail", "provider_failed")])
def test_test_hook_failures_fail_and_refund(env, outcome, code):
    s, q = env
    u = make_user()
    job, _ = jobs.create(u, "test-look", upload(s, u), "k", test_outcome=outcome)
    assert run(q) == f"failed:{code}"
    row = job_row(job["id"])
    assert row["status"] == "failed" and row["error_code"] == code and row["refunded"]
    assert balance(u) == (0, 100)


def test_retryable_raises_until_last_attempt(env):
    s, q = env
    u = make_user()
    job, _ = jobs.create(u, "test-look", upload(s, u), "k", test_outcome="retry")
    with pytest.raises(Exception):
        run(q, receive_count=1)
    assert job_row(job["id"])["status"] == "processing"
    assert run(q, receive_count=3) == "failed:provider_unavailable"
    assert balance(u) == (0, 100)


def test_sweeper_fails_stuck_jobs_and_refunds(env):
    s, q = env
    u = make_user()
    job, _ = jobs.create(u, "test-look", upload(s, u), "k")
    with db.conn().cursor() as cur:
        cur.execute("update app.jobs set updated_at = now() - interval '20 minutes' where id = %s", (job["id"],))
    assert sweeper.sweep() == 1
    assert job_row(job["id"])["error_code"] == "timeout" and balance(u) == (0, 100)


def test_gemini_guard_fake_mode_never_reaches_gemini(env, monkeypatch):
    s, q = env
    calls = []
    monkeypatch.setattr(gemini.GeminiProvider, "__init__", lambda self: calls.append("init"))
    monkeypatch.setattr(gemini.GeminiProvider, "generate", lambda *a, **k: calls.append("generate"))
    u = make_user()
    job, _ = jobs.create(u, "gemini-look", upload(s, u), "k")
    assert run(q) == "done"
    assert job_row(job["id"])["provider"] == "fake" and calls == []
    from lumo.providers import get_provider
    assert get_provider("gemini").name == "fake"   # asking for gemini in fake mode still gets fake
    with pytest.raises(gemini.GeminiDisabled):
        monkeypatch.undo()
        gemini.GeminiProvider()
