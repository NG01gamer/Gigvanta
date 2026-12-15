// Post a job and Edit job (#/post-job, #/post-job/<id>, employers, ui-reference §5.12):
// the job, pay and time, who can apply, and beside them "From post to paid".
// The same checks as the app, before anything is sent; the server decides the rest.
//
// Editing warns before saving: once someone is accepted the pay can only go up,
// and a higher minimum age closes the applications of anyone now too young.
// Applicants' ages are private, so the note says how many could be affected and
// the save then says how many the server closed.
//
// "When is the work?": one day, a run of dates, every week or flexible. A new
// job needs one; a job from the older apps has none and can be saved as it is.
// Switching kinds keeps what was typed on screen, but only what the kind uses
// is sent. "Schedule details" follows the schedule while it is the generated
// text; text the employer wrote is kept. A job open to under-18s that asks for
// night work, long shifts or long weeks can't be saved (the server agrees).
//
// A job that opens, and an edit of an open or closed one, keeps to the listing
// rules (core/listingQuality.js, as the server): a description of at least 120
// characters and 20 words with a live count under it and what to write about,
// a complete schedule, and hourly pay of at least the minimum wage, shown
// beside the pay. A draft saves without them.
//
// The same form edits someone else's job for an admin (#/moderate-job/<id>,
// screens/modJob.js): prefilled from the job as it is shown, with Open or
// Closed and an optional reason for the employer, and saved with
// rpc/admin_update_job, which keeps every rule the employer's own save meets.
// Applications are the employer's to read, so the notes about them say what
// happens without counting anyone.
import { el } from '../core/dom.js';
import { t, getLang } from '../core/i18n.js';
import { href, navigate, routeAvailable } from '../core/router.js';
import {
  CATEGORIES, DURATION_KINDS, EXPERIENCE_LEVELS, LOCATION_GROUPS, ONLINE, categoryLabel, locationGroupLabel,
  locationLabel, longDate,
} from '../core/format.js';
import * as lq from '../core/listingQuality.js';
import { errorMessage } from '../core/refusals.js';
import * as v from '../core/validate.js';
import { createJob, updateJob, myJob, getJob, applicantSummary, changeRechecked, closedSince, jobPatch, AGES,
  minAgeChoices }
  from '../api/jobs.js';
import { adminUpdateJob } from '../api/moderation.js';
import { getMe } from '../core/store.js';
import { KINDS, hasEnded, hhmm, normalizeSchedule, pragueToday, youthClash, youthCaution, youthNotes }
  from '../core/schedule.js';
import { derivedDurationKind, durationFor, scheduleText, weekdayNames, youthReviewed, reviewKey }
  from '../core/scheduleText.js';
import { openDialog } from '../ui/dialog.js';
import { field, focusFirstError } from '../ui/field.js';
import { formError } from '../ui/authForm.js';
import { skillList } from '../ui/jobCard.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';
import { adultConfirm } from '../ui/adultConfirm.js';

let seq = 0;

const isAbort = (err) => err && err.name === 'AbortError';

// Refusals worded for the employer, as an admin reads them.
const ADMIN_KEYS = { 'refusal.pay_locked': 'mod.job.payLocked', 'refusal.own_case': 'mod.job.own' };

// The listing refusals the server names a field for: the message goes there.
const REFUSAL_FIELDS = {
  'refusal.job_title_short': 'title',
  'refusal.job_description_short': 'description',
  'refusal.job_description_repetitive': 'description',
  'refusal.job_schedule_unrealistic': 'end_time',
  'refusal.job_pay_unrealistic': 'payment',
};

/** What to write about, under the description. */
const TIPS = ['tasks', 'place', 'who', 'bring', 'pay'];

/** Where a saved job takes the person: My jobs, or the job itself in a build without it. */
const afterSave = (id) => (routeAvailable('myJobs') ? '#/my-jobs' : href('job', { id }));

function cantEdit() {
  return el('section', { class: 'wrap screen' },
    empty({ title: t('post_job.cantEdit'), body: t('post_job.cantEditBody'), level: 1,
            action: routeAvailable('myJobs') ? { label: t('post_job.backToMyJobs'), href: '#/my-jobs' } : null }));
}

/** An admin's edit of a job they can't see (gone, closed, hidden or a draft), or of their own. */
function cantModerate(own) {
  return el('section', { class: 'wrap screen' },
    empty({ title: t(own ? 'mod.job.own' : 'mod.job.cant'), body: t(own ? 'mod.job.ownBody' : 'mod.job.cantBody'),
            level: 1,
            action: own && routeAvailable('myJobs') ? { label: t('post_job.backToMyJobs'), href: '#/my-jobs' }
              : { label: t('job.browse'), href: '#/jobs' } }));
}

function guide() {
  return el('aside', { class: 'post-guide', attrs: { 'aria-labelledby': 'post-guide-title' } },
    el('h2', { attrs: { id: 'post-guide-title' } }, t('post_job.guide.title')),
    el('ol', { class: 'post-guide-steps' },
      ...[1, 2, 3, 4].map((i) => el('li', {},
        el('h3', {}, t(`post_job.guide.${i}.title`)),
        el('p', { class: 'muted' }, t(`post_job.guide.${i}.body`))))));
}

/** An error under a group of controls (the kinds, the weekdays), shaped like field()'s. */
function groupError(id, root, focusable) {
  const errorEl = el('p', { class: 'field-error', attrs: { id }, hidden: true });
  root.append(errorEl);
  return {
    root,
    get input() { return focusable(); },
    setError(text) {
      errorEl.textContent = text || '';
      errorEl.hidden = !text;
      if (text) root.setAttribute('aria-describedby', id); else root.removeAttribute('aria-describedby');
    },
    get hasError() { return !errorEl.hidden; },
  };
}

function group(id, title, ...children) {
  return el('fieldset', { class: 'form-group' },
    el('legend', {}, el('h2', { attrs: { id } }, title)), ...children);
}

export function render(ctx) {
  return renderForm(ctx);
}

/** The form; admin: true edits someone else's published job as an admin. */
export async function renderForm({ params, signal }, { admin = false } = {}) {
  const id = params && params.id;
  let job = null;
  let summary = { accepted: 0, waiting: [] };
  let rechecked = false;
  if (id) {
    try {
      [job, summary] = admin ? [await getJob(id, { signal }), summary] : await Promise.all([
        myJob(id, { signal }),
        applicantSummary(id, { signal }).catch((err) => {
          if (isAbort(err)) throw err;
          console.warn('could not load the applications', err);
          return summary;
        }),
      ]);
    } catch (err) {
      if (signal && signal.aborted) throw err;
      const m = errorMessage(err, 'generic');
      return el('section', { class: 'wrap screen' },
        empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
                action: { label: t('form.retry'), href: href(admin ? 'modJob' : 'postJob', { id }), retry: true } }));
    }
    if (admin) {
      const me = getMe();
      if (job && me && job.employer_id === me.id) return cantModerate(true);
      if (!job || job.status === 'draft' || job.hidden) return cantModerate(false);
    } else if (!job) return cantEdit();
    // A bigger change to the only approved listing sends it back to a moderator: said beside the form.
    if (!admin && job.review_state === 'approved' && job.status !== 'draft') {
      rechecked = await changeRechecked(id, { signal });
    }
  }

  const n = ++seq;
  const fid = (x) => `pj-${n}-${x}`;
  const j = job || {};
  const choose = t('post_job.choose');
  let payType = j.payment_type === 'fixed' ? 'fixed' : 'hourly';
  const payLocked = !!job && summary.accepted > 0;

  const f = {
    title: field({ id: fid('title'), label: t('post_job.field.title'), placeholder: t('post_job.ph.title'),
                   value: j.title }),
    description: field({ id: fid('desc'), label: t('post_job.field.description'), type: 'textarea',
                         placeholder: t('post_job.ph.description'), value: j.description, hint: ' ' }),
    category: field({ id: fid('cat'), label: t('post_job.field.category'), type: 'select', placeholder: choose,
                      options: CATEGORIES.map((c) => [c, categoryLabel(c)]), value: j.category }),
    location: field({ id: fid('loc'), label: t('post_job.field.location'), type: 'select', placeholder: choose,
                      options: LOCATION_GROUPS.map((g) => ({ group: locationGroupLabel(g.key),
                                                             options: g.places.map((p) => [p, locationLabel(p)]) })),
                      value: j.location }),
    skills: field({ id: fid('skills'), label: t('post_job.field.skills'), placeholder: t('post_job.ph.skills'),
                    value: j.skills }),
    payment: field({ id: fid('pay'), label: t(`post_job.field.${payType === 'fixed' ? 'payFixed' : 'payHourly'}`),
                     placeholder: t('post_job.ph.pay'), inputmode: 'numeric', autocomplete: 'off', hint: ' ',
                     value: j.payment !== undefined && j.payment !== null ? Math.round(Number(j.payment)) : '' }),
    duration_kind: field({ id: fid('dk'), label: t('post_job.field.durationKind'), type: 'select', placeholder: choose,
                           options: DURATION_KINDS.map((k) => [k, t(`duration.${k}`)]), value: j.duration_kind }),
    duration: field({ id: fid('sched'), label: t('post_job.field.schedule'), placeholder: t('post_job.ph.schedule'),
                      value: j.duration }),
    experience_level: field({ id: fid('exp'), label: t('post_job.field.experience'), type: 'select',
                              options: EXPERIENCE_LEVELS.map((k) => [k, t(`experience.${k}`)]),
                              value: j.experience_level || 'none' }),
    min_age: field({ id: fid('age'), label: t('post_job.field.minAge'), type: 'select',
                     options: minAgeChoices(j.min_age).map((a) => [a, AGES.includes(a)
                       ? t(`post_job.age.${a}`) : t('post_job.age.other', { age: a })]),
                     value: minAgeChoices(j.min_age).includes(Number(j.min_age)) ? Number(j.min_age) : 15 }),
  };

  // The description's count, under it: characters and words against the
  // minimum. The count is the field's hint (read with the field); a screen
  // reader hears only when it becomes long enough or short again.
  const descCount = f.description.root.querySelector('.field-hint');
  descCount.classList.add('desc-count');
  f.description.input.after(descCount);
  const descNews = el('p', { class: 'visually-hidden', attrs: { 'aria-live': 'polite' } });
  let longEnough = null;
  function drawCount() {
    const text = f.description.input.value;
    const chars = lq.textChars(text);
    const words = lq.countedWords(text).length;
    const enough = chars >= lq.DESCRIPTION_MIN_CHARS && words >= lq.DESCRIPTION_MIN_WORDS;
    descCount.textContent = t('post_job.count', { chars, words, minChars: lq.DESCRIPTION_MIN_CHARS,
                                                  minWords: lq.DESCRIPTION_MIN_WORDS });
    descCount.classList.toggle('is-enough', enough);
    if (longEnough !== null && enough !== longEnough) {
      descNews.textContent = t(enough ? 'post_job.countEnough' : 'post_job.countShort');
    }
    longEnough = enough;
  }
  f.description.input.addEventListener('input', drawCount);
  drawCount();
  const tips = el('div', { class: 'desc-tips' },
    el('p', { class: 'desc-tips-title' }, t('post_job.tips.title')),
    el('ul', { class: 'desc-tips-list' }, ...TIPS.map((k) => el('li', {}, t(`post_job.tips.${k}`)))),
    descNews);

  // When is the work?
  const today = pragueToday();
  const stored = job ? normalizeSchedule(j) : null;
  let kind = stored ? stored.schedule_kind : null;
  const days = new Set(stored && stored.weekdays ? stored.weekdays : []);
  const dateField = (key, x, label) => {
    const d = field({ id: fid(x), label: t(`post_job.when.field.${label}`), type: 'date', value: j[key] });
    d.input.min = today;
    return d;
  };
  f.start_date = dateField('start_date', 'start', 'date');
  f.end_date = dateField('end_date', 'end', 'lastDay');
  f.start_time = field({ id: fid('starts'), label: t('post_job.when.field.starts'), type: 'time', value: hhmm(j.start_time) });
  f.end_time = field({ id: fid('ends'), label: t('post_job.when.field.ends'), type: 'time', value: hhmm(j.end_time) });

  const kindRadios = KINDS.map((k) => {
    const rid = fid(`kind-${k}`);
    const input = el('input', { attrs: { type: 'radio', name: fid('kind'), id: rid, value: k } });
    input.checked = kind === k;
    input.addEventListener('change', () => { if (input.checked) { kind = k; scheduleChanged(); } });
    return el('label', { class: 'choice', attrs: { for: rid } }, input, el('span', {}, t(`post_job.when.kind.${k}`)));
  });
  const kindSet = el('fieldset', { class: 'choice-group when-kinds' },
    el('legend', { class: 'field-label' }, t('post_job.when.title')),
    el('div', { class: 'choice-row' }, ...kindRadios));
  f.schedule_kind = groupError(fid('kind-error'), kindSet,
    () => kindRadios.map((l) => l.querySelector('input')).find((i) => i.checked) || kindRadios[0].querySelector('input'));

  const names = weekdayNames(getLang());
  const dayButtons = names.map((name, i) => {
    const b = el('button', { class: 'pill day-pill', attrs: { type: 'button', 'aria-pressed': String(days.has(i + 1)) } }, name);
    b.addEventListener('click', () => {
      if (days.has(i + 1)) days.delete(i + 1); else days.add(i + 1);
      b.setAttribute('aria-pressed', String(days.has(i + 1)));
      scheduleChanged();
    });
    return b;
  });
  const daySet = el('fieldset', { class: 'choice-group when-days' },
    el('legend', { class: 'field-label' }, t('post_job.when.field.days')),
    el('div', { class: 'pills' }, ...dayButtons));
  f.weekdays = groupError(fid('days-error'), daySet, () => dayButtons[0]);

  const datePair = el('div', { class: 'form-pair' }, f.start_date.root, f.end_date.root);
  const publicHint = el('p', { class: 'field-hint', attrs: { id: fid('public') } }, t('post_job.when.public'));
  const times = el('div', { class: 'when-times' },
    el('div', { class: 'form-pair' }, f.start_time.root, f.end_time.root), publicHint);
  for (const x of [f.start_time, f.end_time]) {
    const ids = (x.input.getAttribute('aria-describedby') || '').split(/\s+/).filter(Boolean);
    x.input.setAttribute('aria-describedby', [...ids, publicHint.id].join(' '));
  }
  const ownNote = el('p', { class: 'field-hint own-note', attrs: { 'aria-live': 'polite' }, hidden: true },
    t('post_job.when.ownText'));
  // Open to under-18s: every such job waits for a moderator, whoever posts it (an admin's own go live).
  const reviewNote = el('p', { class: 'note review-note', attrs: { 'aria-live': 'polite' }, hidden: true },
    t('post_job.youthReviewNote'));
  const changeNote = rechecked
    ? el('p', { class: 'note change-note' }, t(Number(j.min_age) < 18 ? 'post_job.reviewChangeYouth' : 'post_job.reviewChange'))
    : null;
  // A job whose last day has passed can't be opened again until its dates move.
  // A draft was never open, so it says "publish" rather than "open again".
  const endedKey = job && j.status === 'draft' ? 'refusal.job_ended_draft' : 'refusal.job_ended';
  const endedNote = job && hasEnded(j, today) ? el('p', { class: 'note note-warning ended-note' }, t(endedKey)) : null;
  const whenBlock = el('div', { class: 'when-block' }, endedNote, kindSet, datePair, daySet, times);

  const LABELS = {
    once: ['date', null],
    dates: ['firstDay', 'lastDay'],
    weekly: ['from', 'until'],
  };
  function drawKind() {
    const labels = LABELS[kind];
    datePair.hidden = !labels;
    times.hidden = !labels;
    daySet.hidden = kind !== 'dates' && kind !== 'weekly';
    f.end_date.root.hidden = !labels || !labels[1];
    if (labels) {
      f.start_date.root.querySelector('label').textContent = t(`post_job.when.field.${labels[0]}`);
      if (labels[1]) f.end_date.root.querySelector('label').textContent = t(`post_job.when.field.${labels[1]}`);
    }
    // Flexible and older jobs say how long the job takes; the others follow from the schedule.
    f.duration_kind.root.hidden = !!labels;
  }

  const order = ['title', 'description', 'category', 'location', 'skills', 'payment', 'schedule_kind', 'start_date',
                 'end_date', 'weekdays', 'start_time', 'end_time', 'duration_kind', 'duration',
                 'experience_level', 'min_age'];

  // Payment type: Hourly | Fixed. Locked pay keeps its type.
  const payLabel = f.payment.root.querySelector('label');
  const typeRadio = (value) => {
    const rid = fid(`type-${value}`);
    const input = el('input', { attrs: { type: 'radio', name: fid('type'), id: rid, value } });
    input.checked = payType === value;
    if (payLocked && value !== j.payment_type) input.disabled = true;
    input.addEventListener('change', () => {
      if (!input.checked) return;
      payType = value;
      payLabel.textContent = t(`post_job.field.${value === 'fixed' ? 'payFixed' : 'payHourly'}`);
      drawPayHint();
    });
    return el('label', { class: 'choice', attrs: { for: rid } }, input, el('span', {}, t(`post_job.type.${value}`)));
  };
  // Beside hourly pay: the minimum wage, and the next one once it is known.
  // The field's own hint, so it is read with the field.
  const payHint = f.payment.root.querySelector('.field-hint');
  payHint.classList.add('pay-hint');
  f.payment.input.after(payHint);
  function drawPayHint() {
    const { now, next } = lq.wageNow(today);
    payHint.hidden = payType !== 'hourly' || !now;
    if (payHint.hidden) { payHint.textContent = ''; return; }
    payHint.textContent = next
      ? t('post_job.payHintNext', { min: Math.ceil(now.czk), next: Math.ceil(next.czk), date: longDate(next.from) })
      : t('post_job.payHint', { min: Math.ceil(now.czk) });
  }
  const payTypes = el('fieldset', { class: 'choice-group pay-types' },
    el('legend', { class: 'field-label' }, t('post_job.field.paymentType')),
    el('div', { class: 'choice-row' }, typeRadio('hourly'), typeRadio('fixed')));
  drawPayHint();

  const remoteBox = el('input', { attrs: { type: 'checkbox', id: fid('remote') } });
  remoteBox.checked = !!j.remote;
  const remoteSwitch = el('label', { class: 'switch', attrs: { for: fid('remote') } }, remoteBox,
    el('span', {}, t('post_job.field.remote')));
  // An Online job is always remote (the server ticks it too): the switch is
  // ticked and locked while Online is chosen, and gets the person's choice back after.
  const onlineNote = el('p', { class: 'field-hint', attrs: { id: fid('remote-hint'), 'aria-live': 'polite' }, hidden: true },
    t('post_job.onlineRemote'));
  const remote = el('div', { class: 'field remote-field' }, remoteSwitch, onlineNote);
  let ownRemote = remoteBox.checked;
  remoteBox.addEventListener('change', () => { if (!remoteBox.disabled) ownRemote = remoteBox.checked; });
  function lockRemote() {
    const online = f.location.input.value === ONLINE;
    remoteBox.disabled = online;
    remoteBox.checked = online || ownRemote;
    onlineNote.hidden = !online;
    if (online) remoteBox.setAttribute('aria-describedby', onlineNote.id); else remoteBox.removeAttribute('aria-describedby');
  }
  f.location.input.addEventListener('change', lockRemote);
  lockRemote();

  const payNote = payLocked ? el('p', { class: 'muted small pay-note' }, t('post_job.payLocked')) : null;
  // The red note under Minimum age: shown while the chosen age is above the job's
  // and someone is waiting or accepted. An admin can't count the applications,
  // so it says what happens to anyone now too young.
  const ageNote = el('p', { class: 'field-error age-note', attrs: { id: fid('age-note'), 'aria-live': 'polite' }, hidden: true });
  function drawAgeNote() {
    const age = Number(f.min_age.input.value);
    const raised = !!job && age > Number(j.min_age || 15);
    const show = raised && (admin || summary.waiting.length > 0);
    ageNote.hidden = !show;
    ageNote.textContent = !show ? '' : admin ? t('mod.job.ageNote', { age })
      : t('post_job.ageNote', { count: summary.waiting.length, age });
  }
  f.min_age.input.addEventListener('change', drawAgeNote);
  drawAgeNote();

  /** The schedule as it is sent: only what the chosen kind uses. */
  const schedule = () => normalizeSchedule({
    schedule_kind: kind, start_date: f.start_date.input.value, end_date: f.end_date.input.value,
    weekdays: [...days], start_time: f.start_time.input.value, end_time: f.end_time.input.value,
  });

  // Under 18: a clash blocks saving and offers "Make it 18+"; a long or late job
  // shows the notes young applicants will see.
  const make18 = el('button', { class: 'btn', attrs: { type: 'button' } }, t('post_job.youth.make18'));
  const youth = el('div', { class: 'youth-check', attrs: { tabindex: '-1', 'aria-live': 'polite' }, hidden: true });
  let clash = false;
  let youthShown = '';
  // Night work, long shifts or long weeks written in the title, the description, the skills or the details
  // (the server reads them too: youth_hours). On an edit, only what changed or a new age counts,
  // as the server checks.
  function youthText(age) {
    if (!(age < 18)) return false;
    const ageChanged = !job || age !== Number(j.min_age || 15);
    return ['title', 'description', 'skills', 'duration'].some((k) => {
      const value = f[k].input.value;
      return (ageChanged || value.trim() !== String(j[k] ?? '').trim()) && lq.youthTextProblem(value);
    });
  }
  function drawYouth() {
    const s = { ...schedule(), min_age: Number(f.min_age.input.value) };
    clash = youthClash(s) || youthText(s.min_age);
    // Editing an approved job open to under-18s: the change note says it instead.
    reviewNote.hidden = admin || !youthReviewed(s) || (rechecked && Number(j.min_age) < 18);
    const caution = !clash && youthCaution(s);
    const notes = caution ? youthNotes(s) : [];
    // Rebuilt only when it says something else: the box is a live region, and
    // a screen reader would read it again on every key in a date or time field.
    const shown = clash ? 'clash' : caution ? `caution ${notes.join(' ')}` : '';
    if (shown === youthShown) return;
    youthShown = shown;
    youth.hidden = !clash && !caution;
    youth.classList.toggle('youth-clash', clash);
    if (clash) youth.replaceChildren(el('p', { class: 'field-error' }, t('refusal.youth_hours')), make18);
    else if (caution) {
      youth.replaceChildren(el('p', {}, t('post_job.youth.caution')),
        el('ul', { class: 'youth-notes' }, ...notes.map((k) => el('li', {}, t(k)))));
    } else youth.replaceChildren();
  }
  make18.addEventListener('click', async () => {
    const closes = !admin && !!job && summary.waiting.length > 0 && Number(j.min_age || 15) < 18;
    if (closes) {
      const ok = await openDialog({ title: t('post_job.youth.make18'), body: t('post_job.youth.make18Warning'),
                                    confirmLabel: t('post_job.youth.make18') });
      if (!ok) return;
    }
    f.min_age.input.value = '18';
    f.min_age.input.dispatchEvent(new Event('change', { bubbles: true }));
    f.min_age.input.focus();
  });
  f.min_age.input.addEventListener('change', drawYouth);
  f.duration.input.addEventListener('input', drawYouth);
  f.title.input.addEventListener('input', drawYouth);
  f.description.input.addEventListener('input', drawYouth);
  f.skills.input.addEventListener('input', drawYouth);

  // "Schedule details" follows the schedule while it is still the generated text.
  let generatedFrom = stored;
  function scheduleChanged() {
    const next = schedule();
    const r = durationFor(f.duration.input.value, generatedFrom, next, getLang());
    if (!r.own && r.text !== f.duration.input.value) f.duration.input.value = r.text;
    // Only a schedule with text of its own becomes the reference: One day before its
    // date keeps the earlier text, which is replaced once the date is there.
    if (!r.own && scheduleText(next, getLang()).trim()) generatedFrom = next;
    ownNote.hidden = !r.own;
    if (endedNote) endedNote.hidden = !hasEnded(next, today);
    drawKind();
    drawYouth();
    if (tried) check();
  }
  for (const x of [f.start_date, f.end_date, f.start_time, f.end_time]) {
    x.input.addEventListener('change', scheduleChanged);
    x.input.addEventListener('input', scheduleChanged);
  }
  drawKind();
  drawYouth();

  // An admin's own: Open or Closed, and the reason the employer is told. A job read
  // from public_jobs (open jobs only) has no status of its own there: it is open.
  const storedStatus = j.status || 'open';
  let status = storedStatus === 'closed' ? 'closed' : 'open';
  const statusRadio = (value) => {
    const rid = fid(`status-${value}`);
    const input = el('input', { attrs: { type: 'radio', name: fid('status'), id: rid, value } });
    input.checked = status === value;
    input.addEventListener('change', () => { if (input.checked) status = value; });
    return el('label', { class: 'choice', attrs: { for: rid } }, input, el('span', {}, t(`mod.job.status.${value}`)));
  };
  const statusSet = admin ? el('fieldset', { class: 'choice-group mod-job-status' },
    el('legend', { class: 'field-label' }, t('mod.job.status')),
    el('div', { class: 'choice-row' }, statusRadio('open'), statusRadio('closed'))) : null;
  const reason = admin ? field({ id: fid('reason'), label: t('mod.job.reason'), hint: t('mod.job.reasonHint'),
                                 maxLength: 200, autocomplete: 'off' }) : null;

  const error = formError();
  let tried = false;
  // A publish (or an edit of a job that isn't a draft) meets the listing rules;
  // saving a draft doesn't.
  let publishing = false;

  function values() {
    const when = schedule();
    return {
      ...when,
      title: f.title.input.value.trim(),
      description: f.description.input.value.trim(),
      category: f.category.input.value,
      location: f.location.input.value,
      payment_type: payType,
      payment: f.payment.input.value,
      duration_kind: derivedDurationKind(when, f.duration_kind.input.value),
      duration: f.duration.input.value.trim(),
      experience_level: f.experience_level.input.value,
      remote: remoteBox.checked,
      skills: skillList(f.skills.input.value).join(', '),
      min_age: Number(f.min_age.input.value),
    };
  }

  /** Marks every field that needs fixing; true when there is nothing to fix. */
  function check() {
    const listing = !admin && (publishing || (!!job && j.status !== 'draft'));
    const errs = v.jobFields(values(), today, { isNew: !job, stored: job ? j : null, listing });
    for (const k of order) f[k].setError(errs[k] ? t(errs[k].key, errs[k].params) : null);
    return !order.some((k) => errs[k]);
  }

  const buttons = [];
  // The main button is the form's submit button, so Enter in a one-line field
  // presses it (the browser's own implicit submission): the same click, the same
  // checks, and nothing while a save is under way. Enter in the description is a
  // new line.
  const button = (label, primary, onClick) => {
    const b = el('button', { class: `btn ${primary ? 'btn-primary' : ''}`.trim(),
                             attrs: { type: primary ? 'submit' : 'button' } }, label);
    b.addEventListener('click', () => onClick(b, label));
    buttons.push(b);
    return b;
  };
  function busy(b, on, label) {
    for (const x of buttons) x.disabled = on;
    if (on) { b.setAttribute('aria-busy', 'true'); b.textContent = t('form.wait'); } else { b.removeAttribute('aria-busy'); b.textContent = label; }
  }

  async function submit(b, label, { publish = false } = {}) {
    tried = true;
    publishing = publish;
    error.clear();
    if (!check()) {
      focusFirstError(order.map((k) => f[k]));
      return;
    }
    if (clash) {
      youth.focus();
      return;
    }
    const fields = { ...values(), payment: v.wholeCrowns(f.payment.input.value) };
    busy(b, true, label);
    try {
      if (admin) {
        const patch = jobPatch(j, fields);
        if (status !== storedStatus) patch.status = status;
        const back = href('job', { id: j.id });
        if (!Object.keys(patch).length) {
          toast(t('mod.job.nothing'), 'info');
          navigate(back);
          return;
        }
        const saved = await adminUpdateJob(j.id, patch, reason.input.value);
        if (signal && signal.aborted) return;
        // The server saves (and tells the employer) only what really changed.
        const changed = !saved || saved.updated_at !== j.updated_at;
        toast(t(changed ? 'mod.job.saved' : 'mod.job.nothing'), changed ? 'success' : 'info');
        navigate(saved && saved.status !== 'open' ? '#/jobs' : back);
        return;
      }
      if (!job) {
        const saved = await createJob(fields, { publish });
        if (signal && signal.aborted) return;
        const held = saved && saved.review_state === 'pending';
        toast(t(publish ? (held ? reviewKey('post_job.publishedForReview', saved) : 'post_job.published')
          : 'post_job.draftSaved'), 'success');
        navigate(afterSave(saved && saved.id));
        return;
      }
      const patch = jobPatch(j, fields);
      if (publish) patch.status = 'open';
      const raised = 'min_age' in patch && patch.min_age > Number(j.min_age || 15);
      const updated = Object.keys(patch).length ? await updateJob(j.id, patch) : null;
      // A declined first listing, changed, goes back to the moderators.
      const held = updated && updated.review_state === 'pending' && updated.status === 'open';
      let closed = 0;
      if (raised) {
        closed = await closedSince(summary.waiting).catch((err) => { console.warn('could not count the closed applications', err); return 0; });
      }
      if (signal && signal.aborted) return;
      toast(held ? t(publish ? reviewKey('post_job.publishedForReview', updated) : 'post_job.savedForReview')
        : publish ? t('post_job.published') : closed ? t('post_job.closedByAge', { count: closed }) : t('post_job.saved'),
      'success');
      navigate(afterSave(j.id));
    } catch (err) {
      busy(b, false, label);
      if (signal && signal.aborted) return;
      const m = errorMessage(err, 'job');
      if (m.key === 'refusal.job_ended') {
        // The dates are what to change: say so at the date and go there.
        f.start_date.setError(t(endedKey));
        f.start_date.input.focus();
        return;
      }
      const at = REFUSAL_FIELDS[m.key];
      if (at && f[at]) {
        f[at].setError(t(m.key, m.params));
        f[at].input.focus();
        return;
      }
      const key = m.key === 'error.job' && job ? 'post_job.err.save'
        : admin && ADMIN_KEYS[m.key] ? ADMIN_KEYS[m.key] : m.key;
      error.show(t(key, m.params));
    }
  }

  const draft = !job || j.status === 'draft';
  const actions = admin
    ? el('div', { class: 'form-actions' },
      button(t('post_job.saveChanges'), true, (b, l) => submit(b, l)),
      el('a', { class: 'btn', attrs: { href: href('job', { id: j.id }) } }, t('form.cancel')))
    : el('div', { class: 'form-actions' },
      !job ? button(t('post_job.publish'), true, (b, l) => submit(b, l, { publish: true })) : null,
      !job ? button(t('post_job.saveAsDraft'), false, (b, l) => submit(b, l)) : null,
      job && draft ? button(t('post_job.publish'), true, (b, l) => submit(b, l, { publish: true })) : null,
      job && !draft ? button(t('post_job.saveChanges'), true, (b, l) => submit(b, l)) : null,
      job && draft ? button(t('post_job.saveDraft'), false, (b, l) => submit(b, l)) : null,
      job ? el('a', { class: 'btn', attrs: { href: afterSave(j.id) } }, t('form.cancel')) : null);

  const form = el('form', { class: 'card post-job-form', attrs: { novalidate: true } },
    group(fid('g1'), t('post_job.group.job'), f.title.root, f.description.root, tips,
      el('div', { class: 'form-pair' }, f.category.root, f.location.root), f.skills.root),
    group(fid('g2'), t('post_job.group.pay'),
      el('div', { class: 'form-pair' }, payTypes, f.payment.root), payNote,
      whenBlock,
      el('div', { class: 'form-pair' }, f.duration_kind.root, el('div', { class: 'field-stack' }, f.duration.root, ownNote))),
    group(fid('g3'), t('post_job.group.who'),
      el('div', { class: 'form-pair' }, f.experience_level.root, f.min_age.root), ageNote, remote),
    youth,
    reviewNote,
    changeNote,
    admin ? group(fid('g4'), t('mod.job.group'), statusSet, reason.root) : null,
    error.node,
    actions);
  form.addEventListener('submit', (e) => e.preventDefault());
  // Once a save was tried, the marks follow what is typed.
  const recheck = () => { if (tried) check(); };
  form.addEventListener('input', recheck);
  form.addEventListener('change', recheck);

  if (admin) {
    const page = el('section', { class: 'wrap screen post-job mod-job' },
      el('h1', { attrs: { tabindex: '-1' } }, t('mod.job.title')),
      el('p', { class: 'lede' }, t('mod.job.lede', { name: j.employer_name || t('notif.formerMember') })),
      el('div', { class: 'post-job-layout' }, form));
    page.dataset.screenTitle = t('mod.job.title');
    return page;
  }
  // A job waiting for a moderator, or declined, isn't in Find work whatever its status.
  const intro = !job ? 'new' : j.status === 'draft' ? 'draft' : j.review_state === 'pending' ? 'held'
    : j.review_state === 'declined' ? 'declined' : j.status === 'closed' ? 'closed'
    : rechecked ? (Number(j.min_age) < 18 ? 'openRecheckedYouth' : 'openRechecked') : 'open';
  const page = el('section', { class: 'wrap screen post-job' },
    el('h1', { attrs: { tabindex: '-1' } }, t(job ? 'post_job.editTitle' : 'post_job.title')),
    el('p', { class: 'lede' }, t(`post_job.intro.${intro}`)),
    // An employer without a year of birth publishes nothing until it is confirmed.
    adultConfirm(),
    el('div', { class: 'post-job-layout' }, form, guide()));
  if (job) page.dataset.screenTitle = t('post_job.editTitle');
  return page;
}
