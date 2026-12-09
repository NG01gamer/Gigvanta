// Which emails an account gets. One row per account in email_settings, written
// only by its owner; no row means every group is on. A stop link from an email
// turns groups off without signing in (rpc/email_unsubscribe, signed token).
import { rest, rpc, ApiError } from './http.js';

export const GROUPS = ['applications', 'messages', 'account'];
const VALUES = ['on', 'off'];

/** getEmailSettings({signal}) -> {applications, messages, account}, each 'on' or 'off' */
export async function getEmailSettings({ signal } = {}) {
  const { data } = await rest('GET', 'email_settings', { query: { select: GROUPS.join(',') }, signal });
  const row = Array.isArray(data) && data[0] ? data[0] : {};
  return Object.fromEntries(GROUPS.map((g) => [g, row[g] === 'off' ? 'off' : 'on']));
}

/**
 * setEmailSetting('messages', 'off', {asUser?}) -> saves that one group (the row is
 * made on the first change; the server fills in the account).
 * asUser: sent only with this account's token.
 */
export async function setEmailSetting(group, value, { asUser } = {}) {
  if (!GROUPS.includes(group) || !VALUES.includes(value)) {
    throw new ApiError({ status: 400, message: 'unknown email setting' });
  }
  await rest('POST', 'email_settings?on_conflict=user_id', {
    body: { [group]: value }, prefer: 'resolution=merge-duplicates,return=minimal', asUser,
  });
}

/** stopEmails(token, 'messages' | … | 'all') -> {group}. Always as nobody: the link is the proof. */
export async function stopEmails(token, group) {
  return rpc('email_unsubscribe', { p_token: token, p_group: group }, { auth: false });
}

// Domains that can never receive mail (RFC 2606, RFC 6761); the server skips them too.
const RESERVED = /(^|\.)(example\.(com|net|org)|example|test|invalid|localhost)$/;

/** True for an address no email can reach (example.com, *.test, localhost, …). */
export function isReservedAddress(email) {
  const s = String(email || '').trim().toLowerCase();
  const i = s.lastIndexOf('@');
  if (i < 0) return true;
  return RESERVED.test(s.slice(i + 1));
}
