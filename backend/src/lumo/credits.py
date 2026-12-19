"""Credit rules. Pure functions (unit-tested) + transactional helpers (profile row locked with FOR UPDATE).

- New profile: STARTER_TEST_CREDITS purchased credits (ledger ref `starter:<user>`).
- Daily allowance: plus 5, gold 10, none 0; lazy reset when daily_reset_on < today (UTC) and the tier is active;
  no rollover. An expired tier becomes none with 0 daily. A tier set mid-day gets its allowance right away.
- Spend daily first, then purchased; refunds go back to the same buckets, exactly once (ledger ref `refund:<job>`)."""
from __future__ import annotations

from dataclasses import dataclass
from datetime import date, datetime, timezone

from . import config

ALLOWANCE = {"none": 0, "plus": 5, "gold": 10}


@dataclass
class Balance:
    tier: str
    tier_expires_at: datetime | None
    daily_credits: int
    daily_reset_on: date | None
    purchased_credits: int


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def refreshed(b: Balance, now: datetime) -> Balance:
    """The balance after expiry + lazy daily reset (pure)."""
    today = now.astimezone(timezone.utc).date()
    tier, expires, daily, reset_on = b.tier, b.tier_expires_at, b.daily_credits, b.daily_reset_on
    if tier != "none" and expires is not None and expires <= now:
        tier, expires, daily, reset_on = "none", None, 0, today
    if tier == "none":
        daily = 0
    elif reset_on is None or reset_on < today:
        daily, reset_on = ALLOWANCE[tier], today
    return Balance(tier, expires, daily, reset_on, b.purchased_credits)


def with_tier(b: Balance, tier: str, expires: datetime | None, now: datetime) -> Balance:
    """A tier set or changed now: the allowance applies right away (pure)."""
    today = now.astimezone(timezone.utc).date()
    return Balance(tier, expires if tier != "none" else None, ALLOWANCE[tier], today, b.purchased_credits)


def split_spend(daily: int, purchased: int, cost: int) -> tuple[int, int] | None:
    """(from daily, from purchased), daily first; None when the balance is too low (pure)."""
    if cost < 0 or daily + purchased < cost:
        return None
    from_daily = min(daily, cost)
    return from_daily, cost - from_daily


# ── DB helpers (call inside `with conn.transaction()`) ─────────────────────────────────────────────────────

PROFILE_COLS = ("user_id, tier, tier_expires_at, daily_credits, daily_reset_on, purchased_credits, starter_pack_used, "
                "ai_consent_at, ai_consent_version, plan_product_id, plan_period_type, plan_will_renew, plan_last_event_at")


def ensure_profile(cur, user_id: str) -> None:
    """Creates the profile (with the starter credits) on first sight."""
    cur.execute(
        "insert into app.profiles (user_id, purchased_credits) values (%s, %s) on conflict (user_id) do nothing "
        "returning user_id", (user_id, config.STARTER_TEST_CREDITS))
    if cur.fetchone():
        cur.execute(
            "insert into app.credit_ledger (user_id, delta_purchased, reason, ref) values (%s, %s, 'starter', %s) "
            "on conflict (ref) do nothing", (user_id, config.STARTER_TEST_CREDITS, f"starter:{user_id}"))


def lock_profile(cur, user_id: str, now: datetime | None = None) -> dict:
    """Locks the profile row (creating it if needed), applies expiry + lazy reset, and returns it."""
    now = now or utc_now()
    ensure_profile(cur, user_id)
    cur.execute(f"select {PROFILE_COLS} from app.profiles where user_id = %s for update", (user_id,))
    row = cur.fetchone()
    before = _balance(row)
    after = refreshed(before, now)
    if after != before:
        save_balance(cur, user_id, after)
        row = {**row, **_as_row(after)}
    return row


def save_balance(cur, user_id: str, b: Balance) -> None:
    cur.execute(
        "update app.profiles set tier = %s, tier_expires_at = %s, daily_credits = %s, daily_reset_on = %s, "
        "purchased_credits = %s, updated_at = now() where user_id = %s",
        (b.tier, b.tier_expires_at, b.daily_credits, b.daily_reset_on, b.purchased_credits, user_id))


def ledger(cur, user_id: str, delta_daily: int, delta_purchased: int, reason: str, ref: str) -> bool:
    """Records a credit change; False when `ref` was already recorded (the change must not apply again)."""
    cur.execute(
        "insert into app.credit_ledger (user_id, delta_daily, delta_purchased, reason, ref) values (%s, %s, %s, %s, %s) "
        "on conflict (ref) do nothing returning id", (user_id, delta_daily, delta_purchased, reason, ref))
    return cur.fetchone() is not None


def refund_job(cur, job: dict) -> bool:
    """Gives a failed job's credits back to the buckets they came from, once. Returns True if it refunded now."""
    if job["refunded"] or (job["spent_daily"] == 0 and job["spent_purchased"] == 0):
        cur.execute("update app.jobs set refunded = true where id = %s", (job["id"],))
        return False
    lock_profile(cur, str(job["user_id"]))
    if not ledger(cur, str(job["user_id"]), job["spent_daily"], job["spent_purchased"], "refund", f"refund:{job['id']}"):
        return False
    cur.execute(
        "update app.profiles set daily_credits = daily_credits + %s, purchased_credits = purchased_credits + %s, "
        "updated_at = now() where user_id = %s", (job["spent_daily"], job["spent_purchased"], job["user_id"]))
    cur.execute("update app.jobs set refunded = true where id = %s", (job["id"],))
    return True


def _balance(row: dict) -> Balance:
    return Balance(row["tier"], row["tier_expires_at"], row["daily_credits"], row["daily_reset_on"],
                   row["purchased_credits"])


def _as_row(b: Balance) -> dict:
    return {"tier": b.tier, "tier_expires_at": b.tier_expires_at, "daily_credits": b.daily_credits,
            "daily_reset_on": b.daily_reset_on, "purchased_credits": b.purchased_credits}
