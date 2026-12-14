// The hash router: #/<screen>[/<id>][?query]. Old share links (#job-<uuid>,
// #profile-<uuid>) and the old page's anchors still work. Email links that come
// back with ?code=… or a #access_token=… / #error=… fragment are handed to the
// auth layer before any routing (it never stores tokens from a URL).
//
// The pure helpers at the top don't touch document or window, so node --test
// can import this module.
import { t } from './i18n.js';
import { reloadAfterFailedImport, importWorked, serverReachable } from './staleReload.js';

const UUID = '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}';

// name -> [path, param name?, param pattern?]
const TABLE = [
  ['home', ''],
  ['guide', 'guide'],
  ['download', 'download'],
  ['privacy', 'privacy'],
  ['support', 'support'],
  ['employers', 'employers'],
  ['jobs', 'jobs'],
  ['job', 'job', 'id'],
  ['profile', 'profile', 'id'],
  ['signIn', 'sign-in'],
  ['signUp', 'sign-up'],
  ['forgot', 'forgot'],
  ['applications', 'applications'],
  ['saved', 'saved'],
  ['messages', 'messages', 'id?'],
  ['notifications', 'notifications'],
  ['me', 'me'],
  ['settings', 'settings', 'section?'],
  ['community', 'community', 'id?'],
  ['postJob', 'post-job', 'id?'],
  ['myJobs', 'my-jobs', 'id?'],
  ['verification', 'verification'],
  ['moderation', 'moderation', 'section?'],
  ['modJob', 'moderate-job', 'id'],
  ['emailOff', 'email-off'],
  ['marketing', 'marketing', 'section?'],
];
// The sections a `section?` route accepts; any other section is notFound.
const SECTIONS = { moderation: ['verifications', 'listings', 'support', 'reports', 'log', 'admin', 'users'], settings: ['emails'],
  marketing: ['queue', 'calendar', 'campaigns', 'accounts', 'analytics', 'brand', 'log'] };
const BY_NAME = new Map(TABLE.map((r) => [r[0], r]));
const BY_PATH = new Map(TABLE.map((r) => [r[1], r]));
const UUID_RE = new RegExp(`^${UUID}$`);

function splitHash(hash) {
  const h = String(hash || '').replace(/^#/, '');
  const i = h.indexOf('?');
  return i < 0 ? [h, ''] : [h.slice(0, i), h.slice(i + 1)];
}

/** parseRoute('#/job/<uuid>') -> {name, params, query}. Unknown hashes give name 'notFound'. */
export function parseRoute(hash) {
  const [path, qs] = splitHash(hash);
  const query = new URLSearchParams(qs);
  const notFound = { name: 'notFound', params: {}, query };
  if (path !== '' && path !== '/' && !path.startsWith('/')) return notFound;
  const parts = path.split('/').filter(Boolean);
  const row = BY_PATH.get(parts[0] || '');
  if (!row || parts.length > 2) return notFound;
  const [name, , param] = row;
  if (parts.length === 1 || !parts[0]) {
    if (param && !param.endsWith('?')) return notFound;
    return { name, params: {}, query };
  }
  if (!param) return notFound;
  const value = parts[1];
  if (param.startsWith('section')) {
    return (SECTIONS[name] || []).includes(value) ? { name, params: { section: value }, query } : notFound;
  }
  return UUID_RE.test(value) ? { name, params: { id: value.toLowerCase() }, query } : notFound;
}

/** sectionAnchor(parseRoute('#/settings/emails')) -> 'settings-emails': the id of the section to scroll to, or null. */
export function sectionAnchor(route) {
  return route && route.params && route.params.section ? `${route.name}-${route.params.section}` : null;
}

const OLD_ANCHORS = ['top', 'live', 'what', 'faq'];

/** legacyRedirect('#job-<UUID>') -> {hash: '#/job/<uuid>'}; old page anchors go home and scroll. */
export function legacyRedirect(hash) {
  const h = String(hash || '').replace(/^#/, '');
  const m = new RegExp(`^(job|profile)-(${UUID})$`).exec(h);
  if (m) return { hash: `#/${m[1]}/${m[2].toLowerCase()}` };
  if (OLD_ANCHORS.includes(h)) return { hash: '#/', scrollTo: h };
  if (h === 'install') return { hash: '#/download' };
  return null;
}

/** True for the fragments GoTrue puts on email links (tokens, errors, messages). */
export function isAuthFragment(hash) {
  const h = String(hash || '').replace(/^#/, '');
  if (h.startsWith('/')) return false;
  const p = new URLSearchParams(h);
  return ['access_token', 'error_description', 'error_code', 'message'].some((k) => p.has(k));
}

/**
 * takeAuthFragment(loc, hist) -> the fragment of an email link that holds tokens
 * (#access_token=…&refresh_token=…), or null. Such a fragment leaves the address bar
 * at once, before anything awaits, so a reload, a copied address or the browser's
 * history never carries a live refresh token; main.js calls it first thing and hands
 * the fragment to startRouter (ctx.authFragment), whose handleAuth ends that session.
 */
export function takeAuthFragment(loc, hist) {
  const hash = String((loc && loc.hash) || '');
  if (!isAuthFragment(hash)) return null;
  const p = new URLSearchParams(hash.replace(/^#/, ''));
  if (!p.has('access_token') && !p.has('refresh_token')) return null;
  hist.replaceState(null, '', `${loc.pathname}${loc.search || ''}#/`);
  return hash;
}

/** The PKCE `code` of a confirm link (location.search), or null. */
export function authCodeFromSearch(search) {
  const v = new URLSearchParams(String(search || '')).get('code');
  return v || null;
}

/** href('jobs', {}, {q: 'pes'}) -> '#/jobs?q=pes'. query may be an object or URLSearchParams. */
export function href(name, params = {}, query) {
  const row = BY_NAME.get(name);
  if (!row) throw new Error(`unknown route ${name}`);
  let out = `#/${row[1]}`;
  const p = params || {};
  const value = p.id || p.section;
  if (row[2] && value) out += `/${value}`;
  if (query) {
    const q = query instanceof URLSearchParams ? new URLSearchParams(query) : new URLSearchParams();
    if (!(query instanceof URLSearchParams)) {
      for (const [k, v] of Object.entries(query)) if (v !== null && v !== undefined && v !== '') q.set(k, String(v));
    }
    const s = q.toString();
    if (s) out += `?${s}`;
  }
  return out;
}

// The screens this build has (main.js's table). Nothing links to a screen that
// isn't built yet; null (unit tests) means all of them.
let available = null;

/** setAvailableRoutes(['home', 'jobs', …]) */
export function setAvailableRoutes(names) { available = new Set(names); }

/** True when this build has the screen `name`. */
export function routeAvailable(name) { return !available || available.has(name); }

/** True when `hash` leads to a screen this build has. */
export function hashAvailable(hash) {
  const r = parseRoute(hash);
  return r.name !== 'notFound' && routeAvailable(r.name);
}

/** A `next` hash to go to after sign-in: only a known screen of this site, never sign-in itself. */
export function safeNext(next) {
  if (typeof next !== 'string' || !next.startsWith('#/')) return null;
  const r = parseRoute(next);
  if (r.name === 'notFound' || r.name === 'signIn' || r.name === 'signUp') return null;
  return next;
}

/**
 * What a guard says for this user: null (show the screen), {redirect: hash},
 * {wrongRole: 'worker'|'employer'}, {notFound: true} or {retry: true} (a screen
 * for one role while the signed-in person's profile couldn't be loaded).
 * user: null when signed out, else {role, isModerator, isAdmin}; role is null while the
 * profile is unknown.
 */
export function guardDecision(guard, user, hash, query) {
  if (!guard) return null;
  if (guard === 'signedOut') {
    if (!user) return null;
    return { redirect: safeNext(query && query.get('next')) || '#/jobs' };
  }
  if (guard === 'moderator') return user && user.isModerator ? null : { notFound: true };
  if (guard === 'admin') return user && user.isAdmin ? null : { notFound: true };
  // Signed out, an employer's screen (Post a job, My jobs) opens the employer sign-up;
  // its "Sign in" link keeps `next` for someone who already has an account.
  if (!user && guard === 'employer') return { redirect: href('signUp', {}, { role: 'employer', next: hash || '#/' }) };
  if (!user) return { redirect: href('signIn', {}, { next: hash || '#/' }) };
  if ((guard === 'worker' || guard === 'employer') && !user.role) return { retry: true };
  if ((guard === 'worker' || guard === 'employer') && user.role !== guard) return { wrongRole: guard };
  return null;
}

// ---------------------------------------------------------------------------
// The running router (browser only)
// ---------------------------------------------------------------------------

let state = null;

/** Goes to `hash`; replace: true swaps the current history entry instead of adding one. */
export function navigate(hash, { replace = false } = {}) {
  if (replace) {
    history.replaceState(null, '', `${location.pathname}${hash}`);
    if (state) state.go();
  } else if (location.hash === hash) {
    if (state) state.go();
  } else {
    location.hash = hash;
  }
}

/**
 * Goes to `hash` after something slow the person started on the screen at
 * `from` (opening a chat), but only while they are still there: once the
 * address has moved on or the screen's render signal is aborted, their newer
 * choice stays.
 */
export function navigateFrom(from, hash, { signal } = {}) {
  if (signal && signal.aborted) return;
  if (location.hash !== from) return;
  navigate(hash);
}

/**
 * Changes the current address without drawing the screen again (Find work's
 * filters as they change). Back still leaves the screen in one step.
 * Nothing happens once the address has moved on from the one the router drew
 * (a click elsewhere whose hashchange is still queued), or once the screen's
 * render signal is aborted (the next screen is already being drawn): a screen
 * that finishes loading late never writes its own address over the person's choice.
 */
export function replaceQuietly(hash, { signal } = {}) {
  if (signal && signal.aborted) return;
  if (location.hash === hash) return;
  if (state && location.hash !== state.hash) return;
  history.replaceState(history.state, '', `${location.pathname}${hash}`);
  if (state) {
    state.hash = location.hash;
    state.route = parseRoute(hash);
  }
}

/** Lets a screen set a more exact title (a job's title) once it knows it. */
export function setScreenTitle(text) {
  document.title = text ? `${text} · ${t('app.name')}` : t('app.name');
}

/** The current route, or null before startRouter. */
export function currentRoute() { return state ? state.route : null; }

/**
 * startRouter(routes, ctx) -> {refresh(), stop()}
 * routes: {name: {load: () => import(...), guard?, title: i18n key}}; it must have `notFound`.
 * ctx: {
 *   mount(node)               puts a screen into <main> and returns <main>,
 *   onRoute?(route)           after each route change (the nav's current link),
 *   getUser?()                null when signed out, else {role, isModerator, isAdmin} (role null
 *                             while the profile couldn't be loaded),
 *   handleAuth?({code, fragment}) -> Promise<string|undefined>  the hash to land on,
 *   authFragment?             an email link's fragment main.js already took out of the
 *                             address bar (takeAuthFragment), handled like one still in it,
 *   wrongRole?(role) -> Node, errorNode?(err) -> Node,
 *   retryNode?() -> Node      a role's screen while the profile is unknown,
 * }
 */
export function startRouter(routes, ctx) {
  let heldFragment = (ctx && ctx.authFragment) || null;
  let gen = 0;
  let controller = null;
  let keySeq = 0;
  let firstRender = true;
  // The last screen failed to import: the browser keeps that failure for the
  // page, so its Try again loads the page again (when the site answers).
  let importFailed = false;
  const scrolls = new Map();
  try { history.scrollRestoration = 'manual'; } catch { /* old browsers */ }

  // Every history entry gets a key, so Back can restore that entry's scroll position.
  const entryKey = () => {
    const s = history.state;
    return s && s.gvKey ? s.gvKey : null;
  };
  let currentKey = null;

  // focus: put focus on the new screen's heading even when keeping the scroll
  // position (Try again, which replaces the button that had focus).
  async function render(route, { keepScroll = false, scrollTo = null, restore = null, focus = false } = {}) {
    const my = ++gen;
    // Only the page's very first screen keeps focus where the browser put it, even
    // when the visitor leaves it before it finished loading.
    const isFirst = firstRender;
    firstRender = false;
    if (controller) controller.abort();
    controller = new AbortController();
    const { signal } = controller;
    const focusBefore = document.activeElement;

    let def = routes[route.name] || routes.notFound;
    let node = null;
    const decision = guardDecision(def.guard, ctx.getUser ? ctx.getUser() : null,
                                   location.hash || '#/', route.query);
    if (decision && decision.redirect) { firstRender = isFirst; navigate(decision.redirect, { replace: true }); return; }
    if (decision && decision.notFound) def = routes.notFound;
    try {
      if (decision && decision.retry) {
        node = ctx.retryNode ? ctx.retryNode() : ctx.errorNode(new Error('profile unknown'));
      } else if (decision && decision.wrongRole) {
        node = ctx.wrongRole(decision.wrongRole);
      } else {
        let mod;
        try {
          mod = await def.load();
        } catch (err) {
          // A tab from before a deploy: load the page again, once (staleReload.js).
          if (my === gen && !signal.aborted && await reloadAfterFailedImport()) return;
          importFailed = true;
          throw err;
        }
        importFailed = false;
        importWorked();
        if (my !== gen) return;
        node = await mod.render({ params: route.params, query: route.query, signal });
      }
    } catch (err) {
      if (my !== gen || signal.aborted) return;
      if (!ctx.errorNode) throw err;
      console.warn('screen failed', err);
      node = ctx.errorNode(err);
    }
    if (my !== gen) return;

    // A screen can name itself more exactly (a job's title) with data-screen-title.
    const own = node && node.dataset ? node.dataset.screenTitle : '';
    if (own) document.title = `${own} · ${t('app.name')}`;
    else document.title = def.title ? `${t(def.title)} · ${t('app.name')}` : t('app.name');
    const main = ctx.mount(node);
    if (ctx.onRoute) ctx.onRoute(route);

    const target = scrollTo ? document.getElementById(scrollTo) : null;
    if (target) {
      target.scrollIntoView();
    } else if (restore !== null) {
      window.scrollTo(0, restore);
    } else if (!keepScroll) {
      window.scrollTo(0, 0);
    }

    // Focus the new screen's heading unless the user moved focus while it loaded.
    const active = document.activeElement;
    const userMoved = active && active !== focusBefore && active !== document.body && main && !main.contains(active);
    if (!isFirst && (!keepScroll || focus) && !userMoved) {
      const h1 = main && main.querySelector('h1');
      if (h1) {
        if (!h1.hasAttribute('tabindex')) h1.setAttribute('tabindex', '-1');
        h1.focus({ preventScroll: true });
      }
    }
  }

  async function handleAuthLinks() {
    const code = authCodeFromSearch(location.search);
    const fragment = heldFragment || (isAuthFragment(location.hash) ? location.hash : null);
    heldFragment = null;
    if (!code && !fragment) return false;
    // A confirm link (?code=…) may also name a screen in its fragment: land there.
    const screen = !fragment ? safeNext(location.hash) : null;
    // Drop the link's query and fragment from the address bar first, so a reload
    // or a copied address never carries them.
    history.replaceState(null, '', `${location.pathname}#/`);
    let target = '#/';
    try {
      target = (ctx.handleAuth && await ctx.handleAuth({ code, fragment })) || '#/';
    } catch (err) {
      console.warn('email link', err);
    }
    if (target === '#/' && screen) target = screen;
    if (safeNext(target) || target === '#/') history.replaceState(null, '', `${location.pathname}${target}`);
    return true;
  }

  async function go() {
    if (heldFragment || isAuthFragment(location.hash) || authCodeFromSearch(location.search)) {
      await handleAuthLinks();
    }
    const legacy = legacyRedirect(location.hash);
    if (legacy) history.replaceState(null, '', `${location.pathname}${legacy.hash}`);

    if (currentKey) scrolls.set(currentKey, window.scrollY);
    let key = entryKey();
    let restore = null;
    if (key && scrolls.has(key)) restore = scrolls.get(key);
    if (!key) {
      key = `e${Date.now().toString(36)}${++keySeq}`;
      history.replaceState({ ...(history.state || {}), gvKey: key }, '');
    }
    currentKey = key;

    const route = parseRoute(location.hash);
    state.route = route;
    state.hash = location.hash;
    // A section in the address (#/settings/emails) scrolls to it, unless Back has
    // a position to restore.
    const scrollTo = (legacy && legacy.scrollTo) || (restore === null ? sectionAnchor(route) : null);
    await render(route, { scrollTo, restore });
  }

  const onHash = () => { go(); };
  // A Try again link (marked data-retry) on a screen that couldn't load points at
  // the address the page is already on, which fires no hashchange: draw the
  // screen again, from the top, with focus on its heading. Any other link to this
  // address (a post's own time, a name on that person's profile) does nothing, so
  // what the person typed stays. Clicks that open a new tab or window are the
  // browser's, and a link marked as the current page (the nav's "you are here")
  // does nothing.
  const onClick = (e) => {
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    const a = e.target && typeof e.target.closest === 'function' ? e.target.closest('a[href]') : null;
    if (!a || !a.hasAttribute('data-retry') || a.hasAttribute('download') || a.hasAttribute('aria-current')) return;
    if (a.target && a.target !== '_self') return;
    if (a.getAttribute('href') !== location.hash || !state || !state.route) return;
    e.preventDefault();
    if (importFailed) {
      const route = state.route;
      serverReachable().then((up) => { if (up) location.reload(); else render(route); });
      return;
    }
    render(state.route);
  };
  state = { route: null, hash: null, go };
  window.addEventListener('hashchange', onHash);
  document.addEventListener('click', onClick);
  go();

  return {
    /**
     * Draws the current screen again (language change, sign-in), keeping the scroll
     * position. focus: true also puts focus on its heading (Try again).
     */
    refresh({ focus = false } = {}) { if (state && state.route) render(state.route, { keepScroll: true, focus }); },
    stop() {
      window.removeEventListener('hashchange', onHash);
      document.removeEventListener('click', onClick);
      if (controller) controller.abort();
      state = null;
    },
  };
}
