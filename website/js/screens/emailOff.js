// Stop emails (#/email-off?t=<token>&g=<group>), the page every email links to.
// It works signed in or out and names no account: the signed token in the link
// says whose emails stop. Nothing is sent until a button is pressed (mail
// scanners open links too). Afterwards the token leaves the address bar.
import { el, mount } from '../core/dom.js';
import { t, hasText } from '../core/i18n.js';
import { href, replaceQuietly } from '../core/router.js';
import { stopEmails } from '../api/emailSettings.js';
import { toast } from '../ui/toast.js';

/** A group this page can name: any `g` with an `emailOff.group.<g>` text. */
const knownGroup = (g) => /^[a-z]{1,20}$/.test(g) && hasText(`emailOff.group.${g}`);

const settingsLink = () => el('p', {},
  el('a', { class: 'btn', attrs: { href: href('settings', { section: 'emails' }) } }, t('settings.title')));
// Job alerts are switched per saved search, in Saved.
const searchesLink = () => el('p', {},
  el('a', { class: 'btn', attrs: { href: href('saved', {}, { tab: 'searches' }) } }, t('saved.tab.searches')));

export async function render({ query, signal }) {
  const g = (query && query.get('g')) || '';
  const token = (query && query.get('t')) || '';
  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('emailOff.pageTitle'));
  const status = el('p', { class: 'email-off-status', attrs: { role: 'status', tabindex: '-1' } });
  const body = el('div', { class: 'stack' });
  const root = el('section', { class: 'wrap screen email-off' }, h1, status, body);

  // All emails stopped: job alerts go back on in Saved, the rest in Settings.
  const showDone = (group = g) => {
    h1.textContent = t('emailOff.pageTitle');
    if (group === 'all') {
      status.textContent = t('emailOff.doneAll');
      mount(body, [settingsLink(), searchesLink()]);
    } else {
      status.textContent = t(group === 'alerts' ? 'emailOff.doneAlerts' : 'emailOff.done');
      mount(body, group === 'alerts' ? searchesLink() : settingsLink());
    }
  };
  const showBad = () => {
    h1.textContent = t('emailOff.pageTitle');
    status.textContent = '';
    mount(body, [el('p', {}, t('emailOff.bad')), settingsLink()]);
  };

  if (!knownGroup(g)) { showBad(); return root; }
  // done=all: every email was stopped from this group's link.
  const done = query.get('done');
  if (done === '1' || done === 'all') { showDone(done === 'all' ? 'all' : g); return root; }
  if (!token) { showBad(); return root; }

  h1.textContent = t('emailOff.title', { group: t(`emailOff.group.${g}`) });
  let busy = false;
  const stop = async (group, button) => {
    if (busy) return;
    busy = true;
    for (const b of buttons) b.setAttribute('aria-disabled', 'true');
    button.setAttribute('aria-busy', 'true');
    try {
      await stopEmails(token, group);
      if (signal && signal.aborted) return;
      showDone(group);
      status.focus();
      replaceQuietly(href('emailOff', {}, { g, done: group === 'all' ? 'all' : 1 }), { signal });
    } catch (err) {
      if (signal && signal.aborted) return;
      if (err && (err.hint === 'bad_link' || err.hint === 'bad_group')) {
        showBad();
        h1.focus();
      } else {
        toast(t(err && err.status === 0 ? 'error.network' : 'error.generic'), 'danger');
        for (const b of buttons) b.removeAttribute('aria-disabled');
        button.removeAttribute('aria-busy');
      }
    } finally {
      busy = false;
    }
  };
  const one = el('button', { class: 'btn btn-primary', attrs: { type: 'button' } }, t('emailOff.stopOne'));
  const all = el('button', { class: 'btn', attrs: { type: 'button' } }, t('emailOff.stopAll'));
  const buttons = [one, all];
  one.addEventListener('click', () => stop(g, one));
  all.addEventListener('click', () => stop('all', all));
  mount(body, el('div', { class: 'settings-actions' }, one, all));
  return root;
}
