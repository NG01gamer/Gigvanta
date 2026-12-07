// An application's progress: applied → accepted → started → completed, or
// applied → declined / withdrawn. The current step is the one being waited for
// (or under way); it carries aria-current="step".
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';

const MAIN = ['applied', 'accepted', 'started', 'completed'];
// How many of the main steps are done for each status.
const DONE = { pending: 1, accepted: 2, in_progress: 2, completed: 4 };
const ENDS = { rejected: 'declined', withdrawn: 'withdrawn' };

/** timelineSteps(status) -> [{key, state: 'done'|'current'|'todo'}] (pure). */
export function timelineSteps(status) {
  if (ENDS[status]) return [{ key: 'applied', state: 'done' }, { key: ENDS[status], state: 'current' }];
  const done = DONE[status] ?? 1;
  return MAIN.map((key, i) => ({ key, state: i < done ? 'done' : i === done ? 'current' : 'todo' }));
}

/** applicationTimeline(status) -> <ol> with aria-current="step" on the current step. */
export function applicationTimeline(status) {
  return el('ol', { class: `timeline${ENDS[status] ? ' timeline-ended' : ''}`, attrs: { 'aria-label': t('timeline.label') } },
    ...timelineSteps(status).map((s) => el('li', {
      class: `timeline-step timeline-${s.state} timeline-${s.key}`,
      attrs: { 'aria-current': s.state === 'current' ? 'step' : null },
    },
    el('span', { class: 'timeline-dot', attrs: { 'aria-hidden': 'true' } }),
    el('span', { class: 'timeline-label' }, t(`timeline.${s.key}`)),
    s.state === 'done' ? el('span', { class: 'visually-hidden' }, ` (${t('timeline.done')})`) : null)));
}
