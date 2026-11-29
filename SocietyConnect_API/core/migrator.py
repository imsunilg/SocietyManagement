"""Creates the database and schema when missing and applies the SQL files in SocietyConnect_DB.

V###__name.sql  applied exactly once, in order.
R__###_name.sql re-applied (all of them, in order) whenever any of them changes.
"""
import hashlib
import logging

import psycopg
from django.conf import settings
from psycopg import sql

from core import db

log = logging.getLogger("societyconnect.migrate")


def ensure_database(cfg):
    with psycopg.connect(**db.connect_kwargs(cfg, dbname="postgres"), autocommit=True) as conn:
        try:
            conn.execute(sql.SQL("CREATE DATABASE {} ENCODING 'UTF8' TEMPLATE template0").format(
                sql.Identifier(cfg["dbname"])))
            log.info("Created database %s", cfg["dbname"])
        except psycopg.errors.DuplicateDatabase:
            pass


def _call(conn, function, *args):
    query = sql.SQL("SELECT {}({})").format(
        sql.Identifier(function), sql.SQL(", ").join([sql.Placeholder()] * len(args)))
    return conn.execute(query, args).fetchone()[0]


def _read(path):
    text = path.read_text(encoding="utf-8").replace("\r\n", "\n")
    return text, hashlib.sha256(text.encode()).hexdigest()


def migrate():
    cfg = db.config()
    ensure_database(cfg)
    folder = settings.DB_DIR / "migrations"
    files = sorted(folder.glob("*.sql"))
    if not files:
        raise RuntimeError(f"No SQL files found in {folder}")

    applied = []
    with psycopg.connect(**db.connect_kwargs(cfg), autocommit=True) as conn:
        conn.execute("SET client_min_messages = warning")
        with conn.transaction():
            conn.execute(sql.SQL("CREATE SCHEMA IF NOT EXISTS {}").format(sql.Identifier(cfg["schema"])))
            tracking, _ = _read(folder / "V000__migration_tracking.sql")
            conn.execute(tracking)

        with conn.transaction():
            for path in [f for f in files if f.name.startswith("V") and not f.name.startswith("V000")]:
                text, checksum = _read(path)
                known = _call(conn, "fn_migration_checksum", path.name)
                if known is None:
                    log.info("Applying %s", path.name)
                    conn.execute(text)
                    _call(conn, "fn_migration_record", path.name, checksum)
                    applied.append(path.name)
                elif known != checksum:
                    log.warning("%s changed after it was applied; add a new V file instead.", path.name)

            repeatable = [(f, *_read(f)) for f in files if f.name.startswith("R__")]
            if applied or any(_call(conn, "fn_migration_checksum", f.name) != c for f, _, c in repeatable):
                for path, text, checksum in repeatable:
                    log.info("Applying %s", path.name)
                    conn.execute(text)
                    _call(conn, "fn_migration_record", path.name, checksum)
                    applied.append(path.name)
    return applied
