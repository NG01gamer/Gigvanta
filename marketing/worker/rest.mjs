// A small client for Gigvanta's database (PostgREST) and file store, used by
// the workers with the service key. The key comes from the environment only
// (SUPABASE_URL, SUPABASE_SERVICE_KEY: GitHub Actions secrets in CI) and never
// appears in an error or a log line.

export const BUCKET = 'marketing';

// Names of every secret the workers may hold; redact() hides their values.
export const SECRET_NAMES = ['SUPABASE_SERVICE_KEY', 'ANTHROPIC_API_KEY', 'YOUTUBE_CLIENT_SECRET', 'YOUTUBE_REFRESH_TOKEN',
  'META_ACCESS_TOKEN', 'TIKTOK_CLIENT_SECRET', 'TIKTOK_REFRESH_TOKEN', 'ELEVENLABS_API_KEY', 'YOUTUBE_CLIENT_ID', 'TIKTOK_CLIENT_KEY'];

/** A message safe to store or print: secrets, tokens and signed links taken out, at most 500 characters. */
export function redact(message, env = process.env) {
  let s = String(message ?? '');
  for (const name of SECRET_NAMES) {
    const v = env[name];
    if (v && v.length >= 6) s = s.split(v).join('[secret]');
  }
  s = s.replace(/(access_token|refresh_token|client_secret|token|key|signature)=[^&\s"']+/gi, '$1=[secret]')
    .replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/g, 'Bearer [secret]')
    .replace(/\/storage\/v1\/object\/sign\/[^\s"']+/g, '/storage/v1/object/sign/[link]');
  return s.length > 500 ? `${s.slice(0, 497)}...` : s;
}

export function restFromEnv(env = process.env, fetchImpl = fetch) {
  const url = (env.SUPABASE_URL || '').replace(/\/+$/, '');
  const key = env.SUPABASE_SERVICE_KEY || '';
  if (!url || !key) return null;
  return restClient({ url, key, fetchImpl, env });
}

export function restClient({ url, key, fetchImpl = fetch, env = process.env }) {
  const base = String(url).replace(/\/+$/, '');
  const auth = { apikey: key, Authorization: `Bearer ${key}` };

  async function call(method, path, { query, body, headers = {}, raw = false } = {}) {
    const u = new URL(base + path);
    for (const [k, v] of Object.entries(query || {})) if (v !== undefined && v !== null) u.searchParams.set(k, String(v));
    const isBytes = body instanceof Uint8Array || body instanceof ArrayBuffer;
    const r = await fetchImpl(u.toString(), {
      method,
      headers: { ...auth, ...(body !== undefined && !isBytes ? { 'Content-Type': 'application/json' } : {}), ...headers },
      body: body === undefined ? undefined : isBytes ? body : JSON.stringify(body),
    });
    if (!r.ok) {
      const text = await r.text().catch(() => '');
      throw new Error(redact(`${method} ${u.pathname} -> ${r.status} ${text.slice(0, 300)}`, { ...env, SUPABASE_SERVICE_KEY: key }));
    }
    if (raw) return Buffer.from(await r.arrayBuffer());
    const text = await r.text();
    return text ? JSON.parse(text) : null;
  }

  return {
    /** GET rows: select('marketing_ads', {status: 'eq.scheduled', limit: 10}) */
    select: (table, query = {}) => call('GET', `/rest/v1/${table}`, { query }),
    /** POST rows, returning them. */
    insert: (table, rows, { returning = true } = {}) => call('POST', `/rest/v1/${table}`, { body: rows,
      headers: { Prefer: returning ? 'return=representation' : 'return=minimal' } }),
    /** PATCH the rows matching `match` ({id: 'eq.<uuid>'}), returning them. */
    update: (table, match, patch) => call('PATCH', `/rest/v1/${table}`, { query: match, body: patch, headers: { Prefer: 'return=representation' } }),
    /** Store a file in the private bucket (replacing one with the same key). */
    upload: (key, bytes, contentType) => call('POST', `/storage/v1/object/${BUCKET}/${key}`, { body: bytes,
      headers: { 'Content-Type': contentType, 'x-upsert': 'true', 'Cache-Control': 'no-store' } }),
    /** Remove files from the bucket. */
    remove: (keys) => call('DELETE', `/storage/v1/object/${BUCKET}`, { body: { prefixes: keys } }),
    /** Read a file back from the bucket. */
    download: (key) => call('GET', `/storage/v1/object/${BUCKET}/${key}`, { raw: true }),
    /** A short-lived link to a file (for a platform that fetches the video itself). */
    signedUrl: async (key, expiresIn = 3600) => {
      const r = await call('POST', `/storage/v1/object/sign/${BUCKET}/${key}`, { body: { expiresIn } });
      const path = r.signedURL || r.signedUrl;
      return path.startsWith('http') ? path : `${base}/storage/v1${path.startsWith('/') ? '' : '/'}${path}`;
    },
  };
}

/** One row in the activity log (marketing_events). Never throws: logging must not stop the work. */
export async function logEvent(rest, { source, kind, ad_id = null, details = {} }, log = console.log) {
  log(`[${source}] ${kind}${ad_id ? ` ${ad_id}` : ''}${details && Object.keys(details).length ? ` ${JSON.stringify(details).slice(0, 300)}` : ''}`);
  if (!rest) return;
  try {
    await rest.insert('marketing_events', { source, kind, ad_id, details }, { returning: false });
  } catch (e) {
    log(`(could not write the event: ${redact(e.message)})`);
  }
}

/** The settings the workers use: never who changed them or when (updated_by is an admin's account id). */
export const SETTINGS_COLUMNS = ['automation_enabled', 'emergency_stop', 'concepts_per_day', 'variants_per_concept', 'formats', 'languages',
  'ai_enabled', 'ai_monthly_budget_usd', 'paid_ads_budget_czk'];

/** The settings row (id 1), those columns only. */
export async function readSettings(rest) {
  const rows = await rest.select('marketing_settings', { id: 'eq.1', select: SETTINGS_COLUMNS.join(',') });
  if (!rows || !rows[0]) throw new Error('marketing_settings has no row 1');
  return Object.fromEntries(SETTINGS_COLUMNS.map((k) => [k, rows[0][k]]));
}
