"""A small background thread for periodic jobs (started by the web server process)."""
import logging
import threading
import time

from django.conf import settings

log = logging.getLogger("societyconnect.scheduler")
_started = False


def _loop():
    from core import db
    from core.integrations import fcm

    last_jobs = 0.0
    while True:
        try:
            if time.monotonic() - last_jobs >= 300 or not last_jobs:
                db.call("fn_jobs_run")
                last_jobs = time.monotonic()
            fcm.dispatch()
        except Exception:
            log.warning("Scheduled job failed", exc_info=True)
        time.sleep(20)


def start():
    global _started
    if _started or not settings.RUN_SCHEDULER:
        return
    _started = True
    threading.Thread(target=_loop, name="sc-scheduler", daemon=True).start()
