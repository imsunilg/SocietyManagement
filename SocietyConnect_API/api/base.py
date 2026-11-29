"""Shared helpers for the API views."""
from rest_framework import serializers
from rest_framework.response import Response
from rest_framework.throttling import ScopedRateThrottle, SimpleRateThrottle

from core import db, files
from core.auth import context


def ok(payload, status=200):
    return Response(files.add_links(payload), status=status)


def call(request, function, *args):
    """Calls a context aware database function on behalf of the signed in user."""
    return db.call(function, context(request), *args)


def valid(serializer_class, request):
    serializer = serializer_class(data=request.data)
    serializer.is_valid(raise_exception=True)
    return serializer.validated_data


def form(**fields):
    """Creates a serializer class from keyword fields."""
    return type("Form", (serializers.Serializer,), fields)


def jsonable(data):
    out = {}
    for key, value in data.items():
        if hasattr(value, "isoformat"):
            value = value.isoformat()
        elif value is not None and not isinstance(value, (str, int, bool, list, dict)):
            value = str(value)
        out[key] = value
    return out


class _Scoped(SimpleRateThrottle):
    """Rate limit for one sensitive group of endpoints, per user or per IP."""

    def get_cache_key(self, request, view):
        ident = request.user.id if request.user else self.get_ident(request)
        return f"throttle_{self.scope}_{ident}"


class AuthThrottle(_Scoped):
    scope = "auth"


class RegisterThrottle(_Scoped):
    scope = "register"


class SensitiveThrottle(_Scoped):
    scope = "sensitive"


__all__ = ["ok", "call", "valid", "form", "jsonable", "AuthThrottle", "RegisterThrottle", "SensitiveThrottle", "ScopedRateThrottle"]
