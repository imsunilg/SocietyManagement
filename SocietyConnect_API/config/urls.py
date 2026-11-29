from django.conf import settings
from django.http import FileResponse, HttpResponse, JsonResponse
from django.urls import include, path, re_path


def spa(request, asset=""):
    """Serves the built React application (production mode). In development Vite serves it instead."""
    dist = settings.WEB_DIST
    target = (dist / asset).resolve()
    if asset and target.is_file() and target.is_relative_to(dist):
        response = FileResponse(target.open("rb"))
        if asset.startswith("assets/"):
            response["Cache-Control"] = "public, max-age=31536000, immutable"
        return response
    index = dist / "index.html"
    if index.is_file():
        return FileResponse(index.open("rb"), content_type="text/html")
    return HttpResponse("SocietyConnect API is running. Build the web app or open the Vite dev server.")


def api_not_found(request, *args, **kwargs):
    return JsonResponse({"detail": "Not found."}, status=404)


urlpatterns = [
    path("api/", include("api.urls")),
    re_path(r"^api/.*$", api_not_found),
    re_path(r"^(?P<asset>.*)$", spa),
]
