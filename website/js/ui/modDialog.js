// The dialog an admin confirms an action in (deleting someone's job, post or
// comment, limiting an account or lifting the limit), with an optional reason.
// The reason goes to the person it concerns and to the moderators' log, or only
// to the log; `hint` says which. A refusal stays in the dialog, in words.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { errorMessage } from '../core/refusals.js';
import { openDialog } from './dialog.js';
import { field } from './field.js';

let seq = 0;

/** A failed admin call in words (the moderation page's fallback when the server gave no reason). */
export function modRefusal(err) {
  const m = errorMessage(err, 'moderation');
  return t(m.key, m.params);
}

/**
 * confirmModeration({title, body, confirmLabel, hint, danger, run(reason)}) -> Promise<boolean>:
 * true once run resolved (the dialog closed), false when cancelled.
 */
export function confirmModeration({ title, body, confirmLabel, hint, danger = true, run }) {
  const reason = field({ id: `md-${++seq}-reason`, label: t('mod.reason.label'), hint, maxLength: 200,
                         autocomplete: 'off' });
  return openDialog({
    title,
    body: el('div', { class: 'stack mod-dialog' }, el('p', {}, body), reason.root),
    confirmLabel,
    danger,
    onConfirm: async () => {
      try {
        await run(reason.input.value);
        return null;
      } catch (err) {
        return modRefusal(err);
      }
    },
  });
}
