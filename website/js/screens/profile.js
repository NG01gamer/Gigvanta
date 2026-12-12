// Your own profile (#/me, ui-reference §5.16): who you are, the figures, About, Skills,
// Experience, Reviews (each one can be reported), an employer's posted jobs and the
// private Details, with "Edit profile" (name and phone go to private_details, the
// rest to profiles).
import { el, mount } from '../core/dom.js';
import { t } from '../core/i18n.js';
import { href, routeAvailable } from '../core/router.js';
import { memberSince } from '../core/format.js';
import { errorMessage } from '../core/refusals.js';
import * as v from '../core/validate.js';
import { getMe, loadMe } from '../core/store.js';
import { rest } from '../api/http.js';
import { signOut } from '../api/auth.js';
import { myStatus } from '../api/verification.js';
import { verificationOpen } from '../config.js';
import { getProfile, getPrivateDetails, updateProfile, updatePrivateDetails, profileReviews, profileStats }
  from '../api/profiles.js';
import { avatar } from '../ui/avatar.js';
import { skillTags, skillList } from '../ui/jobCard.js';
import { statsList, reviewsBlock, pagedList } from '../ui/profileParts.js';
import { openDialog } from '../ui/dialog.js';
import { openReportDialog } from '../ui/reportDialog.js';
import { myReportedIds } from '../api/reports.js';
import { field, focusFirstError } from '../ui/field.js';
import { empty } from '../ui/empty.js';
import { toast } from '../ui/toast.js';

let seq = 0;
const len = (s) => [...String(s ?? '')].length;
// Names compare as the server compares them: lower-cased, spaces folded.
const sameName = (a, b) => {
  const norm = (x) => String(x ?? '').trim().replace(/\s+/g, ' ').toLowerCase();
  return norm(a) === norm(b);
};
const isAbort = (err) => err && err.name === 'AbortError';

/** "maths, english, Maths" -> "maths, english" (duplicates count once, ignoring case). */
export function normalSkills(s) {
  const seen = new Set();
  return skillList(s).filter((x) => { const k = x.toLowerCase(); if (seen.has(k)) return false; seen.add(k); return true; })
    .join(', ');
}

async function myJobs(id, { signal }) {
  const { data } = await rest('GET', 'jobs', {
    query: { select: 'id,title,status', employer_id: `eq.${id}`, order: 'created_at.desc', limit: '200' }, signal,
  });
  return Array.isArray(data) ? data : [];
}

async function load(signal) {
  let me = getMe();
  if (!me) me = await loadMe();
  if (!me) throw Object.assign(new Error('no profile'), { status: 401 });
  const employer = me.role === 'employer';
  const [profile, details, reviews, jobs, verify, reportedReviews] = await Promise.all([
    getProfile(me.id, { signal }),
    getPrivateDetails({ signal }),
    profileReviews(me.id, { signal }).catch((err) => { if (isAbort(err)) throw err; return []; }),
    employer ? myJobs(me.id, { signal }).catch((err) => { if (isAbort(err)) throw err; return []; }) : [],
    // Only to know whether a rename still waits for new ID files.
    employer ? myStatus({ signal }).catch((err) => { if (isAbort(err)) throw err; return null; }) : null,
    myReportedIds('review', { signal }).catch((err) => { if (isAbort(err)) throw err; return new Set(); }),
  ]);
  if (!profile) throw Object.assign(new Error('no profile'), { status: 404 });
  const stats = await profileStats(profile, { reviews, signal })
    .catch((err) => { if (isAbort(err)) throw err; return { rating: null, reviewCount: reviews.length, completed: null, openJobs: null }; });
  // After a verified person's rename, until the new ID photo and selfie are uploaded.
  const recheck = !!verify && verify.status.state === 'renamed';
  return { me, profile, details: details || {}, reviews, jobs, stats, recheck, reportedReviews };
}

function openEditDialog({ profile, details, employer }) {
  // A verified person's new name has to be checked again: say so before saving.
  const verifiedPerson = employer && profile.verification === 'person';
  const n = ++seq;
  const id = (x) => `pe-${n}-${x}`;
  const f = {
    name: field({ id: id('name'), label: t(employer ? 'profile.edit.orgName' : 'profile.edit.fullName'),
                  value: details.full_name || profile.display_name || '', autocomplete: 'name' }),
    bio: field({ id: id('bio'), label: t('profile.edit.bio'), type: 'textarea', value: profile.bio || '',
                 placeholder: t(`profile.edit.bioPlaceholder.${employer ? 'employer' : 'worker'}`), maxLength: 1000, counter: true }),
    skills: field({ id: id('skills'), label: t('profile.edit.skills'), hint: t('profile.edit.skillsHint'),
                    value: profile.skills || '', placeholder: t('profile.edit.skillsPlaceholder') }),
    experience: field({ id: id('exp'), label: t('profile.edit.experience'), type: 'textarea', value: profile.experience || '',
                        placeholder: t('profile.edit.experiencePlaceholder'), maxLength: 2000, counter: true }),
    location: field({ id: id('loc'), label: t('profile.edit.location'), value: profile.location || '',
                      placeholder: t('profile.edit.locationPlaceholder') }),
    phone: field({ id: id('phone'), label: t('profile.edit.phone'), type: 'tel', value: details.phone || '',
                   placeholder: t('profile.edit.phonePlaceholder'), autocomplete: 'tel' }),
  };
  // The browser's own maxlength would cut pasted text silently; the checks below say why instead.
  for (const x of [f.bio, f.experience]) x.input.removeAttribute('maxlength');
  // A live region that is always there, so the warning is read out when it appears.
  const badgeWarning = verifiedPerson ? el('div', { attrs: { 'aria-live': 'polite' } }) : null;
  if (badgeWarning) {
    const savedName = details.full_name || profile.display_name || '';
    f.name.input.addEventListener('input', () => {
      const changed = !sameName(f.name.input.value, savedName);
      if (changed === !!badgeWarning.firstChild) return;
      mount(badgeWarning, changed ? el('p', { class: 'note profile-badge-warning' }, t('profile.edit.badgeWarning')) : null);
    });
  }
  const body = el('div', { class: 'stack' }, el('p', {}, t(`profile.edit.body.${employer ? 'employer' : 'worker'}`)),
    f.name.root, badgeWarning, ...Object.values(f).filter((x) => x !== f.name).map((x) => x.root));

  const msg = (e) => (e ? t(e.key, e.params) : null);
  function check() {
    const name = f.name.input.value.trim();
    f.name.setError(msg(v.fullName(name)));
    f.bio.setError(len(f.bio.input.value.trim()) > 1000
      ? t('profile.err.bioLong', { count: len(f.bio.input.value.trim()) - 1000 }) : null);
    f.skills.setError(msg(v.skillsList(f.skills.input.value)));
    f.experience.setError(len(f.experience.input.value.trim()) > 2000
      ? t('profile.err.experienceLong', { count: len(f.experience.input.value.trim()) - 2000 }) : null);
    f.location.setError(len(f.location.input.value.trim()) > 200 ? t('profile.err.locationLong') : null);
    f.phone.setError(msg(v.phone(f.phone.input.value)));
    return !focusFirstError(Object.values(f));
  }

  return openDialog({
    title: t('profile.edit.title'),
    body,
    confirmLabel: t('profile.edit.save'),
    onConfirm: async () => {
      if (!check()) {
        // The dialog's own message would move focus to its button; keep it on the field.
        setTimeout(() => focusFirstError(Object.values(f)), 0);
        return t('profile.err.fix');
      }
      const pub = {
        bio: f.bio.input.value.trim(), skills: normalSkills(f.skills.input.value),
        experience: f.experience.input.value.trim(), location: f.location.input.value.trim(),
      };
      const priv = { full_name: f.name.input.value.trim(), phone: f.phone.input.value.trim() };
      const pubChanged = Object.keys(pub).some((k) => (profile[k] || '') !== pub[k]);
      const privChanged = priv.full_name !== (details.full_name || '') || priv.phone !== (details.phone || '');
      try {
        if (pubChanged) Object.assign(profile, await updateProfile(pub));
        if (privChanged) Object.assign(details, await updatePrivateDetails(priv));
        return null;
      } catch (err) {
        const m = errorMessage(err, 'profile');
        return t(m.key === 'error.profile' ? 'profile.err.save' : m.key, m.params);
      }
    },
  });
}

export async function render({ signal }) {
  let data;
  try {
    data = await load(signal);
  } catch (err) {
    if (signal && signal.aborted) throw err;
    const m = errorMessage(err, 'generic');
    return el('section', { class: 'wrap screen' },
      empty({ title: t(err.status === 0 || err.status === 401 ? m.key : 'error.screen'), level: 1,
              action: { label: t('form.retry'), href: '#/me', retry: true } }));
  }
  const page = el('section', { class: 'wrap screen profile-page own-profile' });
  const n = ++seq;

  function section(key, title, ...content) {
    const hid = `pr-${n}-${key}`;
    return el('section', { class: `profile-${key}`, attrs: { 'aria-labelledby': hid } },
      el('h2', { attrs: { id: hid } }, title), ...content);
  }

  /** Report on each review of me (all written by someone else). */
  function reviewActions(me) {
    const reported = data.reportedReviews || new Set();
    return {
      me: me.id, admin: false, reported,
      onReport: async (r) => {
        const sent = await openReportDialog({ kind: 'review', targetId: r.id, alreadyReported: reported.has(r.id),
          subject: t('review.subject', { name: r.reviewer_name || t('profile.anonymous') }) });
        if (sent) { reported.add(r.id); toast(t('report.sent'), 'success'); }
      },
    };
  }

  function draw({ focusHeading = false } = {}) {
    const { me, profile, details, reviews, jobs, stats } = data;
    const employer = profile.role === 'employer';
    const name = profile.display_name || me.fullName || '';
    const facts = [t(`profile.role.${employer ? 'employer' : 'worker'}`),
                   profile.location ? String(profile.location) : '', memberSince(profile.created_at)].filter(Boolean);
    const editBtn = el('button', { class: 'btn btn-primary', attrs: { type: 'button' }, on: { click: () => edit() } },
      t('profile.editProfile'));
    const h1 = el('h1', { attrs: { tabindex: '-1' } }, name);
    const skills = skillTags(profile.skills, 15);
    const jobsList = employer
      ? section('jobs', t('profile.postedJobs'),
        jobs.length
          ? pagedList(jobs, (j) => el('p', { class: 'posted-job' },
            el('a', { attrs: { href: href('job', { id: j.id }) } }, j.title),
            j.status && j.status !== 'open' ? el('span', { class: 'badge' }, t(`job.status.${j.status}`)) : null))
          : el('div', { class: 'empty-inline' }, el('h3', {}, t('profile.noPostedJobs')),
            el('p', { class: 'muted' }, t('profile.noPostedJobsBody'))),
        routeAvailable('myJobs') ? el('p', {}, el('a', { attrs: { href: '#/my-jobs' } }, t('profile.manageJobs'))) : null)
      : null;
    const row = (label, value) => el('div', { class: 'detail-row' }, el('dt', {}, label),
      el('dd', { class: value ? '' : 'muted' }, value || t('profile.notSet')));
    mount(page, [
      // The new files are uploaded on #/verification, which takes none until verification opens.
      data.recheck ? el('div', { class: 'note profile-recheck' },
        el('p', {}, t('profile.recheck'), ' ', verificationOpen()
          ? el('a', { attrs: { href: href('verification') } }, t('profile.recheckLink')) : t('verify.closed')))
        : null,
      el('header', { class: 'profile-head' },
        avatar(name, profile.avatar_color, 72),
        el('div', { class: 'profile-titles' },
          h1,
          el('ul', { class: 'profile-facts muted' }, ...facts.map((x) => el('li', {}, x))),
          el('div', { class: 'profile-actions' }, editBtn,
            el('button', { class: 'btn', attrs: { type: 'button' }, on: { click: () => signOut() } }, t('nav.signOut'))))),
      statsList(stats),
      section('about', t('profile.about'),
        el('p', { class: profile.bio ? 'prewrap' : 'muted' }, profile.bio || t(`profile.emptyBio.${employer ? 'employer' : 'worker'}`))),
      section('skills', t('profile.skills'), skills || el('p', { class: 'muted' }, t('profile.emptySkills'))),
      section('experience', t('profile.experience'),
        el('p', { class: profile.experience ? 'prewrap' : 'muted' }, profile.experience || t('profile.emptyExperience'))),
      section('reviews', t('profile.reviews'),
        reviewsBlock(reviews, { emptyBody: t(`profile.emptyReviews.${employer ? 'employer' : 'worker'}`),
                                actions: reviewActions(me) })),
      jobsList,
      section('details', t('profile.details'),
        el('dl', { class: 'details-list' },
          row(t('profile.email'), me.email),
          row(t('profile.phone'), details.phone),
          row(t('profile.location'), profile.location)),
        el('p', { class: 'muted small' }, t('profile.detailsNote'))),
    ]);
    page.dataset.screenTitle = name;
    if (focusHeading) editBtn.focus();
  }

  async function edit() {
    const wasVerifiedPerson = data.profile.verification === 'person';
    const ok = await openEditDialog({ profile: data.profile, details: data.details, employer: data.profile.role === 'employer' });
    if (!ok) return;
    // The server computes the shown name from the full name: read both rows again.
    try {
      const [p] = await Promise.all([getProfile(data.me.id), loadMe()]);
      if (p) data.profile = p;
      data.me = getMe() || data.me;
      // The badge now waits for a new check of their ID.
      if (wasVerifiedPerson && p && p.verification !== 'person') data.recheck = true;
    } catch (err) { console.warn('could not reload the profile', err); }
    toast(t('profile.saved'), 'success');
    draw({ focusHeading: true });
  }

  draw();
  return page;
}
