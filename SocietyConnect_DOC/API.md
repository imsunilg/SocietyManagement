# API reference

Base path `/api/`. JSON in and out. Development address: `http://127.0.0.1:8000/api/`.

## Authentication

1. `POST auth/login/` `{email, password}` returns `{access, user}` and sets the httpOnly cookie `sc_refresh`.
2. Send `Authorization: Bearer <access>` on every request. The access token lasts 15 minutes.
3. `POST auth/refresh/` (JSON content type, cookie) rotates the refresh token and returns a new access token.
4. `X-Society-Id: <id>` selects the active society. It is checked against the user's memberships.

## Errors

`{"detail": "Readable message", "errors": {"field": ["..."]}}`

| Status | Meaning |
|---|---|
| 400 | Invalid input |
| 401 | Not signed in or session expired |
| 403 | Not allowed |
| 404 | Not found, or outside what you may see |
| 409 | Conflicts with the current state (duplicate, already processed, slot taken) |
| 429 | Rate limit reached |

## Generic resources

| Method and path | Action |
|---|---|
| `GET resources/{name}/` | List. Query: `search`, `sort` (`-field` for descending), `page`, `page_size`, `date_from`, `date_to`, plus filter fields (comma separated for several values) |
| `POST resources/{name}/` | Create |
| `GET/PATCH/DELETE resources/{name}/{id}/` | Read, update, delete (soft delete) |
| `GET resources/{name}/export/` | CSV of the filtered list |

List response: `{"total": n, "page": 1, "page_size": 20, "items": [...]}`. Each item has `_writable`.

Names: `societies, buildings, flats, residents, tenant_renewals, family_members, shifting, billing_heads,
flat_charges, bill_cycles, bills, payments, receipts, complaints, staff, attendance, tasks, vendors,
expense_categories, expenses, incomes, visitors, visitor_logs, helpers, helper_flats, helper_logs,
announcements, amenities, bookings, polls, lost_found, listings, listing_reports, events, registrations,
utilities, vehicles, parking, violations, pets, documents, emergency_categories, emergency_contacts, alerts,
audit`.

Writable fields and their validation are defined in `SocietyConnect_API/api/schemas.py`. Records that follow a
workflow (bills, payments, bookings, polls, SOS) are changed only through the actions below.

## Actions

| Area | Endpoint | Body |
|---|---|---|
| Account | `POST auth/register/` | `society_code, flat_no, full_name, email, phone, resident_type, password` |
| | `GET auth/demo/` | sample accounts for the sign-in screen (empty unless demo login is on) |
| | `GET auth/society/?code=` | flats of a society for registration |
| | `GET/PATCH auth/me/` | profile |
| | `POST auth/password/` | `current_password, password` |
| | `POST auth/logout/` | |
| Overview | `GET dashboard/`, `badges/`, `lookups/`, `search/?q=`, `health/` | |
| Users | `GET/POST users/`, `PATCH/DELETE users/{id}/`, `POST users/grant/` | |
| Permissions | `GET/PATCH permissions/` | `role, entity, can_view, can_create, can_edit, can_delete` |
| Reports | `GET reports/{name}/?from=&to=`, `reports/{name}/csv/`, `reports/{name}/pdf/` | names: `statement, income_expense, collection, yearly_collection, defaulters, complaints, visitors, emergency_visitors, staff` |
| Billing | `POST billing/generate/` | `period_month, due_date, building_id?, variable?[{billing_head_id, flat_id?, amount}]` |
| | `GET billing/bills/{id}/`, `POST .../cancel/`, `.../waive/` | |
| | `POST billing/reminders/` | `bill_id?` |
| | `GET billing/ledger/?flat_id=` | |
| Payments | `GET payments/config/` | gateway mode: `razorpay`, `simulated`, `disabled` |
| | `POST payments/order/` | `bill_id?, flat_id?, amount?` |
| | `POST payments/verify/` | Razorpay `razorpay_order_id, razorpay_payment_id, razorpay_signature` |
| | `POST payments/failed/` | `order_id, reason?` |
| | `POST payments/simulate/` | `order_id, outcome` (simulator only) |
| | `POST payments/webhook/` | Razorpay webhook, `X-Razorpay-Signature` |
| | `POST payments/manual/` | `amount, method, flat_id?, bill_id?, reference_no?, proof_file_id?, paid_at?, approve_now?` |
| | `GET payments/summary/`, `POST payments/{id}/approve/`, `.../reject/` `{reason}` | |
| | `GET payments/{id}/receipt/`, `.../receipt/pdf/` | |
| Complaints | `GET complaints/{id}/`, `POST .../attachments/` `{file_id}` | |
| | `POST complaints/{id}/{review,assign,start,resolve,reject,reopen,comment,rate}/` | `comment, staff_id, rating, is_internal` |
| Visitors | `POST visitors/{id}/decision/` | `decision, note` |
| | `POST visitors/{id}/{entry,exit}/`, `POST visitors/verify/` `{code, visitor_id?}` | |
| | `GET visitors/stats/`, `GET directory/?search=` | |
| Domestic help | `POST helpers/{id}/access/` `{flat_id, status}`, `.../{entry,exit}/`, `.../id-proof/` | |
| Amenities | `GET amenities/{id}/availability/?date=`, `POST bookings/`, `POST bookings/{id}/{approve,reject,cancel}/` | |
| Staff | `GET/POST attendance/`, `POST tasks/{id}/status/` | |
| Expenses | `POST expenses/{id}/{approve,reject,pay}/` | |
| Parking | `POST parking/{id}/allocate/` `{vehicle_id|visitor_id|flat_id}`, `.../release/` | |
| SOS | `POST sos/` `{category_id, message}`, `POST sos/{id}/{acknowledge,resolve}/` | |
| Polls | `POST polls/`, `PUT polls/{id}/`, `POST polls/{id}/vote/`, `.../close/`, `GET .../turnout/` | |
| Events | `POST events/{id}/register/` `{attendees}` (0 cancels), `.../remind/`, `POST registrations/{id}/attendance/` | |
| Marketplace | `POST listings/{id}/report/`, `.../moderate/` | |
| Messages | `GET/POST messages/`, `GET messages/thread/?type=&id=&other=` | |
| Notifications | `GET notifications/`, `POST notifications/read/`, `POST devices/` | |
| Files | `POST files/` (multipart `file`), `GET files/{id}/?t=` (signed link, 6 hours) | jpg, png, webp, pdf, docx, xlsx, txt |
