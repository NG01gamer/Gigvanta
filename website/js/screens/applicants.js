// A job's applicants (#/my-jobs/<id>, employers, ui-reference §5.9 and §5.13): who
// applied, in "Waiting on you", "Accepted or under way" and "Finished", and the
// next step for each: Accept or Reject, Start job (from the job's first day),
// Confirm completion (hourly jobs ask for the hours and show the payment as they
// are typed) or Cancel work, then Review once the worker confirmed the job
// happened.
// Pending applicants can be put on a shortlist; once someone is on it, "Waiting
// on you" has All and Shortlisted.
//
// Each step moves one status at a time and only from the status shown here, so
// a step pressed on a list that is out of date changes nothing: the list is read
// again and says so.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href } from '../core/router.js';
import { payParts, payText, placeText, relativeTime, dateTimeText, longDate } from '../core/format.js';
import { startsLater } from '../core/schedule.js';
import { errorMessage } from '../core/refusals.js';
import { hours as hoursError } from '../core/validate.js';
import { myJob } from '../api/jobs.js';
import { applicantsFor, setStatus, setShortlisted, canReviewWorker } from '../api/applications.js';
import { myReviewKeys } from '../api/reviews.js';
import { statusBadge } from '../ui/badges.js';
import { avatar } from '../ui/avatar.js';
import { payFigure } from '../ui/jobCard.js';
import { pagedList } from '../ui/profileParts.js';
import { openDialog } from '../ui/dialog.js';
import { openReviewDialog } from '../ui/reviewDialog.js';
import { openCancelWorkDialog, cancelNote } from '../ui/cancelDialog.js';
import { messageButton } from '../ui/messageButton.js';
import { field } from '../ui/field.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';

const GROUPS = [
  ['waiting', ['pending']],
  ['hired', ['accepted', 'in_progress']],
  ['finished', ['completed', 'cancelled', 'rejected', 'withdrawn']],
];
let seq = 0;

/** "1 500 Kč": an amount in crowns, without "per hour" or "fixed". */
const crowns = (amount) => `${payParts(amount, 'fixed').number} Kč`;

/** rate × hours, to the haléř. */
const payment = (rate, h) => Math.round(Number(rate) * h * 100) / 100;

const parseHours = (s) => Number(String(s).trim().replace(',', '.'));

/** The applicants a tab of "Waiting on you" shows: all of them, or the shortlisted ones. */
export function waitingRows(rows, tab) {
  return tab === 'shortlisted' ? rows.filter((a) => a.shortlisted_at) : rows;
}

/** All | Shortlisted, above the pending applicants. onPick('all' | 'shortlisted'). */
export function shortlistTabs(tab, onPick) {
  const pill = (value, key) => {
    const b = el('button', { class: 'pill', attrs: { type: 'button', 'aria-pressed': String(tab === value), 'data-tab': value } }, t(key));
    b.addEventListener('click', () => onPick(value));
    return b;
  };
  return el('div', { class: 'pills shortlist-tabs' },
    pill('all', 'applicants.tab.all'), pill('shortlisted', 'applicants.tab.shortlisted'));
}

/**
 * A pending applicant's place on the shortlist: "Shortlisted" while they are on
 * it, and the button that adds or removes them (described by their name, nameId).
 * onToggle(on, button).
 */
export function shortlistToggle(a, { nameId, onToggle }) {
  const on = !!a.shortlisted_at;
  const b = el('button', { class: 'btn btn-sm shortlist-button', attrs: { type: 'button', 'aria-describedby': nameId } },
    t(on ? 'applicants.unshortlist' : 'applicants.shortlist'));
  b.addEventListener('click', () => onToggle(!on, b));
  return el('div', { class: 'shortlist-toggle' },
    on ? el('span', { class: 'badge badge-shortlisted' }, t('applicants.shortlisted')) : null,
    b);
}

function backLink() {
  return el('p', { class: 'back-row' },
    el('a', { class: 'back-link', attrs: { href: href('myJobs') } }, `← ${t('my_jobs.title')}`));
}

export async function render({ params, signal }) {
  let job;
  let apps;
  let reviewed = new Set();
  try {
    job = await myJob(params.id, { signal });
    if (job) {
      [apps, reviewed] = await Promise.all([
        applicantsFor(job.id, { signal }),
        myReviewKeys({ signal }).catch((err) => { if (err && err.name === 'AbortError') throw err; return new Set(); }),
      ]);
    }
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
              action: { label: t('form.retry'), href: href('myJobs', { id: params.id }), retry: true } }));
  }
  if (!job) {
    return el('section', { class: 'wrap screen' },
      empty({ title: t('applicants.notMine'), body: t('applicants.notMineBody'), level: 1,
              action: { label: t('applicants.backToMyJobs'), href: href('myJobs') } }));
  }

  const n = ++seq;
  let tab = 'all';
  const content = el('div', { class: 'applicants-content' });
  const nameOf = (a) => a.worker.display_name || t('notif.formerMember');

  // --- the steps ------------------------------------------------------------------

  /** Takes one step. -> {ok} | {changed} | {message} */
  async function step(a, to, opts = {}) {
    try {
      const saved = await setStatus(a.id, to, { from: a.status, ...opts });
      Object.assign(a, saved);
      return { ok: true };
    } catch (err) {
      if (signal && signal.aborted) return { aborted: true };
      if (err && err.code === 'step') return { message: t(err.key, { name: nameOf(a) }) };
      if (err && err.code === 'changed') return { changed: true };
      const m = errorMessage(err, 'application');
      return { message: t(m.key === 'error.application' || m.key === 'apply.already' ? 'applicants.err.change' : m.key, m.params) };
    }
  }

  /** The application moved on elsewhere: read the list again and show where it is now. */
  async function changedMeanwhile(a) {
    try {
      const fresh = await applicantsFor(job.id, { signal });
      apps = fresh;
    } catch (err) {
      if (signal && signal.aborted) return;
      console.warn('could not reload the applicants', err);
    }
    toast(t('applicants.changed'), 'info');
    redrawAt(a.id);
  }

  /** Accept and Start job: no dialog, the outcome shows at once. */
  async function quickStep(a, to, button) {
    if (button.getAttribute('aria-disabled') === 'true') return;
    button.setAttribute('aria-disabled', 'true');
    const r = await step(a, to);
    button.removeAttribute('aria-disabled');
    if (r.aborted) return;
    if (r.changed) { await changedMeanwhile(a); return; }
    if (r.message) {
      const row = rowNode(a.id);
      const alert = row && row.querySelector('.applicant-error');
      if (alert) { alert.textContent = r.message; alert.hidden = false; }
      button.focus();
      return;
    }
    toast(t(to === 'accepted' ? 'applicants.accepted' : 'applicants.started', { name: nameOf(a) }), 'success');
    // After Accept the next step is Start job, which has no dialog: focus on it
    // would let a second Enter start the job, so focus goes to the name instead.
    redrawAt(a.id, { toName: to === 'accepted' });
  }

  /** Reject and Confirm completion: a dialog first; a refusal stays in it. */
  async function dialogStep(a, to, { title, body, confirmLabel, danger = false, hoursInput = null }) {
    let outcome = null;
    const ok = await openDialog({
      title, body, confirmLabel, danger,
      onConfirm: async () => {
        let opts = {};
        if (hoursInput) {
          const bad = hoursError(hoursInput.value);
          if (bad) {
            hoursInput.setAttribute('aria-invalid', 'true');
            hoursInput.focus();
            return t(bad.key, bad.params);
          }
          hoursInput.removeAttribute('aria-invalid');
          opts = { hours: parseHours(hoursInput.value) };
        }
        const r = await step(a, to, opts);
        outcome = r;
        return r.message || null;
      },
    });
    if (!outcome || outcome.aborted) return;
    if (outcome.changed) { await changedMeanwhile(a); return; }
    if (!ok) return;
    toast(to === 'rejected' ? t('applicants.declined', { name: nameOf(a) }) : t('applicants.completed'), 'success');
    redrawAt(a.id);
  }

  function askReject(a) {
    const name = nameOf(a);
    return dialogStep(a, 'rejected', {
      title: t('applicants.rejectTitle', { name }),
      body: t(a.status === 'accepted' ? 'applicants.rejectBodyAccepted' : 'applicants.rejectBodyPending',
              { name, job: job.title }),
      confirmLabel: t('applicants.decline'),
      danger: true,
    });
  }

  function askComplete(a) {
    const name = nameOf(a);
    if (job.payment_type !== 'hourly') {
      return dialogStep(a, 'completed', {
        title: t('applicants.completeTitle'),
        body: t('applicants.completeFixed', { price: crowns(job.payment), job: job.title }),
        confirmLabel: t('applicants.complete'),
      });
    }
    const hoursField = field({ id: `ap-${n}-hours-${a.id}`, label: t('applicants.hours'),
                               placeholder: t('applicants.hoursPlaceholder'), inputmode: 'decimal' });
    hoursField.input.setAttribute('autocomplete', 'off');
    const total = el('p', { class: 'payment-total', attrs: { 'aria-live': 'polite' } });
    const update = () => {
      const v = hoursField.input.value;
      total.textContent = v.trim() && !hoursError(v) ? t('applicants.paymentTotal', { amount: crowns(payment(job.payment, parseHours(v))) }) : '';
    };
    hoursField.input.addEventListener('input', update);
    const body = el('div', { class: 'stack' },
      el('p', {}, t('applicants.completeHourly', { name, job: job.title, rate: payText(job.payment, 'hourly') })),
      hoursField.root,
      total);
    return dialogStep(a, 'completed', {
      title: t('applicants.completeTitle'), body, confirmLabel: t('applicants.complete'), hoursInput: hoursField.input,
    });
  }

  /** Puts a pending applicant on the shortlist or takes them off it. */
  async function toggleShortlist(a, on, b) {
    if (b.getAttribute('aria-disabled') === 'true') return;
    b.setAttribute('aria-disabled', 'true');
    try {
      Object.assign(a, await setShortlisted(a.id, on));
    } catch (err) {
      b.removeAttribute('aria-disabled');
      if (signal && signal.aborted) return;
      // Refused without a reason: the application isn't pending any more.
      if (err && err.status === 403 && !err.hint) { await changedMeanwhile(a); return; }
      const m = errorMessage(err, 'application');
      const row = rowNode(a.id);
      const alert = row && row.querySelector('.applicant-error');
      if (alert) {
        alert.textContent = t(m.key === 'error.application' || m.key === 'apply.already' ? 'applicants.err.change' : m.key, m.params);
        alert.hidden = false;
      }
      b.focus();
      return;
    }
    if (tab === 'shortlisted' && !apps.some((x) => x.status === 'pending' && x.shortlisted_at)) tab = 'all';
    draw();
    const r = rowNode(a.id);
    const target = (r && r.querySelector('.shortlist-button')) || content.querySelector('.shortlist-tabs [aria-pressed="true"]');
    if (target) target.focus();
  }

  function pickTab(value) {
    tab = value;
    draw();
    const pressed = content.querySelector('.shortlist-tabs [aria-pressed="true"]');
    if (pressed) pressed.focus();
  }

  /** Cancel work under way: the dialog takes an optional reason; the worker is told. */
  async function askCancel(a, button) {
    const { app, changed } = await openCancelWorkDialog({ appId: a.id, side: 'employer', job: job.title, name: nameOf(a) });
    if (changed) { await changedMeanwhile(a); return; }
    if (!app) { if (button.isConnected) button.focus(); return; }
    Object.assign(a, app);
    toast(t('cancel.done'), 'success');
    redrawAt(a.id, { toName: true });
  }

  async function review(a) {
    const ok = await openReviewDialog({ jobId: job.id, targetId: a.worker_id, name: a.worker.display_name });
    if (!ok) return;
    reviewed.add(`${job.id}:${a.worker_id}`);
    toast(t('review.posted'), 'success');
    redrawAt(a.id);
  }

  // --- drawing -----------------------------------------------------------------

  function button(label, aria, onClick, cls = 'btn btn-sm') {
    const b = el('button', { class: cls, attrs: { type: 'button', 'aria-label': aria } }, label);
    b.addEventListener('click', () => onClick(b));
    return b;
  }

  function actions(a) {
    const name = nameOf(a);
    const out = [];
    const message = () => {
      const b = messageButton({ otherId: a.worker_id, jobId: job.id, label: t('applicants.message'), className: 'btn btn-sm' });
      b.setAttribute('aria-label', t('applicants.messageLabel', { name }));
      return b;
    };
    if (a.status === 'pending') {
      out.push(button(t('applicants.accept'), t('applicants.acceptLabel', { name }), (b) => quickStep(a, 'accepted', b),
                      'btn btn-sm btn-primary'));
      out.push(button(t('applicants.reject'), t('applicants.rejectLabel', { name }), () => askReject(a), 'btn btn-sm btn-danger-quiet'));
    } else if (a.status === 'accepted') {
      // The work starts on the job's first day: until then, no Start job.
      if (!startsLater(job)) {
        out.push(button(t('applicants.start'), t('applicants.startLabel', { name }), (b) => quickStep(a, 'in_progress', b),
                        'btn btn-sm btn-primary'));
      }
      out.push(button(t('applicants.reject'), t('applicants.rejectLabel', { name }), () => askReject(a), 'btn btn-sm btn-danger-quiet'));
      out.push(message());
    } else if (a.status === 'in_progress') {
      out.push(button(t('applicants.complete'), t('applicants.completeLabel', { name }), () => askComplete(a),
                      'btn btn-sm btn-primary'));
      out.push(button(t('cancel.action'), t('cancel.actionLabel', { name }), (b) => askCancel(a, b), 'btn btn-sm btn-danger-quiet'));
      out.push(message());
    } else if (a.status === 'completed') {
      if (reviewed.has(`${job.id}:${a.worker_id}`)) {
        out.push(el('span', { class: 'reviewed success' }, '✓ ', t('applications.reviewed')));
      } else if (canReviewWorker(a)) {
        out.push(button(t('applicants.review'), t('applicants.reviewLabel', { name }), () => review(a), 'btn btn-sm btn-primary'));
      } else {
        out.push(el('span', { class: 'muted small' }, t('applicants.reviewWaits', { name })));
      }
    }
    return out.length ? el('div', { class: 'job-row-actions' }, ...out) : null;
  }

  function row(a) {
    const name = nameOf(a);
    const nameId = `ap-${n}-${a.id}`;
    const cover = String(a.cover_message || '').trim();
    const changed = a.updated_at || a.created_at;
    return el('article', { class: 'applicant card', attrs: { 'aria-labelledby': nameId, 'data-app': a.id } },
      el('div', { class: 'applicant-head' },
        avatar(name, a.worker.avatar_color, 40),
        el('div', { class: 'applicant-who' },
          el('h3', { attrs: { id: nameId } },
            el('a', { class: 'applicant-name', attrs: { href: href('profile', { id: a.worker_id }) } }, name)),
          el('p', { class: 'muted small' }, t('applicants.updated', { ago: relativeTime(changed) }), ' ',
            el('time', { class: 'visually-hidden', attrs: { datetime: changed } }, `(${dateTimeText(changed)})`))),
        statusBadge(a.status)),
      a.status === 'pending' ? shortlistToggle(a, { nameId, onToggle: (on, b) => toggleShortlist(a, on, b) }) : null,
      cover ? el('p', { class: 'applicant-cover' }, cover) : null,
      a.status === 'accepted' && startsLater(job)
        ? el('p', { class: 'muted small' }, t('applicants.startsOn', { date: longDate(job.start_date) })) : null,
      cancelNote(a, 'employer'),
      actions(a),
      el('p', { class: 'field-error applicant-error', attrs: { role: 'alert' }, hidden: true }));
  }

  function group([key, statuses]) {
    const rows = apps.filter((a) => statuses.includes(a.status));
    if (!rows.length) return null;
    const id = `ap-${n}-g-${key}`;
    // The tabs show once someone is on the shortlist, so Shortlisted is never empty.
    const tabs = key === 'waiting' && rows.some((a) => a.shortlisted_at);
    if (key === 'waiting' && !tabs) tab = 'all';
    return el('section', { class: 'job-group', attrs: { 'aria-labelledby': id } },
      el('h2', { attrs: { id } }, t(`applicants.group.${key}`), ' ', el('span', { class: 'muted group-count' }, String(rows.length))),
      el('p', { class: 'muted' }, t(`applicants.group.${key}Body`)),
      tabs ? shortlistTabs(tab, pickTab) : null,
      pagedList(key === 'waiting' ? waitingRows(rows, tab) : rows, row, { className: 'job-rows' }));
  }

  function draw() {
    if (!apps.length) {
      mount(content, empty({ title: t('my_jobs.noApplicants'),
                             body: t(job.status === 'draft' ? 'my_jobs.publishToReceive' : 'applicants.emptyBody') }));
      return;
    }
    mount(content, GROUPS.map(group));
  }

  const rowNode = (id) => content.querySelector(`[data-app="${id}"]`);

  /** Draws again and puts focus on the row's next step (or with toName, on the person's name). */
  function redrawAt(id, { toName = false } = {}) {
    draw();
    const r = rowNode(id);
    const target = r && ((!toName && r.querySelector('.job-row-actions .btn-primary')) || r.querySelector('h3 a'));
    if (target) target.focus();
  }

  draw();
  const meta = placeText(job);
  const page = el('section', { class: 'wrap screen applicants-screen' },
    backLink(),
    el('div', { class: 'my-jobs-head' },
      el('div', { class: 'applicants-title' },
        el('p', { class: 'eyebrow muted' }, t('applicants.title')),
        el('h1', { attrs: { tabindex: '-1' } }, job.title),
        el('p', { class: 'job-row-apps' }, statusBadge(job.status), meta ? el('span', { class: 'muted' }, meta) : null,
          job.hidden ? el('span', { class: 'badge badge-warning' }, t('my_jobs.hidden')) : null),
        payFigure(job)),
      el('div', { class: 'job-row-actions' },
        el('a', { class: 'btn btn-sm', attrs: { href: href('job', { id: job.id }) } }, t('applicants.viewJob')),
        el('a', { class: 'btn btn-sm', attrs: { href: href('postJob', { id: job.id }), 'aria-label': t('my_jobs.editLabel', { title: job.title }) } },
          t('my_jobs.edit')))),
    job.hidden ? el('p', { class: 'notice-warning', attrs: { role: 'note' } }, t('refusal.job_hidden')) : null,
    content);
  page.dataset.screenTitle = job.title;
  return page;
}
