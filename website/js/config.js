// Site configuration from the page's meta tags. The publish workflow fills the
// Supabase tags; the site works as a plain download page without them.

/** Creating accounts on the website. Stays false until the owner confirms that
 *  email sending works (see the plan's M1 gate); then one commit flips it. */
export const SIGNUP_OPEN = false;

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

/** SIGNUP_OPEN, or the test server's switch (honoured only on 127.0.0.1). */
export function signupOpen() {
  if (SIGNUP_OPEN) return true;
  return location.hostname === '127.0.0.1' && meta('gigvanta:signup-open') === '1';
}
