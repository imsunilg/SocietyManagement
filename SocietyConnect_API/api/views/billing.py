import json

from django.http import HttpResponse
from rest_framework import serializers
from rest_framework.decorators import api_view, authentication_classes, permission_classes, throttle_classes
from rest_framework.permissions import AllowAny
from rest_framework.response import Response

from api import pdf
from api.base import SensitiveThrottle, call, form, jsonable, ok, valid
from core import db
from core.integrations import razorpay

AMOUNT = dict(max_digits=12, decimal_places=2, min_value=1)


def optional_id():
    return serializers.IntegerField(min_value=1, required=False, allow_null=True)


class Variable(serializers.Serializer):
    billing_head_id = serializers.IntegerField(min_value=1)
    flat_id = optional_id()
    amount = serializers.DecimalField(max_digits=12, decimal_places=2, min_value=0)


@api_view(["POST"])
def generate_bills(request):
    data = valid(form(period_month=serializers.DateField(), due_date=serializers.DateField(), building_id=optional_id(),
                      variable=Variable(many=True, required=False)), request)
    payload = jsonable(data)
    payload["variable"] = [jsonable(dict(v)) for v in data.get("variable", [])]
    return ok(call(request, "fn_bill_generate", payload), status=201)


@api_view(["GET"])
def bill_detail(request, pk):
    return ok(call(request, "fn_bill_detail", pk))


@api_view(["POST"])
def bill_cancel(request, pk):
    return ok(call(request, "fn_bill_cancel", pk))


@api_view(["POST"])
def bill_waive(request, pk):
    return ok(call(request, "fn_bill_waive_late_fee", pk))


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def reminders(request):
    data = valid(form(bill_id=optional_id()), request)
    return ok(call(request, "fn_bill_send_reminders", data.get("bill_id")))


@api_view(["GET"])
def ledger(request):
    flat = request.query_params.get("flat_id", "")
    return ok(call(request, "fn_flat_ledger", int(flat) if flat.isdigit() else None))


@api_view(["GET"])
def gateway_config(request):
    mode = razorpay.mode()
    from django.conf import settings

    return Response({"gateway": mode, "key_id": settings.RAZORPAY_KEY_ID if mode == "razorpay" else None})


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def create_order(request):
    data = valid(form(flat_id=optional_id(), bill_id=optional_id(),
                      amount=serializers.DecimalField(required=False, allow_null=True, **AMOUNT)), request)
    mode = razorpay.mode()
    if mode == "disabled":
        raise razorpay.GatewayDisabled()
    payment = call(request, "fn_payment_create_order", data.get("flat_id"), data.get("bill_id"), data.get("amount"))
    order_id = razorpay.create_order(payment["amount"], f"sc-{payment['payment_id']}")
    db.call("fn_payment_attach_order", payment["payment_id"], order_id)
    from django.conf import settings

    return ok({**payment, "order_id": order_id, "gateway": mode,
               "key_id": settings.RAZORPAY_KEY_ID if mode == "razorpay" else None}, status=201)


def _confirm(request, order_id, payment_id, signature):
    call(request, "fn_payment_for_order", order_id)  # the order must belong to the caller
    if not razorpay.verify_payment(order_id, payment_id, signature):
        db.call("fn_payment_gateway_failed", order_id, "Signature verification failed")
        return Response({"detail": "Payment verification failed. No amount has been credited."}, status=400)
    return ok(db.call("fn_payment_gateway_success", order_id, payment_id))


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def verify_payment(request):
    data = valid(form(razorpay_order_id=serializers.CharField(max_length=80),
                      razorpay_payment_id=serializers.CharField(max_length=80),
                      razorpay_signature=serializers.CharField(max_length=200)), request)
    return _confirm(request, data["razorpay_order_id"], data["razorpay_payment_id"], data["razorpay_signature"])


@api_view(["POST"])
def payment_failed(request):
    data = valid(form(order_id=serializers.CharField(max_length=80), reason=serializers.CharField(max_length=300, required=False)), request)
    call(request, "fn_payment_for_order", data["order_id"])
    db.call("fn_payment_gateway_failed", data["order_id"], data.get("reason", "Payment was not completed"))
    return Response({"detail": "Payment marked as failed."})


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def simulate_payment(request):
    """Stands in for the Razorpay checkout window while no test keys are configured."""
    if razorpay.mode() != "simulated":
        return Response({"detail": "The payment simulator is not available."}, status=404)
    data = valid(form(order_id=serializers.CharField(max_length=80),
                      outcome=serializers.ChoiceField(choices=["success", "failure"])), request)
    order = data["order_id"]
    if data["outcome"] == "failure":
        call(request, "fn_payment_for_order", order)
        db.call("fn_payment_gateway_failed", order, "Declined in the payment simulator")
        return Response({"detail": "The payment was declined.", "status": "failed"})
    payment_id = order.replace("order_", "pay_", 1)
    return _confirm(request, order, payment_id, razorpay.sign(order, payment_id))


@api_view(["POST"])
@authentication_classes([])
@permission_classes([AllowAny])
def webhook(request):
    body = request.body
    if not razorpay.verify_webhook(body, request.headers.get("X-Razorpay-Signature")):
        return Response({"detail": "Invalid signature."}, status=400)
    try:
        event = json.loads(body)
        entity = event["payload"]["payment"]["entity"]
        order_id, payment_id = entity["order_id"], entity["id"]
    except (ValueError, KeyError, TypeError):
        return Response({"detail": "Ignored."})
    if event.get("event") == "payment.captured":
        db.call("fn_payment_gateway_success", order_id, payment_id)
    elif event.get("event") == "payment.failed":
        db.call("fn_payment_gateway_failed", order_id, entity.get("error_description") or "Payment failed")
    return Response({"detail": "Processed."})


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def manual_payment(request):
    data = valid(form(
        flat_id=optional_id(), bill_id=optional_id(), amount=serializers.DecimalField(**AMOUNT),
        method=serializers.ChoiceField(choices=["upi", "bank_transfer", "cash", "cheque"]),
        reference_no=serializers.CharField(max_length=80, required=False, allow_blank=True),
        proof_file_id=optional_id(), notes=serializers.CharField(max_length=500, required=False, allow_blank=True),
        paid_at=serializers.DateTimeField(required=False, allow_null=True),
        approve_now=serializers.BooleanField(required=False),
    ), request)
    return ok(call(request, "fn_payment_record_manual", jsonable(data)), status=201)


@api_view(["GET"])
def payment_summary(request):
    return ok(call(request, "fn_payment_summary"))


@api_view(["POST"])
def decide_payment(request, pk, decision):
    data = valid(form(reason=serializers.CharField(max_length=300, required=False, allow_blank=True)), request)
    return ok(call(request, "fn_payment_decide", pk, decision, data.get("reason")))


@api_view(["GET"])
def receipt(request, pk):
    return ok(call(request, "fn_payment_receipt", pk))


@api_view(["GET"])
def receipt_pdf(request, pk):
    data = call(request, "fn_payment_receipt", pk)
    response = HttpResponse(pdf.receipt(data), content_type="application/pdf")
    response["Content-Disposition"] = f'attachment; filename="{data["receipt_no"]}.pdf"'
    return response
