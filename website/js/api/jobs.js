// Open jobs and one job. Find work loads up to 1000 open jobs once and filters
// them in the browser (a server search is needed past about 1000), so the list is kept for a minute per person.
import { rest } from './http.js';
import { getSession } from './auth.js';
import { getProfile } from './profiles.js';

const TTL_MS = 60 * 1000;
let cache = null; // {who, at, data}

const who = () => { const s = getSession(); return s ? s.user.id : 'anon'; };

/** Forgets the cached list (after applying, reporting or blocking). */
export function invalidateJobs() { cache = null; }

/** listOpenJobs({signal}) -> Job[] (rows of public_jobs, newest first). */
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
 * itself, which also shows own jobs and jobs applied to that aren't open (with status).
 */
export async function getJob(id, { signal } = {}) {
  const { data } = await rest('GET', 'public_jobs', { query: { select: '*', id: `eq.${id}` }, signal });
  if (Array.isArray(data) && data[0]) return data[0];
  if (!getSession()) return null;
  const own = await rest('GET', 'jobs', { query: { select: '*', id: `eq.${id}` }, signal });
  const job = Array.isArray(own.data) ? own.data[0] : null;
  if (!job) return null;
  const p = await getProfile(job.employer_id, { signal }).catch(() => null);
  return { ...job, employer_name: p ? p.display_name : '', employer_avatar_color: p ? p.avatar_color : null };
}
