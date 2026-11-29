"""One REST interface for all resources registered in the database (list, create, read, update, delete, CSV)."""
import csv

from django.http import HttpResponse
from rest_framework.decorators import api_view
from rest_framework.response import Response

from api.base import call, ok
from api.schemas import validate_resource
from core import crypto

RESERVED = {"search", "sort", "page", "page_size", "date_from", "date_to"}


def list_params(request):
    query = request.query_params
    params = {key: query[key] for key in RESERVED if query.get(key)}
    for key in ("page", "page_size"):
        if key in params and not (params[key].isdigit() and len(params[key]) < 7):
            del params[key]
    params["filters"] = {k: v for k, v in query.items() if k not in RESERVED}
    return params


def prepare(entity, request):
    data = validate_resource(entity, request.data)
    if entity == "helpers" and "id_proof_number" in data:
        number = data.pop("id_proof_number")
        if number:  # identity numbers are stored encrypted; only the last four characters stay readable
            data["id_proof_enc"] = crypto.encrypt(number)
            data["id_proof_last4"] = number.replace(" ", "")[-4:]
    return data


@api_view(["GET", "POST"])
def collection(request, entity):
    if request.method == "POST":
        return ok(call(request, "fn_crud_create", entity, prepare(entity, request)), status=201)
    return ok(call(request, "fn_crud_list", entity, list_params(request)))


@api_view(["GET", "PATCH", "DELETE"])
def item(request, entity, pk):
    if request.method == "PATCH":
        return ok(call(request, "fn_crud_update", entity, pk, prepare(entity, request)))
    if request.method == "DELETE":
        call(request, "fn_crud_delete", entity, pk)
        return Response(status=204)
    return ok(call(request, "fn_crud_get", entity, pk))


def csv_safe(value):
    """Prevents spreadsheet formula injection."""
    if isinstance(value, (list, dict)):
        value = ", ".join(str(v) for v in value) if isinstance(value, list) else str(value)
    if isinstance(value, str) and value[:1] in ("=", "+", "-", "@", "\t", "\r"):
        return "'" + value
    return "" if value is None else value


def csv_response(filename, columns, rows):
    response = HttpResponse(content_type="text/csv; charset=utf-8")
    response["Content-Disposition"] = f'attachment; filename="{filename}.csv"'
    response.write("﻿")
    writer = csv.writer(response)
    writer.writerow([label for _, label in columns])
    for row in rows:
        writer.writerow([csv_safe(row.get(key)) for key, _ in columns])
    return response


@api_view(["GET"])
def export(request, entity):
    params = list_params(request)
    rows, page = [], 1
    while page <= 40:
        result = call(request, "fn_crud_list", entity, {**params, "page": page, "page_size": 500})
        rows.extend(result["items"])
        if len(rows) >= result["total"] or not result["items"]:
            break
        page += 1
    keys = [k for k in (rows[0] if rows else {}) if not (
        k.startswith("_") or k.endswith("_id") or k.endswith("_list")
        or k in ("id", "deleted_at", "options", "pass_code", "otp", "otp_attempts"))]
    return csv_response(entity, [(k, k.replace("_", " ").title()) for k in keys], rows)
