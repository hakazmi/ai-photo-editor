"""Credit math (pure): starter credits, lazy reset, spend order, tier expiry, mid-day tier change."""
from datetime import date, datetime, timedelta, timezone

from lumo import credits
from lumo.credits import Balance

NOW = datetime(2026, 12, 15, 12, 0, tzinfo=timezone.utc)
TODAY = NOW.date()


def test_spend_uses_daily_first_then_purchased():
    assert credits.split_spend(3, 10, 1) == (1, 0)
    assert credits.split_spend(1, 10, 3) == (1, 2)
    assert credits.split_spend(0, 10, 3) == (0, 3)
    assert credits.split_spend(2, 0, 2) == (2, 0)


def test_spend_refuses_when_balance_too_low():
    assert credits.split_spend(1, 1, 3) is None
    assert credits.split_spend(0, 0, 1) is None
    assert credits.split_spend(0, 0, 0) == (0, 0)


def test_lazy_reset_gives_allowance_once_per_utc_day_without_rollover():
    b = Balance("gold", NOW + timedelta(days=5), 3, TODAY - timedelta(days=1), 7)
    r = credits.refreshed(b, NOW)
    assert (r.daily_credits, r.daily_reset_on, r.purchased_credits) == (10, TODAY, 7)
    spent = Balance(r.tier, r.tier_expires_at, 4, TODAY, 7)
    assert credits.refreshed(spent, NOW) == spent   # same day: no reset


def test_plus_allowance_is_5_and_none_is_0():
    assert credits.refreshed(Balance("plus", NOW + timedelta(days=1), 0, None, 0), NOW).daily_credits == 5
    assert credits.refreshed(Balance("none", None, 4, date(2026, 1, 1), 0), NOW).daily_credits == 0


def test_expired_tier_becomes_none_with_zero_daily():
    b = Balance("gold", NOW - timedelta(seconds=1), 10, TODAY, 5)
    r = credits.refreshed(b, NOW)
    assert (r.tier, r.tier_expires_at, r.daily_credits, r.purchased_credits) == ("none", None, 0, 5)


def test_tier_set_mid_day_gets_allowance_now():
    b = Balance("none", None, 0, TODAY, 2)
    r = credits.with_tier(b, "plus", NOW + timedelta(days=30), NOW)
    assert (r.tier, r.daily_credits, r.daily_reset_on) == ("plus", 5, TODAY)
    up = credits.with_tier(Balance("plus", NOW + timedelta(days=30), 1, TODAY, 2), "gold", NOW + timedelta(days=30), NOW)
    assert up.daily_credits == 10
    down = credits.with_tier(up, "none", None, NOW)
    assert (down.tier, down.daily_credits, down.tier_expires_at) == ("none", 0, None)


def test_reset_uses_utc_date():
    late = datetime(2026, 12, 15, 23, 30, tzinfo=timezone(timedelta(hours=-8)))   # already the 16th in UTC
    b = Balance("plus", late + timedelta(days=3), 0, date(2026, 12, 15), 0)
    assert credits.refreshed(b, late).daily_reset_on == date(2026, 12, 16)
