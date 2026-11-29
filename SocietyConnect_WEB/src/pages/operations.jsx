// Emergency SOS, domestic help, parking, staff attendance and expenses.
import { useState } from "react";
import { Link } from "react-router-dom";
import { Car, Download, Eye, Pencil, Phone, Plus, QrCode, Siren, Trash2 } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { clock, date, dateTime, label, money, today } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Avatar, Badge, Button, Card, Empty, Modal, PageHeader, Pagination, Pills, StatCard } from "../ui/kit.jsx";
import { FormModal } from "../ui/form.jsx";
import { VEHICLE_TYPES, opts } from "../resources/config.jsx";
import { DataTable, Filters, useListParams } from "./ResourcePage.jsx";
import { PassModal } from "./visitors.jsx";

// ------------------------------------------------------------ SOS
export function SosPage() {
  const { role, user, lookups, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const [category, setCategory] = useState("");
  const [message, setMessage] = useState("");
  const [params, update] = useListParams();
  const state = useFetch(() => api.list("alerts", { ...params, page_size: 10 }), [JSON.stringify(params)], { interval: 10000 });
  const responder = role === "admin" || role === "security";
  const reload = () => { state.reload(); refreshBadges(); };

  async function raise() {
    const chosen = lookups.emergency_categories.find((c) => String(c.id) === String(category));
    if (!chosen) return feedback.error("Choose the type of emergency first.");
    if (!await feedback.confirm({ title: `Send ${chosen.label} alert?`, message: "Security, administrators and the committee are notified immediately.", action: "Send SOS", danger: true })) return undefined;
    if (await feedback.run(() => api.post("/sos/", { category_id: chosen.id, message }), "SOS alert sent. Help is being notified.")) { setMessage(""); reload(); }
    return undefined;
  }
  async function change(alert, action) {
    let notes;
    if (action === "resolve") {
      notes = await feedback.confirm({ title: "Resolve alert", input: "What happened?", optional: true, action: "Resolve" });
      if (!notes) return;
    }
    if (await feedback.run(() => api.post(`/sos/${alert.id}/${action}/`, { notes: notes?.trim() }), `Alert ${action === "resolve" ? "resolved" : "acknowledged"}.`)) reload();
  }

  return (
    <>
      <PageHeader title="Emergency SOS" subtitle="In immediate danger, also call 112." />
      <div className="grid two">
        <Card title="Raise an alert" className="sos-card">
          <div className="sos-categories">
            {lookups.emergency_categories.map((c) => <button type="button" key={c.id} className={String(category) === String(c.id) ? "on" : ""} onClick={() => setCategory(c.id)}>{c.label}</button>)}
          </div>
          <input value={message} onChange={(e) => setMessage(e.target.value)} placeholder="Short message (optional)" maxLength={500} aria-label="Message" />
          <button type="button" className="sos-button" onClick={raise}><Siren size={40} /><span>SOS</span></button>
        </Card>
        <Card title="Emergency contacts" actions={role === "admin" && <Link to="/r/emergency_contacts">Manage</Link>}>
          {lookups.emergency_contacts.length ? <ul className="list boxed">{lookups.emergency_contacts.map((c) => (
            <li key={c.name + c.phone}><div><strong>{c.name}</strong><span>{c.role}</span></div><a className="btn secondary sm" href={`tel:${c.phone}`}><Phone size={14} /> {c.phone}</a></li>
          ))}</ul> : <Empty title="No contacts configured" />}
        </Card>
      </div>
      <Card className="flush" title={role === "resident" ? "My alerts" : "Alert history"}>
        <Filters params={params} update={update} dateLabel="Raised" filters={[{ key: "status", label: "Status", options: opts("active", "acknowledged", "resolved") }, { key: "category_id", label: "Category", lookup: "emergency_categories" }]} />
        <Async state={state}>
          {(data) => data.items.length ? (
            <>
              <DataTable rows={data.items} columns={[
                { key: "category_name", label: "Emergency", render: (a) => <><strong>{a.category_name}</strong><span className="sub">{a.message}</span></> },
                { key: "raised_by_name", label: "Raised by", render: (a) => <>{a.raised_by_name}{a.flat_no ? ` · ${a.flat_no}` : ""}{a.raised_by_phone && responder && <a className="sub" href={`tel:${a.raised_by_phone}`}>{a.raised_by_phone}</a>}</> },
                { key: "created_at", label: "Time", render: (a) => dateTime(a.created_at) },
                { key: "response", label: "Response", render: (a) => a.resolved_at ? <>{a.resolved_by_name}<span className="sub">{a.resolution_notes}</span></> : a.acknowledged_by_name ? `${a.acknowledged_by_name} is responding` : "Waiting" },
                { key: "status", label: "Status", render: (a) => <Badge status={a.status === "active" ? "active_alert" : a.status}>{label(a.status)}</Badge> },
              ]} actions={(a) => a.status === "resolved" ? null : (
                <>
                  {responder && a.status === "active" && <Button size="sm" onClick={() => change(a, "acknowledge")}>Acknowledge</Button>}
                  {(responder || a.raised_by === user.id) && <Button size="sm" variant="success" onClick={() => change(a, "resolve")}>Resolve</Button>}
                </>
              )} />
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
            </>
          ) : <Empty title="No alerts" />}
        </Async>
      </Card>
    </>
  );
}

// ------------------------------------------------------------ domestic help
const HELPER_FIELDS = [
  { name: "full_name", label: "Full name", required: true },
  { name: "helper_type", label: "Type", type: "select", options: opts("maid", "driver", "cook", "nanny", "other"), required: true },
  { name: "phone", label: "Mobile number", type: "tel", required: true },
  { name: "id_proof_type", label: "Identity proof", type: "select", options: [["Aadhaar", "Aadhaar"], ["PAN", "PAN"], ["Voter ID", "Voter ID"], ["Driving licence", "Driving licence"]] },
  { name: "id_proof_number", label: "Identity proof number", help: "Stored encrypted. Only the last 4 characters are shown." },
  { name: "status", label: "Status", type: "select", options: opts("active", "blocked"), default: "active" },
  { name: "photo_file_id", label: "Photo", type: "file", accept: ".jpg,.jpeg,.png,.webp", full: true },
  { name: "address", label: "Address", type: "textarea" },
];

export function HelpersPage() {
  const { role, can, locked, myFlats, refreshLookups } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const state = useFetch(() => api.list("helpers", { ...params, page_size: 12 }), [JSON.stringify(params)]);
  const access = useFetch(() => api.list("helper_flats", { page_size: 500 }), []);
  const [editing, setEditing] = useState(null);
  const [pass, setPass] = useState(null);
  const [granting, setGranting] = useState(null);
  const reload = () => { state.reload(); access.reload(); refreshLookups(); };
  const gate = role === "security" || role === "admin";
  const residentLike = myFlats.length > 0 && role !== "admin";

  const run = async (action, message) => { if (await feedback.run(action, message)) reload(); };
  const setAccess = (helper, flatId, status) => run(() => api.post(`/helpers/${helper.id}/access/`, { flat_id: flatId, status }), status === "approved" ? "Access approved." : status === "revoked" ? "Access revoked." : "Approval requested from the resident.");
  async function reveal(helper) {
    const data = await feedback.run(() => api.post(`/helpers/${helper.id}/id-proof/`));
    if (data) await feedback.confirm({ title: helper.full_name, message: data.id_proof_number ? `${data.id_proof_type || "ID"}: ${data.id_proof_number}. This view was recorded in the audit history.` : "No identity number on record.", action: "Done" });
  }
  async function remove(helper) {
    if (await feedback.confirm({ title: `Remove ${helper.full_name}?`, danger: true, action: "Remove" })) await run(() => api.remove("helpers", helper.id), "Helper removed.");
  }

  return (
    <>
      <PageHeader crumb="Operations" title="Domestic help" subtitle="Helpers, the flats that authorise them and their gate history.">
        <Link className="btn secondary" to="/r/helper_logs">Entry history</Link>
        {can("helpers", "create") && <Button icon={Plus} onClick={() => setEditing({})}>Register helper</Button>}
      </PageHeader>
      <Card className="flush"><Filters params={params} update={update} filters={[{ key: "helper_type", label: "Type", options: opts("maid", "driver", "cook", "nanny", "other") }, { key: "status", label: "Status", options: opts("active", "blocked") }, { key: "is_inside", label: "Now", options: [["true", "Inside"], ["false", "Outside"]] }]} /></Card>
      <Async state={state}>
        {(data) => data.items.length ? (
          <>
            <div className="grid cards">
              {data.items.map((h) => {
                const links = (access.data?.items || []).filter((a) => a.helper_id === h.id);
                const unlinked = residentLike ? myFlats.filter((f) => !links.some((l) => l.flat_id === f.id)) : [];
                return (
                  <Card key={h.id} className="helper">
                    <div className="person">{h.photo_url ? <img className="avatar" src={h.photo_url} alt="" /> : <Avatar name={h.full_name} />}
                      <div className="grow"><h3>{h.full_name}</h3><span className="sub">{label(h.helper_type)} · {h.phone}</span>{h.id_proof_last4 && <span className="sub">{h.id_proof_type || "ID"} ending {h.id_proof_last4}</span>}</div>
                      <Badge status={h.status === "blocked" ? "blocked" : h.is_inside ? "inside" : "neutral"}>{h.status === "blocked" ? "Blocked" : h.is_inside ? "Inside" : "Outside"}</Badge>
                    </div>
                    <ul className="kv">
                      {links.map((l) => (
                        <li key={l.id}><span>Flat {l.flat_no}</span>
                          <span className="row"><Badge status={l.status} />
                            {(role === "admin" || myFlats.some((f) => f.id === l.flat_id)) && l.status !== "approved" && <Button size="sm" variant="success" onClick={() => setAccess(h, l.flat_id, "approved")}>Approve</Button>}
                            {(role === "admin" || myFlats.some((f) => f.id === l.flat_id)) && l.status !== "revoked" && <Button size="sm" variant="outline-danger" onClick={() => setAccess(h, l.flat_id, "revoked")}>Revoke</Button>}
                          </span>
                        </li>
                      ))}
                      {!links.length && <li><span className="muted">No flat linked yet</span></li>}
                    </ul>
                    <div className="row between wrap">
                      <div className="row">
                        <Button size="sm" variant="secondary" icon={QrCode} onClick={() => setPass(h)}>Pass</Button>
                        {gate && <Button size="sm" variant={h.is_inside ? "primary" : "success"} onClick={() => run(() => api.post(`/helpers/${h.id}/${h.is_inside ? "exit" : "entry"}/`), "Recorded.")}>{h.is_inside ? "Record exit" : "Record entry"}</Button>}
                        {gate && <Button size="sm" variant="ghost" onClick={() => setGranting(h)}>{role === "admin" ? "Link flat" : "Request access"}</Button>}
                        {unlinked.map((f) => <Button key={f.id} size="sm" variant="ghost" onClick={() => setAccess(h, f.id, "approved")}>Allow in {f.flat_no}</Button>)}
                      </div>
                      <div className="row">
                        {role === "admin" && <Button variant="ghost" size="sm" icon={Eye} aria-label="View identity number" title="View identity number" onClick={() => reveal(h)} />}
                        {can("helpers", "edit") && h._writable && <Button variant="ghost" size="sm" icon={Pencil} aria-label="Edit" onClick={() => setEditing(h)} />}
                        {can("helpers", "delete") && h._writable && <Button variant="ghost" size="sm" className="danger-text" icon={Trash2} aria-label="Delete" onClick={() => remove(h)} />}
                      </div>
                    </div>
                  </Card>
                );
              })}
            </div>
            <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
          </>
        ) : <Card><Empty title="No domestic helpers registered" /></Card>}
      </Async>
      {editing && <FormModal title={editing.id ? "Edit helper" : "Register domestic helper"} wide record={editing.id ? editing : null} onClose={() => setEditing(null)}
        fields={HELPER_FIELDS.filter((f) => !locked("helpers", f.name))}
        onSubmit={async (data) => { if (editing.id) await api.update("helpers", editing.id, data); else await api.create("helpers", data); setEditing(null); feedback.success("Helper saved."); reload(); }} />}
      {granting && <FormModal title={`Flat access: ${granting.full_name}`} submitLabel={role === "admin" ? "Approve access" : "Send request"} onClose={() => setGranting(null)}
        fields={[{ name: "flat_id", label: "Flat", type: "lookup", lookup: "flats", required: true, full: true }]}
        onSubmit={async (data) => { await api.post(`/helpers/${granting.id}/access/`, { flat_id: data.flat_id, status: role === "admin" ? "approved" : "pending" }); setGranting(null); feedback.success("Done."); reload(); }} />}
      {pass && <PassModal title={pass.full_name} code={pass.pass_code} lines={[label(pass.helper_type), pass.flat_nos ? `Flats ${pass.flat_nos}` : "No approved flat"]} onClose={() => setPass(null)} />}
    </>
  );
}

// ------------------------------------------------------------ parking
const SLOT_FIELDS = [
  { name: "slot_no", label: "Slot number", required: true },
  { name: "slot_type", label: "Slot type", type: "select", options: opts("resident", "visitor"), required: true, default: "resident" },
  { name: "vehicle_type", label: "Vehicle type", type: "select", options: VEHICLE_TYPES, required: true, default: "four_wheeler" },
  { name: "building_id", label: "Building", type: "lookup", lookup: "buildings" },
  { name: "status", label: "Status", type: "select", options: opts("available", "maintenance"), default: "available" },
];

export function ParkingPage() {
  const { role, can, lookups, refreshLookups } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const state = useFetch(() => api.list("parking", { ...params, page_size: 200 }), [JSON.stringify(params)]);
  const [selected, setSelected] = useState(null);
  const [editing, setEditing] = useState(null);
  const staff = role === "admin" || role === "security";
  const reload = () => { setSelected(null); setEditing(null); state.reload(); refreshLookups(); };
  const run = async (action, message) => { if (await feedback.run(action, message)) reload(); };

  function allocateFields(slot) {
    if (slot.slot_type === "visitor") return [{ name: "visitor_id", label: "Visitor inside", type: "lookup", lookup: "inside_visitors", required: true, full: true }];
    return [
      { name: "vehicle_id", label: "Vehicle", type: "lookup", lookup: "vehicles", full: true, filter: (v) => lookups.vehicles.some((x) => x.id === v.id) },
      { name: "flat_id", label: "…or reserve for a flat", type: "lookup", lookup: "flats", full: true },
    ];
  }
  const free = (s) => !s.vehicle_id && !s.visitor_id && !s.flat_id && s.status === "available";

  return (
    <>
      <PageHeader crumb="Operations" title={role === "resident" ? "My parking" : "Parking management"} subtitle="Allocate slots and track available and occupied parking.">
        <Link className="btn secondary" to="/r/violations">Report unauthorised parking</Link>
        <Link className="btn secondary" to="/r/vehicles"><Car size={16} /> Vehicles</Link>
        {can("parking", "create") && <Button icon={Plus} onClick={() => setEditing({})}>Add slot</Button>}
      </PageHeader>
      <Card className="flush"><Filters params={params} update={update} filters={[{ key: "slot_type", label: "Slot", options: opts("resident", "visitor") }, { key: "vehicle_type", label: "Vehicle", options: VEHICLE_TYPES }, { key: "status", label: "Status", options: opts("available", "occupied", "reserved", "maintenance") }]} /></Card>
      <Async state={state}>
        {(data) => {
          const count = (status) => data.items.filter((s) => s.status === status).length;
          return data.items.length ? (
            <>
              <div className="grid stats">
                <StatCard accent="success" label="Available" value={count("available")} />
                <StatCard accent="info" label="Occupied" value={count("occupied")} />
                <StatCard accent="warning" label="Reserved" value={count("reserved")} />
                <StatCard accent="danger" label="Maintenance" value={count("maintenance")} />
              </div>
              <div className="slot-grid">
                {data.items.map((s) => (
                  <button type="button" key={s.id} className={`slot ${s.status}`} onClick={() => setSelected(s)}>
                    <strong>{s.slot_no}</strong>
                    <span>{s.registration_no || s.visitor_name || s.flat_no || label(s.status)}</span>
                    <em>{s.slot_type === "visitor" ? "Visitor" : label(s.vehicle_type)}</em>
                  </button>
                ))}
              </div>
            </>
          ) : <Card><Empty title={role === "resident" ? "No parking slot is allotted to your flat" : "No parking slots"} /></Card>;
        }}
      </Async>
      {selected && (
        <Modal title={`Slot ${selected.slot_no}`} onClose={() => setSelected(null)}>
          <ul className="kv">
            <li><span>Status</span><Badge status={selected.status} /></li>
            <li><span>Type</span><strong>{label(selected.slot_type)} · {label(selected.vehicle_type)}</strong></li>
            {selected.flat_no && <li><span>Flat</span><strong>{selected.flat_no}</strong></li>}
            {selected.registration_no && <li><span>Vehicle</span><strong>{selected.registration_no}</strong></li>}
            {selected.visitor_name && <li><span>Visitor</span><strong>{selected.visitor_name} {selected.visitor_vehicle_no}</strong></li>}
          </ul>
          <div className="modal-actions">
            {can("parking", "delete") && free(selected) && <Button variant="outline-danger" onClick={async () => { if (await feedback.confirm({ title: "Delete slot?", danger: true, action: "Delete" })) run(() => api.remove("parking", selected.id), "Slot deleted."); }}>Delete</Button>}
            {role === "admin" && free(selected) && <Button variant="secondary" onClick={() => { setEditing(selected); setSelected(null); }}>Edit</Button>}
            {role === "admin" && selected.status === "maintenance" && <Button variant="secondary" onClick={() => { setEditing(selected); setSelected(null); }}>Edit</Button>}
            {staff && !free(selected) && selected.status !== "maintenance" && (role === "admin" || selected.slot_type === "visitor") && <Button onClick={() => run(() => api.post(`/parking/${selected.id}/release/`), "Slot released.")}>Release slot</Button>}
            {staff && !selected.vehicle_id && !selected.visitor_id && selected.status !== "maintenance" && (role === "admin" || selected.slot_type === "visitor") && <Button variant="success" onClick={() => { setEditing({ allocate: selected }); setSelected(null); }}>Allocate</Button>}
          </div>
        </Modal>
      )}
      {editing?.allocate && <FormModal title={`Allocate ${editing.allocate.slot_no}`} submitLabel="Allocate" fields={allocateFields(editing.allocate)} onClose={() => setEditing(null)}
        onSubmit={async (data) => { await api.post(`/parking/${editing.allocate.id}/allocate/`, data); feedback.success("Slot allocated."); reload(); }} />}
      {editing && !editing.allocate && <FormModal title={editing.id ? "Edit slot" : "Add parking slot"} fields={SLOT_FIELDS} record={editing.id ? editing : null} onClose={() => setEditing(null)}
        onSubmit={async (data) => { if (editing.id) await api.update("parking", editing.id, data); else await api.create("parking", data); feedback.success("Slot saved."); reload(); }} />}
    </>
  );
}

// ------------------------------------------------------------ attendance
export function AttendancePage() {
  const { role, can } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const day = params.date || today();
  const state = useFetch(() => api.get("/attendance/", { date: day }), [day]);
  const [editing, setEditing] = useState(null);
  const writable = role === "admin" || (role === "security" && day === today());
  const mark = async (row, status) => {
    if (await feedback.run(() => api.post("/attendance/", { staff_id: row.staff_id, attendance_date: day, status }), `${row.full_name}: ${label(status)}.`)) state.reload();
  };
  return (
    <>
      <PageHeader crumb="Operations" title="Staff attendance" subtitle="Daily attendance with check-in and check-out times.">
        <input type="date" value={day} max={today()} onChange={(e) => update({ date: e.target.value })} aria-label="Attendance date" />
        {can("attendance", "view") && role !== "security" && <Link className="btn secondary" to="/reports?report=staff">Staff report</Link>}
      </PageHeader>
      <Card className="flush">
        <Async state={state}>
          {(rows) => rows.length ? (
            <DataTable rows={rows.map((r) => ({ ...r, id: r.staff_id }))} columns={[
              { key: "full_name", label: "Staff", render: (r) => <><strong>{r.full_name}</strong><span className="sub">{label(r.staff_role)} · {r.phone}</span></> },
              { key: "shift", label: "Shift", render: (r) => (r.shift_start ? `${clock(r.shift_start)} – ${clock(r.shift_end)}` : "-") },
              { key: "check_in", label: "In", render: (r) => (r.check_in ? clock(r.check_in) : "-") },
              { key: "check_out", label: "Out", render: (r) => (r.check_out ? clock(r.check_out) : "-") },
              { key: "status", label: "Status", render: (r) => (r.status ? <Badge status={r.status} /> : <Badge tone="neutral">Not marked</Badge>) },
            ]} actions={writable ? (r) => (
              <>
                {["present", "absent", "half_day", "leave"].map((s) => <Button key={s} size="sm" variant={r.status === s ? "primary" : "ghost"} onClick={() => mark(r, s)}>{label(s)}</Button>)}
                <Button size="sm" variant="ghost" icon={Pencil} aria-label="Edit times" onClick={() => setEditing(r)} />
              </>
            ) : null} />
          ) : <Empty title="No active staff" />}
        </Async>
      </Card>
      {editing && <FormModal title={`Times: ${editing.full_name}`} onClose={() => setEditing(null)} fields={[
        { name: "status", label: "Status", type: "select", options: opts("present", "absent", "half_day", "leave"), default: editing.status || "present", required: true, full: true },
        { name: "check_in", label: "Check in", type: "time", default: editing.check_in }, { name: "check_out", label: "Check out", type: "time", default: editing.check_out },
        { name: "notes", label: "Notes", type: "textarea", default: editing.notes }]}
        onSubmit={async (data) => { await api.post("/attendance/", { ...data, staff_id: editing.staff_id, attendance_date: day }); setEditing(null); feedback.success("Attendance saved."); state.reload(); }} />}
    </>
  );
}

// ------------------------------------------------------------ expenses
const EXPENSE_FIELDS = [
  { name: "title", label: "Title", required: true, full: true },
  { name: "category_id", label: "Category", type: "lookup", lookup: "expense_categories", required: true },
  { name: "vendor_id", label: "Vendor", type: "lookup", lookup: "vendors", emptyLabel: "No vendor" },
  { name: "amount", label: "Amount", type: "money", required: true, min: 0.01 },
  { name: "expense_date", label: "Date", type: "date", required: true, default: today() },
  { name: "receipt_file_id", label: "Bill or receipt", type: "file", full: true },
  { name: "description", label: "Details", type: "textarea" },
];

export function ExpensesPage() {
  const { role, can, user, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const state = useFetch(() => api.list("expenses", { ...params, page_size: 15 }), [JSON.stringify(params)]);
  const summary = useFetch(() => api.get("/dashboard/"), []);
  const [editing, setEditing] = useState(null);
  const [paying, setPaying] = useState(null);
  const reload = () => { state.reload(); summary.reload(); refreshBadges(); };

  async function decide(expense, action) {
    const answer = await feedback.confirm(action === "approve" ? { title: "Approve expense", message: `${expense.title} - ${money(expense.amount)}`, action: "Approve" }
      : { title: "Reject expense", input: "Reason", danger: true, action: "Reject" });
    if (answer && await feedback.run(() => api.post(`/expenses/${expense.id}/${action}/`, action === "reject" ? { reason: answer } : {}), `Expense ${action === "approve" ? "approved" : "rejected"}.`)) reload();
  }
  async function remove(expense) {
    if (await feedback.confirm({ title: "Delete expense?", message: expense.title, danger: true, action: "Delete" }) && await feedback.run(() => api.remove("expenses", expense.id), "Expense deleted.")) reload();
  }
  const mayDecide = (e) => e.status === "pending" && ((role === "committee" && e.requires_committee) || (role === "admin" && (!e.requires_committee || user.is_super)));

  return (
    <>
      <PageHeader crumb="Billing and finance" title="Expenses" subtitle="Record, approve and pay society expenses.">
        <Button variant="secondary" icon={Download} onClick={() => feedback.run(() => api.download("/resources/expenses/export/", "expenses.csv", params))}>Export</Button>
        {can("expenses", "create") && <Button icon={Plus} onClick={() => setEditing({})}>Record expense</Button>}
      </PageHeader>
      {summary.data?.month && (
        <div className="grid stats">
          <StatCard label="Income this month" value={money(summary.data.month.income)} tone="success" />
          <StatCard label="Expenditure this month" value={money(summary.data.month.expense)} />
          <StatCard label="Awaiting approval" value={summary.data.pending_expenses} tone="warning" />
          <StatCard to="/reports?report=statement" label="Financial statement" value="View" hint="Monthly and yearly reports" />
        </div>
      )}
      <Card className="flush">
        <div className="card-tabs"><Pills value={params.status || ""} onChange={(status) => update({ status })} options={[["", "All"], ["pending", "Pending"], ["approved", "Approved"], ["paid", "Paid"], ["rejected", "Rejected"]]} /></div>
        <Filters params={params} update={update} dateLabel="Date" filters={[{ key: "category_id", label: "Category", lookup: "expense_categories" }, { key: "vendor_id", label: "Vendor", lookup: "vendors" }]} />
        <Async state={state}>
          {(data) => data.items.length ? (
            <>
              <DataTable rows={data.items} sort={params.sort} onSort={(sort) => update({ sort })} columns={[
                { key: "title", label: "Expense", render: (e) => <><strong>{e.title}</strong><span className="sub">{e.category_name}{e.vendor_name ? ` · ${e.vendor_name}` : ""}</span></> },
                { key: "expense_date", label: "Date", sort: true, render: (e) => date(e.expense_date) },
                { key: "amount", label: "Amount", type: "money", sort: true, render: (e) => <><strong>{money(e.amount)}</strong>{e.requires_committee && <span className="sub">Committee approval</span>}</> },
                { key: "receipt", label: "Receipt", render: (e) => (e.receipt_url ? <a href={e.receipt_url} target="_blank" rel="noreferrer">View</a> : "-") },
                { key: "created_by_name", label: "Raised by" },
                { key: "status", label: "Status", render: (e) => <><Badge status={e.status} />{e.approved_by_name && <span className="sub">{e.approved_by_name}</span>}{e.rejection_reason && <span className="sub">{e.rejection_reason}</span>}{e.paid_at && <span className="sub">{label(e.payment_method)} {date(e.paid_at)}</span>}</> },
              ]} actions={(e) => (
                <>
                  {mayDecide(e) && <><Button size="sm" variant="success" onClick={() => decide(e, "approve")}>Approve</Button><Button size="sm" variant="outline-danger" onClick={() => decide(e, "reject")}>Reject</Button></>}
                  {role === "admin" && e.status === "pending" && !mayDecide(e) && <Button size="sm" variant="outline-danger" onClick={() => decide(e, "reject")}>Reject</Button>}
                  {role === "admin" && e.status === "approved" && <Button size="sm" onClick={() => setPaying(e)}>Mark paid</Button>}
                  {can("expenses", "edit") && ["pending", "rejected"].includes(e.status) && <Button variant="ghost" size="sm" icon={Pencil} aria-label="Edit" onClick={() => setEditing(e)} />}
                  {can("expenses", "delete") && ["pending", "rejected"].includes(e.status) && <Button variant="ghost" size="sm" className="danger-text" icon={Trash2} aria-label="Delete" onClick={() => remove(e)} />}
                </>
              )} />
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
            </>
          ) : <Empty title="No expenses found" />}
        </Async>
      </Card>
      {editing && <FormModal title={editing.id ? "Edit expense" : "Record expense"} wide fields={EXPENSE_FIELDS} record={editing.id ? editing : null} onClose={() => setEditing(null)}
        onSubmit={async (data) => { if (editing.id) await api.update("expenses", editing.id, data); else await api.create("expenses", data); setEditing(null); feedback.success("Expense saved."); reload(); }} />}
      {paying && <FormModal title={`Pay ${paying.title}`} submitLabel="Mark paid" onClose={() => setPaying(null)} fields={[
        { name: "payment_method", label: "Method", type: "select", options: opts("bank_transfer", ["upi", "UPI"], "cheque", "cash"), required: true, default: "bank_transfer" },
        { name: "paid_at", label: "Paid on", type: "date", default: today() }, { name: "payment_ref", label: "Reference", full: true }]}
        onSubmit={async (data) => { await api.post(`/expenses/${paying.id}/pay/`, data); setPaying(null); feedback.success("Payment recorded."); reload(); }} />}
    </>
  );
}
