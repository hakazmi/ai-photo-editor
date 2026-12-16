"""B4 rules: input deleted when a job ends, 3-day results (expired, no refund), undelivered list, result deletion,
the cloud-library switch, AI consent, last_seen, and the daily cleanup (never deleting paying users)."""
import pytest
from fastapi.testclient import TestClient

from lumo import account, api, auth, cleanup, config, credits, db, jobs, library, sweeper, worker
from lumo.errors import APIError
from helpers import make_user, upload


def run(q, receive_count=1):
    return worker.process(q.messages[-1], receive_count)


def status(job_id):
    with db.conn().cursor() as cur:
        cur.execute("select status, error_code, refunded from app.jobs where id = %s", (job_id,))
        return cur.fetchone()


def purchased(user):
    with db.conn().transaction(), db.conn().cursor() as cur:
        return credits.lock_profile(cur, user.id)["purchased_credits"]


# ── 1. Storage and deletion ───────────────────────────────────────────────────────────────────────────────────

def test_input_deleted_when_job_is_done(env):
    s, q = env
    u = make_user()
    key = upload(s, u)
    jobs.create(u, "test-look", key, "k")
    assert run(q) == "done"
    assert key not in s.objects


@pytest.mark.parametrize("outcome", ["blocked", "fail"])
def test_input_deleted_when_job_fails(env, outcome):
    s, q = env
    u = make_user()
    key = upload(s, u)
    jobs.create(u, "test-look", key, "k", test_outcome=outcome)
    assert run(q).startswith("failed:")
    assert key not in s.objects


def test_retry_keeps_input_until_the_last_attempt(env):
    s, q = env
    u = make_user()
    key = upload(s, u)
    jobs.create(u, "test-look", key, "k", test_outcome="retry")
    with pytest.raises(Exception):
        run(q, receive_count=1)
    assert key in s.objects, "the next attempt needs it"
    assert run(q, receive_count=3) == "failed:provider_unavailable"
    assert key not in s.objects


def test_sweeper_failure_deletes_input(env):
    s, _ = env
    u = make_user()
    key = upload(s, u)
    job, _ = jobs.create(u, "test-look", key, "k")
    with db.conn().cursor() as cur:
        cur.execute("update app.jobs set updated_at = now() - interval '20 minutes' where id = %s", (job["id"],))
    assert sweeper.sweep() == 1
    assert key not in s.objects


def test_expired_result_marks_job_expired_without_refund(env):
    s, q = env
    u = make_user()
    job, _ = jobs.create(u, "test-look", upload(s, u), "k")
    run(q)
    before = purchased(u)
    s.delete(f"results/{u.id}/{job['id']}.jpg")   # the 3-day lifecycle rule ran
    out = jobs.view(u, jobs.get(u, str(job["id"])))
    assert out["status"] == "expired" and out["error_code"] == "expired" and "result_url" not in out
    row = status(job["id"])
    assert row["status"] == "expired" and not row["refunded"]
    assert purchased(u) == before == 99


def test_undelivered_lists_recent_done_jobs_with_results(env):
    s, q = env
    u, other = make_user(), make_user()
    a, _ = jobs.create(u, "test-look", upload(s, u), "a")
    run(q)
    b, _ = jobs.create(u, "test-look", upload(s, u), "b")
    run(q)
    old, _ = jobs.create(u, "test-look", upload(s, u), "old")
    run(q)
    gone, _ = jobs.create(u, "test-look", upload(s, u), "gone")
    run(q)
    jobs.create(other, "test-look", upload(s, other), "x")
    run(q)
    with db.conn().cursor() as cur:
        cur.execute("update app.jobs set finished_at = now() - interval '4 days' where id = %s", (old["id"],))
    s.delete(f"results/{u.id}/{gone['id']}.jpg")
    listed = jobs.undelivered(u)
    assert {j["job_id"] for j in listed} == {str(a["id"]), str(b["id"])}
    assert all(j["result_url"] for j in listed)
    assert status(gone["id"])["status"] == "expired"
    assert listed == jobs.undelivered(u), "listing (or downloading) deletes nothing"


def test_delete_results_removes_objects_and_hides_jobs_but_keeps_running_ones(env):
    s, q = env
    u = make_user()
    done, _ = jobs.create(u, "test-look", upload(s, u), "done")
    run(q)
    stray = upload(s, u)   # an upload that never became a job
    running_key = upload(s, u)
    running, _ = jobs.create(u, "test-look", running_key, "running")
    out = jobs.delete_results(u)
    assert out["jobs_marked"] == 1
    assert status(done["id"])["status"] == "deleted" and jobs.undelivered(u) == []
    assert not any(k.startswith(f"results/{u.id}/") for k in s.objects) and stray not in s.objects
    assert running_key in s.objects and status(running["id"])["status"] == "queued"


def test_delete_results_with_active_stops_and_refunds_running_jobs(env):
    s, q = env
    u = make_user()
    running, _ = jobs.create(u, "test-look", upload(s, u), "running")
    assert purchased(u) == 99
    jobs.delete_results(u, include_active=True)
    row = status(running["id"])
    assert row["status"] == "deleted" and row["refunded"] and purchased(u) == 100
    assert not any(k.startswith(f"inputs/{u.id}/") for k in s.objects)
    assert run(q) == "skipped", "the worker doesn't make a deleted job"
    assert not any(k.startswith(f"results/{u.id}/") for k in s.objects)


def test_delete_one_result(env):
    s, q = env
    u = make_user()
    job, _ = jobs.create(u, "test-look", upload(s, u), "k")
    running, _ = jobs.create(u, "test-look", upload(s, u), "r")
    worker.process({"job_id": str(job["id"])})
    assert jobs.delete_result(u, str(job["id"])) == {"deleted": True}
    assert f"results/{u.id}/{job['id']}.jpg" not in s.objects and status(job["id"])["status"] == "deleted"
    with pytest.raises(APIError) as e:
        jobs.delete_result(u, str(running["id"]))
    assert e.value.status == 409
    with pytest.raises(APIError) as e:
        jobs.delete_result(make_user(), str(job["id"]))
    assert e.value.status == 404, "owner only"


# ── 2. Cloud library off ──────────────────────────────────────────────────────────────────────────────────────

@pytest.fixture()
def library_off(monkeypatch):
    monkeypatch.setattr(config, "CLOUD_LIBRARY_ENABLED", False)


def test_library_off_worker_writes_no_library(env, library_off):
    s, q = env
    u = make_user(is_guest=False)
    job, _ = jobs.create(u, "test-look", upload(s, u), "k")
    assert run(q) == "done"
    assert not any(k.startswith("library/") for k in s.objects)
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from app.creations")
        assert cur.fetchone()["n"] == 0
    assert jobs.view(u, jobs.get(u, str(job["id"])))["result_url"].startswith(f"https://s3.test/results/{u.id}/")


def test_library_off_endpoints_404_and_linked_skips_promote(env, library_off):
    s, q = env
    u = make_user(is_guest=False)
    jobs.create(u, "test-look", upload(s, u), "k")
    run(q)
    for call in (lambda: library.list_creations(u, None, 20),
                 lambda: library.delete_creation(u, "00000000-0000-0000-0000-000000000000"),
                 lambda: library.import_creation(u, upload(s, u), "test-look", None, "phone-1")):
        with pytest.raises(APIError) as e:
            call()
        assert (e.value.status, e.value.code) == (404, "feature_disabled")
    assert library.promote_recent(u) == 0


def test_library_off_api(env, library_off, monkeypatch):
    u = make_user(is_guest=False)
    monkeypatch.setattr(auth, "verify", lambda token, **_: u)
    c = TestClient(api.app)
    h = {"Authorization": "Bearer x"}
    r = c.get("/v1/creations", headers=h)
    assert r.status_code == 404 and r.json()["error"]["code"] == "feature_disabled"
    assert c.post("/v1/account/linked", headers=h).json() == {"promoted": 0}


# ── 4. AI consent ─────────────────────────────────────────────────────────────────────────────────────────────

def test_job_without_consent_is_403(env):
    s, q = env
    u = make_user(consent=False)
    with pytest.raises(APIError) as e:
        jobs.create(u, "test-look", upload(s, u), "k")
    assert (e.value.status, e.value.code) == (403, "consent_required")
    assert purchased(u) == 100 and q.messages == []


def test_consent_endpoints(env, monkeypatch):
    s, _ = env
    u = make_user(consent=False)
    monkeypatch.setattr(auth, "verify", lambda token, **_: u)
    c = TestClient(api.app)
    h = {"Authorization": "Bearer x"}
    assert c.get("/v1/me", headers=h).json()["ai_consent_version"] is None
    body = {"look_id": "test-look", "input_key": upload(s, u), "idempotency_key": "k"}
    r = c.post("/v1/jobs", json=body, headers=h)
    assert r.status_code == 403 and r.json()["error"]["code"] == "consent_required"
    me = c.put("/v1/me/consent", json={"version": 1}, headers=h).json()
    assert me["ai_consent_version"] == 1 and me["ai_consent_at"]
    assert c.post("/v1/jobs", json=body, headers=h).status_code == 201
    me = c.delete("/v1/me/consent", headers=h).json()
    assert me["ai_consent_version"] is None and me["ai_consent_at"] is None
    body2 = {**body, "input_key": upload(s, u), "idempotency_key": "k2"}
    assert c.post("/v1/jobs", json=body2, headers=h).status_code == 403


# ── 3. Activity and daily cleanup ─────────────────────────────────────────────────────────────────────────────

def last_seen(user):
    with db.conn().cursor() as cur:
        cur.execute("select last_seen_at from app.profiles where user_id = %s", (user.id,))
        return cur.fetchone()["last_seen_at"]


def test_last_seen_written_at_most_once_an_hour(env):
    u = make_user()
    with db.conn().cursor() as cur:
        cur.execute("update app.profiles set last_seen_at = now() - interval '2 hours' where user_id = %s", (u.id,))
    api._last_seen.pop(u.id, None)
    api.touch_last_seen(u.id)
    first = last_seen(u)
    with db.conn().cursor() as cur:
        cur.execute("update app.profiles set last_seen_at = now() - interval '30 minutes' where user_id = %s", (u.id,))
    api._last_seen.pop(u.id, None)
    api.touch_last_seen(u.id)
    assert last_seen(u) < first, "within the hour: not written again"


def idle(user, days, purchased_credits=0, tier="none", tier_days=None):
    with db.conn().cursor() as cur:
        cur.execute("update app.profiles set last_seen_at = now() - make_interval(days => %s), purchased_credits = %s, "
                    "tier = %s, tier_expires_at = case when %s::int is null then null "
                    "else now() + make_interval(days => %s::int) end where user_id = %s",
                    (days, purchased_credits, tier, tier_days, tier_days, user.id))


def exists(user):
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from auth.users where id = %s", (user.id,))
        return cur.fetchone()["n"] == 1


@pytest.fixture()
def people(env, monkeypatch):
    revoked = []
    monkeypatch.setattr(account.apple, "revoke_for_user", lambda cur, uid: revoked.append(uid) or True)
    p = {
        "idle_guest": make_user(), "recent_guest": make_user(), "paying_guest": make_user(),
        "idle_user": make_user(is_guest=False), "recent_user": make_user(is_guest=False),
        "plan_user": make_user(is_guest=False), "expired_plan_user": make_user(is_guest=False),
    }
    idle(p["idle_guest"], 91)
    idle(p["recent_guest"], 30)
    idle(p["paying_guest"], 400, purchased_credits=5)
    idle(p["idle_user"], 366)
    idle(p["recent_user"], 200)
    idle(p["plan_user"], 400, tier="gold", tier_days=3)
    idle(p["expired_plan_user"], 400, tier="plus", tier_days=-10)
    p["revoked"] = revoked
    return p


def test_cleanup_dry_run_counts_and_deletes_nothing(people):
    counts = cleanup.run(dry_run=True)
    assert (counts["guests"], counts["users"]) == (1, 2)
    assert counts["kept_paying_guests"] == 1 and counts["kept_paying_users"] == 1
    assert all(exists(u) for k, u in people.items() if k != "revoked")
    assert people["revoked"] == []


def test_cleanup_deletes_inactive_but_never_paying_users(people):
    counts = cleanup.run(dry_run=False)
    assert (counts["guests"], counts["users"]) == (1, 2)
    gone = {k for k, u in people.items() if k != "revoked" and not exists(u)}
    assert gone == {"idle_guest", "idle_user", "expired_plan_user"}
    assert set(people["revoked"]) == {people["idle_user"].id, people["expired_plan_user"].id, people["idle_guest"].id}


def test_cleanup_deletes_old_job_records_but_keeps_the_ledger(env):
    s, q = env
    u = make_user()
    job, _ = jobs.create(u, "test-look", upload(s, u), "k")
    run(q)
    with db.conn().cursor() as cur:
        cur.execute("update app.jobs set created_at = now() - interval '91 days' where id = %s", (job["id"],))
    assert cleanup.run(dry_run=True)["jobs"] == 1 and status(job["id"])
    assert cleanup.run(dry_run=False)["jobs"] == 1 and status(job["id"]) is None
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from app.credit_ledger where ref = %s", (f"spend:{job['id']}",))
        assert cur.fetchone()["n"] == 1
