// Open jobs and one job. Find work loads up to 1000 open jobs once and filters
// them in the browser (a server search is needed past about 1000), so the list is kept for a minute per person.
import { rest, rpc, ApiError } from './http.js';
import { getSession } from './auth.js';
import { getProfile } from './profiles.js';
import { heldJobs } from './applications.js';
import { normalizeSchedule, SCHEDULE_FIELDS } from '../core/schedule.js';

const TTL_MS = 60 * 1000;
let cache = null; // {who, at, data}

const who = () => { const s = getSession(); return s ? s.user.id : 'anon'; };

/** Forgets the cached list (after applying, reporting or blocking). */
export function invalidateJobs() { cache = null; }

/**
 * listOpenJobs({signal}) -> Job[] (rows of public_jobs, newest first: their created_at is when the
 * job went live, so a listing approved after a wait counts from its approval).
 */
export async function listOpenJobs({ signal } = {}) {
  const me = who();
  if (cache && cache.who === me && Date.now() - cache.at < TTL_MS) return cache.data;
  const { data } = await rest('GET', 'public_jobs', {
    query: { select: '*', order: 'created_at.desc', limit: 1000 }, signal,
  });
  const rows = Array.isArray(data) ? data : [];
  if (who() === me) cache = { who: me, at: Date.now(), data: rows };
  return rows;
}

/**
 * getJob(id) -> Job | null. public_jobs first; signed in, then the jobs row
 * itself, which also shows own jobs and jobs applied to that aren't open (with status),
 * then a job I was hired on that waits for review again, as a moderator last
 * approved it (with under_review: true).
 */
export async function getJob(id, { signal } = {}) {
  const { data } = await rest('GET', 'public_jobs', { query: { select: '*', id: `eq.${id}` }, signal });
  if (Array.isArray(data) && data[0]) return data[0];
  if (!getSession()) return null;
  const own = await rest('GET', 'jobs', { query: { select: '*', id: `eq.${id}` }, signal });
  const job = (Array.isArray(own.data) ? own.data[0] : null) || (await heldJobs({ signal })).get(id) || null;
  if (!job) return null;
  const p = await getProfile(job.employer_id, { signal }).catch(() => null);
  return { ...job, employer_name: p ? p.display_name : '', employer_avatar_color: p ? p.avatar_color : null,
           employer_verification: p ? p.verification : null, employer_company_name: p ? p.verified_company_name : null };
}

// ---------------------------------------------------------------------------
// An employer's own jobs
// ---------------------------------------------------------------------------

export { SCHEDULE_FIELDS };

/** The columns a job form writes; nothing else is ever sent. The schedule goes last. */
export const JOB_FIELDS = ['title', 'description', 'category', 'location', 'payment_type', 'payment', 'duration',
  'duration_kind', 'experience_level', 'remote', 'skills', 'min_age', ...SCHEDULE_FIELDS];

function me() {
  const s = getSession();
  if (!s) throw new ApiError({ status: 401, message: 'signed out' });
  return s.user.id;
}

const hasSchedule = (fields) => SCHEDULE_FIELDS.some((k) => k in fields);
const IMPLIED_KINDS = ['once', 'dates', 'weekly'];

/**
 * The known fields only. A schedule is sent whole and normalised (null for
 * empty and for what its kind doesn't use, never '').
 */
function pick(fields) {
  const out = Object.fromEntries(JOB_FIELDS.filter((k) => k in fields && !SCHEDULE_FIELDS.includes(k))
    .map((k) => [k, fields[k]]));
  return hasSchedule(fields) ? { ...out, ...normalizeSchedule(fields) } : out;
}

/** createJob(fields, {publish}) -> Job: published (open) or saved as a draft. */
export async function createJob(fields, { publish }) {
  const asUser = me();
  const { data } = await rest('POST', 'jobs', {
    // listing=strict: a job that breaks the listing rules is refused with its hint, not kept as a
    // draft as for the released apps (20261229000400_listing_support_checks.sql).
    body: { ...pick(fields), status: publish ? 'open' : 'draft' }, prefer: 'return=representation, listing=strict',
    asUser,
  });
  invalidateJobs();
  return Array.isArray(data) ? data[0] : data;
}

/** updateJob(id, patch) -> the saved job. A job that isn't (any longer) this person's gives a 404. */
export async function updateJob(id, patch) {
  const asUser = me();
  const { data } = await rest('PATCH', 'jobs', {
    query: { id: `eq.${id}` }, body: patch, prefer: 'return=representation', asUser,
  });
  invalidateJobs();
  if (!Array.isArray(data) || !data[0]) throw new ApiError({ status: 404, message: 'not changed' });
  return data[0];
}

/** myJob(id) -> the job with its status and hidden flag, or null when it isn't mine. */
export async function myJob(id, { signal } = {}) {
  const { data } = await rest('GET', 'jobs', { query: { select: '*', id: `eq.${id}`, employer_id: `eq.${me()}` }, signal });
  return Array.isArray(data) && data[0] ? data[0] : null;
}

/**
 * changeRechecked(jobId) -> whether a bigger change to this approved job of mine sends it back to a
 * moderator (rpc/my_listing_change_rechecked: none of my other approved listings is on Gigvanta);
 * false when the server can't say.
 */
export async function changeRechecked(jobId, { signal } = {}) {
  try {
    return (await rpc('my_listing_change_rechecked', { p_job: jobId }, { signal })) === true;
  } catch (err) {
    if (signal && signal.aborted) throw err;
    return false;
  }
}

/**
 * applicantSummary(jobId) -> {accepted, waiting}: how many are accepted or at
 * work (their agreed pay can only go up), and the pending or accepted
 * applications a higher minimum age closes for anyone now too young. Applicants'
 * ages are private, so the server decides which ones that is.
 */
export async function applicantSummary(jobId, { signal } = {}) {
  const { data } = await rest('GET', 'applications', { query: { select: 'id,status', job_id: `eq.${jobId}` }, signal });
  const rows = Array.isArray(data) ? data : [];
  return {
    accepted: rows.filter((a) => a.status === 'accepted' || a.status === 'in_progress').length,
    waiting: rows.filter((a) => a.status === 'pending' || a.status === 'accepted'),
  };
}

/** closedSince(waiting) -> how many of these pending or accepted applications are rejected now. */
export async function closedSince(waiting) {
  if (!waiting.length) return 0;
  const { data } = await rest('GET', 'applications', {
    query: { select: 'id,status', id: `in.(${waiting.map((a) => a.id).join(',')})` },
  });
  return (Array.isArray(data) ? data : []).filter((a) => a.status === 'rejected').length;
}

/** The minimum ages the form offers. The server allows 15 to 21. */
export const AGES = [15, 16, 18];

/**
 * minAgeChoices(stored) -> the ages to offer: the usual ones plus the job's own
 * age when it is another one, so editing a 17+ or 21+ job shows its real age and
 * saving other changes never lowers it.
 */
export function minAgeChoices(stored) {
  const age = Number(stored);
  if (!Number.isInteger(age) || age < 15 || age > 21 || AGES.includes(age)) return [...AGES];
  return [...AGES, age].sort((a, b) => a - b);
}

/**
 * jobPatch(job, fields) -> only the fields that differ from the job. The form
 * shows whole crowns, so a pay left at the job's rounded amount keeps the exact
 * one (saving other changes never counts as a pay cut). The schedule is
 * compared normalised (times as HH:MM, weekdays sorted, empty as null), so a
 * schedule saved as it was sends nothing, and a new kind sends null for what
 * it doesn't use.
 */
export function jobPatch(job, fields) {
  const out = {};
  let implied = false;
  if (hasSchedule(fields)) {
    const was = normalizeSchedule(job);
    const now = normalizeSchedule(fields);
    for (const k of SCHEDULE_FIELDS) {
      if (JSON.stringify(now[k]) !== JSON.stringify(was[k])) out[k] = now[k];
    }
    implied = IMPLIED_KINDS.includes(now.schedule_kind);
  }
  // A duration kind that follows from the schedule goes only with a schedule
  // change: editing the title of a job posted elsewhere sends just the title.
  const scheduleChanged = SCHEDULE_FIELDS.some((k) => k in out);
  for (const k of JOB_FIELDS) {
    if (!(k in fields) || SCHEDULE_FIELDS.includes(k)) continue;
    if (k === 'duration_kind' && implied && !scheduleChanged) continue;
    const now = job[k];
    const next = fields[k];
    if (k === 'payment') {
      if (Number(next) !== Number(now) && Number(next) !== Math.round(Number(now))) out[k] = next;
    } else if (k === 'remote') {
      if (!!next !== !!now) out[k] = !!next;
    } else if (k === 'min_age') {
      if (Number(next) !== Number(now)) out[k] = Number(next);
    } else if (String(next ?? '') !== String(now ?? '')) {
      out[k] = next;
    }
  }
  return out;
}

/**
 * myJobs() -> (Job & {applicantCounts: {status: number}})[]: every job of mine,
 * newest first, with its applications counted by status.
 */
export async function myJobs({ signal } = {}) {
  const { data } = await rest('GET', 'jobs', {
    query: { select: '*,applications(status)', employer_id: `eq.${me()}`, order: 'created_at.desc' }, signal,
  });
  return (Array.isArray(data) ? data : []).map(({ applications, ...job }) => {
    const applicantCounts = {};
    for (const a of applications || []) applicantCounts[a.status] = (applicantCounts[a.status] || 0) + 1;
    return { ...job, applicantCounts };
  });
}

/** setJobStatus(id, 'open' | 'closed') -> the job: publish a draft, close or reopen. */
export function setJobStatus(id, status) {
  return updateJob(id, { status });
}

/**
 * deleteJob(id) -> 'deleted' | 'work_under_way'. The server only deletes a job
 * with no work under way or finished and no reviews; any other job is simply not
 * matched, so the answer is 200 with nothing in it. A job hidden after reports
 * is refused with 403 (hint job_hidden_locked), which is thrown.
 */
export async function deleteJob(id) {
  const asUser = me();
  const { data } = await rest('DELETE', 'jobs', { query: { id: `eq.${id}` }, prefer: 'return=representation', asUser });
  invalidateJobs();
  return Array.isArray(data) && data.length ? 'deleted' : 'work_under_way';
}
