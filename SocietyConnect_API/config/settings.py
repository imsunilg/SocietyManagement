"""SocietyConnect settings. All environment specific values come from .env."""
import os
from pathlib import Path

from django.core.exceptions import ImproperlyConfigured
from dotenv import load_dotenv

BASE_DIR = Path(__file__).resolve().parent.parent
load_dotenv(BASE_DIR / ".env")


def _use_system_libpq():
    """On Windows, psycopg loads libpq from the local PostgreSQL installation (set PG_BIN to override)."""
    if os.name != "nt":
        return
    configured = os.environ.get("PG_BIN", "").strip()
    found = sorted(Path(os.environ.get("ProgramFiles", r"C:\Program Files")).glob("PostgreSQL/*/bin/libpq.dll"),
                   key=lambda p: int(p.parts[-3]) if p.parts[-3].isdigit() else 0, reverse=True)
    folder = configured or (str(found[0].parent) if found else "")
    if folder:
        os.environ["PATH"] = folder + os.pathsep + os.environ.get("PATH", "")
        os.add_dll_directory(folder)


_use_system_libpq()


def env(name, default=""):
    return os.environ.get(name, default).strip()


def env_bool(name, default=False):
    return env(name, str(default)).lower() in ("1", "true", "yes", "on")


def env_list(name, default=""):
    return [v.strip() for v in env(name, default).split(",") if v.strip()]


DEBUG = env_bool("DEBUG", False)
SECRET_KEY = env("SECRET_KEY")
if not SECRET_KEY or (not DEBUG and (SECRET_KEY.startswith("replace-") or len(SECRET_KEY) < 32)):
    raise ImproperlyConfigured("Set a long random SECRET_KEY in .env")

ALLOWED_HOSTS = env_list("ALLOWED_HOSTS", "localhost,127.0.0.1")
ROOT_URLCONF = "config.urls"
WSGI_APPLICATION = "config.wsgi.application"

INSTALLED_APPS = ["rest_framework", "corsheaders", "core", "api"]

MIDDLEWARE = [
    "django.middleware.security.SecurityMiddleware",
    "corsheaders.middleware.CorsMiddleware",
    "django.middleware.common.CommonMiddleware",
    "django.middleware.clickjacking.XFrameOptionsMiddleware",
]

# Data access goes exclusively through PostgreSQL functions (core.db); the Django ORM is not used.
DATABASES = {}
DB_CONNECTION = env("DB_CONNECTION")
DB_DIR = Path(env("DB_DIR", str(BASE_DIR.parent / "SocietyConnect_DB"))).resolve()
WEB_DIST = Path(env("WEB_DIST", str(BASE_DIR.parent / "SocietyConnect_WEB" / "dist"))).resolve()
MEDIA_ROOT = Path(env("MEDIA_ROOT", str(BASE_DIR / "media"))).resolve()

CACHES = {"default": {"BACKEND": "django.core.cache.backends.locmem.LocMemCache"}}

LANGUAGE_CODE = "en-in"
TIME_ZONE = env("TIME_ZONE", "Asia/Kolkata")
USE_TZ = True

PASSWORD_HASHERS = ["django.contrib.auth.hashers.PBKDF2PasswordHasher"]
AUTH_PASSWORD_VALIDATORS = [
    {"NAME": "django.contrib.auth.password_validation.CommonPasswordValidator"},
]

REST_FRAMEWORK = {
    "DEFAULT_AUTHENTICATION_CLASSES": ["core.auth.JWTAuthentication"],
    "DEFAULT_PERMISSION_CLASSES": ["rest_framework.permissions.IsAuthenticated"],
    "DEFAULT_RENDERER_CLASSES": ["rest_framework.renderers.JSONRenderer"],
    "UNAUTHENTICATED_USER": None,
    "EXCEPTION_HANDLER": "core.errors.exception_handler",
    "DEFAULT_THROTTLE_CLASSES": [
        "rest_framework.throttling.AnonRateThrottle",
        "rest_framework.throttling.UserRateThrottle",
    ],
    "DEFAULT_THROTTLE_RATES": {
        "anon": env("THROTTLE_ANON", "120/min"),
        "user": env("THROTTLE_USER", "900/min"),
        "auth": env("THROTTLE_AUTH", "10/min"),
        "register": env("THROTTLE_REGISTER", "20/hour"),
        "sensitive": env("THROTTLE_SENSITIVE", "40/min"),
    },
    "NUM_PROXIES": 1 if env_bool("TRUST_PROXY") else 0,
}

# security
CORS_ALLOWED_ORIGINS = env_list("CORS_ALLOWED_ORIGINS")
CORS_ALLOW_CREDENTIALS = True
CORS_ALLOW_HEADERS = ["authorization", "content-type", "x-society-id"]
COOKIE_SECURE = env_bool("COOKIE_SECURE", not DEBUG)
SECURE_CONTENT_TYPE_NOSNIFF = True
SECURE_REFERRER_POLICY = "same-origin"
X_FRAME_OPTIONS = "SAMEORIGIN"
if env_bool("TRUST_PROXY"):
    SECURE_PROXY_SSL_HEADER = ("HTTP_X_FORWARDED_PROTO", "https")
DATA_UPLOAD_MAX_MEMORY_SIZE = 2 * 1024 * 1024
FILE_UPLOAD_MAX_MEMORY_SIZE = 12 * 1024 * 1024

ACCESS_TOKEN_MINUTES = int(env("ACCESS_TOKEN_MINUTES", "15"))
REFRESH_TOKEN_DAYS = int(env("REFRESH_TOKEN_DAYS", "14"))
FIELD_ENCRYPTION_KEY = env("FIELD_ENCRYPTION_KEY") or SECRET_KEY

RUN_SCHEDULER = env_bool("RUN_SCHEDULER", True)

# One-click demo accounts on the sign-in screen. Off unless this is a development setup with demo data,
# or DEMO_LOGIN=true is set deliberately (for a public demonstration server).
DEMO_LOGIN = env_bool("DEMO_LOGIN") if env("DEMO_LOGIN") else DEBUG and env_bool("SEED_DEMO")
DEMO_PASSWORD = env("DEMO_PASSWORD", "Society@123")
ADMIN_EMAIL = env("ADMIN_EMAIL", "superadmin@societyconnect.local")

RAZORPAY_KEY_ID = env("RAZORPAY_KEY_ID")
RAZORPAY_KEY_SECRET = env("RAZORPAY_KEY_SECRET")
RAZORPAY_WEBHOOK_SECRET = env("RAZORPAY_WEBHOOK_SECRET")
ALLOW_SIMULATED_PAYMENTS = DEBUG and env_bool("ALLOW_SIMULATED_PAYMENTS", True)
CLOUDINARY_URL = env("CLOUDINARY_URL")
FIREBASE_CREDENTIALS_FILE = env("FIREBASE_CREDENTIALS_FILE")

LOGGING = {
    "version": 1,
    "disable_existing_loggers": False,
    "formatters": {"simple": {"format": "%(asctime)s %(levelname)s %(name)s: %(message)s"}},
    "handlers": {"console": {"class": "logging.StreamHandler", "formatter": "simple"}},
    "root": {"handlers": ["console"], "level": "INFO"},
}
