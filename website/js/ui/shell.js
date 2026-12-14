// The page frame: skip link, header (brand, nav, bell, language, theme menu,
// account), <main>, footer and the phone bottom bar. Screens go into <main>
// through setMain(). Signed in, the header's nav (wide screens) and the bottom
// bar (phones) hold the person's own screens (only those this build has), the
// bottom bar also a "Me" sheet; the bell and the Messages links show the unread
// counters from the store.
import { el, icon, clear, mount } from '../core/dom.js';
import { getTheme, setTheme, THEMES } from '../core/theme.js';
import { t, getLang, setLang } from '../core/i18n.js';
import { routeAvailable } from '../core/router.js';
import { getCounts, subscribe } from '../core/store.js';
import { signupOpen } from '../config.js';
import { avatar } from './avatar.js';

const ICONS = {
  home: 'M3 11.5 12 4l9 7.5M5.5 9.5V20h13V9.5',
  search: 'M10.5 17a6.5 6.5 0 1 0 0-13 6.5 6.5 0 0 0 0 13Zm4.75-1.75L20 20',
  guide: 'M4 5.5C6.5 4 9.5 4 12 5.5v14C9.5 18 6.5 18 4 19.5v-14Zm8 0c2.5-1.5 5.5-1.5 8 0v14c-2.5-1.5-5.5-1.5-8 0',
  user: 'M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8Zm-7 8c.8-3.4 3.6-5.5 7-5.5s6.2 2.1 7 5.5',
  theme: 'M12 3a9 9 0 1 0 0 18V3Z M12 3a9 9 0 0 1 0 18',
  bell: 'M6 16V11a6 6 0 1 1 12 0v5l1.5 2h-15L6 16Zm4 4a2 2 0 0 0 4 0',
  list: 'M9 6h11M9 12h11M9 18h11M4.5 6h.01M4.5 12h.01M4.5 18h.01',
  chat: 'M4 5h16v11H9l-5 4V5Z',
  plus: 'M12 5v14M5 12h14',
  briefcase: 'M4 8h16v11H4V8Zm5 0V5h6v3M4 13h16',
  download: 'M12 3v12m0 0-5-5m5 5 5-5M4 20h16',
  people: 'M9 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7Zm-6 9c.6-3 3-5 6-5s5.4 2 6 5m1-9a3 3 0 1 0 0-6m2 15c-.3-2-1.4-3.6-3-4.4',
};


let mainEl = null;
let closers = [];
let outsideListening = false;
let account = null;      // {name, color, role, isModerator, isAdmin} when signed in
let onSignOut = null;
let toolsEl = null;
let bottomEl = null;
let activeRoute = null;
let headerEl = null;
let bellEl = null;
let messagesLinks = [];  // the header's and the bottom bar's Messages links
let siteNavEl = null;
let countsListening = false;
let themeSync = null;

/** Settings changed the theme: the header's theme menu says so too. */
export function themeChanged() {
  if (themeSync) themeSync();
}

function wordmark() {
  return el('span', { class: 'wordmark' }, 'gigvanta', el('span', { class: 'dot' }, '.'));
}

function brand(size) {
  return el('a', { class: 'brand', attrs: { href: '#/', 'aria-label': t('app.homeLink') } },
    el('img', { attrs: { src: 'img/logo.svg', alt: '', width: String(size), height: String(size) } }),
    wordmark());
}

/**
 * A button that opens a small pop-up group: Escape, a click outside or focus
 * leaving it closes it. Returns {root, close}.
 */
function disclosure({ button, pop, onOpen }) {
  const root = el('div', { class: 'menu' }, button, pop);
  function open() {
    pop.hidden = false;
    button.setAttribute('aria-expanded', 'true');
    if (onOpen) onOpen();
  }
  function close(focusButton) {
    if (pop.hidden) return;
    pop.hidden = true;
    button.setAttribute('aria-expanded', 'false');
    if (focusButton) button.focus();
  }
  button.addEventListener('click', () => (pop.hidden ? open() : close(false)));
  root.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && !pop.hidden) { e.stopPropagation(); close(true); }
  });
  root.addEventListener('focusout', (e) => {
    if (e.relatedTarget && !root.contains(e.relatedTarget)) close(false);
  });
  closers.push((target) => { if (!root.contains(target)) close(false); });
  return { root, close };
}

function themeMenu() {
  const labels = { system: t('app.themeSystem'), dark: t('app.themeDark'), light: t('app.themeLight') };
  const current = el('span', { class: 'visually-hidden' });
  const button = el('button', {
    class: 'icon-btn', attrs: { type: 'button', 'aria-expanded': 'false', 'aria-controls': 'theme-menu' },
  }, icon(ICONS.theme), el('span', { class: 'visually-hidden' }, t('app.theme')), current);
  let menu = null;
  const options = THEMES.map((th) => el('button', {
    class: 'menu-item', attrs: { type: 'button', 'data-theme-choice': th, 'aria-pressed': 'false' },
    on: { click: () => { setTheme(th); sync(); menu.close(true); } },
  }, labels[th]));
  const pop = el('div', { class: 'menu-pop', hidden: true, attrs: { id: 'theme-menu', role: 'group', 'aria-label': t('app.theme') } },
    ...options);

  function sync() {
    const th = getTheme();
    current.textContent = `: ${labels[th]}`;
    for (const o of options) o.setAttribute('aria-pressed', String(o.dataset.themeChoice === th));
  }
  themeSync = sync;
  menu = disclosure({ button, pop, onOpen: () => {
    sync(); // Settings may have changed the theme since this was drawn.
    const sel = options.find((o) => o.getAttribute('aria-pressed') === 'true') || options[0];
    sel.focus();
  } });
  sync();
  return menu.root;
}

/**
 * The person's own places (the "Me" sheet): Saved jobs (workers), Profile,
 * Settings, Moderation (moderators), Marketing (admins), the desktop app, then
 * Sign out. Only screens this build has are listed.
 */
function meItems(a, close) {
  const link = (route, hash, label) => (routeAvailable(route)
    ? el('a', { class: 'menu-item', attrs: { href: hash, 'data-route': route }, on: { click: () => close(false) } }, label)
    : null);
  const signOut = el('button', { class: 'menu-item', attrs: { type: 'button' },
    on: { click: () => { close(false); if (onSignOut) onSignOut(); } } }, t('nav.signOut'));
  const items = [
    a.role === 'worker' ? link('saved', '#/saved', t('nav.saved')) : null,
    link('me', '#/me', t('nav.profile')),
    link('settings', '#/settings', t('nav.settings')),
    a.role === 'employer' ? link('verification', '#/verification', t('nav.verification')) : null,
    a.isModerator ? link('moderation', '#/moderation', t('nav.moderation')) : null,
    a.isAdmin ? link('marketing', '#/marketing', t('nav.marketing')) : null,
    link('download', '#/download', t('nav.downloadApp')),
    signOut,
  ].filter(Boolean);
  return items;
}

function sheet({ id, button, label }) {
  let menu = null;
  const pop = el('div', { class: 'menu-pop', hidden: true, attrs: { id, role: 'group', 'aria-label': label } });
  const close = (focusButton) => menu.close(focusButton);
  for (const item of meItems(account, close)) pop.appendChild(item);
  menu = disclosure({ button, pop, onOpen: () => pop.firstElementChild.focus() });
  return menu.root;
}

/** The signed-in account: the avatar and name, opening the "Me" menu. */
function accountMenu(a) {
  const button = el('button', {
    class: 'account-btn', attrs: { type: 'button', 'aria-expanded': 'false', 'aria-controls': 'account-menu' },
  }, avatar(a.name, a.color, 28), el('span', { class: 'account-name' }, a.name));
  return sheet({ id: 'account-menu', button, label: t('nav.account') });
}

/** The header bell: a link to the notifications with the unread count in its name. */
function bell() {
  const badge = el('span', { class: 'count-badge', attrs: { 'aria-hidden': 'true' }, hidden: true });
  const node = el('a', { class: 'icon-btn bell', attrs: { href: '#/notifications', 'data-route': 'notifications' } },
    icon(ICONS.bell), badge);
  node.gvBadge = badge;
  return node;
}

function showCount(node, n, key) {
  if (!node) return;
  const count = Math.max(0, Number(n) || 0);
  // The number is drawn by CSS from data-count, so the visible text of a
  // labelled link stays its label ("Messages") and matches its accessible name.
  node.gvBadge.dataset.count = count > 99 ? '99+' : String(count);
  node.gvBadge.hidden = count === 0;
  node.setAttribute('aria-label', t(key, { count }));
}

function drawCounts() {
  const c = getCounts();
  showCount(bellEl, c.notifications, 'nav.notificationsUnread');
  for (const link of messagesLinks) {
    showCount(link, c.messages, 'nav.messagesUnread');
    if (!c.messages) link.removeAttribute('aria-label');
  }
}

/** Switches to the other language; its label is that language's own name. */
/**
 * The other language, by name ("English"), or by its code ("EN") where the
 * signed-in header is tight (760-1023 px); the name stays the button's name.
 */
function langButton() {
  const other = getLang() === 'cs' ? 'en' : 'cs';
  return el('button', {
    class: 'icon-btn lang-btn', attrs: { type: 'button', lang: other },
    on: { click: () => { setLang(other).catch(() => {}); } },
  }, el('span', { class: 'lang-name' }, t('app.langSwitch')),
  el('span', { class: 'lang-code', attrs: { 'aria-hidden': 'true' } }, other.toUpperCase()));
}

function navLink(href, label, route, iconPath) {
  return el('a', { class: 'nav-link', attrs: { href, 'data-route': route } },
    iconPath ? icon(iconPath) : null, el('span', {}, label));
}

/**
 * Signed in, the desktop app (#/download) keeps a place in the header: an
 * outlined pill with its icon and "Download app", the icon alone where the
 * header is tight (the words stay its name and tooltip). Phones have it in the
 * Me sheet instead.
 */
function downloadButton() {
  if (!routeAvailable('download')) return null;
  const label = t('nav.downloadApp');
  return el('a', { class: 'btn header-download', attrs: { href: '#/download', 'data-route': 'download', title: label } },
    icon(ICONS.download), el('span', { class: 'header-download-label' }, label));
}

function headerTools(extraTools) {
  bellEl = account && routeAvailable('notifications') ? bell() : null;
  const signedOut = account ? [] : [
    signupOpen() ? el('a', { class: 'btn header-signup', attrs: { href: '#/sign-up', 'data-route': 'signUp' } },
      t('nav.createAccount')) : null,
    el('a', { class: 'btn btn-primary header-signin', attrs: { href: '#/sign-in', 'data-route': 'signIn' } },
      t('nav.signIn')),
  ];
  return el('div', { class: 'header-tools' }, ...extraTools, account ? downloadButton() : null, bellEl, langButton(), themeMenu(),
    account ? accountMenu(account) : null, ...signedOut);
}

/** A Messages link with its unread badge; drawCounts() keeps both up to date. */
function messagesLink(iconPath) {
  const link = navLink('#/messages', t('nav.messages'), 'messages', iconPath);
  link.gvBadge = el('span', { class: 'count-badge', attrs: { 'aria-hidden': 'true' }, hidden: true });
  link.appendChild(link.gvBadge);
  messagesLinks.push(link);
  return link;
}

/**
 * The person's own screens, in the order both navs show them. The bottom bar
 * (place 'bar') has icons and, being narrow, leaves Find work to workers; the
 * header (place 'header') keeps Find work for everyone, as when signed out, but
 * for an employer only where there is room for it beside Post a job (1024 px up).
 */
function ownLinks(place) {
  const bar = place === 'bar';
  const worker = account.role === 'worker';
  const employer = account.role === 'employer';
  const link = (route, hash, label, iconPath) => (routeAvailable(route) ? navLink(hash, label, route, bar ? iconPath : null) : null);
  const findWork = worker || !bar ? link('jobs', '#/jobs', t('nav.findWork'), ICONS.search) : null;
  // A narrow wide screen leaves an employer's Find work out too, so Post a job fits.
  if (findWork && employer) findWork.classList.add('nav-link-roomy');
  return [
    findWork,
    worker ? link('applications', '#/applications', t('nav.applications'), ICONS.list) : null,
    employer ? link('myJobs', '#/my-jobs', t('nav.myJobs'), ICONS.briefcase) : null,
    employer ? link('postJob', '#/post-job', t('nav.postJob'), ICONS.plus) : null,
    routeAvailable('messages') ? messagesLink(bar ? ICONS.chat : null) : null,
    link('community', '#/community', t('nav.community'), ICONS.people),
  ];
}

// Signed out, Post a job sits beside Find work; from 760 to 1099 px the Guide
// makes room for it (the footer and the home page still link the guide).
const roomy = (a) => { a.classList.add('nav-link-roomy'); return a; };

/** The header's nav (wide screens): the public pages, or signed in the person's own screens. */
function siteNav() {
  const links = account ? ownLinks('header') : [
    navLink('#/jobs', t('nav.findWork'), 'jobs'),
    navLink('#/post-job', t('nav.postJob'), 'postJob'),
    roomy(navLink('#/guide', t('nav.guide'), 'guide')),
    navLink('#/download', t('nav.download'), 'download'),
  ];
  return el('nav', { class: 'site-nav', attrs: { 'aria-label': t('nav.main') } }, ...links);
}

function bottomBar() {
  if (!account) {
    return el('nav', { class: 'bottom-bar', attrs: { 'aria-label': t('nav.main') } },
      navLink('#/', t('nav.home'), 'home', ICONS.home),
      navLink('#/jobs', t('nav.findWork'), 'jobs', ICONS.search),
      navLink('#/guide', t('nav.guide'), 'guide', ICONS.guide),
      navLink('#/sign-in', t('nav.signIn'), 'signIn', ICONS.user));
  }
  const me = el('button', { class: 'nav-link nav-me', attrs: { type: 'button', 'aria-expanded': 'false', 'aria-controls': 'me-sheet' } },
    icon(ICONS.user), el('span', {}, t('nav.me')));
  return el('nav', { class: 'bottom-bar', attrs: { 'aria-label': t('nav.main') } },
    ...ownLinks('bar'),
    sheet({ id: 'me-sheet', button: me, label: t('nav.me') }));
}

let extra = [];

/**
 * Builds the frame into <body>.
 * renderShell({account: {name, color, role, isModerator} | null, onSignOut, extraTools}) -> {main}.
 * extraTools: more nodes for the header's tool area (before the language button).
 */
export function renderShell({ account: a = null, onSignOut: so = null, extraTools = [] } = {}) {
  account = a;
  onSignOut = so;
  extra = extraTools;
  closers = [];
  const skip = el('a', { class: 'skip-link', attrs: { href: '#main' } }, t('app.skip'));
  skip.addEventListener('click', (e) => {
    e.preventDefault(); // keep the hash: it is the router's
    mainEl.focus();
  });

  messagesLinks = [];
  toolsEl = headerTools(extra);
  siteNavEl = siteNav();
  const header = el('header', { class: `site-header${account ? ' signed-in' : ''}${account && account.role === 'employer' ? ' employer' : ''}` },
    el('div', { class: 'wrap header-row' },
      brand(28),
      siteNavEl,
      toolsEl));

  headerEl = header;
  mainEl = el('main', { attrs: { id: 'main', tabindex: '-1' } });

  const footer = el('footer', { class: 'site-footer' },
    el('div', { class: 'wrap footer-row' },
      brand(22),
      el('p', { class: 'muted' }, t('app.slogan')),
      el('nav', { class: 'footer-nav', attrs: { 'aria-label': t('app.footerNav') } },
        el('a', { attrs: { href: '#/employers' } }, t('nav.employers')),
        el('a', { attrs: { href: '#/guide' } }, t('nav.guide')),
        el('a', { attrs: { href: '#/privacy' } }, t('nav.privacy')),
        el('a', { attrs: { href: '#/support' } }, t('nav.support')),
        el('a', { attrs: { href: '#/download' } }, t('nav.download')))));

  bottomEl = bottomBar();

  if (!outsideListening) {
    outsideListening = true;
    document.addEventListener('click', (e) => { for (const c of closers) c(e.target); });
  }
  if (!countsListening) {
    countsListening = true;
    subscribe('counts', drawCounts);
  }

  const body = document.body;
  clear(body);
  body.append(skip, header, mainEl, footer, bottomEl);
  drawCounts();
  if (activeRoute) setActiveNav(activeRoute);
  return { main: mainEl };
}

/**
 * Signing in or out: redraws the header's nav and tools and the bottom bar, keeping <main>.
 * a: {name, color, role, isModerator} or null.
 */
export function setAccount(a) {
  account = a;
  if (!toolsEl) return;
  headerEl.classList.toggle('signed-in', !!a);
  headerEl.classList.toggle('employer', !!a && a.role === 'employer');
  closers = [];
  messagesLinks = [];
  const tools = headerTools(extra);
  const nav = siteNav();
  const bottom = bottomBar();
  siteNavEl.replaceWith(nav);
  siteNavEl = nav;
  toolsEl.replaceWith(tools);
  bottomEl.replaceWith(bottom);
  toolsEl = tools;
  bottomEl = bottom;
  drawCounts();
  if (activeRoute) setActiveNav(activeRoute);
}

/** Marks the nav links of the current route (aria-current="page"). */
export function setActiveNav(route) {
  activeRoute = route;
  for (const a of document.querySelectorAll('[data-route]')) {
    if (a.dataset.route === route) a.setAttribute('aria-current', 'page');
    else a.removeAttribute('aria-current');
  }
}

/** Puts a screen into <main>. */
export function setMain(node) {
  mount(mainEl, node);
  return mainEl;
}

