// Admins: the calls of api/moderation.js (admin_*), the admin route and guard,
// what the log says an admin did, and the refusals in words.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken } from '../../../website/js/api/auth.js';
import { amIAdmin, adminUpdateJob, adminDeleteJob, adminDeletePost, adminDeleteComment, adminSetRestricted,
  adminModerators, adminAddModerator, adminRemoveModerator, adminFindUsers, FIND_MIN, adminSuspend, adminLiftSuspension,
  adminSuspension, adminSuspensions, pragueMidnight, SUSPEND_REASON_MAX, suspensionEnd, SUSPEND_MAX_DAYS }
  from '../../../website/js/api/moderation.js';
import { parseRoute, href, guardDecision } from '../../../website/js/core/router.js';
import { errorMessage } from '../../../website/js/core/refusals.js';
import { useStrings } from '../../../website/js/core/i18n.js';
import { changedFields, logAction, logItem, hiddenText, untilText, suspendRefusal } from '../../../website/js/screens/moderation.js';
import { loadStrings } from './helpers.mjs';
import { assertFormalCzech } from './czech.mjs';

const ME = '11111111-1111-4111-8111-111111111111';
const JOB = '3f2504e0-4f89-11d3-9a0c-0305e82c3301';
const USER = '33333333-3333-4333-8333-333333333333';

let calls = [];
let answers = new Map();
const said = () => calls.map((c) => [c.path, c.body]);

beforeEach(async () => {
  calls = [];
  answers = new Map();
  globalThis.fetch = async (url, init = {}) => {
    const u = new URL(String(url));
    const body = typeof init.body === 'string' ? JSON.parse(init.body) : init.body;
    calls.push({ path: u.pathname, body, auth: (init.headers || {}).Authorization });
    const a = answers.get(u.pathname);
    if (!a) return new Response(null, { status: 204 });
    return new Response(JSON.stringify(a.body), { status: a.status || 200, headers: { 'content-type': 'application/json' } });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
});

const answer = (fn, body, status = 200) => answers.set(`/rest/v1/rpc/${fn}`, { body, status });

test('amIAdmin asks the server and says no when it can\'t, or when signed out', async () => {
  answer('am_i_admin', true);
  assert.equal(await amIAdmin(), true);
  answer('am_i_admin', { message: 'down' }, 503);
  assert.equal(await amIAdmin(), false);
  await signOut();
  calls = [];
  assert.equal(await amIAdmin(), false);
  assert.equal(calls.length, 0);
});

test('each admin call sends what the server takes, as the signed-in account', async () => {
  answer('admin_update_job', { id: JOB, title: 'Nový' });
  assert.deepEqual(await adminUpdateJob(JOB, { title: 'Nový' }, '  Telefon pryč  '), { id: JOB, title: 'Nový' });
  await adminDeleteJob(JOB, '');
  await adminDeletePost(JOB, 'Spam');
  await adminDeleteComment(JOB, null);
  answer('admin_set_restricted', true);
  assert.equal(await adminSetRestricted(USER, true, 'Fotky'), true);
  answer('admin_add_moderator', 'added');
  assert.equal(await adminAddModerator(USER), 'added');
  answer('admin_remove_moderator', 'not_moderator');
  assert.equal(await adminRemoveModerator(USER), 'not_moderator');
  assert.deepEqual(said(), [
    ['/rest/v1/rpc/admin_update_job', { p_job: JOB, p_patch: { title: 'Nový' }, p_reason: 'Telefon pryč' }],
    ['/rest/v1/rpc/admin_delete_job', { p_job: JOB, p_reason: null }],
    ['/rest/v1/rpc/admin_delete_post', { p_post: JOB, p_reason: 'Spam' }],
    ['/rest/v1/rpc/admin_delete_comment', { p_comment: JOB, p_reason: null }],
    ['/rest/v1/rpc/admin_set_restricted', { p_user: USER, p_on: true, p_reason: 'Fotky' }],
    ['/rest/v1/rpc/admin_add_moderator', { p_user: USER }],
    ['/rest/v1/rpc/admin_remove_moderator', { p_user: USER }],
  ]);
  for (const c of calls) assert.equal(c.auth, 'Bearer at');
});

test('lifting a limit sends false, and the answer is what the server says now', async () => {
  answer('admin_set_restricted', false);
  assert.equal(await adminSetRestricted(USER, false, null), false);
  assert.deepEqual(calls[0].body, { p_user: USER, p_on: false, p_reason: null });
  answer('admin_set_restricted', 'odd');
  assert.equal(await adminSetRestricted(USER, 'yes', null), false);
  assert.equal(calls[1].body.p_on, false, 'only true limits');
});

test('the lists come back as lists, the search trimmed', async () => {
  answer('admin_list_moderators', [{ user_id: USER, is_admin: false }]);
  assert.deepEqual(await adminModerators(), [{ user_id: USER, is_admin: false }]);
  answer('admin_list_moderators', null);
  assert.deepEqual(await adminModerators(), []);
  answer('admin_find_users', [{ id: USER, display_name: 'Jana N.' }]);
  assert.deepEqual(await adminFindUsers('  Jana  '), [{ id: USER, display_name: 'Jana N.' }]);
  assert.deepEqual(calls.at(-1).body, { p_query: 'Jana' });
  assert.equal(FIND_MIN, 2);
});

test('a refusal is thrown with its hint', async () => {
  answer('admin_delete_job', { code: '42501', hint: 'work_under_way', message: 'x' }, 403);
  await assert.rejects(adminDeleteJob(JOB, null), (e) => e.hint === 'work_under_way' && e.status === 403);
  answer('admin_update_job', { code: 'PT404', hint: 'not_found', message: 'x' }, 404);
  await assert.rejects(adminUpdateJob(JOB, { title: 'x' }, null), (e) => e.hint === 'not_found');
});

test('the admin route: an id is needed, and only admins get in', () => {
  assert.deepEqual(parseRoute(`#/moderate-job/${JOB}`), { name: 'modJob', params: { id: JOB }, query: new URLSearchParams() });
  assert.equal(parseRoute('#/moderate-job').name, 'notFound');
  assert.equal(parseRoute('#/moderate-job/nope').name, 'notFound');
  assert.equal(href('modJob', { id: JOB }), `#/moderate-job/${JOB}`);
  assert.deepEqual(parseRoute('#/moderation/admin').params, { section: 'admin' });
  assert.equal(href('moderation', { section: 'admin' }), '#/moderation/admin');
  const q = new URLSearchParams();
  const worker = { id: 'w', role: 'worker', isModerator: false, isAdmin: false };
  assert.deepEqual(guardDecision('admin', null, '#/moderate-job', q), { notFound: true });
  assert.deepEqual(guardDecision('admin', worker, '#/moderate-job', q), { notFound: true });
  assert.deepEqual(guardDecision('admin', { ...worker, isModerator: true }, '#/moderate-job', q), { notFound: true });
  assert.equal(guardDecision('admin', { ...worker, isModerator: true, isAdmin: true }, '#/moderate-job', q), null);
  // An employer admin and a worker admin alike; an unknown profile isn't an admin.
  assert.equal(guardDecision('admin', { id: 'e', role: 'employer', isModerator: true, isAdmin: true }, '#/x', q), null);
  assert.deepEqual(guardDecision('admin', { id: 'u', role: null, isModerator: false, isAdmin: false }, '#/x', q),
    { notFound: true });
});

test('admin refusals have their own words', () => {
  for (const h of ['not_admin', 'work_under_way', 'not_found', 'is_admin', 'moderator_minor', 'moderator_year_missing',
    'query_short',
    'reason_long', 'draft_job']) {
    assert.deepEqual(errorMessage({ status: 403, hint: h }, 'moderation'), { key: `refusal.${h}` });
  }
  const en = loadStrings('en');
  assert.equal(en['refusal.work_under_way'], "Work on this job is under way or done, so it can't be deleted. You can close it instead.");
  assert.equal(en['refusal.moderator_minor'], 'Moderators must be 18 or over.');
  // A missing year of birth is said as such (20261228000700_existence_and_ratings.sql).
  assert.match(en['refusal.moderator_year_missing'], /no year of birth/);
  assert.notEqual(errorMessage({ status: 403, hint: 'moderator_year_missing' }, 'moderation').key,
                  errorMessage({ status: 403, hint: 'moderator_minor' }, 'moderation').key);
});

test('the log says what an admin did, and which parts of a job changed', () => {
  for (const lang of ['en', 'cs']) {
    const s = loadStrings(lang);
    useStrings(lang, s);
    const row = (decision, kind, details) => ({ action: 'admin', decision, target_kind: kind, details });
    assert.equal(logAction(row('edit', 'job')), s['mod.log.admin.edit']);
    assert.equal(logAction(row('delete', 'job')), s['mod.log.admin.delete.job']);
    assert.equal(logAction(row('delete', 'post')), s['mod.log.admin.delete.post']);
    assert.equal(logAction(row('delete', 'comment')), s['mod.log.admin.delete.comment']);
    assert.equal(logAction(row('restrict', 'user')), s['mod.log.admin.restrict']);
    assert.equal(logAction(row('lift', 'user')), s['mod.log.admin.lift']);
    assert.equal(logAction(row('add_moderator', 'user')), s['mod.log.admin.add_moderator']);
    assert.equal(logAction(row('remove_moderator', 'user')), s['mod.log.admin.remove_moderator']);
    // Something newer than this page: the server's word, not a missing key.
    assert.equal(logAction(row('merge', 'user')), 'merge');
    // The moderators' own rows read as before.
    assert.equal(logAction({ action: 'report', decision: 'restore' }), s['mod.log.restore']);
    assert.equal(logAction({ action: 'view', decision: 'opened' }), s['mod.log.opened']);

    assert.equal(changedFields({ fields: ['description', 'payment', 'payment_type', 'start_time', 'title'] }),
      [s['mod.field.title'], s['mod.field.description'], s['mod.field.pay'], s['mod.field.when']].join(', '));
    assert.equal(changedFields({ fields: ['remote', 'min_age', 'status'] }),
      [s['mod.field.place'], s['mod.field.age'], s['mod.field.status']].join(', '));
    assert.equal(changedFields(null), '');
    assert.equal(changedFields({ fields: 'title' }), '');
  }
});

test('the log names the item an admin acted on, as it was then', () => {
  for (const lang of ['en', 'cs']) {
    const s = loadStrings(lang);
    useStrings(lang, s);
    const [open, close] = s['mod.log.item'].split('{text}');
    const row = (decision, kind, details) => ({ action: 'admin', decision, target_kind: kind, details });
    assert.equal(logItem(row('edit', 'job', { fields: ['title'], title: 'Úklid kanceláře' })), `${open}Úklid kanceláře${close}`);
    assert.equal(logItem(row('delete', 'job', { title: ' Hlídání ' })), `${open}Hlídání${close}`);
    assert.equal(logItem(row('delete', 'post', { excerpt: 'Prodám učebnice…' })), `${open}Prodám učebnice…${close}`);
    assert.equal(logItem(row('delete', 'comment', { excerpt: '<b>Ahoj</b>' })), `${open}<b>Ahoj</b>${close}`);
    assert.equal(logItem(row('lift', 'user', { name: 'Jana N.' })), 'Jana N.');
    assert.equal(logItem(row('add_moderator', 'user', { name: 'Petr Novák' })), 'Petr Novák');
    // Rows from before the server kept it, other kinds of rows, and anything odd: nothing to say.
    assert.equal(logItem(row('edit', 'job', { fields: ['title'] })), '');
    assert.equal(logItem(row('delete', 'post', null)), '');
    assert.equal(logItem(row('delete', 'post', { excerpt: 5 })), '');
    assert.equal(logItem(row('delete', 'job', { title: '   ' })), '');
    assert.equal(logItem({ action: 'report', decision: 'restore', target_kind: 'user', details: { name: 'X' } }), '');
    assert.equal(logItem(null), '');
    // A listing decision on a job since deleted keeps no title: "Deleted job"; with a title (reported), the title.
    const listing = (details) => ({ action: 'listing', decision: 'decline', target_kind: 'job', details });
    assert.equal(logItem(listing({ title: null, deleted: true })), s['mod.log.deletedJob']);
    assert.equal(logItem(listing({ title: 'Hlídání', deleted: true })), `${open}Hlídání${close}`);
    assert.equal(logItem(listing({ title: null, deleted: false })), '');
  }
  assert.equal(loadStrings('cs')['mod.log.item'], '„{text}“');
  assert.equal(loadStrings('en')['mod.log.item'], '“{text}”');
});

test('the lift dialog says the reports are closed, as with Restore', () => {
  const en = loadStrings('en');
  const cs = loadStrings('cs');
  assert.equal(en['mod.admin.liftBody'], 'This account can message people under 18 again. The reports about it are '
    + 'closed, as with Restore under Reports, and the people who reported it are told.');
  assert.match(cs['mod.admin.liftBody'], /Nahlášení na něj se uzavřou stejně jako po stisknutí Obnovit/);
  assert.ok(cs['mod.admin.liftBody'].includes(cs['mod.report.restore']) && cs['mod.admin.liftBody'].includes(cs['mod.tab.reports']));
  assert.ok(en['mod.admin.liftBody'].includes(en['mod.report.restore']) && en['mod.admin.liftBody'].includes(en['mod.tab.reports']));
  for (const s of [en, cs]) assert.doesNotMatch(s['mod.admin.liftBody'], /stay|zůstanou/);
});

test('the admin wording in czech is formal and names nobody after a preposition', () => {
  const cs = loadStrings('cs');
  const keys = Object.keys(cs).filter((k) => /^(mod\.admin|mod\.log\.item|mod\.job|mod\.reason|job\.mod|feed\.mod|notif\.moderation|refusal\.(not_admin|work_under_way|not_found|is_admin|moderator_minor|moderator_year_missing|query_short|reason_long|draft_job))/.test(k));
  assert.ok(keys.length > 50, `${keys.length} keys`);
  for (const k of keys) assertFormalCzech(cs[k], k);
  // Nothing in it says whether the admin, the employer or the author is a man or a woman.
  for (const k of keys) assert.doesNotMatch(cs[k], /\b(upravil|smazal|omezil|přidal|odebral|byl jste|byla jste)\b/i, k);
});

test('suspending and lifting send what the server takes, as the signed-in account', async () => {
  answer('admin_suspend_account', { user_id: USER, suspended: true, signed_out: true, hidden: { jobs: 2, posts: 1, comments: 0 } });
  assert.equal((await adminSuspend(USER, '  Podvodné nabídky  ', '2027-01-14T23:00:00.000Z')).suspended, true);
  await adminSuspend(USER, 'Spam', null);
  await adminSuspend(USER, 'Spam');
  answer('admin_lift_suspension', { user_id: USER, lifted: true, restored: { jobs: 2, posts: 1, comments: 0 }, kept_hidden: 0 });
  assert.equal((await adminLiftSuspension(USER, '  ')).lifted, true);
  await adminLiftSuspension(USER, 'Vyřešeno');
  answer('admin_suspension', { user_id: USER, suspended: false, current: null });
  assert.deepEqual((await adminSuspension(USER)).history, [], 'history is always a list');
  answer('admin_list_suspensions', null);
  assert.deepEqual(await adminSuspensions(), []);
  assert.deepEqual(said(), [
    ['/rest/v1/rpc/admin_suspend_account', { p_user: USER, p_reason: 'Podvodné nabídky', p_until: '2027-01-14T23:00:00.000Z' }],
    ['/rest/v1/rpc/admin_suspend_account', { p_user: USER, p_reason: 'Spam', p_until: null }],
    ['/rest/v1/rpc/admin_suspend_account', { p_user: USER, p_reason: 'Spam', p_until: null }],
    ['/rest/v1/rpc/admin_lift_suspension', { p_user: USER, p_reason: null }],
    ['/rest/v1/rpc/admin_lift_suspension', { p_user: USER, p_reason: 'Vyřešeno' }],
    ['/rest/v1/rpc/admin_suspension', { p_user: USER }],
    ['/rest/v1/rpc/admin_list_suspensions', {}],
  ]);
  for (const c of calls) assert.equal(c.auth, 'Bearer at');
  assert.equal(SUSPEND_REASON_MAX, 200);
});

test('an end date is the start of that day in Prague, summer or winter', () => {
  assert.equal(pragueMidnight('2027-01-15'), '2027-01-14T23:00:00.000Z');
  assert.equal(pragueMidnight('2027-07-15'), '2027-07-14T22:00:00.000Z');
  // The days the clocks change (at 2:00 and 3:00): midnight is still the old time.
  assert.equal(pragueMidnight('2027-03-28'), '2027-03-27T23:00:00.000Z');
  assert.equal(pragueMidnight('2027-10-31'), '2027-10-30T22:00:00.000Z');
  for (const bad of ['2027-02-30', '15.1.2027', '', null, undefined]) assert.equal(pragueMidnight(bad), null, String(bad));
});

test('a suspension end is after today and at most 10 years away (the server refuses anything else)', () => {
  assert.equal(SUSPEND_MAX_DAYS, 3650);
  assert.equal(suspensionEnd('2027-01-15', '2027-01-14', '2037-01-11'), '2027-01-14T23:00:00.000Z');
  assert.equal(suspensionEnd('2037-01-11', '2027-01-14', '2037-01-11'), pragueMidnight('2037-01-11'));
  for (const bad of ['2027-01-14', '2027-01-13', '2037-01-12', '10000-01-01', '+275760-09-13', '', null, 'infinity']) {
    assert.equal(suspensionEnd(bad, '2027-01-14', '2037-01-11'), null, String(bad));
  }
});

test('the Users tab: its route, its words and its refusals', () => {
  assert.deepEqual(parseRoute(`#/moderation/users?user=${USER}`).params, { section: 'users' });
  assert.equal(parseRoute(`#/moderation/users?user=${USER}`).query.get('user'), USER);
  assert.equal(href('moderation', { section: 'users' }, { user: USER }), `#/moderation/users?user=${USER}`);
  for (const lang of ['en', 'cs']) {
    useStrings(lang, loadStrings(lang));
    for (const d of ['suspend', 'lift_suspension', 'suspension_ended']) {
      const text = logAction({ action: 'admin', decision: d, target_kind: 'user' });
      assert.ok(text && text !== d, `${lang} ${d}`);
    }
  }
  useStrings('en', loadStrings('en'));
  assert.equal(hiddenText({ jobs: 2, posts: 1, comments: 0 }), '2 jobs, 1 post, 0 comments');
  assert.equal(hiddenText(null), '0 jobs, 0 posts, 0 comments');
  assert.equal(untilText(null), 'until an admin lifts it');
  assert.match(untilText('2027-01-14T23:00:00Z'), /^until /);
  assert.equal(suspendRefusal({ status: 403, hint: 'is_admin' }), "Admins can't be suspended.");
  assert.equal(suspendRefusal({ status: 403, hint: 'own_case' }), "You can't suspend your own account or lift its suspension.");
  assert.equal(suspendRefusal({ status: 409, hint: 'already_suspended' }), 'This account is suspended already. Refresh.');
  assert.equal(suspendRefusal({ status: 400, hint: 'reason_long' }), 'The reason can be at most 200 characters.');
  useStrings('cs', loadStrings('cs'));
  assert.equal(hiddenText({ jobs: 2, posts: 5, comments: 1 }), '2 nabídky, 5 příspěvků, 1 komentář');
  const cs = loadStrings('cs');
  for (const [k, v] of Object.entries(cs)) {
    if (k.startsWith('mod.users.') || k.startsWith('refusal.suspended') || k.startsWith('auth.err.suspended')
        || k.startsWith('notif.account_suspended.')) {
      for (const text of typeof v === 'string' ? [v] : Object.values(v)) {
        assertFormalCzech(text, k);
        assert.doesNotMatch(text, /\bti, kdo\b/i, k);
      }
    }
  }
});
