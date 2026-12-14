// The signed-in session and every /auth/v1 call.
//
// The session lives in localStorage['gv.session'] as
// {accessToken, refreshToken, expiresAt (seconds since the epoch), user: {id, email}},
// so all tabs share it. Refresh tokens rotate, so only one tab may refresh at a
// time: the refresh runs inside navigator.locks 'gv-auth-refresh' and re-reads
// storage first, so a tab that waited uses the other tab's new tokens. When the
// answer comes back it checks storage again: a session signed out or replaced
// meanwhile is never brought back.
//
// Email links: sign-up uses PKCE. The verifier stays in this browser
// (localStorage['gv.pkce'], 24 h), so only a confirm link (?code=…) that this
// browser started can sign anyone in. Tokens in a URL fragment are never stored.
//
// Nothing here touches document or window at import time (node --test imports it).
import { authRequest, ApiError, suspensionContact, rpcWithToken } from './http.js';
import { markSignedOut, dropStaleDrafts, SIGN_OUT_MARK_KEY } from '../core/drafts.js';

const KEY = 'gv.session';
const PKCE_KEY = 'gv.pkce';
const LOCK = 'gv-auth-refresh';
const REFRESH_MARGIN_S = 60;
const PKCE_TTL_MS = 24 * 3600 * 1000;

let siteUrl = null;
let last = null; // the last session this tab saw, as stored text
const listeners = new Set();
let storageListening = false;
let inflight = null;

function store() {
  try { return globalThis.localStorage || null; } catch { return null; }
}
function readRaw(key) {
  try { const s = store(); return s ? s.getItem(key) : null; } catch { return null; }
}
function writeRaw(key, value) {
  try {
    const s = store();
    if (!s) return;
    if (value === null) s.removeItem(key); else s.setItem(key, value);
  } catch { /* the site works without storage, signed in for this page only */ }
}

let memory = null; // the session when storage can't be used

function valid(s) {
  return s && typeof s.accessToken === 'string' && typeof s.refreshToken === 'string'
    && Number.isFinite(s.expiresAt) && s.user && typeof s.user.id === 'string';
}

function readSession() {
  const raw = readRaw(KEY);
  if (raw === null) return store() ? null : memory;
  try {
    const s = JSON.parse(raw);
    return valid(s) ? s : null;
  } catch { return null; }
}

const asText = (s) => (s ? JSON.stringify(s) : null);

function notify(before, after) {
  last = asText(after);
  const userChanged = (before && before.user.id) !== (after && after.user.id);
  for (const cb of [...listeners]) cb(after, { userChanged });
}

/** Another tab changed the stored session. */
function emitIfChanged() {
  const s = readSession();
  if (asText(s) === last) return;
  notify(last ? JSON.parse(last) : null, s);
}

/**
 * Reads the stored session again and tells the listeners if another tab changed
 * it while this page couldn't hear (a page restored from the back-forward cache).
 */
export function recheckSession() {
  emitIfChanged();
}

function saveSession(s) {
  const before = readSession();
  memory = s;
  writeRaw(KEY, s ? JSON.stringify(s) : null);
  if (asText(before) !== asText(s)) notify(before, s);
}

/** GoTrue's answer -> the stored shape. */
export function toSession(g) {
  const now = Math.floor(Date.now() / 1000);
  return {
    accessToken: g.access_token,
    refreshToken: g.refresh_token,
    expiresAt: Number(g.expires_at) || now + (Number(g.expires_in) || 3600),
    user: { id: g.user.id, email: g.user.email },
  };
}

/** Where email links come back to (the site's own address). */
export function configureAuth({ siteUrl: url }) {
  siteUrl = url || null;
}

export function getSession() {
  return readSession();
}

/** onSessionChange(cb(session, {userChanged})) -> unsubscribe. Also fires for changes made in other tabs. */
export function onSessionChange(cb) {
  if (listeners.size === 0) last = asText(readSession());
  if (!storageListening && typeof globalThis.addEventListener === 'function') {
    storageListening = true;
    globalThis.addEventListener('storage', (e) => {
      // Signed out in another tab: forget this tab's chat drafts too (core/drafts.js).
      if (e.key === SIGN_OUT_MARK_KEY || e.key === null) dropStaleDrafts();
      if (e.key === KEY || e.key === null) emitIfChanged();
    });
  }
  listeners.add(cb);
  return () => listeners.delete(cb);
}

let localQueue = Promise.resolve(); // this tab's stand-in when the browser has no navigator.locks

async function withLock(fn) {
  const locks = globalThis.navigator && globalThis.navigator.locks;
  if (locks && typeof locks.request === 'function') return locks.request(LOCK, fn);
  const run = localQueue.then(() => fn());
  localQueue = run.catch(() => {});
  return run;
}

/** Ends a session nobody keeps (its tokens are already out of storage). */
async function endSession(token) {
  try { await authRequest('POST', 'logout?scope=local', {}, { token }); } catch { /* it expires anyway */ }
}

/** How long an email link's page waits for the logout of the link's session. */
export const LINK_LOGOUT_WAIT_MS = 3000;

/** Waits for the promise, but no longer than ms: the page goes on either way. */
function atMost(ms, promise) {
  let timer;
  const late = new Promise((resolve) => { timer = setTimeout(resolve, ms); });
  return Promise.race([promise, late]).finally(() => clearTimeout(timer));
}

async function refresh(held, force) {
  return withLock(async () => {
    const cur = readSession();
    if (!cur) return null;
    const now = Date.now() / 1000;
    // Another tab refreshed while this one waited: use its tokens.
    if (cur.refreshToken !== held.refreshToken) return cur.accessToken;
    if (!force && cur.expiresAt - now > REFRESH_MARGIN_S) return cur.accessToken;
    try {
      const g = await authRequest('POST', 'token?grant_type=refresh_token', { refresh_token: cur.refreshToken });
      const next = toSession(g);
      // Signed out or replaced while the answer was on its way: never bring the old session back.
      const after = readSession();
      if (!after || after.refreshToken !== cur.refreshToken) {
        await endSession(next.accessToken);
        return after ? after.accessToken : null;
      }
      saveSession(next);
      return next.accessToken;
    } catch (err) {
      if (err instanceof ApiError && err.status >= 400 && err.status < 500) {
        // The refresh token is spent or revoked: signed out, unless another tab already rotated it.
        const again = readSession();
        if (again && again.refreshToken !== cur.refreshToken) return again.accessToken;
        saveSession(null);
        return null;
      }
      // Offline or a server hiccup: try again later (unless signed out meanwhile).
      const after = readSession();
      return after ? after.accessToken : null;
    }
  });
}

async function currentToken(forceRefresh) {
  const s = readSession();
  if (!s) return null;
  if (!forceRefresh && s.expiresAt - Date.now() / 1000 > REFRESH_MARGIN_S) return s.accessToken;
  if (!inflight) {
    inflight = refresh(s, forceRefresh).finally(() => { inflight = null; });
  }
  return inflight;
}

/**
 * accessToken({forceRefresh, asUser}) -> the current access token, refreshed when less than 60 s are left.
 * null when signed out. With asUser, only that account's token will do: null when
 * another account is signed in by the time the token is ready (a refresh hands
 * back whatever session is stored then, which another tab may have replaced).
 */
export async function accessToken({ forceRefresh = false, asUser } = {}) {
  if (!asUser) return currentToken(forceRefresh);
  const before = readSession();
  if (!before || before.user.id !== asUser) return null; // no refresh for someone else's session
  const token = await currentToken(forceRefresh);
  const s = readSession();
  return token && s && s.user.id === asUser && s.accessToken === token ? token : null;
}

function b64url(bytes) {
  let bin = '';
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

/** A random verifier (64 characters) and its S256 challenge. */
export async function pkcePair() {
  const verifier = b64url(crypto.getRandomValues(new Uint8Array(48)));
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
  return { verifier, challenge: b64url(new Uint8Array(digest)) };
}

const security = (captchaToken) => (captchaToken ? { gotrue_meta_security: { captcha_token: captchaToken } } : {});

/**
 * signUp({email, password, fullName, role, birthYear?, captchaToken?, attribution?}) -> {needsConfirmation}
 * When the answer carries a session, rpc/my_suspension is asked first: a suspended
 * account's session is ended (logout?scope=local) and never stored, and the
 * sign-up throws user_banned with `contact`, as signIn does.
 * attribution: the campaign link that brought the person here ({utm_campaign, utm_source?},
 * core/utm.js); only those two keys go, and the server counts it per day, never per account.
 */
export async function signUp({ email, password, fullName, role, birthYear, captchaToken, attribution }) {
  const data = { full_name: String(fullName).trim(), role };
  const year = Number(birthYear);
  if (Number.isInteger(year) && year > 0) data.birth_year = year;
  if (attribution && typeof attribution.utm_campaign === 'string') {
    data.utm_campaign = attribution.utm_campaign;
    if (typeof attribution.utm_source === 'string') data.utm_source = attribution.utm_source;
  }
  const { verifier, challenge } = await pkcePair();
  writeRaw(PKCE_KEY, JSON.stringify({ verifier, email: String(email).trim(), until: Date.now() + PKCE_TTL_MS }));
  const path = siteUrl ? `signup?redirect_to=${encodeURIComponent(siteUrl)}` : 'signup';
  let g;
  try {
    g = await authRequest('POST', path, {
      email: String(email).trim(), password, data,
      code_challenge: challenge, code_challenge_method: 's256', ...security(captchaToken),
    });
  } catch (err) {
    writeRaw(PKCE_KEY, null);
    throw err;
  }
  if (g && g.access_token) {
    writeRaw(PKCE_KEY, null);
    let held = null;
    try {
      held = await rpcWithToken('my_suspension', {}, g.access_token);
    } catch (err) {
      // Not known: the session is kept, and the server still refuses every write.
      console.warn('could not check the new account', err);
    }
    if (held && typeof held === 'object' && Object.keys(held).length) {
      await endSession(g.access_token);
      const err = new ApiError({ status: 400, code: 'user_banned', message: 'User is banned' });
      const c = typeof held.contact === 'string' && held.contact.trim() ? held.contact.trim() : await suspensionContact();
      err.contact = c || null;
      throw err;
    }
    saveSession(toSession(g));
    return { needsConfirmation: false };
  }
  return { needsConfirmation: true };
}

function readPkce() {
  try {
    const p = JSON.parse(readRaw(PKCE_KEY));
    if (p && typeof p.verifier === 'string' && Number(p.until) > Date.now()) return p;
  } catch { /* nothing usable */ }
  return null;
}

/**
 * exchangeCode(code) -> {kind: 'signedIn'|'confirmedSignIn'|'askReplace', session?, currentEmail?}
 * Only this browser's own verifier can turn a code into a session. When another
 * account is signed in here, nothing is stored: the caller asks first, then
 * calls acceptSession() or discardSession().
 */
export async function exchangeCode(code) {
  const pkce = readPkce();
  writeRaw(PKCE_KEY, null);
  if (!pkce || !code) return { kind: 'confirmedSignIn' };
  let session;
  try {
    session = toSession(await authRequest('POST', 'token?grant_type=pkce', { auth_code: code, code_verifier: pkce.verifier }));
  } catch {
    return { kind: 'confirmedSignIn' };
  }
  const cur = readSession();
  if (cur && cur.user.id !== session.user.id) return { kind: 'askReplace', session, currentEmail: cur.user.email };
  saveSession(session);
  return { kind: 'signedIn', session };
}

/** Stores a session the person agreed to (after askReplace). */
export function acceptSession(session) {
  if (valid(session)) saveSession(session);
}

/** Ends a session the person turned down, without touching the stored one. */
export async function discardSession(session) {
  await endSession(session.accessToken);
}

/**
 * signIn(email, password, {captchaToken?}) -> the session. A suspended account is
 * refused with user_banned; the error then carries `contact`, the address it can
 * write to (rpc/suspension_contact, or null), for the sentence (core/refusals.js).
 */
export async function signIn(email, password, { captchaToken } = {}) {
  let g;
  try {
    g = await authRequest('POST', 'token?grant_type=password', {
      email: String(email).trim(), password, ...security(captchaToken),
    });
  } catch (err) {
    if (err instanceof ApiError && err.code === 'user_banned') err.contact = await suspensionContact();
    throw err;
  }
  const s = toSession(g);
  saveSession(s);
  return s;
}

/**
 * Forgets the session in every tab at once, and the unsent chat drafts in every
 * tab (this one directly, the others through the sign-out mark, also when they
 * come back to the site later; see core/drafts.js), then ends
 * it on the server (scope=local). Every way of signing out (the header,
 * Settings, the Me sheet, deleting the account) comes through here.
 * The server call waits for a refresh that is on its way; that refresh sees the
 * session gone and ends the new tokens it got instead of storing them.
 */
export async function signOut() {
  const s = readSession();
  markSignedOut();
  saveSession(null);
  if (s) await withLock(() => endSession(s.accessToken));
}

export async function sendRecoveryCode(email, { captchaToken } = {}) {
  await authRequest('POST', 'recover', { email: String(email).trim(), ...security(captchaToken) });
}

export async function verifyRecoveryCode(email, code) {
  const g = await authRequest('POST', 'verify', { type: 'recovery', email: String(email).trim(), token: String(code).trim() });
  const s = toSession(g);
  saveSession(s);
  return s;
}

async function mustToken() {
  const token = await accessToken();
  if (!token) throw new ApiError({ status: 401, message: 'signed out' });
  return token;
}

/**
 * emailFacts({signal}) -> {email, proven}: the account's current address as Auth
 * has it, and whether a confirmation was ever sent to it and opened (an address
 * set without one is never emailed). An email change counts only once it is
 * confirmed: while one waits (new_email set), it proves nothing. The server's
 * private.email_address uses the same rule.
 */
export async function emailFacts({ signal } = {}) {
  const u = (await authRequest('GET', 'user', undefined, { token: await mustToken(), signal })) || {};
  return {
    email: typeof u.email === 'string' ? u.email : '',
    proven: !!u.email_confirmed_at && !!(u.confirmation_sent_at || (u.email_change_sent_at && !u.new_email)),
  };
}

export async function setPassword(pw) {
  await authRequest('PUT', 'user', { password: pw }, { token: await mustToken() });
}

/**
 * Signs in again with the current password first (a session over 24 h old may not change it),
 * then runs change(token) with the new session's token.
 * It is a password sign-in, so Auth checks the bot check token here too when the check is on.
 * userId: the account the person means; refused (401) before anything is sent
 * when another account is signed in now.
 * The new session replaces the stored one when that is still the same account once
 * the answer is back. Signed out or another account meanwhile (in another tab),
 * the change still goes through for the account it started for, and the new
 * session is ended afterwards: nobody is signed in again.
 */
async function withFreshSession(password, { captchaToken, userId }, change) {
  const old = readSession();
  if (!old || (userId && old.user.id !== userId)) throw new ApiError({ status: 401, message: 'signed out' });
  const g = await authRequest('POST', 'token?grant_type=password', {
    email: old.user.email, password, ...security(captchaToken),
  });
  const fresh = toSession(g);
  const now = readSession();
  // Decided on the account, not on the refresh token: the same account refreshed
  // meanwhile (another tab, a poll) still keeps the new session, because a
  // password change ends every other session of the account.
  if (now && now.user.id === old.user.id) {
    saveSession(fresh);
    await endSession(now.accessToken);
    if (now.accessToken !== old.accessToken) await endSession(old.accessToken);
    return change(fresh);
  }
  try {
    return await change(fresh);
  } finally {
    await endSession(fresh.accessToken);
  }
}

/** changePassword(current, next, {captchaToken?, userId?}) */
export async function changePassword(current, next, { captchaToken, userId } = {}) {
  await withFreshSession(current, { captchaToken, userId }, (s) =>
    authRequest('PUT', 'user', { password: next }, { token: s.accessToken }));
}

/**
 * changeEmail(newEmail, password, {captchaToken?, userId?}) -> {pending}: true while
 * the links sent to the old and new address wait to be opened.
 */
export async function changeEmail(newEmail, password, { captchaToken, userId } = {}) {
  return withFreshSession(password, { captchaToken, userId }, async (s) => {
    const user = await authRequest('PUT', 'user', { email: String(newEmail).trim() }, { token: s.accessToken });
    const email = user && user.email;
    // Only into the session it was made with, while that one is still stored.
    const cur = readSession();
    if (email && cur && cur.refreshToken === s.refreshToken && email !== cur.user.email) {
      saveSession({ ...cur, user: { ...cur.user, email } });
    }
    return { pending: !!(user && user.new_email) };
  });
}

/**
 * The fragment GoTrue puts on an email link -> {kind, code?, text?}.
 * kind: 'confirmedSignIn' | 'emailChange' | 'error' | 'message'.
 * It never stores tokens from the URL: a link someone else made must not sign anyone in here.
 * The session the link made is ended first (logout?scope=local with the link's own
 * access token; errors are ignored), so its refresh token, left in the browser's
 * history, is worth nothing. main.js has already taken the fragment out of the
 * address bar before anything else ran.
 */
export async function consumeAuthFragment(hash) {
  const p = new URLSearchParams(String(hash || '').replace(/^#/, ''));
  if (p.has('error') || p.has('error_code') || p.has('error_description')) {
    return { kind: 'error', code: p.get('error_code') || p.get('error') || '', text: p.get('error_description') || '' };
  }
  if (p.has('access_token')) {
    const linkToken = p.get('access_token');
    // The tokens are already out of the address bar and never stored, so a
    // logout that never answers must not leave the page blank.
    if (linkToken) await atMost(LINK_LOGOUT_WAIT_MS, endSession(linkToken));
    if (p.get('type') !== 'email_change') return { kind: 'confirmedSignIn' };
    const s = readSession();
    if (s) {
      try {
        const user = await authRequest('GET', 'user', undefined, { token: await mustToken() });
        if (user && user.email && user.email !== s.user.email) {
          const cur = readSession();
          if (cur) saveSession({ ...cur, user: { ...cur.user, email: user.email } });
        }
      } catch { /* the new address shows after the next sign-in */ }
    }
    return { kind: 'emailChange' };
  }
  return { kind: 'message', text: p.get('message') || '' };
}
