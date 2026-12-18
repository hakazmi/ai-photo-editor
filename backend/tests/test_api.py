"""HTTP layer: error shape, auth, guest 403, dev endpoints, owner-only jobs, no look listing."""
import pytest
from fastapi.testclient import TestClient

from lumo import api, auth
from helpers import make_user, upload


@pytest.fixture()
def client(env, monkeypatch):
    users = {}
    monkeypatch.setattr(auth, "verify", lambda token, **_: users[token])
    c = TestClient(api.app)
    c.users = users
    return c


def bearer(client, user):
    client.users[user.id] = user
    return {"Authorization": f"Bearer {user.id}"}


def test_health_and_error_shape(client):
    assert client.get("/v1/health").json() == {"ok": True}
    r = client.get("/v1/me")
    assert r.status_code == 401 and r.json()["error"]["code"] == "unauthorized"
    r = client.get("/v1/nope", headers=bearer(client, make_user()))
    assert r.status_code == 404 and set(r.json()["error"]) == {"code", "message"}


def test_me_for_fresh_guest(client):
    r = client.get("/v1/me", headers=bearer(client, make_user())).json()
    assert r["is_guest"] and r["purchased_credits"] == 100 and r["total_credits"] == 100 and r["tier"] == "none"


def test_dev_tier_gold_gives_10_daily_now(client):
    h = bearer(client, make_user())
    r = client.post("/v1/dev/tier", json={"tier": "gold", "days": 7}, headers=h).json()
    assert r["tier"] == "gold" and r["daily_credits"] == 10
    r = client.post("/v1/dev/credits", json={"purchased": 0}, headers=h).json()
    assert r["purchased_credits"] == 0 and r["daily_credits"] == 10


def test_dev_credits_can_mark_the_starter_pack_used(client):
    h = bearer(client, make_user())
    assert client.get("/v1/me", headers=h).json()["starter_pack_eligible"] is True
    r = client.post("/v1/dev/credits", json={"purchased": 105, "starter_pack_used": True}, headers=h).json()
    assert r["purchased_credits"] == 105 and r["starter_pack_eligible"] is False
    r = client.post("/v1/dev/credits", json={"purchased": 100}, headers=h).json()
    assert r["starter_pack_eligible"] is False, "omitted: unchanged"


def test_jobs_owner_only_and_402(client, env):
    s, _ = env
    a, b = make_user(), make_user()
    ha, hb = bearer(client, a), bearer(client, b)
    r = client.post("/v1/jobs", json={"look_id": "test-look", "input_key": upload(s, a), "idempotency_key": "x"},
                    headers=ha)
    assert r.status_code == 201
    job_id = r.json()["job_id"]
    assert client.get(f"/v1/jobs/{job_id}", headers=ha).status_code == 200
    assert client.get(f"/v1/jobs/{job_id}", headers=hb).status_code == 404
    client.post("/v1/dev/credits", json={"purchased": 0}, headers=ha)
    r = client.post("/v1/jobs", json={"look_id": "test-look", "input_key": upload(s, a), "idempotency_key": "y"},
                    headers=ha)
    assert r.status_code == 402 and r.json()["error"]["code"] == "insufficient_credits"


def test_guest_creations_403(client):
    r = client.get("/v1/creations", headers=bearer(client, make_user()))
    assert r.status_code == 403 and r.json()["error"]["code"] == "guest_no_cloud"


def test_unknown_look_and_bad_body(client, env):
    s, _ = env
    u = make_user()
    h = bearer(client, u)
    r = client.post("/v1/jobs", json={"look_id": "nope", "input_key": upload(s, u), "idempotency_key": "z"}, headers=h)
    assert r.status_code == 404
    assert client.post("/v1/jobs", json={"look_id": "x"}, headers=h).json()["error"]["code"] == "bad_request"


def test_no_prompt_text_in_any_response(client, env):
    s, _ = env
    u = make_user()
    h = bearer(client, u)
    bodies = [client.get("/v1/me", headers=h).text,
              client.post("/v1/jobs", json={"look_id": "test-look", "input_key": upload(s, u),
                                            "idempotency_key": "p"}, headers=h).text]
    assert not any("test prompt" in b for b in bodies)


def test_session_replaced_event_logs_a_count_only(client, caplog):
    import logging
    u = make_user()
    with caplog.at_level(logging.INFO, logger="lumo.api"):
        r = client.post("/v1/events/session-replaced", json={"reason": "invalid_session"}, headers=bearer(client, u))
    assert r.status_code == 200 and r.json() == {"ok": True}
    lines = [rec.getMessage() for rec in caplog.records if "session_replaced" in rec.getMessage()]
    assert lines == ['{"event": "session_replaced", "reason": "invalid_session", "guest": true}']
    assert u.id not in lines[0], "no user ids in the log"
    bad = client.post("/v1/events/session-replaced", json={"reason": "anything"}, headers=bearer(client, u))
    assert bad.status_code == 400


def test_download_failed_event_logs_status_and_error_type_only(client, caplog):
    import logging
    u = make_user()
    h = bearer(client, u)
    with caplog.at_level(logging.INFO, logger="lumo.api"):
        assert client.post("/v1/events/download-failed", json={"status": 403, "error": "http"}, headers=h).json() == {"ok": True}
        assert client.post("/v1/events/download-failed", json={"error": "network:-1009"}, headers=h).status_code == 200
    lines = [rec.getMessage() for rec in caplog.records if "download_failed" in rec.getMessage()]
    assert lines == ['{"event": "download_failed", "status": 403, "error": "http"}',
                     '{"event": "download_failed", "status": null, "error": "network:-1009"}']
    for bad in ({"error": "https://bucket/results/x.jpg"}, {"error": "http", "status": 9000}, {"error": ""}):
        assert client.post("/v1/events/download-failed", json=bad, headers=h).status_code == 400
