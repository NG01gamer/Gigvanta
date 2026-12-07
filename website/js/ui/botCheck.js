// Cloudflare Turnstile on the sign-in, sign-up and password-reset forms, and on
// the Settings dialogs that ask for the current password (a password sign-in). The
// token goes to Supabase Auth as gotrue_meta_security.captcha_token; Auth
// decides whether it is needed (the server is what enforces it).
//
// The script is Cloudflare's, loaded only when one of these forms opens, through
// a Trusted Types policy that accepts that one address and nothing else.
//
// If no check can be shown (no site key, the script didn't load, or the widget
// failed), the form is sent without a token: while the check is off in Supabase
// that just works, and when it is on, Auth refuses with a sentence the form shows.
import { el } from '../core/dom.js';
import { t, getLang } from '../core/i18n.js';

const SCRIPT = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit&onload=gvTurnstileReady';
/** The owner's public site key (the same as check.html); the meta tag can replace it. */
export const DEFAULT_SITE_KEY = '0x4AAAAAAGkrjC0I94Kq4QPs';

let loading = null;
let policy = null;

/** The site key from <meta name="gigvanta:turnstile-site-key">; an empty tag turns the check off. */
export function siteKey() {
  const m = document.querySelector('meta[name="gigvanta:turnstile-site-key"]');
  if (!m) return DEFAULT_SITE_KEY;
  return (m.getAttribute('content') || '').trim() || null;
}

function scriptUrl() {
  const tt = window.trustedTypes;
  if (!tt || typeof tt.createPolicy !== 'function') return SCRIPT;
  if (!policy) {
    policy = tt.createPolicy('gv-turnstile', {
      createScriptURL: (u) => {
        if (u !== SCRIPT) throw new TypeError('only the Turnstile script may load');
        return u;
      },
    });
  }
  return policy.createScriptURL(SCRIPT);
}

function loadTurnstile() {
  if (window.turnstile) return Promise.resolve(window.turnstile);
  if (!loading) {
    loading = new Promise((resolve, reject) => {
      window.gvTurnstileReady = () => resolve(window.turnstile);
      const s = document.createElement('script');
      s.async = true;
      s.addEventListener('error', () => { loading = null; s.remove(); reject(new Error('turnstile did not load')); });
      s.src = scriptUrl();
      document.head.appendChild(s);
    });
  }
  return loading;
}

function themeName() {
  const v = document.documentElement.getAttribute('data-theme');
  return v === 'light' || v === 'dark' ? v : 'auto';
}

/**
 * botCheck() -> {root, take()}
 * take() -> {token: string|null} when the form may be sent now, or {wait: true}
 * while the check is still running. A token is used once: take() starts a new check.
 */
export function botCheck() {
  const key = siteKey();
  const box = el('div', { class: 'bot-check-box' });
  const root = el('div', { class: 'bot-check', attrs: { role: 'group', 'aria-label': t('auth.check.label') } }, box);
  if (!key) root.hidden = true;
  // off: no key; loading: script or widget on its way; shown: waiting for a pass;
  // passed: a token is ready; unavailable: no check could be shown.
  let state = key ? 'loading' : 'off';
  let token = null;
  let widget = null;
  let ts = null;

  const draw = (tries = 0) => {
    if (!box.isConnected) {
      if (tries < 200) setTimeout(() => draw(tries + 1), 50);
      return;
    }
    try {
      widget = ts.render(box, {
        sitekey: key,
        language: getLang(),
        theme: themeName(),
        size: 'flexible',
        callback: (tk) => { token = tk; state = 'passed'; },
        'expired-callback': () => { token = null; state = 'shown'; },
        'timeout-callback': () => { token = null; state = 'shown'; },
        'error-callback': () => { token = null; state = 'unavailable'; },
      });
      if (state === 'loading') state = 'shown';
    } catch (err) {
      console.warn('bot check', err);
      state = 'unavailable';
    }
  };

  if (key) {
    loadTurnstile().then((api) => { ts = api; draw(); })
      .catch(() => { state = 'unavailable'; root.hidden = true; });
  }

  return {
    root,
    take() {
      if (state === 'passed' && token) {
        const out = token;
        token = null;
        state = 'shown';
        try { if (ts && widget !== null) ts.reset(widget); } catch { /* a new check starts on the next try */ }
        return { token: out };
      }
      if (state === 'off' || state === 'unavailable') return { token: null };
      return { wait: true };
    },
  };
}
