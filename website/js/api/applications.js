// Applications (M1 part): mine for a job, mine by job, and applying.
import { rest, ApiError } from './http.js';
import { getSession } from './auth.js';

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

/** myApplicationFor(jobId) -> Application | null */
export async function myApplicationFor(jobId, { signal } = {}) {
  const { data } = await rest('GET', 'applications', {
    query: { select: '*', job_id: `eq.${jobId}`, worker_id: `eq.${me()}` }, signal,
  });
  return Array.isArray(data) && data[0] ? data[0] : null;
}

/** myApplications() -> Map(jobId -> status) */
export async function myApplications({ signal } = {}) {
  const { data } = await rest('GET', 'applications', {
    query: { select: 'job_id,status', worker_id: `eq.${me()}` }, signal,
  });
  return new Map((Array.isArray(data) ? data : []).map((a) => [a.job_id, a.status]));
}

/**
 * apply(jobId, cover) -> Application. A withdrawn application to the same job is
 * opened again (the pair is unique), otherwise a new row is inserted.
 */
export async function apply(jobId, cover) {
  const existing = await myApplicationFor(jobId);
  const cover_message = String(cover || '');
  if (existing && existing.status === 'withdrawn') {
    const { data } = await rest('PATCH', 'applications', {
      query: { id: `eq.${existing.id}` }, body: { status: 'pending', cover_message }, prefer: 'return=representation',
    });
    if (!Array.isArray(data) || !data[0]) throw new ApiError({ status: 403, message: 'not changed' });
    return data[0];
  }
  const { data } = await rest('POST', 'applications', {
    body: { job_id: jobId, cover_message }, prefer: 'return=representation',
  });
  return Array.isArray(data) ? data[0] : data;
}
