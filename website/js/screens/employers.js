// For employers (#/employers): what Gigvanta offers someone hiring students and
// young people, how posting works, what it costs, the rules for jobs open to
// under-18s, the review of a new employer's first listing and verification,
// with a Post a job button (signed out, it opens the employer sign-up). Only
// what the site does today: no figures, quotes or promises.
import { el } from '../core/dom.js';
import { t, tList } from '../core/i18n.js';
import { href } from '../core/router.js';
import { verificationOpen } from '../config.js';
import { isConfigured } from '../api/http.js';
import { loadVerificationOpen } from '../api/verification.js';

const STEPS = ['account', 'post', 'review', 'hire'];
const SECTIONS = ['cost', 'safety', 'listing'];

const paras = (key) => tList(key).map((p) => el('p', {}, p));

function part(id, ...body) {
  return el('section', { class: 'doc-sec', attrs: { id: `employers-${id}`, 'aria-labelledby': `employers-${id}-h` } },
    el('h2', { attrs: { id: `employers-${id}-h` } }, t(`employers.${id}.title`)), ...body);
}

function postButton() {
  return el('a', { class: 'btn btn-primary', attrs: { href: href('postJob') } }, t('employers.post'));
}

export async function render({ signal } = {}) {
  // Signed out, nothing has asked the server yet whether verification is open.
  if (isConfigured()) await loadVerificationOpen({ signal });
  return el('article', { class: 'wrap screen doc employers' },
    el('h1', { attrs: { tabindex: '-1' } }, t('employers.title')),
    el('p', { class: 'lede' }, t('employers.lede')),
    el('p', { class: 'employers-cta' }, postButton()),
    part('how',
      el('ol', { class: 'employers-steps' },
        ...STEPS.map((s) => el('li', {}, el('strong', {}, t(`employers.how.${s}.title`)), ' ', t(`employers.how.${s}.body`))))),
    ...SECTIONS.map((s) => part(s, ...paras(`employers.${s}.body`))),
    part('verify', ...paras('employers.verify.body'),
      verificationOpen() ? null : el('p', { class: 'note' }, t('employers.verify.soon'))),
    part('questions', el('p', {}, t('employers.questions.body'), ' ',
      el('a', { attrs: { href: href('support', {}, { topic: 'verification' }) } }, t('employers.questions.support')), ' ',
      t('employers.questions.guide'), ' ',
      el('a', { attrs: { href: href('guide') } }, t('employers.questions.guideLink')))),
    el('p', { class: 'employers-cta' }, postButton()));
}
