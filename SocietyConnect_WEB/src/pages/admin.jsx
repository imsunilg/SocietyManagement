// Users and roles, permission matrix, reports and society settings.
import { useState } from "react";
import { Download, KeyRound, Pencil, Plus, Printer, Trash2 } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { date, dateTime, label, money, today } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Badge, Button, Card, Empty, Modal, PageHeader, Pagination, Pills } from "../ui/kit.jsx";
import { Form, FormModal } from "../ui/form.jsx";
import { Bars } from "../ui/charts.jsx";
import { RESOURCES, opts } from "../resources/config.jsx";
import { DataTable, Filters, useListParams } from "./ResourcePage.jsx";

const ROLES = [["resident", "Resident"], ["committee", "Committee member"], ["security", "Security guard"], ["admin", "Administrator"]];

function TemporaryPassword({ info, onClose }) {
  return (
    <Modal title="Account created" onClose={onClose}>
      <p>Share this temporary password securely with <strong>{info.email}</strong>. It is shown only once.</p>
      <p className="otp"><strong>{info.password}</strong></p>
      <p className="muted small">They can change it under Profile after signing in.</p>
      <div className="modal-actions"><Button onClick={onClose}>Done</Button></div>
    </Modal>
  );
}

/** Creates a sign-in for an existing resident record. */
export function LoginModal({ resident, onClose, onDone }) {
  const [created, setCreated] = useState(null);
  if (created) return <TemporaryPassword info={created} onClose={onDone} />;
  return (
    <FormModal title={`Create login for ${resident.full_name}`} submitLabel="Create login" onClose={onClose}
      fields={[{ name: "email", label: "Email", type: "email", required: true, default: resident.email, full: true },
        { name: "role_code", label: "Role", type: "select", options: ROLES.slice(0, 2), required: true, default: "resident" },
        { name: "password", label: "Password", type: "password", help: "Leave empty to generate a temporary one.", autoComplete: "new-password" }]}
      onSubmit={async (data) => {
        const result = await api.post("/users/", { ...data, full_name: resident.full_name, phone: resident.phone || "", resident_id: resident.id });
        if (result.temporary_password) setCreated({ email: data.email, password: result.temporary_password });
        else onDone();
      }} />
  );
}

export function UsersPage() {
  const { user, societyId, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const state = useFetch(() => api.get("/users/", { ...params, page_size: 15 }), [JSON.stringify(params)]);
  const [creating, setCreating] = useState(false);
  const [editing, setEditing] = useState(null);
  const [created, setCreated] = useState(null);
  const [granting, setGranting] = useState(false);
  const reload = () => { state.reload(); refreshBadges(); };

  async function setStatus(row, status) {
    if (status === "disabled" && !await feedback.confirm({ title: `Disable ${row.full_name}?`, message: "They are signed out and cannot sign in.", danger: true, action: "Disable" })) return;
    if (await feedback.run(() => api.patch(`/users/${row.id}/`, { status }), status === "active" ? "Account activated." : "Account disabled.")) reload();
  }
  async function remove(row) {
    const pending = row.status === "pending";
    if (await feedback.confirm({ title: pending ? `Reject registration of ${row.full_name}?` : `Delete ${row.full_name}?`, danger: true, action: pending ? "Reject" : "Delete" })
      && await feedback.run(() => api.delete(`/users/${row.id}/`), pending ? "Registration rejected." : "User deleted.")) reload();
  }

  return (
    <>
      <PageHeader crumb="Administration" title="Users and roles" subtitle="Approve registrations and manage who can sign in.">
        {user.is_super && <Button variant="secondary" onClick={() => setGranting(true)}>Grant society access</Button>}
        <Button icon={Plus} onClick={() => setCreating(true)}>Add user</Button>
      </PageHeader>
      <Card className="flush">
        <Filters params={params} update={update} filters={[{ key: "role", label: "Role", options: ROLES }, { key: "status", label: "Status", options: opts("active", "pending", "disabled") }]} />
        <Async state={state}>
          {(data) => data.items.length ? (
            <>
              <DataTable rows={data.items} columns={[
                { key: "full_name", label: "User", render: (u) => <><strong>{u.full_name}</strong><span className="sub">{u.email}</span></> },
                { key: "phone", label: "Phone", render: (u) => u.phone || "-" },
                { key: "role_code", label: "Role", render: (u) => <Badge tone="info">{u.is_super ? "Super admin" : ROLES.find(([k]) => k === u.role_code)?.[1]}</Badge> },
                { key: "flat_nos", label: "Flats", render: (u) => u.flat_nos || "-" },
                { key: "last_login_at", label: "Last sign-in", render: (u) => (u.last_login_at ? dateTime(u.last_login_at) : "Never") },
                { key: "status", label: "Status", render: (u) => <Badge status={u.status} /> },
              ]} actions={(u) => (
                <>
                  {u.status === "pending" && <><Button size="sm" variant="success" onClick={() => setStatus(u, "active")}>Approve</Button><Button size="sm" variant="outline-danger" onClick={() => remove(u)}>Reject</Button></>}
                  {u.status === "active" && u.id !== user.id && <Button size="sm" variant="ghost" onClick={() => setStatus(u, "disabled")}>Disable</Button>}
                  {u.status === "disabled" && <Button size="sm" variant="ghost" onClick={() => setStatus(u, "active")}>Enable</Button>}
                  <Button size="sm" variant="ghost" icon={Pencil} aria-label="Edit" onClick={() => setEditing(u)} />
                  {u.id !== user.id && u.status !== "pending" && <Button size="sm" variant="ghost" className="danger-text" icon={Trash2} aria-label="Delete" onClick={() => remove(u)} />}
                </>
              )} />
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
            </>
          ) : <Empty title="No users found" />}
        </Async>
      </Card>
      {creating && <FormModal key={societyId} title="Add user" wide submitLabel="Create account" onClose={() => setCreating(false)} fields={[
        { name: "full_name", label: "Full name", required: true }, { name: "email", label: "Email", type: "email", required: true }, { name: "phone", label: "Phone", type: "tel" },
        { name: "role_code", label: "Role", type: "select", options: ROLES, required: true, default: "resident" },
        { name: "flat_id", label: "Flat", type: "lookup", lookup: "flats", show: (v) => ["resident", "committee"].includes(v.role_code) },
        { name: "resident_type", label: "Resident type", type: "select", options: opts("owner", "tenant"), default: "owner", show: (v) => ["resident", "committee"].includes(v.role_code) },
        { name: "password", label: "Password", type: "password", help: "Leave empty to generate a temporary one.", autoComplete: "new-password", full: true }]}
        onSubmit={async (data) => {
          const result = await api.post("/users/", data);
          setCreating(false); reload();
          if (result.temporary_password) setCreated({ email: data.email, password: result.temporary_password });
          else feedback.success("Account created.");
        }} />}
      {editing && <FormModal title={`Edit ${editing.full_name}`} record={editing} onClose={() => setEditing(null)} fields={[
        { name: "full_name", label: "Full name", required: true }, { name: "phone", label: "Phone", type: "tel" },
        ...(editing.id === user.id ? [] : [{ name: "role_code", label: "Role", type: "select", options: ROLES, required: true }]),
        { name: "password", label: "Set a new password", type: "password", help: "Leave empty to keep the current one.", autoComplete: "new-password" }]}
        onSubmit={async (data) => { await api.patch(`/users/${editing.id}/`, data); setEditing(null); feedback.success("User updated."); reload(); }} />}
      {granting && <FormModal title="Grant access to this society" submitLabel="Grant access" onClose={() => setGranting(false)}
        fields={[{ name: "email", label: "Existing user's email", type: "email", required: true, full: true }]}
        onSubmit={async (data) => { await api.post("/users/grant/", data); setGranting(false); feedback.success("Access granted."); reload(); }} />}
      {created && <TemporaryPassword info={created} onClose={() => setCreated(null)} />}
    </>
  );
}

export function PermissionsPage() {
  const { user, reloadUser } = useAuth();
  const feedback = useFeedback();
  const [role, setRole] = useState("resident");
  const state = useFetch(() => api.get("/permissions/"), []);
  async function toggle(row, key) {
    if (await feedback.run(() => api.patch("/permissions/", { role: row.role, entity: row.entity, [key]: !row[key] }), "Permission updated.")) { state.reload(); reloadUser(); }
  }
  return (
    <>
      <PageHeader crumb="Administration" title="Role permissions" subtitle={user.is_super ? "Changes apply to every society immediately." : "Only the super administrator can change these."}>
        <KeyRound size={22} />
      </PageHeader>
      <Pills value={role} onChange={setRole} options={ROLES.slice(0, 3).concat([["admin", "Administrator (fixed)"]])} />
      <Card className="flush">
        <Async state={state}>
          {(rows) => (
            <DataTable rows={rows.filter((r) => r.role === role).map((r) => ({ ...r, id: r.entity }))} columns={[
              { key: "label", label: "Records", render: (r) => <><strong>{r.label}</strong><span className="sub">{r.view_scope === "society" ? "Whole society" : r.view_scope === "flat" ? "Own flat only" : "Own entries only"}</span></> },
              ...[["can_view", "View"], ["can_create", "Create"], ["can_edit", "Edit"], ["can_delete", "Delete"]].map(([key, text]) => ({
                key, label: text, render: (r) => <input type="checkbox" className="switch" aria-label={`${text} ${r.label}`} checked={r[key]} disabled={!user.is_super || r.role === "admin"} onChange={() => toggle(r, key)} />,
              })),
            ]} />
          )}
        </Async>
      </Card>
    </>
  );
}

const REPORTS = [
  ["statement", "Financial statement"], ["income_expense", "Income and expenditure"], ["collection", "Monthly collection"], ["yearly_collection", "Yearly collection"],
  ["defaulters", "Defaulters"], ["complaints", "Complaints"], ["visitors", "Visitors"], ["emergency_visitors", "Who is inside now"], ["staff", "Staff and maintenance"],
];

const cell = (type, value) => (value === null || value === undefined ? "-" : type === "money" ? money(value) : type === "date" ? date(value) : type === "datetime" ? dateTime(value) : value);

export function ReportsPage() {
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const now = new Date();
  const yearStart = `${now.getMonth() >= 3 ? now.getFullYear() : now.getFullYear() - 1}-04-01`;
  const name = params.report || "statement";
  const from = params.from || yearStart;
  const to = params.to || today();
  const state = useFetch(() => api.get(`/reports/${name}/`, { from, to }), [name, from, to]);
  const month = () => update({ from: today().slice(0, 8) + "01", to: today() });
  const download = (kind) => feedback.run(() => api.download(`/reports/${name}/${kind}/`, `${name}.${kind}`, { from, to }));
  return (
    <>
      <PageHeader crumb="Administration" title="Reports" subtitle="Financial and operational reports.">
        <Button variant="secondary" icon={Printer} onClick={() => window.print()}>Print</Button>
        <Button variant="secondary" icon={Download} onClick={() => download("csv")}>CSV</Button>
        <Button icon={Download} onClick={() => download("pdf")}>PDF</Button>
      </PageHeader>
      <Card className="flush no-print">
        <div className="filters">
          <select value={name} onChange={(e) => update({ report: e.target.value })} aria-label="Report">{REPORTS.map(([k, t]) => <option key={k} value={k}>{t}</option>)}</select>
          <span className="date-range"><label>From<input type="date" value={from} onChange={(e) => update({ from: e.target.value })} /></label><label>to<input type="date" value={to} onChange={(e) => update({ to: e.target.value })} /></label></span>
          <Button variant="ghost" size="sm" onClick={month}>This month</Button>
          <Button variant="ghost" size="sm" onClick={() => update({ from: "", to: "" })}>This financial year</Button>
        </div>
      </Card>
      <Async state={state}>
        {(r) => (
          <div className="printable">
            <h2 className="section-title">{REPORTS.find(([k]) => k === r.name)?.[1]}</h2>
            <p className="muted small">{date(r.from)} to {date(r.to)}</p>
            {Object.keys(r.summary).length > 0 && (
              <div className="grid stats">
                {Object.entries(r.summary).map(([k, v]) => <div className="card stat" key={k}><span className="stat-label">{k}</span><strong className="stat-value">{["Flats", "People inside"].includes(k) ? v : money(v)}</strong></div>)}
              </div>
            )}
            {r.name === "income_expense" && r.rows.length > 0 && (
              <Card title="Income against expenditure"><Bars data={r.rows.map((x) => ({ ...x, short: x.period.replace(/ 20/, " ’") }))} x="short" series={[{ key: "income", name: "Income", color: "var(--viz-1)" }, { key: "expense", name: "Expenditure", color: "var(--viz-2)" }]} /></Card>
            )}
            {r.name === "collection" && r.rows.length > 0 && (
              <Card title="Billed against collected"><Bars data={r.rows.map((x) => ({ ...x, short: x.period.replace(/ 20/, " ’") }))} x="short" series={[{ key: "billed", name: "Billed", color: "var(--viz-context)" }, { key: "collected", name: "Collected", color: "var(--viz-1)" }]} /></Card>
            )}
            <Card className="flush">
              {r.rows.length ? <DataTable rows={r.rows.map((row, id) => ({ ...row, id }))} columns={r.columns.map((c) => ({ key: c.key, label: c.label, type: c.type, render: (row) => cell(c.type, row[c.key]) }))} />
                : <Empty title="No data for this period" />}
            </Card>
          </div>
        )}
      </Async>
    </>
  );
}

export function SettingsPage() {
  const { societyId, reloadUser, can } = useAuth();
  const feedback = useFeedback();
  const state = useFetch(() => api.read("societies", societyId), [societyId]);
  return (
    <div className="narrow wide">
      <PageHeader crumb="Administration" title="Society settings" subtitle="Profile, late payment penalty and approval limits." />
      <Async state={state}>
        {(society) => (
          <Card>
            <Form key={society.updated_at} fields={RESOURCES.societies.fields} record={society} submitLabel="Save settings"
              onSubmit={async (data) => { if (can("societies", "edit")) await api.update("societies", society.id, data); feedback.success("Settings saved."); state.reload(); reloadUser(); }} />
            <p className="muted small">{label("late fees are applied automatically once, after the grace period, to every overdue bill.")}</p>
          </Card>
        )}
      </Async>
    </div>
  );
}
