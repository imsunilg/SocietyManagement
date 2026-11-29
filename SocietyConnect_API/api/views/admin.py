"""Users, permissions, dashboards, lookups, search and reports."""
import secrets
from datetime import date

from django.contrib.auth.hashers import make_password
from django.http import HttpResponse
from rest_framework import serializers
from rest_framework.decorators import api_view, permission_classes, throttle_classes
from rest_framework.exceptions import ValidationError
from rest_framework.permissions import AllowAny
from rest_framework.response import Response

from api import pdf
from api.base import SensitiveThrottle, call, form, jsonable, ok, valid
from api.schemas import PHONE
from api.views.auth import check_strength
from api.views.operations import query_date
from api.views.resources import csv_response
from core import db

ID = serializers.IntegerField
ROLES = ["admin", "committee", "resident", "security"]


def phone_field():
    return serializers.RegexField(PHONE, required=False, allow_blank=True, error_messages={"invalid": "Enter a valid phone number."})


@api_view(["GET", "POST"])
def users(request):
    if request.method == "POST":
        data = valid(form(full_name=serializers.CharField(max_length=120, min_length=2), email=serializers.EmailField(max_length=150),
                          phone=phone_field(), role_code=serializers.ChoiceField(choices=ROLES),
                          password=serializers.CharField(max_length=128, required=False, allow_blank=True),
                          flat_id=ID(min_value=1, required=False, allow_null=True), resident_id=ID(min_value=1, required=False, allow_null=True),
                          resident_type=serializers.ChoiceField(choices=["owner", "tenant"], required=False)), request)
        password = data.pop("password", "")
        temporary = None
        if password:
            check_strength(password)
        else:
            password = temporary = f"Sc-{secrets.token_urlsafe(9)}"
        result = call(request, "fn_user_create", jsonable(data), make_password(password))
        return ok({**result, "temporary_password": temporary}, status=201)
    params = {k: v for k, v in request.query_params.items() if k in ("search", "role", "status", "page", "page_size")}
    for key in ("page", "page_size"):
        if key in params and not params[key].isdigit():
            del params[key]
    return ok(call(request, "fn_user_list", params))


@api_view(["PATCH", "DELETE"])
def user_item(request, pk):
    if request.method == "DELETE":
        call(request, "fn_user_delete", pk)
        return Response(status=204)
    data = valid(form(full_name=serializers.CharField(max_length=120, required=False), phone=phone_field(),
                      role_code=serializers.ChoiceField(choices=ROLES, required=False),
                      status=serializers.ChoiceField(choices=["active", "pending", "disabled"], required=False),
                      password=serializers.CharField(max_length=128, required=False, allow_blank=True)), request)
    password = data.pop("password", "")
    if password:
        check_strength(password)
    return ok(call(request, "fn_user_update", pk, jsonable(data), make_password(password) if password else None))


@api_view(["POST"])
def user_grant(request):
    data = valid(form(email=serializers.EmailField()), request)
    return ok(call(request, "fn_user_grant_society", data["email"]))


@api_view(["GET", "PATCH"])
def permissions(request):
    if request.method == "PATCH":
        data = valid(form(role=serializers.ChoiceField(choices=ROLES), entity=serializers.CharField(max_length=60),
                          can_view=serializers.BooleanField(required=False), can_create=serializers.BooleanField(required=False),
                          can_edit=serializers.BooleanField(required=False), can_delete=serializers.BooleanField(required=False)), request)
        role, entity = data.pop("role"), data.pop("entity")
        return ok(call(request, "fn_permission_update", role, entity, dict(data)))
    return ok(call(request, "fn_permissions_matrix"))


@api_view(["GET"])
def dashboard(request):
    return ok(call(request, "fn_dashboard"))


@api_view(["GET"])
def badges(request):
    return ok(call(request, "fn_badges"))


@api_view(["GET"])
def lookups(request):
    return ok(call(request, "fn_lookups"))


@api_view(["GET"])
def search(request):
    return ok(call(request, "fn_search", request.query_params.get("q", "")[:80]))


def _report(request, name):
    today = date.today()
    start = query_date(request, "from") if request.query_params.get("from") else date(today.year if today.month >= 4 else today.year - 1, 4, 1)
    end = query_date(request, "to")
    if (end - start).days > 366 * 10:
        raise ValidationError({"to": ["Choose a shorter period."]})
    return call(request, "fn_report", name, start, end)


@api_view(["GET"])
def report(request, name):
    return ok(_report(request, name))


@api_view(["GET"])
@throttle_classes([SensitiveThrottle])
def report_file(request, name, kind):
    data = _report(request, name)
    title = name.replace("_", " ").title() + " report"
    if kind == "csv":
        return csv_response(name, [(c["key"], c["label"]) for c in data["columns"]], data["rows"])
    response = HttpResponse(pdf.report(title, f"{pdf.day(data['from'])} to {pdf.day(data['to'])}", data["columns"], data["rows"], data["summary"]),
                            content_type="application/pdf")
    response["Content-Disposition"] = f'attachment; filename="{name}.pdf"'
    return response


@api_view(["GET"])
@permission_classes([AllowAny])
def health(request):
    db.call("fn_bootstrap_needed")
    return Response({"status": "ok", "application": "SocietyConnect"})
