// A "More actions" button that opens a short list of buttons. Escape, a click
// outside, or focus leaving it closes it. The items are built each time it
// opens, so a label that changed ("Report" → "Reported") is always current.
import { el, icon, clear } from '../core/dom.js';

const DOTS = 'M5 12h.01M12 12h.01M19 12h.01';
let seq = 0;

/**
 * actionMenu({label, items: () => [{label, onSelect, ariaLabel?, danger?}]}) -> {root, close}
 * onSelect runs after the menu has closed; when it resolves, focus returns to the
 * button if it is still on the page and nothing else took focus.
 */
export function actionMenu({ label, items }) {
  const id = `amenu-${++seq}`;
  const button = el('button', { class: 'icon-btn more-btn', attrs: { type: 'button', 'aria-expanded': 'false',
    'aria-controls': id } }, icon(DOTS), el('span', { class: 'visually-hidden' }, label));
  const pop = el('div', { class: 'menu-pop', hidden: true, attrs: { id, role: 'group', 'aria-label': label } });
  const root = el('div', { class: 'menu action-menu' }, button, pop);

  const outside = (e) => { if (!root.contains(e.target)) close(false); };
  function open() {
    clear(pop);
    for (const item of items()) {
      const b = el('button', { class: `menu-item${item.danger ? ' menu-item-danger' : ''}`, attrs: { type: 'button' } },
        item.label);
      if (item.ariaLabel) b.setAttribute('aria-label', item.ariaLabel);
      b.addEventListener('click', async () => {
        close(false);
        await item.onSelect();
        const active = document.activeElement;
        if (button.isConnected && (!active || active === document.body)) button.focus();
      });
      pop.appendChild(b);
    }
    pop.hidden = false;
    button.setAttribute('aria-expanded', 'true');
    document.addEventListener('click', outside, true);
    if (pop.firstElementChild) pop.firstElementChild.focus();
  }
  function close(focusButton) {
    if (pop.hidden) return;
    pop.hidden = true;
    button.setAttribute('aria-expanded', 'false');
    document.removeEventListener('click', outside, true);
    if (focusButton) button.focus();
  }
  button.addEventListener('click', () => (pop.hidden ? open() : close(false)));
  root.addEventListener('keydown', (e) => {
    if (e.key === 'Escape' && !pop.hidden) { e.stopPropagation(); close(true); }
  });
  root.addEventListener('focusout', (e) => {
    if (e.relatedTarget && !root.contains(e.relatedTarget)) close(false);
  });
  return { root, close, button };
}
