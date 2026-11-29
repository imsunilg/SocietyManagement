"""Field level encryption for identity-proof numbers, using PostgreSQL's pgcrypto (AES-256).
The key lives only in the API configuration; the database stores ciphertext."""
from django.conf import settings

from core import db


def encrypt(text):
    return db.call("fn_encrypt", text, settings.FIELD_ENCRYPTION_KEY)


def decrypt(token):
    return db.call("fn_decrypt", token, settings.FIELD_ENCRYPTION_KEY)
