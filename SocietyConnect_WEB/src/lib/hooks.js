import { useCallback, useEffect, useRef, useState } from "react";

/** Loads data with loading / error state. Reloads when `deps` change; `reload()` refreshes quietly. */
export function useFetch(loader, deps = [], { interval } = {}) {
  const [state, setState] = useState({ data: null, error: null, loading: true });
  const latest = useRef(0);
  const loaderRef = useRef(loader);
  loaderRef.current = loader;

  const load = useCallback(async (quiet) => {
    const ticket = ++latest.current;
    if (!quiet) setState((s) => ({ ...s, loading: true, error: null }));
    try {
      const data = await loaderRef.current();
      if (ticket === latest.current) setState({ data, error: null, loading: false });
    } catch (error) {
      if (ticket === latest.current) setState((s) => ({ data: quiet ? s.data : null, error: quiet ? s.error : error, loading: false }));
    }
  }, []);

  // eslint-disable-next-line react-hooks/exhaustive-deps
  useEffect(() => { load(false); return () => { latest.current++; }; }, deps);

  useEffect(() => {
    if (!interval) return undefined;
    const timer = setInterval(() => { if (!document.hidden) load(true); }, interval);
    return () => clearInterval(timer);
  }, [interval, load]);

  const reload = useCallback(() => load(true), [load]);
  return { ...state, reload };
}

export function useDebounced(value, delay = 350) {
  const [result, setResult] = useState(value);
  useEffect(() => {
    const timer = setTimeout(() => setResult(value), delay);
    return () => clearTimeout(timer);
  }, [value, delay]);
  return result;
}
