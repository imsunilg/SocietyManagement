"""Input validation for every writable resource. Unknown fields are dropped; the database
additionally enforces required values, permissions and cross-society references."""
from decimal import Decimal

from rest_framework import serializers
from rest_framework.exceptions import ValidationError

PHONE = r"^\+?[0-9][0-9 \-]{2,14}$"


def text(limit=200):
    return lambda: serializers.CharField(max_length=limit, allow_blank=True, allow_null=True, required=False)


def phone():
    return serializers.RegexField(PHONE, allow_blank=True, allow_null=True, required=False,
                                  error_messages={"invalid": "Enter a valid phone number."})


def email():
    return serializers.EmailField(max_length=150, allow_blank=True, allow_null=True, required=False)


def integer(low=None, high=None):
    return lambda: serializers.IntegerField(min_value=low, max_value=high, allow_null=True, required=False)


def money(low=Decimal("0")):
    return lambda: serializers.DecimalField(max_digits=12, decimal_places=2, min_value=low, allow_null=True, required=False)


def choice(*values):
    return lambda: serializers.ChoiceField(choices=values, allow_blank=True, allow_null=True, required=False)


def boolean():
    return serializers.BooleanField(allow_null=True, required=False)


def date():
    return serializers.DateField(allow_null=True, required=False)


def datetime():
    return serializers.DateTimeField(allow_null=True, required=False)


def time():
    return serializers.TimeField(allow_null=True, required=False)


ref = integer(1)
LONG = text(4000)

PRIORITY = choice("low", "medium", "high", "urgent")
VEHICLE_TYPE = choice("two_wheeler", "four_wheeler", "bicycle", "other")

SCHEMAS = {
    "societies": dict(name=text(120), code=lambda: serializers.RegexField(r"^[A-Za-z0-9\-]{3,20}$", required=False,
                      error_messages={"invalid": "Use 3-20 letters, digits or hyphens."}),
                      registration_no=text(60), address=text(300), city=text(80), state=text(80),
                      pincode=lambda: serializers.RegexField(r"^[0-9]{4,10}$", required=False, allow_blank=True, allow_null=True),
                      contact_email=email, contact_phone=phone, late_fee_type=choice("none", "flat", "percent"),
                      late_fee_value=money(), grace_days=integer(0, 90), approval_threshold=money(), is_active=boolean),
    "buildings": dict(name=text(80), wing=text(20), floors=integer(0, 200), description=text(500)),
    "flats": dict(building_id=ref, flat_no=text(20), floor=integer(-5, 200), flat_type=text(20), area_sqft=money(),
                  occupancy_status=choice("owner_occupied", "rented", "vacant"), maintenance_amount=money(), notes=text(500)),
    "residents": dict(flat_id=ref, full_name=text(120), email=email, phone=phone, resident_type=choice("owner", "tenant"),
                      is_primary=boolean, move_in_date=date, move_out_date=date, agreement_end_date=date,
                      status=choice("active", "pending", "moved_out")),
    "tenant_renewals": dict(agreement_end_date=date),
    "family_members": dict(flat_id=ref, full_name=text(120), relation=text(40), age=integer(0, 130), phone=phone),
    "shifting": dict(flat_id=ref, move_type=choice("move_in", "move_out"), move_date=date, contact_name=text(120),
                     contact_phone=phone, vehicle_no=text(20), notes=text(500),
                     status=choice("requested", "approved", "completed", "rejected")),
    "billing_heads": dict(name=text(80), charge_type=choice("fixed", "per_sqft", "variable"), amount=money(), is_active=boolean),
    "flat_charges": dict(flat_id=ref, billing_head_id=ref, amount=money()),
    "complaints": dict(flat_id=ref, category=choice("plumbing", "electrical", "housekeeping", "lift", "security",
                       "water_supply", "parking", "noise", "pets", "other"), title=text(150), description=LONG, priority=PRIORITY),
    "staff": dict(full_name=text(120), staff_role=choice("electrician", "plumber", "cleaner", "technician", "security",
                  "gardener", "manager", "other"), phone=phone, email=email, shift_start=time, shift_end=time,
                  work_days=text(40), salary=money(), join_date=date, status=choice("active", "inactive")),
    "attendance": dict(staff_id=ref, attendance_date=date, status=choice("present", "absent", "half_day", "leave"),
                       check_in=time, check_out=time, notes=text(300)),
    "tasks": dict(staff_id=ref, complaint_id=ref, title=text(200), description=LONG, priority=PRIORITY,
                  scheduled_date=date, due_date=date, status=choice("pending", "in_progress", "completed", "cancelled")),
    "vendors": dict(name=text(120), service_type=text(80), contact_person=text(120), phone=phone, email=email,
                    gstin=text(20), contract_end_date=date, status=choice("active", "inactive")),
    "expense_categories": dict(name=text(80)),
    "expenses": dict(category_id=ref, vendor_id=ref, title=text(150), description=LONG, amount=money(Decimal("0.01")),
                     expense_date=date, receipt_file_id=ref),
    "incomes": dict(source=text(150), category=choice("rental", "interest", "amenity", "penalty", "donation",
                    "advertisement", "other"), amount=money(Decimal("0.01")), income_date=date, reference=text(80), description=text(500)),
    "visitors": dict(flat_id=ref, name=text(120), phone=phone, purpose=text(150),
                     visitor_type=choice("guest", "delivery", "service", "cab", "domestic_help", "other"),
                     company=text(80), vehicle_no=text(20), photo_file_id=ref, expected_at=datetime, valid_until=datetime),
    "helpers": dict(full_name=text(120), helper_type=choice("maid", "driver", "cook", "nanny", "other"), phone=phone,
                    address=text(300), id_proof_type=text(40), photo_file_id=ref, status=choice("active", "blocked"),
                    id_proof_number=lambda: serializers.RegexField(r"^[A-Za-z0-9 \-]{4,30}$", required=False,
                        allow_blank=True, allow_null=True, error_messages={"invalid": "Enter 4-30 letters or digits."})),
    "announcements": dict(building_id=ref, title=text(150), body=LONG,
                          category=choice("general", "emergency", "festival", "water", "electricity", "maintenance"),
                          priority=choice("normal", "important", "urgent"), publish_at=datetime, expires_at=datetime),
    "amenities": dict(name=text(80), amenity_type=choice("clubhouse", "gym", "swimming_pool", "party_hall", "sports_court",
                      "community_space"), description=text(1000), location=text(120), capacity=integer(1, 2000),
                      is_exclusive=boolean, open_time=time, close_time=time, slot_minutes=integer(15, 720),
                      fee_per_slot=money(), requires_approval=boolean, max_advance_days=integer(1, 365),
                      cancel_before_hours=integer(0, 720), max_bookings_per_month=integer(1, 500), is_active=boolean),
    "lost_found": dict(item_type=choice("lost", "found"), title=text(150), description=LONG, location=text(150),
                       event_date=date, photo_file_id=ref, status=choice("open", "claimed", "returned", "closed")),
    "listings": dict(title=text(150), description=LONG, listing_type=choice("sale", "exchange", "free"), price=money(),
                     category=text(60), image_file_id=ref, status=choice("active", "sold", "expired"), expires_at=date),
    "events": dict(title=text(150), description=LONG, location=text(150), starts_at=datetime, ends_at=datetime,
                   capacity=integer(1, 100000), registration_deadline=datetime, image_file_id=ref,
                   status=choice("scheduled", "cancelled", "completed")),
    "utilities": dict(building_id=ref, utility=choice("water", "electricity", "gas", "other"),
                      issue_type=choice("outage", "schedule", "shutdown"), title=text(150), description=LONG,
                      starts_at=datetime, ends_at=datetime, status=choice("reported", "acknowledged", "resolved")),
    "vehicles": dict(flat_id=ref, registration_no=lambda: serializers.RegexField(r"^[A-Za-z0-9 \-]{4,20}$", required=False,
                     error_messages={"invalid": "Enter a valid registration number."}),
                     vehicle_type=VEHICLE_TYPE, make_model=text(80), color=text(30)),
    "parking": dict(building_id=ref, slot_no=text(20), slot_type=choice("resident", "visitor"), vehicle_type=VEHICLE_TYPE,
                    status=choice("available", "occupied", "reserved", "maintenance"), flat_id=ref, vehicle_id=ref, visitor_id=ref),
    "violations": dict(vehicle_no=text(20), location=text(150), description=text(1000), photo_file_id=ref,
                       status=choice("open", "resolved", "dismissed"), resolution=text(500)),
    "pets": dict(flat_id=ref, name=text(60), pet_type=text(40), breed=text(60), vaccinated=boolean, vaccination_due=date,
                 photo_file_id=ref, notes=text(500)),
    "documents": dict(title=text(150), category=choice("bylaws", "minutes", "noc", "circular", "pet_guidelines", "rules", "other"),
                      description=text(1000), file_id=ref, visibility=choice("all", "committee", "admin")),
    "emergency_categories": dict(name=text(60), description=text(300), is_active=boolean),
    "emergency_contacts": dict(name=text(120), contact_role=text(80), phone=phone, sort_order=integer(0, 1000)),
}


def validate_fields(fields, data):
    """Validates only the fields that were sent. Empty strings become null."""
    if not isinstance(data, dict):
        raise ValidationError("Send a JSON object.")
    cleaned, errors = {}, {}
    for name, factory in fields.items():
        if name not in data:
            continue
        value = data[name]
        if value is None or (isinstance(value, str) and not value.strip()):
            cleaned[name] = None
            continue
        try:
            result = factory().run_validation(value)
        except ValidationError as exc:
            errors[name] = exc.detail
            continue
        if hasattr(result, "isoformat"):
            result = result.isoformat()
        elif not isinstance(result, (str, int, bool)):
            result = str(result)
        cleaned[name] = result
    if errors:
        raise ValidationError(errors)
    return cleaned


def validate_resource(entity, data):
    fields = SCHEMAS.get(entity)
    if fields is None:
        raise ValidationError("These records cannot be edited directly.")
    return validate_fields(fields, data)
