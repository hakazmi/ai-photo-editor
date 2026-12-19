"""RevenueCat webhook: auth, environment filter, idempotency, every event type, daily grant, spend order and
refund-to-source with webhook-made plans. Fake events only (no network, no Gemini)."""
from datetime import datetime, timedelta, timezone
import uuid

import pytest
from fastapi.testclient import TestClient

from lumo import api, config, credits, db, jobs, revenuecat, sweeper
from helpers import make_user, upload

AUTH = "test-webhook-auth-value"
NOW = datetime.now(timezone.utc)


@pytest.fixture()
def rc(env, monkeypatch):
    real = config.secret
    monkeypatch.setattr(config, "secret", lambda name: AUTH if name == "revenuecat_webhook_auth" else real(name))
    monkeypatch.setattr(config, "REVENUECAT_ENVIRONMENTS", {"SANDBOX"})
    return TestClient(api.app)


def ms(dt):
    return int(dt.timestamp() * 1000)


def event(user, etype, product=None, *, eid=None, env="SANDBOX", days=7, at=None, **extra):
    ev = {"id": eid or str(uuid.uuid4()), "type": etype, "app_user_id": user if isinstance(user, str) else user.id,
          "environment": env, "event_timestamp_ms": ms(at or NOW), "transaction_id": str(uuid.uuid4())}
    if product:
        ev["product_id"] = product
    if etype in revenuecat.SUBSCRIPTION_ON or etype == "PRODUCT_CHANGE":
        ev["expiration_at_ms"] = ms(NOW + timedelta(days=days))
        ev["period_type"] = "NORMAL"
    ev.update(extra)
    return {"api_version": "1.0", "event": ev}


def post(client, body, auth=AUTH):
    r = client.post("/v1/webhooks/revenuecat", json=body, headers={"Authorization": auth} if auth else {})
    return r.status_code, r.json()


def send(client, body):
    status, data = post(client, body)
    assert status == 200, data
    return data["result"]


def profile(user):
    with db.conn().transaction(), db.conn().cursor() as cur:
        return credits.lock_profile(cur, user.id)


def state(user):
    p = profile(user)
    return p["tier"], p["daily_credits"], p["purchased_credits"]


def paying_user():
    u = make_user()
    with db.conn().cursor() as cur:
        cur.execute("update app.profiles set purchased_credits = 0 where user_id = %s", (u.id,))
    return u


# ── Auth, environment, idempotency ────────────────────────────────────────────────────────────────────────────

def test_wrong_or_missing_auth_is_401_and_changes_nothing(rc):
    u = paying_user()
    body = event(u, "NON_RENEWING_PURCHASE", "lumo_pack_40")
    assert post(rc, body, auth="wrong")[0] == 401
    assert post(rc, body, auth=None)[0] == 401
    assert post(rc, body, auth="Bearer " + AUTH)[0] == 401
    assert state(u) == ("none", 0, 0)


def test_missing_ssm_secret_rejects_everyone(rc, monkeypatch):
    def boom(name):
        raise RuntimeError("ParameterNotFound")
    monkeypatch.setattr(config, "secret", boom)
    assert post(rc, event(paying_user(), "TEST"))[0] == 401


def test_other_environment_is_ignored_with_200(rc):
    u = paying_user()
    assert send(rc, event(u, "NON_RENEWING_PURCHASE", "lumo_pack_40", env="PRODUCTION")) == "ignored_environment"
    assert state(u) == ("none", 0, 0)


def test_same_event_twice_grants_once(rc):
    u = paying_user()
    body = event(u, "NON_RENEWING_PURCHASE", "lumo_pack_40")
    assert send(rc, body) == "credits_granted"
    assert send(rc, body) == "duplicate"
    assert state(u) == ("none", 0, 40)
    with db.conn().cursor() as cur:
        cur.execute("select result from app.revenuecat_events where event_id = %s", (body["event"]["id"],))
        assert cur.fetchone()["result"] == "credits_granted"


def test_same_transaction_under_another_event_id_grants_once(rc):
    u = paying_user()
    a = event(u, "NON_RENEWING_PURCHASE", "lumo_pack_40")
    b = event(u, "NON_RENEWING_PURCHASE", "lumo_pack_40", transaction_id=a["event"]["transaction_id"])
    assert send(rc, a) == "credits_granted" and send(rc, b) == "duplicate_transaction"
    assert state(u)[2] == 40


def test_unknown_user_is_stored_with_200(rc):
    assert send(rc, event(str(uuid.uuid4()), "NON_RENEWING_PURCHASE", "lumo_pack_40")) == "unknown_user"
    assert send(rc, event("$RCAnonymousID:abc", "NON_RENEWING_PURCHASE", "lumo_pack_40")) == "unknown_user"


def test_user_found_through_alias(rc):
    u = paying_user()
    body = event("$RCAnonymousID:abc", "NON_RENEWING_PURCHASE", "lumo_pack_40", aliases=["$RCAnonymousID:abc", u.id])
    assert send(rc, body) == "credits_granted" and state(u)[2] == 40


def test_test_and_unhandled_events(rc):
    u = paying_user()
    assert send(rc, event(u, "TEST")) == "test"
    assert send(rc, event(u, "SUBSCRIBER_ALIAS")) == "unhandled"
    assert send(rc, event(u, "BILLING_ISSUE", "lumo_plus_weekly")) == "billing_issue_logged"
    assert post(rc, {"nope": 1})[1]["result"] == "malformed"


# ── Consumables ───────────────────────────────────────────────────────────────────────────────────────────────

def test_starter_marks_used_and_a_second_starter_is_still_granted(rc):
    u = paying_user()
    assert send(rc, event(u, "NON_RENEWING_PURCHASE", "lumo_starter_5")) == "credits_granted"
    assert profile(u)["starter_pack_used"]
    assert send(rc, event(u, "NON_RENEWING_PURCHASE", "lumo_starter_5")) == "starter_again"
    assert state(u)[2] == 10


def test_consumable_refund_removes_credits_floor_zero(rc):
    u = paying_user()
    buy = event(u, "NON_RENEWING_PURCHASE", "lumo_pack_40")
    send(rc, buy)
    with db.conn().cursor() as cur:   # the user already spent 35 of the 40
        cur.execute("update app.profiles set purchased_credits = 5 where user_id = %s", (u.id,))
    refund = event(u, "CANCELLATION", "lumo_pack_40", cancel_reason="CUSTOMER_SUPPORT",
                   transaction_id=buy["event"]["transaction_id"])
    assert send(rc, refund) == "credits_refunded"
    assert state(u)[2] == 0
    assert send(rc, event(u, "CANCELLATION", "lumo_pack_40", cancel_reason="UNSUBSCRIBE")) == \
        "ignored_consumable_cancellation"


# ── Subscriptions ─────────────────────────────────────────────────────────────────────────────────────────────

def test_initial_purchase_sets_plan_and_grants_today(rc):
    u = paying_user()
    assert send(rc, event(u, "INITIAL_PURCHASE", "lumo_plus_weekly")) == "plan_started"
    p = profile(u)
    assert (p["tier"], p["daily_credits"], p["plan_product_id"], p["plan_will_renew"]) == \
        ("plus", 5, "lumo_plus_weekly", True)
    assert p["tier_expires_at"] > NOW + timedelta(days=6)


def test_renewal_extends_without_regranting_today(rc):
    u = paying_user()
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_plus_weekly"))
    with db.conn().cursor() as cur:
        cur.execute("update app.profiles set daily_credits = 2 where user_id = %s", (u.id,))
    assert send(rc, event(u, "RENEWAL", "lumo_plus_weekly", days=14)) == "plan_updated"
    p = profile(u)
    assert p["daily_credits"] == 2 and p["tier_expires_at"] > NOW + timedelta(days=13)


def test_upgrade_to_gold_applies_now_downgrade_waits_for_renewal(rc):
    u = paying_user()
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_plus_weekly"))
    up = event(u, "PRODUCT_CHANGE", "lumo_plus_weekly", new_product_id="lumo_gold_weekly")
    assert send(rc, up) == "plan_upgraded" and state(u)[:2] == ("gold", 10)
    down = event(u, "PRODUCT_CHANGE", "lumo_gold_weekly", new_product_id="lumo_plus_weekly")
    assert send(rc, down) == "downgrade_scheduled" and state(u)[:2] == ("gold", 10)
    assert send(rc, event(u, "RENEWAL", "lumo_plus_weekly")) == "plan_updated"
    assert state(u)[:2] == ("plus", 5)   # capped at the new allowance


def test_cancellation_keeps_access_refund_ends_it(rc):
    u = paying_user()
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_gold_weekly"))
    assert send(rc, event(u, "CANCELLATION", "lumo_gold_weekly", cancel_reason="UNSUBSCRIBE")) == "auto_renew_off"
    p = profile(u)
    assert (p["tier"], p["daily_credits"], p["plan_will_renew"]) == ("gold", 10, False)
    assert send(rc, event(u, "UNCANCELLATION", "lumo_gold_weekly")) == "plan_updated"
    assert profile(u)["plan_will_renew"]
    assert send(rc, event(u, "CANCELLATION", "lumo_gold_weekly", cancel_reason="CUSTOMER_SUPPORT")) == "plan_refunded"
    assert state(u)[:2] == ("none", 0)


def test_expiration_ends_plan_and_keeps_purchased(rc):
    u = paying_user()
    send(rc, event(u, "NON_RENEWING_PURCHASE", "lumo_pack_40"))
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_plus_weekly"))
    assert send(rc, event(u, "EXPIRATION", "lumo_plus_weekly")) == "plan_expired"
    p = profile(u)
    assert (p["tier"], p["daily_credits"], p["purchased_credits"], p["tier_expires_at"]) == ("none", 0, 40, None)


def test_expiration_of_old_product_after_upgrade_is_ignored(rc):
    u = paying_user()
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_gold_weekly"))
    assert send(rc, event(u, "EXPIRATION", "lumo_plus_weekly")) == "ignored_other_product"
    assert state(u)[0] == "gold"


def test_older_event_than_current_state_is_stale(rc):
    u = paying_user()
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_plus_weekly"))
    assert send(rc, event(u, "EXPIRATION", "lumo_plus_weekly", at=NOW - timedelta(hours=1))) == "stale"
    assert state(u)[0] == "plus"


def test_extended_and_temporary_grant_set_the_plan(rc):
    u = paying_user()
    assert send(rc, event(u, "TEMPORARY_ENTITLEMENT_GRANT", None, entitlement_ids=["gold"])) == "plan_updated"
    assert state(u)[:2] == ("gold", 10)
    assert send(rc, event(u, "SUBSCRIPTION_EXTENDED", "lumo_gold_weekly", days=30)) == "plan_updated"


def test_transfer_moves_plan_and_daily_not_purchased(rc):
    a, b = paying_user(), paying_user()
    send(rc, event(a, "NON_RENEWING_PURCHASE", "lumo_pack_40"))
    send(rc, event(a, "INITIAL_PURCHASE", "lumo_gold_weekly"))
    with db.conn().cursor() as cur:
        cur.execute("update app.profiles set daily_credits = 3 where user_id = %s", (a.id,))
    body = event(b, "TRANSFER", transferred_from=[a.id], transferred_to=[b.id])
    assert send(rc, body) == "transferred"
    assert state(a) == ("none", 0, 40)
    assert state(b) == ("gold", 3, 0)   # today's remaining daily moves; no fresh allowance
    assert profile(b)["plan_product_id"] == "lumo_gold_weekly"


# ── Daily grant, spend order, refunds with webhook plans ──────────────────────────────────────────────────────

def test_daily_grant_once_per_utc_day(rc):
    u = paying_user()
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_plus_weekly"))
    with db.conn().cursor() as cur:
        cur.execute("update app.profiles set daily_credits = 1 where user_id = %s", (u.id,))
    assert state(u)[1] == 1   # same UTC day: no new grant
    with db.conn().cursor() as cur:
        cur.execute("update app.profiles set daily_reset_on = daily_reset_on - 1 where user_id = %s", (u.id,))
    assert state(u)[1] == 5   # next UTC day: reset to the allowance, no rollover
    assert state(u)[1] == 5


def test_job_spends_daily_first_and_failure_refunds_to_the_same_bucket(rc):
    u = paying_user()
    send(rc, event(u, "NON_RENEWING_PURCHASE", "lumo_pack_40"))
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_plus_weekly"))
    from lumo import storage
    job, _ = jobs.create(u, "pricey", upload(storage.storage(), u), "k1")   # cost 3
    assert (job["spent_daily"], job["spent_purchased"]) == (3, 0)
    job2, _ = jobs.create(u, "pricey", upload(storage.storage(), u), "k2")
    assert (job2["spent_daily"], job2["spent_purchased"]) == (2, 1)
    assert state(u)[1:] == (0, 39)
    assert jobs.fail_and_refund(str(job2["id"]), "provider_failed")
    assert state(u)[1:] == (2, 40)
    with db.conn().cursor() as cur:   # the sweeper's path refunds the same way
        cur.execute("update app.jobs set updated_at = now() - interval '1 hour' where id = %s", (job["id"],))
    assert sweeper.sweep() == 1
    assert state(u)[1:] == (5, 40)


def test_me_returns_plan_fields_and_keeps_old_ones(rc, monkeypatch):
    from lumo import auth
    u = paying_user()
    monkeypatch.setattr(auth, "verify", lambda token, **_: u)
    send(rc, event(u, "INITIAL_PURCHASE", "lumo_gold_weekly"))
    send(rc, event(u, "NON_RENEWING_PURCHASE", "lumo_starter_5"))
    r = rc.get("/v1/me", headers={"Authorization": "Bearer x"}).json()
    assert (r["plan"], r["will_renew"], r["daily_credits"], r["purchased_credits"], r["total"]) == ("gold", True, 10, 5, 15)
    assert r["starter_available"] is False and r["expires_at"]
    for old in ("tier", "tier_expires_at", "total_credits", "starter_pack_eligible", "ai_consent_version"):
        assert old in r
