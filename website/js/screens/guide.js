// "Working at 15–17" (#/guide): a short summary of the Czech rules for working
// minors, with sources and the note to check with the Labour Office. The facts
// come from docs/web/working-at-15-17-sources.md only.
import { el } from '../core/dom.js';
import { t, tList } from '../core/i18n.js';
import { href } from '../core/router.js';
import { longDate } from '../core/format.js';
import { helpLine } from '../ui/helpLine.js';

export const LAST_CHECKED = '2026-12-07';
const SECTIONS = ['who', 'hours', 'when', 'what', 'pay', 'contracts', 'food'];
const SOURCES = [
  ['eures', 'https://eures.europa.eu/living-and-working/living-and-working-conditions/living-and-working-conditions-czechia_en'],
  ['mesec', 'https://www.mesec.cz/clanky/zaci-a-studenti-kdo-si-muze-vydelavat-na-letni-praznidnove-brigade-a-kdo-i-v-prubehu-skolniho-roku/'],
  ['jobs', 'https://www.jobs.cz/poradna/prvni-brigada-v-zivote-s-timto-navodem-se-neztratite/'],
  ['up', 'https://www.uradprace.cz/'],
];

const paras = (key) => tList(key).map((p) => el('p', {}, p));

function part(id, titleKey, ...body) {
  return el('section', { class: 'doc-sec', attrs: { id: `guide-${id}`, 'aria-labelledby': `guide-${id}-h` } },
    el('h2', { attrs: { id: `guide-${id}-h` } }, t(titleKey)), ...body);
}

export async function render() {
  return el('article', { class: 'wrap screen doc' },
    el('h1', { attrs: { tabindex: '-1' } }, t('guide.title')),
    el('p', { class: 'lede' }, t('guide.lede')),
    el('aside', { class: 'note note-warning doc-check', attrs: { 'aria-labelledby': 'guide-check-h' } },
      el('h2', { attrs: { id: 'guide-check-h' } }, t('guide.check.title')), ...paras('guide.check.body')),
    ...SECTIONS.map((s) => part(s, `guide.${s}.title`, ...paras(`guide.${s}.body`))),
    // Where to get help at once: 112, Linka bezpečí and the labour inspectorate.
    el('section', { class: 'doc-sec', attrs: { id: 'guide-help', 'aria-labelledby': 'guide-help-h' } },
      helpLine({ level: 2, id: 'guide-help-h' })),
    part('sources', 'guide.sources.title',
      el('ul', { class: 'doc-links' },
        ...SOURCES.map(([k, url]) => el('li', {},
          el('a', { attrs: { href: url, rel: 'noopener', hreflang: k === 'eures' ? 'en' : 'cs' } }, t(`guide.sources.${k}`)))))),
    el('p', { class: 'muted doc-date' }, t('guide.lastChecked', { date: longDate(LAST_CHECKED) })),
    el('p', { class: 'muted' }, t('guide.support'), ' ', el('a', { attrs: { href: href('support') } }, t('guide.supportLink'))),
    el('p', {}, el('a', { class: 'btn btn-primary', attrs: { href: href('jobs') } }, t('home.findWork'))));
}
