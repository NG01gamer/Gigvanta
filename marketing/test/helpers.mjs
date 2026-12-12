// Test doubles: an in-memory stand-in for the database REST API (the same
// methods as worker/rest.mjs) and a fetch that answers by URL.

const matches = (row, query) => Object.entries(query).every(([k, v]) => {
  if (['select', 'order', 'limit'].includes(k)) return true;
  const s = String(v);
  const val = row[k];
  if (s.startsWith('eq.')) return String(val) === s.slice(3);
  if (s.startsWith('lte.')) return val !== null && val !== undefined && String(val) <= s.slice(4);
  if (s.startsWith('gte.')) return val !== null && val !== undefined && String(val) >= s.slice(4);
  if (s === 'not.is.null') return val !== null && val !== undefined;
  if (s.startsWith('lt.')) return val !== null && val !== undefined && String(val) < s.slice(3);
  if (s.startsWith('in.(')) return s.slice(4, -1).split(',').includes(String(val));
  return true;
});

export function fakeRest(tables = {}) {
  const db = JSON.parse(JSON.stringify(tables));
  const calls = [];
  const files = {};
  return {
    db, calls, files,
    async select(table, query = {}) {
      calls.push(['select', table, query]);
      return (db[table] || []).filter((r) => matches(r, query)).slice(0, query.limit || 1000);
    },
    async insert(table, rows) {
      calls.push(['insert', table, rows]);
      (db[table] ||= []).push(...(Array.isArray(rows) ? rows : [rows]));
      return rows;
    },
    async update(table, match, patch) {
      calls.push(['update', table, match, patch]);
      const hit = (db[table] || []).filter((r) => matches(r, match));
      for (const r of hit) Object.assign(r, patch);
      return hit;
    },
    async upload(key, bytes, type) { calls.push(['upload', key, type]); files[key] = bytes; },
    async remove(keys) { calls.push(['remove', keys]); for (const k of keys) delete files[k]; },
    async download(key) { calls.push(['download', key]); return files[key] || Buffer.from('fake video bytes'); },
    async signedUrl(key) { calls.push(['signedUrl', key]); return `http://127.0.0.1/storage/v1/object/sign/marketing/${key}?token=abc`; },
    writes() { return calls.filter((c) => ['insert', 'update', 'upload', 'remove'].includes(c[0])); },
  };
}

/**
 * fakeFetch([[method, urlRegex, reply], ...]) -> fetch; reply is (req) => {status, body, headers} or an object.
 * Unmatched requests fail the test. fetch.requests lists every request.
 */
export function fakeFetch(routes) {
  const requests = [];
  const f = async (url, init = {}) => {
    const method = (init.method || 'GET').toUpperCase();
    const req = { url: String(url), method, headers: init.headers || {}, body: init.body };
    requests.push(req);
    const route = routes.find(([m, re]) => m === method && re.test(req.url));
    if (!route) throw new Error(`unexpected request ${method} ${req.url}`);
    const r = typeof route[2] === 'function' ? route[2](req, requests) : route[2];
    const body = typeof r.body === 'string' ? r.body : JSON.stringify(r.body ?? {});
    return new Response(body, { status: r.status || 200, headers: { 'content-type': 'application/json', ...(r.headers || {}) } });
  };
  f.requests = requests;
  return f;
}

export const formOf = (body) => Object.fromEntries(new URLSearchParams(String(body)));
