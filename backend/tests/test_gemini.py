"""B6: the real Gemini path with HTTP mocked (no calls leave the machine): request body (with and without a
reference), response parsing (image, thought parts, blocked, no image, HTTP errors, timeout), cost from
usageMetadata, the worker's fail/retry rules in gemini mode, the dev allowlist and the global daily job cap."""
import base64
import io
import json
import socket
import urllib.error

import pytest
from fastapi.testclient import TestClient

from lumo import api, auth, catalog, config, credits, db, jobs, worker
from lumo.errors import APIError
from lumo.providers import gemini, get_provider, request as provider_request
from lumo.providers.base import Blocked, ProviderFailed, Retryable
from helpers import make_user, small_jpeg, upload

PNG = base64.b64encode(small_jpeg(64, 64)).decode()


class FakeHTTP:
    """Stands in for urllib.request.urlopen inside gemini.py: records requests, replays responses."""
    def __init__(self, *replies):
        self.replies = list(replies)
        self.requests = []

    def __call__(self, req, timeout=None):
        self.requests.append({"url": req.full_url, "headers": dict(req.header_items()),
                              "body": json.loads(req.data), "timeout": timeout})
        reply = self.replies.pop(0)
        if isinstance(reply, BaseException):
            raise reply
        return _Response(reply)


class _Response(io.BytesIO):
    status = 200

    def __init__(self, payload):
        super().__init__(json.dumps(payload).encode())

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False


def image_reply(**usage):
    return {"candidates": [{"finishReason": "STOP", "content": {"parts": [
        {"text": "thinking...", "thought": True},
        {"inlineData": {"mimeType": "image/png", "data": base64.b64encode(b"thought-image").decode()}, "thought": True},
        {"inlineData": {"mimeType": "image/png", "data": PNG}}]}}],
        "usageMetadata": usage or {"promptTokenCount": 1000, "candidatesTokenCount": 1290, "thoughtsTokenCount": 200,
                                   "candidatesTokensDetails": [{"modality": "IMAGE", "tokenCount": 1290}]}}


def http_error(code):
    return urllib.error.HTTPError("https://x", code, "err", {}, io.BytesIO(b"{}"))


@pytest.fixture()
def gemini_mode(monkeypatch):
    monkeypatch.setattr(config, "IMAGE_PROVIDER_MODE", "gemini")
    real_secret = config.secret
    monkeypatch.setattr(config, "secret", lambda name: "test-key" if name == "gemini_api_key" else real_secret(name))


def install(monkeypatch, http):
    monkeypatch.setattr(gemini.urllib.request, "urlopen", http)
    return http


# ── Request body ─────────────────────────────────────────────────────────────────────────────────────────────

def test_body_without_and_with_a_reference(env):
    look, ref_look = catalog.get("test-look"), catalog.get("ref-look")
    photo, ref = small_jpeg(1200, 1600), small_jpeg(10, 10)
    plain = gemini.body(provider_request.build(look, "women", photo, 1200, 1600, []))
    parts = plain["contents"][0]["parts"]
    assert len(parts) == 2 and "inlineData" in parts[0] and "text" in parts[1]
    assert parts[0]["inlineData"]["mimeType"] == "image/jpeg"
    assert base64.b64decode(parts[0]["inlineData"]["data"]) == photo
    assert plain["generationConfig"] == {"responseModalities": ["IMAGE"],
                                         "imageConfig": {"aspectRatio": "3:4", "imageSize": "2K"}}
    with_ref = gemini.body(provider_request.build(ref_look, "men", photo, 1200, 1600, [ref]))
    parts = with_ref["contents"][0]["parts"]
    assert [list(p)[0] for p in parts] == ["inlineData", "inlineData", "text"], "photo, reference, prompt"
    assert base64.b64decode(parts[1]["inlineData"]["data"]) == ref
    assert parts[2]["text"] == ref_look.prompt("men")


def test_provider_sends_the_api_model_key_header_and_90s_timeout(env, gemini_mode, monkeypatch):
    http = install(monkeypatch, FakeHTTP(image_reply()))
    look = catalog.get("ref-look")
    req = provider_request.build(look, "women", small_jpeg(), 300, 400, [small_jpeg(10, 10)])
    result = gemini.GeminiProvider().generate(req)
    sent = http.requests[0]
    assert sent["url"].endswith("/models/gemini-nano-banana-3:generateContent")
    assert sent["headers"].get("X-goog-api-key") == "test-key" and sent["timeout"] == 90
    assert result.data == base64.b64decode(PNG), "the real image, not the thought image"


# ── Response parsing ─────────────────────────────────────────────────────────────────────────────────────────

@pytest.mark.parametrize("payload", [
    {"promptFeedback": {"blockReason": "SAFETY"}},
    {"promptFeedback": {"blockReason": "PROHIBITED_CONTENT"}},
    {"candidates": [{"finishReason": "IMAGE_SAFETY", "content": {"parts": []}}]},
    {"candidates": [{"finishReason": "IMAGE_PROHIBITED_CONTENT"}]},
    {"candidates": [{"finishReason": "NO_IMAGE", "content": {"parts": [{"text": "sorry"}]}}]},
    {"candidates": [{"finishReason": "STOP", "content": {"parts": [{"text": "only text"}]}}]},
    {"candidates": []},
])
def test_safety_blocks_and_missing_images_are_blocked(payload):
    with pytest.raises(Blocked):
        gemini.parse(payload)


@pytest.mark.parametrize("error, kind", [
    (http_error(429), Retryable), (http_error(500), Retryable), (http_error(503), Retryable),
    (http_error(400), ProviderFailed), (http_error(403), ProviderFailed),
    (socket.timeout(), Retryable), (TimeoutError(), Retryable), (urllib.error.URLError("down"), Retryable),
])
def test_http_errors_and_timeouts(env, gemini_mode, monkeypatch, error, kind):
    install(monkeypatch, FakeHTTP(error))
    req = provider_request.build(catalog.get("test-look"), "women", small_jpeg(), 300, 400, [])
    with pytest.raises(kind):
        gemini.GeminiProvider().generate(req)


def test_cost_from_usage_metadata():
    payload = {"usageMetadata": {"promptTokenCount": 1000, "candidatesTokenCount": 1400, "thoughtsTokenCount": 200,
                                 "candidatesTokensDetails": [{"modality": "IMAGE", "tokenCount": 1290},
                                                             {"modality": "TEXT", "tokenCount": 110}]}}
    u = gemini.usage(payload, "gemini-nano-banana-2.1")
    assert (u.input_tokens, u.output_tokens, u.thinking_tokens) == (1000, 1400, 200)
    assert u.est_cost_usd == pytest.approx((1000 * 1.5 + (110 + 200) * 7.5 + 1290 * 30) / 1e6)
    no_details = gemini.usage({"usageMetadata": {"promptTokenCount": 100, "candidatesTokenCount": 1000}},
                              "gemini-nano-banana-3")
    assert no_details.est_cost_usd == pytest.approx((100 * 1.5 + 1000 * 30) / 1e6), "all output priced as image"
    assert gemini.API_MODELS == {"gemini-nano-banana-2.1": "gemini-nano-banana-2.1",
                                 "gemini-nano-banana-3": "gemini-nano-banana-3"}


# ── Worker in gemini mode ────────────────────────────────────────────────────────────────────────────────────

def _job(env, look="test-look"):
    s, q = env
    u = make_user()
    job, _ = jobs.create(u, look, upload(s, u), "k")
    return u, job, q


def _row(job_id):
    with db.conn().cursor() as cur:
        cur.execute("select status, error_code, refunded, provider, input_tokens, est_cost_usd from app.jobs "
                    "where id = %s", (job_id,))
        return cur.fetchone()


def _purchased(u):
    with db.conn().transaction(), db.conn().cursor() as cur:
        return credits.lock_profile(cur, u.id)["purchased_credits"]


def test_worker_saves_the_result_and_the_estimated_cost(env, gemini_mode, monkeypatch):
    install(monkeypatch, FakeHTTP(image_reply()))
    u, job, q = _job(env)
    assert get_provider().name == "gemini"
    assert worker.process(q.messages[-1]) == "done"
    row = _row(job["id"])
    assert row["status"] == "done" and row["provider"] == "gemini" and row["input_tokens"] == 1000
    assert float(row["est_cost_usd"]) == pytest.approx((1000 * 1.5 + 200 * 7.5 + 1290 * 30) / 1e6)


def test_worker_blocked_refunds_without_retry(env, gemini_mode, monkeypatch):
    http = install(monkeypatch, FakeHTTP({"candidates": [{"finishReason": "IMAGE_SAFETY"}]}))
    u, job, q = _job(env)
    assert worker.process(q.messages[-1]) == "failed:blocked"
    assert _row(job["id"])["refunded"] and _purchased(u) == 100 and len(http.requests) == 1


def test_worker_retries_429_and_5xx_then_fails_on_the_third_attempt(env, gemini_mode, monkeypatch):
    install(monkeypatch, FakeHTTP(http_error(429), http_error(503), http_error(500)))
    u, job, q = _job(env)
    for attempt in (1, 2):
        with pytest.raises(Retryable):
            worker.process(q.messages[-1], receive_count=attempt)
        assert _row(job["id"])["status"] == "processing"
    assert worker.process(q.messages[-1], receive_count=3) == "failed:provider_unavailable"
    assert _row(job["id"])["refunded"] and _purchased(u) == 100


# ── Dev allowlist ────────────────────────────────────────────────────────────────────────────────────────────

def test_dev_endpoints_answer_only_allowlisted_users(env, monkeypatch):
    allowed, other = make_user(), make_user()
    users = {allowed.id: allowed, other.id: other}
    monkeypatch.setattr(auth, "verify", lambda token, **_: users[token])
    monkeypatch.setattr(config, "dev_user_ids", lambda: {allowed.id})
    c = TestClient(api.app)
    ok = c.post("/v1/dev/credits", json={"purchased": 5}, headers={"Authorization": f"Bearer {allowed.id}"})
    assert ok.status_code == 200 and ok.json()["purchased_credits"] == 5
    for path, body in (("/v1/dev/credits", {"purchased": 5}), ("/v1/dev/tier", {"tier": "gold"})):
        r = c.post(path, json=body, headers={"Authorization": f"Bearer {other.id}"})
        assert r.status_code == 404 and r.json()["error"]["code"] == "not_found"
    monkeypatch.setattr(config, "dev_user_ids", lambda: set())
    assert c.post("/v1/dev/credits", json={"purchased": 5},
                  headers={"Authorization": f"Bearer {allowed.id}"}).status_code == 404, "empty list: nobody"


DEV_CALLS = (("post", "/v1/dev/credits", {"purchased": 5}), ("post", "/v1/dev/tier", {"tier": "gold"}),
             ("get", "/v1/dev/jobs/00000000-0000-0000-0000-000000000000/request-shape", None))


def test_dev_endpoints_work_with_test_mode_for_allowlisted_users(env, monkeypatch):
    allowed = make_user()
    monkeypatch.setattr(auth, "verify", lambda token, **_: allowed)
    monkeypatch.setattr(config, "dev_user_ids", lambda: {allowed.id})
    monkeypatch.setattr(config, "TEST_MODE", True)
    c, h = TestClient(api.app), {"Authorization": f"Bearer {allowed.id}"}
    assert c.post("/v1/dev/credits", json={"purchased": 7}, headers=h).json()["purchased_credits"] == 7
    assert c.post("/v1/dev/tier", json={"tier": "plus", "days": 3}, headers=h).status_code == 200


def test_dev_endpoints_are_404_without_test_mode_even_for_allowlisted_or_anonymous(env, monkeypatch):
    allowed = make_user()
    monkeypatch.setattr(auth, "verify", lambda token, **_: allowed)
    monkeypatch.setattr(config, "dev_user_ids", lambda: {allowed.id})
    monkeypatch.setattr(config, "TEST_MODE", False)
    c = TestClient(api.app)
    for headers in ({"Authorization": f"Bearer {allowed.id}"}, {}):   # allowlisted user, and no token at all
        for method, path, body in DEV_CALLS:
            r = c.request(method, path, json=body, headers=headers)
            assert r.status_code == 404 and r.json()["error"]["code"] == "not_found", (path, headers)
    assert _purchased(allowed) != 5, "nothing changed"


def test_dev_allowlist_reads_ssm_and_is_empty_when_missing(monkeypatch):
    monkeypatch.undo()   # the real config.dev_user_ids
    monkeypatch.setattr(config, "secret", lambda name: " a , b,,c ")
    assert config.dev_user_ids() == {"a", "b", "c"}

    def missing(name):
        raise KeyError(name)
    monkeypatch.setattr(config, "secret", missing)
    assert config.dev_user_ids() == set()


# ── Global daily cap ─────────────────────────────────────────────────────────────────────────────────────────

def test_daily_cap_stops_new_real_jobs_without_spending(env, gemini_mode, monkeypatch):
    s, q = env
    monkeypatch.setattr(config, "GLOBAL_DAILY_JOB_CAP", 3)
    a = make_user()
    for i in range(3):
        jobs.create(a, "test-look", upload(s, a), f"k{i}")
    b = make_user()
    with pytest.raises(APIError) as e:
        jobs.create(b, "test-look", upload(s, b), "x")
    assert (e.value.status, e.value.code) == (503, "daily_capacity_reached")
    assert _purchased(b) == 100 and len(q.messages) == 3, "nothing spent, nothing queued"
    with db.conn().cursor() as cur:   # yesterday's jobs don't count
        cur.execute("update app.jobs set created_at = now() - interval '1 day'")
    jobs.create(b, "test-look", upload(s, b), "y")


def test_daily_cap_ignores_fake_jobs(env, monkeypatch):
    s, q = env
    monkeypatch.setattr(config, "GLOBAL_DAILY_JOB_CAP", 1)
    u = make_user()
    for i in range(3):
        jobs.create(u, "test-look", upload(s, u), f"k{i}")
    assert len(q.messages) == 3
