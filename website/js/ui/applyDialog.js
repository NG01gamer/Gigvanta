// The Apply dialog (ui-reference §5.8). A failed send keeps the dialog open with the cover
// message still in its box.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import * as validate from '../core/validate.js';
import { errorMessage } from '../core/refusals.js';
import { apply } from '../api/applications.js';
import { openDialog } from './dialog.js';
import { field } from './field.js';

const VERIFIED = ['company', 'person'];

/** openApplyDialog(job) -> Promise<Application|null> (null when cancelled). */
export async function openApplyDialog(job) {
  const cover = field({ id: `apply-cover-${job.id}`, label: t('apply.cover'), type: 'textarea',
                        placeholder: t('apply.coverPlaceholder'), maxLength: 2000, counter: true });
  const body = el('div', { class: 'stack' },
    el('p', {}, t('apply.body')),
    VERIFIED.includes(job.employer_verification) ? null
      : el('p', { class: 'note note-warning' }, t('apply.safety')),
    cover.root);
  let result = null;
  const ok = await openDialog({
    title: t('job.applyFor', { title: job.title }),
    body,
    confirmLabel: t('apply.send'),
    onConfirm: async () => {
      const bad = validate.coverMessage(cover.input.value);
      // The dialog shows the message above its buttons; the text stays in the box.
      if (bad) return t(bad.key, bad.params);
      try {
        result = await apply(job.id, cover.input.value);
        return null;
      } catch (err) {
        const m = errorMessage(err, 'application');
        return t(m.key, m.params);
      }
    },
  });
  return ok ? result : null;
}
