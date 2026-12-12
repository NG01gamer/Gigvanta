// Someone's profile (#/profile/<id>, ui-reference §5.17): who they are, the badge for
// employers, the figures, About, Skills, Experience, and tabs for an
// employer's open jobs, the reviews and the posts. Signed in: Message, Report,
// Block, and Copy link for everyone; Report on each review someone else wrote
// (and for an admin, Delete as moderator). Blocked either way, the profile gives way
// to "This profile isn't available" (with Unblock when the block is mine).
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, routeAvailable } from '../core/router.js';
import { memberSince } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import { siteUrlFrom } from '../config.js';
import { getProfile, profileReviews, profileStats, profilePosts } from '../api/profiles.js';
import { listOpenJobs } from '../api/jobs.js';
import { blockedEitherWay, unblock } from '../api/blocks.js';
import { myReportedIds } from '../api/reports.js';
import { getSession } from '../api/auth.js';
import { avatar } from '../ui/avatar.js';
import { verificationBadge } from '../ui/badges.js';
import { jobCard, skillTags } from '../ui/jobCard.js';
import { cardContext, visibleJobs } from '../ui/jobActions.js';
import { empty } from '../ui/empty.js';
import { messageButton } from '../ui/messageButton.js';
import { statsList, reviewsBlock, postsBlock } from '../ui/profileParts.js';
import { openReportDialog } from '../ui/reportDialog.js';
import { openBlockDialog } from '../ui/blockDialog.js';
import { confirmModeration } from '../ui/modDialog.js';
import { toast } from '../ui/toast.js';
import { getMe } from '../core/store.js';
import { adminDeleteReview } from '../api/moderation.js';

let seq = 0;
const isAbort = (err) => err && err.name === 'AbortError';
const quiet = (p, fallback) => p.catch((err) => { if (isAbort(err)) throw err; console.warn('could not load', err); return fallback; });

function unavailable({ body = t('profile.unavailableBody'), action } = {}) {
  const node = el('section', { class: 'wrap screen' },
    empty({ title: t('profile.unavailable'), body, level: 1,
            action: action || { label: t('error.toJobs'), href: '#/jobs' } }));
  node.dataset.screenTitle = t('profile.unavailable');
  return node;
}

/** The share link the app also writes: <site>#profile-<id>. */
export function profileLink(id) {
  return `${siteUrlFrom(location.href)}#profile-${id}`;
}

async function copyLink(id) {
  const url = profileLink(id);
  try {
    await navigator.clipboard.writeText(url);
    toast(t('profile.linkCopied'), 'success');
  } catch {
    toast(t('profile.copyFailed', { url }), 'info');
  }
}

export async function render({ params, signal }) {
  const holder = el('div', { class: 'profile-holder' });
  // Unblocking draws the profile again in place.
  async function show({ focus = false } = {}) {
    const node = await build({ params, signal, redraw: () => show({ focus: true }) });
    mount(holder, node);
    if (focus) {
      const h1 = holder.querySelector('h1');
      if (h1) h1.focus();
    }
    holder.dataset.screenTitle = node.dataset.screenTitle || '';
    return node;
  }
  await show();
  return holder;
}

async function build({ params, signal, redraw }) {
  let profile;
  try {
    profile = await getProfile(params.id, { signal });
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.code === 'offline_site' ? m.key : 'error.screen'), level: 1,
              action: { label: t('form.retry'), href: href('profile', { id: params.id }), retry: true } }));
  }
  if (!profile) return unavailable();
  const employer = profile.role === 'employer';
  const name = profile.display_name || '';
  const session = getSession();
  const myId = session ? session.user.id : null;
  const own = myId === profile.id;

  // Blocked either way: nothing of the profile shows.
  let reported = false;
  if (session && !own) {
    const [{ blocked, mine }, reportedIds] = await Promise.all([
      quiet(blockedEitherWay(myId, [profile.id], { signal }), { blocked: new Set(), mine: new Set() }),
      quiet(myReportedIds('user', { signal }), new Set()),
    ]);
    reported = reportedIds.has(profile.id);
    if (mine.has(profile.id)) {
      const b = el('button', { class: 'btn', attrs: { type: 'button' } }, t('profile.unblock'));
      b.addEventListener('click', async () => {
        if (b.getAttribute('aria-disabled') === 'true') return;
        b.setAttribute('aria-disabled', 'true');
        try {
          await unblock(profile.id);
          toast(t('profile.unblocked', { name }), 'success');
          await redraw();
        } catch (err) {
          b.removeAttribute('aria-disabled');
          const m = errorMessage(err, 'generic');
          toast(t(m.key, m.params), 'danger');
        }
      });
      return unavailable({ body: t('profile.blockedByMe', { name }), action: b });
    }
    if (blocked.has(profile.id)) return unavailable({ body: t('profile.cantView') });
  }

  const n = ++seq;
  const [reviews, posts, reportedReviews] = await Promise.all([
    quiet(profileReviews(profile.id, { signal }), []),
    quiet(profilePosts(profile.id, { signal }), []),
    session ? quiet(myReportedIds('review', { signal }), new Set()) : Promise.resolve(new Set()),
  ]);
  const stats = await quiet(profileStats(profile, { reviews, signal }),
    { rating: null, reviewCount: reviews.length, completed: null, openJobs: null });

  // An employer's open jobs, as cards with Save and Apply.
  let jobsPanel = null;
  let jobCount = 0;
  if (employer) {
    const list = el('div', { class: 'job-list' });
    const ctx = await cardContext({ signal, onChange: () => draw() });
    const jobs = await quiet(listOpenJobs({ signal }), []);
    const mineJobs = () => visibleJobs(jobs.filter((j) => j.employer_id === profile.id), ctx);
    const draw = () => {
      const shown = mineJobs();
      mount(list, shown.length ? shown.map((j) => jobCard(j, ctx))
        : empty({ title: t('profile.noOpenJobs'), body: t('profile.noOpenJobsBody'), level: 3 }));
    };
    draw();
    jobCount = mineJobs().length;
    jobsPanel = list;
  }

  // Report on each review someone else wrote (the person it is about too), and an admin's Delete.
  const me = getMe();
  const reviewActions = session ? {
    me: myId, admin: !!(me && me.isAdmin), reported: reportedReviews,
    onReport: async (r) => {
      const already = reportedReviews.has(r.id);
      const sent = await openReportDialog({ kind: 'review', targetId: r.id, alreadyReported: already,
        subject: t('review.subject', { name: r.reviewer_name || t('profile.anonymous') }) });
      if (sent) { reportedReviews.add(r.id); toast(t('report.sent'), 'success'); }
    },
    onDelete: async (r) => {
      const done = await confirmModeration({
        title: t('review.modDeleteTitle'), body: t('review.modDeleteBody'), confirmLabel: t('feed.delete'),
        hint: t('mod.reason.toPerson'), run: (reason) => adminDeleteReview(r.id, reason),
      });
      if (done) { toast(t('review.modDeleted'), 'success'); await redraw(); }
    },
  } : null;

  // Tabs: Open jobs (employers), Reviews, Posts.
  const tabs = [
    employer ? { key: 'jobs', label: t('profile.tab.jobs', { count: jobCount }), panel: () => jobsPanel } : null,
    { key: 'reviews', label: t('profile.tab.reviews', { count: reviews.length }),
      panel: () => reviewsBlock(reviews, { emptyTitle: t('profile.noReviews'), emptyBody: t('profile.noReviewsBody', { name }),
                                           actions: reviewActions }) },
    { key: 'posts', label: t('profile.tab.posts'),
      panel: () => postsBlock(posts, { emptyTitle: t('profile.noPosts'), emptyBody: t('profile.noPostsBody', { name }) }) },
  ].filter(Boolean);
  let current = tabs[0].key;
  const panelId = `up-${n}-panel`;
  const tabBar = el('div', { class: 'pills profile-tabs', attrs: { role: 'group', 'aria-label': t('profile.tabsLabel') } });
  const panel = el('div', { class: 'profile-panel', attrs: { id: panelId } });
  const panels = new Map();
  function drawTabs() {
    mount(tabBar, tabs.map((tab) => el('button', {
      class: 'pill', attrs: { type: 'button', 'aria-pressed': String(tab.key === current), 'aria-controls': panelId },
      on: { click: () => { current = tab.key; drawTabs(); drawPanel(); } },
    }, tab.label)));
  }
  function drawPanel() {
    const tab = tabs.find((x) => x.key === current);
    if (!panels.has(tab.key)) panels.set(tab.key, tab.panel());
    mount(panel, panels.get(tab.key));
  }
  drawTabs();
  drawPanel();

  // Actions: Message (signed in, not me), Report / Reported, Block, Copy link.
  const actions = [];
  if (session && !own && routeAvailable('messages')) {
    actions.push(messageButton({ otherId: profile.id, label: t('profile.message'), className: 'btn btn-primary' }));
  }
  if (session && !own) {
    const reportBtn = el('button', { class: 'btn', attrs: { type: 'button' } }, t(reported ? 'profile.reported' : 'profile.report'));
    reportBtn.addEventListener('click', async () => {
      const sent = await openReportDialog({ kind: 'user', targetId: profile.id, subject: name, alreadyReported: reported });
      if (sent) {
        reported = true;
        reportBtn.textContent = t('profile.reported');
        toast(t('profile.reportSent'), 'success');
      }
      if (reportBtn.isConnected) reportBtn.focus();
    });
    const blockBtn = el('button', { class: 'btn', attrs: { type: 'button' } }, t('profile.block'));
    blockBtn.addEventListener('click', async () => {
      if (await openBlockDialog({ userId: profile.id, name, context: 'feed' })) {
        toast(t('block.done', { name }), 'success');
        await redraw();
      } else if (blockBtn.isConnected) blockBtn.focus();
    });
    actions.push(reportBtn, blockBtn);
  }
  actions.push(el('button', { class: 'btn', attrs: { type: 'button' }, on: { click: () => copyLink(profile.id) } },
    t('profile.copyLink')));

  const facts = [t(`profile.role.${employer ? 'employer' : 'worker'}`), memberSince(profile.created_at),
                 profile.location ? String(profile.location) : ''].filter(Boolean);
  const skills = skillTags(profile.skills, 15);
  const page = el('section', { class: 'wrap screen profile-page' },
    el('header', { class: 'profile-head' },
      avatar(name, profile.avatar_color, 72),
      el('div', { class: 'profile-titles' },
        el('h1', { attrs: { tabindex: '-1' } }, name),
        el('ul', { class: 'profile-facts muted' }, ...facts.map((x) => el('li', {}, x))),
        employer ? verificationBadge(profile.verification, profile.verified_company_name) : null,
        own && routeAvailable('me')
          ? el('p', { class: 'muted small' }, t('profile.ownPublic'), ' ', el('a', { attrs: { href: '#/me' } }, t('profile.toOwn')))
          : null,
        el('div', { class: 'profile-actions' }, ...actions))),
    statsList(stats),
    el('section', { class: 'profile-about' },
      el('h2', {}, t('profile.about')),
      el('p', { class: profile.bio ? 'prewrap' : 'muted' }, profile.bio || t('profile.noBio'))),
    skills ? el('section', {}, el('h2', {}, t('profile.skills')), skills) : null,
    profile.experience ? el('section', {}, el('h2', {}, t('profile.experience')), el('p', { class: 'prewrap' }, profile.experience)) : null,
    el('section', { class: 'profile-tabbed' }, tabBar, panel));
  page.dataset.screenTitle = name;
  return page;
}
