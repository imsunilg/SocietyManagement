import { useEffect, useState } from "react";
import QRCode from "qrcode";
import { Download, Pencil, Plus, QrCode, Share2, Trash2 } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { clock, date, dateTime, label } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Avatar, Badge, Button, Card, Empty, Modal, PageHeader, Pagination, Pills, StatCard } from "../ui/kit.jsx";
import { FormModal } from "../ui/form.jsx";
import { Bars } from "../ui/charts.jsx";
import { VISITOR_TYPES, opts } from "../resources/config.jsx";
import { DataTable, Filters, useListParams } from "./ResourcePage.jsx";

export const VISITOR_LABELS = {
  pending: "Awaiting resident", approved: "Approved", pre_approved: "Pre-approved", rejected: "Entry denied",
  inside: "Entry allowed", exited: "Checked out", expired: "Expired", cancelled: "Cancelled",
};
export const VisitorBadge = ({ status }) => <Badge status={status === "exited" ? "neutral" : status}>{VISITOR_LABELS[status]}</Badge>;

export function VisitorForm({ record, flatId, onClose, onDone }) {
  const { role, myFlats } = useAuth();
  const feedback = useFeedback();
  const gate = role === "admin" || role === "security";
  const fields = [
    { name: "flat_id", label: gate ? "Destination flat" : "Flat", type: "lookup", lookup: gate ? "flats" : "my_flats", required: true, default: flatId || (gate ? "" : myFlats[0]?.id) },
    { name: "name", label: "Visitor name", required: true },
    { name: "phone", label: "Mobile number", type: "tel", required: gate },
    { name: "visitor_type", label: "Visitor type", type: "select", options: VISITOR_TYPES, default: "guest" },
    { name: "purpose", label: "Purpose", required: true },
    { name: "company", label: "Company / service", show: (v) => ["delivery", "service", "cab"].includes(v.visitor_type) },
    { name: "vehicle_no", label: "Vehicle number" },
    ...(gate ? [{ name: "photo_file_id", label: "Photo", type: "file", accept: ".jpg,.jpeg,.png,.webp" }]
      : [{ name: "expected_at", label: "Expected at", type: "datetime" }, { name: "valid_until", label: "Pass valid until", type: "datetime", help: "Defaults to 24 hours after the expected time." }]),
  ];
  return (
    <FormModal title={record ? "Edit visitor" : gate ? "Register visitor" : "Pre-approve a visitor"} wide fields={fields} record={record} onClose={onClose}
      submitLabel={record ? "Save" : gate ? "Send approval request" : "Create visitor pass"}
      onSubmit={async (data) => {
        const saved = record ? await api.update("visitors", record.id, data) : await api.create("visitors", data);
        feedback.success(record ? "Visitor updated." : gate ? "Approval request sent to the resident." : "Visitor pass created.");
        onDone(saved, !record);
      }} />
  );
}

export function PassModal({ title, code, otp, lines = [], onClose }) {
  const feedback = useFeedback();
  const [image, setImage] = useState("");
  useEffect(() => { QRCode.toDataURL(code, { width: 520, margin: 1 }).then(setImage); }, [code]);
  const text = [title, ...lines, otp ? `One-time code: ${otp}` : "", `Pass code: ${code}`].filter(Boolean).join("\n");
  async function share() {
    if (navigator.share) await navigator.share({ title: "Visitor pass", text }).catch(() => {});
    else await feedback.run(() => navigator.clipboard.writeText(text), "Pass details copied.");
  }
  return (
    <Modal title="Gate pass" onClose={onClose}>
      <div className="pass">
        <h3>{title}</h3>
        {lines.map((line) => <p key={line} className="muted">{line}</p>)}
        {image && <img src={image} alt={`QR code for ${title}`} />}
        <code>{code}</code>
        {otp && <p className="otp">One-time code <strong>{otp}</strong></p>}
        <p className="small muted">Show this QR code or tell the one-time code at the gate.</p>
      </div>
      <div className="modal-actions">
        <Button variant="secondary" icon={Share2} onClick={share}>Share</Button>
        <a className="btn primary" href={image} download={`pass-${code}.png`}><Download size={16} /> Download QR</a>
      </div>
    </Modal>
  );
}

export function useVisitorActions(onChange) {
  const feedback = useFeedback();
  const { role, refreshBadges } = useAuth();
  const run = async (action, message) => {
    if (await feedback.run(action, message)) { onChange(); refreshBadges(); }
  };
  return {
    entry: (v) => run(() => api.post(`/visitors/${v.id}/entry/`), `${v.name} checked in.`),
    exit: (v) => run(() => api.post(`/visitors/${v.id}/exit/`), `${v.name} checked out.`),
    async decide(v, decision) {
      let note;
      if (role === "security") {
        note = await feedback.confirm({ title: decision === "approved" ? "Record approval" : "Record rejection", input: "How did the resident confirm?", action: "Record" });
        if (!note) return;
      }
      await run(() => api.post(`/visitors/${v.id}/decision/`, { decision, note }), `${v.name} ${decision}.`);
    },
    async remove(v) {
      if (await feedback.confirm({ title: "Delete visitor record?", message: v.name, danger: true, action: "Delete" })) await run(() => api.remove("visitors", v.id), "Visitor record deleted.");
    },
  };
}

function ResidentVisitors() {
  const { can } = useAuth();
  const [params, update] = useListParams();
  const tab = params.tab || "requests";
  const status = { requests: "pending", upcoming: "pre_approved,approved,inside", history: "exited,rejected,expired,cancelled" }[tab];
  const state = useFetch(() => api.list("visitors", { status, page: params.page, page_size: 10 }), [JSON.stringify(params)], { interval: 15000 });
  const actions = useVisitorActions(state.reload);
  const [form, setForm] = useState(null);
  const [pass, setPass] = useState(null);
  const show = (v) => setPass({ title: v.name, code: v.pass_code, otp: v.otp, lines: [`Flat ${v.flat_no} · ${v.purpose}`, `Valid until ${dateTime(v.valid_until)}`] });

  return (
    <div className="narrow">
      <PageHeader title="Visitors" subtitle="Approve gate requests and invite guests.">
        {can("visitors", "create") && <Button icon={Plus} onClick={() => setForm({})}>Pre-approve visitor</Button>}
      </PageHeader>
      <Pills value={tab} onChange={(value) => update({ tab: value })} options={[["requests", "Requests"], ["upcoming", "Expected and inside"], ["history", "History"]]} />
      <Async state={state}>
        {(data) => data.items.length ? (
          <div className="stack">
            {data.items.map((v) => (
              <article className="card visitor-card" key={v.id}>
                <Avatar name={v.name} />
                <div className="grow">
                  <h3>{v.name}</h3>
                  <p className="muted small">{v.purpose} · {label(v.visitor_type)}{v.company ? ` · ${v.company}` : ""}</p>
                  <p className="muted small">{v.entry_at ? `In ${dateTime(v.entry_at)}${v.exit_at ? ` · out ${clock(v.exit_at)}` : ""}` : v.expected_at ? `Expected ${dateTime(v.expected_at)}` : dateTime(v.created_at)}</p>
                </div>
                <div className="stack end">
                  <VisitorBadge status={v.status} />
                  <div className="row">
                    {v.status === "pending" && <><Button variant="outline-danger" size="sm" onClick={() => actions.decide(v, "rejected")}>Reject</Button><Button variant="success" size="sm" onClick={() => actions.decide(v, "approved")}>Approve</Button></>}
                    {["pre_approved", "approved"].includes(v.status) && <Button size="sm" icon={QrCode} onClick={() => show(v)}>Pass</Button>}
                    {["pre_approved", "approved"].includes(v.status) && v._writable && <Button variant="ghost" size="sm" icon={Pencil} aria-label="Edit" onClick={() => setForm(v)} />}
                    {["pre_approved", "approved"].includes(v.status) && v._writable && <Button variant="ghost" size="sm" className="danger-text" icon={Trash2} aria-label="Delete" onClick={() => actions.remove(v)} />}
                  </div>
                </div>
              </article>
            ))}
            <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
          </div>
        ) : <Card><Empty title={tab === "requests" ? "No pending requests" : "No visitors here"} /></Card>}
      </Async>
      {form && <VisitorForm record={form.id ? form : null} onClose={() => setForm(null)} onDone={(saved, created) => { setForm(null); update({ tab: "upcoming" }); state.reload(); if (created) show(saved); }} />}
      {pass && <PassModal {...pass} onClose={() => setPass(null)} />}
    </div>
  );
}

function ManagedVisitors() {
  const { role, can } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const tab = params.tab || "premises";
  const { tab: _t, register, ...rest } = params;
  const status = rest.status || { queue: "pending,approved,pre_approved", premises: "inside", history: "" }[tab];
  const state = useFetch(() => api.list("visitors", { ...rest, status, page_size: 12 }), [JSON.stringify(params)], { interval: 20000 });
  const stats = useFetch(() => api.get("/visitors/stats/"), [], { interval: 20000 });
  const reload = () => { state.reload(); stats.reload(); };
  const actions = useVisitorActions(reload);
  const [form, setForm] = useState(null);
  useEffect(() => { if (register) setForm({}); }, [register]);
  const gate = role === "admin" || role === "security";
  const s = stats.data;

  const columns = [
    { key: "name", label: "Visitor", sort: true, render: (v) => <div className="person">{v.photo_url ? <a href={v.photo_url} target="_blank" rel="noreferrer"><img className="avatar" src={v.photo_url} alt="" /></a> : <Avatar name={v.name} />}<div><strong>{v.name}</strong><span className="sub">{v.phone}</span></div></div> },
    { key: "purpose", label: "Purpose", render: (v) => <>{v.purpose}<span className="sub">{label(v.visitor_type)}{v.vehicle_no ? ` · ${v.vehicle_no}` : ""}</span></> },
    { key: "flat_no", label: "Flat", sort: true, render: (v) => <><strong>{v.flat_no}</strong><span className="sub">{v.host_name}</span></> },
    { key: "entry_at", label: "In", sort: true, render: (v) => (v.entry_at ? dateTime(v.entry_at) : "-") },
    { key: "exit_at", label: "Out", render: (v) => (v.exit_at ? dateTime(v.exit_at) : v.status === "inside" ? "Inside" : "-") },
    { key: "created_at", label: "Registered", sort: true, render: (v) => date(v.created_at) },
    { key: "status", label: "Status", render: (v) => <VisitorBadge status={v.status} /> },
  ];

  return (
    <>
      <PageHeader crumb="Operations › Visitors" title="Visitor management" subtitle="Gate entries recorded by security, with resident approval status.">
        <Button variant="secondary" icon={Download} onClick={() => feedback.run(() => api.download("/resources/visitors/export/", "visitors.csv", { ...rest, status }))}>Export</Button>
        {can("visitors", "create") && <Button icon={Plus} onClick={() => setForm({})}>Register visitor</Button>}
      </PageHeader>
      <div className="grid stats">
        <StatCard accent="info" label="Visitors today" value={s?.today ?? "…"} hint="Registered at the gate" />
        <StatCard accent="success" label="Inside now" value={s?.inside ?? "…"} hint="Not yet checked out" />
        <StatCard accent="warning" label="Waiting for approval" value={s?.pending ?? "…"} hint="Resident has not responded" />
        <StatCard accent="danger" label="Denied today" value={s?.denied ?? "…"} hint="Resident declined entry" />
      </div>
      <div className="grid with-aside">
        <Card className="flush">
          <div className="card-tabs"><Pills value={tab} onChange={(value) => update({ tab: value, status: "", register: "" })} options={[["queue", "Queue"], ["premises", `On premises${s ? ` (${s.inside})` : ""}`], ["history", "History"]]} /></div>
          <Filters params={rest} update={update} dateLabel="Date" filters={[{ key: "visitor_type", label: "Type", options: VISITOR_TYPES },
            { key: "status", label: "Status", options: opts(...Object.entries(VISITOR_LABELS)) }, { key: "flat_id", label: "Flat", lookup: "flats" }]} />
          <Async state={state}>
            {(data) => data.items.length ? (
              <>
                <DataTable columns={columns} rows={data.items} sort={params.sort} onSort={(sort) => update({ sort })} actions={(v) => (
                  <>
                    {gate && ["approved", "pre_approved"].includes(v.status) && <Button size="sm" variant="success" onClick={() => actions.entry(v)}>Check in</Button>}
                    {gate && v.status === "inside" && <Button size="sm" variant="secondary" onClick={() => actions.exit(v)}>Check out</Button>}
                    {v.status === "pending" && (gate || v._writable) && <><Button size="sm" variant="success" onClick={() => actions.decide(v, "approved")}>Approve</Button><Button size="sm" variant="outline-danger" onClick={() => actions.decide(v, "rejected")}>Reject</Button></>}
                    {can("visitors", "edit") && v._writable && <Button variant="ghost" size="sm" icon={Pencil} aria-label="Edit" onClick={() => setForm(v)} />}
                    {can("visitors", "delete") && v._writable && <Button variant="ghost" size="sm" className="danger-text" icon={Trash2} aria-label="Delete" onClick={() => actions.remove(v)} />}
                  </>
                )} />
                <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
              </>
            ) : <Empty title="No visitors found" />}
          </Async>
        </Card>
        <Card title="Entries by hour" subtitle="Today">
          {s && <Bars isMoney={false} height={200} tickEvery={5} x="time" data={s.hourly.map((h) => ({ time: clock(`${String(h.hour).padStart(2, "0")}:00`).replace(":00", ""), count: h.count }))} series={[{ key: "count", name: "Visitors", color: "var(--viz-1)" }]} />}
          <h4>By category</h4>
          {s?.categories.length ? <ul className="kv">{s.categories.map((c) => <li key={c.type}><span>{label(c.type)}</span><strong>{c.count}</strong></li>)}</ul> : <p className="muted small">No visitors yet today.</p>}
        </Card>
      </div>
      {form && <VisitorForm record={form.id ? form : null} onClose={() => { setForm(null); update({ register: "" }); }} onDone={() => { setForm(null); update({ tab: "queue", register: "" }); reload(); }} />}
    </>
  );
}

export function VisitorsPage() {
  const { role } = useAuth();
  return role === "resident" ? <ResidentVisitors /> : <ManagedVisitors />;
}
