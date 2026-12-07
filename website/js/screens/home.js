// The front page. Task 9 builds the full page; this is its first part.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';

export function homeScreen() {
  return el('section', { class: 'hero' },
    el('div', { class: 'wrap' },
      el('h1', { attrs: { tabindex: '-1' } },
        el('span', {}, t('home.heroStart')), el('span', { class: 'go' }, t('home.heroGo'))),
      el('p', { class: 'lede' }, t('home.lede')),
      el('p', { class: 'cta' },
        el('a', { class: 'btn btn-primary btn-lg', attrs: { href: '#/jobs' } }, t('home.findWork')))));
}

/** The router's entry point. */
export async function render() {
  return homeScreen();
}
