// api/profiles.js (own profile and private details, stats, reviews with names)
// and api/blocks.js (blocked people with names, blocks either way); the names in
// notifications (api/notifications.js loadFacts).
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { getPrivateDetails, updateProfile, updatePrivateDetails, profileStats, profileReviews, profilePosts,
         confirmBirthYear }
  from '../../../website/js/api/profiles.js';
import { blockedPeople, blockedEitherWay, forgetBlocks, block } from '../../../website/js/api/blocks.js';
import { loadFacts } from '../../../website/js/api/notifications.js';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '33333333-3333-4333-8333-333333333333';
const R1 = '44444444-4444-4444-8444-444444444444';
const R2 = '55555555-5555-4555-8555-555555555555';
const JOB = '22222222-2222-4222-8222-222222222222';

let calls = [];
let routes = [];
const on = (method, prefix, status, body) => routes.push({ method, prefix, status, body });
const path = (c) => decodeURIComponent(c.url.replace('http://sb.test', ''));
const sent = (method, prefix) => calls.filter((c) => c.method === method && path(c).startsWith(prefix));

function signIn() {
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
}

beforeEach(async () => {
  calls = [];
  routes = [];
  forgetBlocks();
  globalThis.fetch = async (url, init = {}) => {
    const c = { url: String(url), method: init.method || 'GET', headers: init.headers || {},
                body: init.body ? JSON.parse(init.body) : undefined };
    calls.push(c);
    const r = routes.find((x) => x.method === c.method && path(c).startsWith(x.prefix));
    if (!r) return new Response('[]', { status: 200 });
    const body = typeof r.body === 'function' ? r.body(c) : r.body;
    const headers = r.headers || {};
    return new Response(body === undefined ? '' : JSON.stringify(body), { status: r.status, headers });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
});

test('private details: my own row', async () => {
  signIn();
  on('GET', '/rest/v1/private_details', 200, [{ user_id: ME, full_name: 'Eva Nová', phone: '' }]);
  assert.deepEqual(await getPrivateDetails(), { user_id: ME, full_name: 'Eva Nová', phone: '' });
  assert.equal(path(calls[0]), `/rest/v1/private_details?select=*&user_id=eq.${ME}`);
});

test('updateProfile sends only the profile fields a person may change', async () => {
  signIn();
  on('PATCH', '/rest/v1/profiles', 200, [{ id: ME, bio: 'Ahoj' }]);
  const row = await updateProfile({ bio: 'Ahoj', skills: 'a, b', display_name: 'X', role: 'employer', private_profile: true });
  assert.deepEqual(row, { id: ME, bio: 'Ahoj' });
  const c = sent('PATCH', '/rest/v1/profiles')[0];
  assert.equal(path(c), `/rest/v1/profiles?id=eq.${ME}`);
  assert.deepEqual(c.body, { bio: 'Ahoj', skills: 'a, b', private_profile: true });
});

test('updatePrivateDetails sends only the full name, phone and hidden categories', async () => {
  signIn();
  on('PATCH', '/rest/v1/private_details', 200, [{ user_id: ME }]);
  await updatePrivateDetails({ full_name: 'Eva', birth_year: 2000, hidden_categories: ['Pet sitting'] });
  const c = sent('PATCH', '/rest/v1/private_details')[0];
  assert.equal(path(c), `/rest/v1/private_details?user_id=eq.${ME}`);
  assert.deepEqual(c.body, { full_name: 'Eva', hidden_categories: ['Pet sitting'] });
});

test('updatePrivateDetails sends when the person is free', async () => {
  signIn();
  on('PATCH', '/rest/v1/private_details', 200, [{ user_id: ME }]);
  await updatePrivateDetails({ availability: ['sat-am'] });
  const c = sent('PATCH', '/rest/v1/private_details')[0];
  assert.deepEqual(c.body, { availability: ['sat-am'] });
});

test('an update that changed nothing (RLS) is an error', async () => {
  signIn();
  on('PATCH', '/rest/v1/profiles', 200, []);
  await assert.rejects(updateProfile({ bio: 'x' }), (e) => e.status === 403);
});

test('profile reviews: names and job titles, leaving out people blocked either way', async () => {
  signIn();
  on('GET', '/rest/v1/reviews', 200, [
    { id: 'a', job_id: JOB, reviewer_id: R1, target_id: OTHER, rating: 4, comment: 'Dobrý', created_at: '2026-12-01T10:00:00Z' },
    { id: 'b', job_id: JOB, reviewer_id: R2, target_id: OTHER, rating: 1, comment: 'Zlý', created_at: '2026-11-01T10:00:00Z' },
  ]);
  on('GET', '/rest/v1/blocked_users', 200, []);
  on('POST', '/rest/v1/rpc/is_blocked', 200, (c) => c.body.b === R2);
  on('GET', '/rest/v1/profiles', 200, [{ id: R1, display_name: 'Firma' }]);
  on('GET', '/rest/v1/jobs', 200, [{ id: JOB, title: 'Stěhování' }]);
  const list = await profileReviews(OTHER);
  assert.equal(list.length, 1);
  assert.equal(list[0].reviewer_name, 'Firma');
  assert.equal(list[0].job_title, 'Stěhování');
  assert.ok(path(sent('GET', '/rest/v1/reviews')[0]).includes(`target_id=eq.${OTHER}`));
  const select = new URL(sent('GET', '/rest/v1/reviews')[0].url).searchParams.get('select');
  assert.ok(select.endsWith(',confirmed_job'), select);
});

test('profile reviews signed out: no block checks, unknown names stay null', async () => {
  on('GET', '/rest/v1/reviews', 200, [{ id: 'a', job_id: JOB, reviewer_id: R1, target_id: OTHER, rating: 5 }]);
  const list = await profileReviews(OTHER);
  assert.equal(list[0].reviewer_name, null);
  assert.equal(sent('POST', '/rest/v1/rpc/is_blocked').length, 0);
  assert.equal(sent('GET', '/rest/v1/blocked_users').length, 0);
});

test('profile stats: rating and count from the shown reviews, open jobs and the server\'s completed jobs', async () => {
  signIn();
  routes.push({ method: 'GET', prefix: '/rest/v1/public_jobs', status: 200, body: [], headers: { 'content-range': '*/3' } });
  on('POST', '/rest/v1/rpc/profile_completed_jobs', 200, 2);
  const stats = await profileStats({ id: OTHER, role: 'employer' }, { reviews: [{ rating: 4 }, { rating: 5 }] });
  assert.deepEqual(stats, { rating: 4.5, reviewCount: 2, completed: 2, openJobs: 3 });
  // Counted by the server (row-level security let a stranger count none), never from applications.
  assert.deepEqual(sent('POST', '/rest/v1/rpc/profile_completed_jobs').map((c) => c.body), [{ p_user: OTHER }]);
  assert.equal(sent('GET', '/rest/v1/applications').length, 0);
});

test('profile stats signed out: the server\'s count when it gives one, else none; no open jobs for a worker', async () => {
  on('POST', '/rest/v1/rpc/profile_completed_jobs', 200, 5);
  assert.deepEqual(await profileStats({ id: OTHER, role: 'worker' }, { reviews: [] }),
                   { rating: null, reviewCount: 0, completed: 5, openJobs: null });
  assert.equal(sent('GET', '/rest/v1/public_jobs').length, 0);
  assert.equal(sent('POST', '/rest/v1/rpc/profile_completed_jobs')[0].headers.Authorization, 'Bearer anon');
  routes = [];
  on('POST', '/rest/v1/rpc/profile_completed_jobs', 200, null);   // a profile the website doesn't show
  assert.equal((await profileStats({ id: OTHER, role: 'worker' }, { reviews: [] })).completed, null);
});

test('profile stats: the rating and count are the server\'s, as on the job card, not the listed reviews\'', async () => {
  // A young worker's 1-star review the viewer can't read still counts
  // (rpc/profile_review_stats, 20261228000700_existence_and_ratings.sql).
  signIn();
  on('POST', '/rest/v1/rpc/profile_completed_jobs', 200, 2);
  on('POST', '/rest/v1/rpc/profile_review_stats', 200, [{ avg_rating: 3.0, review_count: 2 }]);
  routes.push({ method: 'GET', prefix: '/rest/v1/public_jobs', status: 200, body: [], headers: { 'content-range': '*/1' } });
  const stats = await profileStats({ id: OTHER, role: 'employer' }, { reviews: [{ rating: 5 }] });
  assert.deepEqual(stats, { rating: 3, reviewCount: 2, completed: 2, openJobs: 1 });
  assert.deepEqual(sent('POST', '/rest/v1/rpc/profile_review_stats').map((c) => c.body), [{ p_user: OTHER }]);
  // No reviews: no rating.
  routes = [];
  on('POST', '/rest/v1/rpc/profile_review_stats', 200, [{ avg_rating: null, review_count: 0 }]);
  assert.deepEqual(await profileStats({ id: OTHER, role: 'worker' }, { reviews: [] }),
                   { rating: null, reviewCount: 0, completed: null, openJobs: null });
  // An older server without the function: the listed reviews, as before.
  routes = [];
  on('POST', '/rest/v1/rpc/profile_review_stats', 404, { code: 'PGRST202', message: 'not found' });
  const old = await profileStats({ id: OTHER, role: 'worker' }, { reviews: [{ rating: 4 }, { rating: 5 }] });
  assert.equal(old.rating, 4.5);
  assert.equal(old.reviewCount, 2);
});

test('confirmBirthYear sends the year as a number, as the signed-in account', async () => {
  signIn();
  on('POST', '/rest/v1/rpc/confirm_birth_year', 200, 'confirmed');
  assert.equal(await confirmBirthYear('1985'), 'confirmed');
  assert.deepEqual(sent('POST', '/rest/v1/rpc/confirm_birth_year')[0].body, { p_birth_year: 1985 });
});

test('profile posts: the newest visible posts', async () => {
  on('GET', '/rest/v1/posts', 200, [{ id: 'p', body: 'Ahoj' }]);
  assert.deepEqual(await profilePosts(OTHER), [{ id: 'p', body: 'Ahoj' }]);
  const p = path(calls[0]);
  assert.ok(p.includes(`author_id=eq.${OTHER}`) && p.includes('deleted=is.false') && p.includes('hidden=is.false'), p);
});

test('blocked people with names; blocking clears what is known about blocks', async () => {
  signIn();
  on('GET', '/rest/v1/blocked_users', 200, [{ blocked_id: OTHER, updated_at: '2026-12-01T00:00:00Z' }]);
  on('GET', '/rest/v1/profiles', 200, [{ id: OTHER, display_name: 'Otravný', avatar_color: '#123456' }]);
  assert.deepEqual(await blockedPeople(), [{ id: OTHER, name: 'Otravný', color: '#123456' }]);

  routes = [];
  on('POST', '/rest/v1/rpc/is_blocked', 200, true);
  assert.deepEqual([...(await blockedEitherWay(ME, [R1])).blocked], [R1]);
  await blockedEitherWay(ME, [R1]);
  assert.equal(sent('POST', '/rest/v1/rpc/is_blocked').length, 1, 'cached');
  await block(R2);
  await blockedEitherWay(ME, [R1]);
  assert.equal(sent('POST', '/rest/v1/rpc/is_blocked').length, 2, 'asked again after a block');
});

test('a blocked person whose profile is hidden keeps a name through rpc/my_blocked_people', async () => {
  signIn();
  on('GET', '/rest/v1/blocked_users', 200, [{ blocked_id: OTHER, updated_at: '2026-12-02T00:00:00Z' },
                                            { blocked_id: R1, updated_at: '2026-12-01T00:00:00Z' }]);
  on('GET', '/rest/v1/profiles', 200, [{ id: R1, display_name: 'Dospělý', avatar_color: '#222222' }]);
  on('POST', '/rest/v1/rpc/my_blocked_people', 200, [
    { id: OTHER, display_name: 'Anna M.', avatar_color: '#123456', updated_at: '2026-12-02T00:00:00Z' },
    { id: R1, display_name: 'Jiné jméno', avatar_color: '#999999', updated_at: '2026-12-01T00:00:00Z' }]);
  assert.deepEqual(await blockedPeople(), [{ id: OTHER, name: 'Anna M.', color: '#123456' },
                                           { id: R1, name: 'Dospělý', color: '#222222' }]);
  // Not asked when every profile was read.
  calls = [];
  routes = [];
  on('GET', '/rest/v1/blocked_users', 200, [{ blocked_id: R1, updated_at: '2026-12-01T00:00:00Z' }]);
  on('GET', '/rest/v1/profiles', 200, [{ id: R1, display_name: 'Dospělý', avatar_color: '#222222' }]);
  await blockedPeople();
  assert.equal(sent('POST', '/rest/v1/rpc/my_blocked_people').length, 0);
});

test('a notification actor whose profile is hidden keeps a name through rpc/notification_actors', async () => {
  signIn();
  on('GET', '/rest/v1/profiles', 200, [{ id: R1, display_name: 'Dospely' }]);
  on('POST', '/rest/v1/rpc/notification_actors', 200, [{ id: OTHER, display_name: 'Cyril K.', avatar_color: '#123456' }]);
  const facts = await loadFacts([
    { id: 'n1', kind: 'comment', actor_id: OTHER, link_id: null },
    { id: 'n2', kind: 'comment', actor_id: R1, link_id: null },
  ]);
  assert.deepEqual(sent('POST', '/rest/v1/rpc/notification_actors')[0].body, { p_ids: [OTHER] });
  assert.equal(facts.get('n1').actorName, 'Cyril K.');
  assert.equal(facts.get('n2').actorName, 'Dospely');
  // A failed lookup leaves the server's own words.
  routes = [];
  on('GET', '/rest/v1/profiles', 200, []);
  on('POST', '/rest/v1/rpc/notification_actors', 500, { message: 'x' });
  assert.deepEqual((await loadFacts([{ id: 'n1', kind: 'comment', actor_id: OTHER, link_id: null }])).get('n1'), {});
});
