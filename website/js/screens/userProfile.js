// Someone's public profile (#/profile/<id>): who they are, the employer badge,
// "Message" (Task 16) and an employer's open jobs. Reviews, Report and Block
// come with Task 17.
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, routeAvailable } from '../core/router.js';
import { memberSince } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import { getProfile } from '../api/profiles.js';
import { listOpenJobs } from '../api/jobs.js';
import { avatar } from '../ui/avatar.js';
import { verificationBadge } from '../ui/badges.js';
import { jobCard, skillTags } from '../ui/jobCard.js';
import { cardContext, visibleJobs } from '../ui/jobActions.js';
import { empty } from '../ui/empty.js';
import { messageButton } from '../ui/messageButton.js';
import { getSession } from '../api/auth.js';

function unavailable() {
  const node = el('section', { class: 'wrap screen' },
    empty({ title: t('profile.unavailable'), body: t('profile.unavailableBody'), level: 1,
            action: { label: t('error.toJobs'), href: '#/jobs' } }));
  node.dataset.screenTitle = t('profile.unavailable');
  return node;
}

export async function render({ params, signal }) {
  let profile;
  try {
    profile = await getProfile(params.id, { signal });
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.code === 'offline_site' ? m.key : 'error.screen'), level: 1,
              action: { label: t('form.retry'), href: href('profile', { id: params.id }) } }));
  }
  if (!profile) return unavailable();
  const employer = profile.role === 'employer';
  const name = profile.display_name || '';

  let jobsSection = null;
  if (employer) {
    const list = el('div', { class: 'job-list' });
    let jobs = [];
    const ctx = await cardContext({ signal, onChange: () => draw() });
    try { jobs = await listOpenJobs({ signal }); } catch (err) { if (signal && signal.aborted) throw err; }
    const draw = () => {
      const mine = visibleJobs(jobs.filter((j) => j.employer_id === profile.id), ctx);
      mount(list, mine.length ? mine.map((j) => jobCard(j, ctx))
        : empty({ title: t('profile.noOpenJobs'), body: t('profile.noOpenJobsBody'), level: 3 }));
    };
    draw();
    jobsSection = el('section', { class: 'profile-jobs' }, el('h2', {}, t('profile.openJobs')), list);
  }

  const session = getSession();
  const canMessage = !!session && session.user.id !== profile.id && routeAvailable('messages');
  const facts = [t(`profile.role.${employer ? 'employer' : 'worker'}`), memberSince(profile.created_at),
                 profile.location ? String(profile.location) : ''].filter(Boolean);
  const page = el('section', { class: 'wrap screen profile-page' },
    el('header', { class: 'profile-head' },
      avatar(name, profile.avatar_color, 72),
      el('div', { class: 'profile-titles' },
        el('h1', { attrs: { tabindex: '-1' } }, name),
        el('ul', { class: 'profile-facts muted' }, ...facts.map((x) => el('li', {}, x))),
        employer ? verificationBadge(profile.verification, profile.verified_company_name) : null,
        canMessage ? el('div', { class: 'profile-actions' },
          messageButton({ otherId: profile.id, label: t('profile.message'), className: 'btn btn-primary' })) : null)),
    el('section', { class: 'profile-about' },
      el('h2', {}, t('profile.about')),
      el('p', { class: profile.bio ? 'prewrap' : 'muted' }, profile.bio || t('profile.noBio'))),
    skillTags(profile.skills, 15) ? el('section', {}, el('h2', {}, t('profile.skills')), skillTags(profile.skills, 15)) : null,
    profile.experience ? el('section', {}, el('h2', {}, t('profile.experience')), el('p', { class: 'prewrap' }, profile.experience)) : null,
    jobsSection);
  page.dataset.screenTitle = name;
  return page;
}
