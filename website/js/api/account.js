// The account itself: download my data and delete my account (ui-reference §5.22, server-reference §4).
import { rpc, ApiError } from './http.js';
import { getSession, signOut } from './auth.js';

/**
 * The session to act as, or a 401 "signed out" before anything is sent. With
 * userId, only that account will do: a dialog opened for one account never acts
 * as another one signed in meanwhile (in another tab).
 */
function mustBeSignedIn(userId) {
  const s = getSession();
  if (!s || (userId && s.user.id !== userId)) throw new ApiError({ status: 401, message: 'signed out' });
  return s;
}

/**
 * exportMyData({userId?}) -> the object rpc/export_my_data builds (format "gigvanta-export-1").
 * userId: the account the person means; refused (401) when another one is signed in,
 * also when that happens while the request is on its way.
 */
export async function exportMyData({ userId } = {}) {
  const me = mustBeSignedIn(userId).user.id;
  return rpc('export_my_data', {}, { asUser: me });
}

/** The download's name: gigvanta-data-<yyyy-mm-dd>.json, the date in Prague. */
export function exportFileName(now = new Date()) {
  const day = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Prague', year: 'numeric', month: '2-digit', day: '2-digit' })
    .format(now);
  return `gigvanta-data-${day}.json`;
}

const ANSWERS = ['deleted', 'wrong_password', 'too_many_attempts', 'password_changed_recently'];

/**
 * deleteMyAccount(password, {userId?}) -> 'deleted' | 'wrong_password' | 'too_many_attempts' | 'password_changed_recently'.
 * userId: the account the person means; refused (401) when another one is signed in now.
 * On 'deleted' this browser signs out (every tab), unless another account was
 * signed in meanwhile: that one stays.
 */
export async function deleteMyAccount(password, { userId } = {}) {
  const me = mustBeSignedIn(userId).user.id;
  // asUser: a token refreshed or retried on the way is checked to be this account's too.
  const answer = await rpc('delete_my_account', { p_password: String(password) }, { asUser: me });
  if (!ANSWERS.includes(answer)) throw new ApiError({ status: 500, message: `unexpected answer ${answer}` });
  if (answer === 'deleted') {
    const now = getSession();
    if (!now || now.user.id === me) await signOut();
  }
  return answer;
}
