"""Validated uploads, stored locally or on Cloudinary, served through short lived signed links."""
import io
import uuid

from django.conf import settings
from django.core import signing
from rest_framework.exceptions import ValidationError

MB = 1024 * 1024
LINK_MAX_AGE = 6 * 3600

# extension -> (mime type, maximum size, content check)
ALLOWED = {
    "jpg": ("image/jpeg", 5 * MB, lambda d: d.startswith(b"\xff\xd8\xff")),
    "jpeg": ("image/jpeg", 5 * MB, lambda d: d.startswith(b"\xff\xd8\xff")),
    "png": ("image/png", 5 * MB, lambda d: d.startswith(b"\x89PNG\r\n\x1a\n")),
    "webp": ("image/webp", 5 * MB, lambda d: d[:4] == b"RIFF" and d[8:12] == b"WEBP"),
    "pdf": ("application/pdf", 10 * MB, lambda d: d.startswith(b"%PDF-")),
    "docx": ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", 10 * MB,
             lambda d: d.startswith(b"PK\x03\x04") and b"word/" in d),
    "xlsx": ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", 10 * MB,
             lambda d: d.startswith(b"PK\x03\x04") and b"xl/" in d),
    "txt": ("text/plain", 1 * MB, lambda d: b"\x00" not in d),
}


def validate(name, data):
    extension = name.rsplit(".", 1)[-1].lower() if "." in name else ""
    if extension not in ALLOWED:
        raise ValidationError({"file": [f"Allowed file types: {', '.join(sorted(ALLOWED))}."]})
    mime, limit, check = ALLOWED[extension]
    if not data:
        raise ValidationError({"file": ["The file is empty."]})
    if len(data) > limit:
        raise ValidationError({"file": [f"The file is larger than {limit // MB} MB."]})
    if not check(data):
        raise ValidationError({"file": ["The file content does not match its type."]})
    return extension, mime


def _cloudinary():
    import cloudinary
    import cloudinary.uploader
    import cloudinary.utils

    from urllib.parse import urlparse

    url = urlparse(settings.CLOUDINARY_URL)
    cloudinary.config(cloud_name=url.hostname, api_key=url.username, api_secret=url.password, secure=True)
    return cloudinary


def store(society_id, name, data):
    """Returns (storage, path, mime)."""
    extension, mime = validate(name, data)
    if settings.CLOUDINARY_URL:
        cloud = _cloudinary()
        resource_type = "image" if mime.startswith("image/") else "raw"
        public_id = f"societyconnect/{society_id}/{uuid.uuid4().hex}"
        if resource_type == "raw":
            public_id += f".{extension}"
        result = cloud.uploader.upload(io.BytesIO(data), public_id=public_id, resource_type=resource_type, type="authenticated")
        suffix = "" if resource_type == "raw" else f".{result.get('format', extension)}"
        return "cloudinary", f"{resource_type}|{result['public_id']}{suffix}", mime

    relative = f"{int(society_id)}/{uuid.uuid4().hex}.{extension}"
    target = settings.MEDIA_ROOT / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)
    return "local", relative, mime


def cloudinary_url(path):
    resource_type, public_id = path.split("|", 1)
    url, _ = _cloudinary().utils.cloudinary_url(public_id, resource_type=resource_type, type="authenticated", sign_url=True)
    return url


def local_path(path):
    target = (settings.MEDIA_ROOT / path).resolve()
    return target if target.is_relative_to(settings.MEDIA_ROOT) and target.is_file() else None


def signed_url(file_id):
    token = signing.TimestampSigner(salt="sc.file").sign(str(file_id))
    return f"/api/files/{file_id}/?t={token}"


def verify_token(file_id, token):
    try:
        return signing.TimestampSigner(salt="sc.file").unsign(token, max_age=LINK_MAX_AGE) == str(file_id)
    except signing.BadSignature:
        return False


def add_links(payload):
    """Adds 'photo_url' next to 'photo_file_id' (and so on) anywhere in a response.

    Only rows the caller was already allowed to read pass through here.
    """
    if isinstance(payload, list):
        for item in payload:
            add_links(item)
    elif isinstance(payload, dict):
        for key in list(payload):
            value = payload[key]
            if key.endswith("file_id") and isinstance(value, int):
                payload[key[: -len("file_id")] .rstrip("_") + "_url" if key != "file_id" else "file_url"] = signed_url(value)
            else:
                add_links(value)
    return payload
