// Toast messages and confirmation dialogs.
import { createContext, useCallback, useContext, useMemo, useRef, useState } from "react";
import { CheckCircle2, AlertTriangle, X } from "lucide-react";
import { Button, Modal } from "./kit.jsx";

const FeedbackContext = createContext(null);
export const useFeedback = () => useContext(FeedbackContext);

export function FeedbackProvider({ children }) {
  const [toasts, setToasts] = useState([]);
  const [dialog, setDialog] = useState(null);
  const [text, setText] = useState("");
  const counter = useRef(0);

  const dismiss = useCallback((id) => setToasts((list) => list.filter((t) => t.id !== id)), []);
  const push = useCallback((message, tone) => {
    const id = ++counter.current;
    setToasts((list) => [...list.slice(-3), { id, message, tone }]);
    setTimeout(() => dismiss(id), tone === "error" ? 7000 : 4000);
  }, [dismiss]);

  const value = useMemo(() => ({
    success: (message) => push(message, "success"),
    error: (error) => push(error?.message || String(error), "error"),
    /** Resolves to false when cancelled, otherwise true (or the typed text when `input` is set). */
    confirm: (options) => new Promise((resolve) => { setText(""); setDialog({ ...options, resolve }); }),
    /** Runs an action and reports the outcome. */
    async run(action, message) {
      try {
        const result = await action();
        if (message) push(message, "success");
        return result ?? true;
      } catch (error) {
        push(error.message, "error");
        return false;
      }
    },
  }), [push]);

  const close = (result) => { dialog.resolve(result); setDialog(null); };

  return (
    <FeedbackContext.Provider value={value}>
      {children}
      {dialog && (
        <Modal title={dialog.title || "Please confirm"} onClose={() => close(false)}>
          <form onSubmit={(e) => { e.preventDefault(); close(dialog.input ? text.trim() || (dialog.optional ? " " : false) : true); }}>
            {dialog.message && <p className="muted">{dialog.message}</p>}
            {dialog.input && (
              <label className="field">
                <span>{dialog.input}{!dialog.optional && " *"}</span>
                <textarea rows={3} value={text} onChange={(e) => setText(e.target.value)} required={!dialog.optional} maxLength={300} autoFocus />
              </label>
            )}
            <div className="modal-actions">
              <Button variant="secondary" onClick={() => close(false)}>Cancel</Button>
              <Button type="submit" variant={dialog.danger ? "danger" : "primary"}>{dialog.action || "Confirm"}</Button>
            </div>
          </form>
        </Modal>
      )}
      <div className="toasts" role="status" aria-live="polite">
        {toasts.map((t) => (
          <div key={t.id} className={`toast ${t.tone}`}>
            {t.tone === "success" ? <CheckCircle2 size={18} /> : <AlertTriangle size={18} />}
            <span>{t.message}</span>
            <button type="button" onClick={() => dismiss(t.id)} aria-label="Dismiss"><X size={15} /></button>
          </div>
        ))}
      </div>
    </FeedbackContext.Provider>
  );
}
