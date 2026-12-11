// What the signed-in person looks like to the screens (`me`) and the unread
// counters, with change listeners. loadMe() reads the profile and the private
// details (the birth year, the full name and the hidden categories), and asks the
// server whether the account is one of Gigvanta's moderators, and if so, whether
// it is an admin too (every admin is a moderator).
import { rest } from '../api/http.js';
import { getSession } from '../api/auth.js';
import { unreadCount as unreadNotifications } from '../api/notifications.js';
import { unreadCount as unreadMessages } from '../api/messages.js';
import { amIModerator, amIAdmin } from '../api/moderation.js';
import { ageFromBirthYear } from './format.js';

let me = null;
let counts = { notifications: 0, messages: 0 };
const listeners = { me: new Set(), counts: new Set() };

function emit(key, value) {
  for (const cb of [...listeners[key]]) cb(value);
}

/** subscribe('me' | 'counts', cb) -> unsubscribe */
export function subscribe(key, cb) {
  listeners[key].add(cb);
  return () => listeners[key].delete(cb);
}

/**
 * The signed-in person, or null. Only ever the account signed in now: after a
 * switch to another account (another tab, a confirm link, a recovery code) the
 * previous account's profile is never given out, even before the new one loads.
 */
export function getMe() {
  const s = getSession();
  return me && s && me.id === s.user.id ? me : null;
}

export function getCounts() { return counts; }

export function setCounts(next) {
  counts = { ...counts, ...next };
  emit('counts', counts);
}

// Numbers refreshCounts() calls in the order they are made; countsShown is the
// call whose answer the counts are now.
let countsAsked = 0;
let countsShown = 0;

/**
 * refreshCounts() -> the unread notifications and messages, read again from the
 * server. Signed out it clears them. A failure is thrown (polling backs off).
 * Answers can come back out of order (a poll that set out before a row was marked
 * read, and the refresh after it). An answer is shown unless the answer to a later
 * call is shown already, and when a later call fails the answer of the latest call
 * that did answer stays. "Later" is the order the calls were made in, not the order
 * the server read the rows: requests on their way at the same time can be served
 * out of order, so the call made later may have read the rows first. Then its
 * older count stays until the next refresh or poll.
 */
export async function refreshCounts() {
  const asked = ++countsAsked;
  const s = getSession();
  if (!s) { countsShown = asked; setCounts({ notifications: 0, messages: 0 }); return counts; }
  const [notifications, messages] = await Promise.all([unreadNotifications(), unreadMessages()]);
  if (asked < countsShown) return counts; // a call made later has answered already
  if (getSession()?.user.id !== s.user.id) return counts; // signed out or switched meanwhile
  countsShown = asked;
  setCounts({ notifications, messages });
  return counts;
}

/** The Me shape from the two rows (exported for tests). */
export function toMe(session, profile, details, isModerator = false, isAdmin = false) {
  const birthYear = details && details.birth_year ? Number(details.birth_year) : null;
  return {
    id: session.user.id,
    email: session.user.email,
    role: profile ? profile.role : null,
    fullName: details ? details.full_name : (profile ? profile.display_name : ''),
    birthYear,
    age: birthYear ? ageFromBirthYear(birthYear) : null,
    displayName: profile ? profile.display_name : '',
    privateProfile: !!(profile && profile.private_profile),
    hiddenCategories: details && Array.isArray(details.hidden_categories) ? details.hidden_categories : [],
    // When the person is free ('sat-am', …); null when never set.
    availability: details && Array.isArray(details.availability) ? details.availability : null,
    skills: (profile && profile.skills) || '',
    avatarColor: profile ? profile.avatar_color : null,
    isModerator: isModerator === true || isAdmin === true,
    isAdmin: isAdmin === true,
  };
}

/** {moderator, admin}: never throws (false when the server can't say). Only a moderator is asked about admin. */
async function standing() {
  const moderator = await amIModerator();
  return { moderator, admin: moderator ? await amIAdmin() : false };
}

/** loadMe() -> Me | null. Signed out (or the session's account gone) gives null. */
export async function loadMe() {
  const s = getSession();
  if (!s) {
    clearMe();
    return null;
  }
  let p;
  let d;
  let st;
  try {
    [p, d, st] = await Promise.all([
      rest('GET', 'profiles', { query: { select: '*', id: `eq.${s.user.id}` } }),
      rest('GET', 'private_details', { query: { select: '*', user_id: `eq.${s.user.id}` } }),
      standing(), // never throws: false when the server can't say
    ]);
  } catch (err) {
    // A failed reload keeps the same person's profile; another account's goes.
    if (me && me.id !== getSession()?.user.id) {
      me = null;
      emit('me', null);
    }
    throw err;
  }
  const profile = Array.isArray(p.data) ? p.data[0] : null;
  const details = Array.isArray(d.data) ? d.data[0] : null;
  if (getSession()?.user.id !== s.user.id) return getMe(); // signed out or switched while loading
  me = profile ? toMe(s, profile, details, st.moderator, st.admin) : null;
  emit('me', me);
  return me;
}

export function clearMe() {
  const had = me !== null;
  me = null;
  counts = { notifications: 0, messages: 0 };
  if (had) emit('me', null);
  emit('counts', counts);
}
