"""End to end API tests against a real PostgreSQL database.

    .venv\\Scripts\\python.exe -m unittest tests.test_api -v

A throw-away database "<name>_Test" is dropped, created, migrated and seeded for every run.
"""
import os
import re
import shutil
import sys
import tempfile
import unittest
from datetime import date, datetime, timedelta
from pathlib import Path

BASE = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(BASE))

from dotenv import load_dotenv  # noqa: E402

load_dotenv(BASE / ".env")
connection = os.environ["DB_CONNECTION"]
database = re.search(r"Database=([^;]+)", connection, re.I).group(1)
os.environ.update(
    DB_CONNECTION=re.sub(r"Database=[^;]+", f"Database={database}_Test", connection, flags=re.I),
    DJANGO_SETTINGS_MODULE="config.settings", DEBUG="true", SEED_DEMO="true", DEMO_LOGIN="", DEMO_PASSWORD="Society@123",
    ADMIN_PASSWORD="Society@123", ADMIN_EMAIL="superadmin@societyconnect.local", RUN_SCHEDULER="false",
    RAZORPAY_KEY_ID="", RAZORPAY_KEY_SECRET="", RAZORPAY_WEBHOOK_SECRET="test-webhook-secret",
    ALLOW_SIMULATED_PAYMENTS="true", CLOUDINARY_URL="", FIREBASE_CREDENTIALS_FILE="",
    MEDIA_ROOT=str(BASE / "media" / "_test"), ALLOWED_HOSTS="testserver,localhost",
    THROTTLE_ANON="100000/min", THROTTLE_USER="100000/min", THROTTLE_AUTH="100000/min",
    THROTTLE_REGISTER="100000/min", THROTTLE_SENSITIVE="100000/min",
)

import django  # noqa: E402

django.setup()

import psycopg  # noqa: E402
from django.conf import settings  # noqa: E402
from django.core.files.uploadedfile import SimpleUploadedFile  # noqa: E402
from django.core.management import call_command  # noqa: E402
from django.test import Client, override_settings  # noqa: E402
from dotenv import dotenv_values  # noqa: E402
from psycopg import sql  # noqa: E402

from core import db, migrator, package, snapshot  # noqa: E402
from core.seed import _png  # noqa: E402

PASSWORD = "Society@123"
PEOPLE = {"super": "superadmin@societyconnect.local", "admin": "admin@omkar.local", "committee": "committee@omkar.local",
          "resident": "resident@omkar.local", "neighbour": "anil@omkar.local", "tenant": "tenant@omkar.local",
          "guard": "guard@omkar.local", "other_admin": "admin@greenpark.local", "other_resident": "resident@greenpark.local"}


def day(offset=0):
    return (date.today() + timedelta(days=offset)).isoformat()


def stamp(offset=0, hour=10):
    return datetime.combine(date.today() + timedelta(days=offset), datetime.min.time()).replace(hour=hour).isoformat() + "+05:30"


class Session:
    def __init__(self, email, password=PASSWORD, society=None):
        self.client = Client()
        response = self.client.post("/api/auth/login/", {"email": email, "password": password}, content_type="application/json")
        assert response.status_code == 200, (email, response.content)
        body = response.json()
        self.token, self.user = body["access"], body["user"]
        self.society = society or (self.user["societies"][0]["id"] if self.user["societies"] else None)

    def request(self, method, url, data=None, society=None):
        headers = {"HTTP_AUTHORIZATION": f"Bearer {self.token}", "HTTP_X_SOCIETY_ID": str(society or self.society or "")}
        if method == "get":
            return self.client.get(url, data or {}, **headers)
        return getattr(self.client, method)(url, data=data if data is not None else {}, content_type="application/json", **headers)


def setUpModule():
    cfg = db.config()
    assert cfg["dbname"].endswith("_Test")
    with psycopg.connect(**db.connect_kwargs(cfg, dbname="postgres"), autocommit=True) as conn:
        conn.execute(sql.SQL("DROP DATABASE IF EXISTS {} WITH (FORCE)").format(sql.Identifier(cfg["dbname"])))
    call_command("init_db", stdout=open(os.devnull, "w"))


def tearDownModule():
    db.close()


class Base(unittest.TestCase):
    sessions = {}

    def who(self, name):
        if name not in self.sessions:
            self.sessions[name] = Session(PEOPLE[name])
        return self.sessions[name]

    def call(self, name, method, url, data=None, expect=None, **kw):
        response = self.who(name).request(method, url, data, **kw)
        expected = expect or ({"post": (200, 201), "delete": (204,)}.get(method, (200,)))
        expected = (expected,) if isinstance(expected, int) else expected
        self.assertIn(response.status_code, expected, f"{name} {method.upper()} {url} {data} -> {response.status_code} {response.content[:400]}")
        if response.status_code == 204 or not response.headers.get("Content-Type", "").startswith("application/json"):
            return response
        return response.json()

    def items(self, person, entity, **params):
        return self.call(person, "get", f"/api/resources/{entity}/", {"page_size": 500, **params})["items"]

    def create(self, person, entity, expect=201, **data):
        return self.call(person, "post", f"/api/resources/{entity}/", data, expect=expect)

    def flat(self, flat_no, who="admin"):
        return next(f for f in self.items(who, "flats", search=flat_no) if f["flat_no"] == flat_no)

    def upload(self, name, filename="photo.png", data=None, expect=201):
        session = self.who(name)
        response = session.client.post("/api/files/", {"file": SimpleUploadedFile(filename, data or _png())},
                                       HTTP_AUTHORIZATION=f"Bearer {session.token}", HTTP_X_SOCIETY_ID=str(session.society))
        self.assertEqual(response.status_code, expect, response.content)
        return response.json()


class MigrationTests(Base):
    def test_scripts_apply_again_to_an_existing_database(self):
        # what happens on the first start after any repeatable script changes
        db.call("fn_migration_record", "R__010_core.sql", "outdated")
        applied = migrator.migrate()
        self.assertEqual(sorted(applied), sorted(f.name for f in (settings.DB_DIR / "migrations").glob("R__*.sql")))
        self.assertEqual(migrator.migrate(), [])
        self.assertTrue(self.items("admin", "flats"))


class SnapshotTests(Base):
    """Copying the database to another computer: export, rebuild, never overwrite, never leak secrets."""

    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.folder = Path(cls.temp.name) / "snapshot"
        cfg = db.config()
        cls.copy = f"{cfg['dbname']}_Copy"
        cls.connection_string = re.sub(r"Database=[^;]+", f"Database={cls.copy}", settings.DB_CONNECTION, flags=re.I)
        cls.secret = db.call("fn_encrypt", "1234 5678 9012", settings.FIELD_ENCRYPTION_KEY)
        cls.manifest = snapshot.export(cls.folder)

    @classmethod
    def tearDownClass(cls):
        cfg = db.config()
        prefix = cls.copy[:30]
        with psycopg.connect(**db.connect_kwargs(cfg, dbname="postgres"), autocommit=True) as conn:
            for name in [cls.copy, *cls.backups]:
                assert name.startswith(prefix) and "_Test" in name
                conn.execute(sql.SQL("DROP DATABASE IF EXISTS {} WITH (FORCE)").format(sql.Identifier(name)))
        cls.temp.cleanup()

    backups = []

    def restore(self, **options):
        env_file = Path(self.temp.name) / "restored.env"
        if not env_file.exists():
            env_file.write_text("DB_CONNECTION=Host=x;SearchPath=Other\nFIELD_ENCRYPTION_KEY=old\n", encoding="utf-8")
        with override_settings(DB_CONNECTION=self.connection_string, MEDIA_ROOT=Path(self.temp.name) / "media"):
            result = snapshot.restore(self.folder, env_file=env_file, **options)
        if result.get("backup"):
            self.backups.append(result["backup"])
        return result, env_file

    def query(self, function, *args):
        cfg = db.parse_connection_string(self.connection_string)
        with psycopg.connect(**db.connect_kwargs(cfg)) as conn:
            return migrator._call(conn, function, *args)

    def test_restore_then_keep_then_replace(self):
        first, env_file = self.restore()
        self.assertEqual(first["status"], "restored", first)
        self.assertIsNone(first["backup"])
        self.assertEqual(self.query("fn_snapshot_info")["tables"], self.manifest["tables"])
        self.assertGreater(first["files"], 0)
        # the carried key opens values encrypted on the source computer
        values = dotenv_values(env_file)
        self.assertEqual(self.query("fn_decrypt", self.secret, values["FIELD_ENCRYPTION_KEY"]), "1234 5678 9012")
        self.assertIn("SearchPath=SocietyConnectMaster", values["DB_CONNECTION"])

        self.assertEqual(self.restore()[0]["status"], "kept")
        self.assertEqual(self.restore(replace=True, confirm=lambda name: False)[0]["status"], "cancelled")
        replaced = self.restore(replace=True, confirm=lambda name: True)[0]
        self.assertEqual(replaced["status"], "restored")
        self.assertTrue(replaced["backup"].startswith(self.copy[:30]))

    def test_damaged_copy_is_refused(self):
        damaged = Path(self.temp.name) / "damaged"
        shutil.copytree(self.folder, damaged)
        with open(damaged / snapshot.DUMP, "ab") as handle:
            handle.write(b"x")
        with self.assertRaises(snapshot.SnapshotError):
            snapshot.restore(damaged)
        self.assertIsNone(snapshot.load_manifest(Path(self.temp.name) / "nothing-here"))

    def test_package_leaves_secrets_behind(self):
        root = settings.BASE_DIR.parent
        names = [p.relative_to(root).as_posix() for p in package.project_files(root)]
        self.assertIn("setup.bat", names)
        self.assertIn("SocietyConnect_API/.env.example", names)
        self.assertIn("SocietyConnect_DB/migrations/R__120_snapshot.sql", names)
        for name in names:
            parts = name.split("/")
            self.assertFalse({"node_modules", ".venv", ".git", "media", "snapshot", "DemoImages"} & set(parts), name)
            self.assertFalse(parts[-1] == ".env" or parts[-1].startswith("Prompt_"), name)


class AuthTests(Base):
    def test_login_refresh_logout(self):
        session = Session(PEOPLE["resident"])
        self.assertEqual(session.user["role"], "resident")
        self.assertIn("sc_refresh", session.client.cookies)
        self.assertTrue(session.client.cookies["sc_refresh"]["httponly"])
        first = session.client.cookies["sc_refresh"].value
        response = session.client.post("/api/auth/refresh/", {}, content_type="application/json")
        self.assertEqual(response.status_code, 200)
        self.assertNotEqual(first, session.client.cookies["sc_refresh"].value)
        # form posts (possible cross-site) are refused
        self.assertEqual(session.client.post("/api/auth/refresh/", {"a": 1}).status_code, 400)
        self.assertEqual(session.client.post("/api/auth/logout/", {}, content_type="application/json").status_code, 200)
        self.assertEqual(session.client.post("/api/auth/refresh/", {}, content_type="application/json").status_code, 401)

    def test_demo_accounts(self):
        client = Client()
        data = client.get("/api/auth/demo/").json()
        self.assertEqual([a["email"] for a in data["accounts"]],
                         [PEOPLE[k] for k in ("admin", "resident", "guard", "committee", "super")])
        self.assertTrue(all("password_hash" not in a for a in data["accounts"]))
        for account in data["accounts"]:
            Session(account["email"], data["password"])
        # an account whose password was changed is no longer offered
        guard = self.who("guard").user["id"]
        self.call("admin", "patch", f"/api/users/{guard}/", {"password": "Changed@Pass93"})
        try:
            self.assertNotIn(PEOPLE["guard"], [a["email"] for a in client.get("/api/auth/demo/").json()["accounts"]])
        finally:
            self.call("admin", "patch", f"/api/users/{guard}/", {"password": PASSWORD})
        with override_settings(DEMO_LOGIN=False):
            self.assertEqual(client.get("/api/auth/demo/").json(), {"password": None, "accounts": []})

    def test_bad_credentials_lockout_and_tokens(self):
        client = Client()
        self.call("admin", "post", "/api/users/", {"full_name": "Lock Test", "email": "lock@example.com",
                  "role_code": "security", "password": "Lockme@123"}, expect=201)
        for _ in range(5):
            r = client.post("/api/auth/login/", {"email": "lock@example.com", "password": "wrong"}, content_type="application/json")
            self.assertEqual(r.status_code, 400)
        r = client.post("/api/auth/login/", {"email": "lock@example.com", "password": "Lockme@123"}, content_type="application/json")
        self.assertEqual(r.status_code, 429)
        self.assertEqual(client.get("/api/dashboard/").status_code, 401)
        self.assertEqual(client.get("/api/dashboard/", HTTP_AUTHORIZATION="Bearer nonsense").status_code, 401)

    def test_register_approve_and_password_change(self):
        client = Client()
        lookup = client.get("/api/auth/society/", {"code": "omkarchs"}).json()
        self.assertIn("D-102", lookup["flats"])
        body = {"society_code": "OMKARCHS", "flat_no": "D-102", "full_name": "New Owner", "email": "new.owner@example.com",
                "phone": "9890000001", "resident_type": "owner", "password": "weak"}
        self.assertEqual(client.post("/api/auth/register/", body, content_type="application/json").status_code, 400)
        body["password"] = "Strong@Pass91"
        self.assertEqual(client.post("/api/auth/register/", body, content_type="application/json").status_code, 201)
        login = {"email": body["email"], "password": body["password"]}
        self.assertEqual(client.post("/api/auth/login/", login, content_type="application/json").status_code, 403)
        pending = self.call("admin", "get", "/api/users/", {"status": "pending", "search": "new.owner"})["items"][0]
        self.call("admin", "patch", f"/api/users/{pending['id']}/", {"status": "active"})
        session = Session(body["email"], body["password"])
        self.assertEqual(session.user["flats"][0]["flat_no"], "D-102")
        self.assertEqual(session.request("patch", "/api/auth/me/", {"full_name": "Renamed Owner", "phone": "9890000002"}).json()["full_name"], "Renamed Owner")
        r = session.request("post", "/api/auth/password/", {"current_password": "nope", "password": "Another@Pass92"})
        self.assertEqual(r.status_code, 400)
        r = session.request("post", "/api/auth/password/", {"current_password": body["password"], "password": "Another@Pass92"})
        self.assertEqual(r.status_code, 200)
        Session(body["email"], "Another@Pass92")


class SecurityTests(Base):
    def test_roles_are_enforced(self):
        flat = self.flat("B-204")
        self.create("resident", "buildings", name="Hack", expect=403)
        self.create("guard", "expenses", title="x", expect=403)
        self.create("committee", "flats", flat_no="Z-1", expect=403)
        self.call("resident", "get", "/api/users/", expect=403)
        self.call("resident", "get", "/api/resources/expenses/", expect=403)
        self.call("resident", "get", "/api/resources/audit/", expect=403)
        self.call("resident", "get", "/api/search/", {"q": "a"}, expect=403)
        self.call("guard", "get", "/api/reports/statement/", expect=403)
        self.call("committee", "post", "/api/billing/generate/", {"period_month": day(), "due_date": day(40)}, expect=403)
        self.call("resident", "delete", f"/api/resources/flats/{flat['id']}/", expect=403)

    def test_resident_sees_only_own_records(self):
        for entity in ("bills", "payments", "vehicles", "residents", "complaints"):
            rows = self.items("resident", entity)
            self.assertTrue(rows, entity)
            self.assertEqual({r["flat_no"] for r in rows}, {"B-204"}, entity)
        other = next(b for b in self.items("admin", "bills") if b["flat_no"] == "A-102")
        self.call("resident", "get", f"/api/resources/bills/{other['id']}/", expect=404)
        self.call("resident", "get", f"/api/billing/bills/{other['id']}/", expect=404)
        self.call("resident", "get", "/api/billing/ledger/", {"flat_id": other["flat_id"]}, expect=403)
        self.call("resident", "post", "/api/payments/order/", {"bill_id": other["id"]}, expect=403)
        self.create("resident", "vehicles", flat_id=other["flat_id"], registration_no="MH01XX1111", vehicle_type="four_wheeler", expect=403)

    def test_societies_are_isolated(self):
        omkar = self.who("admin").society
        flat = self.flat("B-204")
        self.call("other_admin", "get", "/api/resources/flats/", society=omkar, expect=403)
        self.call("other_admin", "get", f"/api/resources/flats/{flat['id']}/", expect=404)
        self.call("other_admin", "patch", f"/api/resources/flats/{flat['id']}/", {"notes": "x"}, expect=404)
        building = self.items("other_admin", "buildings")[0]
        # a reference that belongs to another society is rejected
        self.create("admin", "flats", building_id=building["id"], flat_no="X-999", expect=400)
        self.assertEqual({s["code"] for s in self.items("other_admin", "societies")}, {"GREENPARK"})
        self.assertEqual({s["code"] for s in self.items("resident", "societies")}, {"OMKARCHS"})
        self.assertTrue(all("Green Park" not in a["title"] for a in self.items("admin", "announcements")))
        users = self.call("other_admin", "get", "/api/users/", {"page_size": 100})["items"]
        self.assertNotIn(PEOPLE["resident"], [u["email"] for u in users])
        omkar_user = self.who("resident").user["id"]
        self.call("other_admin", "patch", f"/api/users/{omkar_user}/", {"status": "disabled"}, expect=404)

    def test_shared_accounts_are_protected(self):
        created = self.call("other_admin", "post", "/api/users/", {"full_name": "Shared Admin", "email": "shared@example.com",
                            "role_code": "admin", "password": "Shared@Pass91"}, expect=201)
        self.call("super", "post", "/api/users/grant/", {"email": "shared@example.com"})  # now also in the first society
        self.call("admin", "patch", f"/api/users/{created['id']}/", {"password": "Taken@Over992"}, expect=403)
        self.call("admin", "delete", f"/api/users/{created['id']}/", expect=403)
        self.call("super", "patch", f"/api/users/{created['id']}/", {"status": "disabled"})

    def test_sensitive_fields_are_hidden(self):
        self.assertTrue(all("otp" not in v for v in self.items("guard", "visitors")))
        self.assertTrue(all("outstanding" not in f and "owner_phone" not in f for f in self.items("guard", "flats")))
        self.assertTrue(all("phone" not in r and "email" not in r for r in self.items("guard", "residents")))
        self.assertTrue(all("salary" not in s for s in self.items("guard", "staff")))
        directory = self.call("guard", "get", "/api/directory/", {"search": "B-204"})
        self.assertIn("•", directory[0]["phone"])
        self.assertTrue(all("id_proof_enc" not in h for h in self.items("admin", "helpers")))

    def test_every_list_works_for_every_role(self):
        entities = db.call("fn_permissions_matrix", {"uid": self.who("super").user["id"], "sid": self.who("super").society})
        allowed = {(p["role"], p["entity"]) for p in entities if p["can_view"]}
        for person, role in (("admin", "admin"), ("committee", "committee"), ("resident", "resident"), ("guard", "security")):
            for entity in sorted(e for r, e in allowed if r == role):
                data = self.call(person, "get", f"/api/resources/{entity}/", {"search": "a", "sort": "-id", "page_size": 5, "date_from": "2020-01-01", "date_to": "2100-01-01"})
                self.assertIn("items", data)
                plain = self.call(person, "get", f"/api/resources/{entity}/", {"page_size": 3, "page": 2})
                if plain["items"]:
                    self.call(person, "get", f"/api/resources/{entity}/{plain['items'][0]['id']}/")
        response = self.call("admin", "get", "/api/resources/residents/export/")
        self.assertIn("text/csv", response.headers["Content-Type"])

    def test_search_input_is_safe(self):
        for value in ("'; DROP TABLE users; --", "%_\\", '"'):
            self.call("admin", "get", "/api/resources/flats/", {"search": value, "sort": "id; DROP", "status'": "x", "building_id": "1 OR 1=1"})
        self.assertTrue(self.items("admin", "flats"))

    def test_permission_matrix(self):
        self.call("admin", "patch", "/api/permissions/", {"role": "resident", "entity": "pets", "can_create": False}, expect=403)
        self.call("super", "patch", "/api/permissions/", {"role": "resident", "entity": "pets", "can_create": False})
        self.create("resident", "pets", name="Blocked", pet_type="Dog", expect=403)
        self.call("super", "patch", "/api/permissions/", {"role": "resident", "entity": "pets", "can_create": True})
        self.create("resident", "pets", name="Allowed", pet_type="Dog")


class PropertyTests(Base):
    def test_society_building_flat_resident_lifecycle(self):
        society = self.create("super", "societies", name="Test Heights", code="TESTH", city="Nagpur")
        sid = society["id"]
        self.create("super", "societies", name="Dup", code="testh", expect=409)
        admin = self.who("super")
        r = admin.request("post", "/api/resources/buildings/", {"name": "T1", "floors": 4}, society=sid)
        self.assertEqual(r.status_code, 201, r.content)
        building = r.json()
        flat = admin.request("post", "/api/resources/flats/", {"building_id": building["id"], "flat_no": "101"}, society=sid).json()
        self.assertEqual(flat["occupancy_status"], "vacant")
        self.assertEqual(admin.request("delete", f"/api/resources/buildings/{building['id']}/", society=sid).status_code, 409)
        resident = admin.request("post", "/api/resources/residents/", {"flat_id": flat["id"], "full_name": "T Owner", "resident_type": "tenant",
                                 "agreement_end_date": day(15)}, society=sid).json()
        self.assertEqual(admin.request("get", f"/api/resources/flats/{flat['id']}/", society=sid).json()["occupancy_status"], "rented")
        renewals = admin.request("get", "/api/resources/tenant_renewals/", society=sid).json()
        self.assertEqual(renewals["total"], 1)
        self.assertEqual(admin.request("delete", f"/api/resources/flats/{flat['id']}/", society=sid).status_code, 409)
        r = admin.request("patch", f"/api/resources/residents/{resident['id']}/", {"status": "moved_out"}, society=sid)
        self.assertEqual(r.json()["move_out_date"], day())
        self.assertEqual(admin.request("get", f"/api/resources/flats/{flat['id']}/", society=sid).json()["occupancy_status"], "vacant")
        self.assertEqual(admin.request("delete", f"/api/resources/flats/{flat['id']}/", society=sid).status_code, 204)
        self.assertEqual(admin.request("delete", f"/api/resources/buildings/{building['id']}/", society=sid).status_code, 204)
        self.assertEqual(admin.request("delete", f"/api/resources/societies/{sid}/").status_code, 204)

    def test_validation(self):
        error = self.create("admin", "residents", full_name="X", phone="abc", flat_id=1, resident_type="owner", expect=400)
        self.assertIn("phone", error["errors"])
        self.create("admin", "flats", flat_no="", expect=400)
        self.create("admin", "flats", flat_no="B-204", building_id=self.items("admin", "buildings")[0]["id"], expect=409)

    def test_family_and_shifting(self):
        member = self.create("resident", "family_members", full_name="Aarya Deshpande", relation="Daughter", age=8)
        self.call("resident", "patch", f"/api/resources/family_members/{member['id']}/", {"age": 9})
        self.call("resident", "delete", f"/api/resources/family_members/{member['id']}/")
        move = self.create("resident", "shifting", move_type="move_in", move_date=day(3), contact_name="Movers", status="completed")
        self.assertEqual(move["status"], "requested")  # residents cannot set the status
        self.call("guard", "patch", f"/api/resources/shifting/{move['id']}/", {"status": "completed"})


class BillingTests(Base):
    def test_cycle_generation(self):
        month = (date.today().replace(day=1) + timedelta(days=62)).replace(day=1)
        heads = self.items("admin", "billing_heads")
        water = next(h for h in heads if h["name"] == "Water charges")
        flat = self.flat("D-101")
        body = {"period_month": month.isoformat(), "due_date": (month + timedelta(days=9)).isoformat(),
                "variable": [{"billing_head_id": water["id"], "flat_id": flat["id"], "amount": 999}]}
        result = self.call("admin", "post", "/api/billing/generate/", body)
        self.assertEqual(result["bills_created"], 56)
        self.call("admin", "post", "/api/billing/generate/", body, expect=409)
        bill = self.items("admin", "bills", cycle_id=result["cycle_id"], flat_id=flat["id"])[0]
        detail = self.call("admin", "get", f"/api/billing/bills/{bill['id']}/")
        self.assertIn(999, [i["amount"] for i in detail["items"]])
        self.assertEqual(sum(i["amount"] for i in detail["items"]), detail["amount"])
        self.call("admin", "post", f"/api/billing/bills/{bill['id']}/cancel/")
        self.assertEqual(self.call("admin", "get", f"/api/billing/bills/{bill['id']}/")["status"], "cancelled")

    def test_online_payment(self):
        self.assertEqual(self.call("tenant", "get", "/api/payments/config/")["gateway"], "simulated")
        dues = self.call("tenant", "get", "/api/dashboard/")["dues"]
        if not dues["outstanding"]:
            month = (date.today().replace(day=1) + timedelta(days=95)).replace(day=1)
            self.call("admin", "post", "/api/billing/generate/", {"period_month": month.isoformat(), "due_date": month.replace(day=10).isoformat()})
        bill = next(b for b in self.items("tenant", "bills") if b["balance"] > 0 and b["status"] != "cancelled")
        self.call("tenant", "post", "/api/payments/order/", {"bill_id": bill["id"], "amount": 10_000_000}, expect=400)
        failed = self.call("tenant", "post", "/api/payments/order/", {"bill_id": bill["id"]})
        self.assertEqual(self.call("tenant", "post", "/api/payments/simulate/", {"order_id": failed["order_id"], "outcome": "failure"})["status"], "failed")
        order = self.call("tenant", "post", "/api/payments/order/", {"bill_id": bill["id"]})
        self.call("resident", "post", "/api/payments/simulate/", {"order_id": order["order_id"], "outcome": "success"}, expect=404)
        self.call("tenant", "post", "/api/payments/verify/", {"razorpay_order_id": order["order_id"], "razorpay_payment_id": "pay_x", "razorpay_signature": "forged"}, expect=400)
        order = self.call("tenant", "post", "/api/payments/order/", {"bill_id": bill["id"]})
        paid = self.call("tenant", "post", "/api/payments/simulate/", {"order_id": order["order_id"], "outcome": "success"})
        again = self.call("tenant", "post", "/api/payments/simulate/", {"order_id": order["order_id"], "outcome": "success"})
        self.assertEqual(paid["receipt_no"], again["receipt_no"])
        self.assertEqual(self.call("tenant", "get", f"/api/billing/bills/{bill['id']}/")["status"], "paid")
        receipt = self.call("tenant", "get", f"/api/payments/{paid['payment_id']}/receipt/")
        self.assertEqual(receipt["allocations"][0]["bill_no"], bill["bill_no"])
        pdf = self.call("tenant", "get", f"/api/payments/{paid['payment_id']}/receipt/pdf/")
        self.assertTrue(pdf.content.startswith(b"%PDF"))
        self.call("resident", "get", f"/api/payments/{paid['payment_id']}/receipt/", expect=404)

    def test_webhook_signature(self):
        client = Client()
        r = client.post("/api/payments/webhook/", {"event": "payment.captured"}, content_type="application/json", HTTP_X_RAZORPAY_SIGNATURE="bad")
        self.assertEqual(r.status_code, 400)

    def test_manual_payment_approval(self):
        summary = self.call("admin", "get", "/api/payments/summary/")
        self.assertGreaterEqual(summary["pending"], 7)
        self.assertGreaterEqual(summary["missing_proof"], 3)
        flat = self.flat("A-504")
        due = flat["outstanding"]
        self.assertGreater(due, 0)
        body = {"flat_id": flat["id"], "amount": 500, "method": "upi", "reference_no": "UTR-TEST-1"}
        first = self.call("admin", "post", "/api/payments/manual/", body)
        self.assertEqual(first["status"], "pending_approval")
        self.call("admin", "post", "/api/payments/manual/", body, expect=409)
        self.call("committee", "post", f"/api/payments/{first['payment_id']}/approve/", expect=403)
        self.call("admin", "post", f"/api/payments/{first['payment_id']}/reject/", {}, expect=400)
        approved = self.call("admin", "post", f"/api/payments/{first['payment_id']}/approve/")
        self.assertTrue(approved["receipt_no"])
        self.call("admin", "post", f"/api/payments/{first['payment_id']}/approve/", expect=409)
        self.assertAlmostEqual(self.flat("A-504")["outstanding"], due - 500)
        mine = self.call("resident", "post", "/api/payments/manual/", {"amount": 100, "method": "upi", "reference_no": "UTR-TEST-2", "approve_now": True})
        self.assertEqual(mine["status"], "pending_approval")  # residents cannot self approve
        self.call("admin", "post", f"/api/payments/{mine['payment_id']}/reject/", {"reason": "Reference not found"})

    def test_ledger_reminders_and_late_fee(self):
        ledger = self.call("resident", "get", "/api/billing/ledger/")
        self.assertAlmostEqual(ledger["balance"], ledger["total_debit"] - ledger["total_credit"])
        self.assertAlmostEqual(ledger["entries"][-1]["balance"], ledger["balance"])
        db.call("fn_jobs_run")
        late = [b for b in self.items("admin", "bills") if b["late_fee"] > 0 and b["balance"] > b["late_fee"] - 0.01]
        self.assertTrue(late)
        waived = self.call("admin", "post", f"/api/billing/bills/{late[0]['id']}/waive/")
        self.assertGreater(waived["waived"], 0)
        db.call("fn_jobs_run")
        self.assertEqual(self.call("admin", "get", f"/api/billing/bills/{late[0]['id']}/")["late_fee"], 0)
        self.assertGreater(self.call("admin", "post", "/api/billing/reminders/")["reminded"], 0)


class ComplaintTests(Base):
    def test_workflow(self):
        photo = self.upload("resident")
        complaint = self.create("resident", "complaints", category="plumbing", title="Tap leaking", description="Bathroom tap", priority="high", status="resolved")
        pk = complaint["id"]
        self.assertTrue(complaint["ticket_no"].startswith("SC-"))
        self.assertEqual(complaint["status"], "submitted")
        self.call("resident", "patch", f"/api/resources/complaints/{pk}/", {"title": "Tap leaking badly"})
        detail = self.call("resident", "post", f"/api/complaints/{pk}/attachments/", {"file_id": photo["id"]})
        self.assertIn("/api/files/", detail["attachments"][0]["file_url"])
        self.call("neighbour", "get", f"/api/complaints/{pk}/", expect=404)
        self.call("neighbour", "post", f"/api/complaints/{pk}/attachments/", {"file_id": photo["id"]}, expect=(400, 403, 404))
        self.call("resident", "post", f"/api/complaints/{pk}/resolve/", {"comment": "x"}, expect=403)
        staff = self.items("admin", "staff", staff_role="plumber")[0]
        self.call("admin", "post", f"/api/complaints/{pk}/review/")
        self.call("admin", "post", f"/api/complaints/{pk}/assign/", {}, expect=400)
        self.call("admin", "post", f"/api/complaints/{pk}/assign/", {"staff_id": staff["id"]})
        self.call("resident", "patch", f"/api/resources/complaints/{pk}/", {"title": "x"}, expect=409)
        self.call("admin", "post", f"/api/complaints/{pk}/start/")
        self.call("admin", "post", f"/api/complaints/{pk}/comment/", {"comment": "internal note", "is_internal": True})
        self.assertNotIn("internal note", str(self.call("resident", "get", f"/api/complaints/{pk}/")["timeline"]))
        self.call("admin", "post", f"/api/complaints/{pk}/resolve/", {"comment": "Washer replaced"})
        self.assertEqual(self.items("admin", "tasks", staff_id=staff["id"], search=complaint["ticket_no"])[0]["status"], "completed")
        self.call("resident", "post", f"/api/complaints/{pk}/rate/", {"rating": 5, "comment": "Great"})
        self.assertEqual(self.call("resident", "post", f"/api/complaints/{pk}/reopen/", {"comment": "Leaking again"})["status"], "reopened")
        self.call("admin", "post", f"/api/complaints/{pk}/reject/", {"comment": "Duplicate"})
        self.call("admin", "post", f"/api/complaints/{pk}/start/", expect=409)


class VisitorTests(Base):
    def test_gate_approval_flow(self):
        flat = self.flat("B-204")
        visitor = self.create("guard", "visitors", flat_id=flat["id"], name="Plumber", purpose="Repair", visitor_type="service", status="approved")
        pk = visitor["id"]
        self.assertEqual(visitor["status"], "pending")
        self.call("guard", "post", f"/api/visitors/{pk}/entry/", expect=409)
        self.call("neighbour", "post", f"/api/visitors/{pk}/decision/", {"decision": "approved"}, expect=404)
        self.assertIn(pk, [v["id"] for v in self.call("resident", "get", "/api/dashboard/")["visitor_requests"]])
        self.call("guard", "post", f"/api/visitors/{pk}/decision/", {"decision": "approved"}, expect=400)
        self.call("resident", "post", f"/api/visitors/{pk}/decision/", {"decision": "approved"})
        self.call("resident", "post", f"/api/visitors/{pk}/entry/", expect=403)
        self.call("guard", "post", f"/api/visitors/{pk}/entry/")
        slot = next(s for s in self.items("guard", "parking", slot_type="visitor") if s["status"] == "available")
        self.call("guard", "post", f"/api/parking/{slot['id']}/allocate/", {"visitor_id": pk})
        self.call("guard", "post", f"/api/parking/{slot['id']}/allocate/", {"visitor_id": pk}, expect=409)
        self.call("guard", "post", f"/api/visitors/{pk}/exit/")
        self.assertEqual(self.call("guard", "get", f"/api/resources/parking/{slot['id']}/")["status"], "available")
        self.call("guard", "post", f"/api/visitors/{pk}/exit/", expect=409)
        self.assertGreaterEqual(len(self.items("admin", "visitor_logs", search="Plumber")), 4)

    def test_pre_approved_pass_and_otp(self):
        visitor = self.create("resident", "visitors", name="Cousin", purpose="Visit")
        self.assertEqual(visitor["status"], "pre_approved")
        self.assertTrue(visitor["otp"] and visitor["pass_code"])
        result = self.call("guard", "post", "/api/visitors/verify/", {"code": visitor["pass_code"]})
        self.assertTrue(result["valid"])
        self.assertNotIn("otp", result["visitor"])
        wrong = "000000" if visitor["otp"] != "000000" else "111111"
        self.assertFalse(self.call("guard", "post", "/api/visitors/verify/", {"code": wrong, "visitor_id": visitor["id"]})["valid"])
        self.assertTrue(self.call("guard", "post", "/api/visitors/verify/", {"code": visitor["otp"], "visitor_id": visitor["id"]})["valid"])
        self.call("resident", "post", "/api/visitors/verify/", {"code": visitor["pass_code"]}, expect=403)
        self.call("guard", "post", f"/api/visitors/{visitor['id']}/entry/")
        self.assertFalse(self.call("guard", "post", "/api/visitors/verify/", {"code": visitor["pass_code"]})["valid"])
        stats = self.call("admin", "get", "/api/visitors/stats/")
        self.assertEqual(len(stats["hourly"]), 24)

    def test_domestic_help(self):
        helper = self.create("resident", "helpers", full_name="Asha Bai", helper_type="maid", phone="9158012345", id_proof_type="Aadhaar", id_proof_number="1234 5678 9012")
        self.assertEqual(helper["id_proof_last4"], "9012")
        self.assertNotIn("id_proof_enc", helper)
        proof = self.call("admin", "post", f"/api/helpers/{helper['id']}/id-proof/")
        self.assertEqual(proof["id_proof_number"], "1234 5678 9012")
        self.call("resident", "post", f"/api/helpers/{helper['id']}/id-proof/", expect=403)
        self.call("neighbour", "get", f"/api/resources/helpers/{helper['id']}/", expect=404)
        self.assertTrue(self.call("guard", "post", "/api/visitors/verify/", {"code": helper["pass_code"]})["valid"])
        self.call("guard", "post", f"/api/helpers/{helper['id']}/entry/")
        self.call("guard", "post", f"/api/helpers/{helper['id']}/entry/", expect=409)
        self.call("guard", "post", f"/api/helpers/{helper['id']}/exit/")
        self.call("resident", "post", f"/api/helpers/{helper['id']}/access/", {"status": "revoked"})
        self.call("guard", "post", f"/api/helpers/{helper['id']}/entry/", expect=409)
        flat = self.flat("B-204")
        self.call("guard", "post", f"/api/helpers/{helper['id']}/access/", {"status": "approved", "flat_id": flat["id"]}, expect=403)
        self.call("guard", "post", f"/api/helpers/{helper['id']}/access/", {"status": "pending", "flat_id": flat["id"]})
        self.call("resident", "post", f"/api/helpers/{helper['id']}/access/", {"status": "approved"})


class OperationsTests(Base):
    def test_announcements(self):
        wing_a = next(b for b in self.items("admin", "buildings") if b["name"] == "Wing A")
        targeted = self.create("admin", "announcements", title="Only Wing A", body="x", category="general", building_id=wing_a["id"])
        later = self.create("admin", "announcements", title="Later", body="x", category="general", publish_at=stamp(5))
        emergency = self.create("admin", "announcements", title="Gas leak", body="Evacuate", category="emergency", priority="urgent")
        titles = [a["title"] for a in self.items("resident", "announcements")]
        self.assertIn("Gas leak", titles)
        self.assertNotIn("Only Wing A", titles)
        self.assertNotIn("Later", titles)
        self.assertIn("Only Wing A", [a["title"] for a in self.items("neighbour", "announcements")])
        notes = self.call("resident", "get", "/api/notifications/")
        self.assertIn("EMERGENCY: Gas leak", [n["title"] for n in notes["items"]])
        self.call("admin", "patch", f"/api/resources/announcements/{later['id']}/", {"publish_at": stamp(-1)})
        self.assertIn("Later", [a["title"] for a in self.items("resident", "announcements")])
        for row in (targeted, later, emergency):
            self.call("admin", "delete", f"/api/resources/announcements/{row['id']}/")

    def test_amenity_booking(self):
        hall = next(a for a in self.items("resident", "amenities") if a["amenity_type"] == "party_hall")
        availability = self.call("resident", "get", f"/api/amenities/{hall['id']}/availability/", {"date": day(20)})
        self.assertTrue(availability["slots"])
        body = {"amenity_id": hall["id"], "booking_date": day(20), "start_time": "10:00", "end_time": "14:00", "guests": 30}
        booking = self.call("resident", "post", "/api/bookings/", body)
        self.assertEqual(booking["status"], "pending")
        self.call("neighbour", "post", "/api/bookings/", body, expect=409)
        self.call("resident", "post", "/api/bookings/", {**body, "start_time": "11:00", "end_time": "15:00"}, expect=400)
        self.call("resident", "post", "/api/bookings/", {**body, "booking_date": day(-1)}, expect=400)
        self.call("neighbour", "post", f"/api/bookings/{booking['id']}/cancel/", expect=404)
        self.call("resident", "post", f"/api/bookings/{booking['id']}/approve/", expect=403)
        self.call("admin", "post", f"/api/bookings/{booking['id']}/approve/")
        self.call("resident", "post", f"/api/bookings/{booking['id']}/cancel/", {"reason": "Plans changed"})
        self.call("neighbour", "post", "/api/bookings/", body)
        pool = next(a for a in self.items("resident", "amenities") if a["amenity_type"] == "swimming_pool")
        slot = {"amenity_id": pool["id"], "booking_date": day(5), "start_time": "09:00", "end_time": "10:00"}
        self.call("resident", "post", "/api/bookings/", {**slot, "guests": 19})
        self.call("neighbour", "post", "/api/bookings/", {**slot, "guests": 2}, expect=409)
        self.call("neighbour", "post", "/api/bookings/", {**slot, "guests": 1})

    def test_staff(self):
        staff = self.create("admin", "staff", full_name="Temp Worker", staff_role="cleaner", phone="9000000001")
        self.call("guard", "post", "/api/attendance/", {"staff_id": staff["id"], "status": "present", "check_in": "09:00"})
        self.call("guard", "post", "/api/attendance/", {"staff_id": staff["id"], "check_out": "18:00"})
        row = next(r for r in self.call("admin", "get", "/api/attendance/") if r["staff_id"] == staff["id"])
        self.assertEqual((row["check_in"], row["check_out"]), ("09:00:00", "18:00:00"))
        self.call("guard", "post", "/api/attendance/", {"staff_id": staff["id"], "attendance_date": day(-1)}, expect=403)
        task = self.create("admin", "tasks", staff_id=staff["id"], title="Clean terrace", due_date=day(2))
        self.call("admin", "delete", f"/api/resources/staff/{staff['id']}/", expect=409)
        self.call("admin", "post", f"/api/tasks/{task['id']}/status/", {"status": "completed"})
        self.call("admin", "delete", f"/api/resources/staff/{staff['id']}/")

    def test_expenses_income_and_reports(self):
        category = self.create("admin", "expense_categories", name="Test category")
        small = self.create("admin", "expenses", category_id=category["id"], title="Bulbs", amount=500, expense_date=day())
        large = self.create("admin", "expenses", category_id=category["id"], title="Painting", amount=90000, expense_date=day())
        self.assertTrue(large["requires_committee"])
        self.assertFalse(small["requires_committee"])
        self.call("committee", "post", f"/api/expenses/{small['id']}/approve/", expect=403)
        self.call("admin", "post", f"/api/expenses/{large['id']}/approve/", expect=403)
        self.call("admin", "post", f"/api/expenses/{large['id']}/pay/", expect=409)
        self.call("committee", "post", f"/api/expenses/{large['id']}/approve/")
        self.call("admin", "post", f"/api/expenses/{large['id']}/pay/", {"payment_method": "cheque", "payment_ref": "123"})
        self.call("admin", "delete", f"/api/resources/expenses/{large['id']}/", expect=409)
        self.call("admin", "post", f"/api/expenses/{small['id']}/reject/", {"reason": "No bill"})
        self.call("admin", "delete", f"/api/resources/expenses/{small['id']}/")
        self.call("admin", "delete", f"/api/resources/expense_categories/{category['id']}/", expect=409)
        self.create("admin", "incomes", source="Hoarding", category="advertisement", amount=1000, income_date=day())
        for name in ("collection", "yearly_collection", "defaulters", "statement", "income_expense", "complaints", "visitors", "emergency_visitors", "staff"):
            data = self.call("committee", "get", f"/api/reports/{name}/", {"from": day(-200), "to": day()})
            self.assertTrue(data["columns"], name)
            self.assertIn(b"%PDF", self.call("admin", "get", f"/api/reports/{name}/pdf/").content[:8])
            self.assertIn("text/csv", self.call("admin", "get", f"/api/reports/{name}/csv/").headers["Content-Type"])
        self.call("admin", "get", "/api/reports/nope/", expect=404)

    def test_sos(self):
        category = self.call("resident", "get", "/api/lookups/")["emergency_categories"][0]
        alert = self.call("resident", "post", "/api/sos/", {"category_id": category["id"], "message": "Help"})
        same = self.call("resident", "post", "/api/sos/", {"category_id": category["id"]})
        self.assertEqual(alert["id"], same["id"])
        self.assertTrue(any(n["type"] == "sos" for n in self.call("guard", "get", "/api/notifications/")["items"]))
        self.call("neighbour", "post", f"/api/sos/{alert['id']}/resolve/", expect=403)
        self.call("guard", "post", f"/api/sos/{alert['id']}/acknowledge/")
        self.call("guard", "post", f"/api/sos/{alert['id']}/resolve/", {"notes": "Handled"})
        self.call("guard", "post", f"/api/sos/{alert['id']}/resolve/", expect=409)

    def test_dashboards_lookups_search(self):
        for person in ("super", "admin", "committee", "resident", "guard", "other_admin", "other_resident"):
            data = self.call(person, "get", "/api/dashboard/")
            self.assertIn("role", data)
            self.call(person, "get", "/api/badges/")
            self.call(person, "get", "/api/lookups/")
        admin = self.call("admin", "get", "/api/dashboard/")
        self.assertEqual(admin["flats"]["total"], 56)
        self.assertEqual(len(admin["trend"]), 6)
        self.assertTrue(self.call("admin", "get", "/api/search/", {"q": "Meera"})["residents"])
        self.assertEqual(len(self.call("resident", "get", "/api/lookups/")["flats"]), 1)


class CommunityTests(Base):
    def test_polls(self):
        body = {"title": "Paint colour?", "closes_at": stamp(3), "options": ["White", "Cream"], "audience": "all"}
        self.call("resident", "post", "/api/polls/", body, expect=403)
        self.call("committee", "post", "/api/polls/", {**body, "options": ["One"]}, expect=400)
        poll = self.call("committee", "post", "/api/polls/", body)["id"]
        self.call("committee", "put", f"/api/polls/{poll}/", {**body, "title": "Wall paint colour?"})
        data = self.call("resident", "get", f"/api/resources/polls/{poll}/")
        option = data["options"][0]["id"]
        voted = self.call("resident", "post", f"/api/polls/{poll}/vote/", {"option_id": option})
        self.assertEqual(voted["my_option_id"], option)
        self.assertIsNone(voted["options"][0]["votes"])  # hidden while open
        self.call("resident", "post", f"/api/polls/{poll}/vote/", {"option_id": option}, expect=409)
        self.call("committee", "put", f"/api/polls/{poll}/", body, expect=409)
        self.call("guard", "post", f"/api/polls/{poll}/vote/", {"option_id": option}, expect=403)
        self.assertEqual(len(self.call("admin", "get", f"/api/polls/{poll}/turnout/")), 1)
        closed = self.call("committee", "post", f"/api/polls/{poll}/close/")
        self.assertEqual(closed["options"][0]["votes"], 1)
        self.call("neighbour", "post", f"/api/polls/{poll}/vote/", {"option_id": option}, expect=409)
        owners = next(p for p in self.items("resident", "polls") if p["audience"] == "owners")
        self.call("tenant", "get", f"/api/resources/polls/{owners['id']}/", expect=404)
        self.call("admin", "delete", f"/api/resources/polls/{poll}/")

    def test_lost_found_marketplace_messages(self):
        item = self.create("resident", "lost_found", item_type="lost", title="Umbrella", description="Black")
        self.call("neighbour", "patch", f"/api/resources/lost_found/{item['id']}/", {"status": "closed"}, expect=404)
        sent = self.call("neighbour", "post", "/api/messages/", {"context_type": "lost_found", "context_id": item["id"], "body": "I found it"})
        self.assertEqual(sent["to_user"], self.who("resident").user["id"])
        thread = next(t for t in self.call("resident", "get", "/api/messages/") if t["context_id"] == item["id"] and t["context_type"] == "lost_found")
        self.assertNotIn("phone", thread)
        self.call("resident", "post", "/api/messages/", {"context_type": "lost_found", "context_id": item["id"], "to_user": thread["other_id"], "body": "Thanks"})
        messages = self.call("neighbour", "get", "/api/messages/thread/", {"type": "lost_found", "id": item["id"], "other": self.who("resident").user["id"]})
        self.assertEqual(len(messages), 2)
        self.call("resident", "post", "/api/messages/", {"context_type": "lost_found", "context_id": item["id"], "to_user": self.who("tenant").user["id"], "body": "spam"}, expect=403)
        self.call("resident", "patch", f"/api/resources/lost_found/{item['id']}/", {"status": "returned"})

        listing = self.create("neighbour", "listings", title="Chair", description="Wooden", listing_type="sale", price=500)
        self.call("neighbour", "post", f"/api/listings/{listing['id']}/report/", {"reason": "own"}, expect=409)
        for person in ("resident", "tenant", "committee"):
            self.call(person, "post", f"/api/listings/{listing['id']}/report/", {"reason": "Suspicious"})
        self.call("resident", "get", f"/api/resources/listings/{listing['id']}/", expect=404)
        self.call("neighbour", "patch", f"/api/resources/listings/{listing['id']}/", {"status": "active"}, expect=409)
        self.call("admin", "post", f"/api/listings/{listing['id']}/moderate/", {"action": "restore"})
        self.call("resident", "get", f"/api/resources/listings/{listing['id']}/")
        self.call("neighbour", "delete", f"/api/resources/listings/{listing['id']}/")

    def test_events(self):
        event = self.create("admin", "events", title="Movie night", location="Lawn", starts_at=stamp(4, 19), capacity=3)
        pk = event["id"]
        self.assertEqual(self.call("resident", "post", f"/api/events/{pk}/register/", {"attendees": 2})["my_status"], "registered")
        self.call("neighbour", "post", f"/api/events/{pk}/register/", {"attendees": 2}, expect=409)
        self.call("neighbour", "post", f"/api/events/{pk}/register/", {"attendees": 1})
        self.assertEqual(self.call("admin", "post", f"/api/events/{pk}/remind/")["reminded"], 2)
        registration = self.items("admin", "registrations", event_id=pk, search="Meera")[0]
        self.call("admin", "post", f"/api/registrations/{registration['id']}/attendance/", {"attended": True})
        self.call("neighbour", "post", f"/api/events/{pk}/register/", {"attendees": 0})
        self.call("admin", "patch", f"/api/resources/events/{pk}/", {"status": "cancelled"})
        self.call("tenant", "post", f"/api/events/{pk}/register/", {"attendees": 1}, expect=409)

    def test_vehicles_parking_violations_utilities(self):
        vehicle = self.create("resident", "vehicles", registration_no="MH12 ZZ 1234", vehicle_type="four_wheeler")
        self.create("neighbour", "vehicles", registration_no="mh12zz1234", vehicle_type="four_wheeler", expect=409)
        free = next(s for s in self.items("admin", "parking", slot_type="resident", vehicle_type="four_wheeler") if s["status"] == "available")
        self.call("guard", "post", f"/api/parking/{free['id']}/allocate/", {"vehicle_id": vehicle["id"]}, expect=403)
        self.call("admin", "post", f"/api/parking/{free['id']}/allocate/", {"vehicle_id": vehicle["id"]})
        self.assertIn(free["slot_no"], [s["slot_no"] for s in self.items("resident", "parking")])
        self.call("resident", "delete", f"/api/resources/vehicles/{vehicle['id']}/")
        self.assertEqual(self.call("admin", "get", f"/api/resources/parking/{free['id']}/")["status"], "available")
        violation = self.create("resident", "violations", vehicle_no="MH01AA0001", location="Gate", status="resolved")
        self.assertEqual(violation["status"], "open")
        self.call("guard", "patch", f"/api/resources/violations/{violation['id']}/", {"status": "resolved", "resolution": "Moved"})
        issue = self.create("resident", "utilities", utility="water", issue_type="outage", title="No water")
        self.call("admin", "patch", f"/api/resources/utilities/{issue['id']}/", {"status": "resolved"})

    def test_documents_and_files(self):
        titles = lambda who: {d["visibility"] for d in self.items(who, "documents")}  # noqa: E731
        self.assertEqual(titles("resident"), {"all"})
        self.assertEqual(titles("committee"), {"all", "committee"})
        self.assertEqual(titles("admin"), {"all", "committee", "admin"})
        document = self.items("resident", "documents")[0]
        client = Client()
        response = client.get(document["file_url"])
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.headers["X-Content-Type-Options"], "nosniff")
        self.assertEqual(client.get(document["file_url"].split("?")[0] + "?t=forged").status_code, 403)
        secret = next(d for d in self.items("admin", "documents") if d["visibility"] == "admin")
        self.call("resident", "get", f"/api/resources/documents/{secret['id']}/", expect=404)
        self.upload("admin", "evil.exe", b"MZ....", expect=400)
        self.upload("admin", "fake.png", b"<script>alert(1)</script>", expect=400)
        self.upload("admin", "big.png", b"\x89PNG\r\n\x1a\n" + b"0" * (6 * 1024 * 1024), expect=400)
        mine = self.upload("resident", "note.txt", b"hello")
        # nobody can attach a file somebody else uploaded
        self.create("neighbour", "lost_found", item_type="lost", title="x", description="y", photo_file_id=mine["id"], expect=400)
        new = self.create("admin", "documents", title="NOC", category="noc", file_id=self.upload("admin", "noc.pdf", b"%PDF-1.4 test")["id"])
        self.call("admin", "delete", f"/api/resources/documents/{new['id']}/")

    def test_notifications_and_devices(self):
        data = self.call("resident", "get", "/api/notifications/", {"unread": "true"})
        if data["items"]:
            self.call("resident", "post", "/api/notifications/read/", {"id": data["items"][0]["id"]})
        self.call("resident", "post", "/api/notifications/read/", {})
        self.assertEqual(self.call("resident", "get", "/api/notifications/")["unread"], 0)
        self.call("resident", "post", "/api/devices/", {"token": "device-token-1"})

    def test_audit_trail(self):
        self.create("admin", "emergency_contacts", name="Audit", contact_role="Test", phone="100")
        row = self.call("admin", "get", "/api/resources/audit/", {"entity": "emergency_contacts"})["items"][0]
        self.assertEqual((row["action"], row["user_name"]), ("create", "Rohit Kulkarni"))


if __name__ == "__main__":
    unittest.main()
