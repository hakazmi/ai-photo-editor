"""Shared fixtures. Unit tests never touch AWS, Supabase or Gemini: a throwaway local Postgres (Docker) with a stub
auth.users, in-memory S3/SQS fakes, the fake provider without delay, and locally made JWTs."""
from __future__ import annotations

import os
import pathlib
import subprocess
import sys
import time
import pytest

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
os.environ.update({
    "STAGE": "dev", "TEST_MODE": "true", "IMAGE_PROVIDER_MODE": "fake", "STARTER_TEST_CREDITS": "100",
    "SUPABASE_URL": "https://testref.supabase.co", "BUCKET": "test-bucket", "QUEUE_URL": "test-queue",
    "MAX_RECEIVE_COUNT": "3",
    # The library tests run with the cloud library on; tests/test_retention.py checks it off (the deployed default).
    "CLOUD_LIBRARY_ENABLED": "true", "CLEANUP_DRY_RUN": "true",
})
# Unit tests must not reach AWS: the profile is hidden (the staging suite restores it from LUMO_AWS_PROFILE).
if "AWS_PROFILE" in os.environ:
    os.environ["LUMO_AWS_PROFILE"] = os.environ.pop("AWS_PROFILE")
sys.path.insert(0, str(ROOT / "tests"))

from lumo import catalog, db, queue, storage  # noqa: E402
from lumo.providers import fake  # noqa: E402

fake.DELAY_SECONDS = 0
MIGRATIONS = sorted((ROOT.parent / "supabase" / "migrations").glob("*.sql"))
PG_PORT = 55432
PG_NAME = "lumo-unit-pg"


@pytest.fixture(scope="session")
def pg():
    """A throwaway Postgres 17 in Docker (removed afterwards), with a stub auth schema and the real migration."""
    subprocess.run(["docker", "rm", "-f", PG_NAME], capture_output=True)
    subprocess.run(["docker", "run", "-d", "--rm", "--name", PG_NAME, "-p", f"{PG_PORT}:5432",
                    "-e", "POSTGRES_PASSWORD=unit", "postgres:17-alpine"], check=True, capture_output=True)
    dsn = f"postgresql://postgres:unit@127.0.0.1:{PG_PORT}/postgres"
    import psycopg

    for _ in range(60):
        try:
            psycopg.connect(dsn, connect_timeout=1).close()
            break
        except Exception:
            time.sleep(0.5)
    with psycopg.connect(dsn, autocommit=True) as c:
        c.execute("create role anon; create role authenticated;")
        c.execute("create schema auth; create table auth.users (id uuid primary key, is_anonymous boolean "
                  "not null default true, email text)")
        for migration in MIGRATIONS:
            c.execute(migration.read_text())
    db.use_dsn(dsn)
    yield dsn
    db.use_dsn(None)
    subprocess.run(["docker", "rm", "-f", PG_NAME], capture_output=True)


from helpers import FakeQueue, FakeStorage, seed_catalog  # noqa: E402


@pytest.fixture()
def env(pg):
    """Clean tables + fresh S3/SQS fakes for each DB test."""
    with db.conn().cursor() as cur:
        cur.execute("truncate app.creations, app.credit_ledger, app.jobs, app.profiles, app.revenuecat_events, auth.users cascade")
    s, q = FakeStorage(), FakeQueue()
    seed_catalog(s)
    catalog.cache.clear()
    storage.use(s)
    queue.use(q)
    yield s, q
    storage.use(None)
    queue.use(None)




class _AllowEveryone(set):
    """Dev allowlist stand-in for tests that use /v1/dev/*; tests of the allowlist replace it."""
    def __contains__(self, item):
        return True


@pytest.fixture(autouse=True)
def _dev_allowlist(monkeypatch):
    from lumo import config

    monkeypatch.setattr(config, "dev_user_ids", lambda: _AllowEveryone())
