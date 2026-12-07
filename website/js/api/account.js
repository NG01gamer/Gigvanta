// The account itself: download my data and delete my account (UI §5.22, SC §4).
import { rpc, ApiError } from './http.js';
import { getSession, signOut } from './auth.js';

function mustBeSignedIn() {
  if (!getSession()) throw new ApiError({ status: 401, message: 'signed out' });
}

/** exportMyData() -> the object rpc/export_my_data builds (format "gigvanta-export-1"). */
export async function exportMyData() {
  mustBeSignedIn();
  return rpc('export_my_data', {});
}

/** The download's name: gigvanta-data-<yyyy-mm-dd>.json, the date in Prague. */
export function exportFileName(now = new Date()) {
  const day = new Intl.DateTimeFormat('en-CA', { timeZone: 'Europe/Prague', year: 'numeric', month: '2-digit', day: '2-digit' })
    .format(now);
  return `gigvanta-data-${day}.json`;
}

const ANSWERS = ['deleted', 'wrong_password', 'too_many_attempts', 'password_changed_recently'];

/**
 * deleteMyAccount(password) -> 'deleted' | 'wrong_password' | 'too_many_attempts' | 'password_changed_recently'.
 * On 'deleted' this browser signs out (every tab).
 */
export async function deleteMyAccount(password) {
  mustBeSignedIn();
  const answer = await rpc('delete_my_account', { p_password: String(password) });
  if (!ANSWERS.includes(answer)) throw new ApiError({ status: 500, message: `unexpected answer ${answer}` });
  if (answer === 'deleted') await signOut();
  return answer;
}
