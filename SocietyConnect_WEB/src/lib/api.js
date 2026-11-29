// Small fetch client: bearer token in memory, refresh token in an httpOnly cookie.
let accessToken = null;
let societyId = readSociety();
let refreshing = null;
let onSessionEnd = () => {};

function readSociety() {
  try { return Number(localStorage.getItem("sc.society")) || null; } catch { return null; }
}

export const session = {
  setToken(token) { accessToken = token; },
  get societyId() { return societyId; },
  setSociety(id) {
    societyId = id;
    try { id ? localStorage.setItem("sc.society", id) : localStorage.removeItem("sc.society"); } catch { /* ignore */ }
  },
  onEnd(handler) { onSessionEnd = handler; },
};

export class ApiError extends Error {
  constructor(message, status, fields) {
    super(message);
    this.status = status;
    this.fields = fields || {};
  }
}

export function refreshSession() {
  // one refresh at a time, shared by every waiting request
  refreshing ??= fetch("/api/auth/refresh/", { method: "POST", headers: { "Content-Type": "application/json" }, body: "{}" })
    .then(async (response) => {
      if (!response.ok) return null;
      const data = await response.json();
      accessToken = data.access;
      return data.user;
    })
    .catch(() => null)
    .finally(() => { refreshing = null; });
  return refreshing;
}

async function send(path, options, retry = true) {
  const headers = { ...(options.headers || {}) };
  if (accessToken) headers.Authorization = `Bearer ${accessToken}`;
  if (societyId) headers["X-Society-Id"] = String(societyId);
  let response;
  try {
    response = await fetch(`/api${path}`, { ...options, headers });
  } catch {
    throw new ApiError("Cannot reach the server. Check that the API is running.", 0);
  }
  if (response.status === 401 && retry && !path.startsWith("/auth/login")) {
    if (await refreshSession()) return send(path, options, false);
    onSessionEnd();
  }
  return response;
}

async function parse(response) {
  if (response.status === 204) return null;
  const isJson = response.headers.get("content-type")?.includes("application/json");
  const data = isJson ? await response.json() : null;
  if (!response.ok) {
    const fallback = response.status >= 500 ? "The server could not complete the request." : "The request failed.";
    throw new ApiError(data?.detail || fallback, response.status, data?.errors);
  }
  return data;
}

export function query(params = {}) {
  const search = new URLSearchParams();
  Object.entries(params).forEach(([key, value]) => {
    if (value !== undefined && value !== null && value !== "") search.set(key, value);
  });
  const text = search.toString();
  return text ? `?${text}` : "";
}

const json = (method) => (path, body) =>
  send(path, { method, headers: { "Content-Type": "application/json" }, body: JSON.stringify(body ?? {}) }).then(parse);

export const api = {
  get: (path, params) => send(path + query(params), { method: "GET" }).then(parse),
  post: json("POST"),
  put: json("PUT"),
  patch: json("PATCH"),
  delete: (path) => send(path, { method: "DELETE" }).then(parse),
  upload(file) {
    const body = new FormData();
    body.append("file", file);
    return send("/files/", { method: "POST", body }).then(parse);
  },
  async download(path, filename, params) {
    const response = await send(path + query(params), { method: "GET" });
    if (!response.ok) await parse(response);
    const url = URL.createObjectURL(await response.blob());
    const link = Object.assign(document.createElement("a"), { href: url, download: filename });
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 5000);
  },
  // resource helpers
  list: (entity, params) => api.get(`/resources/${entity}/`, params),
  read: (entity, id) => api.get(`/resources/${entity}/${id}/`),
  create: (entity, data) => api.post(`/resources/${entity}/`, data),
  update: (entity, id, data) => api.patch(`/resources/${entity}/${id}/`, data),
  remove: (entity, id) => api.delete(`/resources/${entity}/${id}/`),
};
