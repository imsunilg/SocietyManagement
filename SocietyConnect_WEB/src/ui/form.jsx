// Declarative forms: describe the fields, get validation messages, uploads and loading state.
import { useState } from "react";
import { Paperclip } from "lucide-react";
import { api } from "../lib/api.js";
import { useAuth } from "../lib/auth.jsx";
import { toLocalInput } from "../lib/format.js";
import { Button, Modal } from "./kit.jsx";

const normalise = (field, value) => {
  if (field.type === "checkbox") return Boolean(value);
  if (field.type === "list") return value || ["", ""];
  if (value === null || value === undefined) return "";
  if (field.type === "datetime") return toLocalInput(value);
  if (field.type === "time") return String(value).slice(0, 5);
  return value;
};

const serialise = (field, value) => {
  if (field.type === "datetime" && value) return new Date(value).toISOString();
  return value;
};

export function FileInput({ value, url, accept, onChange, onBusy }) {
  const [state, setState] = useState({ name: "", error: "", busy: false });
  async function pick(file) {
    if (!file) return;
    setState({ name: file.name, error: "", busy: true });
    onBusy?.(true);
    try {
      const uploaded = await api.upload(file);
      onChange(uploaded.id);
      setState({ name: uploaded.original_name, error: "", busy: false });
    } catch (error) {
      onChange("");
      setState({ name: "", error: error.message, busy: false });
    } finally {
      onBusy?.(false);
    }
  }
  return (
    <div className="file-input">
      <label className="btn secondary sm">
        <Paperclip size={15} />
        <span>{state.busy ? "Uploading…" : value ? "Replace file" : "Choose file"}</span>
        <input type="file" accept={accept || ".jpg,.jpeg,.png,.webp,.pdf"} onChange={(e) => pick(e.target.files[0])} hidden />
      </label>
      {state.name && !state.busy && <span className="small muted">{state.name}</span>}
      {!state.name && value && url && <a className="small" href={url} target="_blank" rel="noreferrer">View current file</a>}
      {state.error && <span className="field-error">{state.error}</span>}
    </div>
  );
}

function Control({ field, value, onChange, values, onBusy, url }) {
  const { lookups } = useAuth();
  const common = {
    id: `f-${field.name}`, name: field.name, required: field.required, value,
    onChange: (e) => onChange(e.target.value), placeholder: field.placeholder, disabled: field.disabled,
  };
  if (field.type === "textarea") return <textarea rows={field.rows || 3} maxLength={field.maxLength || 4000} {...common} />;
  if (field.type === "select" || field.type === "lookup") {
    let options = field.options || [];
    if (field.type === "lookup") {
      options = (lookups[field.lookup] || []).filter((o) => !field.filter || field.filter(o, values)).map((o) => [o.id, o.label]);
    }
    return (
      <select {...common}>
        <option value="">{field.emptyLabel || "Select…"}</option>
        {options.map(([key, text]) => <option key={key} value={key}>{text}</option>)}
      </select>
    );
  }
  if (field.type === "checkbox") {
    return (
      <label className="check">
        <input type="checkbox" id={common.id} checked={value} onChange={(e) => onChange(e.target.checked)} />
        <span>{field.checkLabel || field.label}</span>
      </label>
    );
  }
  if (field.type === "file") return <FileInput value={value} url={url} accept={field.accept} onChange={onChange} onBusy={onBusy} />;
  if (field.type === "list") {
    return (
      <div className="stack">
        {value.map((item, index) => (
          // list items have no identity beyond their position
          <div className="row" key={index}>
            <input value={item} placeholder={`Option ${index + 1}`} maxLength={120} required={index < 2}
              onChange={(e) => onChange(value.map((v, i) => (i === index ? e.target.value : v)))} />
            {value.length > 2 && <Button variant="ghost" size="sm" onClick={() => onChange(value.filter((_, i) => i !== index))}>Remove</Button>}
          </div>
        ))}
        {value.length < 10 && <Button variant="secondary" size="sm" onClick={() => onChange([...value, ""])}>Add option</Button>}
      </div>
    );
  }
  const type = { money: "number", datetime: "datetime-local" }[field.type] || field.type || "text";
  return (
    <input type={type} {...common} maxLength={field.maxLength || (type === "text" ? 200 : undefined)}
      min={field.min ?? (field.type === "money" ? 0 : undefined)} max={field.max}
      step={field.step ?? (field.type === "money" ? "0.01" : undefined)} autoComplete={field.autoComplete || "off"} />
  );
}

/**
 * fields: [{name, label, type, required, options, lookup, full, help, show(values), default}]
 * With `record` set the form edits it and submits only the changed fields.
 */
export function Form({ fields, record, onSubmit, submitLabel = "Save", onCancel, children }) {
  const [initial] = useState(() => Object.fromEntries(fields.map((f) => [f.name, normalise(f, record ? record[f.name] : f.default)])));
  const [values, setValues] = useState(initial);
  const [errors, setErrors] = useState({});
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  const [uploading, setUploading] = useState(false);
  const visible = fields.filter((f) => !f.show || f.show(values, record));

  async function submit(event) {
    event.preventDefault();
    setErrors({});
    setMessage("");
    const missing = visible.find((f) => f.type === "file" && f.required && !values[f.name]);
    if (missing) { setMessage(`${missing.label} is required.`); return; }
    const payload = {};
    visible.forEach((f) => {
      const value = values[f.name];
      const changed = JSON.stringify(value) !== JSON.stringify(initial[f.name]);
      if (record && !f.always ? changed : value !== "") payload[f.name] = serialise(f, value);
    });
    if (record && !Object.keys(payload).length) { onCancel?.(); return; }
    setBusy(true);
    try {
      await onSubmit(payload);
    } catch (error) {
      setErrors(error.fields || {});
      setMessage(error.message);
    } finally {
      setBusy(false);
    }
  }

  return (
    <form onSubmit={submit}>
      <div className="form-grid">
        {visible.map((field) => (
          <div key={field.name} className={`field ${field.full || ["textarea", "list"].includes(field.type) ? "full" : ""}`}>
            {field.type !== "checkbox" && <label htmlFor={`f-${field.name}`}>{field.label}{field.required && " *"}</label>}
            <Control field={field} value={values[field.name]} values={values} onBusy={setUploading}
              url={record?.[field.name.replace(/_?file_id$/, "") + "_url"] || record?.file_url}
              onChange={(value) => setValues((v) => ({ ...v, [field.name]: value }))} />
            {field.help && <small className="muted">{field.help}</small>}
            {errors[field.name] && <small className="field-error">{[].concat(errors[field.name])[0]}</small>}
          </div>
        ))}
      </div>
      {children}
      {message && <p className="form-error" role="alert">{message}</p>}
      <div className="modal-actions">
        {onCancel && <Button variant="secondary" onClick={onCancel}>Cancel</Button>}
        <Button type="submit" loading={busy} disabled={uploading}>{submitLabel}</Button>
      </div>
    </form>
  );
}

export function FormModal({ title, onClose, wide, intro, ...props }) {
  return (
    <Modal title={title} onClose={onClose} wide={wide}>
      {intro}
      <Form {...props} onCancel={onClose} />
    </Modal>
  );
}
