"""JWT access tokens plus rotating refresh tokens (stored hashed, sent as an httpOnly cookie)."""
import hashlib
import secrets
from datetime import datetime, timedelta, timezone

import jwt
from django.conf import settings
from rest_framework import authentication, exceptions

REFRESH_COOKIE = "sc_refresh"
COOKIE_PATH = "/api/auth/"


class TokenUser:
    """The authenticated caller. Role and society access are always re-checked by the database."""

    is_authenticated = True

    def __init__(self, user_id):
        self.id = self.pk = user_id


def create_access_token(user_id):
    now = datetime.now(timezone.utc)
    payload = {"uid": user_id, "iat": now, "exp": now + timedelta(minutes=settings.ACCESS_TOKEN_MINUTES), "typ": "access"}
    return jwt.encode(payload, settings.SECRET_KEY, algorithm="HS256")


class JWTAuthentication(authentication.BaseAuthentication):
    def authenticate(self, request):
        header = request.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return None
        try:
            payload = jwt.decode(header[7:], settings.SECRET_KEY, algorithms=["HS256"], options={"require": ["exp", "uid"]})
        except jwt.PyJWTError as exc:
            raise exceptions.AuthenticationFailed("Your session has expired. Please sign in again.") from exc
        if payload.get("typ") != "access":
            raise exceptions.AuthenticationFailed("Invalid token.")
        return TokenUser(payload["uid"]), None

    def authenticate_header(self, request):
        return "Bearer"


def new_refresh_token():
    token = secrets.token_urlsafe(48)
    expires = datetime.now(timezone.utc) + timedelta(days=settings.REFRESH_TOKEN_DAYS)
    return token, hash_token(token), expires


def hash_token(token):
    return hashlib.sha256(token.encode()).hexdigest()


def set_refresh_cookie(response, token):
    response.set_cookie(
        REFRESH_COOKIE, token, max_age=settings.REFRESH_TOKEN_DAYS * 86400, httponly=True,
        secure=settings.COOKIE_SECURE, samesite="Lax", path=COOKIE_PATH,
    )


def clear_refresh_cookie(response):
    response.delete_cookie(REFRESH_COOKIE, path=COOKIE_PATH, samesite="Lax")


def client_ip(request):
    if settings.REST_FRAMEWORK.get("NUM_PROXIES"):
        forwarded = request.META.get("HTTP_X_FORWARDED_FOR", "")
        if forwarded:
            return forwarded.split(",")[-1].strip()
    return request.META.get("REMOTE_ADDR", "")


def context(request):
    """Caller context handed to every database function."""
    society = request.headers.get("X-Society-Id", "")
    return {
        "uid": request.user.id,
        "sid": int(society) if society.isdigit() and len(society) < 18 else None,
        "ip": client_ip(request),
    }
