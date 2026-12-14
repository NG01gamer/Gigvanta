// Notifications: the server writes them (in English); the owner reads them and
// may only change `read`. The facts that make the text in the reader's language
// (the current name of the person and the job title) are loaded alongside.
import { rest, rpc, ApiError } from './http.js';
import { getSession } from './auth.js';

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

/** list({limit = 50, before?}) -> newest first; `before` is a created_at to page from. */
export async function list({ limit = 50, before, signal } = {}) {
  const query = { select: '*', user_id: `eq.${me()}`, order: 'created_at.desc,id.desc', limit: String(limit) };
  if (before) query.created_at = `lt.${before}`;
  const { data } = await rest('GET', 'notifications', { query, signal });
  return Array.isArray(data) ? data : [];
}

/** unreadCount() -> number */
export async function unreadCount({ signal } = {}) {
  const { count } = await rest('GET', 'notifications', {
    query: { select: 'id', user_id: `eq.${me()}`, read: 'eq.false', limit: '0' }, count: true, signal,
  });
  return count || 0;
}

export async function markRead(id) {
  await rest('PATCH', 'notifications', { query: { id: `eq.${id}`, read: 'eq.false' }, body: { read: true },
                                         prefer: 'return=minimal' });
}

export async function markAllRead(userId = me()) {
  await rest('PATCH', 'notifications', { query: { user_id: `eq.${userId}`, read: 'eq.false' }, body: { read: true },
                                         prefer: 'return=minimal' });
}

// Kinds whose link_id is a job.
const JOB_KINDS = new Set(['application', 'application_withdrawn', 'application_status', 'job', 'job_closed',
                           'job_hidden', 'job_age_rules', 'review']);

const inList = (ids) => `in.(${[...ids].join(',')})`;

/**
 * loadFacts(rows) -> Map(notification id -> {actorName?, jobTitle?}).
 * A person or job that can't be read is left out (the text then falls back to
 * the server's own words).
 */
export async function loadFacts(rows, { signal } = {}) {
  const actorIds = new Set(rows.map((n) => n.actor_id).filter(Boolean));
  const jobIds = new Set(rows.filter((n) => JOB_KINDS.has(n.kind) && n.link_id).map((n) => n.link_id));
  const quiet = (p) => p.then((r) => (Array.isArray(r.data) ? r.data : [])).catch((err) => {
    if (err && err.name === 'AbortError') throw err;
    return [];
  });
  const [people, jobs] = await Promise.all([
    actorIds.size ? quiet(rest('GET', 'profiles', { query: { select: 'id,display_name', id: inList(actorIds) }, signal })) : [],
    jobIds.size ? quiet(rest('GET', 'jobs', { query: { select: 'id,title', id: inList(jobIds) }, signal })) : [],
  ]);
  const names = new Map(people.map((p) => [p.id, p.display_name]));
  // Someone whose profile the reader can't see (under 18) is still named by
  // the notices about them (rpc/notification_actors, 20261228000600_abuse_followups.sql).
  const unnamed = [...actorIds].filter((id) => !names.get(id));
  if (unnamed.length) {
    for (const a of await quiet(rpc('notification_actors', { p_ids: unnamed }, { signal }).then((data) => ({ data })))) {
      if (a && a.id && a.display_name) names.set(a.id, a.display_name);
    }
  }
  const titles = new Map(jobs.map((j) => [j.id, j.title]));
  const out = new Map();
  for (const n of rows) {
    const f = {};
    if (n.actor_id && names.get(n.actor_id)) f.actorName = names.get(n.actor_id);
    if (JOB_KINDS.has(n.kind) && titles.get(n.link_id)) f.jobTitle = titles.get(n.link_id);
    out.set(n.id, f);
  }
  return out;
}
