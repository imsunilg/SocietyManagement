import { useEffect, useRef } from "react";
import { Link } from "react-router-dom";
import { AlertTriangle, ChevronLeft, ChevronRight, Inbox, Loader2, Search, X } from "lucide-react";
import { initials, label as toLabel } from "../lib/format.js";

export function Button({ variant = "primary", size, icon: Icon, loading, children, className = "", ...props }) {
  return (
    <button type="button" className={`btn ${variant} ${size || ""} ${className}`} disabled={loading || props.disabled} {...props}>
      {loading ? <Loader2 size={16} className="spin" /> : Icon && <Icon size={16} />}
      {children && <span>{children}</span>}
    </button>
  );
}

const TONES = {
  success: ["paid", "success", "approved", "resolved", "active", "present", "completed", "inside", "pre_approved", "live", "available", "returned", "registered", "attended", "published", "owner_occupied", "open_found", "yes"],
  warning: ["pending", "pending_approval", "partially_paid", "half_day", "pending_review", "scheduled", "reopened", "acknowledged", "important", "high", "reserved", "claimed", "requested"],
  danger: ["overdue", "failed", "rejected", "urgent", "absent", "blocked", "removed", "active_alert", "emergency", "disabled", "revoked", "lost"],
  info: ["in_progress", "assigned", "under_review", "submitted", "reported", "normal", "rented", "occupied", "found", "open", "medium", "created"],
};

export const toneOf = (status) => Object.keys(TONES).find((tone) => TONES[tone].includes(String(status))) || "neutral";

export function Badge({ tone, status, children }) {
  return <span className={`badge ${tone || toneOf(status)}`}>{children ?? toLabel(status)}</span>;
}

export function Card({ title, subtitle, actions, children, className = "", ...props }) {
  return (
    <section className={`card ${className}`} {...props}>
      {(title || actions) && (
        <header className="card-head">
          <div>
            {title && <h3>{title}</h3>}
            {subtitle && <p className="muted small">{subtitle}</p>}
          </div>
          {actions && <div className="row">{actions}</div>}
        </header>
      )}
      {children}
    </section>
  );
}

export function PageHeader({ crumb, title, subtitle, children }) {
  return (
    <div className="page-head">
      <div>
        {crumb && <p className="crumb">{crumb}</p>}
        <h1>{title}</h1>
        {subtitle && <p className="muted">{subtitle}</p>}
      </div>
      {children && <div className="row wrap">{children}</div>}
    </div>
  );
}

export function StatCard({ label, value, hint, tone, accent, to }) {
  const body = (
    <>
      <span className="stat-label">{label}</span>
      <strong className="stat-value">{value}</strong>
      {hint && <span className={`stat-hint ${tone || ""}`}>{hint}</span>}
    </>
  );
  const className = `card stat ${accent ? `accent ${accent}` : ""}`;
  return to ? <Link to={to} className={className}>{body}</Link> : <div className={className}>{body}</div>;
}

export function Modal({ title, onClose, children, wide }) {
  const panel = useRef(null);
  const closer = useRef(onClose);
  closer.current = onClose;
  useEffect(() => {
    const previous = document.activeElement;
    const onKey = (event) => { if (event.key === "Escape") closer.current(); };
    document.addEventListener("keydown", onKey);
    document.body.classList.add("modal-open");
    if (!panel.current.contains(document.activeElement)) panel.current.focus();
    return () => {
      document.removeEventListener("keydown", onKey);
      document.body.classList.remove("modal-open");
      previous?.focus?.();
    };
  }, []);
  return (
    <div className="backdrop" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div className={`modal ${wide ? "wide" : ""}`} role="dialog" aria-modal="true" aria-label={title} ref={panel} tabIndex={-1}>
        <header>
          <h2>{title}</h2>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close"><X size={18} /></button>
        </header>
        <div className="modal-body">{children}</div>
      </div>
    </div>
  );
}

export function Loading({ text = "Loading…" }) {
  return <div className="state"><Loader2 className="spin" size={28} /><p>{text}</p></div>;
}

export function Empty({ title = "Nothing here yet", text, children }) {
  return (
    <div className="state">
      <Inbox size={34} />
      <h4>{title}</h4>
      {text && <p>{text}</p>}
      {children}
    </div>
  );
}

export function ErrorState({ error, onRetry }) {
  return (
    <div className="state error">
      <AlertTriangle size={30} />
      <p>{error?.message || "Something went wrong."}</p>
      {onRetry && <Button variant="secondary" onClick={onRetry}>Try again</Button>}
    </div>
  );
}

/** Renders loading / error states of a useFetch result, then the children. */
export function Async({ state, children }) {
  if (state.loading && !state.data) return <Loading />;
  if (state.error) return <ErrorState error={state.error} onRetry={state.reload} />;
  return state.data ? children(state.data) : null;
}

export function Pagination({ page, pageSize, total, onChange }) {
  if (!total) return null;
  const pages = Math.max(1, Math.ceil(total / pageSize));
  return (
    <div className="pagination">
      <span className="muted small">Showing {Math.min((page - 1) * pageSize + 1, total)}–{Math.min(page * pageSize, total)} of {total}</span>
      <div className="row">
        <Button variant="secondary" size="sm" icon={ChevronLeft} disabled={page <= 1} onClick={() => onChange(page - 1)} aria-label="Previous page" />
        <span className="small">Page {page} of {pages}</span>
        <Button variant="secondary" size="sm" icon={ChevronRight} disabled={page >= pages} onClick={() => onChange(page + 1)} aria-label="Next page" />
      </div>
    </div>
  );
}

export function Pills({ options, value, onChange }) {
  return (
    <div className="pills" role="tablist">
      {options.map(([key, text]) => (
        <button type="button" role="tab" aria-selected={value === key} key={key} className={value === key ? "on" : ""} onClick={() => onChange(key)}>{text}</button>
      ))}
    </div>
  );
}

export function SearchBox({ value, onChange, placeholder = "Search" }) {
  return (
    <div className="search">
      <Search size={16} />
      <input type="search" value={value} onChange={(e) => onChange(e.target.value)} placeholder={placeholder} aria-label={placeholder} />
    </div>
  );
}

export const Avatar = ({ name }) => <span className="avatar" aria-hidden="true">{initials(name)}</span>;
