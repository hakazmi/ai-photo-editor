"""Library promotion, imports, merge (once) and account deletion against a local Postgres."""
import pytest

from lumo import account, credits, db, jobs, library, worker
from lumo.errors import APIError
from helpers import make_user, upload


def purchased(user_id):
    with db.conn().cursor() as cur:
        cur.execute("select purchased_credits from app.profiles where user_id = %s", (user_id,))
        row = cur.fetchone()
    return row and row["purchased_credits"]


def test_linked_promotes_recent_guest_results_once(env):
    s, q = env
    u = make_user(is_guest=True)
    jobs.create(u, "test-look", upload(s, u), "k")
    worker.process(q.messages[-1])
    with db.conn().cursor() as cur:   # the guest links Apple/Google: same user id, no longer anonymous
        cur.execute("update auth.users set is_anonymous = false where id = %s", (u.id,))
    signed_in = type(u)(id=u.id, is_guest=False)
    assert library.promote_recent(signed_in) == 1
    assert library.promote_recent(signed_in) == 0
    listed = library.list_creations(signed_in, None, 20)["creations"]
    assert len(listed) == 1 and listed[0]["url"].startswith("https://s3.test/library/")


def test_guest_has_no_cloud(env):
    u = make_user(is_guest=True)
    with pytest.raises(APIError) as e:
        library.list_creations(u, None, 20)
    assert (e.value.status, e.value.code) == (403, "guest_no_cloud")


def test_import_is_idempotent_and_strips_metadata(env):
    s, _ = env
    u = make_user(is_guest=False)
    key = upload(s, u)
    a, created = library.import_creation(u, key, "test-look", "2026-12-01T10:00:00Z", "phone-1")
    b, again = library.import_creation(u, upload(s, u), "test-look", None, "phone-1")
    assert created and not again and a["id"] == b["id"]
    assert key not in s.objects   # the upload was moved
    library.delete_creation(u, a["id"])
    assert library.list_creations(u, None, 20)["creations"] == []


def test_merge_moves_purchased_credits_once_and_deletes_guest(env):
    s, q = env
    target = make_user(is_guest=False)
    guest = make_user(is_guest=True)
    with db.conn().transaction(), db.conn().cursor() as cur:
        credits.lock_profile(cur, target.id)
        credits.lock_profile(cur, guest.id)
        cur.execute("update app.profiles set purchased_credits = 40, daily_credits = 3 where user_id = %s", (guest.id,))
    jobs.create(guest, "test-look", upload(s, guest), "g1")   # 39 left
    result = account.merge(target, "guest-token-placeholder", verify=lambda _t: guest)
    assert result == {"merged": True, "moved_purchased_credits": 39, "moved_jobs": 1}
    assert purchased(target.id) == 139 and purchased(guest.id) is None
    again = account.merge(target, "guest-token-placeholder", verify=lambda _t: guest)
    assert again["merged"] is False and purchased(target.id) == 139
    with db.conn().cursor() as cur:
        cur.execute("select count(*) n from app.jobs where user_id = %s", (target.id,))
        assert cur.fetchone()["n"] == 1


def test_merge_requires_guest_token(env):
    a, b = make_user(is_guest=False), make_user(is_guest=False)
    with pytest.raises(APIError) as e:
        account.merge(a, "token-of-b", verify=lambda _t: b)
    assert e.value.code == "not_a_guest"


def test_delete_account_removes_objects_and_rows(env):
    s, q = env
    u = make_user(is_guest=False)
    jobs.create(u, "test-look", upload(s, u), "k")
    worker.process(q.messages[-1])
    assert any(u.id in k for k in s.objects)
    account.delete(u)
    assert not any(u.id in k for k in s.objects)
    with db.conn().cursor() as cur:
        for table in ("app.profiles", "app.jobs", "app.creations", "app.credit_ledger"):
            cur.execute(f"select count(*) n from {table} where user_id = %s", (u.id,))
            assert cur.fetchone()["n"] == 0, table
