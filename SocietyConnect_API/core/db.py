"""The only data access path of the application: calling PostgreSQL functions.

    db.call("fn_flat_ledger", ctx, flat_id)

Every function returns jsonb, which arrives here as plain Python data.
"""
import threading

from django.conf import settings
from psycopg import sql
from psycopg.types.json import Jsonb
from psycopg_pool import ConnectionPool

_pool = None
_lock = threading.Lock()


def parse_connection_string(value):
    """Parses 'Host=..;Port=..;Database=..;Username=..;Password=..;SearchPath=..'."""
    parts = {}
    for chunk in value.split(";"):
        if "=" in chunk:
            key, val = chunk.split("=", 1)
            parts[key.strip().lower()] = val.strip()
    if not parts.get("host") or not parts.get("database"):
        raise ValueError("DB_CONNECTION must contain at least Host and Database")
    return {
        "host": parts["host"],
        "port": int(parts.get("port") or 5432),
        "dbname": parts["database"],
        "user": parts.get("username") or parts.get("user id") or "postgres",
        "password": parts.get("password", ""),
        "schema": parts.get("searchpath") or "SocietyConnectMaster",
    }


def config():
    return parse_connection_string(settings.DB_CONNECTION)


def connect_kwargs(cfg, dbname=None):
    schema = cfg["schema"].replace('"', "")
    kwargs = {k: cfg[k] for k in ("host", "port", "user", "password")}
    kwargs["dbname"] = dbname or cfg["dbname"]
    kwargs["application_name"] = "SocietyConnect"
    if dbname is None:
        kwargs["options"] = f'-c search_path="{schema}",public -c timezone={settings.TIME_ZONE}'
    return kwargs


def pool():
    global _pool
    if _pool is None:
        with _lock:
            if _pool is None:
                _pool = ConnectionPool(
                    kwargs={**connect_kwargs(config()), "autocommit": True},
                    min_size=1, max_size=12, timeout=15, open=True, name="societyconnect",
                    check=ConnectionPool.check_connection,
                )
    return _pool


def close():
    global _pool
    if _pool is not None:
        _pool.close()
        _pool = None


def call(function, *args):
    """Runs one database function in its own transaction and returns its result."""
    query = sql.SQL("SELECT {}({})").format(
        sql.Identifier(function), sql.SQL(", ").join([sql.Placeholder()] * len(args))
    )
    values = [Jsonb(a) if isinstance(a, (dict, list)) else a for a in args]
    with pool().connection() as conn:
        row = conn.execute(query, values).fetchone()
    return row[0] if row else None
