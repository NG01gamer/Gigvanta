// Boot: framing check → config → i18n → theme → session → shell → router.
import { el, clear } from './core/dom.js';
import { applyTheme } from './core/theme.js';
import { initLang, onLangChange, t, detectLang } from './core/i18n.js';
import { readConfig } from './config.js';
import { renderShell, setMain, setActiveNav, setAccount } from './ui/shell.js';
import { setDialogTexts, openDialog } from './ui/dialog.js';
import { toast } from './ui/toast.js';
import { startRouter, setAvailableRoutes, takeAuthFragment } from './core/router.js';
import { startPoll } from './core/poll.js';
import { empty } from './ui/empty.js';
import { configure, rest, isConfigured } from './api/http.js';
import * as auth from './api/auth.js';
import { loadMe, getMe, clearMe, refreshCounts, subscribe } from './core/store.js';
import { dropStaleDrafts } from './core/drafts.js';
import { captureUtm, tabStorage } from './core/utm.js';
import { loadVerificationOpen } from './api/verification.js';

// First of all: an email link's tokens leave the address bar before anything
// awaits (api/auth.js consumeAuthFragment then ends that session).
const AUTH_FRAGMENT = takeAuthFragment(location, history);

// Shown before any text is loaded, so these two live here.
const OPEN_IN_TAB = { cs: 'Otevřít Gigvantu na vlastní kartě', en: 'Open Gigvanta in its own tab' };

/**
 * A meta CSP can't set frame-ancestors and GitHub Pages sends no X-Frame-Options,
 * so a framed page shows nothing but a link that opens it in its own tab. This
 * guards Delete account, Settings and the moderator buttons against clickjacking.
 * Returns true when the page is framed.
 */
function refuseFraming() {
  let framed;
  try { framed = window.top !== window.self; } catch { framed = true; }
  if (!framed) return false;
  const lang = detectLang(null, navigator.languages || [navigator.language]);
  const link = el('a', { class: 'framed-link', attrs: { href: location.href, target: '_blank', rel: 'noopener noreferrer' } },
    OPEN_IN_TAB[lang]);
  document.documentElement.lang = lang;
  clear(document.body);
  document.body.append(el('p', { class: 'framed' }, link));
  return true;
}

let config = null;
let router = null;

// Screens are loaded when first opened. Later tasks add the rest of the table.
const ROUTES = {
  home: { load: () => import('./screens/home.js'), title: 'nav.home' },
  guide: { load: () => import('./screens/guide.js'), title: 'guide.title' },
  download: { load: () => import('./screens/download.js'), title: 'download.title' },
  privacy: { load: () => import('./screens/privacy.js'), title: 'privacy.title' },
  support: { load: () => import('./screens/support.js'), title: 'support.title' },
  employers: { load: () => import('./screens/employers.js'), title: 'employers.title' },
  jobs: { load: () => import('./screens/findWork.js'), title: 'jobs.title' },
  job: { load: () => import('./screens/jobDetail.js'), title: 'jobs.title' },
  profile: { load: () => import('./screens/userProfile.js'), title: 'profile.about' },
  signIn: { load: () => import('./screens/signIn.js'), title: 'auth.signIn.title', guard: 'signedOut' },
  signUp: { load: () => import('./screens/signUp.js'), title: 'auth.signUp.title', guard: 'signedOut' },
  forgot: { load: () => import('./screens/forgot.js'), title: 'auth.forgot.title' },
  applications: { load: () => import('./screens/applications.js'), title: 'applications.title', guard: 'worker' },
  saved: { load: () => import('./screens/saved.js'), title: 'saved.title', guard: 'worker' },
  messages: { load: () => import('./screens/messages.js'), title: 'msg.title', guard: 'signedIn' },
  notifications: { load: () => import('./screens/notifications.js'), title: 'notif.title', guard: 'signedIn' },
  me: { load: () => import('./screens/profile.js'), title: 'nav.profile', guard: 'signedIn' },
  settings: { load: () => import('./screens/settings.js'), title: 'settings.title', guard: 'signedIn' },
  community: { load: () => import('./screens/feed.js'), title: 'feed.title' },
  postJob: { load: () => import('./screens/postJob.js'), title: 'post_job.title', guard: 'employer' },
  myJobs: { load: () => import('./screens/myJobs.js'), title: 'my_jobs.title', guard: 'employer' },
  verification: { load: () => import('./screens/verification.js'), title: 'verify.title', guard: 'employer' },
  moderation: { load: () => import('./screens/moderation.js'), title: 'mod.title', guard: 'moderator' },
  modJob: { load: () => import('./screens/modJob.js'), title: 'mod.job.title', guard: 'admin' },
  emailOff: { load: () => import('./screens/emailOff.js'), title: 'emailOff.pageTitle' },
  marketing: { load: () => import('./screens/marketing.js'), title: 'mkt.title', guard: 'admin' },
  notFound: { load: () => import('./screens/notFound.js'), title: 'error.notFoundTitle' },
};

// Detail screens light up the nav link of their list.
const NAV_OF = { job: 'jobs', modJob: 'moderation' };

function wrongRole(role) {
  return el('section', { class: 'wrap screen' },
    empty({ title: t(role === 'employer' ? 'error.forEmployers' : 'error.forWorkers'),
            action: { label: t('error.toJobs'), href: '#/jobs' }, level: 1 }));
}

/**
 * A screen for one role while the signed-in person's profile couldn't be loaded:
 * Try again loads it and draws the screen again.
 */
function retryNode() {
  const retry = el('button', { class: 'btn', attrs: { type: 'button' } }, t('form.retry'));
  retry.addEventListener('click', async () => {
    retry.disabled = true;
    try { await loadMe(); } catch (err) { console.warn('could not load the signed-in profile', err); }
    setAccount(accountOf());
    // The button is gone once the screen is drawn again: focus goes to its heading,
    // so the outcome (the screen, or this message again) is announced.
    if (router) router.refresh({ focus: true });
  });
  return el('section', { class: 'wrap screen' }, empty({ title: t('error.screen'), action: retry, level: 1 }));
}

/**
 * Who the guards see: null when signed out, the signed-in person's profile, or
 * {role: null} while it couldn't be loaded (a signed-in person is never sent to
 * Sign in, nor shown another account's role).
 */
function routeUser() {
  const s = auth.getSession();
  if (!s) return null;
  return getMe() || { id: s.user.id, role: null, isModerator: false, isAdmin: false };
}

// A screen that couldn't load or draw. Try again draws it again; after a failed
// import (a tab from before a deploy) it loads the page again (core/router.js).
function errorNode() {
  const here = location.hash && location.hash !== '#' ? location.hash : '#/';
  return el('section', { class: 'wrap screen' },
    empty({ title: t('error.screen'), level: 1,
            action: el('div', { class: 'settings-actions' },
              el('a', { class: 'btn btn-primary', attrs: { href: here, 'data-retry': '' } }, t('form.retry')),
              el('a', { class: 'btn', attrs: { href: '#/' } }, t('error.goHome'))) }));
}

/** What the header shows for the signed-in person, or null when signed out. */
function accountOf() {
  const s = auth.getSession();
  if (!s) return null;
  const me = getMe();
  return me && me.id === s.user.id
    ? { name: me.displayName || me.fullName || s.user.email, color: me.avatarColor, role: me.role,
        isModerator: !!me.isModerator, isAdmin: !!me.isAdmin }
    : { name: s.user.email, color: null, role: null, isModerator: false, isAdmin: false };
}

// The unread counters: polled every minute while signed in and the page is
// visible, and read again at once on every route change.
const COUNTS_MS = 60000;
let stopCounts = null;

function countsOnce() {
  return refreshCounts();
}

function followCounts() {
  const signedIn = !!auth.getSession();
  if (signedIn && !stopCounts) stopCounts = startPoll(countsOnce, COUNTS_MS);
  if (!signedIn && stopCounts) { stopCounts(); stopCounts = null; refreshCounts().catch(() => {}); }
}

function renderFrame() {
  setDialogTexts({ wait: t('form.wait'), cancel: t('form.cancel') });
  // Every sign-out (here, Settings, the Me sheet, Delete account) goes through
  // auth.signOut(), which also forgets this tab's chat drafts.
  renderShell({ account: accountOf(), onSignOut: () => auth.signOut() });
}

/** Email links: a PKCE confirm code, or a GoTrue fragment. Returns the hash to land on. */
async function handleAuth({ code, fragment }) {
  if (code) {
    const r = await auth.exchangeCode(code);
    if (r.kind === 'signedIn') { toast(t('auth.link.signedIn'), 'success'); return '#/'; }
    if (r.kind === 'askReplace') {
      const yes = await openDialog({
        title: t('auth.link.replaceTitle'),
        body: t('auth.link.replaceBody', { current: r.currentEmail, next: r.session.user.email }),
        confirmLabel: t('auth.link.replaceYes'),
        cancelLabel: t('auth.link.replaceNo'),
      });
      if (yes) auth.acceptSession(r.session);
      else auth.discardSession(r.session);
      return '#/';
    }
    toast(t('auth.link.confirmed'), 'success');
    return '#/';
  }
  const r = await auth.consumeAuthFragment(fragment);
  if (r.kind === 'confirmedSignIn') toast(t('auth.link.confirmed'), 'success');
  else if (r.kind === 'emailChange') {
    toast(t('auth.link.emailChanged'), 'success');
    return ROUTES.settings ? '#/settings' : '#/';
  } else if (r.kind === 'error') toast(t(r.code === 'otp_expired' ? 'auth.link.expired' : 'auth.link.error'), 'danger');
  else toast(t('auth.link.message'), 'info');
  return '#/';
}

/** Test hooks for the browser tests; only on the local test server. */
function testHooks() {
  if (location.hostname !== '127.0.0.1') return;
  const hooks = {
    seenUser: auth.getSession() ? auth.getSession().user.id : null,
    async whoami() {
      const s = auth.getSession();
      if (!s) return null;
      const { data } = await rest('GET', 'private_details', { query: { select: 'user_id', user_id: `eq.${s.user.id}` } });
      return data && data[0] ? data[0].user_id : null;
    },
    signOut: () => auth.signOut(),
  };
  auth.onSessionChange((s) => { hooks.seenUser = s ? s.user.id : null; });
  window.__gv = hooks;
}

async function boot() {
  if (refuseFraming()) return;
  config = readConfig();
  configure({ url: config.supabaseUrl, anonKey: config.anonKey, getToken: (o) => auth.accessToken(o) });
  auth.configureAuth({ siteUrl: config.siteUrl });
  applyTheme();
  // A campaign link (?utm_campaign=…&utm_source=…) is kept in this tab until sign-up.
  captureUtm(location.search, tabStorage());
  // Someone signed out (in another tab) while this tab was on another site: its
  // chat drafts go now, and again when the page comes back from the back-forward
  // cache, together with the session it may still think it has.
  dropStaleDrafts();
  window.addEventListener('pageshow', (e) => {
    dropStaleDrafts();
    if (e.persisted) auth.recheckSession();
  });
  await initLang();
  setAvailableRoutes(Object.keys(ROUTES));
  renderFrame();
  testHooks();
  if (auth.getSession()) {
    // Whether verification is open matters only to signed-in employers' screens;
    // asked beside the profile, so the first screen already knows.
    const asked = isConfigured() ? loadVerificationOpen() : null;
    try { await loadMe(); } catch (err) { console.warn('could not load the signed-in profile', err); }
    await asked;
    setAccount(accountOf());
  }
  followCounts();
  // A new name (Edit profile, Private profile) shows in the header at once.
  subscribe('me', () => setAccount(accountOf()));
  // Signing in or out here or in another tab: reload who this is, then draw the
  // header and the screen again. Registered before the router starts, because an
  // email link can sign in while the first screen is still on its way.
  auth.onSessionChange(async (s, { userChanged }) => {
    if (!userChanged) return;
    // The previous account's profile goes first, so nothing (a chat's safety
    // wording, a role check) uses it while the new one loads or fails to.
    clearMe();
    if (s) {
      const asked = isConfigured() ? loadVerificationOpen() : null;
      try { await loadMe(); } catch (err) { console.warn('could not load the signed-in profile', err); }
      await asked;
    }
    setAccount(accountOf());
    followCounts();
    if (router) router.refresh();
  });
  router = startRouter(ROUTES, {
    mount: (node) => setMain(node),
    onRoute: (route) => {
      // Editing a job belongs to My jobs; a new one to Post a job.
      setActiveNav(route.name === 'postJob' && route.params.id ? 'myJobs' : NAV_OF[route.name] || route.name);
      if (auth.getSession()) refreshCounts().catch(() => {});
    },
    getUser: routeUser,
    handleAuth,
    authFragment: AUTH_FRAGMENT,
    wrongRole,
    errorNode,
    retryNode,
  });
  onLangChange(() => {
    renderFrame();
    router.refresh();
    const b = document.querySelector('.lang-btn');
    if (b) b.focus();
  });
}

boot();
