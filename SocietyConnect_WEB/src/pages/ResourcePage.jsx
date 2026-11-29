// Generic list page: search, filters, sorting, pagination, create / edit / delete, CSV export.
import { useEffect, useMemo, useState } from "react";
import { Link, useParams, useSearchParams } from "react-router-dom";
import { ArrowDown, ArrowUp, Download, KeyRound, Pencil, Plus, Trash2 } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { useDebounced, useFetch } from "../lib/hooks.js";
import { useFeedback } from "../ui/feedback.jsx";
import { Async, Button, Card, Empty, PageHeader, Pagination, SearchBox } from "../ui/kit.jsx";
import { FormModal } from "../ui/form.jsx";
import { RESOURCES, renderCell } from "../resources/config.jsx";
import { GenerateBillsModal } from "./billing.jsx";
import { LoginModal } from "./admin.jsx";

export function useListParams(defaults = {}) {
  const [search, setSearch] = useSearchParams();
  const params = useMemo(() => ({ ...defaults, ...Object.fromEntries(search) }), [search]); // eslint-disable-line react-hooks/exhaustive-deps
  const update = (changes) => {
    const next = { ...Object.fromEntries(search), ...changes };
    if (!("page" in changes)) delete next.page;
    Object.keys(next).forEach((key) => { if (next[key] === "" || next[key] === undefined) delete next[key]; });
    setSearch(next, { replace: true });
  };
  return [params, update];
}

export function Filters({ filters = [], params, update, dateLabel, searchable = true }) {
  const { lookups } = useAuth();
  const [text, setText] = useState(params.search || "");
  const debounced = useDebounced(text);
  useEffect(() => { if (debounced !== (params.search || "")) update({ search: debounced }); }, [debounced]); // eslint-disable-line react-hooks/exhaustive-deps
  const active = Object.keys(params).some((k) => !["page", "sort", "page_size", "tab"].includes(k));
  return (
    <div className="filters">
      {searchable && <SearchBox value={text} onChange={setText} />}
      {filters.map((f) => {
        const options = f.lookup ? (lookups[f.lookup] || []).map((o) => [o.id, o.label]) : f.options;
        if (f.lookup && options.length < 2) return null;
        return (
          <select key={f.key} value={params[f.key] || ""} onChange={(e) => update({ [f.key]: e.target.value })} aria-label={f.label}>
            <option value="">{f.label}: All</option>
            {options.map(([value, text_]) => <option key={value} value={value}>{text_}</option>)}
          </select>
        );
      })}
      {dateLabel && (
        <span className="date-range">
          <label>{dateLabel} from<input type="date" value={params.date_from || ""} onChange={(e) => update({ date_from: e.target.value })} /></label>
          <label>to<input type="date" value={params.date_to || ""} onChange={(e) => update({ date_to: e.target.value })} /></label>
        </span>
      )}
      {active && <Button variant="ghost" size="sm" onClick={() => { setText(""); update(Object.fromEntries(Object.keys(params).map((k) => [k, ""]))); }}>Clear</Button>}
    </div>
  );
}

export function DataTable({ columns, rows, sort, onSort, actions }) {
  return (
    <div className="table-wrap">
      <table>
        <thead>
          <tr>
            {columns.map((c) => (
              <th key={c.key} className={["money", "number"].includes(c.type) ? "num" : ""} aria-sort={sort?.replace("-", "") === c.key ? (sort.startsWith("-") ? "descending" : "ascending") : undefined}>
                {c.sort && onSort ? (
                  <button type="button" onClick={() => onSort(sort === c.key ? `-${c.key}` : c.key)}>
                    {c.label}{sort === c.key && <ArrowUp size={13} />}{sort === `-${c.key}` && <ArrowDown size={13} />}
                  </button>
                ) : c.label}
              </th>
            ))}
            {actions && <th className="actions-col">Actions</th>}
          </tr>
        </thead>
        <tbody>
          {rows.map((row) => (
            <tr key={row.id}>
              {columns.map((c) => <td key={c.key} data-label={c.label} className={["money", "number"].includes(c.type) ? "num" : ""}><div>{renderCell(c, row)}</div></td>)}
              {actions && <td className="actions-col" data-label="Actions"><div className="row end">{actions(row)}</div></td>}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

export function ResourceList({ entity, config, embedded }) {
  const { can, locked, refreshLookups, refreshBadges, myFlats, role } = useAuth();
  const feedback = useFeedback();
  const [params, update] = useListParams();
  const [editing, setEditing] = useState(null); // {} for new, row for edit
  const [extra, setExtra] = useState(null);
  const state = useFetch(() => api.list(entity, { ...params, page_size: 15 }), [entity, JSON.stringify(params)]);

  // roles with locked columns never see those form fields; tenants / owners default to their own flat
  const fields = (config.fields || []).filter((f) => !locked(entity, f.name))
    .map((f) => (f.name === "flat_id" && myFlats.length && role !== "admin" && role !== "security" ? { ...f, lookup: "my_flats", default: myFlats[0].id } : f));

  const changed = async (message) => {
    setEditing(null);
    feedback.success(message);
    state.reload();
    refreshLookups();
    refreshBadges();
  };

  async function save(data) {
    if (editing.id) await api.update(entity, editing.id, data);
    else await api.create(entity, data);
    await changed(editing.id ? "Changes saved." : `${config.singular[0].toUpperCase()}${config.singular.slice(1)} added.`);
  }

  async function remove(row) {
    const ok = await feedback.confirm({ title: `Delete ${config.singular}?`, message: config.deleteWarning || "This action cannot be undone.", action: "Delete", danger: true });
    if (ok && await feedback.run(() => api.remove(entity, row.id), "Deleted.")) { state.reload(); refreshLookups(); }
  }

  const canCreate = can(entity, "create") && fields.length > 0;
  const hasActions = fields.length > 0 && (can(entity, "edit") || can(entity, "delete")) || config.links;

  const actions = hasActions ? (row) => (
    <>
      {config.links?.(row).map((l) => <Link key={l.to} className="btn ghost sm" to={l.to}>{l.label}</Link>)}
      {config.createLogin && can(entity, "edit") && role === "admin" && !row.user_id && row.status === "active" &&
        <Button variant="ghost" size="sm" icon={KeyRound} title="Create login" aria-label="Create login" onClick={() => setExtra({ type: "login", row })} />}
      {can(entity, "edit") && row._writable && fields.length > 0 &&
        <Button variant="ghost" size="sm" icon={Pencil} title={config.editLabel || "Edit"} aria-label={config.editLabel || "Edit"} onClick={() => setEditing(row)} />}
      {can(entity, "delete") && row._writable &&
        <Button variant="ghost" size="sm" icon={Trash2} className="danger-text" title="Delete" aria-label="Delete" onClick={() => remove(row)} />}
    </>
  ) : null;

  const buttons = (
    <>
      {config.footer?.map((l) => <Link key={l.to} className="btn secondary" to={l.to}>{l.label}</Link>)}
      {config.exportable && <Button variant="secondary" icon={Download} onClick={() => feedback.run(() => api.download(`/resources/${entity}/export/`, `${entity}.csv`, params))}>Export</Button>}
      {config.generate && role === "admin" && <Button icon={Plus} onClick={() => setExtra({ type: "generate" })}>Generate bills</Button>}
      {canCreate && <Button icon={Plus} onClick={() => setEditing({})}>{config.createLabel || `Add ${config.singular}`}</Button>}
    </>
  );

  return (
    <>
      {embedded ? <div className="row end wrap gap-bottom">{buttons}</div> : <PageHeader crumb={config.crumb} title={config.title} subtitle={config.subtitle}>{buttons}</PageHeader>}
      <Card className="flush">
        <Filters filters={config.filters} params={params} update={update} dateLabel={config.dateFilter} />
        <Async state={state}>
          {(data) => data.items.length ? (
            <>
              <DataTable columns={config.columns.filter((c) => data.items.some((r) => c.key in r) || c.render)} rows={data.items}
                sort={params.sort} onSort={(sort) => update({ sort })} actions={actions} />
              <Pagination page={data.page} pageSize={data.page_size} total={data.total} onChange={(page) => update({ page })} />
            </>
          ) : <Empty title={`No ${config.singular} records found`} text={Object.keys(params).length ? "Try changing the search or filters." : undefined} />}
        </Async>
      </Card>

      {editing && (
        <FormModal title={editing.id ? `${config.editLabel || "Edit"} ${config.singular}` : config.createLabel || `Add ${config.singular}`}
          fields={fields} record={editing.id ? editing : null} wide={fields.length > 5} onSubmit={save} onClose={() => setEditing(null)} />
      )}
      {extra?.type === "login" && <LoginModal resident={extra.row} onClose={() => setExtra(null)} onDone={() => { setExtra(null); state.reload(); }} />}
      {extra?.type === "generate" && <GenerateBillsModal onClose={() => setExtra(null)} onDone={() => { setExtra(null); state.reload(); refreshBadges(); }} />}
    </>
  );
}

export default function ResourcePage() {
  const { entity } = useParams();
  const { can } = useAuth();
  const config = RESOURCES[entity];
  if (!config || !can(entity)) return <Empty title="Page not available" text="You do not have access to this page." />;
  return <ResourceList key={entity} entity={entity} config={config} />;
}
