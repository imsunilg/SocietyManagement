"""Razorpay orders and signature verification.

Without API keys (development only) a simulator creates local order ids and signs them with the
Django secret, so the same server side verification path is exercised.
"""
import hashlib
import hmac
import secrets

import requests
from django.conf import settings
from rest_framework.exceptions import APIException


class GatewayError(APIException):
    status_code = 502
    default_detail = "The payment gateway did not respond. Please try again."


class GatewayDisabled(APIException):
    status_code = 503
    default_detail = "Online payment is not configured. Record a UPI or bank payment instead."


def mode():
    if settings.RAZORPAY_KEY_ID and settings.RAZORPAY_KEY_SECRET:
        return "razorpay"
    return "simulated" if settings.ALLOW_SIMULATED_PAYMENTS else "disabled"


def create_order(amount, receipt):
    """amount is in rupees; returns the gateway order id."""
    current = mode()
    if current == "disabled":
        raise GatewayDisabled()
    if current == "simulated":
        return f"order_sim_{secrets.token_hex(10)}"
    try:
        response = requests.post(
            "https://api.razorpay.com/v1/orders",
            auth=(settings.RAZORPAY_KEY_ID, settings.RAZORPAY_KEY_SECRET),
            json={"amount": int(round(amount * 100)), "currency": "INR", "receipt": receipt},
            timeout=20,
        )
        response.raise_for_status()
        return response.json()["id"]
    except (requests.RequestException, KeyError, ValueError) as exc:
        raise GatewayError() from exc


def _secret():
    return settings.RAZORPAY_KEY_SECRET if mode() == "razorpay" else settings.SECRET_KEY


def sign(order_id, payment_id):
    return hmac.new(_secret().encode(), f"{order_id}|{payment_id}".encode(), hashlib.sha256).hexdigest()


def verify_payment(order_id, payment_id, signature):
    return mode() != "disabled" and hmac.compare_digest(sign(order_id, payment_id), signature or "")


def verify_webhook(body, signature):
    secret = settings.RAZORPAY_WEBHOOK_SECRET
    if not secret:
        return False
    return hmac.compare_digest(hmac.new(secret.encode(), body, hashlib.sha256).hexdigest(), signature or "")
