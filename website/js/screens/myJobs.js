// My jobs (#/my-jobs, employers, ui-reference §5.13): a summary, then the jobs in
// "Open", "Drafts" and "Closed", each with its applicants and the actions Publish,
// Edit, Close, Reopen and Delete. One job's applicants (#/my-jobs/<id>) are in
// applicants.js.
//
// Delete: the server deletes only a job with no work under way or finished and no
// reviews; for any other job it answers 200 with nothing deleted, which is told
// here as "work under way". A job hidden after reports (job_hidden_locked) and a
// suspended account are refused with their own reason. Each of these refusals
// offers "Close job instead" in the dialog, which closes the job and redraws.
// All conversations about a deleted job are kept.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href } from '../core/router.js';
import { categoryLabel, placeText, relativeTime, dateTimeText } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import { myJobs, setJobStatus, deleteJob } from '../api/jobs.js';
import { myStatus } from '../api/verification.js';
import { verificationOpen } from '../config.js';
import { payFigure } from '../ui/jobCard.js';
import { pagedList } from '../ui/profileParts.js';
import { openDialog } from '../ui/dialog.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';
import { render as renderApplicants } from './applicants.js';
import { adultConfirm } from '../ui/adultConfirm.js';
import { reviewKey, reviewReasonText } from '../core/scheduleText.js';

const GROUPS = ['open', 'draft', 'closed'];
let seq = 0;

const count = (job, ...statuses) => statuses.reduce((n, s) => n + (job.applicantCounts[s] || 0), 0);
const total = (job) => Object.values(job.applicantCounts).reduce((a, b) => a + b, 0);
// Work under way or finished keeps the job (and its reviews): it can only be closed.
const hasWork = (job) => count(job, 'in_progress', 'completed') > 0;
// A closed job's waiting applicants aren't new: it no longer takes applications.
const newCount = (job) => (job.status === 'closed' ? 0 : count(job, 'pending'));

const isAbortErr = (err) => err && err.name === 'AbortError';

/** "Verification: Waiting for a moderator · See verification" under the intro;
 *  "Verification: Opens soon" while requests can't be sent yet, after the
 *  status if there is one (a rejection's reason, a rename). */
function verifyLine(s) {
  const ask = ['unverified', 'rejected', 'expired'].includes(s.state);
  if ((ask || s.state === 'renamed') && !verificationOpen()) {
    return el('p', { class: 'verify-line' },
      el('span', { class: 'verify-label' }, t('verify.myJobsLabel')),
      s.state !== 'unverified' ? el('span', {}, t(s.key, s.params)) : null,
      el('span', { class: 'verify-closed' }, t('verify.closedShort')));
  }
  return el('p', { class: 'verify-line' },
    el('span', { class: 'verify-label' }, t('verify.myJobsLabel')),
    el('span', { class: s.state === 'verified' ? 'badge badge-verified' : '' }, t(s.key, s.params)),
    el('a', { attrs: { href: href('verification') } }, t(ask ? 'verify.open' : 'verify.view')));
}

export async function render(ctx) {
  if (ctx.params && ctx.params.id) return renderApplicants(ctx);
  const { signal } = ctx;
  let jobs;
  // The verification status line is extra: without it the screen still works.
  const verification = myStatus({ signal, open: verificationOpen() }).catch((err) => {
    if (!isAbortErr(err)) console.warn('could not load the verification status', err);
    return null;
  });
  try {
    jobs = await myJobs({ signal });
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
              action: { label: t('form.retry'), href: href('myJobs'), retry: true } }));
  }

  const verified = await verification;
  const n = ++seq;
  const h1 = el('h1', { attrs: { tabindex: '-1' } }, t('my_jobs.title'));
  const content = el('div', { class: 'my-jobs-content' });

  function summary() {
    const item = (value, key) => el('li', {}, el('strong', {}, String(value)), ' ', el('span', {}, t(key, { count: value })));
    const by = (s) => jobs.filter((j) => j.status === s).length;
    return el('ul', { class: 'stat-row', attrs: { 'aria-label': t('my_jobs.summary') } },
      item(by('open'), 'my_jobs.stat.open'),
      item(by('draft'), 'my_jobs.stat.draft'),
      item(jobs.reduce((a, j) => a + newCount(j), 0), 'my_jobs.stat.waiting'),
      item(jobs.reduce((a, j) => a + count(j, 'accepted', 'in_progress'), 0), 'my_jobs.stat.underway'));
  }

  function actionButton(label, aria, onClick, cls = 'btn btn-sm') {
    return el('button', { class: cls, attrs: { type: 'button', 'aria-label': aria }, on: { click: onClick } }, label);
  }

  // A first listing waiting for a moderator, or declined with their reason
  // (supabase/migrations/20261229000100_listing_review.sql).
  function reviewNote(job) {
    if (job.review_state === 'pending' && job.status !== 'draft') {
      return el('p', { class: 'muted small' }, t(reviewKey('my_jobs.review.pendingBody', job)));
    }
    if (job.review_state !== 'declined') return null;
    return el('div', { class: 'note note-warning' },
      el('p', {}, t('my_jobs.review.declinedBody')),
      job.review_reason ? el('p', { class: 'prewrap wrap-anywhere' }, t('my_jobs.review.reason', { reason: reviewReasonText(job.review_reason, t) })) : null);
  }

  function row(job) {
    const titleId = `mj-${n}-${job.id}`;
    const ago = relativeTime(job.created_at);
    const applicants = total(job);
    const fresh = newCount(job);
    const meta = [categoryLabel(job.category), placeText(job)].filter(Boolean).join(' · ');
    const actions = el('div', { class: 'job-row-actions' },
      job.status === 'draft'
        ? actionButton(t('my_jobs.publish'), t('my_jobs.publishLabel', { title: job.title }), () => changeStatus(job, 'open'),
          'btn btn-sm btn-primary') : null,
      el('a', { class: 'btn btn-sm', attrs: { href: href('postJob', { id: job.id }), 'aria-label': t('my_jobs.editLabel', { title: job.title }) } },
        t('my_jobs.edit')),
      job.status === 'open'
        ? actionButton(t('my_jobs.close'), t('my_jobs.closeLabel', { title: job.title }), () => changeStatus(job, 'closed')) : null,
      job.status === 'closed'
        ? actionButton(t('my_jobs.reopen'), t('my_jobs.reopenLabel', { title: job.title }), () => changeStatus(job, 'open')) : null,
      hasWork(job) ? null
        : actionButton(t('my_jobs.delete'), t('my_jobs.deleteLabel', { title: job.title }), () => askDelete(job),
          'btn btn-sm btn-danger-quiet'));
    return el('article', { class: 'job-row card', attrs: { 'aria-labelledby': titleId, 'data-job': job.id } },
      el('div', { class: 'job-row-head' },
        el('div', { class: 'job-row-titles' },
          el('h3', { attrs: { id: titleId } },
            el('a', { class: 'job-row-link', attrs: { href: href('job', { id: job.id }) } }, job.title)),
          el('p', { class: 'muted small' }, meta, meta ? ' · ' : '',
            t(job.status === 'draft' ? 'my_jobs.draftCreated' : 'my_jobs.posted', { ago }), ' ',
            el('time', { class: 'visually-hidden', attrs: { datetime: job.created_at } }, `(${dateTimeText(job.created_at)})`))),
        payFigure(job)),
      el('p', { class: 'job-row-apps' },
        applicants
          ? el('a', { class: 'applicants-link', attrs: { href: href('myJobs', { id: job.id }) } },
            t('my_jobs.applicants', { count: applicants }))
          : el('span', { class: 'muted' }, t(job.status === 'draft' ? 'my_jobs.publishToReceive' : 'my_jobs.noApplicants')),
        fresh ? el('span', { class: 'badge badge-new' }, t('my_jobs.new', { count: fresh })) : null,
        job.hidden ? el('span', { class: 'badge badge-warning' }, t('my_jobs.hidden')) : null,
        job.review_state === 'pending' && job.status !== 'draft'
          ? el('span', { class: 'badge badge-warning' }, t('my_jobs.review.pending')) : null,
        job.review_state === 'declined' ? el('span', { class: 'badge badge-warning' }, t('my_jobs.review.declined')) : null),
      reviewNote(job),
      actions);
  }

  /**
   * The group's line under its heading. Open jobs are "visible to workers" only when one of
   * them is approved; held or declined ones are seen by nobody else yet.
   */
  function groupBody(status, rows) {
    if (status !== 'open' || rows.some((j) => (j.review_state ?? 'approved') === 'approved')) return `${status}Body`;
    return rows.every((j) => j.review_state === 'pending') ? 'openHeldBody' : 'openHiddenBody';
  }

  function group(status) {
    const rows = jobs.filter((j) => j.status === status);
    if (!rows.length) return null;
    const id = `mj-${n}-g-${status}`;
    return el('section', { class: 'job-group', attrs: { 'aria-labelledby': id } },
      el('h2', { attrs: { id } }, t(`my_jobs.group.${status}`), ' ', el('span', { class: 'muted group-count' }, String(rows.length))),
      el('p', { class: 'muted' }, t(`my_jobs.group.${groupBody(status, rows)}`)),
      pagedList(rows, row, { className: 'job-rows' }));
  }

  // With no jobs the empty state's own button is the one "Post a job".
  const postButton = el('a', { class: 'btn btn-primary', attrs: { href: href('postJob') } }, t('nav.postJob'));

  function draw() {
    postButton.hidden = !jobs.length;
    if (!jobs.length) {
      mount(content, empty({ title: t('my_jobs.empty'), body: t('my_jobs.emptyBody'),
                             action: { label: t('nav.postJob'), href: href('postJob') } }));
      return;
    }
    mount(content, [summary(), ...GROUPS.map(group)]);
  }

  /** Draws the list again and puts focus on `selector` in the job's row, else its title. */
  function redrawAt(job, selector) {
    draw();
    const r = content.querySelector(`[data-job="${job.id}"]`);
    const target = r && ((selector && r.querySelector(selector)) || r.querySelector('h3 a'));
    if (target) target.focus();
  }

  async function reload() {
    try { jobs = await myJobs({ signal }); } catch (err) { if (signal && signal.aborted) return; console.warn('could not reload my jobs', err); }
  }

  async function changeStatus(job, status) {
    try {
      const saved = await setJobStatus(job.id, status);
      const before = job.status;
      Object.assign(job, saved);
      toast(t(status === 'closed' ? 'my_jobs.closed'
        : before === 'draft' ? (saved.review_state === 'pending' ? reviewKey('post_job.publishedForReview', job) : 'post_job.published')
          : 'my_jobs.reopened'), 'success');
      // Focus follows the job into its new group: a closed one to its Reopen,
      // so a second press doesn't act on whatever moved into its place.
      redrawAt(job, status === 'closed' ? `[aria-label="${CSS.escape(t('my_jobs.reopenLabel', { title: job.title }))}"]` : null);
    } catch (err) {
      if (signal && signal.aborted) return;
      const m = errorMessage(err, 'job');
      const key = m.key === 'refusal.job_ended' && job.status === 'draft' ? 'refusal.job_ended_draft' : m.key;
      toast(t(key === 'error.job' ? 'my_jobs.err.change' : key, m.params), 'danger');
      // Its last day has passed: the dates are what to change, in Edit.
      if (m.key === 'refusal.job_ended') {
        const r = content.querySelector(`[data-job="${job.id}"]`);
        const edit = r && r.querySelector(`a[aria-label="${CSS.escape(t('my_jobs.editLabel', { title: job.title }))}"]`);
        if (edit) edit.focus();
      }
    }
  }

  async function askDelete(job) {
    const applicants = total(job);
    let refused = false;
    let closeWanted = false;
    // Shown once the server refuses the delete, when closing is what's left to do.
    const closeInstead = el('button', { class: 'btn', attrs: { type: 'button' }, hidden: true }, t('my_jobs.closeInstead'));
    closeInstead.addEventListener('click', () => {
      closeWanted = true;
      const dlg = closeInstead.closest('dialog');
      if (dlg) dlg.close();
    });
    const offerClose = () => { if (job.status !== 'closed') closeInstead.hidden = false; };
    const body = el('div', { class: 'stack' },
      el('p', {}, applicants ? t('my_jobs.deleteBody', { count: applicants }) : t('my_jobs.deleteBodyNone')),
      el('p', {}, closeInstead));
    const ok = await openDialog({
      title: t('my_jobs.deleteTitle', { title: job.title }),
      body,
      confirmLabel: t('my_jobs.deleteConfirm'),
      danger: true,
      onConfirm: async () => {
        try {
          if (await deleteJob(job.id) === 'deleted') return null;
          refused = true;
          offerClose();
          return t('my_jobs.workUnderWay');
        } catch (err) {
          const m = errorMessage(err, 'job');
          if (err && (err.hint === 'job_hidden_locked' || err.hint === 'suspended')) offerClose();
          return t(m.key === 'error.job' ? 'my_jobs.err.delete' : m.key, m.params);
        }
      },
    });
    if (ok) {
      jobs = jobs.filter((j) => j !== job);
      toast(t('my_jobs.deleted'), 'success');
      draw();
      h1.focus();
      return;
    }
    if (closeWanted) {
      await changeStatus(job, 'closed');
      // Read again what the list didn't know of, so the closed row offers no Delete.
      if (refused && job.status === 'closed') {
        await reload();
        redrawAt(job, `[aria-label="${CSS.escape(t('my_jobs.reopenLabel', { title: job.title }))}"]`);
      }
      return;
    }
    // The job has work now that the list didn't know of: read it again, so its row
    // no longer offers Delete.
    if (refused) {
      await reload();
      redrawAt(job);
    }
  }

  draw();
  return el('section', { class: 'wrap screen my-jobs' },
    el('div', { class: 'my-jobs-head' },
      el('div', {}, h1, el('p', { class: 'muted' }, t('my_jobs.intro')), verified ? verifyLine(verified.status) : null),
      postButton),
    adultConfirm(),
    content);
}
