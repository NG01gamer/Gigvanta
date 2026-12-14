// "Under 18?": a short box on the page of a job open to under-18s, for signed-out
// visitors and for signed-in people under 18. The notes that apply to this job,
// the line that the limits count all jobs together, where to get help at once
// (ui/helpLine.js), and the guide.
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { youthNotes } from '../core/schedule.js';
import { helpLine } from './helpLine.js';

let seq = 0;

/** True for a job open to under-18s seen signed out, or by someone under 18. */
export function showsYouthBox(job, { signedIn = false, age = null } = {}) {
  if ((Number(job && job.min_age) || 15) >= 18) return false;
  if (!signedIn) return true;
  return age !== null && age !== undefined && age < 18;
}

export function youthBox(job) {
  const id = `u18-${++seq}`;
  return el('section', { class: 'youth-box', attrs: { 'aria-labelledby': id } },
    el('h2', { attrs: { id } }, t('u18.title')),
    el('ul', {}, ...youthNotes(job).map((k) => el('li', {}, t(k)))),
    el('p', {}, t('u18.allJobs')),
    helpLine({ level: 3 }),
    el('p', { class: 'muted small' }, `${t('u18.footer')} `, el('a', { attrs: { href: '#/guide' } }, t('u18.guide'))));
}
