from functools import lru_cache

from django.conf import settings
from django.contrib.auth.hashers import check_password, make_password
from django.contrib.auth.password_validation import validate_password
from django.core.exceptions import ValidationError as DjangoValidationError
from rest_framework import serializers
from rest_framework.decorators import api_view, authentication_classes, permission_classes, throttle_classes
from rest_framework.permissions import AllowAny
from rest_framework.response import Response

from api.base import AuthThrottle, RegisterThrottle, call, form, ok, valid
from api.schemas import PHONE
from core import auth, db

# a real hash to compare against when the email is unknown, so timing does not reveal accounts
_DUMMY_HASH = None


def password_field():
    return serializers.CharField(max_length=128, trim_whitespace=False)


def check_strength(password):
    if len(password) < 8 or password.isdigit() or password.isalpha():
        raise serializers.ValidationError({"password": ["Use at least 8 characters with letters and numbers or symbols."]})
    try:
        validate_password(password)
    except DjangoValidationError as exc:
        raise serializers.ValidationError({"password": exc.messages}) from exc


def public(view):
    return authentication_classes([])(permission_classes([AllowAny])(view))


# accounts created by the demo data loader, in the order they are offered
DEMO_EMAILS = ["admin@omkar.local", "resident@omkar.local", "guard@omkar.local", "committee@omkar.local"]


@lru_cache(maxsize=64)
def _is_demo_password(password, password_hash):
    # password hashing is deliberately slow; a changed password has a new hash and is checked again
    return check_password(password, password_hash)


def _session_response(user, token, refresh):
    response = Response({"access": token, "user": user})
    auth.set_refresh_cookie(response, refresh)
    return response


def _same_origin_request(request):
    """Cookie based endpoints require a JSON content type, which a cross-site form cannot send."""
    if not request.content_type.startswith("application/json"):
        raise serializers.ValidationError("Send the request as JSON.")


@api_view(["POST"])
@public
@throttle_classes([AuthThrottle])
def login(request):
    global _DUMMY_HASH
    data = valid(form(email=serializers.EmailField(), password=password_field()), request)
    found = db.call("fn_auth_find", data["email"])
    invalid = Response({"detail": "Incorrect email or password."}, status=400)
    if not found:
        _DUMMY_HASH = _DUMMY_HASH or make_password("not-a-real-password")
        check_password(data["password"], _DUMMY_HASH)
        return invalid
    if found["locked"]:
        return Response({"detail": "Too many failed attempts. Try again in 15 minutes."}, status=429)
    if not check_password(data["password"], found["password_hash"]):
        db.call("fn_auth_login_failure", found["id"], auth.client_ip(request))
        return invalid
    if found["status"] == "pending":
        return Response({"detail": "Your registration is waiting for approval by the society administrator."}, status=403)
    if found["status"] != "active":
        return Response({"detail": "This account has been disabled."}, status=403)

    refresh, digest, expires = auth.new_refresh_token()
    user = db.call("fn_auth_session_start", found["id"], digest, expires, auth.client_ip(request))
    return _session_response(user, auth.create_access_token(found["id"]), refresh)


@api_view(["GET"])
@public
def demo_accounts(request):
    """Sample sign-ins for the login screen. Empty unless demo login is enabled."""
    if not settings.DEMO_LOGIN:
        return Response({"password": None, "accounts": []})
    found = db.call("fn_auth_demo_accounts", DEMO_EMAILS + [settings.ADMIN_EMAIL]) or []
    accounts = [
        {key: row[key] for key in ("email", "full_name", "role", "is_super", "flat_no")}
        for row in found if _is_demo_password(settings.DEMO_PASSWORD, row["password_hash"])
    ]
    return Response({"password": settings.DEMO_PASSWORD if accounts else None, "accounts": accounts})


@api_view(["POST"])
@public
def refresh(request):
    _same_origin_request(request)
    old = request.COOKIES.get(auth.REFRESH_COOKIE)
    if not old:
        return Response({"detail": "Please sign in."}, status=401)
    new, digest, expires = auth.new_refresh_token()
    user = db.call("fn_auth_refresh", auth.hash_token(old), digest, expires)
    if not user:
        response = Response({"detail": "Your session has expired. Please sign in again."}, status=401)
        auth.clear_refresh_cookie(response)
        return response
    return _session_response(user, auth.create_access_token(user["id"]), new)


@api_view(["POST"])
@public
def logout(request):
    _same_origin_request(request)
    old = request.COOKIES.get(auth.REFRESH_COOKIE)
    if old:
        db.call("fn_auth_logout", auth.hash_token(old))
    response = Response({"detail": "Signed out."})
    auth.clear_refresh_cookie(response)
    return response


@api_view(["GET"])
@public
@throttle_classes([RegisterThrottle])
def society_lookup(request):
    return ok(db.call("fn_auth_society_lookup", request.query_params.get("code", "")))


@api_view(["POST"])
@public
@throttle_classes([RegisterThrottle])
def register(request):
    data = valid(form(
        society_code=serializers.CharField(max_length=20),
        flat_no=serializers.CharField(max_length=20),
        full_name=serializers.CharField(max_length=120, min_length=2),
        email=serializers.EmailField(max_length=150),
        phone=serializers.RegexField(PHONE, error_messages={"invalid": "Enter a valid phone number."}),
        resident_type=serializers.ChoiceField(choices=["owner", "tenant"]),
        password=password_field(),
    ), request)
    password = data.pop("password")
    check_strength(password)
    return ok(db.call("fn_auth_register_resident", dict(data), make_password(password), auth.client_ip(request)), status=201)


@api_view(["GET", "PATCH"])
def me(request):
    if request.method == "PATCH":
        data = valid(form(full_name=serializers.CharField(max_length=120, min_length=2),
                          phone=serializers.RegexField(PHONE, allow_blank=True, required=False)), request)
        return ok(call(request, "fn_auth_update_profile", data["full_name"], data.get("phone") or None))
    return ok(db.call("fn_auth_me", request.user.id))


@api_view(["POST"])
@throttle_classes([AuthThrottle])
def change_password(request):
    data = valid(form(current_password=password_field(), password=password_field()), request)
    current = db.call("fn_auth_password_hash", request.user.id)
    if not current or not check_password(data["current_password"], current):
        raise serializers.ValidationError({"current_password": ["The current password is not correct."]})
    check_strength(data["password"])
    call(request, "fn_auth_change_password", make_password(data["password"]))
    response = Response({"detail": "Password changed. Please sign in again."})
    auth.clear_refresh_cookie(response)
    return response
