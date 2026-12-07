// The page frame: skip link, header (brand, nav, theme menu, sign in), <main>,
// footer and the phone bottom bar. Screens go into <main> through setMain().
import { el, icon, clear, mount } from '../core/dom.js';
import { getTheme, setTheme, THEMES } from '../core/theme.js';

const ICONS = {
  home: 'M3 11.5 12 4l9 7.5M5.5 9.5V20h13V9.5',
  search: 'M10.5 17a6.5 6.5 0 1 0 0-13 6.5 6.5 0 0 0 0 13Zm4.75-1.75L20 20',
  guide: 'M4 5.5C6.5 4 9.5 4 12 5.5v14C9.5 18 6.5 18 4 19.5v-14Zm8 0c2.5-1.5 5.5-1.5 8 0v14c-2.5-1.5-5.5-1.5-8 0',
  user: 'M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8Zm-7 8c.8-3.4 3.6-5.5 7-5.5s6.2 2.1 7 5.5',
  theme: 'M12 3a9 9 0 1 0 0 18V3Z M12 3a9 9 0 0 1 0 18',
};

const TEXT = {
  skip: 'Skip to content',
  home: 'Gigvanta home',
  navLabel: 'Main',
  navHome: 'Home',
  findWork: 'Find work',
  guide: 'Guide',
  download: 'Download',
  privacy: 'Privacy',
  signIn: 'Sign in',
  theme: 'Theme',
  themeSystem: 'System',
  themeDark: 'Dark',
  themeLight: 'Light',
  slogan: 'Start small. Go further.',
  footerLabel: 'About Gigvanta',
};

let mainEl = null;

function wordmark() {
  return el('span', { class: 'wordmark' }, 'gigvanta', el('span', { class: 'dot' }, '.'));
}

function brand(size) {
  return el('a', { class: 'brand', attrs: { href: '#/', 'aria-label': TEXT.home } },
    el('img', { attrs: { src: 'img/logo.svg', alt: '', width: String(size), height: String(size) } }),
    wordmark());
}

function themeMenu() {
  const labels = { system: TEXT.themeSystem, dark: TEXT.themeDark, light: TEXT.themeLight };
  const current = el('span', { class: 'visually-hidden' });
  const button = el('button', {
    class: 'icon-btn', attrs: { type: 'button', 'aria-expanded': 'false', 'aria-controls': 'theme-menu' },
  }, icon(ICONS.theme), el('span', { class: 'visually-hidden' }, TEXT.theme), current);
  const options = THEMES.map((t) => el('button', {
    class: 'menu-item', attrs: { type: 'button', 'data-theme-choice': t, 'aria-pressed': 'false' },
    on: { click: () => { setTheme(t); sync(); close(true); } },
  }, labels[t]));
  const pop = el('div', { class: 'menu-pop', hidden: true, attrs: { id: 'theme-menu', role: 'group', 'aria-label': TEXT.theme } },
    ...options);
  const root = el('div', { class: 'menu' }, button, pop);

  function sync() {
    const t = getTheme();
    current.textContent = `: ${labels[t]}`;
    for (const o of options) o.setAttribute('aria-pressed', String(o.dataset.themeChoice === t));
  }
  function open() {
    pop.hidden = false;
    button.setAttribute('aria-expanded', 'true');
    const sel = options.find((o) => o.getAttribute('aria-pressed') === 'true') || options[0];
    sel.focus();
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
    if (!root.contains(e.relatedTarget)) close(false);
  });
  document.addEventListener('click', (e) => { if (!root.contains(e.target)) close(false); });
  sync();
  return root;
}

function navLink(href, label, route, iconPath) {
  return el('a', { class: 'nav-link', attrs: { href, 'data-route': route } },
    iconPath ? icon(iconPath) : null, el('span', {}, label));
}

/**
 * Builds the frame into <body>. renderShell({signedIn: false}) -> {main}.
 * extraTools: nodes for the header's tool area (the language button).
 */
export function renderShell({ signedIn = false, extraTools = [] } = {}) {
  const skip = el('a', { class: 'skip-link', attrs: { href: '#main' } }, TEXT.skip);
  skip.addEventListener('click', (e) => {
    e.preventDefault(); // keep the hash: it is the router's
    mainEl.focus();
  });

  const signIn = signedIn ? null
    : el('a', { class: 'btn btn-primary header-signin', attrs: { href: '#/sign-in', 'data-route': 'signIn' } },
      TEXT.signIn);

  const header = el('header', { class: 'site-header' },
    el('div', { class: 'wrap header-row' },
      brand(28),
      el('nav', { class: 'site-nav', attrs: { 'aria-label': TEXT.navLabel } },
        navLink('#/jobs', TEXT.findWork, 'jobs'),
        navLink('#/guide', TEXT.guide, 'guide'),
        navLink('#/download', TEXT.download, 'download')),
      el('div', { class: 'header-tools' }, ...extraTools, themeMenu(), signIn)));

  mainEl = el('main', { attrs: { id: 'main', tabindex: '-1' } });

  const footer = el('footer', { class: 'site-footer' },
    el('div', { class: 'wrap footer-row' },
      brand(22),
      el('p', { class: 'muted' }, TEXT.slogan),
      el('nav', { class: 'footer-nav', attrs: { 'aria-label': TEXT.footerLabel } },
        el('a', { attrs: { href: '#/guide' } }, TEXT.guide),
        el('a', { attrs: { href: '#/privacy' } }, TEXT.privacy),
        el('a', { attrs: { href: '#/download' } }, TEXT.download))));

  const bottom = el('nav', { class: 'bottom-bar', attrs: { 'aria-label': TEXT.navLabel } },
    navLink('#/', TEXT.navHome, 'home', ICONS.home),
    navLink('#/jobs', TEXT.findWork, 'jobs', ICONS.search),
    navLink('#/guide', TEXT.guide, 'guide', ICONS.guide),
    signedIn ? null : navLink('#/sign-in', TEXT.signIn, 'signIn', ICONS.user));

  const body = document.body;
  clear(body);
  body.append(skip, header, mainEl, footer, bottom);
  return { main: mainEl };
}

/** Marks the nav links of the current route (aria-current="page"). */
export function setActiveNav(route) {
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

