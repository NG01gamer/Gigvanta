// The small fetch wrapper for Supabase: REST (PostgREST), RPC and Auth (GoTrue).
// Every request carries the anon key; signed in, it also carries the user's
// access token. Only these headers are ever sent: apikey, authorization,
// content-type, prefer and range (the gateway's preflight allows no others).
//
// Nothing here touches document or window at import time (node --test imports it).

export class ApiError extends Error {
  /** {status, code?, hint?, details?, message?, body?}; status 0 means the server couldn't be reached. */
  constructor({ status, code, hint, details, message, body } = {}) {
    super(message || (status ? `HTTP ${status}` : 'network'));
    this.name = 'ApiError';
    this.status = status ?? 0;
    if (code !== undefined && code !== null) this.code = String(code);
    if (hint) this.hint = hint;
    if (details) this.details = details;
    this.body = body;
  }
}

let cfg = { url: null, anonKey: null, getToken: async () => null };

/**
 * configure({url, anonKey, getToken: ({forceRefresh, asUser}) => Promise<string|null>})
 * getToken with asUser gives only that account's token, or null.
 */
export function configure(c) {
  cfg = { ...cfg, ...c };
  if (cfg.url) cfg.url = String(cfg.url).replace(/\/+$/, '');
}

/** False when the page has no Supabase address (a plain download site). */
export function isConfigured() {
  return !!(cfg.url && cfg.anonKey);
}

function offline() {
  return new ApiError({ status: 0, code: 'offline_site', message: 'no server configured' });
}

async function parse(r) {
  const text = await r.text();
  if (!text) return null;
  try { return JSON.parse(text); } catch { return text; }
}

function errorFrom(status, body) {
  const b = body && typeof body === 'object' && !Array.isArray(body) ? body : {};
  // PostgREST: {code, message, details, hint}. GoTrue: {code (number), error_code, msg | error_description}.
  const code = b.error_code || (typeof b.code === 'string' ? b.code : undefined) || b.error;
  return new ApiError({
    status, code, hint: b.hint, details: b.details,
    message: b.message || b.msg || b.error_description || (typeof body === 'string' ? body : undefined),
    body,
  });
}

async function send(url, { method = 'GET', headers, body, signal }) {
  let r;
  try {
    r = await fetch(url, {
      method, headers, signal, body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch (e) {
    if (signal && signal.aborted) throw e;
    throw new ApiError({ status: 0, message: (e && e.message) || 'network' });
  }
  const data = await parse(r);
  if (!r.ok) throw errorFrom(r.status, data);
  return { data, headers: r.headers };
}

function withQuery(path, query) {
  if (!query) return path;
  const q = query instanceof URLSearchParams ? query : new URLSearchParams(
    Object.entries(query).filter(([, v]) => v !== undefined && v !== null).map(([k, v]) => [k, String(v)]));
  const s = q.toString();
  if (!s) return path;
  return `${path}${path.includes('?') ? '&' : '?'}${s}`;
}

/** "0-19/57" -> 57, "*\/0" -> 0 */
function totalFrom(range) {
  const m = /\/(\d+)\s*$/.exec(range || '');
  return m ? Number(m[1]) : undefined;
}

/**
 * rest(method, path, {query?, body?, prefer?, count?, auth = true, asUser?, signal?}) -> {data, count?}
 * On a 401 it asks for a fresh token once and retries once.
 * asUser: the account this must go out as. When the token ready to send (first or
 * retried) is not that account's, because another one is signed in by then, it
 * throws 401 "signed out" instead of sending.
 */
export async function rest(method, path, { query, body, prefer, count = false, auth = true, asUser, signal } = {}) {
  if (!isConfigured()) throw offline();
  const url = `${cfg.url}/rest/v1/${withQuery(String(path).replace(/^\/+/, ''), query)}`;
  const prefs = [prefer, count ? 'count=exact' : null].filter(Boolean).join(', ');
  const build = (token) => {
    const h = { apikey: cfg.anonKey, Authorization: `Bearer ${token || cfg.anonKey}` };
    if (body !== undefined) h['Content-Type'] = 'application/json';
    if (prefs) h.Prefer = prefs;
    return h;
  };
  const tokenFor = async (o) => {
    const t = await cfg.getToken(asUser ? { ...o, asUser } : o);
    if (asUser && !t) throw new ApiError({ status: 401, message: 'signed out' });
    return t;
  };
  let token = auth || asUser ? await tokenFor({}) : null;
  let res;
  try {
    res = await send(url, { method, headers: build(token), body, signal });
  } catch (err) {
    if (!(err instanceof ApiError) || err.status !== 401) throw err;
    // Signed out, PostgREST answers a refused write with 401: that is not an ended session.
    if (!token) { err.signedOut = true; throw err; }
    const fresh = await tokenFor({ forceRefresh: true });
    if (!fresh || fresh === token) throw err;
    token = fresh;
    res = await send(url, { method, headers: build(token), body, signal });
  }
  const out = { data: res.data };
  if (count) out.count = totalFrom(res.headers.get('content-range'));
  return out;
}

/** rpc(name, args, opts) -> the function's result */
export async function rpc(name, args = {}, opts = {}) {
  const { data } = await rest('POST', `rpc/${name}`, { ...opts, body: args || {} });
  return data;
}

/** authRequest(method, path, body, {token?, signal?}) -> GoTrue's JSON answer */
export async function authRequest(method, path, body, { token, signal } = {}) {
  if (!isConfigured()) throw offline();
  const headers = { apikey: cfg.anonKey, Authorization: `Bearer ${token || cfg.anonKey}` };
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const { data } = await send(`${cfg.url}/auth/v1/${String(path).replace(/^\/+/, '')}`, { method, headers, body, signal });
  return data;
}
