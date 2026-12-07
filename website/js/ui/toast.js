// Short messages in a polite live region. Each stays 4 s; several stack.
import { el } from '../core/dom.js';

const STAY_MS = 4000;
let region = null;

function ensureRegion() {
  if (region && region.isConnected) return region;
  region = el('div', { class: 'toasts', attrs: { role: 'status', 'aria-live': 'polite', 'aria-atomic': 'false' } });
  document.body.appendChild(region);
  return region;
}

/** toast(text, kind = 'info' | 'success' | 'danger') */
export function toast(text, kind = 'info') {
  const k = ['info', 'success', 'danger'].includes(kind) ? kind : 'info';
  const item = el('div', { class: `toast toast-${k}` }, el('p', {}, String(text)));
  ensureRegion().appendChild(item);
  setTimeout(() => item.remove(), STAY_MS);
  return item;
}
