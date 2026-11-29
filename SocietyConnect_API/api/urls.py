from django.urls import path, register_converter

from api.views import admin, auth, billing, community, operations, resources


_registered = set()


def choices(*values):
    """A path converter that only accepts the listed words."""
    name = "c_" + "_".join(values)
    if name not in _registered:
        converter = type(name, (), {"regex": "|".join(values), "to_python": lambda self, v: v, "to_url": lambda self, v: v})
        register_converter(converter, name)
        _registered.add(name)
    return name


def action(*values):
    return f"<{choices(*values)}:action>"


urlpatterns = [
    path("health/", admin.health),

    # authentication
    path("auth/login/", auth.login),
    path("auth/demo/", auth.demo_accounts),
    path("auth/refresh/", auth.refresh),
    path("auth/logout/", auth.logout),
    path("auth/register/", auth.register),
    path("auth/society/", auth.society_lookup),
    path("auth/me/", auth.me),
    path("auth/password/", auth.change_password),

    # generic resources
    path("resources/<slug:entity>/", resources.collection),
    path("resources/<slug:entity>/export/", resources.export),
    path("resources/<slug:entity>/<int:pk>/", resources.item),

    # administration and overview
    path("dashboard/", admin.dashboard),
    path("badges/", admin.badges),
    path("lookups/", admin.lookups),
    path("search/", admin.search),
    path("users/", admin.users),
    path("users/grant/", admin.user_grant),
    path("users/<int:pk>/", admin.user_item),
    path("permissions/", admin.permissions),
    path("reports/<slug:name>/", admin.report),
    path(f"reports/<slug:name>/<{choices('csv', 'pdf')}:kind>/", admin.report_file),

    # billing and payments
    path("billing/generate/", billing.generate_bills),
    path("billing/reminders/", billing.reminders),
    path("billing/ledger/", billing.ledger),
    path("billing/bills/<int:pk>/", billing.bill_detail),
    path("billing/bills/<int:pk>/cancel/", billing.bill_cancel),
    path("billing/bills/<int:pk>/waive/", billing.bill_waive),
    path("payments/config/", billing.gateway_config),
    path("payments/order/", billing.create_order),
    path("payments/verify/", billing.verify_payment),
    path("payments/failed/", billing.payment_failed),
    path("payments/simulate/", billing.simulate_payment),
    path("payments/webhook/", billing.webhook),
    path("payments/manual/", billing.manual_payment),
    path("payments/summary/", billing.payment_summary),
    path(f"payments/<int:pk>/<{choices('approve', 'reject')}:decision>/", billing.decide_payment),
    path("payments/<int:pk>/receipt/", billing.receipt),
    path("payments/<int:pk>/receipt/pdf/", billing.receipt_pdf),

    # operations
    path("complaints/<int:pk>/", operations.complaint_detail),
    path("complaints/<int:pk>/attachments/", operations.complaint_attach),
    path(f"complaints/<int:pk>/{action('review', 'assign', 'start', 'resolve', 'reject', 'reopen', 'comment', 'rate')}/",
         operations.complaint_action),
    path("visitors/verify/", operations.visitor_verify),
    path("visitors/stats/", operations.visitor_stats),
    path("visitors/<int:pk>/decision/", operations.visitor_decision),
    path(f"visitors/<int:pk>/{action('entry', 'exit')}/", operations.visitor_gate),
    path("directory/", operations.directory),
    path("helpers/<int:pk>/access/", operations.helper_access),
    path("helpers/<int:pk>/id-proof/", operations.helper_id_proof),
    path(f"helpers/<int:pk>/{action('entry', 'exit')}/", operations.helper_gate),
    path("amenities/<int:pk>/availability/", operations.availability),
    path("bookings/", operations.book),
    path(f"bookings/<int:pk>/{action('approve', 'reject', 'cancel')}/", operations.booking_action),
    path("attendance/", operations.attendance),
    path("tasks/<int:pk>/status/", operations.task_status),
    path(f"expenses/<int:pk>/{action('approve', 'reject', 'pay')}/", operations.expense_action),
    path("parking/<int:pk>/allocate/", operations.parking_allocate),
    path("parking/<int:pk>/release/", operations.parking_release),
    path("sos/", operations.sos_raise),
    path(f"sos/<int:pk>/{action('acknowledge', 'resolve')}/", operations.sos_update),

    # community
    path("polls/", community.poll_create),
    path("polls/<int:pk>/", community.poll_update),
    path("polls/<int:pk>/vote/", community.poll_vote),
    path("polls/<int:pk>/close/", community.poll_close),
    path("polls/<int:pk>/turnout/", community.poll_turnout),
    path("events/<int:pk>/register/", community.event_register),
    path("events/<int:pk>/remind/", community.event_remind),
    path("registrations/<int:pk>/attendance/", community.registration_attendance),
    path("listings/<int:pk>/report/", community.listing_report),
    path("listings/<int:pk>/moderate/", community.listing_moderate),
    path("messages/", community.messages),
    path("messages/thread/", community.message_thread),
    path("notifications/", community.notifications),
    path("notifications/read/", community.notifications_read),
    path("devices/", community.device),
    path("files/", community.upload),
    path("files/<int:pk>/", community.download),
]
