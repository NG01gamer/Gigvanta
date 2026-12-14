// Blocks: one row per pair, with `deleted` meaning unblocked. The effect works
// both ways, but only my own rows are readable: whether someone blocked me is
// asked pair by pair (rpc/is_blocked) and kept for a few minutes.
import { rest, rpc, ApiError } from './http.js';
import { getSession } from './auth.js';
import { invalidateJobs } from './jobs.js';

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

const BLOCK_TTL = 5 * 60 * 1000;
const blockCache = new Map(); // `${me}:${other}` -> {blocked, at}

/** Forgets what is known about blocks (after blocking or unblocking someone). */
export function forgetBlocks() { blockCache.clear(); }

const isAbort = (err) => err && err.name === 'AbortError';

async function setBlocked(userId, blocked) {
  const id = me();
  // asUser: sent only with this account's token, even when another tab switches meanwhile.
  await rest('POST', 'blocked_users?on_conflict=blocker_id,blocked_id', {
    body: { blocker_id: id, blocked_id: userId, deleted: !blocked }, prefer: 'resolution=merge-duplicates,return=minimal',
    asUser: id,
  });
  // Their jobs come and go from lists, and chats open or close.
  forgetBlocks();
  invalidateJobs();
}

export const block = (userId) => setBlocked(userId, true);
export const unblock = (userId) => setBlocked(userId, false);

/** blockedUsers() -> ids of the people I blocked */
export async function blockedUsers({ signal } = {}) {
  const { data } = await rest('GET', 'blocked_users', {
    query: { select: 'blocked_id', blocker_id: `eq.${me()}`, deleted: 'is.false' }, signal,
  });
  return (Array.isArray(data) ? data : []).map((r) => r.blocked_id);
}

/** blockedPeople() -> [{id, name, color}] I blocked, the latest first ("Former member" names stay ''). */
export async function blockedPeople({ signal } = {}) {
  const { data } = await rest('GET', 'blocked_users', {
    query: { select: 'blocked_id,updated_at', blocker_id: `eq.${me()}`, deleted: 'is.false', order: 'updated_at.desc' },
    signal,
  });
  const ids = (Array.isArray(data) ? data : []).map((r) => r.blocked_id);
  if (!ids.length) return [];
  const { data: people } = await rest('GET', 'profiles', {
    query: { select: 'id,display_name,avatar_color', id: `in.(${ids.join(',')})` }, signal,
  });
  const byId = new Map((Array.isArray(people) ? people : []).map((p) => [p.id, p]));
  // A blocked person under 18 no longer has a readable profile; the blocker
  // still gets the name and colour (rpc/my_blocked_people, 20261228000600_abuse_followups.sql).
  if (ids.some((id) => !byId.has(id))) {
    let named = [];
    try { named = await rpc('my_blocked_people', {}, { signal }); } catch (err) {
      if (isAbort(err)) throw err;
    }
    for (const n of Array.isArray(named) ? named : []) {
      if (n && n.id && !byId.has(n.id) && n.display_name) byId.set(n.id, n);
    }
  }
  return ids.map((id) => {
    const p = byId.get(id);
    return { id, name: p ? p.display_name || '' : '', color: p ? p.avatar_color || null : null };
  });
}

/**
 * blockedEitherWay(myId, others) -> {blocked: Set of others blocked either way, mine: Set I blocked}.
 * A failed rpc counts as not blocked (the server still refuses what a block forbids).
 */
export async function blockedEitherWay(myId, others, { signal } = {}) {
  const mine = new Set(await blockedUsers({ signal }));
  const out = new Set();
  const now = Date.now();
  await Promise.all([...new Set(others)].map(async (o) => {
    if (o === myId) return;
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
