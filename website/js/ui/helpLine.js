// Where to get help at once, next to every report and block dialog, in the
// "Under 18?" box and in the guide: 112 in danger, Linka bezpečí (116 111, free
// and day and night, for children and young people) and the labour inspectorate
// (SÚIP) for danger at work. A report goes to Gigvanta's moderators, who can't
// send help; these can.
//
// Nothing here touches document or window at import time (node --test imports it).
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';

/** The three lines: i18n key of the sentence (with {link}), the link's text, its aria-label and its address. */
export const HELP_LINES = [
  { key: 'help.emergency', text: '112', label: 'help.emergencyLabel', href: 'tel:112' },
  { key: 'help.linka', text: '116 111', label: 'help.linkaLabel', href: 'tel:116111' },
  { key: 'help.work', text: 'SÚIP', label: 'help.workLabel', href: 'https://www.suip.cz/', external: true },
];

/** A sentence from i18n with `node` in place of its {link}. */
function withLink(sentence, node) {
  const at = sentence.indexOf('{link}');
  if (at < 0) return [sentence, ' ', node];
  return [sentence.slice(0, at), node, sentence.slice(at + '{link}'.length)];
}

/**
 * helpLine({level, id}) -> the box. level: 2 or 3 gives it a heading of that level
 * (id: the heading's, for aria-labelledby); without one its title is a strong line
 * (inside a dialog).
 */
export function helpLine({ level = null, id = null } = {}) {
  const title = t('help.title');
  return el('div', { class: 'help-line', attrs: { 'data-help-line': '' } },
    level ? el(`h${level}`, { class: 'help-line-title', attrs: id ? { id } : {} }, title)
      : el('p', { class: 'help-line-title' }, el('strong', {}, title)),
    el('ul', {}, ...HELP_LINES.map((line) => el('li', {}, ...withLink(t(line.key), el('a', {
      attrs: {
        href: line.href, 'aria-label': t(line.label),
        ...(line.external ? { rel: 'noopener noreferrer', target: '_blank', hreflang: 'cs' } : {}),
      },
    }, line.text))))));
}
