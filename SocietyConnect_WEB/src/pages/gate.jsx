// Mobile-first desk for security guards.
import { useEffect, useRef, useState } from "react";
import { Link } from "react-router-dom";
import { Phone, ScanLine } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useDebounced, useFetch } from "../lib/hooks.js";
import { clock, date, label, today } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Badge, Button, Empty, Modal, SearchBox } from "../ui/kit.jsx";
import { FormModal } from "../ui/form.jsx";
import { VisitorBadge, VisitorForm, useVisitorActions } from "./visitors.jsx";
import { EmergencyContacts } from "./dashboards.jsx";

function Scanner({ onResult, onClose }) {
  const [error, setError] = useState("");
  const done = useRef(false);
  useEffect(() => {
    let scanner;
    let stopped = false;
    const stop = () => scanner?.isScanning ? scanner.stop().catch(() => {}) : Promise.resolve();
    import("html5-qrcode").then(({ Html5Qrcode }) => {
      if (stopped) return;
      scanner = new Html5Qrcode("qr-reader");
      scanner.start({ facingMode: "environment" }, { fps: 10, qrbox: 230 }, (text) => {
        if (done.current) return;
        done.current = true;
        onResult(text);
      }, () => {}).then(() => { if (stopped) stop(); })
        .catch(() => setError("The camera is not available. Allow camera access, or type the code instead."));
    });
    return () => { stopped = true; stop(); };
  }, []); // eslint-disable-line react-hooks/exhaustive-deps
  return (
    <Modal title="Scan visitor pass" onClose={onClose}>
      <div id="qr-reader" />
      {error && <p className="form-error">{error}</p>}
    </Modal>
  );
}

function PassResult({ result, exitMode, onClose, onEntry, onExit, onHelper }) {
  const v = result.visitor;
  const h = result.helper;
  return (
    <Modal title="Pass check" onClose={onClose}>
      <div className={`banner ${result.valid || (exitMode && (v?.status === "inside" || h?.is_inside)) ? "success" : "danger"}`}><p><strong>{result.message}</strong></p></div>
      {v && <ul className="kv"><li><span>Visitor</span><strong>{v.name}</strong></li><li><span>Flat</span><strong>{v.flat_no} · {v.host_name}</strong></li><li><span>Purpose</span><strong>{v.purpose}</strong></li><li><span>Status</span><VisitorBadge status={v.status} /></li></ul>}
      {h && <ul className="kv"><li><span>Helper</span><strong>{h.full_name} ({label(h.helper_type)})</strong></li><li><span>Flats</span><strong>{h.flat_nos || "-"}</strong></li><li><span>Currently</span><strong>{h.is_inside ? "Inside" : "Outside"}</strong></li></ul>}
      <div className="modal-actions">
        <Button variant="secondary" onClick={onClose}>Close</Button>
        {v && result.valid && <Button variant="success" onClick={() => onEntry(v)}>Allow entry</Button>}
        {v?.status === "inside" && <Button onClick={() => onExit(v)}>Check out</Button>}
        {h && !h.is_inside && result.valid && <Button variant="success" onClick={() => onHelper(h, "entry")}>Record entry</Button>}
        {h?.is_inside && <Button onClick={() => onHelper(h, "exit")}>Record exit</Button>}
      </div>
    </Modal>
  );
}

function VisitorDesk({ data, reload }) {
  const { lookups } = useAuth();
  const feedback = useFeedback();
  const actions = useVisitorActions(reload);
  const [mode, setMode] = useState("entry");
  const [unit, setUnit] = useState("");
  const [code, setCode] = useState("");
  const [scan, setScan] = useState(false);
  const [result, setResult] = useState(null);
  const [register, setRegister] = useState(null);
  const [otpFor, setOtpFor] = useState(null);

  const clear = () => { setUnit(""); setCode(""); };
  const flat = lookups.flats.find((f) => f.label.toUpperCase() === unit.trim().toUpperCase());

  async function verify(value) {
    const response = await feedback.run(() => api.post("/visitors/verify/", { code: value }));
    if (response) setResult(response);
  }
  function next(event) {
    event.preventDefault();
    if (code.trim()) return verify(code.trim());
    if (mode === "entry") {
      if (!flat) return feedback.error(unit ? `Flat ${unit} was not found.` : "Enter a unit number or a visitor code.");
      return setRegister({ flatId: flat.id });
    }
    return feedback.error("Enter the visitor code, or check out from the list below.");
  }
  const finish = (action) => async (item) => { await action(item); setResult(null); clear(); };
  async function helper(h, action) {
    if (await feedback.run(() => api.post(`/helpers/${h.id}/${action}/`), `${h.full_name}: ${action} recorded.`)) { setResult(null); clear(); reload(); }
  }

  const queue = data.queue.filter((v) => (mode === "exit" ? v.status === "inside" : true) && (!unit || v.flat_no.toUpperCase().includes(unit.trim().toUpperCase())));

  return (
    <>
      <div className="segmented">
        <button type="button" className={mode === "entry" ? "on" : ""} onClick={() => setMode("entry")}>Entry</button>
        <button type="button" className={mode === "exit" ? "on" : ""} onClick={() => setMode("exit")}>Exit</button>
      </div>
      <form className="card gate-form" onSubmit={next}>
        <label className="field"><span>Unit number</span>
          <input value={unit} onChange={(e) => setUnit(e.target.value)} placeholder="e.g. B-204" list="flat-list" autoCapitalize="characters" />
        </label>
        <datalist id="flat-list">{lookups.flats.map((f) => <option key={f.id} value={f.label} />)}</datalist>
        <p className="center muted">or scan a visitor pass</p>
        <div className="row">
          <input value={code} onChange={(e) => setCode(e.target.value)} placeholder="Visitor code or 6-digit OTP" aria-label="Visitor code" />
          <button type="button" className="scan-btn" onClick={() => setScan(true)} aria-label="Scan QR code"><ScanLine size={26} /></button>
        </div>
        <div className="gate-buttons">
          <button type="button" className="btn danger" onClick={clear}>Clear</button>
          <button type="submit" className="btn primary">Next</button>
        </div>
      </form>

      <div className="section-head"><h2 className="section-title">{mode === "exit" ? "Inside now" : "Queue"}</h2><span className="muted">{data.visitors_today} entries today</span></div>
      {queue.length ? (
        <div className="stack">
          {queue.map((v) => (
            <article className="card queue-item" key={v.id}>
              <div className="grow">
                <strong>{v.name}, {v.purpose.toLowerCase()}</strong>
                <span>{v.flat_no} · {clock(v.entry_at || v.expected_at || v.created_at)}{v.vehicle_no ? ` · ${v.vehicle_no}` : ""}</span>
              </div>
              <VisitorBadge status={v.status} />
              {["pending", "approved", "pre_approved", "inside"].includes(v.status) && (
                <div className="queue-actions">
                  {v.status === "pending" && <><Button size="sm" variant="secondary" onClick={() => actions.decide(v, "approved")}>Resident approved</Button><Button size="sm" variant="outline-danger" onClick={() => actions.decide(v, "rejected")}>Rejected</Button></>}
                  {v.status === "pre_approved" && <Button size="sm" variant="secondary" onClick={() => setOtpFor(v)}>Verify OTP</Button>}
                  {["approved", "pre_approved"].includes(v.status) && <Button size="sm" variant="success" onClick={() => actions.entry(v)}>Allow entry</Button>}
                  {v.status === "inside" && <Button size="sm" onClick={() => actions.exit(v)}>Check out</Button>}
                </div>
              )}
            </article>
          ))}
        </div>
      ) : <div className="card"><Empty title={mode === "exit" ? "Nobody is waiting to leave" : "The queue is empty"} /></div>}

      {scan && <Scanner onClose={() => setScan(false)} onResult={(text) => { setScan(false); setCode(text); verify(text); }} />}
      {result && <PassResult result={result} exitMode={mode === "exit"} onClose={() => setResult(null)} onEntry={finish(actions.entry)} onExit={finish(actions.exit)} onHelper={helper} />}
      {register && <VisitorForm flatId={register.flatId} onClose={() => setRegister(null)} onDone={() => { setRegister(null); clear(); reload(); }} />}
      {otpFor && (
        <FormModal title={`Verify ${otpFor.name}`} submitLabel="Verify" onClose={() => setOtpFor(null)}
          fields={[{ name: "code", label: "6-digit code told by the visitor", required: true, maxLength: 6, full: true }]}
          onSubmit={async (values) => {
            const response = await api.post("/visitors/verify/", { code: values.code, visitor_id: otpFor.id });
            if (!response.valid) throw new Error(response.message);
            setOtpFor(null);
            setResult(response);
          }} />
      )}
    </>
  );
}

function StaffDesk({ onChange }) {
  const feedback = useFeedback();
  const state = useFetch(() => api.get("/attendance/"), []);
  const helpers = useFetch(() => api.list("helpers", { status: "active", page_size: 100 }), []);
  const now = () => new Date().toTimeString().slice(0, 5);
  async function mark(row, body, message) {
    if (await feedback.run(() => api.post("/attendance/", { staff_id: row.staff_id, attendance_date: today(), ...body }), message)) { state.reload(); onChange(); }
  }
  async function helper(h, action) {
    if (await feedback.run(() => api.post(`/helpers/${h.id}/${action}/`), `${h.full_name}: ${action} recorded.`)) { helpers.reload(); onChange(); }
  }
  return (
    <>
      <h2 className="section-title">Society staff</h2>
      <Async state={state}>
        {(rows) => rows.length ? <div className="stack">{rows.map((r) => (
          <article className="card queue-item" key={r.staff_id}>
            <div className="grow"><strong>{r.full_name}</strong><span>{label(r.staff_role)}{r.check_in ? ` · in ${clock(r.check_in)}` : ""}{r.check_out ? ` · out ${clock(r.check_out)}` : ""}</span></div>
            {r.check_out ? <Badge tone="neutral">Left</Badge> : r.check_in
              ? <Button size="sm" onClick={() => mark(r, { check_out: now() }, `${r.full_name} checked out.`)}>Check out</Button>
              : <Button size="sm" variant="success" onClick={() => mark(r, { status: "present", check_in: now() }, `${r.full_name} checked in.`)}>Check in</Button>}
          </article>))}</div> : <div className="card"><Empty title="No staff registered" /></div>}
      </Async>
      <div className="section-head"><h2 className="section-title">Domestic help</h2><Link to="/helpers">Register helper</Link></div>
      <Async state={helpers}>
        {(data) => data.items.length ? <div className="stack">{data.items.map((h) => (
          <article className="card queue-item" key={h.id}>
            <div className="grow"><strong>{h.full_name}</strong><span>{label(h.helper_type)} · {h.flat_nos || "no approved flat"}</span></div>
            {h.is_inside ? <Button size="sm" onClick={() => helper(h, "exit")}>Exit</Button>
              : <Button size="sm" variant="success" disabled={!h.flat_nos} onClick={() => helper(h, "entry")}>Entry</Button>}
          </article>))}</div> : <div className="card"><Empty title="No domestic helpers" /></div>}
      </Async>
    </>
  );
}

function ShiftingDesk() {
  const feedback = useFeedback();
  const state = useFetch(() => api.list("shifting", { status: "requested,approved", sort: "move_date", page_size: 50 }), []);
  const [adding, setAdding] = useState(false);
  async function complete(row) {
    if (await feedback.run(() => api.update("shifting", row.id, { status: "completed" }), "Shifting marked completed.")) state.reload();
  }
  return (
    <>
      <div className="section-head"><h2 className="section-title">Upcoming shifting</h2><Button size="sm" onClick={() => setAdding(true)}>Record shifting</Button></div>
      <Async state={state}>
        {(data) => data.items.length ? <div className="stack">{data.items.map((r) => (
          <article className="card queue-item" key={r.id}>
            <div className="grow"><strong>{r.flat_no} · {label(r.move_type)}</strong><span>{date(r.move_date)} · {r.contact_name}{r.vehicle_no ? ` · ${r.vehicle_no}` : ""}</span></div>
            <Badge status={r.status} /><Button size="sm" variant="success" onClick={() => complete(r)}>Completed</Button>
          </article>))}</div> : <div className="card"><Empty title="No upcoming shifting" /></div>}
      </Async>
      {adding && (
        <FormModal title="Record shifting" onClose={() => setAdding(false)} fields={[
          { name: "flat_id", label: "Flat", type: "lookup", lookup: "flats", required: true },
          { name: "move_type", label: "Type", type: "select", options: [["move_in", "Move in"], ["move_out", "Move out"]], required: true },
          { name: "move_date", label: "Date", type: "date", required: true, default: today() }, { name: "contact_name", label: "Contact person", required: true },
          { name: "contact_phone", label: "Phone", type: "tel" }, { name: "vehicle_no", label: "Vehicle number" }, { name: "notes", label: "Notes", type: "textarea" }]}
          onSubmit={async (data) => { await api.create("shifting", data); setAdding(false); feedback.success("Shifting recorded."); state.reload(); }} />
      )}
    </>
  );
}

function Directory() {
  const [text, setText] = useState("");
  const [contacts, setContacts] = useState(false);
  const search = useDebounced(text);
  const state = useFetch(() => api.get("/directory/", { search }), [search]);
  return (
    <>
      <div className="row"><div className="grow"><SearchBox value={text} onChange={setText} placeholder="Search flat or name" /></div><Button variant="danger" icon={Phone} onClick={() => setContacts(true)}>Emergency</Button></div>
      <Async state={state}>
        {(rows) => rows.length ? <div className="stack">{rows.map((r) => (
          <article className="card queue-item" key={r.id}><div className="grow"><strong>{r.flat_no} · {r.full_name}</strong><span>{label(r.resident_type)} · {r.phone || "no phone"}</span></div></article>
        ))}</div> : <div className="card"><Empty title="No residents found" /></div>}
      </Async>
      {contacts && <EmergencyContacts onClose={() => setContacts(false)} />}
    </>
  );
}

export default function GatePage() {
  const { user, society, badges } = useAuth();
  const [tab, setTab] = useState("visitor");
  // administrators opening the desk receive their own dashboard shape, so ask for the gate data explicitly
  const gate = useFetch(async () => {
    const data = await api.get("/dashboard/");
    if (data.role === "security") return data;
    const [stats, queue] = await Promise.all([api.get("/visitors/stats/"), api.list("visitors", { status: "pending,approved,pre_approved,inside", page_size: 40 })]);
    return { visitors_today: stats.today, inside: stats.inside, pending: stats.pending, staff_in: "-", queue: queue.items, active_alerts: 0 };
  }, [], { interval: 10000 });
  const reload = gate.reload;

  return (
    <div className="gate">
      <header className="gate-head">
        <div><h1>Main gate</h1><p>{society?.name} · {user.role === "security" ? "Guard" : "Desk"}: {user.full_name}</p></div>
        <span>{new Date().toLocaleDateString("en-IN", { weekday: "short", day: "numeric", month: "short" })}</span>
      </header>
      <div className="gate-tabs" role="tablist">
        {[["visitor", "Visitor"], ["staff", "Staff"], ["shifting", "Shifting"], ["directory", "Directory"]].map(([key, text]) => (
          <button type="button" role="tab" key={key} aria-selected={tab === key} className={tab === key ? "on" : ""} onClick={() => setTab(key)}>{text}</button>
        ))}
      </div>
      <div className="gate-body">
        {badges.alerts > 0 && <div className="banner danger"><p><strong>{badges.alerts} SOS alert(s) active</strong></p><Link className="btn danger sm" to="/sos">Respond</Link></div>}
        {tab === "visitor" && <Async state={gate}>{(data) => <VisitorDesk data={data} reload={reload} />}</Async>}
        {tab === "staff" && <StaffDesk onChange={reload} />}
        {tab === "shifting" && <ShiftingDesk />}
        {tab === "directory" && <Directory />}
      </div>
      {gate.data && (
        <footer className="gate-foot">
          <div><strong>{gate.data.visitors_today}</strong><span>Visitors today</span></div>
          <div><strong>{gate.data.pending}</strong><span>Pending</span></div>
          <div><strong>{gate.data.inside}</strong><span>Inside now</span></div>
          <div><strong>{gate.data.staff_in}</strong><span>Staff in</span></div>
        </footer>
      )}
    </div>
  );
}
