import { useNavigate } from "react-router-dom";
import { Bell, CheckCheck, LogOut, Moon, Sun } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useFetch } from "../lib/hooks.js";
import { ago, label } from "../lib/format.js";
import { enablePush, pushConfigured } from "../lib/push.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Avatar, Badge, Button, Card, Empty, PageHeader, Pagination, Pills } from "../ui/kit.jsx";
import { Form } from "../ui/form.jsx";
import { useTheme } from "../layout/Shell.jsx";
import { useListParams } from "./ResourcePage.jsx";

export function ProfilePage() {
  const { user, myFlats, society, reloadUser, logout, endSession } = useAuth();
  const feedback = useFeedback();
  const [theme, toggleTheme] = useTheme();
  return (
    <div className="narrow wide">
      <PageHeader title="My profile" subtitle={society?.name} />
      <Card>
        <div className="person"><Avatar name={user.full_name} /><div><h3>{user.full_name}</h3><span className="sub">{user.email} · {user.is_super ? "Super administrator" : user.role_name}</span></div></div>
        {myFlats.length > 0 && <ul className="kv">{myFlats.map((f) => <li key={f.id}><span>Flat {f.flat_no} · {f.building_name}, floor {f.floor}</span><Badge tone="info">{label(f.resident_type)}</Badge></li>)}</ul>}
      </Card>
      <Card title="Contact details">
        <Form key={`${user.full_name}${user.phone}`} record={user} submitLabel="Save profile"
          fields={[{ name: "full_name", label: "Full name", required: true, always: true }, { name: "phone", label: "Mobile number", type: "tel", always: true }]}
          onSubmit={async (data) => { await api.patch("/auth/me/", data); await reloadUser(); feedback.success("Profile saved."); }} />
      </Card>
      <Card title="Change password" subtitle="You will be signed out on all devices.">
        <Form submitLabel="Change password" fields={[
          { name: "current_password", label: "Current password", type: "password", required: true, autoComplete: "current-password" },
          { name: "password", label: "New password", type: "password", required: true, autoComplete: "new-password" }]}
          onSubmit={async (data) => { await api.post("/auth/password/", data); feedback.success("Password changed. Please sign in again."); endSession(); }} />
      </Card>
      <Card title="Preferences">
        <div className="row wrap">
          <Button variant="secondary" icon={theme === "dark" ? Sun : Moon} onClick={toggleTheme}>{theme === "dark" ? "Light theme" : "Dark theme"}</Button>
          <Button variant="secondary" icon={Bell} disabled={!pushConfigured} onClick={() => feedback.run(enablePush, "Push notifications enabled.")}>Enable push notifications</Button>
          <Button variant="outline-danger" icon={LogOut} onClick={logout}>Sign out</Button>
        </div>
        {!pushConfigured && <p className="muted small">Push notifications need Firebase settings. In-app notifications work without them.</p>}
      </Card>
    </div>
  );
}

export function NotificationsPage() {
  const { refreshBadges } = useAuth();
  const feedback = useFeedback();
  const navigate = useNavigate();
  const [params, update] = useListParams();
  const unread = params.tab === "unread";
  const state = useFetch(() => api.get("/notifications/", { page: params.page, unread: unread ? "true" : "" }), [params.page, unread], { interval: 20000 });
  async function read(id) {
    if (await feedback.run(() => api.post("/notifications/read/", id ? { id } : {}))) { state.reload(); refreshBadges(); }
  }
  async function open(note) {
    if (!note.read_at) await read(note.id);
    if (note.link) navigate(note.link);
  }
  return (
    <div className="narrow wide">
      <PageHeader title="Notifications" subtitle={state.data ? `${state.data.unread} unread` : ""}>
        <Button variant="secondary" icon={CheckCheck} disabled={!state.data?.unread} onClick={() => read()}>Mark all as read</Button>
      </PageHeader>
      <Pills value={unread ? "unread" : "all"} onChange={(value) => update({ tab: value === "unread" ? "unread" : "" })} options={[["all", "All"], ["unread", "Unread"]]} />
      <Card className="flush">
        <Async state={state}>
          {(data) => data.items.length ? (
            <>
              <ul className="list notifications">
                {data.items.map((n) => (
                  <li key={n.id} className={n.read_at ? "" : "unread"}>
                    <button type="button" onClick={() => open(n)}>
                      <div className="grow"><strong>{n.title}</strong><span>{n.body}</span><span>{ago(n.created_at)}</span></div>
                      {!n.read_at && <Badge tone={["sos", "emergency"].includes(n.type) ? "danger" : "info"}>New</Badge>}
                    </button>
                  </li>
                ))}
              </ul>
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
            </>
          ) : <Empty title="You are all caught up" />}
        </Async>
      </Card>
    </div>
  );
}
