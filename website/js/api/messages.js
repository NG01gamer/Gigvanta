// Messages (UI §5.14): the inbox, one thread, sending, marking read, and
// starting a chat the way the app does (contact_check first, because the
// server's reason for refusing a new chat is in a header the browser can't read).
import { rest, rpc, ApiError } from './http.js';
import { getSession } from './auth.js';
import { blockedUsers } from './blocks.js';
import { myReportedIds } from './reports.js';

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

const inList = (ids) => `in.(${[...ids].join(',')})`;
const rows = (r) => (r && Array.isArray(r.data) ? r.data : []);
const isAbort = (err) => err && err.name === 'AbortError';

/** The pair as the server stores it: user_a < user_b (uuid order is the lower-case text order). */
export function orderedPair(x, y) {
  const a = String(x).toLowerCase();
  const b = String(y).toLowerCase();
  return a < b ? [a, b] : [b, a];
}

/** The other participant of a conversation. */
export const otherOf = (c, myId) => (c.user_a === myId ? c.user_b : c.user_a);

/** unreadCount() -> messages sent to me that I haven't read, in all my conversations. */
export async function unreadCount({ signal } = {}) {
  const { count } = await rest('GET', 'messages', {
    query: { select: 'id', read: 'eq.false', sender_id: `neq.${me()}`, limit: '0' }, count: true, signal,
  });
  return count || 0;
}

// Whether the other person blocked me can only be asked pair by pair
// (rpc/is_blocked); the answers are kept for a few minutes, because the inbox
// polls every 20 seconds.
const BLOCK_TTL = 5 * 60 * 1000;
const blockCache = new Map(); // `${me}:${other}` -> {blocked, at}

/** Forgets what is known about blocks (after blocking or unblocking someone). */
export function forgetBlocks() { blockCache.clear(); }

async function blockedEitherWay(myId, others, { signal } = {}) {
  const mine = new Set(await blockedUsers({ signal }));
  const out = new Set();
  const now = Date.now();
  await Promise.all(others.map(async (o) => {
    if (mine.has(o)) { out.add(o); return; }
    const key = `${myId}:${o}`;
    const hit = blockCache.get(key);
    let blocked;
    if (hit && now - hit.at < BLOCK_TTL) blocked = hit.blocked;
    else {
      try {
        blocked = (await rpc('is_blocked', { a: myId, b: o }, { signal })) === true;
        blockCache.set(key, { blocked, at: now });
      } catch (err) {
        if (isAbort(err)) throw err;
        blocked = false;
      }
    }
    if (blocked) out.add(o);
  }));
  return { blocked: out, mine };
}

async function peopleAndJobs(people, jobs, { signal } = {}) {
  const quiet = (p) => p.then(rows).catch((err) => { if (isAbort(err)) throw err; return []; });
  const [ps, js] = await Promise.all([
    people.size ? quiet(rest('GET', 'profiles', {
      query: { select: 'id,display_name,avatar_color,role', id: inList(people) }, signal })) : [],
    jobs.size ? quiet(rest('GET', 'jobs', { query: { select: 'id,title', id: inList(jobs) }, signal })) : [],
  ]);
  return { people: new Map(ps.map((p) => [p.id, p])), jobs: new Map(js.map((j) => [j.id, j])) };
}

/**
 * inbox() -> [{conversation, other: Profile|null, job?: {id,title}, last?: Message, unread}]
 * newest first. Conversations with someone blocked either way are left out; how
 * many were left out for my own blocks is in the list's `hiddenByMyBlocks`.
 * Messages I reported are never the preview.
 */
export async function inbox({ signal } = {}) {
  const myId = me();
  const [convs, unreadRows, reported] = await Promise.all([
    rest('GET', 'conversations', {
      query: { select: '*,messages(id,body,sender_id,created_at,read)', 'messages.order': 'created_at.desc',
               'messages.limit': '5', order: 'last_message_at.desc.nullslast,created_at.desc', limit: '500' },
      signal }).then(rows),
    rest('GET', 'messages', { query: { select: 'conversation_id', read: 'eq.false', sender_id: `neq.${myId}`,
                                       limit: '1000' }, signal }).then(rows),
    myReportedIds('message', { signal }).catch((err) => { if (isAbort(err)) throw err; return new Set(); }),
  ]);
  const unread = new Map();
  for (const r of unreadRows) unread.set(r.conversation_id, (unread.get(r.conversation_id) || 0) + 1);
  const others = [...new Set(convs.map((c) => otherOf(c, myId)))];
  const { blocked, mine } = await blockedEitherWay(myId, others, { signal });
  const shown = convs.filter((c) => !blocked.has(otherOf(c, myId)));
  const { people, jobs } = await peopleAndJobs(new Set(shown.map((c) => otherOf(c, myId))),
                                               new Set(shown.map((c) => c.job_id).filter(Boolean)), { signal });
  const out = shown.map((c) => {
    const { messages, ...conversation } = c;
    const last = (Array.isArray(messages) ? messages : []).find((m) => !reported.has(m.id)) || null;
    return { conversation, other: people.get(otherOf(c, myId)) || null,
             job: c.job_id ? jobs.get(c.job_id) || null : null, last, unread: unread.get(c.id) || 0 };
  });
  out.hiddenByMyBlocks = convs.filter((c) => mine.has(otherOf(c, myId))).length;
  return out;
}

/**
 * conversation(id) -> {conversation, other, job, blocked} | null (not mine or gone).
 * blocked: one of the two has blocked the other (nothing new can be sent).
 */
export async function conversation(id, { signal } = {}) {
  const myId = me();
  const c = rows(await rest('GET', 'conversations', { query: { select: '*', id: `eq.${id}` }, signal }))[0];
  if (!c) return null;
  const other = otherOf(c, myId);
  const [{ people, jobs }, blocked] = await Promise.all([
    peopleAndJobs(new Set([other]), new Set(c.job_id ? [c.job_id] : []), { signal }),
    rpc('is_blocked', { a: myId, b: other }, { signal }).then((v) => v === true)
      .catch((err) => { if (isAbort(err)) throw err; return false; }),
  ]);
  return { conversation: c, other: people.get(other) || null, job: c.job_id ? jobs.get(c.job_id) || null : null, blocked };
}

/** thread(convId, {after?}) -> Message[] oldest first; `after` (a created_at) gives that moment and later. */
export async function thread(convId, { after, signal } = {}) {
  const query = { select: '*', conversation_id: `eq.${convId}`, order: 'created_at.asc,id.asc', limit: '1000' };
  if (after) query.created_at = `gte.${after}`;
  return rows(await rest('GET', 'messages', { query, signal }));
}

/** send(convId, body) -> the stored Message. A refusal is thrown (the caller keeps the text). */
export async function send(convId, body) {
  me();
  const { data } = await rest('POST', 'messages', {
    body: { conversation_id: convId, body }, prefer: 'return=representation' });
  return Array.isArray(data) ? data[0] : data;
}

/** markRead(convId): their messages, and the "New message" notifications of this chat. */
export async function markRead(convId) {
  const myId = me();
  await Promise.all([
    rest('PATCH', 'messages', { query: { conversation_id: `eq.${convId}`, sender_id: `neq.${myId}`, read: 'eq.false' },
                                body: { read: true }, prefer: 'return=minimal' }),
    rest('PATCH', 'notifications', { query: { user_id: `eq.${myId}`, kind: 'eq.message', link_id: `eq.${convId}`,
                                              read: 'eq.false' }, body: { read: true }, prefer: 'return=minimal' }),
  ]);
}

async function findConversation(a, b, jobId) {
  const { data } = await rest('GET', 'conversations', {
    query: { select: 'id', user_a: `eq.${a}`, user_b: `eq.${b}`, job_id: jobId ? `eq.${jobId}` : 'is.null' } });
  return Array.isArray(data) && data[0] ? data[0].id : null;
}

/** contact_check -> {refusalKey} or null when it lets the chat start. */
async function contactCheck(otherId) {
  try {
    const r = await rpc('contact_check', { p_other: otherId });
    return r && r.refusal ? { refusalKey: `refusal.${r.refusal}` } : null;
  } catch (err) {
    if (err && err.status === 429) return { refusalKey: 'refusal.contact_rate_limit' };
    throw err;
  }
}

/**
 * openConversation(otherId, jobId | null) -> {conversationId} | {refusalKey}
 * 1. an existing conversation for the pair (and job) is used as it is;
 * 2. else rpc/contact_check says whether this chat may start;
 * 3. then it is made. A 403 (body []) asks contact_check once more for the
 *    reason; a 409 means it was made meanwhile, so it is looked up again.
 */
export async function openConversation(otherId, jobId = null) {
  const myId = me();
  const [a, b] = orderedPair(myId, otherId);
  const found = await findConversation(a, b, jobId);
  if (found) return { conversationId: found };
  const refused = await contactCheck(otherId);
  if (refused) return refused;
  try {
    const { data } = await rest('POST', 'conversations', {
      body: { user_a: a, user_b: b, job_id: jobId || null }, prefer: 'return=representation' });
    const row = Array.isArray(data) ? data[0] : data;
    if (row && row.id) return { conversationId: row.id };
    const again = await findConversation(a, b, jobId);
    return again ? { conversationId: again } : { refusalKey: 'error.conversation' };
  } catch (err) {
    if (err && err.status === 409) {
      const again = await findConversation(a, b, jobId);
      if (again) return { conversationId: again };
      return { refusalKey: 'error.conversation' };
    }
    if (err && err.status === 403) {
      let why = null;
      try { why = await contactCheck(otherId); } catch { why = null; }
      return why || { refusalKey: 'error.conversation' };
    }
    throw err;
  }
}
