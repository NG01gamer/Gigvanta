// My applications (#/applications?status=, workers, ui-reference §5.10): filter tabs with
// counts, "Active" and "Finished" groups, each row with its progress timeline,
// and the row's actions: Withdraw (pending), Message employer (accepted or in
// progress), Cancel work (in progress), Leave review / Reviewed (completed);
// cancelled work says who cancelled it and why. A completed job the worker
// hasn't confirmed asks "Did this job happen?": Yes confirms it, "Something went
// wrong" opens the report form about the employer.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, replaceQuietly, routeAvailable } from '../core/router.js';
import { relativeTime, dateTimeText } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import { hasEnded } from '../core/schedule.js';
import { myApplications, withdraw, confirmCompleted } from '../api/applications.js';
import { myReviewKeys } from '../api/reviews.js';
import { statusBadge } from '../ui/badges.js';
import { applicationTimeline } from '../ui/timeline.js';
import { openReviewDialog } from '../ui/reviewDialog.js';
import { openReportDialog } from '../ui/reportDialog.js';
import { openDialog } from '../ui/dialog.js';
import { openCancelWorkDialog, cancelNote } from '../ui/cancelDialog.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';
import { startChat } from '../ui/messageButton.js';

const STATUSES = ['pending', 'accepted', 'in_progress', 'completed', 'cancelled', 'rejected', 'withdrawn'];
const ACTIVE = new Set(['pending', 'accepted', 'in_progress']);

let seq = 0;

export async function render({ query, signal }) {
  let apps;
  let reviewed = new Set();
  try {
    [apps, reviewed] = await Promise.all([
      myApplications({ signal }),
      myReviewKeys({ signal }).catch((err) => { if (err && err.name === 'AbortError') throw err; return new Set(); }),
    ]);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    // The current address, so the chosen status is kept when the screen is drawn again.
    const status = STATUSES.includes(query && query.get('status')) ? query.get('status') : null;
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
              action: { label: t('form.retry'), href: href('applications', {}, status ? { status } : null),
                        retry: true } }));
  }

  const asked = query && query.get('status');
  let filter = STATUSES.includes(asked) ? asked : 'all';
  const n = ++seq;

  const tabs = el('div', { class: 'pills app-tabs', attrs: { role: 'group', 'aria-label': t('applications.filterLabel') } });
  const content = el('div', { class: 'app-content' });

  function setFilter(next, { focusTab = false } = {}) {
    filter = next;
    replaceQuietly(href('applications', {}, next === 'all' ? null : { status: next }), { signal });
    draw();
    if (focusTab) {
      const b = tabs.querySelector(`[data-status="${next}"]`);
      if (b) b.focus();
    }
  }

  function drawTabs() {
    const count = (s) => (s === 'all' ? apps.length : apps.filter((a) => a.status === s).length);
    mount(tabs, ['all', ...STATUSES].map((s) => el('button', {
      class: 'pill', attrs: { type: 'button', 'data-status': s, 'aria-pressed': String(filter === s) },
      on: { click: () => setFilter(s) },
    }, t('applications.tab', { label: s === 'all' ? t('applications.all') : t(`app_status.${s}`), count: count(s) }))));
  }

  function actions(a) {
    const job = a.job;
    const out = [];
    if (a.status === 'pending') {
      out.push(el('button', { class: 'btn btn-sm', attrs: { type: 'button' }, on: { click: () => askWithdraw(a) } },
        t('applications.withdraw')));
    }
    if ((a.status === 'accepted' || a.status === 'in_progress') && job && routeAvailable('messages')) {
      out.push(el('button', { class: 'btn btn-sm', attrs: { type: 'button' }, on: { click: () => messageEmployer(a) } },
        t('applications.message')));
    }
    if (a.status === 'in_progress') {
      out.push(el('button', { class: 'btn btn-sm btn-danger-quiet', attrs: { type: 'button' },
                              on: { click: (e) => askCancel(a, e.currentTarget) } }, t('cancel.action')));
    }
    if (a.status === 'completed' && job && job.employer_id) {
      if (reviewed.has(`${job.id}:${job.employer_id}`)) {
        out.push(el('span', { class: 'reviewed success' }, '✓ ', t('applications.reviewed')));
      } else {
        out.push(el('button', { class: 'btn btn-sm btn-primary', attrs: { type: 'button' }, on: { click: () => review(a) } },
          t('applications.leaveReview')));
      }
    }
    return out.length ? el('div', { class: 'app-actions' }, ...out) : null;
  }

  /** A pending application on a job that takes no more: its last day passed, or it was closed. */
  function pendingNote(a) {
    const job = a.job;
    if (a.status !== 'pending' || !job) return null;
    if (hasEnded(job)) return el('span', { class: 'badge badge-closed' }, t('applications.jobEnded'));
    return job.status === 'closed' ? el('span', { class: 'badge badge-closed' }, t('applications.jobClosed')) : null;
  }

  /** "Did this job happen?" for a completed job the worker hasn't confirmed yet. */
  function confirmPanel(a) {
    if (a.status !== 'completed' || a.worker_confirmed_at) return null;
    const job = a.job;
    const qid = `app-${n}-${a.id}-confirm`;
    return el('div', { class: 'app-confirm', attrs: { role: 'group', 'aria-labelledby': qid } },
      el('p', { class: 'app-confirm-question', attrs: { id: qid } }, t('applications.confirm.question')),
      el('div', { class: 'app-actions' },
        el('button', { class: 'btn btn-sm btn-primary', attrs: { type: 'button' },
                       on: { click: (e) => confirmJob(a, e.currentTarget) } }, t('applications.confirm.yes')),
        job && job.employer_id
          ? el('button', { class: 'btn btn-sm', attrs: { type: 'button' },
                           on: { click: (e) => reportProblem(a, e.currentTarget) } }, t('applications.confirm.wrong'))
          : null));
  }

  function row(a) {
    const job = a.job;
    const titleId = `app-${n}-${a.id}`;
    const ago = relativeTime(a.created_at);
    const title = job
      ? el('a', { class: 'app-job-link', attrs: { href: href('job', { id: job.id }) } },
        job.title || t('applications.jobUnderReview'))
      : el('span', { class: 'muted' }, t('applications.jobGone'));
    return el('li', {},
      el('article', { class: 'app-row card', attrs: { 'aria-labelledby': titleId, 'data-app': a.id } },
        el('div', { class: 'app-row-head' },
          el('h3', { attrs: { id: titleId } }, title),
          statusBadge(a.status)),
        el('p', { class: 'muted small app-meta' },
          job && job.employer_name
            ? t('applications.meta', { employer: job.employer_name, ago })
            : t('applications.metaNoEmployer', { ago }),
          ' ', el('time', { class: 'visually-hidden', attrs: { datetime: a.created_at } }, `(${dateTimeText(a.created_at)})`)),
        pendingNote(a),
        job && job.under_review && job.approved_copy
          ? el('p', { class: 'muted small app-under-review' }, t('applications.approvedCopy')) : null,
        applicationTimeline(a.status, { shortlisted: !!a.shortlisted_at, confirmed: !!a.worker_confirmed_at }),
        cancelNote(a, 'worker'),
        confirmPanel(a),
        actions(a)));
  }

  function group(key, rows) {
    if (!rows.length) return null;
    const id = `app-${n}-${key}`;
    return el('section', { class: 'app-group', attrs: { 'aria-labelledby': id } },
      el('h2', { attrs: { id } }, t(`applications.${key}`)),
      el('p', { class: 'muted' }, t(`applications.${key}Body`)),
      el('ul', { class: 'app-list' }, ...rows.map(row)));
  }

  function draw() {
    drawTabs();
    if (!apps.length) {
      mount(content, empty({ title: t('applications.empty'), body: t('applications.emptyBody'),
                             action: { label: t('nav.findWork'), href: '#/jobs' } }));
      return;
    }
    const shown = filter === 'all' ? apps : apps.filter((a) => a.status === filter);
    if (!shown.length) {
      const all = el('button', { class: 'btn', attrs: { type: 'button' },
                                 on: { click: () => setFilter('all', { focusTab: true }) } }, t('applications.showAll'));
      mount(content, empty({ title: t('applications.emptyStatus'), body: t('applications.emptyStatusBody'), action: all }));
      return;
    }
    mount(content, [group('active', shown.filter((a) => ACTIVE.has(a.status))),
                    group('finished', shown.filter((a) => !ACTIVE.has(a.status)))]);
  }

  /** After a change: draw again and put focus on that row's title. */
  function redrawAt(a) {
    draw();
    const node = content.querySelector(`[data-app="${a.id}"] h3 a, [data-app="${a.id}"] h3`);
    if (node) {
      if (node.tagName === 'H3') node.setAttribute('tabindex', '-1');
      node.focus();
    }
  }

  async function askWithdraw(a) {
    const ok = await openDialog({
      title: t('applications.withdrawTitle'),
      body: t('applications.withdrawBody', { job: a.job ? a.job.title || t('applications.jobUnderReview') : t('applications.jobGone') }),
      confirmLabel: t('applications.withdraw'),
      danger: true,
      onConfirm: async () => {
        try {
          const updated = await withdraw(a.id);
          Object.assign(a, { status: updated.status || 'withdrawn', updated_at: updated.updated_at || a.updated_at });
          return null;
        } catch (err) {
          const m = errorMessage(err, 'generic');
          return t(m.key === 'error.generic' ? 'applications.err.withdraw' : m.key, m.params);
        }
      },
    });
    if (!ok) return;
    // Newest change first, as the server orders them.
    apps = [a, ...apps.filter((x) => x !== a)];
    toast(t('applications.withdrawn'), 'success');
    redrawAt(a);
  }

  /** Cancel work under way: the dialog takes an optional reason; the employer is told. */
  async function askCancel(a, button) {
    const { app, changed } = await openCancelWorkDialog({
      appId: a.id, side: 'worker', job: a.job ? a.job.title || t('applications.jobUnderReview') : t('applications.jobGone'),
      name: a.job && a.job.employer_name ? a.job.employer_name : '',
    });
    if (changed) {
      try { apps = await myApplications({ signal }); } catch (err) { if (signal && signal.aborted) return; }
      toast(t('cancel.err.changed'), 'info');
      draw();
      return;
    }
    if (!app) { if (button.isConnected) button.focus(); return; }
    Object.assign(a, app);
    apps = [a, ...apps.filter((x) => x !== a)];
    toast(t('cancel.done'), 'success');
    redrawAt(a);
  }

  async function confirmJob(a, button) {
    if (button.getAttribute('aria-disabled') === 'true') return;
    button.setAttribute('aria-disabled', 'true');
    try {
      await confirmCompleted(a.id);
    } catch (err) {
      button.removeAttribute('aria-disabled');
      if (signal && signal.aborted) return;
      const m = errorMessage(err, 'generic');
      toast(t(m.key, m.params), 'error');
      button.focus();
      return;
    }
    a.worker_confirmed_at = new Date().toISOString();
    toast(t('timeline.confirmed'), 'success');
    redrawAt(a);
  }

  async function reportProblem(a, button) {
    const job = a.job;
    const sent = await openReportDialog({ kind: 'user', targetId: job.employer_id, subject: job.employer_name || job.title });
    if (sent) toast(t('profile.reportSent'), 'success');
    if (button.isConnected) button.focus();
  }

  async function review(a) {
    const job = a.job;
    const ok = await openReviewDialog({
      jobId: job.id, targetId: job.employer_id, name: job.employer_name,
      // Not confirmed yet: the review form asks whether the job happened.
      applicationId: a.worker_confirmed_at ? null : a.id,
      onConfirmed: () => { a.worker_confirmed_at = new Date().toISOString(); },
    });
    if (!ok) return;
    reviewed.add(`${job.id}:${job.employer_id}`);
    toast(t('review.posted'), 'success');
    redrawAt(a);
  }

  function messageEmployer(a) {
    return startChat(a.job.employer_id, a.job.id);
  }

  draw();
  return el('section', { class: 'wrap screen applications-screen' },
    el('h1', { attrs: { tabindex: '-1' } }, t('applications.title')),
    tabs,
    content);
}
