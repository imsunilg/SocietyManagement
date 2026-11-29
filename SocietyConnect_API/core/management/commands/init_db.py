from django.conf import settings
from django.contrib.auth.hashers import make_password
from django.core.management.base import BaseCommand

from core import db, migrator


class Command(BaseCommand):
    help = "Creates the database and schema if missing, applies SQL migrations and prepares first-run data."

    def add_arguments(self, parser):
        parser.add_argument("--no-seed", action="store_true", help="Do not load demo data.")

    def handle(self, *args, **options):
        import os

        applied = migrator.migrate()
        self.stdout.write(f"Database ready ({len(applied)} script(s) applied).")

        if db.call("fn_bootstrap_needed"):
            email = os.environ.get("ADMIN_EMAIL", "superadmin@societyconnect.local")
            password = os.environ.get("ADMIN_PASSWORD", "")
            if len(password) < 8:
                self.stderr.write("Set ADMIN_PASSWORD (8+ characters) in .env, then run init_db again.")
                raise SystemExit(1)
            admin_id = db.call("fn_bootstrap_super", os.environ.get("ADMIN_NAME", "Super Admin"), email, make_password(password))
            self.stdout.write(f"Created super administrator {email}.")

            seed = os.environ.get("SEED_DEMO", "false").lower() == "true"
            if seed and settings.DEBUG and not options["no_seed"]:
                from core.seed import run

                run(admin_id, self.stdout.write)
