// A modal dialog with a confirm and a cancel button, built on <dialog>.showModal().
// onConfirm resolves to null (done: the dialog closes) or to an error string,
// which is shown above the buttons while the dialog stays open.
import { el } from '../core/dom.js';

let texts = { wait: 'Please wait…', cancel: 'Cancel' };
/** Lets the i18n layer give the built-in button texts. */
export function setDialogTexts(t) { texts = { ...texts, ...t }; }

let seq = 0;

export function openDialog({ title, body, confirmLabel, cancelLabel, danger = false, onConfirm }) {
  return new Promise((resolve) => {
    const id = `dlg-${++seq}`;
    const error = el('p', { class: 'dialog-error', attrs: { id: `${id}-err`, role: 'alert' }, hidden: true });
    const confirm = el('button', { class: `btn ${danger ? 'btn-danger' : 'btn-primary'}`, attrs: { type: 'button' } },
                       confirmLabel);
    const cancel = el('button', { class: 'btn', attrs: { type: 'button' } }, cancelLabel || texts.cancel);
    const content = typeof body === 'string' ? el('p', {}, body) : body;
    const dlg = el('dialog', { class: 'dialog', attrs: { 'aria-labelledby': `${id}-title`, 'aria-describedby': `${id}-err` } },
      el('h2', { attrs: { id: `${id}-title` } }, title),
      el('div', { class: 'dialog-body' }, content),
      error,
      el('div', { class: 'dialog-actions' }, cancel, confirm));
    let busy = false;
    let result = false;

    const finish = (ok) => { result = ok; dlg.close(); };
    dlg.addEventListener('close', () => { dlg.remove(); resolve(result); });
    dlg.addEventListener('cancel', (e) => { if (busy) e.preventDefault(); });
    cancel.addEventListener('click', () => { if (!busy) finish(false); });
    confirm.addEventListener('click', async () => {
      if (busy) return;
      busy = true;
      confirm.disabled = true;
      cancel.disabled = true;
      confirm.setAttribute('aria-busy', 'true');
      confirm.textContent = texts.wait;
      error.hidden = true;
      let msg = null;
      try {
        msg = onConfirm ? await onConfirm() : null;
      } catch (e) {
        msg = (e && e.message) || String(e);
      }
      busy = false;
      confirm.disabled = false;
      cancel.disabled = false;
      confirm.removeAttribute('aria-busy');
      confirm.textContent = confirmLabel;
      if (msg) {
        error.textContent = msg;
        error.hidden = false;
        confirm.focus();
      } else {
        finish(true);
      }
    });

    document.body.appendChild(dlg);
    dlg.showModal();
  });
}
