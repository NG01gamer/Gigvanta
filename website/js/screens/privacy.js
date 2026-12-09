// "How Gigvanta handles your data" (#/privacy). Built from the account deletion
// and retained-records facts in docs/ONLINE_DESIGN.md, the ID documents that
// employers upload to be verified (docs/web/server-reference.md §3), the
// emails Gigvanta sends, when a worker is free and saved searches (owner only).
import { el } from '../core/dom.js';
import { t, tList } from '../core/i18n.js';
import { longDate } from '../core/format.js';
import { readConfig, DEFAULT_REPO } from '../config.js';

export const LAST_UPDATED = '2026-12-09';
const SECTIONS = ['keep', 'chats', 'emails', 'availability', 'searches', 'reports', 'ids', 'delete', 'browser'];

// A paragraph with [[…]] in it is a sentence still to be written by the owner: never shown.
const paras = (key) => tList(key).filter((p) => !p.includes('[[')).map((p) => el('p', {}, p));

function part(id, ...body) {
  return el('section', { class: 'doc-sec', attrs: { id: `privacy-${id}`, 'aria-labelledby': `privacy-${id}-h` } },
    el('h2', { attrs: { id: `privacy-${id}-h` } }, t(`privacy.${id}.title`)), ...body);
}

export async function render() {
  let repo = null;
  try { repo = readConfig().repo; } catch { /* use the default */ }
  const issues = `https://github.com/${repo || DEFAULT_REPO}/issues`;
  return el('article', { class: 'wrap screen doc' },
    el('h1', { attrs: { tabindex: '-1' } }, t('privacy.title')),
    el('p', { class: 'lede' }, t('privacy.lede')),
    ...SECTIONS.map((s) => part(s, ...paras(`privacy.${s}.body`))),
    part('contact', ...paras('privacy.contact.body'),
      el('p', {}, el('a', { attrs: { href: issues, rel: 'noopener' } }, t('privacy.contact.link')))),
    el('p', { class: 'muted doc-date' }, t('privacy.lastUpdated', { date: longDate(LAST_UPDATED) })));
}
