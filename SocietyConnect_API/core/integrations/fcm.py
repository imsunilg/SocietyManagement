"""Firebase Cloud Messaging delivery. A no-op until FIREBASE_CREDENTIALS_FILE is configured."""
import logging
from pathlib import Path

from django.conf import settings

from core import db

log = logging.getLogger("societyconnect.fcm")
_app = None


def enabled():
    return bool(settings.FIREBASE_CREDENTIALS_FILE) and Path(settings.FIREBASE_CREDENTIALS_FILE).is_file()


def _client():
    global _app
    import firebase_admin
    from firebase_admin import credentials, messaging

    if _app is None:
        _app = firebase_admin.initialize_app(credentials.Certificate(settings.FIREBASE_CREDENTIALS_FILE))
    return messaging


def dispatch(limit=100):
    """Claims unsent notifications and pushes them to the registered devices."""
    batch = db.call("fn_push_claim", limit) or []
    if not enabled():
        return 0
    messaging = _client()
    sent = 0
    for item in batch:
        for token in item["tokens"]:
            try:
                messaging.send(messaging.Message(
                    token=token,
                    notification=messaging.Notification(title=item["title"], body=item.get("body") or ""),
                    data={"link": item.get("link") or "/notifications"},
                ))
                sent += 1
            except messaging.UnregisteredError:
                db.call("fn_device_token_remove", token)
            except Exception:  # push delivery must never break the scheduler
                log.warning("Push delivery failed for notification %s", item["id"], exc_info=True)
    return sent
