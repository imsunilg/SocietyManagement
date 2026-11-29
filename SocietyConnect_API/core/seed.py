"""Realistic demo data for development. Everything is created through the same database functions the
application uses, so permissions, numbering, notifications and balances are consistent."""
import io
import os
import random
from datetime import date, datetime, time, timedelta

from django.conf import settings
from django.contrib.auth.hashers import make_password
from django.utils import timezone

from api import pdf
from core import crypto, db, files

random.seed(42)

FLAT_NUMBERS = ["101", "102", "108", "201", "204", "207", "301", "302", "305", "401", "406", "501", "503", "504"]
FIRST = ["Aarav", "Aditi", "Amit", "Ananya", "Arjun", "Deepa", "Dinesh", "Gauri", "Harsh", "Isha", "Kabir", "Kavita",
         "Manish", "Neha", "Nikhil", "Priya", "Rajesh", "Ritu", "Sachin", "Shreya", "Suresh", "Swati", "Tanvi", "Varun",
         "Vivek", "Asha", "Prakash", "Leena", "Omkar", "Pallavi"]
LAST = ["Kulkarni", "Deshmukh", "Patil", "Joshi", "Sharma", "Iyer", "Gokhale", "Bhosale", "More", "Chavan", "Rao",
        "Gupta", "Apte", "Sawant", "Naik", "Kale"]
NAMED_OWNERS = {"A-101": "Sneha Joshi", "A-102": "Anil Shinde", "B-204": "Meera Deshpande", "C-301": "Pooja Nair",
                "D-503": "Vikram Jadhav", "A-406": "Sunita Pawar", "B-108": "Rahul Mehta", "C-207": "Farah Khan"}


def add_months(month, count):
    index = month.year * 12 + month.month - 1 + count
    return date(index // 12, index % 12 + 1, 1)


def at(day_offset=0, hour=10, minute=0):
    day = timezone.localdate() + timedelta(days=day_offset)
    return timezone.make_aware(datetime.combine(day, time(hour, minute)))


def iso(day_offset=0):
    return (timezone.localdate() + timedelta(days=day_offset)).isoformat()


class Seeder:
    def __init__(self, super_id, log):
        self.super_id = super_id
        self.log = log
        self.password = make_password(os.environ.get("DEMO_PASSWORD", "Society@123"))
        self.sid = None
        self.flats = {}

    def ctx(self, uid=None):
        return {"uid": uid or self.super_id, "sid": self.sid, "ip": "seed"}

    def call(self, function, *args, uid=None):
        return db.call(function, self.ctx(uid), *args)

    def add(self, entity, uid=None, **data):
        return self.call("fn_crud_create", entity, data, uid=uid)["id"]

    def edit(self, entity, pk, uid=None, **data):
        return self.call("fn_crud_update", entity, pk, data, uid=uid)

    def user(self, role, name, email, phone, flat=None, resident_type="owner", resident_id=None):
        data = {"role_code": role, "full_name": name, "email": email, "phone": phone}
        if flat:
            data.update(flat_id=self.flats[flat], resident_type=resident_type)
        if resident_id:
            data["resident_id"] = resident_id
        return self.call("fn_user_create", data, self.password)["id"]

    def file(self, name, data, uid=None):
        _, mime = files.validate(name, data)
        relative = f"{self.sid}/seed-{name}"
        target = settings.MEDIA_ROOT / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        return self.call("fn_file_create", "local", relative, name, mime, len(data), uid=uid)["id"]

    def png_file(self, name, color, uid=None):
        return self.file(name, _png(color), uid=uid)

    def pdf_file(self, name, title, lines, uid=None):
        return self.file(name, pdf.simple(title, lines), uid=uid)

    # ---------------------------------------------------------------- main
    def run(self):
        self.society()
        self.people()
        self.staff_and_vendors()
        self.billing()
        self.finance()
        self.complaints()
        self.visitors()
        self.community()
        self.parking_pets_helpers()
        db.call("fn_jobs_run")
        db.call("fn_seed_finalize", self.sid)
        self.second_society()
        self.log("Demo data loaded. Demo password: " + os.environ.get("DEMO_PASSWORD", "Society@123"))

    def society(self):
        self.sid = self.call("fn_crud_create", "societies", {
            "name": "Shree Omkar CHS", "code": "OMKARCHS", "registration_no": "PNA/HSG/(TC)/4521/2012",
            "address": "Survey 41, Baner Road", "city": "Pune", "state": "Maharashtra", "pincode": "411045",
            "contact_email": "office@omkar.local", "contact_phone": "020 4012 3456",
            "late_fee_type": "flat", "late_fee_value": 200, "grace_days": 5, "approval_threshold": 25000})["id"]
        heads = self.call("fn_crud_list", "billing_heads", {})["items"]
        amounts = {"Maintenance charges": 3200, "Sinking fund": 300, "Water charges": 300}
        for head in heads:
            self.edit("billing_heads", head["id"], amount=amounts[head["name"]])
        for wing in "ABCD":
            building = self.add("buildings", name=f"Wing {wing}", wing=wing, floors=5)
            for number in FLAT_NUMBERS:
                flat_no = f"{wing}-{number}"
                big = number.endswith(("1", "4"))
                self.flats[flat_no] = self.add(
                    "flats", building_id=building, flat_no=flat_no, floor=int(number[0]),
                    flat_type="2BHK" if big else "1BHK", area_sqft=950 if big else 650,
                    maintenance_amount=3200 if flat_no == "B-204" else (3200 if big else 2900))

    def people(self):
        self.admin = self.user("admin", "Rohit Kulkarni", "admin@omkar.local", "98220 11001")
        vacant = {"D-102", "D-401"}
        rented = {"A-201", "A-302", "B-305", "B-501", "C-102", "C-406", "D-204", "D-301"}
        names = random.sample([f"{f} {l}" for f in FIRST for l in LAST], 80)
        owners = {}
        for index, (flat_no, flat_id) in enumerate(self.flats.items()):
            if flat_no in vacant:
                continue
            name = NAMED_OWNERS.get(flat_no) or names.pop()
            phone = f"98{random.randint(10000000, 99999999)}"
            owner = {"flat_id": flat_id, "full_name": name, "phone": phone, "resident_type": "owner", "is_primary": flat_no not in rented,
                     "email": f"{name.lower().replace(' ', '.')}{index}@example.com",
                     "move_in_date": iso(-random.randint(400, 2500))}
            owners[flat_no] = self.add("residents", **owner)
            if flat_no in rented:
                tenant = names.pop()
                agreement = {"B-305": 20, "D-204": 27}.get(flat_no, random.randint(60, 330))
                self.add("residents", flat_id=flat_id, full_name=tenant, phone=f"97{random.randint(10000000, 99999999)}",
                         resident_type="tenant", is_primary=True, email=f"{tenant.lower().replace(' ', '.')}@example.net",
                         move_in_date=iso(-365 + agreement), agreement_end_date=iso(agreement))
            for relation, age in random.sample([("Spouse", 36), ("Son", 9), ("Daughter", 12), ("Father", 67), ("Mother", 63)], random.randint(1, 3)):
                self.add("family_members", flat_id=flat_id, full_name=f"{random.choice(FIRST)} {name.split()[-1]}", relation=relation, age=age)

        self.committee = self.user("committee", "Sneha Joshi", "committee@omkar.local", "98220 11002", resident_id=owners["A-101"])
        self.resident = self.user("resident", "Meera Deshpande", "resident@omkar.local", "98220 11003", resident_id=owners["B-204"])
        self.anil = self.user("resident", "Anil Shinde", "anil@omkar.local", "98220 11005", resident_id=owners["A-102"])
        tenant = self.call("fn_crud_list", "residents", {"filters": {"flat_id": self.flats["B-305"], "resident_type": "tenant"}})["items"][0]
        self.tenant = self.user("resident", tenant["full_name"], "tenant@omkar.local", "98220 11006", resident_id=tenant["id"])
        self.guard = self.user("security", "S. Patil", "guard@omkar.local", "98220 11004")
        db.call("fn_auth_register_resident", {"society_code": "OMKARCHS", "flat_no": "D-401", "full_name": "Kiran Thakur",
                "email": "kiran.thakur@example.com", "phone": "9890012345", "resident_type": "owner"}, self.password, "seed")

    def staff_and_vendors(self):
        people = [("Ganesh Wagh", "plumber"), ("Imran Shaikh", "electrician"), ("Lata Gaikwad", "cleaner"),
                  ("Raju Kamble", "cleaner"), ("Mohan Salunkhe", "gardener"), ("Santosh Patil", "security"),
                  ("Balu Jagtap", "security"), ("Nitin Pawar", "technician"), ("Vandana Kadam", "manager"),
                  ("Sunil Lokhande", "security"), ("Asif Pathan", "technician")]
        self.staff = {}
        for index, (name, role) in enumerate(people):
            self.staff[name] = self.add("staff", full_name=name, staff_role=role, phone=f"90110 {22000 + index}",
                                        shift_start="06:00" if role == "security" else "09:00",
                                        shift_end="14:00" if role == "security" else "18:00",
                                        salary=14000 + index * 900, join_date=iso(-900 + index * 40))
        for offset in range(-12, 1):
            for name, staff_id in self.staff.items():
                status = random.choices(["present", "absent", "half_day", "leave"], [88, 4, 4, 4])[0]
                if offset == 0:
                    status = "present"
                    self.call("fn_attendance_mark", {"staff_id": staff_id, "attendance_date": iso(0), "status": status, "check_in": "08:55"})
                else:
                    self.call("fn_attendance_mark", {"staff_id": staff_id, "attendance_date": iso(offset), "status": status,
                              "check_in": "09:00" if status in ("present", "half_day") else None,
                              "check_out": "18:00" if status == "present" else None})
        vendors = [("Otis Lift Services", "Lift maintenance", 12), ("SecureShield Agency", "Security", 210),
                   ("CleanPro Facility", "Housekeeping", 150), ("MSEDCL", "Electricity", None), ("Wagh Plumbing Works", "Plumbing", 25)]
        self.vendors = {name: self.add("vendors", name=name, service_type=service, contact_person=f"{random.choice(FIRST)} {random.choice(LAST)}",
                                       phone=f"90280 {33000 + i}", contract_end_date=iso(days) if days else None)
                        for i, (name, service, days) in enumerate(vendors)}

    def billing(self):
        current = timezone.localdate().replace(day=1)
        flat_nos = list(self.flats)
        unpaid_now = {"B-204", "D-503", "A-102", "A-406", "B-108", "C-207", "C-301", "D-101", "D-201", "C-501", "A-504", "B-401", "D-406", "A-305", "C-108"}
        for back in range(5, -1, -1):
            month = add_months(current, -back)
            due = add_months(month, 1).replace(day=10)
            self.call("fn_bill_generate", {"period_month": month.isoformat(), "due_date": due.isoformat()})
            bills = self.call("fn_crud_list", "bills", {"filters": {}, "date_from": month.isoformat(), "date_to": month.isoformat(), "page_size": 100})["items"]
            partial = set(random.sample([f for f in flat_nos if f not in unpaid_now], 5)) if back == 0 else set()
            for bill in bills:
                flat_no = bill["flat_no"]
                if back == 0 and flat_no in unpaid_now:
                    continue
                if back > 0 and flat_no != "B-204" and random.random() < (0.012 * (6 - back)):
                    continue
                amount = bill["balance"] // 2 if flat_no in partial else bill["balance"]
                if amount <= 0:
                    continue
                paid_day = month + timedelta(days=random.randint(2, 24))
                paid_day = min(paid_day, timezone.localdate())
                method = random.choice(["upi", "upi", "bank_transfer", "cheque", "cash"])
                self.call("fn_payment_record_manual", {
                    "bill_id": bill["id"], "amount": amount, "method": method,
                    "reference_no": "" if method == "cash" else f"{method[:3].upper()}{month:%y%m}{bill['id']:05d}",
                    "paid_at": timezone.make_aware(datetime.combine(paid_day, time(11, 30))).isoformat(), "approve_now": True})

        pending = [("B-204", 3800, "upi", "UTR 5081 2290 4417", True), ("A-102", 3500, "bank_transfer", "NEFT 7712 0093", True),
                   ("C-301", 3800, "cash", "Collector: S. Patil", True), ("D-503", 3500, "upi", "UTR 5081 1175 0386", False),
                   ("A-406", 3500, "upi", "UTR 5080 9921 2275", False), ("B-108", 3500, "cheque", "Cheque 004218", True),
                   ("C-207", 3500, "upi", "UTR 5080 4410 8830", False)]
        for index, (flat_no, amount, method, reference, proof) in enumerate(pending):
            data = {"flat_id": self.flats[flat_no], "amount": amount, "method": method, "reference_no": reference,
                    "paid_at": (timezone.now() - timedelta(hours=index * 5 + 1)).isoformat()}
            if proof:
                data["proof_file_id"] = self.png_file(f"proof-{flat_no}.png", (20, 110, 95))
            self.call("fn_payment_record_manual", data)

    def finance(self):
        categories = {c["name"]: c["id"] for c in self.call("fn_crud_list", "expense_categories", {"page_size": 50})["items"]}
        current = timezone.localdate().replace(day=1)
        recurring = [("Security", "SecureShield Agency", "Security agency charges", 38000), ("Housekeeping", "CleanPro Facility", "Housekeeping contract", 21000),
                     ("Electricity", "MSEDCL", "Common area electricity", 14500), ("Lift maintenance", "Otis Lift Services", "Lift AMC instalment", 9000),
                     ("Salaries", None, "Society staff salaries", 62000)]
        for back in range(5, -1, -1):
            month = add_months(current, -back)
            day = min(month + timedelta(days=4), timezone.localdate())
            for category, vendor, title, amount in recurring:
                expense = self.add("expenses", category_id=categories[category], vendor_id=self.vendors.get(vendor), title=f"{title} - {month:%b %Y}",
                                   amount=amount + random.randint(-900, 900), expense_date=day.isoformat())
                self.call("fn_expense_action", expense, "approve", {})
                self.call("fn_expense_action", expense, "pay", {"payment_method": "bank_transfer", "paid_at": day.isoformat(), "payment_ref": f"NEFT{expense:06d}"})
            self.add("incomes", source="Mobile tower rent", category="rental", amount=18000, income_date=day.isoformat(), reference=f"RENT-{month:%y%m}")
            if back % 3 == 0:
                self.add("incomes", source="Fixed deposit interest", category="interest", amount=12450, income_date=day.isoformat())
        self.add("expenses", uid=self.admin, category_id=categories["Repairs"], vendor_id=self.vendors["Wagh Plumbing Works"],
                 title="Overhead tank waterproofing", description="Leakage found during tank cleaning. Two quotations compared.",
                 amount=64500, expense_date=iso(-3), receipt_file_id=self.pdf_file("quotation-tank.pdf", "Quotation", ["Waterproofing of overhead tank", "Amount: Rs 64,500"], uid=self.admin))
        self.add("expenses", uid=self.admin, category_id=categories["Events"], title="Diwali decoration", amount=8200, expense_date=iso(-6))

    def complaints(self):
        def raise_(uid, flat, category, title, description, priority="medium"):
            return self.add("complaints", uid=uid, flat_id=self.flats[flat], category=category, title=title, description=description, priority=priority)

        def act(pk, action, uid=None, **data):
            self.call("fn_complaint_action", pk, action, data, uid=uid or self.admin)

        done = raise_(self.resident, "B-204", "housekeeping", "Staircase cleaning missed", "The staircase on the second floor was not cleaned for two days.", "low")
        act(done, "assign", staff_id=self.staff["Lata Gaikwad"]); act(done, "resolve", comment="Cleaned and added to the daily checklist.")
        act(done, "rate", uid=self.resident, rating=4, comment="Quick response.")
        light = raise_(self.resident, "B-204", "electrical", "Corridor light not working", "Tube light outside B-204 is flickering and then switches off.")
        act(light, "assign", staff_id=self.staff["Imran Shaikh"]); act(light, "start"); act(light, "resolve", comment="Replaced the fitting.")
        leak = raise_(self.resident, "B-204", "plumbing", "Water leakage in kitchen ceiling", "Water is dripping from the kitchen ceiling since this morning.", "high")
        for color, name in (((30, 90, 160), "leak-1.png"), ((60, 120, 180), "leak-2.png")):
            self.call("fn_complaint_attach", leak, self.png_file(name, color, uid=self.resident), uid=self.resident)
        act(leak, "assign", staff_id=self.staff["Ganesh Wagh"], comment="Ganesh will visit before noon."); act(leak, "start")
        raise_(self.anil, "A-102", "water_supply", "Low water pressure in bathroom", "Pressure is very low during the morning hours.", "high")
        gate = raise_(self.anil, "A-102", "security", "Main gate light is off", "The light near the main gate has been off at night.", "urgent")
        act(gate, "review")
        lift = raise_(self.committee, "A-101", "lift", "Lift door closes too fast", "Senior residents find it difficult to enter.", "high")
        act(lift, "assign", staff_id=self.staff["Nitin Pawar"])
        noise = raise_(self.tenant, "B-305", "noise", "Loud music late at night", "Music from the terrace after 11 PM on weekends.")
        act(noise, "reject", comment="Resolved informally between the residents.")
        raise_(self.tenant, "B-305", "pets", "Dog left in the lobby", "A pet dog is often left unattended in the lobby.", "low")

    def visitors(self):
        def visitor(flat, name, purpose, kind, uid=None, **extra):
            return self.add("visitors", uid=uid or self.guard, flat_id=self.flats[flat], name=name, purpose=purpose, visitor_type=kind,
                            phone=extra.pop("phone", f"98{random.randint(10000000, 99999999)}"), **extra)

        def allow(pk, enter=True):
            self.call("fn_visitor_decide", pk, "approved", "Confirmed on intercom", uid=self.guard)
            if enter:
                self.call("fn_visitor_gate", pk, "entry", uid=self.guard)

        milk = visitor("A-101", "Milk supplier", "Delivery", "delivery")
        allow(milk); self.call("fn_visitor_gate", milk, "exit", uid=self.guard)
        courier = visitor("C-102", "Courier executive", "Parcel delivery", "delivery", company="BlueDart")
        allow(courier); self.call("fn_visitor_gate", courier, "exit", uid=self.guard)
        denied = visitor("A-406", "Unknown caller", "Delivery", "delivery")
        self.call("fn_visitor_decide", denied, "rejected", "Resident did not expect anyone", uid=self.guard)
        guest = self.add("visitors", uid=self.committee, flat_id=self.flats["A-101"], name="Neha Joshi", purpose="Guest visit", visitor_type="guest", phone="9822001175")
        self.call("fn_visitor_gate", guest, "entry", uid=self.guard)
        plumber = visitor("A-102", "Wagh Services", "Maintenance", "service", company="Wagh Plumbing Works")
        allow(plumber)
        allow(visitor("A-102", "Sanjay Gupta", "Guest visit", "guest"))
        allow(visitor("B-204", "Ramesh Kumar", "Delivery", "delivery", company="Amazon"))
        visitor("D-503", "Aman Tiwari", "Cab pickup", "cab", vehicle_no="MH12 QX 4471")
        visitor("B-204", "Dinesh Bhosale", "Sales visit", "other")
        self.add("visitors", uid=self.resident, flat_id=self.flats["B-204"], name="Kavya Rao", purpose="Family dinner", visitor_type="guest",
                 phone="9850011223", expected_at=at(1, 19).isoformat())

    def community(self):
        notices = [
            ("Diwali pooja schedule", "Pooja will be held in the clubhouse at 6:30 PM. All residents are invited with their families.", "festival", "normal", -3),
            ("Water tank cleaning on Sunday", "Water supply will be off from 10 AM to 2 PM on Sunday while the overhead tanks are cleaned. Please store water in advance.", "water", "important", -5),
            ("Lift maintenance in Wing B", "The Wing B lift will be serviced on Wednesday between 2 PM and 4 PM.", "maintenance", "normal", -8),
            ("Annual general meeting agenda", "The agenda and last year's accounts are available under Documents.", "general", "important", -12),
        ]
        for title, body, category, priority, offset in notices:
            self.add("announcements", title=title, body=body, category=category, priority=priority, publish_at=at(offset, 9).isoformat())
        self.add("announcements", title="Fire safety drill", body="A fire drill is planned for all wings. Assemble at the main gate.",
                 category="general", priority="normal", publish_at=at(4, 9).isoformat())

        amenities = [
            dict(name="Clubhouse", amenity_type="clubhouse", capacity=40, location="Ground floor, Wing A", fee_per_slot=300, requires_approval=True, open_time="09:00", close_time="21:00", slot_minutes=120, max_bookings_per_month=4),
            dict(name="Gym", amenity_type="gym", capacity=12, location="Basement", open_time="06:00", close_time="22:00", slot_minutes=60, max_bookings_per_month=30, cancel_before_hours=1),
            dict(name="Swimming pool", amenity_type="swimming_pool", capacity=20, location="Podium", open_time="07:00", close_time="19:00", slot_minutes=60, max_bookings_per_month=20, cancel_before_hours=2),
            dict(name="Party hall", amenity_type="party_hall", capacity=100, is_exclusive=True, location="Terrace, Wing D", fee_per_slot=2500, requires_approval=True, open_time="10:00", close_time="22:00", slot_minutes=240, max_bookings_per_month=2, cancel_before_hours=48, max_advance_days=60),
            dict(name="Badminton court", amenity_type="sports_court", capacity=4, is_exclusive=True, location="Behind Wing C", open_time="06:00", close_time="21:00", slot_minutes=60, max_bookings_per_month=12),
            dict(name="Community lawn", amenity_type="community_space", capacity=150, location="Central garden", open_time="08:00", close_time="20:00", slot_minutes=240, requires_approval=True, fee_per_slot=1000, is_exclusive=True),
        ]
        ids = {a["name"]: self.add("amenities", description=f"{a['name']} for residents of Shree Omkar CHS.", **a) for a in amenities}
        for uid, name, offset, start, end, guests in [
            (self.resident, "Gym", 1, "07:00", "08:00", 1), (self.resident, "Party hall", 10, "18:00", "22:00", 40),
            (self.anil, "Badminton court", 2, "18:00", "19:00", 4), (self.committee, "Clubhouse", 6, "17:00", "19:00", 15),
            (self.tenant, "Swimming pool", 1, "08:00", "09:00", 3)]:
            self.call("fn_booking_create", {"amenity_id": ids[name], "booking_date": iso(offset), "start_time": start, "end_time": end, "guests": guests}, uid=uid)

        ev = self.call("fn_poll_save", None, {"title": "Install EV charging points in the parking area?", "description": "Estimated cost Rs 1.8 lakh from the sinking fund.", "audience": "owners", "one_vote_per_flat": True, "closes_at": at(9, 20).isoformat(), "options": ["Yes, this year", "Yes, next year", "No"]}, uid=self.committee)
        self.call("fn_poll_vote", ev["id"], self.call("fn_crud_get", "polls", ev["id"])["options"][0]["id"], uid=self.anil)
        fest = self.call("fn_poll_save", None, {"title": "Preferred date for the society sports day", "audience": "all", "closes_at": at(1, 18).isoformat(), "options": ["Second Sunday of January", "Republic Day"]}, uid=self.admin)
        options = self.call("fn_crud_get", "polls", fest["id"])["options"]
        for uid, choice in ((self.resident, 1), (self.anil, 1), (self.committee, 0), (self.tenant, 1)):
            self.call("fn_poll_vote", fest["id"], options[choice]["id"], uid=uid)
        db.call("fn_seed_close_poll", fest["id"])
        self.call("fn_poll_save", None, {"title": "Approve the new housekeeping vendor?", "audience": "committee", "closes_at": at(5, 18).isoformat(), "options": ["Approve", "Reject", "Ask for more quotations"]}, uid=self.admin)

        for title, offset, hour, location, capacity in [("Annual general meeting", 8, 18, "Clubhouse", 120), ("Christmas and New Year get-together", 27, 19, "Community lawn", 150), ("Yoga morning", 3, 7, "Central garden", 30)]:
            event = self.add("events", uid=self.admin, title=title, description=f"{title} for all residents.", location=location,
                             starts_at=at(offset, hour).isoformat(), ends_at=at(offset, hour + 2).isoformat(), capacity=capacity)
            self.call("fn_event_register", event, 2, uid=self.anil)
        self.call("fn_event_register", event, 1, uid=self.resident)

        found = self.add("lost_found", uid=self.anil, item_type="found", title="Keys with a blue keychain", description="Found near the Wing A lift.", location="Wing A lobby", event_date=iso(-2), photo_file_id=self.png_file("keys.png", (40, 80, 190), uid=self.anil))
        self.add("lost_found", uid=self.resident, item_type="lost", title="Child's red water bottle", description="Left in the garden play area.", location="Central garden", event_date=iso(-4))
        self.call("fn_message_send", "lost_found", found, None, "I think these are mine. Can I collect them this evening?", uid=self.resident)
        for uid, title, kind, price, category, color in [
            (self.anil, "Study table with drawer", "sale", 2200, "Furniture", (150, 100, 40)), (self.resident, "Children's bicycle (6-9 years)", "sale", 1800, "Sports", (190, 55, 45)),
            (self.tenant, "Indoor plants to exchange", "exchange", 0, "Home", (30, 140, 80))]:
            self.add("listings", uid=uid, title=title, description=f"{title}. Good condition, pick up from the society.", listing_type=kind, price=price, category=category, image_file_id=self.png_file(f"item-{category.lower()}.png", color, uid=uid), expires_at=iso(30))

        for title, category, visibility in [("Society bye-laws", "bylaws", "all"), ("Minutes of the managing committee meeting", "minutes", "committee"),
                                            ("Pet guidelines", "pet_guidelines", "all"), ("Parking and move-in rules", "rules", "all"),
                                            ("Vendor agreement - security", "other", "admin"), ("NOC format for tenants", "noc", "all")]:
            file_id = self.pdf_file(f"{category}-{visibility}.pdf", title, [f"Shree Omkar CHS - {title}", "Sample document for development.",
                                    "Pets must be leashed in common areas and owners must clean up after them." if category == "pet_guidelines" else "Please contact the society office for questions."])
            self.add("documents", title=title, category=category, visibility=visibility, file_id=file_id)

        self.add("utilities", uid=self.admin, utility="water", issue_type="shutdown", title="Tank cleaning shutdown", description="All wings, 10 AM to 2 PM.", starts_at=at(3, 10).isoformat(), ends_at=at(3, 14).isoformat())
        self.add("utilities", uid=self.resident, utility="electricity", issue_type="outage", title="Power trip in Wing B passage", description="The passage MCB trips frequently.")
        alert = self.call("fn_sos_raise", self.call("fn_lookups")["emergency_categories"][3]["id"], "Lift stopped between floors", uid=self.anil)
        self.call("fn_sos_update", alert["id"], "resolve", "Technician rescued the resident in ten minutes.", uid=self.guard)
        for name, role, phone in [("Main gate", "Security cabin", "98220 11004"), ("Rohit Kulkarni", "Secretary", "98220 11001"), ("Sahyadri Hospital", "Nearest hospital", "020 6721 3000")]:
            self.add("emergency_contacts", name=name, contact_role=role, phone=phone, sort_order=5)
        for flat, kind, offset, who in [("D-401", "move_in", 4, "Kiran Thakur"), ("C-406", "move_out", 12, "Outgoing tenant")]:
            self.add("shifting", flat_id=self.flats[flat], move_type=kind, move_date=iso(offset), contact_name=who, contact_phone="9890012345", vehicle_no="MH14 GT 2210")

    def parking_pets_helpers(self):
        flats = ["B-204", "A-102", "A-101", "C-301", "D-503", "B-108", "C-207", "A-406", "B-305", "D-101"]
        vehicles = []
        for index, flat in enumerate(flats):
            uid = {"B-204": self.resident, "A-102": self.anil, "A-101": self.committee, "B-305": self.tenant}.get(flat)
            kind = "two_wheeler" if index % 3 == 2 else "four_wheeler"
            vehicles.append((self.add("vehicles", uid=uid, flat_id=self.flats[flat], registration_no=f"MH12 AB {4100 + index * 37}", vehicle_type=kind,
                                      make_model="Honda Activa" if kind == "two_wheeler" else random.choice(["Maruti Baleno", "Hyundai i20", "Tata Nexon"]),
                                      color=random.choice(["White", "Grey", "Blue", "Red"])), kind))
        slots = {}
        for n in range(1, 31):
            kind = "two_wheeler" if n > 20 else "four_wheeler"
            slots.setdefault(kind, []).append(self.add("parking", slot_no=f"P-{n:02d}", slot_type="resident", vehicle_type=kind))
        for n in range(1, 7):
            self.add("parking", slot_no=f"V-{n:02d}", slot_type="visitor", vehicle_type="four_wheeler")
        for vehicle, kind in vehicles[:-1]:
            self.call("fn_parking_allocate", slots[kind].pop(0), vehicle, None, None)
        self.add("violations", uid=self.resident, vehicle_no="MH14 ZZ 9001", location="Slot P-01", description="An unknown car is parked in my slot.")

        self.add("pets", uid=self.resident, flat_id=self.flats["B-204"], name="Coco", pet_type="Dog", breed="Beagle", vaccinated=True, vaccination_due=iso(120))
        self.add("pets", uid=self.anil, flat_id=self.flats["A-102"], name="Milo", pet_type="Cat", breed="Persian", vaccinated=True, vaccination_due=iso(20))
        self.add("pets", uid=self.committee, flat_id=self.flats["A-101"], name="Kiwi", pet_type="Bird", vaccinated=False)

        for index, (name, kind, uid) in enumerate([("Sangeeta Mane", "maid", self.resident), ("Ramu Yadav", "driver", self.anil), ("Shobha Jadhav", "cook", self.committee)]):
            number = f"{4521 + index} 8890 {1200 + index}"
            helper = self.add("helpers", uid=uid, full_name=name, helper_type=kind, phone=f"91580 {44000 + index}", address="Baner gaon, Pune",
                              id_proof_type="Aadhaar", id_proof_enc=crypto.encrypt(number), id_proof_last4=number[-4:])
            if index < 2:
                self.call("fn_helper_gate", helper, "entry", uid=self.guard)
            if index == 1:
                self.call("fn_helper_gate", helper, "exit", uid=self.guard)
        pending = self.add("helpers", uid=self.guard, full_name="Meena Shelar", helper_type="nanny", phone="91580 44010")
        self.call("fn_helper_set_access", pending, self.flats["B-204"], "pending", uid=self.guard)

    def second_society(self):
        """A second, separate society - used to check that data never leaks between societies."""
        self.sid = db.call("fn_crud_create", {"uid": self.super_id, "sid": None, "ip": "seed"}, "societies",
                           {"name": "Green Park Residency", "code": "GREENPARK", "city": "Mumbai", "state": "Maharashtra"})["id"]
        self.flats = {}
        building = self.add("buildings", name="Tower 1", floors=3)
        for number in ("101", "102", "201", "202", "301", "302"):
            self.flats[number] = self.add("flats", building_id=building, flat_no=number, floor=int(number[0]), area_sqft=800)
        self.user("admin", "Anita Fernandes", "admin@greenpark.local", "98330 22001")
        self.user("resident", "Joseph D'Souza", "resident@greenpark.local", "98330 22002", flat="101")
        self.add("announcements", title="Welcome to Green Park", body="Notices for Green Park residents appear here.", category="general")


def _png(color=(11, 110, 95), width=480, height=320):
    """A small generated placeholder image (no extra imaging library needed)."""
    import struct
    import zlib

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    light = tuple(min(255, c + 150) for c in color)
    rows = io.BytesIO()
    for y in range(height):
        rows.write(b"\x00")
        for x in range(width):
            inside = 60 < x < width - 60 and 60 < y < height - 60
            rows.write(bytes(light if inside and (y // 24) % 2 == 0 else color))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows.getvalue(), 9)) + chunk(b"IEND", b""))


def run(super_id, log=print):
    log("Loading demo data (about a minute)...")
    Seeder(super_id, log).run()
