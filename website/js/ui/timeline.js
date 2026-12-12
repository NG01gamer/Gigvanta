// An application's progress: applied → shortlisted (only while pending, once the
// employer shortlisted it) → accepted → started → completed → confirmed (the
// worker says the job happened), or applied → declined / withdrawn, or applied →
// accepted → started → cancelled (either side cancelled the work). The current
// step is the one being waited for (or under way); it carries aria-current="step".
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';

const MAIN = ['applied', 'accepted', 'started', 'completed', 'confirmed'];
// How many of the main steps are done for each status.
const DONE = { pending: 1, accepted: 2, in_progress: 2, completed: 4 };
const ENDS = { rejected: 'declined', withdrawn: 'withdrawn' };

/**
 * timelineSteps(status, {shortlisted, confirmed}) -> [{key, state: 'done'|'current'|'todo'}] (pure).
 * shortlisted: the application is on the employer's shortlist; confirmed: the worker confirmed the job.
 */
export function timelineSteps(status, { shortlisted = false, confirmed = false } = {}) {
  // Work under way that either side cancelled: started, then cancelled.
  if (status === 'cancelled') {
    return [...MAIN.slice(0, 3).map((key) => ({ key, state: 'done' })), { key: 'cancelled', state: 'current' }];
  }
  if (ENDS[status]) return [{ key: 'applied', state: 'done' }, { key: ENDS[status], state: 'current' }];
  const done = status === 'completed' && confirmed ? MAIN.length : DONE[status] ?? 1;
  const steps = MAIN.map((key, i) => ({ key, state: i < done ? 'done' : i === done ? 'current' : 'todo' }));
  if (status === 'pending' && shortlisted) steps.splice(1, 0, { key: 'shortlisted', state: 'done' });
  return steps;
}

/** applicationTimeline(status, marks) -> <ol> with aria-current="step" on the current step. */
export function applicationTimeline(status, marks = {}) {
  return el('ol', { class: `timeline${ENDS[status] || status === 'cancelled' ? ' timeline-ended' : ''}`, attrs: { 'aria-label': t('timeline.label') } },
    ...timelineSteps(status, marks).map((s) => el('li', {
      class: `timeline-step timeline-${s.state} timeline-${s.key}`,
      attrs: { 'aria-current': s.state === 'current' ? 'step' : null },
    },
    el('span', { class: 'timeline-dot', attrs: { 'aria-hidden': 'true' } }),
    el('span', { class: 'timeline-label' }, t(`timeline.${s.key}`)),
    s.state === 'done' ? el('span', { class: 'visually-hidden' }, ` (${t('timeline.done')})`) : null)));
}
