// Reviews: one per job, reviewer and person reviewed; never changed. Only the
// two sides of a completed application can review each other (the server checks).
import { rest, ApiError } from './http.js';
import { getSession } from './auth.js';

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

/** reviewsFor(userId) -> the reviews of that person shown to everyone (not hidden or removed), newest first. */
export async function reviewsFor(userId, { signal } = {}) {
  const { data } = await rest('GET', 'reviews', {
    query: { select: '*', target_id: `eq.${userId}`, hidden: 'is.false', deleted: 'is.false', order: 'created_at.desc' },
    signal,
  });
  return Array.isArray(data) ? data : [];
}

/** myReviewKeys() -> Set of "<jobId>:<targetId>" for the reviews I wrote. */
export async function myReviewKeys({ signal } = {}) {
  const { data } = await rest('GET', 'reviews', {
    query: { select: 'job_id,target_id', reviewer_id: `eq.${me()}` }, signal,
  });
  return new Set((Array.isArray(data) ? data : []).map((r) => `${r.job_id}:${r.target_id}`));
}

/** leaveReview({jobId, targetId, rating, comment}). Already reviewed (409) counts as done. */
export async function leaveReview({ jobId, targetId, rating, comment }) {
  const id = me();
  const body = { job_id: jobId, target_id: targetId, rating: Number(rating) };
  const text = String(comment || '').trim();
  if (text) body.comment = text;
  try {
    await rest('POST', 'reviews', { body, prefer: 'return=minimal', asUser: id });
  } catch (err) {
    if (err && err.status === 409) return;
    throw err;
  }
}
