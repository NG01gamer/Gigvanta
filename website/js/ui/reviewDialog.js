// "Review <name>" (ui-reference §5.18): 1–5 stars with words, an optional comment, then
// "Submit review". A review already written (409) counts as done. A worker
// reviewing the employer of a completed application also sees "Yes, this job
// happened", ticked: with it, the job is confirmed once the review is saved.
import { el, svgEl } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { errorMessage } from '../core/refusals.js';
import { leaveReview } from '../api/reviews.js';
import { confirmCompleted } from '../api/applications.js';
import { openDialog } from './dialog.js';
import { field } from './field.js';

const STAR = 'M12 3.5l2.6 5.4 5.9.8-4.3 4.1 1 5.8L12 16.8l-5.2 2.8 1-5.8-4.3-4.1 5.9-.8L12 3.5Z';
const MAX_COMMENT = 1000;
let seq = 0;

function starIcon() {
  return svgEl('svg', { class: 'star-icon', attrs: { viewBox: '0 0 24 24', 'aria-hidden': 'true', focusable: 'false' } },
    svgEl('path', { attrs: { d: STAR } }));
}

/**
 * openReviewDialog({jobId, targetId, name, applicationId?, onConfirmed?}) -> Promise<boolean>
 * (true once the review is saved). With applicationId (the worker's own completed
 * application) the "this job happened" box shows; onConfirmed() runs once the job
 * is confirmed with it.
 */
export function openReviewDialog({ jobId, targetId, name, applicationId = null, onConfirmed = null }) {
  const n = ++seq;
  const word = el('p', { class: 'stars-word muted', attrs: { 'aria-hidden': 'true' } });
  const options = [1, 2, 3, 4, 5].map((v) => {
    const input = el('input', { class: 'star-input', attrs: { type: 'radio', name: `rev-${n}-rating`, value: String(v), id: `rev-${n}-${v}` } });
    const label = el('label', { class: 'star' }, input, starIcon(),
      el('span', { class: 'visually-hidden' }, t('review.star', { count: v, word: t(`review.word.${v}`) })));
    return { v, input, label };
  });
  const sync = () => {
    const chosen = options.find((o) => o.input.checked);
    const value = chosen ? chosen.v : 0;
    for (const o of options) o.label.classList.toggle('star-on', o.v <= value);
    word.textContent = value ? t(`review.word.${value}`) : '';
  };
  for (const o of options) o.input.addEventListener('change', sync);
  const stars = el('fieldset', { class: 'choice-group stars-group' },
    el('legend', { class: 'field-label' }, t('review.prompt')),
    el('div', { class: 'stars' }, ...options.map((o) => o.label)),
    word);
  const comment = field({ id: `rev-${n}-comment`, label: t('review.comment'), type: 'textarea',
                          placeholder: t('review.commentPlaceholder'), maxLength: MAX_COMMENT, counter: true });
  const happened = applicationId
    ? el('input', { attrs: { type: 'checkbox', id: `rev-${n}-happened` } })
    : null;
  if (happened) happened.checked = true;
  const body = el('div', { class: 'stack' }, el('p', {}, t('review.body')), stars, comment.root,
    happened ? el('label', { class: 'switch', attrs: { for: `rev-${n}-happened` } }, happened,
      el('span', {}, t('review.happened'))) : null);

  return openDialog({
    title: name ? t('review.title', { name }) : t('review.titleNoName'),
    body,
    confirmLabel: t('review.submit'),
    onConfirm: async () => {
      const chosen = options.find((o) => o.input.checked);
      if (!chosen) { options[0].input.focus(); return t('review.err.rating'); }
      if ([...comment.input.value.trim()].length > MAX_COMMENT) return t('review.err.long');
      try {
        await leaveReview({ jobId, targetId, rating: chosen.v, comment: comment.input.value });
      } catch (err) {
        if (err && err.hint === 'blocked') return t('review.err.blocked');
        const m = errorMessage(err, 'review');
        return t(m.key, m.params);
      }
      // The review is saved; the confirmation can still be given from My applications.
      if (happened && happened.checked) {
        try {
          await confirmCompleted(applicationId);
          if (onConfirmed) onConfirmed();
        } catch (err) {
          console.warn('could not confirm the job', err);
        }
      }
      return null;
    },
  });
}
