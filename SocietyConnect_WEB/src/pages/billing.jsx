import { useEffect, useState } from "react";
import { BellRing, CreditCard, Download, Eye, Plus, Printer } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { date, dateTime, label, money, month, today } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Badge, Button, Card, Empty, Modal, PageHeader, Pagination, Pills, StatCard } from "../ui/kit.jsx";
import { Form, FormModal } from "../ui/form.jsx";
import { DataTable, Filters, useListParams } from "./ResourcePage.jsx";
import { opts } from "../resources/config.jsx";

const METHODS = opts(["upi", "UPI"], "bank_transfer", "cash", "cheque");
const OPEN = ["pending", "overdue", "partially_paid"];

function loadCheckout() {
  return new Promise((resolve, reject) => {
    if (window.Razorpay) return resolve();
    const script = document.createElement("script");
    script.src = "https://checkout.razorpay.com/v1/checkout.js";
    script.onload = resolve;
    script.onerror = () => reject(new Error("Could not load the Razorpay checkout. Check your connection."));
    document.body.appendChild(script);
    return undefined;
  });
}

const manualFields = (isAdmin) => [
  ...(isAdmin ? [{ name: "flat_id", label: "Flat", type: "lookup", lookup: "flats", required: true }] : []),
  { name: "amount", label: "Amount", type: "money", required: true, min: 1 },
  { name: "method", label: "Payment method", type: "select", options: METHODS, required: true, default: "upi" },
  { name: "reference_no", label: "Reference number", help: "UTR, cheque or transaction number. Optional for cash.", required: false },
  { name: "paid_at", label: "Paid on", type: "datetime" },
  { name: "proof_file_id", label: "Proof (screenshot or photo)", type: "file", full: true },
  { name: "notes", label: "Notes", type: "textarea" },
  ...(isAdmin ? [{ name: "approve_now", label: "Approve immediately and issue a receipt", type: "checkbox", full: true }] : []),
];

export function RecordPaymentModal({ onClose, onDone }) {
  const feedback = useFeedback();
  return (
    <FormModal title="Record payment" wide fields={manualFields(true)} submitLabel="Record payment" onClose={onClose}
      onSubmit={async (data) => {
        const result = await api.post("/payments/manual/", data);
        feedback.success(result.receipt_no ? `Receipt ${result.receipt_no} issued.` : "Payment recorded and waiting for approval.");
        onDone();
      }} />
  );
}

/** Online payment (Razorpay or the development simulator) or recording an offline payment. */
export function PayModal({ bill, amount, onClose, onDone }) {
  const feedback = useFeedback();
  const config = useFetch(() => api.get("/payments/config/"), []);
  const due = bill?.balance ?? amount;
  const [tab, setTab] = useState("online");
  const [value, setValue] = useState(due);
  const [order, setOrder] = useState(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const paid = (result) => { feedback.success(`Payment successful. Receipt ${result.receipt_no}.`); onDone(); };

  async function start(event) {
    event.preventDefault();
    setBusy(true);
    setError("");
    try {
      const created = await api.post("/payments/order/", { bill_id: bill?.id, flat_id: bill?.flat_id, amount: value });
      if (created.gateway === "simulated") { setOrder(created); setBusy(false); return; }
      await loadCheckout();
      const checkout = new window.Razorpay({
        key: created.key_id, order_id: created.order_id, amount: Math.round(created.amount * 100), currency: "INR",
        name: created.society_name, description: `Maintenance for flat ${created.flat_no}`,
        prefill: { name: created.payer.name, email: created.payer.email, contact: created.payer.phone },
        theme: { color: "#0c6e5f" },
        handler: async (response) => {
          try { paid(await api.post("/payments/verify/", response)); } catch (e) { setError(e.message); setBusy(false); }
        },
        modal: { ondismiss: () => setBusy(false) },
      });
      checkout.on("payment.failed", (r) => {
        api.post("/payments/failed/", { order_id: created.order_id, reason: r.error?.description }).catch(() => {});
        setError(r.error?.description || "The payment failed.");
      });
      checkout.open();
    } catch (e) {
      setError(e.message);
      setBusy(false);
    }
  }

  async function simulate(outcome) {
    setBusy(true);
    setError("");
    try {
      const result = await api.post("/payments/simulate/", { order_id: order.order_id, outcome });
      if (outcome === "success") paid(result);
      else { setOrder(null); setError("The payment was declined. No amount was deducted."); }
    } catch (e) { setError(e.message); }
    setBusy(false);
  }

  return (
    <Modal title={bill ? `Pay bill ${bill.bill_no}` : "Pay maintenance"} onClose={onClose}>
      {!order && <Pills options={[["online", "Pay online"], ["offline", "Already paid"]]} value={tab} onChange={setTab} />}
      {order ? (
        <div className="simulator">
          <p className="badge warning">Test gateway (simulated)</p>
          <p>Paying <strong>{money(order.amount)}</strong> for flat {order.flat_no}.</p>
          <p className="muted small">No Razorpay keys are configured, so no real money moves. Add test keys in the API <code>.env</code> to use the Razorpay checkout.</p>
          <div className="modal-actions">
            <Button variant="outline-danger" disabled={busy} onClick={() => simulate("failure")}>Simulate failure</Button>
            <Button loading={busy} onClick={() => simulate("success")}>Simulate successful payment</Button>
          </div>
        </div>
      ) : tab === "online" ? (
        <form onSubmit={start}>
          <label className="field"><span>Amount to pay (due {money(due)})</span>
            <input type="number" min="1" max={due} step="0.01" required value={value} onChange={(e) => setValue(e.target.value)} />
          </label>
          {config.data?.gateway === "disabled" && <p className="form-error">Online payment is not configured. Use “Already paid”.</p>}
          {error && <p className="form-error" role="alert">{error}</p>}
          <div className="modal-actions">
            <Button variant="secondary" onClick={onClose}>Cancel</Button>
            <Button type="submit" icon={CreditCard} loading={busy} disabled={config.data?.gateway === "disabled"}>Continue to payment</Button>
          </div>
        </form>
      ) : (
        <Form fields={manualFields(false).map((f) => (f.name === "amount" ? { ...f, default: due } : f))} submitLabel="Send for approval" onCancel={onClose}
          onSubmit={async (data) => {
            await api.post("/payments/manual/", { ...data, bill_id: bill?.id, flat_id: bill?.flat_id });
            feedback.success("Payment sent for approval. You will be notified.");
            onDone();
          }} />
      )}
    </Modal>
  );
}

export function GenerateBillsModal({ onClose, onDone }) {
  const { lookups } = useAuth();
  const feedback = useFeedback();
  const variable = lookups.billing_heads.filter((h) => h.charge_type === "variable");
  const nextDue = new Date(new Date().getFullYear(), new Date().getMonth() + 1, 10);
  const fields = [
    { name: "period_month", label: "Billing month", type: "month", required: true, default: today().slice(0, 7) },
    { name: "due_date", label: "Due date", type: "date", required: true, default: `${nextDue.getFullYear()}-${String(nextDue.getMonth() + 1).padStart(2, "0")}-10` },
    { name: "building_id", label: "Building", type: "lookup", lookup: "buildings", emptyLabel: "All buildings", full: true },
    ...variable.map((h) => ({ name: `v${h.id}`, label: `${h.label} this month`, type: "money", help: `Leave empty to use ${money(h.amount)} (or the flat specific charge).` })),
  ];
  return (
    <FormModal title="Generate monthly bills" wide fields={fields} submitLabel="Generate bills" onClose={onClose}
      intro={<p className="muted">Bills are created for flats that do not yet have one for the month. Advance credit is adjusted automatically.</p>}
      onSubmit={async (data) => {
        const result = await api.post("/billing/generate/", {
          period_month: `${data.period_month}-01`, due_date: data.due_date, building_id: data.building_id || null,
          variable: variable.filter((h) => data[`v${h.id}`]).map((h) => ({ billing_head_id: h.id, amount: data[`v${h.id}`] })),
        });
        feedback.success(`${result.bills_created} bills generated for ${money(result.total_amount)}.`);
        onDone();
      }} />
  );
}

function BillModal({ id, onClose }) {
  const state = useFetch(() => api.get(`/billing/bills/${id}/`), [id]);
  return (
    <Modal title="Maintenance bill" onClose={onClose}>
      <Async state={state}>
        {(b) => (
          <>
            <div className="row between"><div><strong>{b.bill_no}</strong><p className="muted small">Flat {b.flat_no} · {month(b.period_month)} · due {date(b.due_date)}</p></div><Badge status={b.status} /></div>
            <table className="simple">
              <tbody>
                {b.items.map((i) => <tr key={i.description}><td>{i.description}</td><td className="num">{money(i.amount)}</td></tr>)}
                {b.late_fee > 0 && <tr><td>Late payment penalty</td><td className="num">{money(b.late_fee)}</td></tr>}
                <tr className="total"><td>Total</td><td className="num">{money(b.total_amount)}</td></tr>
                <tr><td>Paid</td><td className="num">{money(b.paid_amount)}</td></tr>
                <tr className="total"><td>Balance</td><td className="num">{money(b.balance)}</td></tr>
              </tbody>
            </table>
            {b.payments.length > 0 && <><h4>Payments</h4><ul className="list">{b.payments.map((p) => <li key={p.payment_id}><div><strong>{p.receipt_no}</strong><span>{label(p.method)} · {date(p.paid_at)}</span></div><b>{money(p.amount)}</b></li>)}</ul></>}
          </>
        )}
      </Async>
    </Modal>
  );
}

export function BillsPage() {
  const { role, myFlats, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const isAdmin = role === "admin";
  const [params, update] = useListParams();
  const [view, setView] = useState(null);
  const [pay, setPay] = useState(null);
  const [generate, setGenerate] = useState(false);
  const state = useFetch(() => api.list("bills", { ...params, page_size: 15 }), [JSON.stringify(params)]);
  const done = () => { setPay(null); setGenerate(false); state.reload(); refreshBadges(); };

  async function act(row, action, question, success) {
    if (await feedback.confirm(question) && await feedback.run(() => api.post(`/billing/bills/${row.id}/${action}/`), success)) state.reload();
  }
  async function remind(billId) {
    const ok = billId || await feedback.confirm({ title: "Send payment reminders", message: "Residents with unpaid bills are notified (at most once a day).", action: "Send" });
    if (!ok) return;
    const result = await feedback.run(() => api.post("/billing/reminders/", billId ? { bill_id: billId } : {}));
    if (result) { feedback.success(`${result.reminded} reminder(s) sent.`); state.reload(); }
  }

  const columns = [
    { key: "bill_no", label: "Bill", render: (r) => <><strong>{r.bill_no}</strong><span className="sub">{month(r.period_month)}</span></> },
    { key: "flat_no", label: "Flat", sort: true, render: (r) => <><strong>{r.flat_no}</strong><span className="sub">{r.resident_name}</span></> },
    { key: "due_date", label: "Due date", sort: true, render: (r) => date(r.due_date) },
    { key: "total_amount", label: "Total", type: "money", sort: true, render: (r) => <>{money(r.total_amount)}{r.late_fee > 0 && <span className="sub">incl. late fee {money(r.late_fee)}</span>}</> },
    { key: "paid_amount", label: "Paid", type: "money", render: (r) => money(r.paid_amount) },
    { key: "balance", label: "Balance", type: "money", sort: true, render: (r) => (r.status === "cancelled" ? "-" : <strong>{money(r.balance)}</strong>) },
    { key: "status", label: "Status", render: (r) => <Badge status={r.status} /> },
  ];

  return (
    <>
      <PageHeader crumb="Billing and finance" title="Maintenance bills" subtitle={isAdmin ? "Monitor paid, unpaid and overdue bills." : "Your monthly maintenance bills and dues."}>
        <Button variant="secondary" icon={Download} onClick={() => feedback.run(() => api.download("/resources/bills/export/", "bills.csv", params))}>Export</Button>
        {isAdmin && <Button variant="secondary" icon={BellRing} onClick={() => remind()}>Send reminders</Button>}
        {isAdmin && <Button icon={Plus} onClick={() => setGenerate(true)}>Generate bills</Button>}
      </PageHeader>
      <Card className="flush">
        <Filters params={params} update={update} dateLabel="Month" filters={[
          { key: "status", label: "Status", options: [["pending,overdue,partially_paid", "All unpaid"], ...opts("pending", "overdue", "partially_paid", "paid", "cancelled")] },
          { key: "building_id", label: "Building", lookup: "buildings" }, { key: "flat_id", label: "Flat", lookup: "flats" }]} />
        <Async state={state}>
          {(data) => data.items.length ? (
            <>
              <DataTable columns={columns} rows={data.items} sort={params.sort} onSort={(sort) => update({ sort })} actions={(row) => (
                <>
                  <Button variant="ghost" size="sm" icon={Eye} title="View" aria-label="View bill" onClick={() => setView(row.id)} />
                  {OPEN.includes(row.status) && !isAdmin && myFlats.some((f) => f.id === row.flat_id) && <Button size="sm" onClick={() => setPay(row)}>Pay</Button>}
                  {isAdmin && OPEN.includes(row.status) && <Button variant="ghost" size="sm" icon={BellRing} title="Send reminder" aria-label="Send reminder" onClick={() => remind(row.id)} />}
                  {isAdmin && OPEN.includes(row.status) && row.late_fee > 0 && <Button variant="ghost" size="sm" onClick={() => act(row, "waive", { title: "Waive late fee", message: `Remove the unpaid late fee on ${row.bill_no}?` }, "Late fee waived.")}>Waive fee</Button>}
                  {isAdmin && OPEN.includes(row.status) && row.paid_amount === 0 && <Button variant="ghost" size="sm" className="danger-text" onClick={() => act(row, "cancel", { title: "Cancel bill", message: `${row.bill_no} will be cancelled.`, danger: true, action: "Cancel bill" }, "Bill cancelled.")}>Cancel</Button>}
                </>
              )} />
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
            </>
          ) : <Empty title="No bills found" />}
        </Async>
      </Card>
      {view && <BillModal id={view} onClose={() => setView(null)} />}
      {pay && <PayModal bill={pay} onClose={() => setPay(null)} onDone={done} />}
      {generate && <GenerateBillsModal onClose={() => setGenerate(false)} onDone={done} />}
    </>
  );
}

const TABS = { pending: { status: "pending_approval" }, approved: { status: "success" }, rejected: { status: "rejected" }, failed: { status: "failed" }, missing: { status: "pending_approval", has_proof: "false" }, all: {} };

export function ApprovalsPage() {
  const { refreshBadges } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const tab = TABS[params.tab] ? params.tab : "pending";
  const summary = useFetch(() => api.get("/payments/summary/"), []);
  const { tab: _tab, record, ...rest } = params;
  const state = useFetch(() => api.list("payments", { ...rest, ...TABS[tab], page_size: 15 }), [JSON.stringify(params)]);
  const [recording, setRecording] = useState(false);
  useEffect(() => { if (record) setRecording(true); }, [record]);
  const refresh = () => { state.reload(); summary.reload(); refreshBadges(); };

  async function decide(row, decision) {
    const answer = await feedback.confirm(decision === "approve"
      ? { title: "Approve payment", message: `${money(row.amount)} from flat ${row.flat_no}${row.has_proof ? "" : " has no proof attached"}. A receipt will be issued.`, action: "Approve" }
      : { title: "Reject payment", input: "Reason", action: "Reject", danger: true });
    if (!answer) return;
    if (await feedback.run(() => api.post(`/payments/${row.id}/${decision}/`, decision === "reject" ? { reason: answer } : {}), decision === "approve" ? "Payment approved." : "Payment rejected.")) refresh();
  }

  const columns = [
    { key: "flat_no", label: "Flat", sort: true, render: (r) => <strong>{r.flat_no}</strong> },
    { key: "paid_by", label: "Paid by", render: (r) => <><strong>{r.paid_by || "-"}</strong><span className="sub">{dateTime(r.paid_at)}</span></> },
    { key: "amount", label: "Amount", type: "money", sort: true, render: (r) => <strong>{money(r.amount)}</strong> },
    { key: "method", label: "Method", render: (r) => (r.method === "upi" ? "UPI" : label(r.method)) },
    { key: "reference_no", label: "Reference", render: (r) => r.reference_no || "-" },
    { key: "proof", label: "Proof", render: (r) => r.proof_url ? <a className="badge success" href={r.proof_url} target="_blank" rel="noreferrer">View proof</a>
      : r.method === "razorpay" ? <Badge tone="info">Gateway</Badge> : <Badge tone="danger">No proof</Badge> },
    { key: "status", label: "Status", render: (r) => <><Badge status={r.status}>{r.status === "success" ? "Approved" : undefined}</Badge>{r.rejection_reason && <span className="sub">{r.rejection_reason}</span>}</> },
  ];
  const s = summary.data;

  return (
    <>
      <PageHeader crumb="Billing and finance › Payment approvals" title="Payment approvals" subtitle="Review manually recorded payments before they are allocated to bills and receipted.">
        <Button variant="secondary" icon={Download} onClick={() => feedback.run(() => api.download("/resources/payments/export/", "payments.csv", { ...rest, ...TABS[tab] }))}>Export</Button>
        <Button icon={Plus} onClick={() => setRecording(true)}>Record payment</Button>
      </PageHeader>
      <div className="grid stats">
        <StatCard label="Pending approval" value={s?.pending ?? "…"} hint={s && `${money(s.pending_amount)} in total`} />
        <StatCard label="Missing proof" value={s?.missing_proof ?? "…"} hint="Payments without an attachment" />
        <StatCard label="Approved today" value={s?.approved_today ?? "…"} hint={s && `${money(s.approved_today_amount)} allocated`} />
        <StatCard label="Rejected this month" value={s?.rejected_month ?? "…"} hint="Reason recorded for each" />
      </div>
      <Card className="flush">
        <div className="card-tabs">
          <Pills value={tab} onChange={(value) => update({ tab: value, record: "" })} options={[["pending", `Pending${s ? ` (${s.pending})` : ""}`], ["approved", "Approved"], ["rejected", "Rejected"], ["failed", "Failed"], ["missing", `Missing proof${s ? ` (${s.missing_proof})` : ""}`], ["all", "All"]]} />
        </div>
        <Filters params={rest} update={update} dateLabel="Paid" filters={[{ key: "method", label: "Method", options: [...METHODS, ["razorpay", "Razorpay"]] }]} />
        <Async state={state}>
          {(data) => data.items.length ? (
            <>
              <DataTable columns={columns} rows={data.items} sort={params.sort} onSort={(sort) => update({ sort })} actions={(row) => row.status === "pending_approval" ? (
                <><Button variant="success" size="sm" onClick={() => decide(row, "approve")}>Approve</Button><Button variant="outline-danger" size="sm" onClick={() => decide(row, "reject")}>Reject</Button></>
              ) : row.receipt_no ? <Button variant="ghost" size="sm" icon={Download} onClick={() => feedback.run(() => api.download(`/payments/${row.id}/receipt/pdf/`, `${row.receipt_no}.pdf`))}>{row.receipt_no}</Button> : null} />
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
            </>
          ) : <Empty title="No payments here" />}
        </Async>
        <p className="card-note">Approved payments are allocated to the selected bill, then the oldest unpaid bill, and a receipt number is issued.</p>
      </Card>
      {recording && <RecordPaymentModal onClose={() => { setRecording(false); update({ record: "" }); }} onDone={() => { setRecording(false); update({ record: "" }); refresh(); }} />}
    </>
  );
}

function ReceiptModal({ id, onClose }) {
  const feedback = useFeedback();
  const state = useFetch(() => api.get(`/payments/${id}/receipt/`), [id]);
  return (
    <Modal title="Payment receipt" onClose={onClose}>
      <Async state={state}>
        {(r) => (
          <div className="printable">
            <div className="center"><h3>{r.society.name}</h3><p className="muted small">{[r.society.address, r.society.city, r.society.pincode].filter(Boolean).join(", ")}</p></div>
            <table className="simple"><tbody>
              {[["Receipt no.", r.receipt_no], ["Date", date(r.paid_at)], ["Flat", r.flat_no], ["Received from", r.paid_by], ["Method", label(r.method)], ["Reference", r.reference_no || "-"]]
                .map(([k, v]) => <tr key={k}><td>{k}</td><td className="num">{v}</td></tr>)}
              <tr className="total"><td>Amount received</td><td className="num">{money(r.amount)}</td></tr>
            </tbody></table>
            {r.allocations.length > 0 && <><h4>Adjusted against</h4><table className="simple"><tbody>{r.allocations.map((a) => <tr key={a.bill_no}><td>{a.bill_no} ({a.period})</td><td className="num">{money(a.amount)}</td></tr>)}</tbody></table></>}
            <div className="modal-actions no-print">
              <Button variant="secondary" icon={Printer} onClick={() => window.print()}>Print</Button>
              <Button icon={Download} onClick={() => feedback.run(() => api.download(`/payments/${id}/receipt/pdf/`, `${r.receipt_no}.pdf`))}>Download PDF</Button>
            </div>
          </div>
        )}
      </Async>
    </Modal>
  );
}

export function ReceiptsPage() {
  const { role, myFlats, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const tab = params.tab === "all" ? "all" : "receipts";
  const { tab: _tab, ...rest } = params;
  const entity = tab === "all" ? "payments" : "receipts";
  const state = useFetch(() => api.list(entity, { ...rest, page_size: 15 }), [JSON.stringify(params)]);
  const [view, setView] = useState(null);
  const [paying, setPaying] = useState(false);
  const dues = useFetch(() => (role === "admin" || !myFlats.length ? Promise.resolve(null) : api.get("/billing/ledger/")), [myFlats.length]);

  const columns = [
    { key: "receipt_no", label: "Receipt", render: (r) => <><strong>{r.receipt_no || "-"}</strong><span className="sub">{dateTime(r.paid_at)}</span></> },
    { key: "flat_no", label: "Flat", sort: true },
    { key: "paid_by", label: "Paid by" },
    { key: "amount", label: "Amount", type: "money", sort: true, render: (r) => <strong>{money(r.amount)}</strong> },
    { key: "method", label: "Method", render: (r) => <>{label(r.method)}<span className="sub">{r.reference_no}</span></> },
    { key: "status", label: "Status", render: (r) => <><Badge status={r.status} />{r.rejection_reason && <span className="sub">{r.rejection_reason}</span>}</> },
  ];

  return (
    <>
      <PageHeader crumb="Billing and finance" title="Receipts and payments" subtitle="Payment history and downloadable receipts.">
        <Button variant="secondary" icon={Download} onClick={() => feedback.run(() => api.download(`/resources/${entity}/export/`, `${entity}.csv`, rest))}>Export</Button>
        {dues.data?.balance > 0 && <Button icon={CreditCard} onClick={() => setPaying(true)}>Pay {money(dues.data.balance)}</Button>}
      </PageHeader>
      <Card className="flush">
        <div className="card-tabs"><Pills value={tab} onChange={(value) => update({ tab: value === "all" ? "all" : "", status: "" })} options={[["receipts", "Receipts"], ["all", "All payments"]]} /></div>
        <Filters params={rest} update={update} dateLabel="Paid" filters={[
          { key: "method", label: "Method", options: [...METHODS, ["razorpay", "Razorpay"]] }, { key: "flat_id", label: "Flat", lookup: "flats" },
          ...(tab === "all" ? [{ key: "status", label: "Status", options: opts(["success", "Success"], "pending_approval", "failed", "rejected", "created") }] : [])]} />
        <Async state={state}>
          {(data) => data.items.length ? (
            <>
              <DataTable columns={columns} rows={data.items} sort={params.sort} onSort={(sort) => update({ sort })} actions={(row) => row.receipt_no ? (
                <><Button variant="ghost" size="sm" icon={Eye} onClick={() => setView(row.id)}>View</Button>
                  <Button variant="ghost" size="sm" icon={Download} aria-label="Download PDF" title="Download PDF" onClick={() => feedback.run(() => api.download(`/payments/${row.id}/receipt/pdf/`, `${row.receipt_no}.pdf`))} /></>
              ) : null} />
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
            </>
          ) : <Empty title="No payments yet" />}
        </Async>
      </Card>
      {view && <ReceiptModal id={view} onClose={() => setView(null)} />}
      {paying && <PayModal amount={dues.data.balance} onClose={() => setPaying(false)} onDone={() => { setPaying(false); state.reload(); dues.reload(); refreshBadges(); }} />}
    </>
  );
}

export function LedgerPage() {
  const { role, myFlats, lookups } = useAuth();
  const [params, update] = useListParams();
  const staff = ["admin", "committee"].includes(role);
  const choices = staff ? lookups.flats : lookups.my_flats;
  const flatId = params.flat || myFlats[0]?.id || (staff ? choices[0]?.id : "");
  const state = useFetch(() => (flatId ? api.get("/billing/ledger/", { flat_id: flatId }) : Promise.resolve(null)), [flatId]);

  return (
    <>
      <PageHeader crumb="Billing and finance" title="Flat ledger" subtitle="Every bill and payment with the running balance.">
        {choices.length > 1 && (
          <select value={flatId} onChange={(e) => update({ flat: e.target.value })} aria-label="Flat">
            {choices.map((f) => <option key={f.id} value={f.id}>{f.label}</option>)}
          </select>
        )}
        <Button variant="secondary" icon={Printer} onClick={() => window.print()}>Print</Button>
      </PageHeader>
      {!flatId ? <Card><Empty title="No flat linked to your account" /></Card> : (
        <Async state={state}>
          {(data) => (
            <div className="printable">
              <div className="grid stats">
                <StatCard label={`Flat ${data.flat.flat_no}`} value={data.flat.building_name} />
                <StatCard label="Total billed" value={money(data.total_debit)} />
                <StatCard label="Total paid" value={money(data.total_credit)} tone="success" />
                <StatCard label={data.balance < 0 ? "Advance credit" : "Balance due"} value={money(Math.abs(data.balance))} tone={data.balance > 0 ? "danger" : "success"} />
              </div>
              <Card className="flush">
                {data.entries.length ? (
                  <DataTable rows={data.entries.map((e, id) => ({ ...e, id }))} columns={[
                    { key: "date", label: "Date", render: (r) => date(r.date) }, { key: "particulars", label: "Particulars" },
                    { key: "debit", label: "Billed", type: "money", render: (r) => (r.debit ? money(r.debit) : "-") },
                    { key: "credit", label: "Paid", type: "money", render: (r) => (r.credit ? money(r.credit) : "-") },
                    { key: "balance", label: "Balance", type: "money", render: (r) => <strong>{money(r.balance)}</strong> }]} />
                ) : <Empty title="No entries yet" />}
              </Card>
            </div>
          )}
        </Async>
      )}
    </>
  );
}
