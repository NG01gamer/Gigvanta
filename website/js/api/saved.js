// Saved jobs: one row per person and job, with `deleted` as the switch.
import { rest, ApiError } from './http.js';
import { getSession } from './auth.js';

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

/** savedJobIds() -> Set of job ids */
export async function savedJobIds({ signal } = {}) {
  const { data } = await rest('GET', 'saved_jobs', {
    query: { select: 'job_id', user_id: `eq.${me()}`, deleted: 'is.false' }, signal,
  });
  return new Set((Array.isArray(data) ? data : []).map((r) => r.job_id));
}

/** setSaved(jobId, saved) */
export async function setSaved(jobId, saved) {
  await rest('POST', 'saved_jobs?on_conflict=user_id,job_id', {
    body: { user_id: me(), job_id: jobId, deleted: !saved }, prefer: 'resolution=merge-duplicates,return=minimal',
  });
}
