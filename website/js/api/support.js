// Private customer support (docs/web/server-reference.md §4, 20261229000200_support.sql).
// Anyone sends a request; it is kept where only Gigvanta's admins (and moderators,
// for safety questions) can read it. The checks here only help the form: the
// server decides.
import { rpc } from './http.js';
import { getSession } from './auth.js';

/** The topics in the order the form shows them. */
export const SUPPORT_TOPICS = ['account', 'privacy', 'safety', 'verification', 'other'];
export const SUPPORT_MIN = 20;
export const SUPPORT_MAX = 4000;
export const SUPPORT_EMAIL_MAX = 254;

const asMe = () => {
  const s = getSession();
  return s ? { asUser: s.user.id } : {};
};

/**
 * supportProblem({topic, message, email, signedIn}) -> null, or {field, key} for
 * the first thing the server would refuse (the same hints: support_topic, …).
 */
export function supportProblem({ topic, message, email, signedIn }) {
  if (!SUPPORT_TOPICS.includes(topic)) return { field: 'topic', key: 'refusal.support_topic' };
  const m = String(message ?? '').trim();
  if (m.length < SUPPORT_MIN) return { field: 'message', key: 'refusal.support_message_short' };
  if (m.length > SUPPORT_MAX) return { field: 'message', key: 'refusal.support_message_long' };
  if (!signedIn) {
    const e = String(email ?? '').trim();
    if (!e || e.length > SUPPORT_EMAIL_MAX || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e)) {
      return { field: 'email', key: 'refusal.support_email' };
    }
  }
  return null;
}

/**
 * sendSupport({topic, message, email?, captchaToken?, lang?, website?}) -> {ok, id?}.
 * Signed in, the request belongs to the account (the email is not sent); signed out,
 * the email and the bot-check token go with it. `website` is the hidden field.
 */
export async function sendSupport({ topic, message, email, captchaToken, lang, website }) {
  const signedIn = !!getSession();
  return rpc('submit_support_request', {
    p_topic: topic,
    p_message: String(message ?? '').trim(),
    p_email: signedIn ? null : String(email ?? '').trim(),
    p_captcha: signedIn ? null : captchaToken || null,
    p_lang: lang === 'cs' || lang === 'en' ? lang : null,
    p_website: website ? String(website) : null,
  }, asMe());
}

/** mySupportRequests() -> the signed-in person's requests, newest first, with the replies. */
export async function mySupportRequests({ signal } = {}) {
  const data = await rpc('my_support_requests', {}, { ...asMe(), signal });
  return Array.isArray(data) ? data : [];
}

/** How many requests the staff list shows at a time (mod_support_queue). */
export const SUPPORT_PAGE = 200;

/**
 * supportQueue(state, {offset}) -> requests for staff: 'new' by topic and account age, 'done'
 * newest first; SUPPORT_PAGE from `offset` on, each row with queue_total (all of them).
 */
export async function supportQueue(state = 'new', { signal, offset = 0 } = {}) {
  const from = Math.max(0, Math.floor(Number(offset) || 0));
  const data = await rpc('mod_support_queue', { p_state: state === 'done' ? 'done' : 'new', p_offset: from },
                         { ...asMe(), signal });
  return Array.isArray(data) ? data : [];
}

/** replySupport(id, body): an in-app notice to a signed-in sender (else hint support_no_account). */
export async function replySupport(id, body) {
  return rpc('mod_support_reply', { p_request: id, p_body: String(body ?? '').trim() }, asMe());
}

/** markSupportDone(id, done = true): done, or new again. */
export async function markSupportDone(id, done = true) {
  return rpc('mod_support_done', { p_request: id, p_done: !!done }, asMe());
}

/** mailtoFor(email, subject) -> a mailto: link to answer a signed-out sender from staff's own mail. */
export function mailtoFor(email, subject) {
  return `mailto:${encodeURIComponent(String(email ?? '').trim()).replace(/%40/g, '@')}?subject=${encodeURIComponent(subject)}`;
}
