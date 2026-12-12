// The moderator page's calls: the verification queue, a logged look at someone's
// ID files, deciding a request, the report queue and the decision log, and the
// admins' own (editing or deleting other people's jobs, posts, comments and reviews,
// limiting an account, naming moderators; docs/web/server-reference.md §4). The
// server checks every call against its lists of moderators and admins; nothing
// here decides who may do what.
//
// ID files: each look is put on record (rpc/mod_open_document) before any file is
// signed. A file is fetched as bytes and typed only by what those bytes are
// (JPEG, PNG or PDF), never by the type its uploader declared, because a blob URL
// runs with this site's origin. Anything else is never turned into a URL.
//
// Deciding: the decision is recorded first. Only once it stands are the files
// deleted, so a refused or failed decision never leaves a request without them;
// if deleting fails, the database's daily clean-up removes them within a day.
import { rest, rpc, storageList, storageRemove, storageSign, storageFetch } from './http.js';
import { getSession } from './auth.js';
import { sniffType } from '../core/fileCheck.js';
import { BUCKET, SLOTS, slotOf } from './verification.js';

const asMe = () => {
  const s = getSession();
  return s ? { asUser: s.user.id } : {};
};
const orNull = (s) => {
  const v = String(s ?? '').trim();
  return v || null;
};

/** amIModerator() -> boolean. Signed out, or when the server can't say, false. */
export async function amIModerator({ signal } = {}) {
  if (!getSession()) return false;
  try {
    return (await rpc('am_i_moderator', {}, { ...asMe(), signal })) === true;
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return false;
  }
}

/** amIAdmin() -> boolean: one of Gigvanta's admins. Signed out, or when the server can't say, false. */
export async function amIAdmin({ signal } = {}) {
  if (!getSession()) return false;
  try {
    return (await rpc('am_i_admin', {}, { ...asMe(), signal })) === true;
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return false;
  }
}

/** verificationQueue() -> {requests, overdueDocuments}: waiting requests, oldest first. */
export async function verificationQueue({ signal } = {}) {
  const data = await rpc('mod_verification_queue', {}, { ...asMe(), signal });
  return {
    requests: data && Array.isArray(data.requests) ? data.requests : [],
    overdueDocuments: Math.max(0, Number(data && data.overdue_documents) || 0),
  };
}

/**
 * openDocuments(userId) -> [{name, slot, kind: 'image'|'pdf'|'refused', type, url}].
 * The look is logged first (a refusal stops here). Each file is signed for 60 s
 * and fetched as bytes; a JPEG or PNG becomes an image URL and a PDF a URL to
 * download, each typed by its bytes. Anything else is 'refused' with no URL.
 * The caller revokes the URLs when it is done with them.
 */
export async function openDocuments(userId, { signal } = {}) {
  const opts = { ...asMe(), signal };
  await rpc('mod_open_document', { p_user: userId }, opts);
  const names = (await storageList(BUCKET, userId, opts))
    .filter((n) => slotOf(n))
    .sort((a, b) => SLOTS.indexOf(slotOf(a)) - SLOTS.indexOf(slotOf(b)));
  const out = [];
  for (const name of names) {
    const signed = await storageSign(BUCKET, `${userId}/${name}`, 60, opts);
    const bytes = await storageFetch(signed, { signal });
    const type = sniffType(new Uint8Array(bytes, 0, Math.min(bytes.byteLength, 16)));
    const slot = slotOf(name);
    if (!type) {
      out.push({ name, slot, kind: 'refused', type: null, url: null });
      continue;
    }
    const url = URL.createObjectURL(new Blob([bytes], { type }));
    out.push({ name, slot, kind: type === 'application/pdf' ? 'pdf' : 'image', type, url });
  }
  return out;
}

/**
 * decideVerification(userId, 'verify'|'reject', {reason, legalName, adultConfirmed})
 *   -> {state, documentsDeleted}.
 * A refused decision throws and deletes nothing. Once it is recorded, the files
 * are deleted and the server is told; if either fails, documentsDeleted is false
 * and the decision still stands.
 */
export async function decideVerification(userId, decision, { reason, legalName, adultConfirmed } = {}) {
  const opts = asMe();
  const verify = decision === 'verify';
  const state = await rpc('mod_decide_verification', {
    p_user: userId,
    p_decision: decision,
    p_reason: verify ? null : orNull(reason),
    p_legal_name: verify ? orNull(legalName) : null,
    p_adult_confirmed: verify && adultConfirmed === true,
  }, opts);
  let documentsDeleted = true;
  try {
    const names = await storageList(BUCKET, userId, opts);
    if (names.length) await storageRemove(BUCKET, names.map((n) => `${userId}/${n}`), opts);
    await rpc('mod_documents_deleted', { p_user: userId }, opts);
  } catch (err) {
    console.warn('the ID files could not be deleted yet', err);
    documentsDeleted = false;
  }
  return { state, documentsDeleted };
}

/** reportQueue() -> the open reports, most recently reported first, each with own_case. */
export async function reportQueue({ signal } = {}) {
  const data = await rpc('mod_report_queue', {}, { ...asMe(), signal });
  return Array.isArray(data) ? data : [];
}

/** resolveReport(kind, id, 'restore'|'uphold', note) */
export async function resolveReport(kind, id, decision, note) {
  await rpc('mod_resolve_report', { p_target_kind: kind, p_target_id: id, p_decision: decision, p_note: orNull(note) },
            asMe());
}

/** recentLog() -> the newest 50 decisions and looks, newest first. */
export async function recentLog({ signal } = {}) {
  const data = await rpc('mod_log', { p_limit: 50 }, { ...asMe(), signal });
  return Array.isArray(data) ? data : [];
}

/**
 * logNames(rows) -> Map(user id -> display name) for the log rows about a person
 * (verifications, looks at ID files, reports about an account). Names that
 * can't be read are left out.
 */
export async function logNames(rows, { signal } = {}) {
  const ids = [...new Set(rows.filter((r) => r.target_kind === 'verification' || r.target_kind === 'user')
    .map((r) => r.target_id).filter((id) => /^[0-9a-f-]{36}$/i.test(String(id))))];
  const out = new Map();
  if (!ids.length) return out;
  const { data } = await rest('GET', 'profiles', { query: { select: 'id,display_name', id: `in.(${ids.join(',')})` }, signal });
  for (const p of Array.isArray(data) ? data : []) out.set(p.id, p.display_name);
  return out;
}

// ---------------------------------------------------------------------------
// Admins (docs/web/server-reference.md §4, admin_*). Each call goes as the account
// signed in when it started; a reason is optional and goes to the person it
// concerns and to the log.
// ---------------------------------------------------------------------------

/** adminUpdateJob(id, patch, reason) -> the job as saved. Only the fields in patch change. */
export async function adminUpdateJob(id, patch, reason) {
  return rpc('admin_update_job', { p_job: id, p_patch: patch, p_reason: orNull(reason) }, asMe());
}

/** adminDeleteJob(id, reason): deleted, or a refusal (work_under_way, job_hidden_locked, …) is thrown. */
export async function adminDeleteJob(id, reason) {
  await rpc('admin_delete_job', { p_job: id, p_reason: orNull(reason) }, asMe());
}

/** adminDeletePost(id, reason): the post is deleted for good and its author told. */
export async function adminDeletePost(id, reason) {
  await rpc('admin_delete_post', { p_post: id, p_reason: orNull(reason) }, asMe());
}

/** adminDeleteComment(id, reason): the comment is deleted for good and its author told. */
export async function adminDeleteComment(id, reason) {
  await rpc('admin_delete_comment', { p_comment: id, p_reason: orNull(reason) }, asMe());
}

/** adminDeleteReview(id, reason): the review is removed for good (shown to nobody) and its writer told. */
export async function adminDeleteReview(id, reason) {
  await rpc('admin_delete_review', { p_review: id, p_reason: orNull(reason) }, asMe());
}

/** adminSetRestricted(userId, on, reason) -> boolean: whether the account can't message under-18s now. */
export async function adminSetRestricted(userId, on, reason) {
  return (await rpc('admin_set_restricted', { p_user: userId, p_on: on === true, p_reason: orNull(reason) }, asMe())) === true;
}

/** adminModerators() -> [{user_id, display_name, role, is_admin, note, created_at}], admins first. */
export async function adminModerators({ signal } = {}) {
  const data = await rpc('admin_list_moderators', {}, { ...asMe(), signal });
  return Array.isArray(data) ? data : [];
}

/** adminAddModerator(userId) -> 'added' | 'already' | 'admin'. */
export async function adminAddModerator(userId) {
  return rpc('admin_add_moderator', { p_user: userId }, asMe());
}

/** adminRemoveModerator(userId) -> 'removed' | 'not_moderator'. */
export async function adminRemoveModerator(userId) {
  return rpc('admin_remove_moderator', { p_user: userId }, asMe());
}

/** The shortest search the server takes (an account id is always fine). */
export const FIND_MIN = 2;

/**
 * adminFindUsers(query) -> [{id, display_name, role, created_at, is_moderator, is_admin, restricted}]:
 * at most 20, by the name everyone sees or by the account id. Never private details.
 */
export async function adminFindUsers(query, { signal } = {}) {
  const data = await rpc('admin_find_users', { p_query: String(query ?? '').trim() }, { ...asMe(), signal });
  return Array.isArray(data) ? data : [];
}

/** The business register's page for an IČO (8 digits), or null. */
export function aresLink(ico) {
  const v = String(ico ?? '');
  return /^\d{8}$/.test(v) ? `https://ares.gov.cz/ekonomicke-subjekty?ico=${v}` : null;
}

/** The website as a link target only when it is a plain http(s) address, else null. */
export function safeWebsite(url) {
  const v = typeof url === 'string' ? url : '';
  if (!/^https?:\/\/[^\s]+$/i.test(v)) return null;
  try {
    const u = new URL(v);
    return u.protocol === 'http:' || u.protocol === 'https:' ? v : null;
  } catch {
    return null;
  }
}
