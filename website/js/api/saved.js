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

/**
 * savedJobs() -> Job[], the most recently saved first. A job still open comes
 * from public_jobs. One that is closed, hidden or gone comes back as
 * {id, title?, unlisted: true}: with its title when this person can still read
 * the job (they applied to it), else with none.
 */
export async function savedJobs({ signal } = {}) {
  const { data } = await rest('GET', 'saved_jobs', {
    query: { select: 'job_id,updated_at', user_id: `eq.${me()}`, deleted: 'is.false', order: 'updated_at.desc' },
    signal,
  });
  const ids = (Array.isArray(data) ? data : []).map((r) => r.job_id);
  if (!ids.length) return [];
  const byId = new Map();
  for (const chunk of chunks(ids, 100)) {
    const { data: rows } = await rest('GET', 'public_jobs', { query: { select: '*', id: `in.(${chunk.join(',')})` }, signal });
    for (const j of Array.isArray(rows) ? rows : []) byId.set(j.id, j);
  }
  const missing = ids.filter((id) => !byId.has(id));
  for (const chunk of chunks(missing, 100)) {
    const { data: rows } = await rest('GET', 'jobs', { query: { select: 'id,title,status', id: `in.(${chunk.join(',')})` }, signal });
    for (const j of Array.isArray(rows) ? rows : []) byId.set(j.id, { id: j.id, title: j.title, status: j.status, unlisted: true });
  }
  return ids.map((id) => byId.get(id) || { id, unlisted: true });
}

function chunks(list, size) {
  const out = [];
  for (let i = 0; i < list.length; i += size) out.push(list.slice(i, i + size));
  return out;
}
