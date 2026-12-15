"""Postgres (Supabase staging) via the DB URL in SSM (`supabase_db_url`, transaction pooler, port 6543).
psycopg 3 with prepare_threshold=None (pgbouncer transaction mode); one connection reused while the container is warm."""
from __future__ import annotations

import re
import threading
import urllib.parse

import psycopg
from psycopg.rows import dict_row

from . import config

_local = threading.local()   # one warm connection per thread (Lambda: one thread)
_dsn_override: str | None = None   # tests: a local Postgres


def use_dsn(dsn: str | None) -> None:
    """Tests only: connect to another database."""
    global _dsn_override
    _dsn_override = dsn
    current = getattr(_local, "conn", None)
    if current is not None:
        current.close()
    _local.conn = None


def connect_kwargs(url: str) -> dict:
    """Parses postgresql://user:password@host:port/db by hand, so a password with unencoded '/', '@' or '#'
    still works (percent-encoded passwords are decoded). Never logs the URL."""
    m = re.match(r"^postgres(?:ql)?://([^:]+):(.*)@([^@/:]+):(\d+)/([^?]+)(?:\?(.*))?$", url.strip())
    if not m:
        raise ValueError("not postgresql://user:password@host:port/db")
    user, password, host, port, dbname, query = m.groups()
    kwargs = dict(user=urllib.parse.unquote(user), password=urllib.parse.unquote(password), host=host,
                  port=int(port), dbname=dbname)
    for key, value in urllib.parse.parse_qsl(query or ""):
        kwargs[key] = value
    kwargs.setdefault("sslmode", "require" if host.endswith("supabase.com") or host.endswith("supabase.co") else "prefer")
    return kwargs


class DBConnectError(RuntimeError):
    """Connection/parse failure. The message has ONLY host, port and the error type: never the URL, user or password."""


def conn() -> psycopg.Connection:
    """The warm connection (reconnects when it was closed or broken). Autocommit; use `with c.transaction()`."""
    c = getattr(_local, "conn", None)
    if c is None or c.closed or c.broken:
        if _dsn_override:
            c = psycopg.connect(_dsn_override, autocommit=True, prepare_threshold=None, row_factory=dict_row)
        else:
            c = _connect_secret()
        _local.conn = c
    return c


def _connect_secret() -> psycopg.Connection:
    try:
        kwargs = connect_kwargs(config.secret("supabase_db_url"))
    except Exception as e:
        raise DBConnectError(f"supabase_db_url could not be parsed ({type(e).__name__})") from None
    try:
        return psycopg.connect(**kwargs, autocommit=True, prepare_threshold=None, row_factory=dict_row,
                               connect_timeout=10)
    except Exception as e:
        raise DBConnectError(f"could not connect to {kwargs['host']}:{kwargs['port']} ({type(e).__name__})") from None
