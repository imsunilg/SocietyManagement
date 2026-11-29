// Notices, polls, events, marketplace, lost and found, protected messages and documents.
import { useEffect, useRef, useState } from "react";
import { Link } from "react-router-dom";
import { BellRing, CalendarDays, Download, FileText, Flag, MapPin, MessageSquare, Pencil, Plus, Send, Trash2, Users } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { ago, date, dateTime, label, money, today } from "../lib/format.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Avatar, Badge, Button, Card, Empty, Modal, PageHeader, Pagination, Pills } from "../ui/kit.jsx";
import { FormModal } from "../ui/form.jsx";
import { opts } from "../resources/config.jsx";
import { DataTable, Filters, useListParams } from "./ResourcePage.jsx";

/** Shared behaviour of card based pages: list, create / edit form, delete. */
function useBoard(entity, noun, pageSize = 12) {
  const { can, refreshLookups } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const { tab: _t, new: wantsNew, ...rest } = params;
  const state = useFetch(() => api.list(entity, { ...rest, page_size: pageSize }), [entity, JSON.stringify(params)]);
  const [editing, setEditing] = useState(null);
  useEffect(() => { if (wantsNew && can(entity, "create")) setEditing({}); }, [wantsNew]); // eslint-disable-line react-hooks/exhaustive-deps
  const close = () => { setEditing(null); if (wantsNew) update({ new: "" }); };
  return {
    params, rest, update, state, editing, setEditing, close, can: (action) => can(entity, action), feedback,
    async save(data) {
      if (editing.id) await api.update(entity, editing.id, data); else await api.create(entity, data);
      close(); feedback.success(editing.id ? "Changes saved." : `${noun} added.`); state.reload(); refreshLookups();
    },
    async remove(row) {
      if (await feedback.confirm({ title: `Delete ${noun.toLowerCase()}?`, message: row.title, danger: true, action: "Delete" })
        && await feedback.run(() => api.remove(entity, row.id), `${noun} deleted.`)) state.reload();
    },
    async act(action, message) { if (await feedback.run(action, message)) state.reload(); },
  };
}

function Tools({ board, row, children }) {
  return (
    <div className="row end">
      {children}
      {board.can("edit") && row._writable && <Button variant="ghost" size="sm" icon={Pencil} aria-label="Edit" title="Edit" onClick={() => board.setEditing(row)} />}
      {board.can("delete") && row._writable && <Button variant="ghost" size="sm" icon={Trash2} className="danger-text" aria-label="Delete" title="Delete" onClick={() => board.remove(row)} />}
    </div>
  );
}

function Board({ board, empty, render, wide }) {
  return (
    <Async state={board.state}>
      {(data) => data.items.length ? (
        <>
          <div className={wide ? "stack" : "grid cards"}>{data.items.map(render)}</div>
          <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => board.update({ page })} />
        </>
      ) : <Card><Empty title={empty} /></Card>}
    </Async>
  );
}

const IMAGE = ".jpg,.jpeg,.png,.webp";

// ------------------------------------------------------------ notices
const CATEGORIES = opts("general", "emergency", "festival", "water", "electricity", "maintenance");
const NOTICE_FIELDS = [
  { name: "title", label: "Title", required: true, full: true, maxLength: 150 },
  { name: "category", label: "Category", type: "select", options: CATEGORIES, required: true, default: "general" },
  { name: "priority", label: "Priority", type: "select", options: opts("normal", "important", "urgent"), default: "normal" },
  { name: "building_id", label: "Audience", type: "lookup", lookup: "buildings", emptyLabel: "All residents" },
  { name: "publish_at", label: "Publish at", type: "datetime", help: "Leave empty to publish now. A future time schedules the notice." },
  { name: "expires_at", label: "Hide after", type: "datetime" },
  { name: "body", label: "Message", type: "textarea", required: true, rows: 5 },
];

export function NoticesPage() {
  const board = useBoard("announcements", "Notice", 10);
  return (
    <div className="narrow wide">
      <PageHeader crumb="Community" title="Notice board" subtitle="Announcements, emergency alerts and shutdown notices.">
        {board.can("create") && <Button icon={Plus} onClick={() => board.setEditing({})}>Post notice</Button>}
      </PageHeader>
      <Card className="flush"><Filters params={board.rest} update={board.update} filters={[{ key: "category", label: "Category", options: CATEGORIES },
        { key: "priority", label: "Priority", options: opts("normal", "important", "urgent") },
        ...(board.can("edit") ? [{ key: "state", label: "State", options: opts("live", "scheduled", "expired") }] : [])]} /></Card>
      <Board board={board} wide empty="No notices" render={(n) => (
        <Card key={n.id} className={n.category === "emergency" ? "notice emergency" : "notice"}>
          <div className="row wrap"><Badge status={n.priority} /><Badge tone={n.category === "emergency" ? "danger" : "neutral"}>{label(n.category)}</Badge>
            {n.state !== "live" && <Badge status={n.state} />}<span className="muted small">{n.building_name || "All residents"}</span></div>
          <h3>{n.title}</h3>
          <p className="pre">{n.body}</p>
          <div className="row between"><span className="muted small">Published {dateTime(n.publish_at)}{n.author_name ? ` by ${n.author_name}` : ""}</span><Tools board={board} row={n} /></div>
        </Card>
      )} />
      {board.editing && <FormModal title={board.editing.id ? "Edit notice" : "Post notice"} wide fields={NOTICE_FIELDS} record={board.editing.id ? board.editing : null} onClose={board.close} onSubmit={board.save} submitLabel={board.editing.id ? "Save" : "Publish"} />}
    </div>
  );
}

// ------------------------------------------------------------ polls
function PollCard({ poll, board }) {
  const { role, user } = useAuth();
  const [choice, setChoice] = useState(null);
  const [turnout, setTurnout] = useState(null);
  const manager = role === "admin" || (role === "committee" && poll.created_by === user.id);
  const voted = poll.my_option_id !== null && poll.my_option_id !== undefined;
  const mayVote = poll.is_open && !voted && (poll.audience === "committee" ? role === "committee" : ["resident", "committee"].includes(role));
  const total = poll.options.reduce((sum, o) => sum + (o.votes || 0), 0);

  return (
    <Card className="poll">
      <div className="row wrap"><Badge tone={poll.is_open ? "success" : "neutral"}>{poll.is_open ? "Open" : "Closed"}</Badge>
        <Badge tone="info">{poll.audience === "all" ? "All residents" : poll.audience === "owners" ? "Owners" : "Committee decision"}</Badge>
        {poll.one_vote_per_flat && <Badge tone="neutral">One vote per flat</Badge>}</div>
      <h3>{poll.title}</h3>
      {poll.description && <p className="muted">{poll.description}</p>}
      <div className="poll-options">
        {poll.options.map((o) => {
          const percent = total ? Math.round(((o.votes || 0) / total) * 100) : 0;
          return poll.is_open ? (
            <label key={o.id} className={`poll-option ${poll.my_option_id === o.id ? "mine" : ""}`}>
              {mayVote && <input type="radio" name={`poll-${poll.id}`} checked={choice === o.id} onChange={() => setChoice(o.id)} />}
              <span>{o.label}</span>{poll.my_option_id === o.id && <Badge tone="success">Your vote</Badge>}
            </label>
          ) : (
            <div key={o.id} className={`poll-result ${poll.my_option_id === o.id ? "mine" : ""}`}>
              <div style={{ width: `${percent}%` }} /><span>{o.label}{poll.my_option_id === o.id ? " (your vote)" : ""}</span><strong>{o.votes} · {percent}%</strong>
            </div>
          );
        })}
      </div>
      <p className="muted small">{poll.is_open ? `Closes ${dateTime(poll.closes_at)}. Results appear after voting closes.` : `Closed ${dateTime(poll.closes_at)}.`} {poll.vote_count} vote(s) cast.</p>
      <div className="row between wrap">
        {mayVote ? <Button disabled={!choice} onClick={() => board.act(() => api.post(`/polls/${poll.id}/vote/`, { option_id: choice }), "Your vote has been recorded.")}>Submit vote</Button> : <span />}
        <div className="row">
          {["admin", "committee"].includes(role) && <Button variant="ghost" size="sm" icon={Users} onClick={async () => { const rows = await board.feedback.run(() => api.get(`/polls/${poll.id}/turnout/`)); if (rows) setTurnout(rows); }}>Turnout</Button>}
          {manager && poll.is_open && poll.vote_count === 0 && <Button variant="ghost" size="sm" icon={Pencil} onClick={() => board.setEditing(poll)}>Edit</Button>}
          {manager && poll.is_open && <Button variant="ghost" size="sm" onClick={async () => { if (await board.feedback.confirm({ title: "Close voting now?", action: "Close poll" })) board.act(() => api.post(`/polls/${poll.id}/close/`), "Poll closed."); }}>Close now</Button>}
          {board.can("delete") && poll._writable && <Button variant="ghost" size="sm" icon={Trash2} className="danger-text" aria-label="Delete" onClick={() => board.remove(poll)} />}
        </div>
      </div>
      {turnout && (
        <Modal title="Voting turnout" onClose={() => setTurnout(null)}>
          <p className="muted small">Shows who voted, never what they chose.</p>
          {turnout.length ? <ul className="list">{turnout.map((t) => <li key={t.name + t.voted_at}><div><strong>{t.name}</strong><span>{t.flat_no || "Committee"}</span></div><span className="muted small">{dateTime(t.voted_at)}</span></li>)}</ul> : <Empty title="No votes yet" />}
        </Modal>
      )}
    </Card>
  );
}

export function PollsPage() {
  const { role, refreshLookups } = useAuth();
  const board = useBoard("polls", "Poll", 10);
  const manager = role === "admin" || role === "committee";
  const [params] = useListParams();
  const [creating, setCreating] = useState(false);
  useEffect(() => { if (params.new && manager) setCreating(true); }, [params.new, manager]);
  const record = board.editing?.id ? { ...board.editing, options: board.editing.options.map((o) => o.label) } : null;
  const close = () => { setCreating(false); board.close(); board.update({ new: "" }); };
  return (
    <div className="narrow wide">
      <PageHeader crumb="Community" title="Polls and voting" subtitle="Take part in society decisions. Each person can vote once.">
        {manager && <Button icon={Plus} onClick={() => setCreating(true)}>Create poll</Button>}
      </PageHeader>
      <Card className="flush"><Filters params={board.rest} update={board.update} filters={[{ key: "is_open", label: "Voting", options: [["true", "Open"], ["false", "Closed"]] }]} /></Card>
      <Board board={board} wide empty="No polls yet" render={(p) => <PollCard key={p.id} poll={p} board={board} />} />
      {(creating || record) && (
        <FormModal title={record ? "Edit poll" : "Create poll"} wide record={record} onClose={close} submitLabel={record ? "Save" : "Publish poll"}
          fields={[
            { name: "title", label: "Question", required: true, full: true, maxLength: 150, always: true },
            { name: "audience", label: "Who can vote", type: "select", default: "all", required: true, always: true, options: [["all", "All residents"], ["owners", "Flat owners"], ["committee", "Committee members"]] },
            { name: "closes_at", label: "Voting closes", type: "datetime", required: true, always: true },
            { name: "one_vote_per_flat", label: "Only one vote per flat", type: "checkbox", full: true, always: true },
            { name: "options", label: "Options", type: "list", always: true },
            { name: "description", label: "Details", type: "textarea", always: true },
          ]}
          onSubmit={async (data) => {
            const body = { ...data, description: data.description || "", options: data.options.filter((o) => o.trim()) };
            if (record) await api.put(`/polls/${record.id}/`, body); else await api.post("/polls/", body);
            close(); board.feedback.success("Poll saved."); board.state.reload(); refreshLookups();
          }} />
      )}
    </div>
  );
}

// ------------------------------------------------------------ events
const EVENT_FIELDS = [
  { name: "title", label: "Event name", required: true, full: true },
  { name: "location", label: "Location", required: true },
  { name: "capacity", label: "Capacity", type: "number", min: 1, help: "Leave empty for no limit." },
  { name: "starts_at", label: "Starts", type: "datetime", required: true },
  { name: "ends_at", label: "Ends", type: "datetime" },
  { name: "registration_deadline", label: "Register before", type: "datetime" },
  { name: "status", label: "Status", type: "select", options: opts("scheduled", "cancelled", "completed"), default: "scheduled" },
  { name: "image_file_id", label: "Picture", type: "file", accept: IMAGE, full: true },
  { name: "description", label: "Details", type: "textarea" },
];

function Participants({ event, onClose }) {
  const feedback = useFeedback();
  const state = useFetch(() => api.list("registrations", { event_id: event.id, page_size: 200 }), [event.id]);
  return (
    <Modal title={`Participants: ${event.title}`} onClose={onClose} wide>
      <Async state={state}>
        {(data) => data.items.length ? <ul className="list">{data.items.map((r) => (
          <li key={r.id}><div><strong>{r.user_name}</strong><span>{r.attendees} attending · {r.phone || "-"}</span></div>
            <div className="row"><Badge status={r.status} />{r.status !== "cancelled" && <Button size="sm" variant="secondary" onClick={async () => { if (await feedback.run(() => api.post(`/registrations/${r.id}/attendance/`, { attended: r.status !== "attended" }), "Attendance updated.")) state.reload(); }}>{r.status === "attended" ? "Undo" : "Mark attended"}</Button>}</div></li>
        ))}</ul> : <Empty title="No registrations yet" />}
      </Async>
    </Modal>
  );
}

export function EventsPage() {
  const { role } = useAuth();
  const board = useBoard("events", "Event");
  const [people, setPeople] = useState(null);
  const [joining, setJoining] = useState(null);
  const manager = role === "admin" || role === "committee";
  const register = (event, attendees, message) => board.act(() => api.post(`/events/${event.id}/register/`, { attendees }), message);
  return (
    <>
      <PageHeader crumb="Community" title="Community events" subtitle="Celebrations, meetings and activities.">
        {board.can("create") && <Button icon={Plus} onClick={() => board.setEditing({})}>Create event</Button>}
      </PageHeader>
      <Card className="flush"><Filters params={board.rest} update={board.update} filters={[{ key: "is_upcoming", label: "When", options: [["true", "Upcoming"], ["false", "Past"]] }, { key: "status", label: "Status", options: opts("scheduled", "cancelled", "completed") }]} /></Card>
      <Board board={board} empty="No events yet" render={(e) => {
        const open = e.status === "scheduled" && e.is_upcoming;
        const mine = e.my_status && e.my_status !== "cancelled";
        return (
          <Card key={e.id} className="event">
            {e.image_url && <img className="cover" src={e.image_url} alt="" />}
            <div className="row between"><Badge status={e.status} />{mine && <Badge tone="success">You: {e.my_attendees}</Badge>}</div>
            <h3>{e.title}</h3>
            <ul className="meta">
              <li><CalendarDays size={15} />{dateTime(e.starts_at)}</li><li><MapPin size={15} />{e.location}</li>
              <li><Users size={15} />{e.registered_count} registered{e.capacity ? ` of ${e.capacity}` : ""}</li>
            </ul>
            <p className="muted">{e.description}</p>
            <div className="row between wrap">
              <div className="row">
                {open && role !== "security" && <Button size="sm" onClick={() => setJoining(e)}>{mine ? "Change" : "Register"}</Button>}
                {open && mine && <Button size="sm" variant="outline-danger" onClick={() => register(e, 0, "Registration cancelled.")}>Cancel</Button>}
              </div>
              <Tools board={board} row={e}>
                {manager && <Button variant="ghost" size="sm" icon={Users} aria-label="Participants" title="Participants" onClick={() => setPeople(e)} />}
                {manager && open && <Button variant="ghost" size="sm" icon={BellRing} aria-label="Send reminder" title="Send reminder" onClick={async () => { const r = await board.feedback.run(() => api.post(`/events/${e.id}/remind/`)); if (r) board.feedback.success(`${r.reminded} reminder(s) sent.`); }} />}
              </Tools>
            </div>
          </Card>
        );
      }} />
      {board.editing && <FormModal title={board.editing.id ? "Edit event" : "Create event"} wide fields={EVENT_FIELDS} record={board.editing.id ? board.editing : null} onClose={board.close} onSubmit={board.save} />}
      {joining && <FormModal title={`Register: ${joining.title}`} submitLabel="Register" onClose={() => setJoining(null)}
        fields={[{ name: "attendees", label: "How many people are attending?", type: "number", min: 1, max: 20, required: true, default: joining.my_attendees || 1, full: true }]}
        onSubmit={async (data) => { await api.post(`/events/${joining.id}/register/`, data); setJoining(null); board.feedback.success("You are registered."); board.state.reload(); }} />}
      {people && <Participants event={people} onClose={() => { setPeople(null); board.state.reload(); }} />}
    </>
  );
}

// ------------------------------------------------------------ contact through protected messages
function ContactModal({ type, item, onClose }) {
  const feedback = useFeedback();
  return (
    <FormModal title={`Message about "${item.title}"`} submitLabel="Send message" onClose={onClose}
      intro={<p className="muted small">Your phone number and email are not shared. Replies arrive under Messages.</p>}
      fields={[{ name: "body", label: "Message", type: "textarea", required: true, maxLength: 1000 }]}
      onSubmit={async (data) => { await api.post("/messages/", { context_type: type, context_id: item.id, body: data.body }); feedback.success("Message sent."); onClose(); }} />
  );
}

// ------------------------------------------------------------ marketplace
const LISTING_FIELDS = [
  { name: "title", label: "Item", required: true, full: true },
  { name: "listing_type", label: "Listing type", type: "select", options: opts("sale", "exchange", ["free", "Giveaway"]), required: true, default: "sale" },
  { name: "price", label: "Price", type: "money", default: 0, show: (v) => v.listing_type === "sale" },
  { name: "category", label: "Category", default: "Home" },
  { name: "expires_at", label: "Listed until", type: "date", default: today(30) },
  { name: "status", label: "Status", type: "select", options: opts("active", "sold", "expired"), default: "active" },
  { name: "image_file_id", label: "Photo", type: "file", accept: IMAGE, full: true },
  { name: "description", label: "Description", type: "textarea", required: true },
];

export function MarketplacePage() {
  const { role, user } = useAuth();
  const board = useBoard("listings", "Listing");
  const [contact, setContact] = useState(null);
  async function report(item) {
    const reason = await board.feedback.confirm({ title: "Report listing", input: "What is wrong with it?", action: "Report", danger: true });
    if (reason) board.act(() => api.post(`/listings/${item.id}/report/`, { reason }), "Thank you. A moderator will review it.");
  }
  return (
    <>
      <PageHeader crumb="Community" title="Marketplace" subtitle="Buy, sell or exchange items with neighbours.">
        {role === "admin" && <Link className="btn secondary" to="/r/listing_reports">Reports</Link>}
        {board.can("create") && <Button icon={Plus} onClick={() => board.setEditing({})}>List an item</Button>}
      </PageHeader>
      <Card className="flush"><Filters params={board.rest} update={board.update} filters={[
        { key: "listing_type", label: "Type", options: opts("sale", "exchange", "free") }, { key: "is_live", label: "Listing", options: [["true", "Active"], ["false", "Closed or expired"]] },
        { key: "user_id", label: "Seller", options: [[String(user.id), "My listings"]] }]} /></Card>
      <Board board={board} empty="No listings yet" render={(l) => (
        <Card key={l.id} className="listing">
          {l.image_url ? <a href={l.image_url} target="_blank" rel="noreferrer"><img className="cover" src={l.image_url} alt={l.title} /></a> : <div className="cover blank" />}
          <div className="row between"><strong className="price">{l.listing_type === "sale" ? money(l.price) : label(l.listing_type === "free" ? "giveaway" : "exchange")}</strong><Badge status={l.is_live ? "active" : l.status === "active" ? "expired" : l.status} /></div>
          <h3>{l.title}</h3>
          <p className="muted">{l.description}</p>
          <p className="muted small">{l.seller_name}{l.flat_no ? ` · ${l.flat_no}` : ""} · until {date(l.expires_at)}{role === "admin" && l.report_count > 0 ? ` · ${l.report_count} report(s)` : ""}</p>
          <div className="row between wrap">
            {l.user_id !== user.id && l.is_live ? <div className="row"><Button size="sm" icon={MessageSquare} onClick={() => setContact(l)}>Contact</Button><Button size="sm" variant="ghost" icon={Flag} onClick={() => report(l)}>Report</Button></div> : <span />}
            <Tools board={board} row={l}>
              {role === "admin" && (l.status === "removed" ? <Button size="sm" variant="secondary" onClick={() => board.act(() => api.post(`/listings/${l.id}/moderate/`, { action: "restore" }), "Listing restored.")}>Restore</Button>
                : <Button size="sm" variant="ghost" onClick={() => board.act(() => api.post(`/listings/${l.id}/moderate/`, { action: "remove" }), "Listing removed.")}>Take down</Button>)}
            </Tools>
          </div>
        </Card>
      )} />
      {board.editing && <FormModal title={board.editing.id ? "Edit listing" : "List an item"} wide fields={LISTING_FIELDS} record={board.editing.id ? board.editing : null} onClose={board.close} onSubmit={board.save} />}
      {contact && <ContactModal type="marketplace" item={contact} onClose={() => setContact(null)} />}
    </>
  );
}

// ------------------------------------------------------------ lost and found
const LOST_FIELDS = [
  { name: "item_type", label: "I have", type: "select", options: [["lost", "Lost something"], ["found", "Found something"]], required: true, default: "lost" },
  { name: "event_date", label: "Date", type: "date", default: today() },
  { name: "title", label: "Item", required: true, full: true },
  { name: "location", label: "Location", full: true },
  { name: "status", label: "Status", type: "select", options: opts("open", "claimed", "returned", "closed"), default: "open" },
  { name: "photo_file_id", label: "Photo", type: "file", accept: IMAGE, full: true },
  { name: "description", label: "Description", type: "textarea", required: true },
];

export function LostFoundPage() {
  const { user } = useAuth();
  const board = useBoard("lost_found", "Item");
  const [contact, setContact] = useState(null);
  return (
    <>
      <PageHeader crumb="Community" title="Lost and found" subtitle="Report belongings and reach the person who posted, privately.">
        {board.can("create") && <Button icon={Plus} onClick={() => board.setEditing({})}>Report item</Button>}
      </PageHeader>
      <Card className="flush"><Filters params={board.rest} update={board.update} filters={[{ key: "item_type", label: "Type", options: opts("lost", "found") }, { key: "status", label: "Status", options: opts("open", "claimed", "returned", "closed") }]} /></Card>
      <Board board={board} empty="Nothing reported" render={(i) => (
        <Card key={i.id} className="listing">
          {i.photo_url ? <a href={i.photo_url} target="_blank" rel="noreferrer"><img className="cover" src={i.photo_url} alt={i.title} /></a> : <div className="cover blank" />}
          <div className="row between"><Badge status={i.item_type} /><Badge status={i.status} /></div>
          <h3>{i.title}</h3>
          <p className="muted">{i.description}</p>
          <p className="muted small">{i.location ? `${i.location} · ` : ""}{date(i.event_date)} · {i.reporter_name}{i.flat_no ? ` (${i.flat_no})` : ""}</p>
          <div className="row between wrap">
            {i.user_id !== user.id && i.status === "open" ? <Button size="sm" icon={MessageSquare} onClick={() => setContact(i)}>Contact</Button> : <span />}
            <Tools board={board} row={i} />
          </div>
        </Card>
      )} />
      {board.editing && <FormModal title={board.editing.id ? "Edit report" : "Report item"} wide fields={LOST_FIELDS} record={board.editing.id ? board.editing : null} onClose={board.close} onSubmit={board.save} />}
      {contact && <ContactModal type="lost_found" item={contact} onClose={() => setContact(null)} />}
    </>
  );
}

// ------------------------------------------------------------ messages
function Thread({ thread, onSent }) {
  const feedback = useFeedback();
  const [body, setBody] = useState("");
  const end = useRef(null);
  const state = useFetch(() => api.get("/messages/thread/", { type: thread.context_type, id: thread.context_id, other: thread.other_id }), [thread.context_type, thread.context_id, thread.other_id], { interval: 8000 });
  useEffect(() => { end.current?.scrollIntoView({ block: "nearest" }); }, [state.data?.length]);
  async function send(event) {
    event.preventDefault();
    if (await feedback.run(() => api.post("/messages/", { context_type: thread.context_type, context_id: thread.context_id, to_user: thread.other_id, body }))) { setBody(""); state.reload(); onSent(); }
  }
  return (
    <Card title={thread.title || "Item"} subtitle={`With ${thread.other_name}`} className="thread">
      <Async state={state}>
        {(messages) => <div className="bubbles">{messages.map((m) => <div key={m.id} className={m.mine ? "bubble mine" : "bubble"}><p>{m.body}</p><span>{dateTime(m.at)}</span></div>)}<div ref={end} /></div>}
      </Async>
      <form className="row" onSubmit={send}>
        <input value={body} onChange={(e) => setBody(e.target.value)} placeholder="Write a reply" maxLength={1000} required aria-label="Reply" />
        <Button type="submit" icon={Send} aria-label="Send" />
      </form>
    </Card>
  );
}

export function MessagesPage() {
  const { refreshBadges } = useAuth();
  const state = useFetch(() => api.get("/messages/"), [], { interval: 15000 });
  const [selected, setSelected] = useState(null);
  const key = (t) => `${t.context_type}:${t.context_id}:${t.other_id}`;
  return (
    <>
      <PageHeader crumb="Community" title="Messages" subtitle="Private conversations about marketplace and lost-and-found posts." />
      <Async state={state}>
        {(threads) => threads.length ? (
          <div className="grid messages">
            <Card className="flush">
              <ul className="list threads">
                {threads.map((t) => (
                  <li key={key(t)} className={selected && key(selected) === key(t) ? "on" : ""}>
                    <button type="button" onClick={() => { setSelected(t); setTimeout(() => { state.reload(); refreshBadges(); }, 800); }}>
                      <Avatar name={t.other_name} />
                      <div className="grow"><strong>{t.other_name}</strong><span>{t.title} · {ago(t.last_at)}</span><span>{t.last_body}</span></div>
                      {t.unread > 0 && <Badge tone="danger">{t.unread}</Badge>}
                    </button>
                  </li>
                ))}
              </ul>
            </Card>
            {selected ? <Thread key={key(selected)} thread={selected} onSent={state.reload} /> : <Card><Empty title="Select a conversation" /></Card>}
          </div>
        ) : <Card><Empty title="No messages yet" text="Use Contact on a marketplace or lost-and-found post to start a conversation." /></Card>}
      </Async>
    </>
  );
}

// ------------------------------------------------------------ documents
const DOC_CATEGORIES = opts(["bylaws", "Bye-laws"], ["minutes", "Meeting minutes"], ["noc", "NOC"], "circular", "pet_guidelines", "rules", "other");

export function DocumentsPage() {
  const board = useBoard("documents", "Document", 15);
  const fields = [
    { name: "title", label: "Title", required: true, full: true },
    { name: "category", label: "Category", type: "select", options: DOC_CATEGORIES, required: true },
    { name: "visibility", label: "Who can see it", type: "select", default: "all", options: [["all", "Everyone"], ["committee", "Committee and administrators"], ["admin", "Administrators only"]] },
    { name: "file_id", label: "File", type: "file", required: !board.editing?.id, accept: ".pdf,.docx,.xlsx,.jpg,.jpeg,.png,.txt", full: true },
    { name: "description", label: "Description", type: "textarea" },
  ];
  return (
    <>
      <PageHeader crumb="Community" title="Documents" subtitle="Bye-laws, minutes, NOCs, circulars and rules.">
        {board.can("create") && <Button icon={Plus} onClick={() => board.setEditing({})}>Upload document</Button>}
      </PageHeader>
      <Card className="flush">
        <Filters params={board.rest} update={board.update} filters={[{ key: "category", label: "Category", options: DOC_CATEGORIES }]} />
        <Async state={board.state}>
          {(data) => data.items.length ? (
            <>
              <DataTable rows={data.items} columns={[
                { key: "title", label: "Document", render: (d) => <div className="person"><span className="avatar"><FileText size={17} /></span><div><strong>{d.title}</strong><span className="sub">{d.description || d.original_name}</span></div></div> },
                { key: "category", label: "Category", render: (d) => label(d.category) },
                { key: "visibility", label: "Visible to", render: (d) => <Badge tone={d.visibility === "all" ? "success" : "warning"}>{d.visibility === "all" ? "Everyone" : label(d.visibility)}</Badge> },
                { key: "size_bytes", label: "Size", render: (d) => `${Math.max(1, Math.round(d.size_bytes / 1024))} KB` },
                { key: "created_at", label: "Added", render: (d) => <>{date(d.created_at)}<span className="sub">{d.author_name}</span></> },
              ]} actions={(d) => (
                <><a className="btn secondary sm" href={d.file_url} target="_blank" rel="noreferrer"><Download size={14} /> Open</a><Tools board={board} row={d} /></>
              )} />
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => board.update({ page })} />
            </>
          ) : <Empty title="No documents" />}
        </Async>
      </Card>
      {board.editing && <FormModal title={board.editing.id ? "Edit document" : "Upload document"} wide fields={fields} record={board.editing.id ? board.editing : null} onClose={board.close} onSubmit={board.save} />}
    </>
  );
}
