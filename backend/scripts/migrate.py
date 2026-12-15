#!/usr/bin/env python3
"""Applies supabase/migrations/*.sql to the STAGING database (SSM /lumo/dev/supabase_db_url), each in its own
transaction, recorded in app.schema_migrations. Prints file names and host:port only, never the URL.
Usage: AWS_PROFILE=lumo AWS_REGION=us-east-1 PYTHONPATH=src .venv/bin/python scripts/migrate.py"""
import os
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "src"))
os.environ.setdefault("STAGE", "dev")
from lumo import config, db  # noqa: E402

MIGRATIONS = pathlib.Path(__file__).resolve().parents[2] / "supabase" / "migrations"


def main() -> int:
    try:
        c = db.conn()
    except db.DBConnectError as e:
        print("migrate:", e)
        return 1
    kw = db.connect_kwargs(config.secret("supabase_db_url"))
    print(f"migrate: staging {kw['host']}:{kw['port']}")
    with c.transaction(), c.cursor() as cur:
        cur.execute("create schema if not exists app")
        cur.execute("create table if not exists app.schema_migrations (version text primary key, "
                    "applied_at timestamptz not null default now())")
        cur.execute("alter table app.schema_migrations enable row level security")
        cur.execute("revoke all on app.schema_migrations from anon, authenticated")
        cur.execute("select version from app.schema_migrations")
        done = {r["version"] for r in cur.fetchall()}
    for path in sorted(MIGRATIONS.glob("*.sql")):
        if path.name in done:
            print("  skip ", path.name)
            continue
        with c.transaction(), c.cursor() as cur:
            cur.execute(path.read_text())
            cur.execute("insert into app.schema_migrations (version) values (%s)", (path.name,))
        print("  apply", path.name)
    return 0


if __name__ == "__main__":
    sys.exit(main())
