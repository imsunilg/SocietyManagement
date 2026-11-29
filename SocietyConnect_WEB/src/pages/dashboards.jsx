import { useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { AlertTriangle, BookOpen, CalendarCheck, FileText, LineChart, Phone, Siren, UserCheck } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { ago, clock, date, dateTime, label, money, month } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Badge, Button, Card, Empty, Modal, PageHeader, StatCard } from "../ui/kit.jsx";
import { Bars, Donut, Meters } from "../ui/charts.jsx";
import { PayModal } from "./billing.jsx";
import GatePage from "./gate.jsx";

const firstName = (name) => name.split(" ")[0];
const lakh = (rows) => rows.map((r) => ({ ...r }));

function Activity({ items }) {
  if (!items.length) return <Empty title="No activity yet" />;
  return (
    <ul className="timeline compact">
      {items.map((a, i) => (
        <li key={i} className={a.tone}>
          <Link to={a.link}><strong>{a.title}</strong><span>{label(a.detail)} · {ago(a.at)}</span></Link>
        </li>
      ))}
    </ul>
  );
}

function Notices({ items }) {
  if (!items.length) return <Empty title="No announcements" />;
  return (
    <ul className="list">
      {items.map((n) => (
        <li key={n.id}>
          <Link to="/notices"><strong>{n.title}</strong><span>{label(n.category)} · {date(n.publish_at)}</span></Link>
          <Badge status={n.priority} />
        </li>
      ))}
    </ul>
  );
}

function BillDonut({ billing, period }) {
  const rate = billing.expected ? Math.round((billing.collected / billing.expected) * 100) : 0;
  return (
    <Card title="Bill status" subtitle={`${month(period)} bills, ${billing.bills} flats`}>
      <Donut centre={`${rate}%`} caption="collected" segments={[
        { name: "Paid", value: billing.paid, color: "var(--success)" },
        { name: "Partial", value: billing.partial, color: "var(--warning)" },
        { name: "Unpaid", value: billing.unpaid, color: "var(--danger)" },
      ]} />
    </Card>
  );
}

function Wings({ data }) {
  return (
    <Card title="Wing collection performance" subtitle={month(data.period)}>
      {data.wings.length ? <Meters rows={data.wings.map((w) => ({ name: w.name, value: w.collected, total: w.expected, text: money(w.collected) }))} /> : <Empty title="No buildings yet" />}
    </Card>
  );
}

function TrendCards({ data }) {
  return (
    <div className="grid two-one">
      <Card title="Monthly collection trend" subtitle="Last 6 months: billed against collected">
        <Bars data={lakh(data.trend)} x="month" series={[{ key: "expected", name: "Expected", color: "var(--viz-context)" }, { key: "collected", name: "Collected", color: "var(--viz-1)" }]} />
      </Card>
      <BillDonut billing={data.billing} period={data.period} />
    </div>
  );
}

function AdminDashboard({ data }) {
  const { user, society } = useAuth();
  const rate = data.billing.expected ? ((data.billing.collected / data.billing.expected) * 100).toFixed(1) : "0";
  return (
    <>
      <PageHeader title={`Welcome back, ${firstName(user.full_name)}`} subtitle={`Here is how ${society?.name} is doing. ${month(data.period)}.`}>
        <Link className="btn primary" to="/approvals?record=1">Record payment</Link>
        <Link className="btn secondary" to="/r/residents">Add resident</Link>
        <Link className="btn secondary" to="/visitors?register=1">Register visitor</Link>
        <Link className="btn secondary" to="/notices?new=1">Post notice</Link>
      </PageHeader>

      {data.active_alerts > 0 && (
        <div className="banner danger"><Siren size={19} /><p><strong>{data.active_alerts} emergency alert(s) need attention.</strong></p><Link className="btn danger sm" to="/sos">Open SOS</Link></div>
      )}
      {data.payments.missing_proof > 0 && (
        <div className="banner warning"><AlertTriangle size={19} /><p><strong>{data.payments.missing_proof} payments are missing proof.</strong> Check the reference before approving.</p><Link className="btn secondary sm" to="/approvals?tab=missing">Review</Link></div>
      )}
      {data.pending_users > 0 && (
        <div className="banner info"><UserCheck size={19} /><p><strong>{data.pending_users} registration request(s)</strong> are waiting for approval.</p><Link className="btn secondary sm" to="/users?status=pending">Review</Link></div>
      )}

      <div className="grid stats">
        <StatCard to="/r/flats" label="Total flats" value={data.flats.total} hint={`${data.flats.occupied} owner occupied, ${data.flats.rented} rented, ${data.flats.vacant} vacant`} />
        <StatCard to="/r/residents" label="Residents" value={data.residents.owners + data.residents.tenants + data.residents.family} hint={`${data.residents.owners} owners, ${data.residents.tenants} tenants, ${data.residents.family} family`} />
        <StatCard to="/r/bill_cycles" label="Maintenance collected" value={money(data.billing.collected)} hint={`${rate}% of ${money(data.billing.expected)}`} tone="success" />
        <StatCard to="/bills?status=pending,overdue,partially_paid" label="Pending maintenance" value={money(data.outstanding.amount)} hint={`${data.outstanding.bills} open bills, ${data.outstanding.overdue} overdue`} tone="danger" />
        <StatCard to="/reports" label="Income this month" value={money(data.month.income)} hint={`Late fees ${money(data.late_fee_month)}`} />
        <StatCard to="/expenses" label="Expenditure this month" value={money(data.month.expense)} hint={`${data.pending_expenses} awaiting approval`} tone="warning" />
        <StatCard to="/complaints" label="Open complaints" value={data.complaints.open} hint={`${data.complaints.overdue} overdue`} tone={data.complaints.overdue ? "danger" : ""} />
        <StatCard to="/visitors" label="Visitors today" value={data.visitors.today} hint={`${data.visitors.inside} inside now, ${data.visitors.pending} waiting`} />
        <StatCard to="/approvals" label="Payment approvals" value={data.payments.pending} hint="Waiting for review" tone="warning" />
        <StatCard to="/r/societies" label="Societies / buildings" value={`${data.societies} / ${data.buildings}`} hint="Managed on this platform" />
        <StatCard to="/amenities?tab=bookings" label="Amenity bookings" value={data.upcoming_bookings} hint={`${data.pending_bookings} need approval`} />
        <StatCard to="/r/tenant_renewals" label="Tenant renewals" value={data.renewals} hint="Due in 30 days" tone={data.renewals ? "warning" : ""} />
      </div>

      <TrendCards data={data} />
      <div className="grid two">
        <Card title="Income and expenditure" subtitle="Last 6 months">
          <Bars data={data.trend} x="month" series={[{ key: "income", name: "Income", color: "var(--viz-1)" }, { key: "expense", name: "Expenditure", color: "var(--viz-2)" }]} />
        </Card>
        <Card title="Recent announcements" actions={<Link to="/notices">View all</Link>}><Notices items={data.announcements} /></Card>
      </div>
      <div className="grid three">
        <Wings data={data} />
        <Card title="Recent activity"><Activity items={data.activity} /></Card>
        <Card title="Needs attention">
          {data.attention.length ? (
            <ul className="list boxed">
              {data.attention.map((a, i) => <li key={i}><Link to={a.link}><strong>{a.title}</strong><span>{a.detail}</span></Link><Badge tone={a.tone}>{a.tag}</Badge></li>)}
            </ul>
          ) : <Empty title="All clear" />}
        </Card>
      </div>
    </>
  );
}

function CommitteeDashboard({ data, reload }) {
  const { user, myFlats } = useAuth();
  const feedback = useFeedback();
  async function decide(expense, action) {
    const answer = await feedback.confirm(action === "approve"
      ? { title: "Approve expense", message: `${expense.title} - ${money(expense.amount)}`, action: "Approve" }
      : { title: "Reject expense", input: "Reason", action: "Reject", danger: true });
    if (answer && await feedback.run(() => api.post(`/expenses/${expense.id}/${action}/`, action === "reject" ? { reason: answer } : {}), `Expense ${action === "approve" ? "approved" : "rejected"}.`)) reload();
  }
  const statuses = Object.entries(data.complaint_stats);
  return (
    <>
      <PageHeader title={`Welcome, ${firstName(user.full_name)}`} subtitle={`Committee overview for ${month(data.period)}.`}>
        <Link className="btn primary" to="/polls?new=1">Create poll</Link>
        <Link className="btn secondary" to="/reports">Financial reports</Link>
        {myFlats.length > 0 && <Link className="btn secondary" to="/ledger">My ledger</Link>}
      </PageHeader>
      <div className="grid stats">
        <StatCard to="/expenses?status=pending" label="Pending approvals" value={data.approvals.length} hint="Large expenses" tone="warning" />
        <StatCard to="/complaints" label="Open complaints" value={data.complaints.open} hint={`${data.complaints.overdue} overdue`} />
        <StatCard to="/reports" label="Collected this cycle" value={money(data.billing.collected)} hint={`of ${money(data.billing.expected)}`} tone="success" />
        <StatCard to="/bills" label="Outstanding" value={money(data.outstanding.amount)} hint={`${data.outstanding.overdue} overdue bills`} tone="danger" />
        <StatCard to="/reports" label="Income this month" value={money(data.month.income)} />
        <StatCard to="/expenses" label="Expenditure this month" value={money(data.month.expense)} />
        <StatCard to="/amenities?tab=bookings" label="Upcoming bookings" value={data.upcoming_bookings} />
        <StatCard to="/polls" label="Open polls" value={data.open_polls} />
      </div>
      <Card title="Expenses waiting for committee approval">
        {data.approvals.length ? (
          <ul className="list boxed">
            {data.approvals.map((e) => (
              <li key={e.id}>
                <div className="grow"><strong>{e.title} · {money(e.amount)}</strong><span>{e.category_name}{e.vendor_name ? ` · ${e.vendor_name}` : ""} · {date(e.expense_date)} · raised by {e.created_by_name}</span></div>
                <div className="row"><Button variant="success" size="sm" onClick={() => decide(e, "approve")}>Approve</Button><Button variant="outline-danger" size="sm" onClick={() => decide(e, "reject")}>Reject</Button></div>
              </li>
            ))}
          </ul>
        ) : <Empty title="Nothing to approve" />}
      </Card>
      <TrendCards data={data} />
      <div className="grid two">
        <Card title="Income and expenditure" subtitle="Last 6 months">
          <Bars data={data.trend} x="month" series={[{ key: "income", name: "Income", color: "var(--viz-1)" }, { key: "expense", name: "Expenditure", color: "var(--viz-2)" }]} />
        </Card>
        <Card title="Complaint statistics" actions={<Link to="/complaints">Review</Link>}>
          {statuses.length ? <Meters rows={statuses.map(([status, count]) => ({ name: label(status), value: count, total: statuses.reduce((s, [, n]) => s + n, 0), text: count }))} /> : <Empty title="No complaints" />}
        </Card>
      </div>
      <div className="grid two"><Wings data={data} /><Card title="Recent activity"><Activity items={data.activity} /></Card></div>
    </>
  );
}

const QUICK = [
  ["/visitors", "Visitors", UserCheck, "blue"], ["/amenities", "Amenities", CalendarCheck, "green"], ["contacts", "Contacts", Phone, "red"],
  ["/bills", "Bills", FileText, "amber"], ["/documents?category=rules", "Rules", BookOpen, "teal"], ["/documents?category=minutes", "Minutes", LineChart, "purple"],
];

export function EmergencyContacts({ onClose }) {
  const { lookups } = useAuth();
  return (
    <Modal title="Emergency contacts" onClose={onClose}>
      <ul className="list boxed">
        {lookups.emergency_contacts.map((c) => (
          <li key={c.name + c.phone}><div><strong>{c.name}</strong><span>{c.role}</span></div><a className="btn secondary sm" href={`tel:${c.phone}`}><Phone size={14} /> {c.phone}</a></li>
        ))}
      </ul>
    </Modal>
  );
}

function ResidentDashboard({ data, reload }) {
  const { user, society, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const navigate = useNavigate();
  const [paying, setPaying] = useState(false);
  const [contacts, setContacts] = useState(false);
  const { flat, dues } = data;

  async function decide(visitor, decision) {
    if (await feedback.run(() => api.post(`/visitors/${visitor.id}/decision/`, { decision }), `${visitor.name} ${decision}.`)) { reload(); refreshBadges(); }
  }

  return (
    <div className="resident-home">
      <PageHeader title={`Hi, ${firstName(user.full_name)}`}
        subtitle={flat ? `${label(flat.resident_type)} · Flat ${flat.flat_no}, ${flat.building_name}, floor ${flat.floor}` : `${society?.name}: no flat is linked to your account yet.`}>
        <Link className="btn danger" to="/sos"><Siren size={16} /> SOS</Link>
      </PageHeader>

      <div className="due-card">
        <div className="due-top"><span>Maintenance due</span>{dues.latest_period && <em>{month(dues.latest_period)}</em>}</div>
        <strong>{money(dues.outstanding)}</strong>
        <div className="due-bottom">
          <div>{dues.outstanding > 0 ? <><span>{dues.overdue > 0 ? `${dues.overdue} overdue · oldest due` : "Due date"}</span><b>{date(dues.next_due)}</b></> : <b>You are all paid up</b>}
            {dues.pending_approval > 0 && <span>{money(dues.pending_approval)} waiting for approval</span>}</div>
          {dues.outstanding > 0 ? <button type="button" className="btn light" onClick={() => setPaying(true)}>Pay bill now</button> : <Link className="btn light" to="/receipts">View receipts</Link>}
        </div>
      </div>

      {data.visitor_requests.length > 0 && (
        <Card title="Visitor approval requests" className="highlight">
          <ul className="list boxed">
            {data.visitor_requests.map((v) => (
              <li key={v.id}>
                <div className="grow"><strong>{v.name}</strong><span>{v.purpose} · {label(v.visitor_type)} · {clock(v.created_at)}</span></div>
                <div className="row"><Button variant="outline-danger" size="sm" onClick={() => decide(v, "rejected")}>Reject</Button><Button variant="success" size="sm" onClick={() => decide(v, "approved")}>Approve</Button></div>
              </li>
            ))}
          </ul>
        </Card>
      )}

      <h2 className="section-title">Quick actions</h2>
      <div className="quick">
        {QUICK.map(([to, text, Icon, color]) => (
          <button type="button" key={text} className={color} onClick={() => (to === "contacts" ? setContacts(true) : navigate(to))}><Icon size={26} /><span>{text}</span></button>
        ))}
      </div>

      <div className="section-head"><h2 className="section-title">Latest notices</h2><Link to="/notices">View all</Link></div>
      {data.announcements.length ? (
        <div className="notice-strip">
          {data.announcements.map((n) => (
            <Link key={n.id} to="/notices" className="card"><Badge status={n.priority} /><strong>{n.title}</strong><span>Published {date(n.publish_at)}</span></Link>
          ))}
        </div>
      ) : <Card><Empty title="No announcements" /></Card>}

      <div className="grid three">
        <Card title="Active complaints" actions={<Link to="/complaints">Helpdesk</Link>}>
          {data.complaints.length ? <ul className="list">{data.complaints.map((c) => <li key={c.id}><Link to={`/complaints/${c.id}`}><strong>{c.title}</strong><span>{c.ticket_no} · {label(c.category)}</span></Link><Badge status={c.status} /></li>)}</ul>
            : <Empty title="No open complaints"><Link className="btn secondary sm" to="/complaints?new=1">Raise one</Link></Empty>}
        </Card>
        <Card title="Upcoming bookings" actions={<Link to="/amenities">Book</Link>}>
          {data.bookings.length ? <ul className="list">{data.bookings.map((b) => <li key={b.id}><Link to="/amenities?tab=bookings"><strong>{b.amenity_name}</strong><span>{date(b.booking_date)} · {clock(b.start_time)} – {clock(b.end_time)}</span></Link><Badge status={b.status} /></li>)}</ul>
            : <Empty title="No bookings" />}
        </Card>
        <Card title="Recent payments" actions={<Link to="/receipts">All receipts</Link>}>
          {data.payments.length ? <ul className="list">{data.payments.map((p) => <li key={p.id}><Link to="/receipts"><strong>{money(p.amount)}</strong><span>{label(p.method)} · {dateTime(p.paid_at)}</span></Link><Badge status={p.status} /></li>)}</ul>
            : <Empty title="No payments yet" />}
        </Card>
      </div>
      {data.open_polls > 0 && <div className="banner info"><p><strong>{data.open_polls} poll(s)</strong> are waiting for your vote.</p><Link className="btn secondary sm" to="/polls">Vote now</Link></div>}

      {paying && <PayModal onClose={() => setPaying(false)} onDone={() => { setPaying(false); reload(); }} amount={dues.outstanding} />}
      {contacts && <EmergencyContacts onClose={() => setContacts(false)} />}
    </div>
  );
}

export default function Dashboard() {
  const { role } = useAuth();
  const state = useFetch(() => api.get("/dashboard/"), [], { interval: 30000 });
  if (role === "security") return <GatePage />;
  return (
    <Async state={state}>
      {(data) => {
        if (data.empty) return <Empty title="No society assigned" text="Ask the super administrator to give you access." />;
        if (data.role === "admin") return <AdminDashboard data={data} />;
        if (data.role === "committee") return <CommitteeDashboard data={data} reload={state.reload} />;
        return <ResidentDashboard data={data} reload={state.reload} />;
      }}
    </Async>
  );
}
