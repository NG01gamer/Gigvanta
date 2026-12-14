// Profiles: someone's public profile, my own profile and private details, the
// figures on a profile, and its reviews and posts. Anon has column-level grants
// only, so the columns are always named; new columns are added to these lists.
import { rest, ApiError } from './http.js';
import { getSession } from './auth.js';
import { blockedEitherWay } from './blocks.js';

export const PROFILE_COLUMNS = 'id,display_name,role,avatar_color,bio,skills,location,private_profile,experience,created_at,'
  + 'verification,verified_company_name';

// What a person may change on their own rows (display_name is computed by the server).
const PROFILE_FIELDS = ['bio', 'skills', 'location', 'experience', 'private_profile'];
const PRIVATE_FIELDS = ['full_name', 'phone', 'hidden_categories', 'availability'];

const rows = (r) => (r && Array.isArray(r.data) ? r.data : []);
const isAbort = (err) => err && err.name === 'AbortError';
const pick = (obj, keys) => Object.fromEntries(keys.filter((k) => obj && obj[k] !== undefined).map((k) => [k, obj[k]]));

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

/** getProfile(id) -> Profile | null (signed out, a private or missing profile gives null). */
export async function getProfile(id, { signal } = {}) {
  const { data } = await rest('GET', 'profiles', { query: { select: PROFILE_COLUMNS, id: `eq.${id}` }, signal });
  return Array.isArray(data) && data[0] ? data[0] : null;
}

/** getPrivateDetails() -> my private_details row (full name, birth year, phone, hidden categories) | null */
export async function getPrivateDetails({ signal } = {}) {
  return rows(await rest('GET', 'private_details', { query: { select: '*', user_id: `eq.${me()}` }, signal }))[0] || null;
}

/** A PATCH that RLS let through to no row changed nothing: say so. */
function changed(r) {
  const row = rows(r)[0];
  if (!row) throw new ApiError({ status: 403, message: 'not changed' });
  return row;
}

/** updateProfile(patch) -> the profile row. Only bio, skills, location, experience and private_profile are sent. */
export async function updateProfile(patch) {
  const body = pick(patch, PROFILE_FIELDS);
  const id = me();
  return changed(await rest('PATCH', 'profiles', { query: { id: `eq.${id}` }, body, prefer: 'return=representation', asUser: id }));
}

/** updatePrivateDetails(patch) -> the row. Only full_name, phone, hidden_categories and availability are sent. */
export async function updatePrivateDetails(patch) {
  const body = pick(patch, PRIVATE_FIELDS);
  const id = me();
  return changed(await rest('PATCH', 'private_details', {
    query: { user_id: `eq.${id}` }, body, prefer: 'return=representation', asUser: id }));
}

/**
 * profileReviews(id) -> reviews of that person, newest first, each with
 * reviewer_name (null when their profile can't be read: "Anonymous") and
 * job_title (null when the job can't be read). Signed in, reviewers blocked
 * either way are left out, as the app does. A review hidden after reports or
 * removed by a moderator is never in it.
 */
export async function profileReviews(id, { signal } = {}) {
  let list = rows(await rest('GET', 'reviews', {
    query: { select: 'id,job_id,reviewer_id,target_id,rating,comment,created_at,confirmed_job', target_id: `eq.${id}`,
             // Hidden after reports or removed by a moderator: shown to nobody, counted nowhere
             // (its writer could still read it).
             hidden: 'is.false', deleted: 'is.false', order: 'created_at.desc', limit: '1000' }, signal }));
  const s = getSession();
  if (s && list.length) {
    const { blocked } = await blockedEitherWay(s.user.id, list.map((r) => r.reviewer_id), { signal });
    list = list.filter((r) => !blocked.has(r.reviewer_id));
  }
  if (!list.length) return [];
  const quiet = (p) => p.then(rows).catch((err) => { if (isAbort(err)) throw err; return []; });
  const people = [...new Set(list.map((r) => r.reviewer_id))];
  const jobs = [...new Set(list.map((r) => r.job_id))];
  const [ps, js] = await Promise.all([
    quiet(rest('GET', 'profiles', { query: { select: 'id,display_name', id: `in.(${people.join(',')})` }, signal })),
    // Signed in, the jobs row also covers closed jobs the person may read; signed out only open ones.
    quiet(rest('GET', s ? 'jobs' : 'public_jobs', { query: { select: 'id,title', id: `in.(${jobs.join(',')})` }, signal })),
  ]);
  const names = new Map(ps.map((p) => [p.id, p.display_name]));
  const titles = new Map(js.map((j) => [j.id, j.title]));
  return list.map((r) => ({ ...r, reviewer_name: names.get(r.reviewer_id) || null, job_title: titles.get(r.job_id) || null }));
}

/**
 * profileStats({id, role}, {reviews}) -> {rating, reviewCount, completed, openJobs}
 * rating and reviewCount are the server's (rpc/profile_review_stats: every shown
 * review, as the job card counts them, also those the viewer can't read); from
 * the reviews listed only when the server gives none (an older server). rating
 * is null with no reviews. openJobs is for employers only (else null).
 * completed is the server's count (rpc/profile_completed_jobs: a worker's completed
 * applications, or those on an employer's jobs), the same for every viewer; null
 * when the server gives none (signed out, a profile the website doesn't show).
 */
export async function profileStats(profile, { reviews = [], signal } = {}) {
  const ratings = reviews.map((r) => Number(r.rating)).filter((n) => n >= 1 && n <= 5);
  const listed = ratings.length ? Math.round((ratings.reduce((a, b) => a + b, 0) / ratings.length) * 100) / 100 : null;
  const employer = profile.role === 'employer';
  const count = async (path, query) => (await rest('GET', path, { query: { ...query, limit: '0' }, count: true, signal })).count || 0;
  const [openJobs, completed, served] = await Promise.all([
    employer ? count('public_jobs', { select: 'id', employer_id: `eq.${profile.id}` }) : null,
    completedJobs(profile.id, { signal }),
    reviewStats(profile.id, { signal }),
  ]);
  if (served) return { rating: served.rating, reviewCount: served.reviewCount, completed, openJobs };
  return { rating: listed, reviewCount: ratings.length, completed, openJobs };
}

/**
 * reviewStats(id) -> {rating, reviewCount} as the server counts them
 * (rpc/profile_review_stats, 20261228000700_existence_and_ratings.sql), or null
 * when it gives none (a profile the caller can't see, an older server).
 */
export async function reviewStats(id, { signal } = {}) {
  let data;
  try {
    ({ data } = await rest('POST', 'rpc/profile_review_stats', { body: { p_user: id }, signal }));
  } catch (err) {
    if (isAbort(err)) throw err;
    return null;
  }
  const row = Array.isArray(data) ? data[0] : null;
  const n = row ? Number(row.review_count) : NaN;
  if (!Number.isInteger(n) || n < 0) return null;
  const avg = row.avg_rating == null ? null : Number(row.avg_rating);
  return { rating: n > 0 && Number.isFinite(avg) ? Math.round(avg * 100) / 100 : null, reviewCount: n };
}

/** completedJobs(id) -> the completed jobs on that profile, as the server counts them, or null. */
export async function completedJobs(id, { signal } = {}) {
  const { data } = await rest('POST', 'rpc/profile_completed_jobs', { body: { p_user: id }, signal });
  return typeof data === 'number' && Number.isInteger(data) && data >= 0 ? data : null;
}

/**
 * confirmBirthYear(year) -> 'confirmed': an employer without a year of birth
 * (an account from before sign-up asked for one) gives it, once, 18 or over.
 * Refusals: hints birth_year_set, employer_under_18, bad_year, not_employer.
 */
export async function confirmBirthYear(year) {
  const id = me();
  const { data } = await rest('POST', 'rpc/confirm_birth_year', { body: { p_birth_year: Number(year) }, asUser: id });
  return data;
}

/** profilePosts(id) -> that person's newest Community posts the viewer may see (up to 200). */
export async function profilePosts(id, { signal } = {}) {
  return rows(await rest('GET', 'posts', {
    query: { select: 'id,author_id,body,created_at', author_id: `eq.${id}`, deleted: 'is.false', hidden: 'is.false',
             order: 'created_at.desc', limit: '200' }, signal }));
}
