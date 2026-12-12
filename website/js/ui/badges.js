// The employer's verification badge and the status badge (a dot plus the word,
// so colour is never the only cue).
import { el } from '../core/dom.js';
import { t } from '../core/i18n.js';

const APP = ['pending', 'accepted', 'in_progress', 'completed', 'rejected', 'withdrawn', 'cancelled'];
const JOB = ['open', 'closed', 'draft'];

/**
 * verificationBadge(kind, companyName?, {explain = 'text'|'tooltip', describeId?}) -> Node.
 * kind 'company' | 'person' (the server's profiles.verification, or public_jobs.employer_verification);
 * anything else reads "Not verified yet".
 * The explanation is visible text in detail views. On cards it is a tooltip on
 * hover and, so the badge adds no Tab stop per card, a hidden text with the id
 * `describeId` that the card's link names in aria-describedby.
 */
export function verificationBadge(kind, companyName, { explain = 'text', describeId = null } = {}) {
  if (kind === 'company') {
    const name = String(companyName || '').trim();
    return el('span', { class: 'badge badge-verified' },
      name ? t('verify.badge.company', { name }) : t('verify.badge.companyNoName'));
  }
  if (kind === 'person') return el('span', { class: 'badge badge-verified' }, t('verify.badge.person'));
  const why = t('verify.badge.unverifiedWhy');
  if (explain === 'tooltip') {
    return el('span', { class: 'badge-wrap' },
      el('span', { class: 'badge badge-unverified' }, t('verify.badge.unverified')),
      el('span', { class: 'tip', attrs: { 'aria-hidden': 'true' } }, why),
      describeId ? el('span', { class: 'visually-hidden', attrs: { id: describeId } },
        `${t('verify.badge.unverified')}. ${why}`) : null);
  }
  return el('span', { class: 'badge-block' },
    el('span', { class: 'badge badge-unverified' }, t('verify.badge.unverified')),
    el('span', { class: 'muted small' }, why));
}

/** statusBadge('accepted') -> a dot and "Accepted". Takes application and job states. */
export function statusBadge(status) {
  const key = APP.includes(status) ? `app_status.${status}` : JOB.includes(status) ? `job.status.${status}` : null;
  return el('span', { class: `status status-${String(status).replace(/[^a-z_]/g, '')}` },
    el('span', { class: 'status-dot', attrs: { 'aria-hidden': 'true' } }),
    key ? t(key) : String(status || ''));
}
