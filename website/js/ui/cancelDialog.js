// "Cancel the work?" for work under way (in progress), by either side: says what
// happens (no payment, no reviews, the other side is told, it can't be undone),
// takes an optional reason the other side reads, then cancels. A refusal stays
// in the dialog. Resolves to {app}: the cancelled application, or null when
// nothing changed (dismissed; or the work moved on meanwhile, then changed is true).
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { errorMessage } from '../core/refusals.js';
import { cancelWork, CANCEL_REASON_MAX } from '../api/applications.js';
import { openDialog } from './dialog.js';
import { field } from './field.js';

let seq = 0;

/**
 * openCancelWorkDialog({appId, side: 'worker'|'employer', job, name}) -> Promise<{app, changed}>
 * job: the job's title; name: the other side's name (the worker, for an employer).
 */
export async function openCancelWorkDialog({ appId, side, job, name }) {
  const n = ++seq;
  const reason = field({ id: `cw-${n}-reason`, label: t('cancel.reason'), type: 'textarea', hint: t('cancel.reasonHint'),
                         maxLength: CANCEL_REASON_MAX, counter: true, autocomplete: 'off' });
  const body = el('div', { class: 'stack' },
    el('p', {}, t(side === 'worker' ? 'cancel.bodyWorker' : 'cancel.bodyEmployer', { job, name })),
    reason.root);
  let app = null;
  let changed = false;
  const ok = await openDialog({
    title: t('cancel.title'),
    body,
    confirmLabel: t('cancel.confirm'),
    cancelLabel: t('cancel.keep'),
    danger: true,
    onConfirm: async () => {
      reason.setError(null);
      try {
        app = await cancelWork(appId, reason.input.value);
        return null;
      } catch (err) {
        if (err && err.code === 'reason_long') {
          reason.setError(t('cancel.err.long', { max: CANCEL_REASON_MAX }));
          reason.input.focus();
          return t('cancel.err.long', { max: CANCEL_REASON_MAX });
        }
        // The reason is a message: where the two can't write to each other, it is refused.
        if (err && err.hint === 'reason_refused') {
          reason.setError(t('refusal.reason_refused'));
          reason.input.focus();
          return t('refusal.reason_refused');
        }
        if (err && err.code === 'changed') {
          changed = true;   // closes; the caller reads the list again and says so
          return null;
        }
        const m = errorMessage(err, 'application');
        return t(m.key === 'error.application' ? 'cancel.err.failed' : m.key, m.params);
      }
    },
  });
  return { app: ok ? app : null, changed };
}

/**
 * cancelNote(application, viewer: 'worker'|'employer') -> "Cancelled by the employer." and the
 * reason as written, for cancelled work; else null.
 */
export function cancelNote(a, viewer) {
  if (!a || a.status !== 'cancelled') return null;
  const by = a.cancelled_by === viewer ? 'cancel.byYou'
    : a.cancelled_by === 'worker' ? 'cancel.byWorker' : a.cancelled_by === 'employer' ? 'cancel.byEmployer' : null;
  const reason = String(a.cancel_reason || '').trim();
  if (!by && !reason) return null;
  return el('p', { class: 'muted small cancel-note' },
    by ? t(by) : null,
    by && reason ? ' ' : null,
    reason ? el('span', { class: 'wrap-anywhere' }, t('cancel.reasonShown', { reason })) : null);
}
