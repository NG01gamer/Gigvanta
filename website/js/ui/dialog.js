// A modal dialog with a confirm and a cancel button, built on <dialog>.showModal().
// onConfirm resolves to null (done: the dialog closes) or to an error string,
// which is shown above the buttons while the dialog stays open; focus then goes
// to Confirm, unless onConfirm put it on a field of the dialog, which is then
// described by the error until the next try. Enter in a text field confirms.
//
// A dialog belongs to the account that was signed in when it opened. When another
// account signs in, or the person signs out (here or in another tab), it closes
// as if cancelled (resolving false), so nobody deletes, changes, blocks or reports
// as an account they didn't mean. A Confirm already on its way finishes as the
// account it started for; an error it brings back then closes the dialog too.
import { el } from '../core/dom.js';
import { getSession, onSessionChange } from '../api/auth.js';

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
    let described = null; // the field the error describes
    const describe = (node) => {
      if (described) {
        const ids = (described.getAttribute('aria-describedby') || '').split(/\s+/).filter((x) => x && x !== error.id);
        if (ids.length) described.setAttribute('aria-describedby', ids.join(' '));
        else described.removeAttribute('aria-describedby');
      }
      described = node;
      if (node) {
        const ids = (node.getAttribute('aria-describedby') || '').split(/\s+/).filter(Boolean);
        node.setAttribute('aria-describedby', [...ids, error.id].join(' '));
      }
    };
    let orphaned = false; // the account it was opened for is no longer signed in

    const finish = (ok) => { result = ok; dlg.close(); };
    const session = getSession();
    const owner = session ? session.user.id : null;
    const stopWatching = onSessionChange((s) => {
      if ((s ? s.user.id : null) === owner) return;
      orphaned = true;
      if (!busy) finish(false);
    });
    dlg.addEventListener('close', () => { stopWatching(); dlg.remove(); resolve(result); });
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
      describe(null);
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
      if (msg && orphaned) {
        finish(false);
      } else if (msg) {
        error.textContent = msg;
        error.hidden = false;
        // A field that onConfirm put focus on (the one to fix) keeps it.
        const a = document.activeElement;
        if (!a || a === document.body || a === confirm || !dlg.contains(a)) confirm.focus();
        else describe(a);
      } else {
        finish(true);
      }
    });

    // Enter in a text field confirms, as in a form; textareas, selects and buttons keep their own Enter.
    dlg.addEventListener('keydown', (e) => {
      if (e.key !== 'Enter' || e.isComposing || e.shiftKey) return;
      const tgt = e.target;
      if (!(tgt instanceof HTMLInputElement) || ['checkbox', 'radio', 'button', 'submit', 'reset', 'file'].includes(tgt.type)) return;
      e.preventDefault();
      confirm.click();
    });

    document.body.appendChild(dlg);
    dlg.showModal();
  });
}
