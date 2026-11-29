from django.core.management.base import BaseCommand

from core import db
from core.integrations import fcm


class Command(BaseCommand):
    help = "Runs the periodic jobs once (late fees, expiries, scheduled notices, reminders, push delivery)."

    def handle(self, *args, **options):
        self.stdout.write(str(db.call("fn_jobs_run")))
        self.stdout.write(f"Push messages sent: {fcm.dispatch()}")
