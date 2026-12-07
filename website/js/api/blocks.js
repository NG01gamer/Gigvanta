// Blocks: one row per pair, with `deleted` meaning unblocked.
import { rest, ApiError } from './http.js';
import { getSession } from './auth.js';

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

async function setBlocked(userId, blocked) {
  await rest('POST', 'blocked_users?on_conflict=blocker_id,blocked_id', {
    body: { blocker_id: me(), blocked_id: userId, deleted: !blocked }, prefer: 'resolution=merge-duplicates,return=minimal',
  });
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
