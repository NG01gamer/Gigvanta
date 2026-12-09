// Saved searches: the requests, the count of new jobs, the summary and the link.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import {
  listSearches, createSearch, renameSearch, deleteSearch, markSearchSeen, newCount, searchSummary, searchHref,
  searchFilters, MAX_SEARCHES, setAlert, alertPaused, ALERT_IDLE_DAYS,
} from '../../../website/js/api/searches.js';
import { filterSummary } from '../../../website/js/core/jobFilter.js';
import { errorMessage } from '../../../website/js/core/refusals.js';
import { useStrings } from '../../../website/js/core/i18n.js';
import { loadStrings } from './helpers.mjs';

const ME = '11111111-1111-4111-8111-111111111111';
const S1 = '22222222-2222-4222-8222-222222222222';

let calls = [];
let replies = [];
const reply = (status, body) => replies.push({ status, body });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));

beforeEach(async () => {
  calls = [];
  replies = [];
  globalThis.fetch = async (url, init = {}) => {
    calls.push({ url: String(url), method: init.method || 'GET', headers: init.headers || {},
                 body: init.body ? JSON.parse(init.body) : undefined });
    const r = replies.shift() || { status: 200, body: [] };
    return new Response(r.body === undefined ? null : JSON.stringify(r.body), { status: r.status });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  acceptSession({ accessToken: 'user-token', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@seznam.cz' } });
  calls = [];
});

const row = (o = {}) => ({ id: S1, user_id: ME, name: 'Weekend', filters: { when: 'weekend' }, alert: 'off',
  last_seen_at: '2026-12-05T10:00:00Z', last_alert_at: null, created_at: '2026-12-01T10:00:00Z', ...o });

test('the list is the own searches, newest first', async () => {
  reply(200, [row()]);
  assert.deepEqual(await listSearches(), [row()]);
  assert.equal(calls[0].method, 'GET');
  assert.equal(path(calls[0]), '/rest/v1/saved_searches?select=*&order=created_at.desc,id.desc');
  assert.equal(calls[0].headers.Authorization, 'Bearer user-token');
  reply(200, null);
  assert.deepEqual(await listSearches(), []);
});

test('a new search is sent with its name and filters and comes back', async () => {
  reply(201, [row()]);
  assert.deepEqual(await createSearch('  Weekend  ', { when: 'weekend' }), row());
  assert.equal(calls[0].method, 'POST');
  assert.equal(path(calls[0]), '/rest/v1/saved_searches');
  assert.equal(calls[0].headers.Prefer, 'return=representation');
  assert.deepEqual(calls[0].body, { name: 'Weekend', filters: { when: 'weekend' } });
});

test('the 11th save is refused with its own sentence', async () => {
  assert.equal(MAX_SEARCHES, 10);
  reply(403, { code: '42501', hint: 'too_many_searches',
               message: 'You can keep up to 10 saved searches. Delete one first.' });
  const err = await createSearch('x', {}).then(() => null, (e) => e);
  assert.equal(err.status, 403);
  assert.equal(errorMessage(err, 'search').key, 'refusal.too_many_searches');
  assert.equal(errorMessage({ status: 403, hint: 'too_many_searches' }).key, 'refusal.too_many_searches');
  assert.equal(loadStrings('en')['refusal.too_many_searches'], 'You can keep up to 10 saved searches. Delete one first.');
  assert.equal(loadStrings('cs')['refusal.too_many_searches'], 'Uložit můžete nejvýš 10 hledání. Nejdřív jedno smažte.');
});

test('each filter is sent within the 200 characters the server takes', async () => {
  reply(201, [row()]);
  await createSearch('Long', { q: 'a'.repeat(250), when: 'weekend' });
  assert.deepEqual(calls[0].body.filters, { q: 'a'.repeat(200), when: 'weekend' });
  reply(201, [row()]);
  await createSearch('Long', { q: '\u{1F600}'.repeat(201) });
  assert.equal(calls[1].body.filters.q, '\u{1F600}'.repeat(200));
});

test('a search that fails says the search, not a job, could not be saved', () => {
  const en = loadStrings('en');
  const cs = loadStrings('cs');
  for (const err of [{ status: 400, code: '23514', hint: 'bad_filters' }, { status: 500 }, { status: 403, code: '42501' }]) {
    assert.equal(errorMessage(err, 'search').key, 'error.search', JSON.stringify(err));
  }
  assert.equal(en['error.search'], "The search couldn't be saved. Please try again.");
  assert.equal(cs['error.search'], 'Hledání se nepodařilo uložit. Zkuste to prosím znovu.');
  assert.equal(en['saved.search.err.delete'], "The search couldn't be deleted. Please try again.");
  assert.equal(cs['saved.search.err.delete'], 'Hledání se nepodařilo smazat. Zkuste to prosím znovu.');
});

test('rename, delete and seen', async () => {
  reply(204);
  await renameSearch(S1, ' Sobota ');
  assert.equal(calls[0].method, 'PATCH');
  assert.equal(path(calls[0]), `/rest/v1/saved_searches?id=eq.${S1}`);
  assert.deepEqual(calls[0].body, { name: 'Sobota' });
  assert.equal(calls[0].headers.Prefer, 'return=minimal');

  reply(204);
  await deleteSearch(S1);
  assert.equal(calls[1].method, 'DELETE');
  assert.equal(path(calls[1]), `/rest/v1/saved_searches?id=eq.${S1}`);

  reply(200, [row({ last_seen_at: '2026-12-09T10:00:00Z' })]);
  const before = Date.now();
  const seen = await markSearchSeen(S1);
  assert.equal(seen.last_seen_at, '2026-12-09T10:00:00Z');
  assert.equal(calls[2].method, 'PATCH');
  assert.equal(path(calls[2]), `/rest/v1/saved_searches?id=eq.${S1}`);
  assert.equal(calls[2].headers.Prefer, 'return=representation');
  assert.deepEqual(Object.keys(calls[2].body), ['last_seen_at']);
  assert.ok(Date.parse(calls[2].body.last_seen_at) >= before - 1000);
});

test('the daily email is switched on and off', async () => {
  reply(200, [row({ alert: 'daily' })]);
  await setAlert(S1, true);
  assert.equal(calls[0].method, 'PATCH');
  assert.equal(path(calls[0]), `/rest/v1/saved_searches?id=eq.${S1}`);
  assert.deepEqual(calls[0].body, { alert: 'daily' });
  assert.equal(calls[0].headers.Prefer, 'return=representation');
  reply(200, [row()]);
  await setAlert(S1, false);
  assert.deepEqual(calls[1].body, { alert: 'off' });
});

test('switching the daily email of a search deleted meanwhile fails', async () => {
  reply(200, []);
  const err = await setAlert(S1, true).then(() => null, (e) => e);
  assert.ok(err, 'no error');
  assert.equal(err.status, 404);
  assert.deepEqual(errorMessage(err, 'search'), { key: 'error.search' });
});

test('a daily email pauses once the search has not been opened for 90 days', () => {
  const now = new Date('2026-12-09T12:00:00Z');
  const daysAgo = (n) => new Date(now.getTime() - n * 864e5).toISOString();
  assert.equal(ALERT_IDLE_DAYS, 90);
  assert.equal(alertPaused(row({ alert: 'daily', last_seen_at: daysAgo(89) }), now), false);
  assert.equal(alertPaused(row({ alert: 'daily', last_seen_at: daysAgo(91) }), now), true);
  assert.equal(alertPaused(row({ alert: 'off', last_seen_at: daysAgo(91) }), now), false);
  assert.equal(alertPaused(row({ alert: 'daily', last_seen_at: 'not a date' }), now), false);
  assert.equal(alertPaused(null, now), false);
});

const ctx = { hiddenCategories: new Set(), reportedJobIds: new Set(), today: '2026-12-09' };
let seq = 0;
const job = (o = {}) => ({
  id: `j${++seq}`, title: 'Job', description: '', skills: '', employer_name: '', category: 'Tutoring',
  location: 'Praha 1', remote: false, duration_kind: 'hours', experience_level: 'none', payment_type: 'hourly',
  payment: 150, min_age: 15, created_at: '2026-12-06T10:00:00Z', ...o,
});
const saturday = { schedule_kind: 'weekly', weekdays: [6], start_time: '09:00', end_time: '13:00' };
const monday = { schedule_kind: 'weekly', weekdays: [1], start_time: '09:00', end_time: '13:00' };

test('new jobs are the matching ones created after the search was last opened', () => {
  const s = row({ last_seen_at: '2026-12-05T10:00:00Z' });
  const jobs = [
    job({ ...saturday }),
    job({ ...saturday, created_at: '2026-12-04T10:00:00Z' }),
    job({ ...monday }),
    job({ ...saturday, created_at: '2026-12-05T10:00:00Z' }),
  ];
  assert.equal(newCount(s, jobs, ctx), 1);
  assert.equal(newCount(row({ filters: {} }), jobs, ctx), 2);
  assert.equal(newCount(s, [], ctx), 0);
  // The person's own hidden categories count here too.
  assert.equal(newCount(s, jobs, { ...ctx, hiddenCategories: new Set(['Tutoring']) }), 0);
  // A search without a time it was opened counts nothing as new.
  assert.equal(newCount(row({ last_seen_at: null }), jobs, ctx), 0);
});

test('filter keys the website does not know are ignored', () => {
  const jobs = [job({ ...saturday }), job({ ...monday })];
  const known = row({ filters: { when: 'weekend' } });
  const unknown = row({ filters: { skill: 'x', when: 'weekend', future: 'whatever' } });
  assert.equal(newCount(unknown, jobs, ctx), newCount(known, jobs, ctx));
  assert.deepEqual(searchFilters(unknown), { when: ['weekend'] });
  assert.deepEqual(searchFilters(row({ filters: null })), {});
});

test('the summary is the filters summary', () => {
  useStrings('en', loadStrings('en'));
  assert.equal(searchSummary({ filters: { when: 'weekend' } }), filterSummary({ when: ['weekend'] }));
  assert.equal(searchSummary({ filters: { when: 'weekend' } }), 'Weekend');
  assert.equal(searchSummary({ filters: {} }), 'No filters');
  useStrings('cs', loadStrings('cs'));
  assert.equal(searchSummary({ filters: { when: 'weekend' } }), 'Víkend');
  useStrings('en', loadStrings('en'));
});

test('the link opens Find work with the filters and the search', () => {
  assert.equal(searchHref({ id: 's', filters: { when: 'weekend' } }), '#/jobs?when=weekend&saved=s');
  assert.equal(searchHref({ id: 's', filters: {} }), '#/jobs?saved=s');
  assert.equal(searchHref({ id: 's', filters: { skill: 'x', remote: '1', when: 'summer,weekend' } }),
    '#/jobs?remote=1&when=weekend%2Csummer&saved=s');
});
