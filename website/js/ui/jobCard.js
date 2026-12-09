// One job in a list (ui-reference §5.6): category, title, employer, pay, place, duration,
// age, when it was posted, skills, the verification badge, Save and Apply.
import { el, icon } from '../core/dom.js';
import { t, getLang } from '../core/i18n.js';
import { href } from '../core/router.js';
import { categoryLabel, payParts, placeText, durationText, relativeTime } from '../core/format.js';
import { scheduleText } from '../core/scheduleText.js';
import { avatar } from './avatar.js';
import { verificationBadge } from './badges.js';

const STAR = 'M12 3.5l2.6 5.3 5.9.9-4.3 4.1 1 5.8-5.2-2.7-5.2 2.7 1-5.8-4.3-4.1 5.9-.9L12 3.5Z';
let seq = 0;

/** "dogs, walks" -> ['dogs', 'walks'] */
export function skillList(skills) {
  return String(skills || '').split(',').map((s) => s.trim()).filter(Boolean);
}

export function payFigure(job, { label = false } = {}) {
  const p = payParts(job.payment, job.payment_type);
  return el('p', { class: 'pay' },
    label ? el('span', { class: 'pay-label' }, t(job.payment_type === 'hourly' ? 'job.hourlyRate' : 'job.fixedPrice')) : null,
    el('span', { class: 'pay-number' }, p.number), ' ', el('span', { class: 'pay-unit' }, p.unit));
}

export function ratingText(job) {
  const n = Number(job.employer_review_count) || 0;
  const r = Number(job.employer_rating);
  if (!n || !Number.isFinite(r)) return t('job.noRatings');
  return t('job.rating', { rating: Math.round(r * 10) / 10 });
}

/** The skills as tags: up to 5, then "+N more". */
export function skillTags(skills, max = 5) {
  const list = skillList(skills);
  if (!list.length) return null;
  return el('ul', { class: 'tags' },
    ...list.slice(0, max).map((s) => el('li', { class: 'tag' }, s)),
    list.length > max ? el('li', { class: 'tag tag-more' }, t('job.moreSkills', { count: list.length - max })) : null);
}

/** A star that saves or un-saves the job. onToggle(next) -> Promise; on failure it flips back. */
export function saveStar(saved, onToggle) {
  const b = el('button', { class: 'icon-btn save-star', attrs: { type: 'button' } }, icon(STAR));
  const set = (v) => {
    b.setAttribute('aria-pressed', String(v));
    b.setAttribute('aria-label', t(v ? 'job.unsave' : 'job.save'));
    b.title = t(v ? 'job.unsave' : 'job.save');
  };
  let state = !!saved;
  set(state);
  b.addEventListener('click', async () => {
    if (b.disabled) return;
    const next = !state;
    b.disabled = true;
    set(next);
    try { await onToggle(next); state = next; } catch { set(state); }
    b.disabled = false;
  });
  return b;
}

/**
 * jobCard(job, {savedIds, myStatusByJob, canSave, canApply, signedIn, onToggleSave, onApply, now}) -> <article>
 * canApply: workers (and signed-out visitors, whose Apply leads to sign-in); employers see none.
 */
export function jobCard(job, { savedIds = new Set(), myStatusByJob = new Map(), canSave = false, canApply = true,
                              signedIn = false, onToggleSave, onApply, now = new Date() } = {}) {
  const id = `jc-${++seq}`;
  const jobHref = href('job', { id: job.id });
  const minAge = Number(job.min_age) || 15;
  const when = job.schedule_kind ? scheduleText(job, getLang()) : '';
  const meta = [placeText(job), when || durationText(job), minAge > 15 ? t('job.age', { age: minAge }) : null,
                t('job.posted', { when: relativeTime(job.created_at, now) })].filter(Boolean);

  const status = myStatusByJob.get(job.id);
  let action = null;
  if (job.status && job.status !== 'open') {
    action = el('span', { class: 'status status-closed' }, el('span', { class: 'status-dot', attrs: { 'aria-hidden': 'true' } }),
      t('job.closed'));
  } else if (status && status !== 'withdrawn') {
    action = el('span', { class: 'applied' }, t('job.applied'));
  } else if (canApply && !signedIn) {
    action = el('a', { class: 'btn btn-primary btn-sm', attrs: {
      href: href('signIn', {}, { next: jobHref }), 'aria-label': t('job.applyFor', { title: job.title }) } }, t('job.apply'));
  } else if (canApply && onApply) {
    action = el('button', { class: 'btn btn-primary btn-sm', attrs: {
      type: 'button', 'aria-label': t('job.applyFor', { title: job.title }) },
      on: { click: () => onApply(job) } }, t('job.apply'));
  }

  // The badge's explanation travels with the job link rather than adding a Tab stop per card.
  const badge = verificationBadge(job.employer_verification, job.employer_company_name,
                                  { explain: 'tooltip', describeId: `${id}-why` });
  const link = el('a', { class: 'job-link', attrs: { href: jobHref } }, job.title);
  if (badge.querySelector(`#${id}-why`)) link.setAttribute('aria-describedby', `${id}-why`);

  return el('article', { class: 'job-card', attrs: { 'aria-labelledby': id } },
    el('div', { class: 'job-card-head' },
      el('div', { class: 'job-card-titles' },
        el('p', { class: 'eyebrow' }, categoryLabel(job.category)),
        el('h3', { attrs: { id } }, link)),
      payFigure(job)),
    el('p', { class: 'job-employer' },
      avatar(job.employer_name, job.employer_avatar_color, 24),
      el('a', { attrs: { href: href('profile', { id: job.employer_id }) } }, job.employer_name || ''),
      el('span', { class: 'muted' }, ratingText(job))),
    job.description ? el('p', { class: 'job-excerpt muted' }, job.description) : null,
    el('p', { class: 'job-meta' }, meta.join(' · ')),
    skillTags(job.skills),
    el('div', { class: 'job-card-foot' },
      badge,
      el('div', { class: 'job-card-actions' },
        canSave && onToggleSave ? saveStar(savedIds.has(job.id), (next) => onToggleSave(job, next)) : null,
        action)));
}
