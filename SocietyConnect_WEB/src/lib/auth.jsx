import { createContext, useCallback, useContext, useEffect, useMemo, useState } from "react";
import { api, refreshSession, session } from "./api.js";

const AuthContext = createContext(null);
export const useAuth = () => useContext(AuthContext);

const emptyLookups = {
  buildings: [], flats: [], my_flats: [], staff: [], vendors: [], expense_categories: [], billing_heads: [], amenities: [],
  vehicles: [], inside_visitors: [], complaints: [], emergency_categories: [], emergency_contacts: [],
};

function pickSociety(user) {
  const ids = user.societies.map((s) => s.id);
  const id = ids.includes(session.societyId) ? session.societyId : ids[0] ?? null;
  session.setSociety(id);
  return id;
}

export function AuthProvider({ children }) {
  const [user, setUser] = useState(null);
  const [ready, setReady] = useState(false);
  const [societyId, setSocietyId] = useState(null);
  const [lookups, setLookups] = useState(emptyLookups);
  const [badges, setBadges] = useState({});

  const accept = useCallback((next) => {
    setSocietyId(next ? pickSociety(next) : null);
    setUser(next);
  }, []);

  useEffect(() => {
    session.onEnd(() => { session.setToken(null); accept(null); });
    refreshSession().then((next) => { accept(next); setReady(true); });
  }, [accept]);

  const refreshLookups = useCallback(
    () => api.get("/lookups/").then((data) => setLookups({ ...emptyLookups, ...data })).catch(() => {}), []);
  const refreshBadges = useCallback(() => api.get("/badges/").then(setBadges).catch(() => {}), []);

  useEffect(() => {
    if (!user || !societyId) { setLookups(emptyLookups); setBadges({}); return undefined; }
    refreshLookups();
    refreshBadges();
    const timer = setInterval(() => { if (!document.hidden) refreshBadges(); }, 20000);
    return () => clearInterval(timer);
  }, [user, societyId, refreshLookups, refreshBadges]);

  const value = useMemo(() => ({
    user,
    ready,
    societyId,
    society: user?.societies.find((s) => s.id === societyId) || null,
    myFlats: user?.flats.filter((f) => f.society_id === societyId) || [],
    lookups,
    badges,
    refreshLookups,
    refreshBadges,
    role: user?.role,
    can: (entity, action = "view") => Boolean(user?.permissions?.[entity]?.[action]),
    locked: (entity, column) => Boolean(user?.permissions?.[entity]?.locked?.includes(column)),
    async login(email, password) {
      const data = await api.post("/auth/login/", { email, password });
      session.setToken(data.access);
      accept(data.user);
      return data.user;
    },
    async logout() {
      await api.post("/auth/logout/").catch(() => {});
      session.setToken(null);
      session.setSociety(null);
      accept(null);
    },
    endSession() { session.setToken(null); accept(null); },
    async reloadUser() { accept(await api.get("/auth/me/")); },
    switchSociety(id) { session.setSociety(id); setSocietyId(id); },
  }), [user, ready, societyId, lookups, badges, refreshLookups, refreshBadges, accept]);

  return <AuthContext.Provider value={value}>{children}</AuthContext.Provider>;
}
