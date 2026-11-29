# Database design

PostgreSQL database `SocietyConnect`, schema `"SocietyConnectMaster"` (the quotes keep the capital letters;
use them in pgAdmin queries).

## Rules

- The API only calls functions (`SELECT fn_name(...)`). Every function returns `jsonb`.
- Every society record carries `society_id`. `fn_actor` resolves the caller's role and societies from the
  database for each call, and `fn_check_refs` rejects references to another society's rows.
- Business records use soft deletion (`deleted_at`) and `created_at` / `updated_at`.
- Sensitive changes are written to `audit_logs`.

## The requested entities

| # | Entity | Table | # | Entity | Table |
|---|---|---|---|---|---|
| 1 | Users | `users` | 19 | MaintenanceTasks | `maintenance_tasks` |
| 2 | Roles | `roles` | 20 | Expenses | `expenses` |
| 3 | Societies | `societies` | 21 | Vendors | `vendors` |
| 4 | Buildings | `buildings` | 22 | Polls | `polls` |
| 5 | Flats | `flats` | 23 | PollOptions | `poll_options` |
| 6 | Residents | `residents` | 24 | Votes | `votes` |
| 7 | FamilyMembers | `family_members` | 25 | LostFoundItems | `lost_found_items` |
| 8 | MaintenanceBills | `maintenance_bills` | 26 | DomesticHelpers | `domestic_helpers` |
| 9 | Payments | `payments` | 27 | Vehicles | `vehicles` |
| 10 | Complaints | `complaints` | 28 | ParkingSlots | `parking_slots` |
| 11 | ComplaintAttachments | `complaint_attachments` | 29 | Pets | `pets` |
| 12 | Visitors | `visitors` | 30 | Documents | `documents` |
| 13 | VisitorApprovals | `visitor_approvals` | 31 | MarketplaceListings | `marketplace_listings` |
| 14 | VisitorLogs | `visitor_logs` | 32 | Events | `events` |
| 15 | Announcements | `announcements` | 33 | EventRegistrations | `event_registrations` |
| 16 | Amenities | `amenities` | 34 | Notifications | `notifications` |
| 17 | AmenityBookings | `amenity_bookings` | 35 | EmergencyAlerts | `emergency_alerts` |
| 18 | Staff | `staff` | | | |

Supporting tables: `user_societies, refresh_tokens, role_permissions, entity_registry, audit_logs, counters,
files, shifting_requests, billing_heads, flat_charges, bill_cycles, bill_items, payment_allocations,
staff_attendance, complaint_updates, helper_flats, helper_logs, expense_categories, incomes, listing_reports,
messages, utility_issues, parking_violations, device_tokens, emergency_categories, emergency_contacts,
schema_migrations`.

## Main relationships

```
societies ─┬─ buildings ── flats ─┬─ residents ── users
           │                      ├─ maintenance_bills ── payment_allocations ── payments
           │                      ├─ complaints ── complaint_updates / attachments / tasks ── staff
           │                      ├─ visitors ── visitor_approvals / visitor_logs
           │                      └─ vehicles ── parking_slots
           ├─ amenities ── amenity_bookings
           ├─ polls ── poll_options ── votes
           └─ events ── event_registrations
```

## SQL files (`SocietyConnect_DB/migrations`)

| File | Contents |
|---|---|
| `V000` | Migration bookkeeping |
| `V001` | Tables, constraints, indexes, roles |
| `R__005` | `pgcrypto` encryption |
| `R__010`, `R__020` | Helpers, triggers (numbering, notifications, occupancy) |
| `R__030`, `R__040` | Views, resource registry, default permissions |
| `R__050` | Generic list / get / create / update / delete |
| `R__060` … `R__100` | Authentication, billing, operations, community, dashboards, reports, jobs |
| `R__110` | Demo data helpers |
| `R__120` | Row counts and file list used to copy the database to another computer |

- `V###` files run once. To change a table, add `V002__description.sql`; never edit an applied file.
- `R__` files run again (all of them, in order) whenever one changes.
- Default permissions are inserted only when missing, so changes made on the Permissions screen survive. To
  change the default of an existing permission, add an `UPDATE` in a new `V###` file.
- If you change a function's parameters, drop the old signature in the same script.

## Scheduled work

`fn_jobs_run()` is called by the API every five minutes: overdue bills and late fees, pass expiry, scheduled
announcements, listing and booking expiry, event and due-date reminders. Run it by hand with
`python manage.py run_jobs`.
