// Saved searches: a person's Find work filters under a name (at most 10), how
// many jobs are new since each was last opened, and whether new jobs come by
// email once a day. Only the owner reads and
// writes them (RLS); the server sets last_seen_at itself and refuses an 11th
// search (403, hint too_many_searches).
//
// The filters are kept as Find work writes them into its address
// ({when: 'weekend', remote: '1'}). Keys this website doesn't know are ignored,
// so a search saved by a newer version still opens here.
import { rest, ApiError } from './http.js';
import { filterJobs, filtersFromQuery, filtersToQuery, filterSummary } from '../core/jobFilter.js';
import { href } from '../core/router.js';

export const MAX_SEARCHES = 10;
/** A search not opened for this many days gets no more daily emails until it is opened (the server's rule). */
export const ALERT_IDLE_DAYS = 90;
/** The longest filter value the server keeps (characters); Find work's search box stops there too. */
export const MAX_FILTER_LENGTH = 200;
const BY_ID = (id) => ({ id: `eq.${id}` });

/** listSearches({signal}) -> Search[], the newest first */
export async function listSearches({ signal } = {}) {
  const { data } = await rest('GET', 'saved_searches', {
    query: { select: '*', order: 'created_at.desc,id.desc' }, signal,
  });
  return Array.isArray(data) ? data : [];
}

/** createSearch(name, {key: text}) -> Search; a value over MAX_FILTER_LENGTH characters is cut there. */
export async function createSearch(name, filters) {
  const kept = Object.fromEntries(Object.entries(filters || {})
    .map(([k, v]) => [k, [...String(v)].slice(0, MAX_FILTER_LENGTH).join('')]));
  const { data } = await rest('POST', 'saved_searches', {
    body: { name: String(name).trim(), filters: kept }, prefer: 'return=representation',
  });
  return Array.isArray(data) ? data[0] : data;
}

/** renameSearch(id, name) */
export async function renameSearch(id, name) {
  await rest('PATCH', 'saved_searches', { query: BY_ID(id), body: { name: String(name).trim() }, prefer: 'return=minimal' });
}

/** deleteSearch(id) */
export async function deleteSearch(id) {
  await rest('DELETE', 'saved_searches', { query: BY_ID(id), prefer: 'return=minimal' });
}

/** markSearchSeen(id) -> Search, with last_seen_at as the server set it (its own time) */
export async function markSearchSeen(id, { signal } = {}) {
  const { data } = await rest('PATCH', 'saved_searches', {
    query: BY_ID(id), body: { last_seen_at: new Date().toISOString() }, prefer: 'return=representation', signal,
  });
  return Array.isArray(data) ? data[0] : data;
}

/** setAlert(id, on): the daily email with the search's new jobs on or off; a search that is gone fails (404). */
export async function setAlert(id, on) {
  const { data } = await rest('PATCH', 'saved_searches', {
    query: BY_ID(id), body: { alert: on ? 'daily' : 'off' }, prefer: 'return=representation',
  });
  if (!Array.isArray(data) || !data[0]) throw new ApiError({ status: 404, message: 'search not found' });
}

/** True when the search asks for daily emails but wasn't opened for 90 days: none go until it is opened. */
export function alertPaused(search, now = new Date()) {
  if (!search || search.alert !== 'daily') return false;
  const seen = Date.parse(search.last_seen_at);
  return !Number.isNaN(seen) && now.getTime() - seen >= ALERT_IDLE_DAYS * 864e5;
}

/** The search's filters as filterJobs takes them; unknown keys are left out. */
export function searchFilters(search) {
  const stored = search && search.filters && typeof search.filters === 'object' && !Array.isArray(search.filters)
    ? search.filters : {};
  const q = new URLSearchParams();
  for (const [k, v] of Object.entries(stored)) if (typeof v === 'string') q.set(k, v);
  return filtersFromQuery(q);
}

/**
 * newCount(search, jobs, ctx) -> how many of the jobs match the search and were
 * created after it was last opened. ctx as filterJobs takes it.
 */
export function newCount(search, jobs, ctx = {}) {
  const seen = Date.parse(search && search.last_seen_at);
  if (Number.isNaN(seen)) return 0;
  const fresh = (jobs || []).filter((j) => Date.parse(j.created_at) > seen);
  return fresh.length ? filterJobs(fresh, searchFilters(search), ctx).length : 0;
}

/** "Weekend · Remote only", or "No filters" */
export function searchSummary(search) {
  return filterSummary(searchFilters(search));
}

/** '#/jobs?<filters>&saved=<id>': Find work with the search's filters, opened as this search. */
export function searchHref(search) {
  const q = filtersToQuery(searchFilters(search));
  q.set('saved', search.id);
  return href('jobs', {}, q);
}
