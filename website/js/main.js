// Boot: framing check → config → i18n → theme → shell → screen.
import { el, clear } from './core/dom.js';
import { applyTheme } from './core/theme.js';
import { initLang, onLangChange, t, detectLang } from './core/i18n.js';
import { readConfig } from './config.js';
import { renderShell, setMain } from './ui/shell.js';
import { setDialogTexts } from './ui/dialog.js';
import { homeScreen } from './screens/home.js';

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

function render() {
  document.title = t('app.name');
  setDialogTexts({ wait: t('form.wait'), cancel: t('form.cancel') });
  renderShell({ signedIn: false });
  setMain(homeScreen(config));
}

async function boot() {
  if (refuseFraming()) return;
  config = readConfig();
  applyTheme();
  await initLang();
  render();
  onLangChange(() => {
    render();
    const b = document.querySelector('.lang-btn');
    if (b) b.focus();
  });
}

boot();
