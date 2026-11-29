import psycopg
from django.core.management.base import BaseCommand

from core import db


class Command(BaseCommand):
    help = "Checks that the PostgreSQL server in DB_CONNECTION accepts the user name and password."

    def handle(self, *args, **options):
        cfg = db.config()
        try:
            with psycopg.connect(**db.connect_kwargs(cfg, dbname="postgres"), connect_timeout=10) as connection:
                version = connection.info.server_version // 10000
        except psycopg.OperationalError as error:
            self.stderr.write(f"Cannot connect to PostgreSQL at {cfg['host']}:{cfg['port']} as {cfg['user']}.\n{error}")
            raise SystemExit(2)
        self.stdout.write(f"PostgreSQL {version} is reachable at {cfg['host']}:{cfg['port']}.")
