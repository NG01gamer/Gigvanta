// Messages (M2). The unread counter for the navigation; the inbox, threads and
// sending come with the Messages screen.
import { rest, ApiError } from './http.js';
import { getSession } from './auth.js';

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

/** unreadCount() -> messages sent to me that I haven't read, in all my conversations. */
export async function unreadCount({ signal } = {}) {
  const { count } = await rest('GET', 'messages', {
    query: { select: 'id', read: 'eq.false', sender_id: `neq.${me()}`, limit: '0' }, count: true, signal,
  });
  return count || 0;
}
