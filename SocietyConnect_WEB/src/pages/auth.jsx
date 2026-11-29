import { useState } from "react";
import { Link, useNavigate } from "react-router-dom";
import { Building2, CheckCircle2 } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { Button } from "../ui/kit.jsx";
import { Form } from "../ui/form.jsx";

// shown only by the development server, matching the seeded demo data
const DEMO = [
  ["Administrator", "admin@omkar.local"], ["Resident", "resident@omkar.local"], ["Security", "guard@omkar.local"],
  ["Committee", "committee@omkar.local"], ["Super admin", "superadmin@societyconnect.local"],
];

function AuthLayout({ children }) {
  return (
    <div className="auth">
      <aside>
        <div className="auth-brand"><Building2 size={30} /> SocietyConnect</div>
        <h1>Everything your society needs, in one place.</h1>
        <ul>
          {["Maintenance bills, online payments and receipts", "Visitor approvals and QR gate passes", "Complaints with live status tracking", "Notices, polls, amenities and emergency SOS"]
            .map((text) => <li key={text}><CheckCircle2 size={18} /> {text}</li>)}
        </ul>
      </aside>
      <main><div className="auth-card">{children}</div></main>
    </div>
  );
}

export function LoginPage() {
  const { login } = useAuth();
  const navigate = useNavigate();
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);

  async function submit(event) {
    event.preventDefault();
    setBusy(true);
    setError("");
    try {
      const user = await login(email, password);
      navigate(user.role === "security" ? "/gate" : "/dashboard", { replace: true });
    } catch (e) {
      setError(e.message);
      setBusy(false);
    }
  }

  return (
    <AuthLayout>
      <h2>Sign in</h2>
      <p className="muted">Use your society account.</p>
      <form onSubmit={submit}>
        <label className="field"><span>Email</span>
          <input type="email" value={email} onChange={(e) => setEmail(e.target.value)} required autoComplete="username" autoFocus />
        </label>
        <label className="field"><span>Password</span>
          <input type="password" value={password} onChange={(e) => setPassword(e.target.value)} required autoComplete="current-password" />
        </label>
        {error && <p className="form-error" role="alert">{error}</p>}
        <Button type="submit" loading={busy} className="block">Sign in</Button>
      </form>
      <p className="center">New resident? <Link to="/register">Register your flat</Link></p>
      {import.meta.env.DEV && (
        <div className="demo">
          <p className="small muted">Development demo accounts (password <code>Society@123</code>)</p>
          <div className="row wrap">
            {DEMO.map(([name, address]) => <Button key={address} variant="secondary" size="sm" onClick={() => { setEmail(address); setPassword("Society@123"); }}>{name}</Button>)}
          </div>
        </div>
      )}
    </AuthLayout>
  );
}

export function RegisterPage() {
  const [society, setSociety] = useState(null);
  const [done, setDone] = useState(false);

  const fields = society ? [
    { name: "flat_no", label: "Flat number", type: "select", required: true, options: society.flats.map((f) => [f, f]) },
    { name: "resident_type", label: "I am the", type: "select", required: true, default: "owner", options: [["owner", "Owner"], ["tenant", "Tenant"]] },
    { name: "full_name", label: "Full name", required: true, autoComplete: "name" },
    { name: "phone", label: "Mobile number", type: "tel", required: true, autoComplete: "tel" },
    { name: "email", label: "Email", type: "email", required: true, autoComplete: "email", full: true },
    { name: "password", label: "Password", type: "password", required: true, autoComplete: "new-password", help: "At least 8 characters with letters and numbers.", full: true },
  ] : [{ name: "code", label: "Society code", required: true, full: true, help: "Ask your society office for the code." }];

  return (
    <AuthLayout>
      <h2>Register as a resident</h2>
      {done ? (
        <>
          <p>Your registration was sent to the society administrator. You can sign in once it is approved.</p>
          <Link className="btn primary block" to="/login">Back to sign in</Link>
        </>
      ) : (
        <>
          <p className="muted">{society ? `${society.name}${society.city ? `, ${society.city}` : ""}` : "Step 1 of 2: find your society."}</p>
          {society ? (
            <Form key="details" fields={fields} submitLabel="Register" onCancel={() => setSociety(null)}
              onSubmit={async (data) => { await api.post("/auth/register/", { ...data, society_code: society.code }); setDone(true); }} />
          ) : (
            <Form key="code" fields={fields} submitLabel="Continue" onSubmit={async ({ code }) => setSociety(await api.get("/auth/society/", { code }))} />
          )}
          <p className="center">Already registered? <Link to="/login">Sign in</Link></p>
        </>
      )}
    </AuthLayout>
  );
}
