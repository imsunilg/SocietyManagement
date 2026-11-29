// UI description of every resource handled by the generic list page.
import { date, dateTime, clock, money, label, today } from "../lib/format.js";
import { Badge } from "../ui/kit.jsx";

export const opts = (...values) => values.map((v) => (Array.isArray(v) ? v : [v, label(v)]));

export const PRIORITIES = opts("low", "medium", "high", "urgent");
export const VEHICLE_TYPES = opts("two_wheeler", "four_wheeler", "bicycle", "other");
export const COMPLAINT_CATEGORIES = opts("plumbing", "electrical", "housekeeping", ["lift", "Lift maintenance"], "security",
  "water_supply", "parking", ["noise", "Noise complaint"], "pets", "other");
export const VISITOR_TYPES = opts("guest", "delivery", "service", "cab", "domestic_help", "other");
const STAFF_ROLES = opts("electrician", "plumber", "cleaner", "technician", "security", "gardener", "manager", "other");
const ACTIVE = opts("active", "inactive");
const OCCUPANCY = opts(["owner_occupied", "Owner occupied"], "rented", "vacant");
const YES_NO = [["true", "Yes"], ["false", "No"]];

// column / field helpers
const col = (key, text, type, extra) => ({ key, label: text, type, ...extra });
const field = (name, text, type = "text", extra) => ({ name, label: text, type, ...extra });
const req = (name, text, type, extra) => field(name, text, type, { required: true, ...extra });
const select = (name, text, options, extra) => field(name, text, "select", { options, ...extra });
const pick = (name, text, lookup, extra) => field(name, text, "lookup", { lookup, ...extra });
const filterLookup = (key, text, lookup) => ({ key, label: text, lookup });
const filterSelect = (key, text, options) => ({ key, label: text, options });

/** Flat selector: staff choose any flat, residents only see their own. */
const flatField = (extra) => pick("flat_id", "Flat", "flats", { required: true, ...extra });
const mine = (text) => (row) => <><strong>{row.title ?? row.name ?? row.full_name}</strong><span className="sub">{row[text]}</span></>;
const two = (main, sub) => (row) => <><strong>{row[main] || "-"}</strong>{row[sub] ? <span className="sub">{row[sub]}</span> : null}</>;
const badge = (key) => (row) => <Badge status={row[key]} />;

export const RESOURCES = {
  societies: {
    title: "Societies", subtitle: "Residential societies you manage.", crumb: "Residents and flats", singular: "society",
    columns: [col("name", "Society", null, { render: two("name", "city"), sort: true }), col("code", "Code"), col("building_count", "Buildings", "number"),
      col("flat_count", "Flats", "number"), col("resident_count", "Residents", "number"), col("is_active", "Active", "bool")],
    fields: [req("name", "Society name"), req("code", "Society code", "text", { help: "Residents use this code to register." }),
      field("registration_no", "Registration number"), field("city", "City"), field("state", "State"), field("pincode", "PIN code"),
      field("contact_email", "Office email", "email"), field("contact_phone", "Office phone", "tel"), field("address", "Address", "textarea"),
      select("late_fee_type", "Late fee type", opts("none", ["flat", "Fixed amount"], ["percent", "Percent of bill"]), { default: "flat" }),
      field("late_fee_value", "Late fee value", "money", { default: 100 }), field("grace_days", "Grace days after due date", "number", { default: 5, min: 0, max: 90 }),
      field("approval_threshold", "Committee approval needed above", "money", { default: 10000 }),
      field("is_active", "Active", "checkbox", { default: true })],
    deleteWarning: "All data of this society will be hidden.",
  },
  buildings: {
    title: "Buildings and wings", crumb: "Residents and flats", singular: "building",
    columns: [col("name", "Name", null, { sort: true }), col("wing", "Wing"), col("floors", "Floors", "number", { sort: true }), col("flat_count", "Flats", "number"), col("occupied_count", "Occupied", "number")],
    fields: [req("name", "Name"), field("wing", "Wing code"), field("floors", "Floors", "number", { default: 1, min: 0, max: 200 }), field("description", "Description", "textarea")],
  },
  flats: {
    title: "Flats", subtitle: "Ownership, occupancy and dues of every flat.", crumb: "Residents and flats", singular: "flat", exportable: true,
    columns: [col("flat_no", "Flat", null, { sort: true, render: two("flat_no", "building_name") }), col("flat_type", "Type"), col("area_sqft", "Area (sq ft)", "number", { sort: true }),
      col("owner_name", "Owner", null, { render: two("owner_name", "owner_phone") }), col("tenant_name", "Tenant"),
      col("occupancy_status", "Occupancy", "status"), col("outstanding", "Outstanding", "money", { sort: true })],
    filters: [filterLookup("building_id", "Building", "buildings"), filterSelect("occupancy_status", "Occupancy", OCCUPANCY)],
    fields: [pick("building_id", "Building", "buildings", { required: true }), req("flat_no", "Flat number"), field("floor", "Floor", "number", { default: 1 }),
      select("flat_type", "Type", opts(["1RK", "1RK"], ["1BHK", "1BHK"], ["2BHK", "2BHK"], ["3BHK", "3BHK"], ["4BHK", "4BHK"], ["Shop", "Shop"]), { default: "2BHK" }),
      field("area_sqft", "Area (sq ft)", "number", { min: 0, step: "0.01" }),
      field("maintenance_amount", "Maintenance override", "money", { help: "Leave empty to use the billing head amount." }),
      field("notes", "Notes", "textarea")],
    links: (row) => [{ label: "Ledger", to: `/ledger?flat=${row.id}` }],
  },
  residents: {
    title: "Owners and tenants", subtitle: "Ownership, tenancy and contact details. To transfer a flat, mark the old resident as moved out and add the new one.",
    crumb: "Residents and flats", singular: "resident", exportable: true, dateFilter: "Moved in",
    columns: [col("full_name", "Resident", null, { sort: true, render: two("full_name", "email") }), col("flat_no", "Flat", null, { sort: true }), col("resident_type", "Type", "status"),
      col("phone", "Phone"), col("move_in_date", "Moved in", "date", { sort: true }), col("agreement_end_date", "Agreement ends", "date"), col("status", "Status", "status")],
    filters: [filterLookup("building_id", "Building", "buildings"), filterSelect("resident_type", "Type", opts("owner", "tenant")), filterSelect("status", "Status", opts("active", "pending", "moved_out"))],
    fields: [flatField(), req("full_name", "Full name"), select("resident_type", "Type", opts("owner", "tenant"), { required: true, default: "owner" }),
      field("phone", "Phone", "tel"), field("email", "Email", "email"), field("move_in_date", "Move-in date", "date"),
      field("agreement_end_date", "Agreement end date", "date", { show: (v) => v.resident_type === "tenant" }),
      select("status", "Status", opts("active", "moved_out"), { default: "active" }), field("move_out_date", "Move-out date", "date", { show: (v) => v.status === "moved_out" }),
      field("is_primary", "Primary contact", "checkbox")],
    createLogin: true,
  },
  tenant_renewals: {
    title: "Tenant renewals", subtitle: "Agreements ending within 90 days.", crumb: "Residents and flats", singular: "agreement",
    columns: [col("full_name", "Tenant", null, { render: two("full_name", "phone") }), col("flat_no", "Flat"), col("agreement_end_date", "Ends on", "date", { sort: true }),
      col("days_left", "Days left", null, { render: (r) => <Badge tone={r.days_left <= 30 ? "danger" : "warning"}>{r.days_left < 0 ? `Expired ${-r.days_left} d ago` : `${r.days_left} days`}</Badge> })],
    filters: [filterLookup("building_id", "Building", "buildings")],
    fields: [req("agreement_end_date", "New agreement end date", "date")], editLabel: "Renew",
  },
  family_members: {
    title: "Family members", crumb: "Residents and flats", singular: "family member",
    columns: [col("full_name", "Name", null, { sort: true }), col("relation", "Relation"), col("age", "Age", "number", { sort: true }), col("flat_no", "Flat"), col("phone", "Phone")],
    filters: [filterLookup("flat_id", "Flat", "flats")],
    fields: [flatField(), req("full_name", "Full name"), req("relation", "Relation"), field("age", "Age", "number", { min: 0, max: 130 }), field("phone", "Phone", "tel")],
  },
  shifting: {
    title: "Move in and move out", subtitle: "Shifting requests and gate records.", crumb: "Residents and flats", singular: "request", createLabel: "New request", dateFilter: "Move date",
    columns: [col("contact_name", "Contact", null, { render: two("contact_name", "contact_phone") }), col("flat_no", "Flat"), col("move_type", "Type", "label"),
      col("move_date", "Date", "date", { sort: true }), col("vehicle_no", "Vehicle"), col("status", "Status", "status")],
    filters: [filterSelect("move_type", "Type", opts("move_in", "move_out")), filterSelect("status", "Status", opts("requested", "approved", "completed", "rejected"))],
    fields: [flatField(), select("move_type", "Type", opts("move_in", "move_out"), { required: true }), req("move_date", "Date", "date"), req("contact_name", "Contact person"),
      field("contact_phone", "Phone", "tel"), field("vehicle_no", "Vehicle number"),
      select("status", "Status", opts("requested", "approved", "completed", "rejected"), { default: "requested" }), field("notes", "Notes", "textarea")],
  },
  billing_heads: {
    title: "Billing heads", subtitle: "Charges added to every monthly bill. Variable charges can be entered while generating bills.", crumb: "Billing and finance", singular: "billing head",
    columns: [col("name", "Head", null, { sort: true }), col("charge_type", "Charge type", "label"), col("amount", "Default amount / rate", "money", { sort: true }), col("is_active", "Active", "bool")],
    fields: [req("name", "Name"), select("charge_type", "Charge type", opts(["fixed", "Fixed per flat"], ["per_sqft", "Per square foot"], ["variable", "Variable"]), { required: true, default: "fixed" }),
      field("amount", "Amount (or rate per sq ft)", "money", { default: 0 }), field("is_active", "Include in new bills", "checkbox", { default: true })],
  },
  flat_charges: {
    title: "Flat specific charges", subtitle: "Overrides the billing head amount for one flat.", crumb: "Billing and finance", singular: "charge",
    columns: [col("flat_no", "Flat", null, { sort: true }), col("head_name", "Billing head"), col("amount", "Amount", "money", { sort: true })],
    filters: [filterLookup("flat_id", "Flat", "flats"), filterLookup("billing_head_id", "Billing head", "billing_heads")],
    fields: [flatField(), pick("billing_head_id", "Billing head", "billing_heads", { required: true }), req("amount", "Amount", "money")],
  },
  bill_cycles: {
    title: "Bill cycles", subtitle: "Monthly billing runs and their collection.", crumb: "Billing and finance", singular: "cycle", generate: true,
    columns: [col("period_month", "Month", "month", { sort: true }), col("due_date", "Due date", "date"), col("bills_count", "Bills", "number"),
      col("total_amount", "Billed", "money"), col("collected", "Collected", "money"), col("outstanding", "Outstanding", "money")],
    links: (row) => [{ label: "View bills", to: `/bills?cycle_id=${row.id}` }],
  },
  staff: {
    title: "Staff", subtitle: "Society employees, shifts and workload.", crumb: "Operations", singular: "staff member", exportable: true,
    columns: [col("full_name", "Name", null, { sort: true, render: two("full_name", "phone") }), col("staff_role", "Role", "label", { sort: true }),
      col("shift_start", "Shift", null, { render: (r) => (r.shift_start ? `${clock(r.shift_start)} – ${clock(r.shift_end)}` : "-") }), col("work_days", "Work days"),
      col("salary", "Salary", "money"), col("open_tasks", "Open tasks", "number"), col("done_tasks", "Done", "number"), col("today_status", "Today", "status"), col("status", "Status", "status")],
    filters: [filterSelect("staff_role", "Role", STAFF_ROLES), filterSelect("status", "Status", ACTIVE)],
    fields: [req("full_name", "Full name"), select("staff_role", "Role", STAFF_ROLES, { required: true }), req("phone", "Phone", "tel"), field("email", "Email", "email"),
      field("shift_start", "Shift starts", "time"), field("shift_end", "Shift ends", "time"), field("work_days", "Work days", "text", { default: "Mon-Sat" }),
      field("salary", "Monthly salary", "money"), field("join_date", "Joining date", "date"), select("status", "Status", ACTIVE, { default: "active" })],
  },
  tasks: {
    title: "Maintenance tasks", subtitle: "Work assigned to staff, including complaint jobs.", crumb: "Operations", singular: "task", exportable: true, dateFilter: "Due",
    columns: [col("title", "Task", null, { render: two("title", "ticket_no") }), col("staff_name", "Assigned to", null, { render: two("staff_name", "staff_role") }), col("priority", "Priority", "status", { sort: true }),
      col("due_date", "Due", "date", { sort: true }), col("status", "Status", "status")],
    filters: [filterLookup("staff_id", "Staff", "staff"), filterSelect("status", "Status", opts("pending", "in_progress", "completed", "cancelled")), filterSelect("priority", "Priority", PRIORITIES)],
    fields: [pick("staff_id", "Assign to", "staff", { required: true }), req("title", "Title"), pick("complaint_id", "Related complaint", "complaints"),
      select("priority", "Priority", PRIORITIES, { default: "medium" }), field("scheduled_date", "Scheduled on", "date", { default: today() }), field("due_date", "Due date", "date"),
      select("status", "Status", opts("pending", "in_progress", "completed", "cancelled"), { default: "pending" }), field("description", "Description", "textarea")],
  },
  vendors: {
    title: "Vendors", subtitle: "Service providers, contracts and payments.", crumb: "Billing and finance", singular: "vendor", exportable: true,
    columns: [col("name", "Vendor", null, { sort: true, render: two("name", "service_type") }), col("contact_person", "Contact", null, { render: two("contact_person", "phone") }),
      col("contract_end_date", "Contract ends", "date", { sort: true }), col("total_paid", "Paid", "money"), col("amount_due", "Due", "money"), col("status", "Status", "status")],
    filters: [filterSelect("status", "Status", ACTIVE)],
    fields: [req("name", "Vendor name"), req("service_type", "Service"), field("contact_person", "Contact person"), field("phone", "Phone", "tel"), field("email", "Email", "email"),
      field("gstin", "GSTIN"), field("contract_end_date", "Contract end date", "date"), select("status", "Status", ACTIVE, { default: "active" })],
  },
  expense_categories: {
    title: "Expense categories", crumb: "Billing and finance", singular: "category",
    columns: [col("name", "Category", null, { sort: true }), col("total_spent", "Total spent", "money", { sort: true })],
    fields: [req("name", "Category name")],
  },
  incomes: {
    title: "Society income", subtitle: "Income other than maintenance collections.", crumb: "Billing and finance", singular: "income entry", createLabel: "Record income", exportable: true, dateFilter: "Received",
    columns: [col("income_date", "Date", "date", { sort: true }), col("source", "Source", null, { render: two("source", "reference") }), col("category", "Category", "label"),
      col("amount", "Amount", "money", { sort: true }), col("created_by_name", "Recorded by")],
    filters: [filterSelect("category", "Category", opts("rental", "interest", "amenity", "penalty", "donation", "advertisement", "other"))],
    fields: [req("source", "Source"), select("category", "Category", opts("rental", "interest", "amenity", "penalty", "donation", "advertisement", "other"), { required: true }),
      req("amount", "Amount", "money", { min: 0.01 }), req("income_date", "Date", "date", { default: today() }), field("reference", "Reference"), field("description", "Notes", "textarea")],
  },
  visitor_logs: {
    title: "Gate activity log", crumb: "Operations", singular: "entry", exportable: true, dateFilter: "Date",
    columns: [col("logged_at", "Time", "datetime", { sort: true }), col("visitor_name", "Visitor", null, { render: two("visitor_name", "visitor_type") }), col("flat_no", "Flat"), col("action", "Action", "status"), col("by_name", "Recorded by")],
    filters: [filterLookup("flat_id", "Flat", "flats"), filterSelect("action", "Action", opts("registered", "pre_approved", "approved", "rejected", "entry", "exit"))],
  },
  helper_logs: {
    title: "Domestic help history", crumb: "Operations", singular: "entry", exportable: true, dateFilter: "Date",
    columns: [col("helper_name", "Helper", null, { render: two("helper_name", "helper_type") }), col("entry_at", "In", "datetime", { sort: true }), col("exit_at", "Out", "datetime"), col("recorded_by_name", "Recorded by")],
  },
  vehicles: {
    title: "Vehicles", subtitle: "Registered resident vehicles.", crumb: "Residents and flats", singular: "vehicle", createLabel: "Register vehicle", exportable: true,
    columns: [col("registration_no", "Registration", null, { sort: true }), col("vehicle_type", "Type", "label"), col("make_model", "Make and model", null, { render: two("make_model", "color") }),
      col("flat_no", "Flat", null, { sort: true }), col("owner_name", "Resident"), col("slot_no", "Parking slot")],
    filters: [filterSelect("vehicle_type", "Type", VEHICLE_TYPES), filterLookup("flat_id", "Flat", "flats")],
    fields: [flatField(), req("registration_no", "Registration number", "text", { placeholder: "MH12 AB 1234" }), select("vehicle_type", "Type", VEHICLE_TYPES, { required: true }), field("make_model", "Make and model"), field("color", "Colour")],
  },
  violations: {
    title: "Unauthorised parking", crumb: "Operations", singular: "report", createLabel: "Report vehicle",
    columns: [col("vehicle_no", "Vehicle", null, { render: two("vehicle_no", "location") }), col("description", "Details"), col("photo_url", "Photo", "image"), col("reporter_name", "Reported by"),
      col("created_at", "Reported", "datetime", { sort: true }), col("status", "Status", "status"), col("resolution", "Resolution")],
    filters: [filterSelect("status", "Status", opts("open", "resolved", "dismissed"))],
    fields: [req("vehicle_no", "Vehicle number"), req("location", "Location"), field("description", "Details", "textarea"), field("photo_file_id", "Photo", "file", { accept: ".jpg,.jpeg,.png,.webp" }),
      select("status", "Status", opts("open", "resolved", "dismissed"), { default: "open" }), field("resolution", "Action taken", "textarea")],
  },
  pets: {
    title: "Pets", subtitle: "Registered pets. Society pet guidelines are under Documents.", crumb: "Residents and flats", singular: "pet", createLabel: "Register pet",
    columns: [col("photo_url", "", "image"), col("name", "Name", null, { sort: true, render: two("name", "breed") }), col("pet_type", "Type"), col("flat_no", "Flat"), col("owner_name", "Resident"),
      col("vaccinated", "Vaccinated", "bool"), col("vaccination_due", "Next vaccination", "date")],
    filters: [filterSelect("vaccinated", "Vaccinated", YES_NO)],
    fields: [flatField(), req("name", "Pet name"), req("pet_type", "Type", "text", { placeholder: "Dog, Cat, Bird…" }), field("breed", "Breed"), field("vaccinated", "Vaccinated", "checkbox"),
      field("vaccination_due", "Next vaccination date", "date"), field("photo_file_id", "Photo", "file", { accept: ".jpg,.jpeg,.png,.webp" }), field("notes", "Notes", "textarea")],
    links: () => [],
    footer: [{ label: "Pet guidelines", to: "/documents?category=pet_guidelines" }, { label: "Raise a pet complaint", to: "/complaints?new=pets" }],
  },
  utilities: {
    title: "Water and electricity", subtitle: "Supply schedules, planned shutdowns and reported interruptions.", crumb: "Operations", singular: "update", createLabel: "New update", dateFilter: "Starts",
    columns: [col("title", "Update", null, { render: mine("description") }), col("utility", "Utility", "label"), col("issue_type", "Type", "label"), col("building_name", "Building", null, { render: (r) => r.building_name || "All" }),
      col("starts_at", "From", "datetime", { sort: true }), col("ends_at", "To", "datetime"), col("status", "Status", "status")],
    filters: [filterSelect("utility", "Utility", opts("water", "electricity", "gas", "other")), filterSelect("issue_type", "Type", opts("outage", "schedule", "shutdown")), filterSelect("status", "Status", opts("reported", "acknowledged", "resolved")), filterLookup("building_id", "Building", "buildings")],
    fields: [select("utility", "Utility", opts("water", "electricity", "gas", "other"), { required: true }), select("issue_type", "Type", opts("outage", "schedule", "shutdown"), { required: true, default: "outage" }),
      req("title", "Title"), pick("building_id", "Building", "buildings", { emptyLabel: "All buildings" }), field("starts_at", "From", "datetime"), field("ends_at", "To", "datetime"),
      select("status", "Status", opts("reported", "acknowledged", "resolved"), { default: "reported" }), field("description", "Details", "textarea")],
  },
  emergency_categories: {
    title: "Emergency categories", crumb: "Administration", singular: "category",
    columns: [col("name", "Category", null, { sort: true }), col("description", "Description"), col("is_active", "Active", "bool")],
    fields: [req("name", "Name"), field("description", "Description", "textarea"), field("is_active", "Active", "checkbox", { default: true })],
  },
  emergency_contacts: {
    title: "Emergency contacts", crumb: "Administration", singular: "contact",
    columns: [col("name", "Name"), col("contact_role", "Role"), col("phone", "Phone", "phone"), col("sort_order", "Order", "number", { sort: true })],
    fields: [req("name", "Name"), req("contact_role", "Role"), req("phone", "Phone", "tel"), field("sort_order", "Display order", "number", { default: 10 })],
  },
  audit: {
    title: "Audit history", subtitle: "Sign-ins and sensitive changes.", crumb: "Administration", singular: "entry", exportable: true, dateFilter: "Date",
    columns: [col("created_at", "Time", "datetime", { sort: true }), col("user_name", "User", null, { render: two("user_name", "role_code") }), col("action", "Action", "label"), col("entity", "Record", "label"),
      col("entity_id", "ID", "number"), col("details", "Details", null, { render: (r) => <code className="details">{r.details ? JSON.stringify(r.details).slice(0, 160) : "-"}</code> }), col("ip", "IP")],
    filters: [filterSelect("action", "Action", opts("create", "update", "delete", "login", "login_failed", "approve", "reject", "generate", "pay")),
      filterSelect("entity", "Record", opts("users", "payments", "bills", "bill_cycles", "complaints", "expenses", "residents", "flats", "visitors", "role_permissions"))],
  },
  listing_reports: {
    title: "Reported listings", crumb: "Community", singular: "report",
    columns: [col("listing_title", "Listing"), col("reason", "Reason"), col("reporter_name", "Reported by"), col("listing_status", "Listing", "status"), col("created_at", "Date", "datetime", { sort: true })],
    links: () => [{ label: "Open marketplace", to: "/marketplace" }],
  },
};

export function renderCell(column, row) {
  if (column.render) return column.render(row);
  const value = row[column.key];
  switch (column.type) {
    case "money": return money(value);
    case "date": return date(value);
    case "month": return value ? new Date(`${value}T00:00:00`).toLocaleDateString("en-IN", { month: "long", year: "numeric" }) : "-";
    case "datetime": return value ? dateTime(value) : "-";
    case "status": return value ? badge(column.key)(row) : "-";
    case "label": return label(value);
    case "bool": return <Badge tone={value ? "success" : "neutral"}>{value ? "Yes" : "No"}</Badge>;
    case "phone": return value ? <a href={`tel:${value}`}>{value}</a> : "-";
    case "image": return value ? <a href={value} target="_blank" rel="noreferrer"><img className="thumb" src={value} alt="Attachment" /></a> : <span className="thumb blank" />;
    default: return value === null || value === undefined || value === "" ? "-" : value;
  }
}
