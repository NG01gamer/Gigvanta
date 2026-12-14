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
  if (!r.ok) {
    const err = errorFrom(r.status, data);
    // A refused new chat comes without an error body, its reason in a header
    // (minor_contact, restricted, unavailable ...). It is read like a hint when
    // the browser lets the page see it; otherwise messages.js asks contact_check.
    const refusal = r.headers && typeof r.headers.get === 'function' ? r.headers.get('X-Gigvanta-Refusal') : null;
    if (refusal && !err.hint) err.hint = refusal.trim();
    throw err;
  }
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
export async function rest(method, path, opts = {}) {
  try {
    return await restOnce(method, path, opts);
  } catch (err) {
    // A suspended account's refused write says whom to write to (core/refusals.js).
    // So does a signed-out support request while too many arrive at once.
    if (err instanceof ApiError && (err.hint === 'suspended' || err.hint === 'support_busy')) {
      err.contact = await suspensionContact();
    }
    throw err;
  }
}

let contactAsk = null;

/**
 * suspensionContact() -> the address a suspended account writes to (rpc/suspension_contact,
 * also signed out), or null when the owner hasn't set one or it can't be read. Asked once
 * per page; a failed ask is tried again next time.
 */
export function suspensionContact() {
  if (!contactAsk) {
    contactAsk = restOnce('POST', 'rpc/suspension_contact', { body: {}, auth: false })
      .then(({ data }) => (typeof data === 'string' && data.trim() ? data.trim() : null))
      .catch(() => { contactAsk = null; return null; });
  }
  return contactAsk;
}

async function restOnce(method, path, { query, body, prefer, count = false, auth = true, asUser, signal } = {}) {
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

/**
 * rpcWithToken(name, args, token) -> the function's result, asked with that access
 * token only (no refresh, no retry): for a session not stored yet, such as the
 * one a sign-up just made.
 */
export async function rpcWithToken(name, args, token) {
  if (!isConfigured()) throw offline();
  const headers = { apikey: cfg.anonKey, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' };
  const { data } = await send(`${cfg.url}/rest/v1/rpc/${name}`, { method: 'POST', headers, body: args || {} });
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

// ---------------------------------------------------------------------------
// Storage (the private buckets for ID files and for the admins' marketing
// files). Storage answers most refusals with HTTP 400 and the real status in
// the body's statusCode, so the error carries that one. Nothing here sends x-upsert: replacing a file is a
// delete and then an upload.
// ---------------------------------------------------------------------------

const storagePath = (bucket, path) => [bucket, ...String(path).split('/')].map(encodeURIComponent).join('/');

function storageError(status, body) {
  const b = body && typeof body === 'object' && !Array.isArray(body) ? body : {};
  const inner = Number(b.statusCode);
  return new ApiError({
    status: Number.isInteger(inner) && inner >= 400 && inner < 600 ? inner : status,
    code: typeof b.code === 'string' ? b.code : b.error,
    message: b.message || (typeof body === 'string' ? body : undefined),
    body,
  });
}

const expiredToken = (err) => err.status === 401 || /jwt|token/i.test(`${err.message || ''} ${err.code || ''}`);

/**
 * The signed-in user's request to Storage, sent once and, when the token was
 * refused as expired, once more with a fresh one. raw: the body as it is (a Blob);
 * otherwise it goes as JSON. asUser: only that account's token will do.
 */
async function storageRequest(method, path, { body, raw, contentType, asUser, signal, bytes = false } = {}) {
  if (!isConfigured()) throw offline();
  const tokenFor = async (o) => {
    const tk = await cfg.getToken(asUser ? { ...o, asUser } : o);
    if (!tk) throw new ApiError({ status: 401, message: 'signed out' });
    return tk;
  };
  const once = async (token) => {
    const headers = { apikey: cfg.anonKey, Authorization: `Bearer ${token}` };
    if (raw !== undefined) headers['Content-Type'] = contentType;
    else if (body !== undefined) headers['Content-Type'] = 'application/json';
    let r;
    try {
      r = await fetch(`${cfg.url}/storage/v1/${path}`, {
        method, headers, signal, body: raw !== undefined ? raw : body === undefined ? undefined : JSON.stringify(body),
      });
    } catch (e) {
      if (signal && signal.aborted) throw e;
      throw new ApiError({ status: 0, message: (e && e.message) || 'network' });
    }
    if (r.ok && bytes) return r.arrayBuffer();
    const data = await parse(r);
    if (!r.ok) throw storageError(r.status, data);
    return data;
  };
  const token = await tokenFor({});
  try {
    return await once(token);
  } catch (err) {
    if (!(err instanceof ApiError) || !expiredToken(err)) throw err;
    const fresh = await tokenFor({ forceRefresh: true });
    if (fresh === token) throw err;
    return once(fresh);
  }
}

/**
 * storageUpload(bucket, path, file, contentType) -> Promise<void>. contentType is
 * the type the caller checked from the file's bytes, never file.type unchecked.
 */
export async function storageUpload(bucket, path, file, contentType, { asUser, signal } = {}) {
  if (!contentType || typeof contentType !== 'string') throw new Error('storageUpload needs the checked content type');
  await storageRequest('POST', `object/${storagePath(bucket, path)}`, { raw: file, contentType, asUser, signal });
}

/** storageSign(bucket, path, expiresIn = 60) -> the signed path ("/object/sign/…?token=…") for storageFetch. */
export async function storageSign(bucket, path, expiresIn = 60, { asUser, signal } = {}) {
  const data = await storageRequest('POST', `object/sign/${storagePath(bucket, path)}`,
                                    { body: { expiresIn }, asUser, signal });
  const url = data && (data.signedURL || data.signedUrl);
  if (typeof url !== 'string') throw new ApiError({ status: 500, message: 'no signed URL' });
  return url;
}

/**
 * storageFetch(signedPath) -> Promise<ArrayBuffer>: the file's bytes, never a Blob
 * typed by the server's Content-Type (that type is whatever the uploader declared).
 * Only a signed object path of this project is fetched.
 */
export async function storageFetch(signedPath, { signal } = {}) {
  if (!isConfigured()) throw offline();
  if (typeof signedPath !== 'string' || !/^\/object\/sign\/[^?#]+\?token=/.test(signedPath)) {
    throw new Error('storageFetch takes a signed object path');
  }
  let r;
  try {
    r = await fetch(`${cfg.url}/storage/v1${signedPath}`, { method: 'GET', headers: { apikey: cfg.anonKey }, signal });
  } catch (e) {
    if (signal && signal.aborted) throw e;
    throw new ApiError({ status: 0, message: (e && e.message) || 'network' });
  }
  if (!r.ok) throw storageError(r.status, await parse(r));
  return r.arrayBuffer();
}

/**
 * storageDownload(bucket, path) -> Promise<ArrayBuffer>: a file the signed-in
 * user may read, fetched with their own token (never a public or signed link).
 * The caller types it by its bytes, as storageFetch's callers do.
 */
export async function storageDownload(bucket, path, { asUser, signal } = {}) {
  return storageRequest('GET', `object/authenticated/${storagePath(bucket, path)}`, { asUser, signal, bytes: true });
}

/** storageList(bucket, prefix) -> the names of the files directly in the folder `prefix` that the caller may see. */
export async function storageList(bucket, prefix, { asUser, signal } = {}) {
  const data = await storageRequest('POST', `object/list/${encodeURIComponent(bucket)}`,
                                    { body: { prefix, limit: 100, offset: 0 }, asUser, signal });
  return (Array.isArray(data) ? data : []).filter((o) => o && o.id && typeof o.name === 'string').map((o) => o.name);
}

/**
 * storageRemove(bucket, paths) -> the paths Storage deleted. Paths that aren't
 * there, or that the caller may not delete, are left out without an error.
 */
export async function storageRemove(bucket, paths, { asUser, signal } = {}) {
  const list = [...paths];
  if (!list.length) return [];
  const data = await storageRequest('DELETE', `object/${encodeURIComponent(bucket)}`,
                                    { body: { prefixes: list }, asUser, signal });
  return (Array.isArray(data) ? data : []).map((o) => o && o.name).filter((n) => typeof n === 'string');
}
