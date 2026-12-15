// Applications: mine for a job, mine by job, applying, my list with the jobs and
// withdrawing; for employers, a job's applicants and moving each one on a step;
// for either side, cancelling work under way.
import { rest, rpc, ApiError } from './http.js';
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

/** Applications whose job is kept for the worker while it waits for review again. */
const HIRED = new Set(['accepted', 'in_progress', 'completed']);

/**
 * heldJobs() -> Map(jobId -> job): the jobs I was hired on that went back to a
 * moderator after the employer edited them (or were declined), as a moderator
 * last approved them, with `under_review: true` (rpc/my_application_jobs,
 * 20261229000600_review_followups.sql). Empty when it can't be read.
 */
export async function heldJobs({ signal } = {}) {
  try {
    const data = await rpc('my_application_jobs', {}, { signal });
    return new Map((Array.isArray(data) ? data : []).map((j) => [j.id, j]));
  } catch (err) {
    if (err && err.name === 'AbortError') throw err;
    console.warn('could not load the jobs under review', err);
    return new Map();
  }
}

/**
 * myApplications() -> (Application & {job: {id, title, employer_id, employer_name, status, schedule_kind,
 *   start_date, end_date, under_review?} | null})[]
 * Newest change first. `job` is null when the job can't be read any more (hidden
 * after reports); the employer's name comes from their profile. A job I was hired
 * on that waits for review again comes as a moderator last approved it
 * (heldJobs), so Message, Something went wrong and Leave review stay.
 */
export async function myApplications({ signal } = {}) {
  const { data } = await rest('GET', 'applications', {
    query: { select: '*,jobs(id,title,employer_id,status,schedule_kind,start_date,end_date)', worker_id: `eq.${me()}`,
             order: 'updated_at.desc,created_at.desc' }, signal,
  });
  let rows = Array.isArray(data) ? data : [];
  if (rows.some((a) => !a.jobs && HIRED.has(a.status))) {
    const held = await heldJobs({ signal });
    rows = rows.map((a) => (!a.jobs && held.has(a.job_id) ? { ...a, jobs: held.get(a.job_id) } : a));
  }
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
                  employer_name: names.get(jobs.employer_id) || '', status: jobs.status,
                  schedule_kind: jobs.schedule_kind, start_date: jobs.start_date, end_date: jobs.end_date,
                  ...(jobs.under_review ? { under_review: true, approved_copy: !!jobs.approved_copy } : {}) } : null,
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

/**
 * confirmCompleted(appId) -> 'confirmed'. The worker says a completed job really
 * happened; reviews of it between the two then read "Confirmed by both sides".
 * Asking again changes nothing. Refused (403) with hint not_yours or not_completed.
 */
export async function confirmCompleted(appId) {
  return rpc('confirm_completed', { p_application: appId }, { asUser: me() });
}

/** The longest reason the server keeps with cancelled work. */
export const CANCEL_REASON_MAX = 150;

/**
 * cancelWork(appId, reason) -> the application, now cancelled. Either side may
 * cancel work under way (in progress, and only from there: work that moved on
 * meanwhile comes back as code 'changed'). The reason is optional; the other
 * side is told it. No payment is recorded and nobody reviews cancelled work.
 */
export async function cancelWork(appId, reason) {
  const text = String(reason ?? '').replace(/\s+/g, ' ').trim();
  if ([...text].length > CANCEL_REASON_MAX) {
    throw new ApiError({ status: 400, code: 'reason_long', message: 'reason too long' });
  }
  const asUser = me();
  const { data } = await rest('PATCH', 'applications', {
    query: { id: `eq.${appId}`, status: 'eq.in_progress' }, body: { status: 'cancelled', cancel_reason: text || null },
    prefer: 'return=representation', asUser,
  });
  if (!Array.isArray(data) || !data[0]) throw new ApiError({ status: 409, code: 'changed', message: 'changed meanwhile' });
  return data[0];
}

/** Whether the employer may review the worker: the job is completed and the worker confirmed it happened. */
export function canReviewWorker(a) {
  return !!(a && a.status === 'completed' && a.worker_confirmed_at);
}

// ---------------------------------------------------------------------------
// An employer's applicants
// ---------------------------------------------------------------------------

/**
 * applicantsFor(jobId) -> (Application & {worker: {id, display_name, avatar_color}})[],
 * the oldest application first. A worker whose profile is gone has an empty name.
 */
export async function applicantsFor(jobId, { signal } = {}) {
  me();
  const { data } = await rest('GET', 'applications', {
    query: { select: '*', job_id: `eq.${jobId}`, order: 'created_at.asc' }, signal,
  });
  const rows = Array.isArray(data) ? data : [];
  if (!rows.length) return [];
  const ids = [...new Set(rows.map((a) => a.worker_id))];
  const { data: people } = await rest('GET', 'profiles', {
    query: { select: 'id,display_name,avatar_color', id: `in.(${ids.join(',')})` }, signal,
  });
  const byId = new Map((Array.isArray(people) ? people : []).map((p) => [p.id, p]));
  return rows.map((a) => {
    const p = byId.get(a.worker_id);
    return { ...a, worker: { id: a.worker_id, display_name: p ? p.display_name || '' : '',
                             avatar_color: p ? p.avatar_color || null : null } };
  });
}

/**
 * setShortlisted(appId, on) -> the application. Puts a pending applicant on the
 * job's shortlist or takes them off it. The server keeps its own time (or the
 * one already stored) and refuses it once the application isn't pending, or on
 * a job hidden after reports (hint job_hidden).
 */
export async function setShortlisted(appId, on) {
  const asUser = me();
  const { data } = await rest('PATCH', 'applications', {
    query: { id: `eq.${appId}` }, body: { shortlisted_at: on ? new Date().toISOString() : null },
    prefer: 'return=representation', asUser,
  });
  if (!Array.isArray(data) || !data[0]) throw new ApiError({ status: 403, message: 'not changed' });
  return data[0];
}

/**
 * The steps an employer can take from each status, one at a time as the app
 * does (the server also allows forward jumps, which the website never makes).
 */
export const NEXT_STEPS = Object.freeze({
  pending: ['accepted', 'rejected'],
  accepted: ['in_progress', 'rejected'],
  in_progress: ['completed'],
});

const STEP_REFUSAL = {
  accepted: 'applicants.err.onlyNew',
  rejected: 'applicants.err.noDecline',
  in_progress: 'applicants.err.acceptFirst',
  completed: 'applicants.err.startFirst',
};

/** stepRefusal(from, to) -> null when the step is allowed, else the i18n key that says why not. */
export function stepRefusal(from, to) {
  if ((NEXT_STEPS[from] || []).includes(to)) return null;
  return STEP_REFUSAL[to] || 'applicants.err.change';
}

/**
 * setStatus(appId, status, {from, hours?}) -> the application after the step.
 * Only changes it while it is still `from`, so a step pressed on an old list
 * never jumps over what happened meanwhile; that comes back as code 'changed'.
 * `hours` goes with completing (hourly jobs) and nowhere else.
 */
export async function setStatus(appId, status, { from, hours } = {}) {
  const refusal = stepRefusal(from, status);
  if (refusal) throw Object.assign(new ApiError({ status: 400, code: 'step', message: 'step not allowed' }), { key: refusal });
  const asUser = me();
  const body = { status };
  if (status === 'completed' && hours !== undefined && hours !== null) body.hours = Number(hours);
  const { data } = await rest('PATCH', 'applications', {
    query: { id: `eq.${appId}`, status: `eq.${from}` }, body, prefer: 'return=representation', asUser,
  });
  if (!Array.isArray(data) || !data[0]) {
    throw new ApiError({ status: 409, code: 'changed', message: 'changed meanwhile' });
  }
  return data[0];
}
