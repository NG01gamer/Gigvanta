// Shared Playwright fixtures and local-stack helpers for the website tests.
//
// `test` fails a test on any page error, any CSP violation and any app
// console.error. Chromium's own "Failed to load resource:" lines are ignored,
// because many tests trigger refused requests on purpose.
//
// Test data never collides: the stack is shared and never reset between runs,
// so every row a test seeds carries its unique `tag`.
import { test as base, expect } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const STACK = fileURLToPath(new URL('../../../supabase/dev/stack.sh', import.meta.url));
export const PASSWORD = 'Test-password-123';

// ---------------------------------------------------------------------------
// The local stack
// ---------------------------------------------------------------------------

let envCache;
export function stackEnv() {
  if (envCache) return envCache;
  const env = {
    SUPABASE_URL: process.env.SUPABASE_URL,
    SUPABASE_ANON_KEY: process.env.SUPABASE_ANON_KEY,
    SUPABASE_SERVICE_KEY: process.env.SUPABASE_SERVICE_KEY,
  };
  if (!Object.values(env).every(Boolean)) {
    const out = execFileSync(STACK, ['env'], { encoding: 'utf8' });
    for (const line of out.split('\n')) {
      const i = line.indexOf('=');
      const k = line.slice(0, i);
      if (k in env && !env[k]) env[k] = line.slice(i + 1).trim();
    }
  }
  env.SUPABASE_URL = (env.SUPABASE_URL || '').replace(/\/+$/, '');
  envCache = env;
  return env;
}

/** The current year in Prague; ages count the year only (age = year - birthYear - 1). */
export function pragueYear() {
  return Number(new Intl.DateTimeFormat('en', { timeZone: 'Europe/Prague', year: 'numeric' }).format(new Date()));
}

const rand6 = () => {
  let s = '';
  for (const b of randomBytes(6)) s += (b % 36).toString(36);
  return s;
};

const randLetters6 = () => {
  let s = '';
  for (const b of randomBytes(6)) s += String.fromCharCode(97 + (b % 26));
  return s;
};

export const uniqueEmail = () => `t-${Date.now().toString(36)}-${rand6()}@example.com`;

async function call(method, url, { token, key, body, prefer } = {}) {
  const { SUPABASE_ANON_KEY } = stackEnv();
  const headers = { apikey: key || SUPABASE_ANON_KEY, 'Content-Type': 'application/json' };
  if (token || key) headers.Authorization = `Bearer ${token || key}`;
  if (prefer) headers.Prefer = prefer;
  const r = await fetch(url, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
  const text = await r.text();
  let data = null;
  try { data = text ? JSON.parse(text) : null; } catch { data = text; }
  if (!r.ok) {
    const err = new Error(`${method} ${url} -> ${r.status} ${text}`);
    err.status = r.status;
    err.body = data;
    throw err;
  }
  return data;
}

const restUrl = (path) => `${stackEnv().SUPABASE_URL}/rest/v1/${path.replace(/^\/+/, '')}`;

/** The session as the website stores it in localStorage['gv.session'] (js/api/auth.js).
 *  expiresAt is in seconds since the epoch, like GoTrue's expires_at. */
export function toStoredSession(s) {
  return {
    accessToken: s.access_token,
    refreshToken: s.refresh_token,
    expiresAt: s.expires_at || Math.floor(Date.now() / 1000) + (s.expires_in || 3600),
    user: { id: s.user.id, email: s.user.email },
  };
}

// The accounts signUpApi made for the test that is running (a worker runs one test at a time).
let madeInThisTest = [];

/** A new account through GoTrue (the local stack confirms at once).
 *  Employers give a birth year too (30 when age is null): sign-up asks them
 *  for 18 or over since 20261224100000_minor_privacy.sql. forgetBirthYear()
 *  makes an employer like those from before, who gave none. */
/**
 * signUpApi({role, age, name, private}) -> a new signed-up user. New workers' profiles
 * start private on the server; an adult worker's is made public again here unless
 * `private: true`, so the specs written before that keep what they test.
 */
export async function signUpApi({ role = 'worker', age = 20, name, private: keepPrivate = false } = {}) {
  const email = uniqueEmail();
  const data = { full_name: name || (role === 'employer' ? 'Test Employer' : 'Test Worker'), role };
  if ((age === null || age === undefined) && role === 'employer') age = 30;
  if (age !== null && age !== undefined) data.birth_year = pragueYear() - age - 1;
  const s = await call('POST', `${stackEnv().SUPABASE_URL}/auth/v1/signup`, {
    body: { email, password: PASSWORD, data },
  });
  if (!s || !s.access_token) throw new Error('sign-up gave no session (is Confirm email off on the local stack?)');
  madeInThisTest.push(s.user.id);
  if (role === 'worker' && typeof age === 'number' && age >= 18 && !keepPrivate) {
    await call('PATCH', restUrl(`profiles?id=eq.${s.user.id}`), {
      token: s.access_token, body: { private_profile: false }, prefer: 'return=minimal' });
  }
  return { id: s.user.id, email, password: PASSWORD, token: s.access_token, role, name: data.full_name,
           session: s };
}

/** Puts the user's session where the website keeps it and reloads. */
export async function signInPage(page, user) {
  if (!/^https?:/.test(page.url())) await page.goto('/');
  await page.evaluate((v) => localStorage.setItem('gv.session', v), JSON.stringify(toStoredSession(user.session)));
  await page.reload();
}

// A description that meets the listing rules (20261229000000_listing_quality.sql),
// so a job made here can be edited on the website.
// Words that tests search for (a day, a time of day) stay out of it.
export const GOOD_DESCRIPTION = 'Prochazka se psem ve Strasnicich. Dvakrat denne asi hodinu v parku u Gutovky. '
  + 'Pes je klidny labrador, voditko a sacky dostanete od nas. Hodi se pro kazdeho, kdo ma rad psy a pohyb.';

/** Like new_job_body() in supabase/tests/test_backend.py, with a description long enough to edit on the website. */
export function newJobBody(fields = {}) {
  return { title: 'Venceni psa', description: GOOD_DESCRIPTION, category: 'Pet sitting',
           location: 'Praha 10', payment_type: 'hourly', payment: 150, duration: '2 h', remote: false,
           skills: 'dogs', min_age: 15, ...fields };
}

export async function newJobApi(employer, fields = {}) {
  const rows = await call('POST', restUrl('jobs'), { token: employer.token, body: newJobBody(fields),
                                                     prefer: 'return=representation' });
  return rows[0];
}

export async function applyApi(worker, job, msg = 'Rad pomuzu') {
  const rows = await call('POST', restUrl('applications'), {
    token: worker.token, body: { job_id: job.id, cover_message: msg }, prefer: 'return=representation' });
  return rows[0];
}

export async function setStatusApi(user, appId, status, hours) {
  const body = { status };
  if (hours !== undefined) body.hours = hours;
  const rows = await call('PATCH', restUrl(`applications?id=eq.${appId}`), {
    token: user.token, body, prefer: 'return=representation' });
  return rows[0];
}

/** Saves (or with saved = false un-saves) a job for a worker, as the star does. */
export async function saveJobApi(worker, job, saved = true) {
  await call('POST', restUrl('saved_jobs?on_conflict=user_id,job_id'), {
    token: worker.token, body: { user_id: worker.id, job_id: job.id, deleted: !saved },
    prefer: 'resolution=merge-duplicates,return=minimal' });
}

/** A conversation between two users (pair ordered as the server wants), made by `user`. */
export async function conversationApi(user, other, job = null) {
  const [a, b] = [user.id, other.id].sort();
  const rows = await call('POST', restUrl('conversations'), {
    token: user.token, body: { user_a: a, user_b: b, job_id: job ? job.id : null }, prefer: 'return=representation' });
  return rows[0];
}

/** A message from `user` in a conversation. */
export async function messageApi(user, conv, body) {
  const rows = await call('POST', restUrl('messages'), {
    token: user.token, body: { conversation_id: conv.id, body }, prefer: 'return=representation' });
  return rows[0];
}

/** A review by `user` of `target` for a job they completed together. */
export async function reviewApi(user, job, target, rating, comment = '') {
  const body = { job_id: job.id, target_id: target.id, rating };
  if (comment) body.comment = comment;
  const rows = await call('POST', restUrl('reviews'), { token: user.token, body, prefer: 'return=representation' });
  return rows[0];
}

/** The worker confirms a completed job happened (rpc/confirm_completed): the employer may then review them. */
export async function confirmApi(worker, app) {
  return call('POST', restUrl('rpc/confirm_completed'), { token: worker.token, body: { p_application: app.id } });
}

/** `user` blocks `other`, as the Block button does. */
export async function blockApi(user, other) {
  await call('POST', restUrl('blocked_users?on_conflict=blocker_id,blocked_id'), {
    token: user.token, body: { blocker_id: user.id, blocked_id: other.id, deleted: false },
    prefer: 'resolution=merge-duplicates,return=minimal' });
}

/** A Community post by `user`. */
export async function postApi(user, body) {
  const rows = await call('POST', restUrl('posts'), { token: user.token, body: { body }, prefer: 'return=representation' });
  return rows[0];
}

/** A comment by `user` on a post. */
export async function commentApi(user, post, body) {
  const rows = await call('POST', restUrl('post_comments'), {
    token: user.token, body: { post_id: post.id, body }, prefer: 'return=representation' });
  return rows[0];
}

/** REST as `user` (their own token), e.g. to read what only they may see. */
export async function restAs(user, method, path, body) {
  return call(method, restUrl(path), { token: user.token, body,
                                       prefer: method === 'GET' ? undefined : 'return=representation' });
}

/** REST with the service key. Tests only: the website never holds it. */
export async function serviceRest(method, path, body) {
  return call(method, restUrl(path), { key: stackEnv().SUPABASE_SERVICE_KEY, body,
                                       prefer: method === 'GET' ? undefined : 'return=representation' });
}

/** One value from the dev database, as the postgres role (tests only; pytest's _db_scalar). */
export function dbScalar(sql) {
  return execFileSync('docker', ['exec', '-i', '-e', 'PGPASSWORD=postgres', process.env.MICROWORK_DB_CONTAINER || 'microwork-db',
    'psql', '-X', '-qtA', '-v', 'ON_ERROR_STOP=1', '-h', '127.0.0.1', '-U', 'postgres', '-d', 'postgres', '-c', sql],
  { encoding: 'utf8' }).trim();
}

/** The account as an employer's from before sign-up asked for a birth year: none, ever. */
export function forgetBirthYear(user) {
  dbScalar(`update public.private_details set birth_year = null where user_id = '${user.id}';`
           + `delete from private.birth_year_floor where user_id = '${user.id}';`);
  return user;
}

/** What the dev stack's fake Resend (supabase/dev/fake_resend.py) was sent, oldest first. */
export async function fakeResendRequests() {
  const r = await fetch(`http://127.0.0.1:${process.env.MICROWORK_FAKE_RESEND_PORT || 54334}/_fake/requests`);
  if (!r.ok) throw new Error(`fake Resend -> ${r.status}`);
  return r.json();
}

/**
 * Runs `fn` with the email config pointed at the fake Resend: its address,
 * no daily or monthly limit (the stack's own sign-ups and resets would use up
 * the free plan's room) and a Vault key. Puts all three back afterwards.
 * Sending stays off; the minute job keeps running, and email_send_test waits
 * for it.
 */
export async function withFakeResend(fn) {
  const [url, daily, monthly] = dbScalar("select api_url || '|' || coalesce(daily_limit::text, '') || '|' || "
    + "coalesce(monthly_limit::text, '') from private.email_config where id").split('|');
  const hadKey = dbScalar("select count(*) from vault.secrets where name = 'gigvanta_resend_key'") !== '0';
  dbScalar("update private.email_config set api_url = 'http://microwork-fake-resend:8025', daily_limit = null, "
    + 'monthly_limit = null where id');
  if (!hadKey) dbScalar("select vault.create_secret('re_test_key', 'gigvanta_resend_key')");
  try {
    return await fn();
  } finally {
    dbScalar(`update private.email_config set api_url = '${url.replaceAll("'", "''")}', `
      + `daily_limit = ${daily || 'null'}, monthly_limit = ${monthly || 'null'} where id`);
    if (!hadKey) dbScalar("delete from vault.secrets where name = 'gigvanta_resend_key'");
  }
}

/** Makes `user` one of Gigvanta's moderators, as the owner does in the SQL editor. */
export async function makeModerator(user, note = 'website test') {
  await serviceRest('POST', 'moderators', { user_id: user.id, note });
  return user;
}

/** Makes `user` one of Gigvanta's admins (a moderator with more), as the owner does in the SQL editor. */
export async function makeAdmin(user, note = 'website test') {
  await serviceRest('POST', 'admins', { user_id: user.id, note });
  return user;
}

/** The address a suspended account is told to write to on this stack (private.suspension_settings.contact). */
export const SUSPENSION_CONTACT = 'pomoc@example.org';

/** Sets the suspension contact address as the owner does in the SQL editor. The same value every time, so
 *  tests running at once agree on it; the server tests (supabase/tests/test_suspension.py CONTACT) use the
 *  same address and leave it set. (The server suite's email tests mark other accounts' fresh notifications
 *  read, so don't run the browser suite's bell counts while it runs on the same stack.) */
export function useSuspensionContact() {
  dbScalar(`update private.suspension_settings set contact = '${SUSPENSION_CONTACT}' where id`);
  return SUSPENSION_CONTACT;
}

/** An admin suspends `user` (rpc/admin_suspend_account); until: an ISO time or null. */
export async function suspendApi(adminUser, user, reason = 'Website test', until = null) {
  return restAs(adminUser, 'POST', 'rpc/admin_suspend_account', { p_user: user.id, p_reason: reason, p_until: until });
}

/** Today's date on Prague's calendar plus `days`, 'YYYY-MM-DD' (for date fields). */
export function pragueDate(days = 0) {
  const today = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Prague', year: 'numeric', month: '2-digit', day: '2-digit' })
    .format(new Date());
  const d = new Date(`${today}T12:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}

/** The names of the files directly in `prefix` of a bucket, read with the service key (tests only). */
export async function storageListApi(bucket, prefix) {
  const { SUPABASE_URL, SUPABASE_SERVICE_KEY } = stackEnv();
  const r = await fetch(`${SUPABASE_URL}/storage/v1/object/list/${bucket}`, {
    method: 'POST',
    headers: { apikey: SUPABASE_SERVICE_KEY, Authorization: `Bearer ${SUPABASE_SERVICE_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ prefix: prefix.replace(/\/+$/, ''), limit: 100, offset: 0 }),
  });
  if (!r.ok) throw new Error(`storage list ${bucket}/${prefix} -> ${r.status} ${await r.text()}`);
  return (await r.json()).filter((o) => o.id).map((o) => o.name).sort();
}

// ID files are stored as <slot>-<32 hex digits>.<ext>, a name never used twice. The
// tests name them by slot and type ("document.jpg").
const SHORT_ID_NAME = /^(document|document-back|selfie)\.(jpg|png|pdf)$/;
const STORED_ID_NAME = /^(document|document-back|selfie)-[0-9a-f]{32}\.(jpg|png|pdf)$/;

/** A new stored name for "document.jpg" ("document-<32 hex>.jpg"); any other name as it is. */
export function storedIdName(name) {
  const m = SHORT_ID_NAME.exec(name);
  return m ? `${m[1]}-${randomBytes(16).toString('hex')}.${m[2]}` : name;
}

/** "document-<32 hex>.jpg" -> "document.jpg"; any other name as it is. */
export function shortIdName(name) {
  const m = STORED_ID_NAME.exec(name);
  return m ? `${m[1]}.${m[2]}` : name;
}

/** The files in someone's ID folder, named by slot and type ("document.jpg"), read with the service key. */
export async function idFolderApi(user) {
  return (await storageListApi('id-documents', `${user.id}/`)).map(shortIdName).sort();
}

/** Deletes files ("document.jpg", ...) from someone's ID folder with the service key, as the clean-up does. */
export async function removeIdApi(user, names) {
  const { SUPABASE_URL, SUPABASE_SERVICE_KEY } = stackEnv();
  const stored = (await storageListApi('id-documents', `${user.id}/`)).filter((n) => names.includes(shortIdName(n)));
  const r = await fetch(`${SUPABASE_URL}/storage/v1/object/id-documents`, {
    method: 'DELETE',
    headers: { apikey: SUPABASE_SERVICE_KEY, Authorization: `Bearer ${SUPABASE_SERVICE_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ prefixes: stored.map((n) => `${user.id}/${n}`) }),
  });
  if (!r.ok) throw new Error(`remove ${names} -> ${r.status} ${await r.text()}`);
}

/** Uploads a file ("document.jpg", stored under a new name) into the user's own ID folder with the type
 *  given, as a browser could (tests only). */
export async function uploadIdApi(user, name, buffer, type) {
  const { SUPABASE_URL, SUPABASE_ANON_KEY } = stackEnv();
  const r = await fetch(`${SUPABASE_URL}/storage/v1/object/id-documents/${user.id}/${storedIdName(name)}`, {
    method: 'POST', headers: { apikey: SUPABASE_ANON_KEY, Authorization: `Bearer ${user.token}`, 'Content-Type': type },
    body: buffer,
  });
  if (!r.ok) throw new Error(`upload ${name} -> ${r.status} ${await r.text()}`);
}

/** Three new workers report the item (kind 'job', 'post', 'comment', 'message' or 'user'), so it is hidden. */
export async function reportThriceApi(kind, id, reason = 'Something else') {
  for (let i = 0; i < 3; i += 1) {
    const reporter = await signUpApi({ role: 'worker', age: 20, name: `Reporter ${i + 1}` });
    await restAs(reporter, 'POST', 'reports', { target_kind: kind, target_id: id, reason });
  }
}

/** Runs axe on the page. Use it in a context made with bypassCSP: true, because
 *  axe's own DOM writes can trip require-trusted-types-for 'script'. */
export async function axeCheck(page, { exclude = [] } = {}) {
  const { default: AxeBuilder } = await import('@axe-core/playwright');
  let b = new AxeBuilder({ page }).withTags(['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa']);
  for (const sel of exclude) b = b.exclude(sel);
  const res = await b.analyze();
  return res.violations.filter((v) => v.impact === 'serious' || v.impact === 'critical');
}

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

const IGNORED_CONSOLE = /^Failed to load resource:/;

// A stand-in for Cloudflare Turnstile (tests never reach Cloudflare). It renders a
// small box, "passes" at once with the token stub-token-<n>, and records each
// render in window.__turnstile so tests can check the site key.
export const TURNSTILE_TEST_KEY = '1x00000000000000000000AA';
const TURNSTILE_STUB = `(() => {
  const log = window.__turnstile = window.__turnstile || { renders: [], issued: 0 };
  const widgets = new Map();
  const give = (id) => { const w = widgets.get(id); if (!w) return; log.issued += 1; w.token = 'stub-token-' + log.issued;
    setTimeout(() => w.opts.callback && w.opts.callback(w.token), 0); };
  window.turnstile = {
    render(el, opts) {
      const box = typeof el === 'string' ? document.querySelector(el) : el;
      const id = 'w' + (widgets.size + 1);
      const mark = document.createElement('p');
      mark.textContent = 'Bot check (test)';
      box.appendChild(mark);
      widgets.set(id, { opts, token: null });
      log.renders.push({ sitekey: opts.sitekey, language: opts.language });
      give(id);
      return id;
    },
    reset(id) { const w = widgets.get(id); if (w) { w.token = null; give(id); } },
    remove(id) { widgets.delete(id); },
    getResponse(id) { const w = widgets.get(id); return w ? w.token : undefined; },
  };
  const cb = new URL(document.currentScript.src).searchParams.get('onload');
  if (cb && typeof window[cb] === 'function') window[cb]();
})();`;

// GitHub's releases list, so the download section never reaches GitHub from a
// test. A test that routes api.github.com (or ARES) on its page itself wins over this.
const RELEASES_FIXTURE = readFileSync(new URL('./data/releases-gigvanta.json', import.meta.url), 'utf8');

/** Routes Cloudflare Turnstile and GitHub to the stand-ins above, and blocks ARES. The `page`
 *  fixture does this for its own context; call it for a context a test makes. */
export async function stubThirdParties(context) {
  await context.route('https://challenges.cloudflare.com/**', (route) =>
    route.fulfill({ status: 200, contentType: 'text/javascript', body: TURNSTILE_STUB }));
  await context.route('https://api.github.com/**', (route) =>
    route.fulfill({ status: 200, contentType: 'application/json', body: RELEASES_FIXTURE,
                    headers: { 'access-control-allow-origin': '*' } }));
  // ARES, the business register the moderator page reads: never the real one
  // from a test (ares.spec.mjs routes it on its page with the answers it needs).
  await context.route('https://ares.gov.cz/**', (route) => route.abort('blockedbyclient'));
}

export const test = base.extend({
  // test.use({ clock: true }) installs the fake clock before the first page.goto.
  clock: [false, { option: true }],

  // Letters only: digits in a tag ("t45h3x", "t3am9b") can read as hours or a
  // clock time to the youth-hours check of a job's title (private.listing_flexible_youth_problem).
  tag: async ({}, use) => { await use('t' + randLetters6()); },

  // Employer verification is closed on the server until the owner opens it
  // (20261224100000_minor_privacy.sql); the tests open it on their stack. The
  // owner's switch refuses without the Vault secrets and a moderator
  // (20261229000300_verification_ready.sql), so this writes the setting.
  verificationOpenOnServer: [async ({}, use) => {
    dbScalar('insert into private.verification_settings as s (id, open, changed_at) values (true, true, now()) '
             + 'on conflict (id) do update set open = true');
    await use();
  }, { auto: true, scope: 'worker' }],

  // The listing rules (20261229000000_listing_quality.sql) are off on the
  // server for the tests, which post short jobs through the API to test other
  // things. The form keeps its own checks, so jobs posted through the website
  // meet them; listing-quality.spec.mjs covers the form, and the server suite
  // the rules.
  listingRulesOffOnServer: [async ({}, use) => {
    await serviceRest('POST', 'rpc/set_listing_rules', { p_checks_on: false, p_trusted_after: 0, p_youth_review: false });
    await use();
  }, { auto: true, scope: 'worker' }],

  page: async ({ page, clock }, use) => {
    await stubThirdParties(page.context());
    if (clock) await page.clock.install();
    await use(page);
  },

  // The moderators' queues are the whole stack's, which is never reset, so what
  // tests leave open piles up run after run: the verification queue lists the 200
  // oldest waiting requests (a new one ends up past the end of it), and the report
  // queue reads every open report each time (the moderator page gets slower with
  // each run). So when a test ends, the waiting requests of the accounts it made
  // are closed, as the 30-day clean-up closes them, and the reports they made that
  // nobody decided are dismissed; nobody else's are touched.
  closeOwnCases: [async ({}, use) => {
    madeInThisTest = [];
    await use();
    const ids = madeInThisTest;
    madeInThisTest = [];
    if (!ids.length) return;
    const now = new Date().toISOString();
    await serviceRest('PATCH', `employer_verifications?state=eq.pending&user_id=in.(${ids.join(',')})`, {
      state: 'rejected', rejected_by: 'expired', reject_reason: null, adult_confirmed: false,
      decided_at: now, decided_by: null, documents_deleted_at: null,
    });
    await serviceRest('PATCH', `reports?resolution=is.null&reporter_id=in.(${ids.join(',')})`, {
      resolution: 'dismissed', reviewed_at: now,
    });
  }, { auto: true }],

  failOnPageProblems: [async ({ page }, use) => {
    const problems = [];
    page.on('pageerror', (e) => problems.push(`page error: ${e.message}`));
    page.on('console', (m) => {
      if (m.type() === 'error' && !IGNORED_CONSOLE.test(m.text())) problems.push(`console.error: ${m.text()}`);
      if (m.type() === 'warning' && m.text().startsWith('[gv-csp] ')) problems.push(`CSP violation: ${m.text().slice(8)}`);
    });
    await page.addInitScript(() => {
      document.addEventListener('securitypolicyviolation', (e) => {
        console.warn('[gv-csp] ' + e.violatedDirective + ' blocked ' + (e.blockedURI || 'inline') +
                     (e.sourceFile ? ' at ' + e.sourceFile + ':' + e.lineNumber : ''));
      });
    });
    await use();
    expect(problems, 'the page logged errors').toEqual([]);
  }, { auto: true }],
});

export { expect };
