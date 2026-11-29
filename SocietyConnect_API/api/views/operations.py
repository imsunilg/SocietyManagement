"""Complaints, visitors, domestic help, amenities, staff, expenses, parking and SOS."""
from datetime import date

from rest_framework import serializers
from rest_framework.decorators import api_view, throttle_classes
from rest_framework.exceptions import ValidationError

from api.base import SensitiveThrottle, call, form, jsonable, ok, valid
from core import crypto

ID = serializers.IntegerField


def note(limit=1000):
    return serializers.CharField(max_length=limit, required=False, allow_blank=True)


def optional_id():
    return serializers.IntegerField(min_value=1, required=False, allow_null=True)


def query_date(request, name="date"):
    value = request.query_params.get(name)
    if not value:
        return date.today()
    try:
        return date.fromisoformat(value)
    except ValueError as exc:
        raise ValidationError({name: ["Use the YYYY-MM-DD format."]}) from exc


# complaints -------------------------------------------------------------------
@api_view(["GET"])
def complaint_detail(request, pk):
    return ok(call(request, "fn_complaint_detail", pk))


@api_view(["POST"])
def complaint_attach(request, pk):
    data = valid(form(file_id=ID(min_value=1)), request)
    return ok(call(request, "fn_complaint_attach", pk, data["file_id"]), status=201)


@api_view(["POST"])
def complaint_action(request, pk, action):
    data = valid(form(comment=note(), staff_id=optional_id(), is_internal=serializers.BooleanField(required=False),
                      rating=serializers.IntegerField(min_value=1, max_value=5, required=False)), request)
    return ok(call(request, "fn_complaint_action", pk, action, jsonable(data)))


# visitors ---------------------------------------------------------------------
@api_view(["POST"])
def visitor_decision(request, pk):
    data = valid(form(decision=serializers.ChoiceField(choices=["approved", "rejected"]), note=note(300)), request)
    return ok(call(request, "fn_visitor_decide", pk, data["decision"], data.get("note")))


@api_view(["POST"])
def visitor_gate(request, pk, action):
    return ok(call(request, "fn_visitor_gate", pk, action))


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def visitor_verify(request):
    data = valid(form(code=serializers.CharField(max_length=40), visitor_id=optional_id()), request)
    return ok(call(request, "fn_visitor_verify", data["code"], data.get("visitor_id")))


@api_view(["GET"])
def visitor_stats(request):
    return ok(call(request, "fn_visitor_stats"))


@api_view(["GET"])
def directory(request):
    return ok(call(request, "fn_directory", request.query_params.get("search", "")[:80]))


# domestic helpers --------------------------------------------------------------
@api_view(["POST"])
def helper_access(request, pk):
    data = valid(form(flat_id=optional_id(), status=serializers.ChoiceField(choices=["pending", "approved", "revoked"])), request)
    return ok(call(request, "fn_helper_set_access", pk, data.get("flat_id"), data["status"]))


@api_view(["POST"])
def helper_gate(request, pk, action):
    return ok(call(request, "fn_helper_gate", pk, action))


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def helper_id_proof(request, pk):
    """Reveals the full identity number to an administrator; every access is audited."""
    data = call(request, "fn_helper_id_proof", pk)
    return ok({"id_proof_type": data["id_proof_type"],
               "id_proof_number": crypto.decrypt(data["id_proof_enc"]) if data["id_proof_enc"] else None})


# amenities ----------------------------------------------------------------------
@api_view(["GET"])
def availability(request, pk):
    return ok(call(request, "fn_amenity_availability", pk, query_date(request)))


@api_view(["POST"])
def book(request):
    data = valid(form(amenity_id=ID(min_value=1), booking_date=serializers.DateField(), start_time=serializers.TimeField(),
                      end_time=serializers.TimeField(), guests=serializers.IntegerField(min_value=1, max_value=2000, required=False),
                      flat_id=optional_id(), notes=note(300)), request)
    return ok(call(request, "fn_booking_create", jsonable(data)), status=201)


@api_view(["POST"])
def booking_action(request, pk, action):
    data = valid(form(reason=note(300)), request)
    return ok(call(request, "fn_booking_action", pk, action, data.get("reason")))


# staff ---------------------------------------------------------------------------
@api_view(["GET", "POST"])
def attendance(request):
    if request.method == "POST":
        data = valid(form(staff_id=ID(min_value=1), attendance_date=serializers.DateField(required=False),
                          status=serializers.ChoiceField(choices=["present", "absent", "half_day", "leave"], required=False),
                          check_in=serializers.TimeField(required=False, allow_null=True),
                          check_out=serializers.TimeField(required=False, allow_null=True), notes=note(300)), request)
        return ok(call(request, "fn_attendance_mark", jsonable(data)))
    return ok(call(request, "fn_attendance_sheet", query_date(request)))


@api_view(["POST"])
def task_status(request, pk):
    data = valid(form(status=serializers.ChoiceField(choices=["pending", "in_progress", "completed", "cancelled"])), request)
    return ok(call(request, "fn_task_set_status", pk, data["status"]))


# expenses --------------------------------------------------------------------------
@api_view(["POST"])
def expense_action(request, pk, action):
    data = valid(form(reason=note(300), paid_at=serializers.DateField(required=False, allow_null=True),
                      payment_method=serializers.ChoiceField(choices=["bank_transfer", "upi", "cheque", "cash"], required=False),
                      payment_ref=note(80)), request)
    return ok(call(request, "fn_expense_action", pk, action, jsonable(data)))


# parking -----------------------------------------------------------------------------
@api_view(["POST"])
def parking_allocate(request, pk):
    data = valid(form(vehicle_id=optional_id(), visitor_id=optional_id(), flat_id=optional_id()), request)
    return ok(call(request, "fn_parking_allocate", pk, data.get("vehicle_id"), data.get("visitor_id"), data.get("flat_id")))


@api_view(["POST"])
def parking_release(request, pk):
    return ok(call(request, "fn_parking_release", pk))


# emergency --------------------------------------------------------------------------------
@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def sos_raise(request):
    data = valid(form(category_id=ID(min_value=1), message=note(500)), request)
    return ok(call(request, "fn_sos_raise", data["category_id"], data.get("message")), status=201)


@api_view(["POST"])
def sos_update(request, pk, action):
    data = valid(form(notes=note(500)), request)
    return ok(call(request, "fn_sos_update", pk, action, data.get("notes")))
