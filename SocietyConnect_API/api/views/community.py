"""Polls, events, marketplace moderation, messaging, notifications and file upload/download."""
from django.http import FileResponse, HttpResponseRedirect
from rest_framework import serializers
from rest_framework.decorators import api_view, authentication_classes, parser_classes, permission_classes, throttle_classes
from rest_framework.parsers import MultiPartParser
from rest_framework.permissions import AllowAny
from rest_framework.response import Response

from api.base import SensitiveThrottle, call, form, jsonable, ok, valid
from core import db, files

ID = serializers.IntegerField


def poll_form():
    return form(title=serializers.CharField(max_length=150),
                description=serializers.CharField(max_length=2000, required=False, allow_blank=True),
                audience=serializers.ChoiceField(choices=["all", "owners", "committee"], default="all"),
                one_vote_per_flat=serializers.BooleanField(default=False),
                closes_at=serializers.DateTimeField(),
                options=serializers.ListField(child=serializers.CharField(max_length=120, allow_blank=True), max_length=20))


@api_view(["POST"])
def poll_create(request):
    return ok(call(request, "fn_poll_save", None, jsonable(valid(poll_form(), request))), status=201)


@api_view(["PUT"])
def poll_update(request, pk):
    return ok(call(request, "fn_poll_save", pk, jsonable(valid(poll_form(), request))))


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def poll_vote(request, pk):
    data = valid(form(option_id=ID(min_value=1)), request)
    return ok(call(request, "fn_poll_vote", pk, data["option_id"]))


@api_view(["POST"])
def poll_close(request, pk):
    return ok(call(request, "fn_poll_close", pk))


@api_view(["GET"])
def poll_turnout(request, pk):
    return ok(call(request, "fn_poll_turnout", pk))


@api_view(["POST"])
def event_register(request, pk):
    data = valid(form(attendees=ID(min_value=0, max_value=20)), request)
    return ok(call(request, "fn_event_register", pk, data["attendees"]))


@api_view(["POST"])
def event_remind(request, pk):
    return ok(call(request, "fn_event_remind", pk))


@api_view(["POST"])
def registration_attendance(request, pk):
    data = valid(form(attended=serializers.BooleanField()), request)
    return ok(call(request, "fn_event_attendance", pk, data["attended"]))


@api_view(["POST"])
@throttle_classes([SensitiveThrottle])
def listing_report(request, pk):
    data = valid(form(reason=serializers.CharField(max_length=300)), request)
    return ok(call(request, "fn_listing_report", pk, data["reason"]), status=201)


@api_view(["POST"])
def listing_moderate(request, pk):
    data = valid(form(action=serializers.ChoiceField(choices=["remove", "restore"])), request)
    return ok(call(request, "fn_listing_moderate", pk, data["action"]))


# protected messaging ------------------------------------------------------------
CONTEXTS = ["lost_found", "marketplace"]


@api_view(["GET", "POST"])
def messages(request):
    if request.method == "POST":
        data = valid(form(context_type=serializers.ChoiceField(choices=CONTEXTS), context_id=ID(min_value=1),
                          to_user=ID(min_value=1, required=False, allow_null=True),
                          body=serializers.CharField(max_length=1000)), request)
        return ok(call(request, "fn_message_send", data["context_type"], data["context_id"], data.get("to_user"), data["body"]), status=201)
    return ok(call(request, "fn_message_threads"))


@api_view(["GET"])
def message_thread(request):
    query = form(type=serializers.ChoiceField(choices=CONTEXTS), id=ID(min_value=1), other=ID(min_value=1))(data=request.query_params)
    query.is_valid(raise_exception=True)
    data = query.validated_data
    return ok(call(request, "fn_message_thread", data["type"], data["id"], data["other"]))


# notifications -------------------------------------------------------------------
@api_view(["GET"])
def notifications(request):
    page = request.query_params.get("page", "1")
    size = request.query_params.get("page_size", "20")
    return ok(call(request, "fn_notification_list",
                   int(page) if page.isdigit() and len(page) < 7 else 1,
                   int(size) if size.isdigit() and len(size) < 4 else 20,
                   request.query_params.get("unread") == "true"))


@api_view(["POST"])
def notifications_read(request):
    data = valid(form(id=ID(min_value=1, required=False, allow_null=True)), request)
    return ok(call(request, "fn_notification_read", data.get("id")))


@api_view(["POST"])
def device(request):
    data = valid(form(token=serializers.CharField(max_length=500), platform=serializers.CharField(max_length=30, default="web")), request)
    return ok(call(request, "fn_device_token_save", data["token"], data["platform"]), status=201)


# files ------------------------------------------------------------------------------
@api_view(["POST"])
@parser_classes([MultiPartParser])
@throttle_classes([SensitiveThrottle])
def upload(request):
    uploaded = request.FILES.get("file")
    if uploaded is None:
        raise serializers.ValidationError({"file": ["Choose a file to upload."]})
    if uploaded.size > 10 * files.MB:
        raise serializers.ValidationError({"file": ["The file is larger than 10 MB."]})
    me = db.call("fn_auth_me", request.user.id)
    header = request.headers.get("X-Society-Id", "")
    allowed = [s["id"] for s in me["societies"]]
    society = int(header) if header.isdigit() and int(header) in allowed else (allowed[0] if allowed else None)
    if society is None:
        raise serializers.ValidationError("Create or select a society first.")
    name = uploaded.name.replace("\\", "/").rsplit("/", 1)[-1][-120:]
    data = uploaded.read()
    storage, path, mime = files.store(society, name, data)
    record = call(request, "fn_file_create", storage, path, name, mime, len(data))
    return ok({**record, "url": files.signed_url(record["id"])}, status=201)


@api_view(["GET"])
@authentication_classes([])
@permission_classes([AllowAny])
@throttle_classes([])
def download(request, pk):
    if not files.verify_token(pk, request.query_params.get("t", "")):
        return Response({"detail": "This link has expired. Reload the page and try again."}, status=403)
    record = db.call("fn_file_get", pk)
    if not record:
        return Response({"detail": "File not found."}, status=404)
    if record["storage"] == "cloudinary":
        return HttpResponseRedirect(files.cloudinary_url(record["path"]))
    target = files.local_path(record["path"])
    if target is None:
        return Response({"detail": "File not found."}, status=404)
    inline = record["mime"].startswith("image/") or record["mime"] == "application/pdf"
    response = FileResponse(target.open("rb"), content_type=record["mime"],
                            as_attachment=not inline, filename=record["original_name"])
    response["Cache-Control"] = "private, max-age=3600"
    if record["mime"].startswith("image/"):
        response["Content-Security-Policy"] = "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'"
    return response
