// Boot: framing check → config → theme → shell → screen.
import { el, clear } from './core/dom.js';
import { applyTheme } from './core/theme.js';
import { readConfig } from './config.js';
import { renderShell, setMain } from './ui/shell.js';
import { homeScreen } from './screens/home.js';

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
  const langs = navigator.languages || [navigator.language || ''];
  const cs = langs.some((l) => /^(cs|sk)\b/i.test(l || ''));
  const link = el('a', { class: 'framed-link', attrs: { href: location.href, target: '_blank', rel: 'noopener noreferrer' } },
    cs ? 'Otevřít Gigvantu na vlastní kartě' : 'Open Gigvanta in its own tab');
  document.documentElement.lang = cs ? 'cs' : 'en';
  clear(document.body);
  document.body.append(el('p', { class: 'framed' }, link));
  return true;
}

function boot() {
  if (refuseFraming()) return;
  const config = readConfig();
  applyTheme();
  renderShell({ signedIn: false });
  setMain(homeScreen(config));
}

boot();
