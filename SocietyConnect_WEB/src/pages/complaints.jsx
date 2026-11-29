import { useEffect, useState } from "react";
import { Link, useNavigate, useParams } from "react-router-dom";
import { ArrowLeft, Download, Paperclip, Plus, Star, Trash2 } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { date, dateTime, label } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Badge, Button, Card, Empty, Modal, PageHeader, Pagination, Pills, StatCard } from "../ui/kit.jsx";
import { FileInput, FormModal } from "../ui/form.jsx";
import { COMPLAINT_CATEGORIES, PRIORITIES, opts } from "../resources/config.jsx";
import { DataTable, Filters, useListParams } from "./ResourcePage.jsx";

const STATUSES = opts("submitted", "under_review", "assigned", "in_progress", "resolved", "rejected", "reopened");
const ACTIVE = "submitted,under_review,assigned,in_progress,reopened";

function ComplaintForm({ category, record, onClose, onDone }) {
  const { role, myFlats } = useAuth();
  const feedback = useFeedback();
  const [photos, setPhotos] = useState([]);
  const staff = role === "admin" || !myFlats.length;
  const fields = [
    { name: "flat_id", label: "Flat", type: "lookup", lookup: staff ? "flats" : "my_flats", required: !staff, default: staff ? "" : myFlats[0]?.id, emptyLabel: staff ? "Common area" : "Select…" },
    { name: "category", label: "Category", type: "select", options: COMPLAINT_CATEGORIES, required: true, default: category },
    { name: "priority", label: "Priority", type: "select", options: PRIORITIES, default: "medium" },
    { name: "title", label: "Title", required: true, full: true, maxLength: 150 },
    { name: "description", label: "Description", type: "textarea", required: true },
  ];
  async function save(data) {
    if (record) {
      await api.update("complaints", record.id, data);
      feedback.success("Complaint updated.");
      return onDone(record.id);
    }
    const created = await api.create("complaints", data);
    for (const file of photos) await feedback.run(() => api.post(`/complaints/${created.id}/attachments/`, { file_id: file }));
    feedback.success(`Complaint ${created.ticket_no} raised.`);
    return onDone(created.id);
  }
  return (
    <FormModal title={record ? "Edit complaint" : "New complaint"} wide fields={fields} record={record} submitLabel={record ? "Save" : "Submit complaint"} onClose={onClose} onSubmit={save}>
      {!record && (
        <div className="field full">
          <label>Photos (up to 3)</label>
          <div className="row wrap">
            {[0, 1, 2].filter((i) => i <= photos.length).map((i) => (
              <FileInput key={i} value={photos[i]} accept=".jpg,.jpeg,.png,.webp,.pdf"
                onChange={(id) => setPhotos((list) => { const next = [...list]; next[i] = id; return next.filter(Boolean); })} />
            ))}
          </div>
        </div>
      )}
    </FormModal>
  );
}

function Timeline({ complaint }) {
  const steps = complaint.timeline;
  const closed = ["resolved", "rejected"].includes(complaint.status);
  return (
    <ol className="timeline">
      {steps.map((s, i) => (
        <li key={i} className={s.status === "rejected" ? "danger" : i === steps.length - 1 && !closed ? "info" : "success"}>
          <strong>{s.status === "submitted" ? "Complaint raised" : s.status ? label(s.status) : "Comment"}{s.is_internal && <Badge tone="warning">Internal</Badge>}</strong>
          <span>{dateTime(s.at)}{s.by ? ` by ${s.by}` : ""}</span>
          {s.comment && s.status !== "submitted" && <p>{s.comment}</p>}
        </li>
      ))}
      {!closed && <li className="pending"><strong>Resolution and closure</strong><span>Pending · target {date(complaint.due_at)}</span></li>}
    </ol>
  );
}

function HelpdeskCard({ row, open, onToggle }) {
  const detail = useFetch(() => (open ? api.get(`/complaints/${row.id}/`) : Promise.resolve(null)), [open, row.id, row.updated_at]);
  return (
    <article className="card helpdesk">
      <button type="button" className="helpdesk-head" onClick={onToggle} aria-expanded={open}>
        <div><span>{row.ticket_no} · {label(row.category)}</span><h3>{row.title}</h3></div>
        <Badge status={row.status} />
      </button>
      {open && detail.data && (
        <>
          <Timeline complaint={detail.data} />
          <footer>
            <span>{row.staff_name ? <>Assigned to <strong>{row.staff_name}, {row.staff_role}</strong></> : "Not yet assigned"} · Photos attached: {detail.data.attachments.length}</span>
            <Link className="btn secondary sm" to={`/complaints/${row.id}`}>{row.status === "resolved" && !row.rating ? "Rate resolution" : "Open"}</Link>
          </footer>
        </>
      )}
    </article>
  );
}

export function ComplaintsPage() {
  const { role, can, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const navigate = useNavigate();
  const [params, update] = useListParams();
  const manager = role === "admin" || role === "committee";
  const tab = params.tab || "active";
  const { tab: _t, new: wantsNew, ...rest } = params;
  const status = rest.status || { active: ACTIVE, resolved: "resolved,rejected", all: "" }[tab];
  const state = useFetch(() => api.list("complaints", { ...rest, status, page_size: manager ? 15 : 10 }), [JSON.stringify(params)], { interval: 30000 });
  const stats = useFetch(async () => {
    if (!manager) return null;
    const [open, overdue, resolved] = await Promise.all([{ status: ACTIVE }, { is_overdue: "true" }, { status: "resolved" }].map((p) => api.list("complaints", { ...p, page_size: 1 })));
    return { open: open.total, overdue: overdue.total, resolved: resolved.total };
  }, []);
  const [creating, setCreating] = useState(false);
  const [expanded, setExpanded] = useState(null);
  useEffect(() => { if (wantsNew) setCreating(true); }, [wantsNew]);
  const category = COMPLAINT_CATEGORIES.some(([k]) => k === wantsNew) ? wantsNew : "";
  const closeForm = () => { setCreating(false); update({ new: "" }); };

  const tabs = <Pills value={tab} onChange={(value) => update({ tab: value, status: "", new: "" })} options={[["active", "Active"], ["resolved", "Resolved"], ["all", "All"]]} />;
  const columns = [
    { key: "ticket_no", label: "Ticket", sort: true, render: (r) => <Link to={`/complaints/${r.id}`}><strong>{r.ticket_no}</strong></Link> },
    { key: "title", label: "Complaint", render: (r) => <><Link to={`/complaints/${r.id}`}>{r.title}</Link><span className="sub">{label(r.category)} · {r.raised_by_name}</span></> },
    { key: "flat_no", label: "Flat", sort: true, render: (r) => r.flat_no || "Common area" },
    { key: "priority", label: "Priority", sort: true, render: (r) => <Badge status={r.priority} /> },
    { key: "staff_name", label: "Assigned to", render: (r) => r.staff_name || "-" },
    { key: "created_at", label: "Raised", sort: true, render: (r) => <>{date(r.created_at)}{r.is_overdue && <span className="sub danger-text">Overdue</span>}</> },
    { key: "status", label: "Status", render: (r) => <Badge status={r.status} /> },
  ];

  return (
    <div className={manager ? "" : "narrow has-fab"}>
      <PageHeader crumb={manager ? "Operations" : undefined} title={manager ? "Helpdesk tickets" : "Helpdesk"} subtitle={manager ? "Review, assign and resolve complaints." : "Track your complaints and requests"}>
        {manager && <Button variant="secondary" icon={Download} onClick={() => feedback.run(() => api.download("/resources/complaints/export/", "complaints.csv", { ...rest, status }))}>Export</Button>}
        {manager && can("complaints", "create") && <Button icon={Plus} onClick={() => setCreating(true)}>New complaint</Button>}
      </PageHeader>
      {manager && (
        <div className="grid stats">
          <StatCard label="Open" value={stats.data?.open ?? "…"} accent="info" />
          <StatCard label="Overdue" value={stats.data?.overdue ?? "…"} accent="danger" />
          <StatCard label="Resolved" value={stats.data?.resolved ?? "…"} accent="success" />
        </div>
      )}
      {manager ? (
        <Card className="flush">
          <div className="card-tabs">{tabs}</div>
          <Filters params={rest} update={update} dateLabel="Raised" filters={[{ key: "status", label: "Status", options: STATUSES }, { key: "category", label: "Category", options: COMPLAINT_CATEGORIES },
            { key: "priority", label: "Priority", options: PRIORITIES }, { key: "assigned_staff_id", label: "Staff", lookup: "staff" }]} />
          <Async state={state}>
            {(data) => data.items.length ? (
              <>
                <DataTable columns={columns} rows={data.items} sort={params.sort} onSort={(sort) => update({ sort })}
                  actions={(r) => <Button variant="secondary" size="sm" onClick={() => navigate(`/complaints/${r.id}`)}>Manage</Button>} />
                <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
              </>
            ) : <Empty title="No complaints found" />}
          </Async>
        </Card>
      ) : (
        <>
          {tabs}
          <Async state={state}>
            {(data) => data.items.length ? (
              <div className="stack">
                {data.items.map((row, index) => {
                  const open = expanded === null ? index === 0 : expanded === row.id;
                  return <HelpdeskCard key={row.id} row={row} open={open} onToggle={() => setExpanded(open ? 0 : row.id)} />;
                })}
                <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
              </div>
            ) : <Card><Empty title={tab === "active" ? "No active complaints" : "Nothing here yet"} text="Raise a complaint and follow its progress here." /></Card>}
          </Async>
          {can("complaints", "create") && <button type="button" className="fab" onClick={() => setCreating(true)}>New complaint</button>}
        </>
      )}
      {creating && <ComplaintForm category={category} onClose={closeForm} onDone={(id) => { closeForm(); refreshBadges(); navigate(`/complaints/${id}`); }} />}
    </div>
  );
}

function Rating({ onSubmit }) {
  const [stars, setStars] = useState(0);
  const [comment, setComment] = useState("");
  return (
    <Card title="Rate the resolution">
      <div className="stars" role="radiogroup" aria-label="Rating">
        {[1, 2, 3, 4, 5].map((n) => <button type="button" key={n} role="radio" aria-checked={stars === n} aria-label={`${n} stars`} onClick={() => setStars(n)}><Star size={28} className={n <= stars ? "on" : ""} /></button>)}
      </div>
      <textarea rows={2} placeholder="Feedback (optional)" value={comment} onChange={(e) => setComment(e.target.value)} maxLength={500} />
      <div className="row end"><Button disabled={!stars} onClick={() => onSubmit({ rating: stars, comment })}>Submit rating</Button></div>
    </Card>
  );
}

export function ComplaintPage() {
  const { id } = useParams();
  const { role, can, myFlats, user, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const navigate = useNavigate();
  const state = useFetch(() => api.get(`/complaints/${id}/`), [id], { interval: 20000 });
  const [assigning, setAssigning] = useState(false);
  const [editing, setEditing] = useState(false);
  const [comment, setComment] = useState("");
  const [internal, setInternal] = useState(false);

  async function act(action, body = {}, message = "Updated.") {
    const ok = await feedback.run(() => api.post(`/complaints/${id}/${action}/`, body), message);
    if (ok) { state.reload(); refreshBadges(); }
    return ok;
  }
  async function ask(action, title, input, danger) {
    const answer = await feedback.confirm({ title, input, danger, action: title });
    if (answer) await act(action, { comment: answer });
  }
  async function remove() {
    if (await feedback.confirm({ title: "Delete complaint?", danger: true, action: "Delete" }) && await feedback.run(() => api.remove("complaints", id), "Complaint deleted.")) navigate("/complaints");
  }

  return (
    <Async state={state}>
      {(c) => {
        const admin = role === "admin";
        const mine = c.raised_by === user.id || myFlats.some((f) => f.id === c.flat_id);
        const open = !["resolved", "rejected"].includes(c.status);
        const editable = c._writable && (admin || c.status === "submitted");
        return (
          <>
            <Link to="/complaints" className="back"><ArrowLeft size={16} /> All complaints</Link>
            <PageHeader crumb={`${c.ticket_no} · ${label(c.category)}`} title={c.title} subtitle={`${c.flat_no ? `Flat ${c.flat_no}` : "Common area"} · raised by ${c.raised_by_name || "-"} on ${dateTime(c.created_at)}`}>
              <Badge status={c.priority}>{label(c.priority)} priority</Badge><Badge status={c.status} />
              {editable && can("complaints", "edit") && <Button variant="secondary" onClick={() => setEditing(true)}>Edit</Button>}
              {editable && can("complaints", "delete") && <Button variant="outline-danger" icon={Trash2} onClick={remove}>Delete</Button>}
            </PageHeader>
            <div className="grid two-one">
              <div className="stack">
                <Card title="Description">
                  <p className="pre">{c.description}</p>
                  {c.resolution_notes && <div className={`banner ${c.status === "rejected" ? "danger" : "success"}`}><p><strong>{c.status === "rejected" ? "Rejection reason" : "Resolution"}:</strong> {c.resolution_notes}</p></div>}
                  {c.rating && <p><strong>Resident rating:</strong> {"★".repeat(c.rating)}{"☆".repeat(5 - c.rating)} {c.feedback}</p>}
                </Card>
                <Card title={`Attachments (${c.attachments.length})`}>
                  <div className="gallery">
                    {c.attachments.map((a) => (
                      <a key={a.id} href={a.file_url} target="_blank" rel="noreferrer">{a.mime.startsWith("image/") ? <img src={a.file_url} alt={a.name} /> : <span><Paperclip size={18} />{a.name}</span>}</a>
                    ))}
                  </div>
                  {c.attachments.length < 5 && (admin || (mine && c._writable)) && <FileInput value="" accept=".jpg,.jpeg,.png,.webp,.pdf" onChange={(file) => file && feedback.run(() => api.post(`/complaints/${id}/attachments/`, { file_id: file }), "File attached.").then(() => state.reload())} />}
                  {!c.attachments.length && !(admin || (mine && c._writable)) && <p className="muted">No files attached.</p>}
                </Card>
                <Card title="Add a comment">
                  <textarea rows={3} value={comment} onChange={(e) => setComment(e.target.value)} maxLength={1000} placeholder="Write an update or question" />
                  <div className="row between">
                    {["admin", "committee"].includes(role) ? <label className="check"><input type="checkbox" checked={internal} onChange={(e) => setInternal(e.target.checked)} /><span>Internal note (hidden from residents)</span></label> : <span />}
                    <Button disabled={!comment.trim()} onClick={async () => { if (await act("comment", { comment, is_internal: internal }, "Comment added.")) setComment(""); }}>Post comment</Button>
                  </div>
                </Card>
                {c.status === "resolved" && mine && !c.rating && <Rating onSubmit={(data) => act("rate", data, "Thank you for the feedback.")} />}
              </div>
              <div className="stack">
                {(admin || (mine && !open)) && (
                  <Card title="Actions">
                    <div className="stack">
                      {admin && ["submitted", "reopened"].includes(c.status) && <Button variant="secondary" onClick={() => act("review", {}, "Marked under review.")}>Start review</Button>}
                      {admin && open && <Button onClick={() => setAssigning(true)}>{c.assigned_staff_id ? "Reassign staff" : "Assign to staff"}</Button>}
                      {admin && open && c.status !== "in_progress" && <Button variant="secondary" onClick={() => act("start", {}, "Work started.")}>Mark in progress</Button>}
                      {admin && open && <Button variant="success" onClick={() => ask("resolve", "Resolve", "Resolution notes")}>Resolve</Button>}
                      {admin && open && <Button variant="outline-danger" onClick={() => ask("reject", "Reject", "Reason", true)}>Reject</Button>}
                      {!open && (mine || admin) && <Button variant="secondary" onClick={() => ask("reopen", "Reopen", "Why are you reopening it?")}>Reopen complaint</Button>}
                    </div>
                  </Card>
                )}
                <Card title="Progress" subtitle={c.staff_name ? `Assigned to ${c.staff_name}, ${c.staff_role}` : "Not yet assigned"}><Timeline complaint={c} /></Card>
              </div>
            </div>
            {editing && <ComplaintForm record={c} onClose={() => setEditing(false)} onDone={() => { setEditing(false); state.reload(); }} />}
            {assigning && <AssignModal current={c.assigned_staff_id} onClose={() => setAssigning(false)} onAssign={async (data) => { await api.post(`/complaints/${id}/assign/`, data); setAssigning(false); feedback.success("Staff assigned."); state.reload(); }} />}
          </>
        );
      }}
    </Async>
  );
}

function AssignModal({ current, onAssign, onClose }) {
  const { lookups } = useAuth();
  if (!lookups.staff.length) return <Modal title="Assign complaint" onClose={onClose}><Empty title="No active staff"><Link to="/r/staff">Add staff first</Link></Empty></Modal>;
  return (
    <FormModal title="Assign complaint" submitLabel="Assign" onClose={onClose} onSubmit={onAssign}
      fields={[{ name: "staff_id", label: "Staff member", type: "lookup", lookup: "staff", required: true, default: current, full: true }, { name: "comment", label: "Note for the resident", type: "textarea" }]} />
  );
}
