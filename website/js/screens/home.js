// The front page. Task 9 builds the full page; this is its first part.
import { el } from '../core/dom.js';

export function homeScreen() {
  return el('section', { class: 'hero' },
    el('div', { class: 'wrap' },
      el('h1', { attrs: { tabindex: '-1' } },
        el('span', {}, 'Start small.'), el('span', { class: 'go' }, 'Go further.')),
      el('p', { class: 'lede' },
        'Gigvanta is for small jobs in Prague: tutoring, dog walking, help at events. Find work or hire someone, then apply and chat in one place.'),
      el('p', { class: 'cta' },
        el('a', { class: 'btn btn-primary btn-lg', attrs: { href: '#/jobs' } }, 'Find work'))));
}
