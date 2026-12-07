// "Page not found": an unknown address, or a screen this person can't open.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';

export async function render() {
  return el('section', { class: 'wrap screen' },
    el('h1', { attrs: { tabindex: '-1' } }, t('error.notFoundTitle')),
    el('p', { class: 'muted' }, t('error.notFoundBody')),
    el('p', {}, el('a', { class: 'btn btn-primary', attrs: { href: '#/' } }, t('error.goHome'))));
}
