// One job (#/job/<id>, ui-reference §5.7): facts, Apply and Save at the top and the bottom,
// the employer with their badge, sharing, Report, Block and similar jobs. An admin
// also gets Edit as moderator and Delete job for someone else's job.
import { el, mount } from '../core/dom.js';
import { t, getLang } from '../core/i18n.js';
import { href, navigate, routeAvailable } from '../core/router.js';
import { categoryLabel, placeText, durationText, relativeTime, DURATION_KINDS } from '../core/format.js';
import { derivedDurationKind, reviewKey, reviewReasonText, scheduleText } from '../core/scheduleText.js';
import { hasEnded } from '../core/schedule.js';
import { similarJobs } from '../core/jobFilter.js';
import { errorMessage } from '../core/refusals.js';
import { siteUrlFrom } from '../config.js';
import { getJob, listOpenJobs, invalidateJobs } from '../api/jobs.js';
import { myApplicationFor } from '../api/applications.js';
import { avatar } from '../ui/avatar.js';
import { verificationBadge, statusBadge } from '../ui/badges.js';
import { jobCard, payFigure, skillTags, ratingText } from '../ui/jobCard.js';
import { cardContext, visibleJobs } from '../ui/jobActions.js';
import { openReportDialog } from '../ui/reportDialog.js';
import { openBlockDialog } from '../ui/blockDialog.js';
import { empty } from '../ui/empty.js';
import { computerKind } from '../api/releases.js';
import { toast } from '../ui/toast.js';
import { messageButton } from '../ui/messageButton.js';
import { showsYouthBox, youthBox } from '../ui/youthBox.js';
import { confirmModeration } from '../ui/modDialog.js';
import { adminDeleteJob } from '../api/moderation.js';

const STAR = 'M12 3.5l2.6 5.3 5.9.9-4.3 4.1 1 5.8-5.2-2.7-5.2 2.7 1-5.8-4.3-4.1 5.9-.9L12 3.5Z';

/** gigvanta:// links only open where the app is installed: Windows and macOS, not phones or tablets. */
export function canOpenApp(ua = navigator.userAgent || '', platform = navigator.platform || '', touch = navigator.maxTouchPoints || 0) {
  const kind = computerKind(ua, platform, touch);
  return kind === 'windows' || kind === 'mac';
}

// The client can't tell why a job is missing. Signed out, only open jobs are
// public, so the share-page wording fits; signed in, the app's reasons do.
function unavailable(signedIn) {
  const node = el('section', { class: 'wrap screen' },
    empty({ title: t('job.unavailable.title'), body: t(signedIn ? 'job.unavailable.body' : 'job.unavailable.publicBody'),
            level: 1, action: { label: t('job.browse'), href: '#/jobs' } }));
  node.dataset.screenTitle = t('job.unavailable.title');
  return node;
}

function fact(label, value, ...more) {
  return value ? [el('dt', {}, label), el('dd', {}, value, ...more)] : [];
}

/**
 * When and Duration. A job with a schedule says when in its own words; the
 * employer's "Schedule details" follow only when they say something else than
 * the generated text in either language.
 */
function timeFacts(job) {
  const when = job.schedule_kind ? scheduleText(job, getLang()) : '';
  if (!when) return fact(t('job.fact.duration'), durationText(job));
  const own = String(job.duration ?? '').trim();
  const differs = own && own !== scheduleText(job, 'cs') && own !== scheduleText(job, 'en');
  const kind = derivedDurationKind(job, job.duration_kind);
  return [
    ...fact(t('job.fact.when'), when, differs ? el('span', { class: 'fact-note' }, own) : null),
    // As the schedule implies it: a job posted elsewhere may have saved another one.
    ...fact(t('job.fact.duration'), DURATION_KINDS.includes(kind) ? t(`duration.${kind}`) : ''),
  ];
}

export async function render({ params, signal }) {
  let job;
  try {
    job = await getJob(params.id, { signal });
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.code === 'offline_site' ? m.key : 'job.load'), level: 1,
              action: { label: t('form.retry'), href: href('job', { id: params.id }), retry: true } }));
  }
  const ctx = await cardContext({ signal, onChange: () => drawSimilar() });
  const { signedIn, me, isWorker } = ctx;
  const own = !!(me && job && job.employer_id === me.id);
  if (!job || (!own && ctx.hidden.has(job.category))) return unavailable(signedIn);

  let app = null;
  if (isWorker) {
    try { app = await myApplicationFor(job.id, { signal }); } catch (err) { if (signal && signal.aborted) throw err; }
  }
  let saved = ctx.savedIds.has(job.id);
  let reported = ctx.reportedIds.has(job.id);
  const isOpen = !job.status || job.status === 'open';
  const jobHref = href('job', { id: job.id });
  const minAge = Number(job.min_age) || 15;
  const shareLink = `${siteUrlFrom(location.href)}#job-${job.id}`;

  // --- Apply and Save, drawn into a slot at the top and one at the bottom ---------
  const slots = [el('div', { class: 'job-actions' }), el('div', { class: 'job-actions' })];

  function applyControl() {
    if (signedIn && !isWorker) return null; // employers (and anyone without a worker profile)
    // A state, not an action: aria-disabled keeps it focusable, so focus can land here after applying.
    const state = (text) => el('button', { class: 'btn btn-lg apply-state', attrs: { type: 'button', 'aria-disabled': 'true' } }, text);
    const live = app && app.status !== 'withdrawn';
    if (live) return state(t(`job.applyState.${app.status}`));
    // A job whose last day has passed takes no more, even before the night closes it.
    if (!isOpen || hasEnded(job)) return state(t('job.notTaking'));
    // As the app does: a worker under the job's minimum age gets the reason, not an Apply
    // the server would refuse. (They only see such a job when they applied before it changed.)
    if (isWorker && me && me.age !== null && me.age < minAge) {
      return el('p', { class: 'age-notice' }, t('job.ageNotice', { age: minAge }));
    }
    const label = t('job.applyFor', { title: job.title });
    if (!signedIn) {
      return el('a', { class: 'btn btn-primary btn-lg', attrs: { href: href('signIn', {}, { next: jobHref }), 'aria-label': label } },
        t('job.apply'));
    }
    return el('button', { class: 'btn btn-primary btn-lg', attrs: { type: 'button', 'aria-label': label },
      on: { click: async (e) => {
        const from = e.currentTarget;
        if (await ctx.onApply(job)) {
          app = { status: ctx.myStatusByJob.get(job.id) || 'pending' };
          const i = slots.findIndex((s) => s.contains(from));
          drawActions();
          const again = slots[Math.max(i, 0)].querySelector('.apply-state, button, a');
          if (again) again.focus();
        } else if (from.isConnected) from.focus();
      } } }, t('job.apply'));
  }

  function saveControl() {
    if (signedIn && !isWorker) return null;
    const content = (v) => [el('span', { class: 'save-icon', attrs: { 'aria-hidden': 'true' } }, '★'),
      el('span', {}, t(v ? 'job.savedButton' : 'job.saveButton'))];
    if (!signedIn) {
      return el('a', { class: 'btn btn-lg', attrs: { href: href('signIn', {}, { next: jobHref }) } }, ...content(false));
    }
    const b = el('button', { class: 'btn btn-lg save-btn', attrs: { type: 'button', 'aria-pressed': String(saved) } },
      ...content(saved));
    b.addEventListener('click', async () => {
      if (b.disabled) return;
      b.disabled = true;
      const next = !saved;
      try {
        await ctx.onToggleSave(job, next);
        saved = next;
        const i = slots.findIndex((s) => s.contains(b));
        drawActions();
        const again = slots[i] && slots[i].querySelector('.save-btn');
        if (again) again.focus();
      } catch {
        b.disabled = false;
      }
    });
    return b;
  }

  function drawActions() {
    for (const s of slots) mount(s, [applyControl(), saveControl()].filter(Boolean));
  }
  drawActions();

  // --- Share, report, block ------------------------------------------------------
  const copy = el('button', { class: 'btn', attrs: { type: 'button' } }, t('job.copyLink'));
  copy.addEventListener('click', async () => {
    try {
      await navigator.clipboard.writeText(shareLink);
      toast(t('job.copied'), 'success');
    } catch {
      toast(t('job.copyFailed', { link: shareLink }), 'info');
    }
  });
  const share = el('div', { class: 'share-row' },
    copy,
    el('a', { class: 'btn', attrs: { href: `https://wa.me/?text=${encodeURIComponent(`${job.title} ${shareLink}`)}`,
                                     target: '_blank', rel: 'noopener noreferrer' } }, t('job.whatsapp')),
    canOpenApp() ? el('a', { class: 'btn', attrs: { href: `gigvanta://job/${job.id}` } }, t('job.openInApp')) : null);

  let safety = null;
  if (signedIn && !own) {
    const reportBtn = el('button', { class: 'btn-link', attrs: { type: 'button' } }, t(reported ? 'job.reported' : 'job.report'));
    reportBtn.addEventListener('click', async () => {
      const sent = await openReportDialog({ kind: 'job', targetId: job.id, subject: job.title, alreadyReported: reported });
      if (sent) {
        reported = true;
        ctx.reportedIds.add(job.id);
        invalidateJobs();
        reportBtn.textContent = t('job.reported');
        toast(t('report.sent'), 'success');
      }
      reportBtn.focus();
    });
    const blockBtn = el('button', { class: 'btn-link', attrs: { type: 'button' } }, t('job.block'));
    blockBtn.addEventListener('click', async () => {
      const name = job.employer_name || '';
      if (await openBlockDialog({ userId: job.employer_id, name, context: 'job' })) {
        invalidateJobs();
        toast(t('block.done', { name }), 'success');
        navigate('#/jobs');
      } else {
        blockBtn.focus();
      }
    });
    safety = el('div', { class: 'safety-row' }, reportBtn, blockBtn);
  }

  // --- An admin's tools (someone else's job) ----------------------------------------
  let modTools = null;
  if (me && me.isAdmin && !own && routeAvailable('modJob')) {
    const headId = `job-mod-${job.id}`;
    const del = el('button', { class: 'btn btn-danger', attrs: { type: 'button' } }, t('job.mod.delete'));
    del.addEventListener('click', async () => {
      const done = await confirmModeration({
        title: t('job.mod.deleteTitle'), body: t('job.mod.deleteBody'), confirmLabel: t('job.mod.delete'),
        hint: t('mod.reason.toPerson'), run: (reason) => adminDeleteJob(job.id, reason),
      });
      if (!done) { if (del.isConnected) del.focus(); return; }
      invalidateJobs();
      toast(t('job.mod.deleted'), 'success');
      navigate('#/jobs');
    });
    modTools = el('section', { class: 'card mod-tools', attrs: { 'aria-labelledby': headId } },
      el('h2', { attrs: { id: headId } }, t('job.mod.title')),
      el('p', { class: 'muted small' }, t('job.mod.note')),
      el('div', { class: 'mod-actions' },
        el('a', { class: 'btn', attrs: { href: href('modJob', { id: job.id }) } }, t('job.mod.edit')),
        del));
  }

  // --- Similar jobs ---------------------------------------------------------------
  const similarList = el('div', { class: 'job-list' });
  const similarSection = el('section', { class: 'job-similar', hidden: true },
    el('h2', {}, t('job.similar')), similarList);
  let all = [];
  function drawSimilar() {
    const list = similarJobs(job, visibleJobs(all, ctx));
    similarSection.hidden = list.length === 0;
    mount(similarList, list.map((j) => jobCard(j, ctx)));
  }
  try { all = await listOpenJobs({ signal }); } catch (err) { if (signal && signal.aborted) throw err; }
  drawSimilar();

  // --- A first listing held for review: only its employer reaches it here ---------
  // (the jobs row; supabase/migrations/20261229000100_listing_review.sql).
  function reviewNotice(j) {
    if (j.review_state === 'pending' && j.status !== 'draft') {
      return el('div', { class: 'note note-warning', attrs: { role: 'status' } },
        el('p', {}, el('strong', {}, t('job.review.pending'))), el('p', {}, t(reviewKey('job.review.pendingBody', j))));
    }
    if (j.review_state !== 'declined') return null;
    return el('div', { class: 'note note-warning', attrs: { role: 'status' } },
      el('p', {}, el('strong', {}, t('job.review.declined'))),
      j.review_reason ? el('p', { class: 'prewrap wrap-anywhere' }, t('my_jobs.review.reason', { reason: reviewReasonText(j.review_reason, t) })) : null,
      el('p', {}, el('a', { attrs: { href: href('postJob', { id: j.id }) } }, t('job.review.edit'))));
  }

  // --- The page --------------------------------------------------------------------
  const reviews = Number(job.employer_review_count) || 0;
  const page = el('section', { class: 'wrap screen job-page' },
    el('header', { class: 'job-head' },
      el('p', { class: 'eyebrow' }, categoryLabel(job.category)),
      el('h1', { attrs: { tabindex: '-1' } }, job.title || t('applications.jobUnderReview')),
      !isOpen ? statusBadge(job.status) : null,
      own ? reviewNotice(job) : null,
      // A job I applied to, waiting for review again after the employer's edit
      // (rpc/my_application_jobs): shown as it was last approved.
      !own && job.under_review && job.approved_copy
        ? el('p', { class: 'note', attrs: { role: 'status' } }, t('applications.approvedCopy')) : null,
      payFigure(job, { label: true }),
      slots[0]),
    el('div', { class: 'job-layout' },
      el('div', { class: 'job-main' },
        el('section', { class: 'job-facts', attrs: { 'aria-label': t('job.facts') } },
          el('dl', {},
            ...fact(t('job.fact.place'), placeText(job, { long: true })),
            ...timeFacts(job),
            ...fact(t('job.fact.experience'), job.experience_level ? t(`experience.${job.experience_level}`) : ''),
            ...fact(t('job.fact.age'), t('job.age', { age: minAge })),
            ...fact(t('job.fact.posted'), relativeTime(job.created_at)))),
        showsYouthBox(job, { signedIn, age: me ? me.age : null }) ? youthBox(job) : null,
        job.description ? el('section', {}, el('h2', {}, t('job.about')), el('p', { class: 'prewrap' }, job.description)) : null,
        skillTags(job.skills, 50) ? el('section', {}, el('h2', {}, t('job.skills')), skillTags(job.skills, 50)) : null,
        slots[1],
        el('section', {}, el('h2', {}, t('job.share')), share),
        safety,
        modTools),
      el('aside', { class: 'job-employer-card card' },
        el('h2', {}, t('job.employer')),
        el('p', { class: 'job-employer-name' },
          avatar(job.employer_name, job.employer_avatar_color, 44),
          el('a', { attrs: { href: href('profile', { id: job.employer_id }) } }, job.employer_name || '')),
        el('p', { class: 'muted' }, reviews ? `${ratingText(job)} · ${t('job.reviews', { count: reviews })}` : t('job.noRatings')),
        verificationBadge(job.employer_verification, job.employer_company_name),
        isWorker && !own && routeAvailable('messages')
          ? messageButton({ otherId: job.employer_id, jobId: job.id, label: t('applications.message') }) : null)),
    similarSection);
  page.dataset.screenTitle = job.title || t('applications.jobUnderReview');
  return page;
}
