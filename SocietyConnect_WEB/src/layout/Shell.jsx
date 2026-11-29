import { useEffect, useRef, useState } from "react";
import { Link, NavLink, Outlet, useLocation, useNavigate } from "react-router-dom";
import { Bell, LogOut, Menu, Moon, Sun, User, X } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useDebounced } from "../lib/hooks.js";
import { money, label } from "../lib/format.js";
import { Avatar, SearchBox } from "../ui/kit.jsx";
import { BOTTOM_NAV, NAV } from "./nav.js";

function GlobalSearch() {
  const [text, setText] = useState("");
  const [results, setResults] = useState(null);
  const query = useDebounced(text.trim(), 300);
  const box = useRef(null);
  const location = useLocation();

  useEffect(() => { setText(""); }, [location.pathname, location.search]);
  useEffect(() => {
    let current = true;
    if (query.length < 2) setResults(null);
    else api.get("/search/", { q: query }).then((data) => current && setResults(data)).catch(() => {});
    return () => { current = false; };
  }, [query]);
  useEffect(() => {
    const onKey = (e) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "k") { e.preventDefault(); box.current.querySelector("input").focus(); }
      if (e.key === "Escape") setText("");
    };
    document.addEventListener("keydown", onKey);
    return () => document.removeEventListener("keydown", onKey);
  }, []);

  const empty = results && !results.flats.length && !results.residents.length && !results.complaints.length;
  return (
    <div className="global-search" ref={box}>
      <SearchBox value={text} onChange={setText} placeholder="Search flat, owner or ticket  (Ctrl K)" />
      {results && text && (
        <div className="popover">
          {results.flats.map((f) => <Link key={`f${f.id}`} to={`/ledger?flat=${f.id}`}><strong>{f.flat_no}</strong><span>{f.owner_name || "Vacant"} · due {money(f.outstanding)}</span></Link>)}
          {results.residents.map((r) => <Link key={`r${r.id}`} to={`/r/residents?search=${encodeURIComponent(r.full_name)}`}><strong>{r.full_name}</strong><span>{label(r.resident_type)} · {r.flat_no}</span></Link>)}
          {results.complaints.map((c) => <Link key={`c${c.id}`} to={`/complaints/${c.id}`}><strong>{c.ticket_no}</strong><span>{c.title}</span></Link>)}
          {empty && <p className="muted small">No matches.</p>}
        </div>
      )}
    </div>
  );
}

export function useTheme() {
  const [theme, setTheme] = useState(document.documentElement.dataset.theme || "light");
  const toggle = () => {
    const next = theme === "dark" ? "light" : "dark";
    document.documentElement.dataset.theme = next;
    try { localStorage.setItem("sc.theme", next); } catch { /* ignore */ }
    setTheme(next);
  };
  return [theme, toggle];
}

export default function Shell() {
  const { user, role, society, societyId, switchSociety, badges, can, logout, refreshBadges } = useAuth();
  const [open, setOpen] = useState(false);
  const [theme, toggleTheme] = useTheme();
  const location = useLocation();
  const navigate = useNavigate();

  useEffect(() => { setOpen(false); window.scrollTo(0, 0); refreshBadges(); }, [location.pathname]); // eslint-disable-line react-hooks/exhaustive-deps

  const sections = NAV[role].map(([title, items]) => [title, items.filter((i) => !i.entity || can(i.entity))]).filter(([, items]) => items.length);
  const bottom = BOTTOM_NAV[role];

  return (
    <div className={`shell role-${role}`}>
      <aside className={`sidebar ${open ? "open" : ""}`} aria-label="Main navigation">
        <div className="brand">
          <span className="logo">{(society?.name || "S")[0]}</span>
          <div><strong>{society?.name || "SocietyConnect"}</strong><span>{society ? `Code: ${society.code}` : "No society yet"}</span></div>
          <button type="button" className="icon-btn only-mobile" onClick={() => setOpen(false)} aria-label="Close menu"><X size={18} /></button>
        </div>
        {user.societies.length > 1 && (
          <select className="society-switch" value={societyId || ""} onChange={(e) => { switchSociety(Number(e.target.value)); navigate(role === "security" ? "/gate" : "/dashboard"); }} aria-label="Active society">
            {user.societies.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
          </select>
        )}
        <nav>
          {sections.map(([title, items]) => (
            <div key={title}>
              <h6>{title}</h6>
              {items.map(({ to, text, icon: Icon, badge }) => (
                <NavLink key={to} to={to}>
                  <Icon size={17} /><span>{text}</span>
                  {badges[badge] > 0 && <em>{badges[badge]}</em>}
                </NavLink>
              ))}
            </div>
          ))}
        </nav>
        <button type="button" className="signout" onClick={logout}><LogOut size={17} /> Sign out</button>
      </aside>
      {open && <div className="scrim" onClick={() => setOpen(false)} />}

      <div className="main">
        <header className="topbar">
          <button type="button" className="icon-btn only-mobile" onClick={() => setOpen(true)} aria-label="Open menu"><Menu size={20} /></button>
          {can("flats") && ["admin", "committee"].includes(role) ? <GlobalSearch /> : <div className="grow top-title"><strong>{society?.name}</strong></div>}
          <div className="row">
            <button type="button" className="icon-btn" onClick={toggleTheme} aria-label="Switch colour theme" title="Light / dark">{theme === "dark" ? <Sun size={18} /> : <Moon size={18} />}</button>
            <Link to="/notifications" className="icon-btn" aria-label={`Notifications, ${badges.notifications || 0} unread`}>
              <Bell size={18} />{badges.notifications > 0 && <span className="dot">{badges.notifications > 99 ? "99+" : badges.notifications}</span>}
            </Link>
            <Link to="/profile" className="me">
              <Avatar name={user.full_name} />
              <span className="me-text"><strong>{user.full_name}</strong><span>{user.is_super ? "Super administrator" : user.role_name}</span></span>
              <User size={16} className="sr-only" />
            </Link>
          </div>
        </header>
        <main className="content" key={societyId || "none"}>
          <Outlet />
        </main>
      </div>

      <nav className="bottom-nav" aria-label="Quick navigation">
        {bottom.map(({ to, text, icon: Icon, badge }) => (
          <NavLink key={to} to={to}>
            <Icon size={22} /><span>{text}</span>
            {badges[badge] > 0 && <em>{badges[badge]}</em>}
          </NavLink>
        ))}
      </nav>
    </div>
  );
}
