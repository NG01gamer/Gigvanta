// An empty or "not available" state: a heading, an optional line and an optional action.
import { el } from '../core/dom.js';

/** empty({title, body?, action?: {label, href} | Node, level = 2}) */
export function empty({ title, body, action, level = 2 }) {
  const act = !action ? null
    : action.nodeType ? action
      : el('a', { class: 'btn', attrs: { href: action.href } }, action.label);
  return el('section', { class: 'empty' },
    el(`h${level}`, {}, title),
    body ? el('p', { class: 'muted' }, body) : null,
    act ? el('div', { class: 'empty-action' }, act) : null);
}
