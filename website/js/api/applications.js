// Applications: mine for a job, mine by job, applying, my list with the jobs, and withdrawing.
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

/** myStatusByJob() -> Map(jobId -> status) */
export async function myStatusByJob({ signal } = {}) {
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
  const asUser = me();
  const existing = await myApplicationFor(jobId);
  const cover_message = String(cover || '');
  if (existing && existing.status === 'withdrawn') {
    const { data } = await rest('PATCH', 'applications', {
      query: { id: `eq.${existing.id}` }, body: { status: 'pending', cover_message }, prefer: 'return=representation', asUser,
    });
    if (!Array.isArray(data) || !data[0]) throw new ApiError({ status: 403, message: 'not changed' });
    return data[0];
  }
  const { data } = await rest('POST', 'applications', {
    body: { job_id: jobId, cover_message }, prefer: 'return=representation', asUser,
  });
  return Array.isArray(data) ? data[0] : data;
}

/**
 * myApplications() -> (Application & {job: {id, title, employer_id, employer_name, status} | null})[]
 * Newest change first. `job` is null when the job can't be read any more (hidden
 * after reports); the employer's name comes from their profile.
 */
export async function myApplications({ signal } = {}) {
  const { data } = await rest('GET', 'applications', {
    query: { select: '*,jobs(id,title,employer_id,status)', worker_id: `eq.${me()}`,
             order: 'updated_at.desc,created_at.desc' }, signal,
  });
  const rows = Array.isArray(data) ? data : [];
  const employerIds = [...new Set(rows.map((a) => a.jobs && a.jobs.employer_id).filter(Boolean))];
  let names = new Map();
  if (employerIds.length) {
    try {
      const { data: people } = await rest('GET', 'profiles', {
        query: { select: 'id,display_name', id: `in.(${employerIds.join(',')})` }, signal,
      });
      names = new Map((Array.isArray(people) ? people : []).map((p) => [p.id, p.display_name]));
    } catch (err) {
      if (err && err.name === 'AbortError') throw err;
      console.warn('could not load the employers\' names', err);
    }
  }
  return rows.map(({ jobs, ...a }) => ({
    ...a,
    job: jobs ? { id: jobs.id, title: jobs.title, employer_id: jobs.employer_id,
                  employer_name: names.get(jobs.employer_id) || '', status: jobs.status } : null,
  }));
}

/** withdraw(appId) -> the application, now withdrawn. The server allows it from pending or accepted. */
export async function withdraw(appId) {
  const asUser = me();
  const { data } = await rest('PATCH', 'applications', {
    query: { id: `eq.${appId}` }, body: { status: 'withdrawn' }, prefer: 'return=representation', asUser,
  });
  if (!Array.isArray(data) || !data[0]) throw new ApiError({ status: 403, message: 'not changed' });
  return data[0];
}
