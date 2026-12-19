"""RevenueCat webhook (POST /v1/webhooks/revenuecat): plans and purchased credits from store events.

- Auth: the Authorization header must equal SSM `revenuecat_webhook_auth` (constant-time compare), else 401.
- Environment: only REVENUECAT_ENVIRONMENTS (staging: SANDBOX); others are stored as `ignored_environment` (200).
- Idempotent: every event id is stored in app.revenuecat_events once, in the same transaction as its credit/plan
  change; a repeat returns 200 `duplicate` and changes nothing. Consumable grants and refunds also carry a ledger
  ref per store transaction, so one purchase never grants twice even under two event ids.
- app_user_id (or original_app_user_id / an alias) is our Supabase user id; nobody found → `unknown_user` (200).
- Logs event id, type, product and result only: never user ids, the payload or the auth header."""
from __future__ import annotations

import hmac
import json
import logging
import re
import uuid
from datetime import datetime, timezone

from . import config, credits
from .credits import Balance

log = logging.getLogger("lumo.revenuecat")

CONSUMABLES = {"lumo_starter_5": 5, "lumo_pack_40": 40}
STARTER_PRODUCT = "lumo_starter_5"
PLANS = {"lumo_plus_weekly": "plus", "lumo_gold_weekly": "gold"}
ENTITLEMENTS = {"plus": "plus", "gold": "gold"}
RANK = {"none": 0, "plus": 1, "gold": 2}
SUBSCRIPTION_ON = {"INITIAL_PURCHASE", "RENEWAL", "UNCANCELLATION", "SUBSCRIPTION_EXTENDED",
                   "TEMPORARY_ENTITLEMENT_GRANT"}
REFUND_REASONS = {"CUSTOMER_SUPPORT"}   # Apple refunds arrive as CANCELLATION with this cancel_reason
_UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")


class Unauthorized(Exception):
    pass


def check_auth(header: str | None) -> None:
    try:
        expected = config.secret("revenuecat_webhook_auth")
    except Exception:   # noqa: BLE001 - not configured: nobody gets in
        log.error("revenuecat_webhook_auth is not configured")
        raise Unauthorized from None
    if not header or not hmac.compare_digest(header.encode(), expected.encode()):
        raise Unauthorized


def handle(conn, payload: dict, now: datetime | None = None) -> str:
    """Processes one webhook body; returns the stored result. Raises on a database error (RevenueCat retries)."""
    now = now or credits.utc_now()
    ev = payload.get("event") if isinstance(payload, dict) else None
    if not isinstance(ev, dict) or not ev.get("id") or not ev.get("type"):
        return "malformed"
    etype = str(ev["type"])
    with conn.transaction(), conn.cursor() as cur:
        cur.execute(
            "insert into app.revenuecat_events (event_id, type, app_user_id, product_id, environment, transaction_id, "
            "event_at, result) values (%s, %s, %s, %s, %s, %s, %s, 'processing') on conflict (event_id) do nothing "
            "returning event_id",
            (str(ev["id"]), etype, _s(ev.get("app_user_id")), _product(ev), _s(ev.get("environment")),
             _s(ev.get("transaction_id")), _ms(ev.get("event_timestamp_ms"))))
        if cur.fetchone() is None:
            result = "duplicate"
        else:
            result = _process(cur, ev, etype, now)
            cur.execute("update app.revenuecat_events set result = %s where event_id = %s", (result, str(ev["id"])))
    level = logging.WARNING if result in ("unknown_user", "starter_again", "unknown_product") else logging.INFO
    log.log(level, json.dumps({"event": "revenuecat", "id": str(ev["id"]), "type": etype, "product": _product(ev),
                               "result": result}))
    return result


def _process(cur, ev: dict, etype: str, now: datetime) -> str:
    if str(ev.get("environment") or "").upper() not in config.REVENUECAT_ENVIRONMENTS:
        return "ignored_environment"
    if etype == "TEST":
        return "test"
    if etype == "TRANSFER":
        return _transfer(cur, ev, now)
    user_id = _find_user(cur, [ev.get("app_user_id"), ev.get("original_app_user_id"), *(ev.get("aliases") or [])])
    if user_id is None:
        return "unknown_user"
    if etype == "NON_RENEWING_PURCHASE":
        return _grant_consumable(cur, user_id, ev, now)
    if etype == "BILLING_ISSUE":
        return "billing_issue_logged"   # access stays until EXPIRATION
    if etype not in SUBSCRIPTION_ON | {"PRODUCT_CHANGE", "CANCELLATION", "EXPIRATION"}:
        return "unhandled"
    if etype == "CANCELLATION" and ev.get("product_id") in CONSUMABLES:
        return _refund_consumable(cur, user_id, ev, now) if _is_refund(ev) else "ignored_consumable_cancellation"

    p = credits.lock_profile(cur, user_id, now)
    at = _ms(ev.get("event_timestamp_ms")) or now
    if p["plan_last_event_at"] and at < p["plan_last_event_at"]:
        return "stale"   # an older event than the state we already have
    b = Balance(p["tier"], p["tier_expires_at"], p["daily_credits"], p["daily_reset_on"], p["purchased_credits"])
    fields: dict = {"plan_last_event_at": at}

    if etype in SUBSCRIPTION_ON or etype == "PRODUCT_CHANGE":
        product = ev.get("new_product_id") if etype == "PRODUCT_CHANGE" and ev.get("new_product_id") else ev.get("product_id")
        plan = PLANS.get(product) or next((ENTITLEMENTS[e] for e in ev.get("entitlement_ids") or [] if e in ENTITLEMENTS), None)
        if plan is None:
            return "unknown_product"
        expires = _ms(ev.get("expiration_at_ms")) or b.tier_expires_at
        if etype == "PRODUCT_CHANGE" and RANK[plan] <= RANK[b.tier]:
            _save_fields(cur, user_id, fields)
            return "downgrade_scheduled"   # Apple applies it at the next renewal (a RENEWAL with the new product)
        after = _plan_change(b, plan, expires, now, grant_now=etype == "INITIAL_PURCHASE" or RANK[plan] > RANK[b.tier])
        fields.update(plan_product_id=product, plan_period_type=_s(ev.get("period_type")),
                      plan_will_renew=etype != "TEMPORARY_ENTITLEMENT_GRANT" or p["plan_will_renew"])
        result = {"INITIAL_PURCHASE": "plan_started", "PRODUCT_CHANGE": "plan_upgraded"}.get(etype, "plan_updated")
    elif etype == "CANCELLATION":
        if not _is_refund(ev):
            _save_fields(cur, user_id, {**fields, "plan_will_renew": False})
            return "auto_renew_off"
        after = credits.with_tier(b, "none", None, now)
        fields.update(plan_will_renew=False, plan_product_id=None, plan_period_type=None)
        result = "plan_refunded"
    else:   # EXPIRATION
        ev_plan = PLANS.get(ev.get("product_id"))
        if ev_plan and ev_plan != b.tier and b.tier_expires_at and b.tier_expires_at > now:
            return "ignored_other_product"   # e.g. the old product after an upgrade
        after = credits.with_tier(b, "none", None, now)
        fields.update(plan_will_renew=False, plan_product_id=None, plan_period_type=None)
        result = "plan_expired"

    credits.save_balance(cur, user_id, after)
    _save_fields(cur, user_id, fields)
    if after.daily_credits != b.daily_credits:
        credits.ledger(cur, user_id, after.daily_credits - b.daily_credits, 0, f"rc:{result}", f"rc:{ev['id']}")
    return result


def _plan_change(b: Balance, plan: str, expires, now: datetime, grant_now: bool) -> Balance:
    """Same plan: new expiry only (daily credits untouched). Upgrade / start: today's allowance now.
    Downgrade taking effect: daily credits capped at the new allowance."""
    if grant_now:
        return credits.with_tier(b, plan, expires, now)
    daily = min(b.daily_credits, credits.ALLOWANCE[plan]) if plan != b.tier else b.daily_credits
    return Balance(plan, expires, daily, b.daily_reset_on, b.purchased_credits)


def _grant_consumable(cur, user_id: str, ev: dict, now: datetime) -> str:
    product = ev.get("product_id")
    amount = CONSUMABLES.get(product)
    if amount is None:
        return "unknown_product"
    p = credits.lock_profile(cur, user_id, now)
    if not credits.ledger(cur, user_id, 0, amount, f"purchase:{product}", f"rc_purchase:{_txn(ev)}"):
        return "duplicate_transaction"
    again = product == STARTER_PRODUCT and p["starter_pack_used"]
    cur.execute("update app.profiles set purchased_credits = purchased_credits + %s, "
                "starter_pack_used = starter_pack_used or %s, updated_at = now() where user_id = %s",
                (amount, product == STARTER_PRODUCT, user_id))
    return "starter_again" if again else "credits_granted"   # a second Starter is still granted: the user paid


def _refund_consumable(cur, user_id: str, ev: dict, now: datetime) -> str:
    amount = CONSUMABLES[ev["product_id"]]
    p = credits.lock_profile(cur, user_id, now)
    removed = min(amount, p["purchased_credits"])   # floor at 0
    if not credits.ledger(cur, user_id, 0, -removed, f"refund_purchase:{ev['product_id']}", f"rc_refund:{_txn(ev)}"):
        return "duplicate_transaction"
    cur.execute("update app.profiles set purchased_credits = purchased_credits - %s, updated_at = now() "
                "where user_id = %s", (removed, user_id))
    return "credits_refunded"


def _transfer(cur, ev: dict, now: datetime) -> str:
    """Moves the plan (and today's remaining daily credits, so transfers can't mint credits) to the new user.
    Purchased credits stay where they are."""
    to_id = _find_user(cur, ev.get("transferred_to") or [])
    from_id = _find_user(cur, ev.get("transferred_from") or [])
    if to_id is None or from_id is None or to_id == from_id:
        return "unknown_user"
    first, second = sorted([from_id, to_id])
    rows = {first: credits.lock_profile(cur, first, now), second: credits.lock_profile(cur, second, now)}
    src, dst = rows[from_id], rows[to_id]
    today = now.astimezone(timezone.utc).date()
    moved = Balance(src["tier"], src["tier_expires_at"], src["daily_credits"], today, dst["purchased_credits"])
    credits.save_balance(cur, to_id, moved)
    _save_fields(cur, to_id, {k: src[k] for k in ("plan_product_id", "plan_period_type", "plan_will_renew",
                                                  "plan_last_event_at")})
    credits.save_balance(cur, from_id, Balance("none", None, 0, today, src["purchased_credits"]))
    _save_fields(cur, from_id, {"plan_product_id": None, "plan_period_type": None, "plan_will_renew": False})
    if src["daily_credits"] or dst["daily_credits"]:
        credits.ledger(cur, to_id, src["daily_credits"] - dst["daily_credits"], 0, "rc:transfer_in", f"rc:{ev['id']}:to")
        credits.ledger(cur, from_id, -src["daily_credits"], 0, "rc:transfer_out", f"rc:{ev['id']}:from")
    return "transferred"


def _save_fields(cur, user_id: str, fields: dict) -> None:
    cols = ", ".join(f"{k} = %s" for k in fields)
    cur.execute(f"update app.profiles set {cols}, updated_at = now() where user_id = %s", (*fields.values(), user_id))


def _find_user(cur, candidates) -> str | None:
    for cand in candidates:
        if isinstance(cand, str) and _UUID.match(cand):
            cur.execute("select id from auth.users where id = %s", (cand,))
            if cur.fetchone():
                credits.ensure_profile(cur, cand)
                return str(uuid.UUID(cand))
    return None


def _is_refund(ev: dict) -> bool:
    return str(ev.get("cancel_reason") or "").upper() in REFUND_REASONS


def _txn(ev: dict) -> str:
    return str(ev.get("transaction_id") or ev["id"])


def _product(ev: dict) -> str | None:
    return _s(ev.get("new_product_id") or ev.get("product_id"))


def _s(value) -> str | None:
    return None if value is None else str(value)[:200]


def _ms(value) -> datetime | None:
    try:
        return datetime.fromtimestamp(int(value) / 1000, tz=timezone.utc) if value is not None else None
    except (TypeError, ValueError, OverflowError):
        return None
