"""Turns database and validation errors into consistent JSON: {"detail": str, "errors": {field: [..]}}."""
import logging

import psycopg
from psycopg_pool import PoolTimeout
from rest_framework import exceptions
from rest_framework.response import Response
from rest_framework.views import exception_handler as drf_exception_handler

log = logging.getLogger("societyconnect.api")

CUSTOM_STATES = {"SC400": 400, "SC401": 401, "SC403": 403, "SC404": 404, "SC409": 409}

CONSTRAINT_MESSAGES = {
    "ux_users_email": "An account with this email already exists.",
    "ux_societies_code": "A society with this code already exists.",
    "ux_buildings_name": "A building with this name already exists.",
    "ux_flats_no": "This flat number already exists.",
    "ux_billing_heads": "A billing head with this name already exists.",
    "ux_flat_charges": "This flat already has a charge for this billing head.",
    "ux_amenity_name": "An amenity with this name already exists.",
    "ux_vehicle_reg": "This vehicle is already registered.",
    "ux_slot_no": "This parking slot number already exists.",
    "ux_slot_vehicle": "This vehicle already has a parking slot.",
    "ux_expcat": "This category already exists.",
    "ux_votes_flat": "Your flat has already voted.",
    "votes_poll_id_user_id_key": "You have already voted.",
    "residents_check": "The move-out date cannot be before the move-in date.",
    "announcements_check": "The expiry time must be after the publish time.",
    "amenities_check": "Closing time must be after opening time.",
    "events_check": "The event cannot end before it starts.",
    "utility_issues_check": "The end time cannot be before the start time.",
    "amenity_bookings_check": "The end time must be after the start time.",
}


def database_error(exc):
    state = exc.sqlstate or ""
    diag = exc.diag
    message = diag.message_primary or "The request could not be completed."
    constraint = diag.constraint_name or ""
    if state in CUSTOM_STATES:
        return CUSTOM_STATES[state], message
    if state == "23505":
        return 409, CONSTRAINT_MESSAGES.get(constraint, "This record already exists.")
    if state == "23503":
        return 409, "This record is linked to other data."
    if state == "23514":
        return 400, CONSTRAINT_MESSAGES.get(constraint, "One of the values is not allowed.")
    if state == "23502":
        column = (diag.column_name or "a field").replace("_id", "").replace("_", " ")
        return 400, f"Please provide {column}."
    if state.startswith("22"):
        return 400, "One of the values has an invalid format."
    return None


def exception_handler(exc, context):
    if isinstance(exc, psycopg.Error):
        mapped = database_error(exc)
        if mapped:
            return Response({"detail": mapped[1]}, status=mapped[0])
        log.exception("Database error", exc_info=exc)
        status = 503 if isinstance(exc, psycopg.OperationalError) else 500
        return Response({"detail": "A database error occurred. Please try again."}, status=status)
    if isinstance(exc, PoolTimeout):
        return Response({"detail": "The database is not reachable."}, status=503)
    if isinstance(exc, exceptions.ValidationError):
        errors = exc.detail if isinstance(exc.detail, dict) else {"non_field_errors": exc.detail}
        field, messages = next(iter(errors.items()))
        first = messages[0] if isinstance(messages, list) and messages else messages
        label = "" if field == "non_field_errors" else f"{field.replace('_id', '').replace('_', ' ').capitalize()}: "
        return Response({"detail": f"{label}{first}", "errors": errors}, status=400)
    if isinstance(exc, exceptions.Throttled):
        return Response({"detail": f"Too many requests. Try again in {int(exc.wait or 60)} seconds."}, status=429)

    response = drf_exception_handler(exc, context)
    if response is None:
        log.exception("Unhandled error", exc_info=exc)
        return Response({"detail": "Something went wrong on the server."}, status=500)
    return response
