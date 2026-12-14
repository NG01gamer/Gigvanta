// Report something to the moderators (ui-reference §5.19). Each person can report a thing once.
// The help line under the form says where to get help at once (ui/helpLine.js).
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { errorMessage } from '../core/refusals.js';
import { report, REPORT_REASONS } from '../api/reports.js';
import { openDialog } from './dialog.js';
import { field } from './field.js';
import { helpLine } from './helpLine.js';

const EFFECT = { job: 'report.effect.job', post: 'report.effect.content', comment: 'report.effect.content',
                 review: 'report.effect.review', message: 'report.effect.message', user: 'report.effect.user' };
let seq = 0;

/**
 * openReportDialog({kind, targetId, subject, alreadyReported}) -> Promise<boolean>
 * (true once the report was sent).
 */
export async function openReportDialog({ kind, targetId, subject, alreadyReported = false }) {
  if (alreadyReported) {
    await openDialog({
      title: t('report.titleAlready', { subject }),
      // The help line here too: someone back at Report because it goes on needs it most.
      body: el('div', { class: 'stack' }, el('p', {}, t('report.alreadyBody')), helpLine()),
      confirmLabel: t('report.ok'),
      cancelLabel: t('form.cancel'),
    });
    return false;
  }
  const n = ++seq;
  const radios = Object.keys(REPORT_REASONS).map((key) => {
    const input = el('input', { attrs: { type: 'radio', name: `rep-${n}-reason`, value: key, id: `rep-${n}-${key}` } });
    return { key, input, row: el('label', { class: 'radio-row', attrs: { for: `rep-${n}-${key}` } }, input,
      el('span', {}, t(`report.reason.${key}`))) };
  });
  const details = field({ id: `rep-${n}-details`, label: t('report.details'), type: 'textarea',
                          placeholder: t('report.detailsPlaceholder'), maxLength: 1000, counter: true });
  const body = el('div', { class: 'stack' },
    el('p', {}, `${t('report.intro')} ${t(EFFECT[kind] || 'report.effect.content')}`),
    el('fieldset', { class: 'choice-group' },
      el('legend', { class: 'field-label' }, t('report.reason')),
      ...radios.map((r) => r.row)),
    details.root,
    helpLine());
  return openDialog({
    title: t('report.title', { subject }),
    body,
    confirmLabel: t('report.send'),
    onConfirm: async () => {
      const chosen = radios.find((r) => r.input.checked);
      // The dialog shows the message above its buttons.
      if (!chosen) return t('report.err.reason');
      const len = [...details.input.value].length;
      if (len > 1000) return t('report.err.long', { count: len });
      try {
        await report(kind, targetId, { reason: chosen.key, details: details.input.value });
        return null;
      } catch (err) {
        const m = errorMessage(err, 'report');
        return t(m.key, m.params);
      }
    },
  });
}
