// Boot: framing check → config → i18n → theme → shell → router.
import { el, clear } from './core/dom.js';
import { applyTheme } from './core/theme.js';
import { initLang, onLangChange, t, detectLang } from './core/i18n.js';
import { readConfig } from './config.js';
import { renderShell, setMain, setActiveNav } from './ui/shell.js';
import { setDialogTexts } from './ui/dialog.js';
import { startRouter } from './core/router.js';
import { empty } from './ui/empty.js';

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
  notFound: { load: () => import('./screens/notFound.js'), title: 'error.notFoundTitle' },
};

// Detail screens light up the nav link of their list.
const NAV_OF = { job: 'jobs' };

function wrongRole(role) {
  return el('section', { class: 'wrap screen' },
    empty({ title: t(role === 'employer' ? 'error.forEmployers' : 'error.forWorkers'),
            action: { label: t('error.toJobs'), href: '#/jobs' }, level: 1 }));
}

function errorNode() {
  return el('section', { class: 'wrap screen' },
    empty({ title: t('error.screen'), action: { label: t('error.goHome'), href: '#/' }, level: 1 }));
}

function renderFrame() {
  setDialogTexts({ wait: t('form.wait'), cancel: t('form.cancel') });
  renderShell({ signedIn: false });
}

async function boot() {
  if (refuseFraming()) return;
  config = readConfig();
  applyTheme();
  await initLang();
  renderFrame();
  router = startRouter(ROUTES, {
    mount: (node) => setMain(node),
    onRoute: (route) => setActiveNav(NAV_OF[route.name] || route.name),
    getUser: () => null,
    wrongRole,
    errorNode,
  });
  onLangChange(() => {
    renderFrame();
    router.refresh();
    const b = document.querySelector('.lang-btn');
    if (b) b.focus();
  });
}

boot();
