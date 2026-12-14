// Site configuration from the page's meta tags. The publish workflow fills the
// Supabase tags; the site works as a plain download page without them.

/** Creating accounts on the website. Set it to false to close sign-up again
 *  (the form then points people to signing in). */
export const SIGNUP_OPEN = true;

/** Asking to be verified and uploading ID files on the website: the fallback
 *  for a page that couldn't ask the server. The website follows the server's
 *  switch (rpc/verification_is_open), which the owner can only open once the
 *  Vault secrets for the automatic deletion of ID files exist and a moderator
 *  is chosen (supabase/README.md). While it is closed, the verification
 *  screens say it opens soon; badges and the moderator page work either way. */
export const VERIFICATION_OPEN = false;

// What the server said (true or false), or null while unknown.
let serverVerificationOpen = null;

/** Remembers the server's answer (main.js asks it); anything but a boolean forgets it. */
export function setServerVerificationOpen(open) {
  serverVerificationOpen = typeof open === 'boolean' ? open : null;
}

/** Where the app's releases and issues live when the page can't tell. */
export const DEFAULT_REPO = 'NG01gamer/Gigvanta';

function meta(name) {
  const m = document.querySelector(`meta[name="${name}"]`);
  const v = m ? m.getAttribute('content').trim() : '';
  return v || null;
}

/** "owner/repo" from the gigvanta:repo tag, else from <owner>.github.io/<repo>/. */
export function repoFrom(metaValue, hostname, pathname) {
  if (metaValue) return metaValue;
  if (/\.github\.io$/i.test(hostname)) {
    const owner = hostname.split('.')[0];
    const first = pathname.split('/').filter(Boolean)[0];
    return `${owner}/${first || `${owner}.github.io`}`;
  }
  return null;
}

/** The site's own address: this page without its query and hash. */
export function siteUrlFrom(href) {
  const u = new URL(href);
  u.search = '';
  u.hash = '';
  return u.href;
}

export function readConfig() {
  const url = meta('gigvanta:supabase-url');
  return {
    supabaseUrl: url ? url.replace(/\/+$/, '') : null,
    anonKey: meta('gigvanta:supabase-anon-key'),
    repo: repoFrom(meta('gigvanta:repo'), location.hostname, location.pathname),
    siteUrl: siteUrlFrom(location.href),
  };
}

/** SIGNUP_OPEN, unless the test server's switch says otherwise: its
 *  gigvanta:signup-open tag ("1" open, "0" closed) is honoured only on 127.0.0.1. */
export function signupOpen() {
  const test = location.hostname === '127.0.0.1' ? meta('gigvanta:signup-open') : null;
  if (test === '0') return false;
  if (test === '1') return true;
  return SIGNUP_OPEN;
}

/** The server's switch, else VERIFICATION_OPEN, unless the test server's switch
 *  (honoured only on 127.0.0.1) says 0 or 1: the browser tests see both states
 *  either way. */
export function verificationOpen() {
  const test = location.hostname === '127.0.0.1' ? meta('gigvanta:verification-open') : null;
  if (test === '0') return false;
  if (test === '1') return true;
  if (serverVerificationOpen !== null) return serverVerificationOpen;
  return VERIFICATION_OPEN;
}
