import { useState } from "react";
import { CalendarCheck, Clock, MapPin, Pencil, Plus, Trash2, Users } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { clock, date, label, money, today } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Badge, Button, Card, Empty, Modal, PageHeader, Pagination, Pills } from "../ui/kit.jsx";
import { FormModal } from "../ui/form.jsx";
import { opts } from "../resources/config.jsx";
import { DataTable, Filters, useListParams } from "./ResourcePage.jsx";

const TYPES = opts("clubhouse", "gym", "swimming_pool", "party_hall", "sports_court", "community_space");

const AMENITY_FIELDS = [
  { name: "name", label: "Name", required: true },
  { name: "amenity_type", label: "Type", type: "select", options: TYPES, required: true },
  { name: "location", label: "Location" },
  { name: "capacity", label: "Capacity (people per slot)", type: "number", min: 1, required: true, default: 10 },
  { name: "open_time", label: "Opens", type: "time", default: "06:00" },
  { name: "close_time", label: "Closes", type: "time", default: "22:00" },
  { name: "slot_minutes", label: "Slot length (minutes)", type: "number", min: 15, max: 720, default: 60 },
  { name: "fee_per_slot", label: "Fee per slot", type: "money", default: 0 },
  { name: "max_advance_days", label: "Book up to (days ahead)", type: "number", min: 1, default: 30 },
  { name: "cancel_before_hours", label: "Cancel at least (hours before)", type: "number", min: 0, default: 4 },
  { name: "max_bookings_per_month", label: "Bookings per flat per month", type: "number", min: 1, default: 10 },
  { name: "is_exclusive", label: "One booking per slot (exclusive use)", type: "checkbox" },
  { name: "requires_approval", label: "Bookings need approval", type: "checkbox" },
  { name: "is_active", label: "Available for booking", type: "checkbox", default: true },
  { name: "description", label: "Description and rules", type: "textarea" },
];

function BookingModal({ amenity, onClose, onDone }) {
  const { role, myFlats, lookups } = useAuth();
  const feedback = useFeedback();
  const [day, setDay] = useState(today(1));
  const [range, setRange] = useState([]); // selected slot indexes
  const [guests, setGuests] = useState(1);
  const [flat, setFlat] = useState(myFlats[0]?.id || "");
  const [notes, setNotes] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const state = useFetch(() => api.get(`/amenities/${amenity.id}/availability/`, { date: day }), [amenity.id, day]);
  const slots = state.data?.slots || [];
  const days = Array.from({ length: Math.min(14, amenity.max_advance_days + 1) }, (_, i) => today(i));
  const choose = (value) => { setDay(value); setRange([]); setError(""); };

  function toggle(index) {
    setError("");
    setRange((current) => {
      if (!current.length) return [index];
      if (current.includes(index)) return current.filter((i) => i === current[0] && i !== index);
      const [first, last] = [Math.min(...current, index), Math.max(...current, index)];
      const span = Array.from({ length: last - first + 1 }, (_, i) => first + i);
      return span.every((i) => slots[i].remaining > 0 && !slots[i].past) ? span : [index];
    });
  }

  async function submit(event) {
    event.preventDefault();
    setBusy(true);
    setError("");
    try {
      const result = await api.post("/bookings/", {
        amenity_id: amenity.id, booking_date: day, start_time: slots[Math.min(...range)].start, end_time: slots[Math.max(...range)].end,
        guests, flat_id: flat || null, notes,
      });
      feedback.success(result.status === "pending" ? "Booking request sent for approval." : "Booking confirmed.");
      onDone();
    } catch (e) {
      setError(e.message);
      state.reload();
      setBusy(false);
    }
  }
  const fee = amenity.fee_per_slot * range.length;

  return (
    <Modal title={`Book ${amenity.name}`} onClose={onClose} wide>
      <form onSubmit={submit}>
        <div className="day-strip" role="listbox" aria-label="Date">
          {days.map((d) => {
            const parsed = new Date(`${d}T00:00:00`);
            return (
              <button type="button" key={d} className={d === day ? "on" : ""} onClick={() => choose(d)} aria-selected={d === day} role="option">
                <span>{parsed.toLocaleDateString("en-IN", { weekday: "short" })}</span><strong>{parsed.getDate()}</strong><span>{parsed.toLocaleDateString("en-IN", { month: "short" })}</span>
              </button>
            );
          })}
        </div>
        <label className="field inline"><span>Or pick a date</span><input type="date" value={day} min={today()} max={today(amenity.max_advance_days)} onChange={(e) => e.target.value && choose(e.target.value)} /></label>
        <p className="muted small">Select one slot, or two slots to book everything in between.</p>
        <Async state={state}>
          {() => (
            <div className="slots">
              {slots.map((s, i) => (
                <button type="button" key={s.start} disabled={s.past || s.remaining <= 0} className={`${range.includes(i) ? "on" : ""} ${s.mine ? "mine" : ""}`} onClick={() => toggle(i)}>
                  <strong>{clock(s.start)} – {clock(s.end)}</strong>
                  <span>{s.mine ? "Your booking" : s.past ? "Past" : s.remaining <= 0 ? "Booked" : amenity.is_exclusive ? "Free" : `${s.remaining} of ${amenity.capacity} left`}</span>
                </button>
              ))}
            </div>
          )}
        </Async>
        <div className="form-grid">
          {(role === "admin" || myFlats.length > 1) && (
            <label className="field"><span>Flat *</span>
              <select value={flat} onChange={(e) => setFlat(e.target.value)} required>
                <option value="">Select…</option>
                {(role === "admin" ? lookups.flats : lookups.my_flats).map((f) => <option key={f.id} value={f.id}>{f.label}</option>)}
              </select>
            </label>
          )}
          <label className="field"><span>Number of people</span><input type="number" min="1" max={amenity.capacity} value={guests} onChange={(e) => setGuests(e.target.value)} required /></label>
          <label className="field full"><span>Notes</span><input value={notes} onChange={(e) => setNotes(e.target.value)} maxLength={300} /></label>
        </div>
        <p className="muted small">{amenity.requires_approval ? "Requires approval. " : ""}Cancel at least {amenity.cancel_before_hours} hours before. {fee > 0 && <strong>Fee {money(fee)} is added to your next maintenance bill.</strong>}</p>
        {error && <p className="form-error" role="alert">{error}</p>}
        <div className="modal-actions">
          <Button variant="secondary" onClick={onClose}>Cancel</Button>
          <Button type="submit" loading={busy} disabled={!range.length}>{amenity.requires_approval && role !== "admin" ? "Request booking" : "Confirm booking"}</Button>
        </div>
      </form>
    </Modal>
  );
}

function Bookings() {
  const { role, can, myFlats, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const { tab: _t, ...rest } = params;
  const state = useFetch(() => api.list("bookings", { ...rest, page_size: 12 }), [JSON.stringify(params)]);

  async function act(row, action) {
    const answer = await feedback.confirm(action === "approve" ? { title: "Approve booking", message: `${row.amenity_name} on ${date(row.booking_date)} for flat ${row.flat_no}`, action: "Approve" }
      : { title: action === "reject" ? "Reject booking" : "Cancel booking", input: "Reason", optional: action === "cancel", danger: true, action: action === "reject" ? "Reject" : "Cancel booking" });
    if (!answer) return;
    const body = typeof answer === "string" ? { reason: answer.trim() } : {};
    if (await feedback.run(() => api.post(`/bookings/${row.id}/${action}/`, body), `Booking ${action === "approve" ? "approved" : action === "reject" ? "rejected" : "cancelled"}.`)) { state.reload(); refreshBadges(); }
  }

  return (
    <Card className="flush">
      <Filters params={rest} update={update} dateLabel="Date" filters={[{ key: "amenity_id", label: "Amenity", lookup: "amenities" },
        { key: "status", label: "Status", options: opts("pending", "approved", "rejected", "cancelled", "completed") }, { key: "flat_id", label: "Flat", lookup: "flats" }]} />
      <Async state={state}>
        {(data) => data.items.length ? (
          <>
            <DataTable rows={data.items} sort={params.sort} onSort={(sort) => update({ sort })} columns={[
              { key: "amenity_name", label: "Amenity", render: (r) => <><strong>{r.amenity_name}</strong><span className="sub">{label(r.amenity_type)}</span></> },
              { key: "booking_date", label: "Date", sort: true, render: (r) => <>{date(r.booking_date)}<span className="sub">{clock(r.start_time)} – {clock(r.end_time)}</span></> },
              { key: "flat_no", label: "Flat", render: (r) => <>{r.flat_no}<span className="sub">{r.booked_by}</span></> },
              { key: "guests", label: "People", type: "number" },
              { key: "fee", label: "Fee", type: "money", render: (r) => (r.fee ? <>{money(r.fee)}<span className="sub">{r.fee_paid ? "Billed" : "Not billed yet"}</span></> : "Free") },
              { key: "status", label: "Status", render: (r) => <><Badge status={r.status} />{r.cancel_reason && <span className="sub">{r.cancel_reason}</span>}</> },
            ]} actions={(r) => (
              <>
                {role === "admin" && r.status === "pending" && <><Button size="sm" variant="success" onClick={() => act(r, "approve")}>Approve</Button><Button size="sm" variant="outline-danger" onClick={() => act(r, "reject")}>Reject</Button></>}
                {["pending", "approved"].includes(r.status) && can("bookings") && (role === "admin" || myFlats.some((f) => f.id === r.flat_id)) && <Button size="sm" variant="ghost" className="danger-text" onClick={() => act(r, "cancel")}>Cancel</Button>}
              </>
            )} />
            <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
          </>
        ) : <Empty title="No bookings yet" />}
      </Async>
    </Card>
  );
}

export default function AmenitiesPage() {
  const { role, can, myFlats, refreshLookups, refreshBadges } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const tab = params.tab === "bookings" ? "bookings" : "amenities";
  const state = useFetch(() => api.list("amenities", { page_size: 100 }), []);
  const [booking, setBooking] = useState(null);
  const [editing, setEditing] = useState(null);
  const canBook = role === "admin" || (myFlats.length > 0 && role !== "security");
  const reload = () => { state.reload(); refreshLookups(); };

  async function remove(amenity) {
    if (await feedback.confirm({ title: `Delete ${amenity.name}?`, danger: true, action: "Delete" }) && await feedback.run(() => api.remove("amenities", amenity.id), "Amenity deleted.")) reload();
  }

  return (
    <>
      <PageHeader crumb="Operations" title="Amenities" subtitle="Check availability and book society facilities.">
        {can("amenities", "create") && <Button icon={Plus} onClick={() => setEditing({})}>Add amenity</Button>}
      </PageHeader>
      <Pills value={tab} onChange={(value) => update({ tab: value === "bookings" ? "bookings" : "", status: "", amenity_id: "" })} options={[["amenities", "Facilities"], ["bookings", role === "resident" ? "My bookings" : "Bookings"]]} />
      {tab === "bookings" ? <Bookings /> : (
        <Async state={state}>
          {(data) => data.items.length ? (
            <div className="grid cards">
              {data.items.map((a) => (
                <Card key={a.id} className="amenity">
                  <div className="row between"><h3>{a.name}</h3><Badge tone={a.is_active ? "success" : "neutral"}>{a.is_active ? label(a.amenity_type) : "Inactive"}</Badge></div>
                  <p className="muted">{a.description}</p>
                  <ul className="meta">
                    <li><MapPin size={15} />{a.location || "-"}</li>
                    <li><Clock size={15} />{clock(a.open_time)} – {clock(a.close_time)} · {a.slot_minutes} min slots</li>
                    <li><Users size={15} />{a.is_exclusive ? `Exclusive use, up to ${a.capacity}` : `Capacity ${a.capacity}`}</li>
                    <li><CalendarCheck size={15} />{a.fee_per_slot ? `${money(a.fee_per_slot)} per slot` : "Free"}{a.requires_approval ? " · approval needed" : ""}</li>
                  </ul>
                  <div className="row between">
                    {canBook && a.is_active ? <Button onClick={() => setBooking(a)}>Check availability</Button> : <span />}
                    <div className="row">
                      {can("amenities", "edit") && <Button variant="ghost" size="sm" icon={Pencil} aria-label="Edit" onClick={() => setEditing(a)} />}
                      {can("amenities", "delete") && <Button variant="ghost" size="sm" icon={Trash2} className="danger-text" aria-label="Delete" onClick={() => remove(a)} />}
                    </div>
                  </div>
                </Card>
              ))}
            </div>
          ) : <Card><Empty title="No amenities configured" /></Card>}
        </Async>
      )}
      {booking && <BookingModal amenity={booking} onClose={() => setBooking(null)} onDone={() => { setBooking(null); refreshBadges(); update({ tab: "bookings" }); }} />}
      {editing && (
        <FormModal title={editing.id ? `Edit ${editing.name}` : "Add amenity"} wide fields={AMENITY_FIELDS} record={editing.id ? editing : null} onClose={() => setEditing(null)}
          onSubmit={async (data) => {
            if (editing.id) await api.update("amenities", editing.id, data); else await api.create("amenities", data);
            setEditing(null); feedback.success("Amenity saved."); reload();
          }} />
      )}
    </>
  );
}
