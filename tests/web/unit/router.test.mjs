import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  parseRoute, legacyRedirect, isAuthFragment, authCodeFromSearch, href, guardDecision, safeNext, sectionAnchor,
} from '../../../website/js/core/router.js';

const ID = '3f2504e0-4f89-11d3-9a0c-0305e82c3301';

test('old share links redirect', () => {
  assert.deepEqual(legacyRedirect('#job-3F2504E0-4F89-11D3-9A0C-0305E82C3301'), { hash: `#/job/${ID}` });
  assert.deepEqual(legacyRedirect(`#profile-${ID.toUpperCase()}`), { hash: `#/profile/${ID}` });
  assert.deepEqual(legacyRedirect('#faq'), { hash: '#/', scrollTo: 'faq' });
  for (const a of ['top', 'live', 'what']) assert.deepEqual(legacyRedirect(`#${a}`), { hash: '#/', scrollTo: a });
  assert.deepEqual(legacyRedirect('#install'), { hash: '#/download' });
  assert.equal(legacyRedirect('#/jobs'), null);
  assert.equal(legacyRedirect('#job-nope'), null);
  assert.equal(legacyRedirect(''), null);
});

test('routes parse', () => {
  const j = parseRoute(`#/job/${ID}`);
  assert.equal(j.name, 'job');
  assert.deepEqual(j.params, { id: ID });
  assert.equal(parseRoute(`#/job/${ID.toUpperCase()}`).params.id, ID);
  assert.equal(parseRoute('#/jobs?q=pes&loc=7').query.get('loc'), '7');
  assert.equal(parseRoute('#/jobs?q=pes&loc=7').name, 'jobs');
  assert.equal(parseRoute('').name, 'home');
  assert.equal(parseRoute('#').name, 'home');
  assert.equal(parseRoute('#/').name, 'home');
  assert.equal(parseRoute('#/nope').name, 'notFound');
  assert.equal(parseRoute('#/job/not-a-uuid').name, 'notFound');
  assert.equal(parseRoute('#/job').name, 'notFound');
  assert.equal(parseRoute('#/guide/').name, 'guide');
  assert.equal(parseRoute('#/sign-in?next=%23%2Fsaved').query.get('next'), '#/saved');
  assert.deepEqual(parseRoute(`#/messages/${ID}`), { name: 'messages', params: { id: ID }, query: new URLSearchParams() });
  assert.deepEqual(parseRoute('#/messages').params, {});
  assert.equal(parseRoute(`#/my-jobs/${ID}`).name, 'myJobs');
  assert.equal(parseRoute(`#/post-job/${ID}`).params.id, ID);
  assert.deepEqual(parseRoute('#/moderation/reports').params, { section: 'reports' });
  assert.deepEqual(parseRoute('#/moderation/log').params, { section: 'log' });
  assert.equal(parseRoute('#/moderation/other').name, 'notFound');
});

test('auth fragments are recognised', () => {
  assert.equal(isAuthFragment('#access_token=a&refresh_token=b&type=signup'), true);
  assert.equal(isAuthFragment('#error=access_denied&error_code=otp_expired&error_description=x'), true);
  assert.equal(isAuthFragment('#message=Confirmation+link+accepted'), true);
  assert.equal(isAuthFragment('#/jobs'), false);
  assert.equal(isAuthFragment('#/jobs?q=message='), false);
  assert.equal(isAuthFragment(''), false);
  assert.equal(authCodeFromSearch('?code=abc'), 'abc');
  assert.equal(authCodeFromSearch('?x=1&code=abc'), 'abc');
  assert.equal(authCodeFromSearch(''), null);
  assert.equal(authCodeFromSearch('?code='), null);
});

test('href builds hashes', () => {
  assert.equal(href('jobs', {}, { q: 'pes' }), '#/jobs?q=pes');
  assert.equal(href('home'), '#/');
  assert.equal(href('job', { id: ID }), `#/job/${ID}`);
  assert.equal(href('messages'), '#/messages');
  assert.equal(href('messages', { id: ID }), `#/messages/${ID}`);
  assert.equal(href('signIn', {}, { next: '#/saved' }), '#/sign-in?next=%23%2Fsaved');
  assert.equal(href('moderation', { section: 'reports' }), '#/moderation/reports');
  assert.equal(href('jobs', {}, new URLSearchParams('cat=tutoring&loc=2')), '#/jobs?cat=tutoring&loc=2');
  assert.equal(href('jobs', {}, { q: '', loc: null }), '#/jobs');
  for (const h of ['#/', '#/guide', `#/job/${ID}`, `#/profile/${ID}`, '#/sign-up', '#/my-jobs', `#/community/${ID}`]) {
    const r = parseRoute(h);
    assert.equal(href(r.name, r.params), h);
  }
});

test('guards send people to the right place', () => {
  const worker = { id: 'w', role: 'worker', isModerator: false };
  const employer = { id: 'e', role: 'employer', isModerator: false };
  assert.equal(guardDecision(undefined, null, '#/jobs', new URLSearchParams()), null);
  assert.deepEqual(guardDecision('worker', null, '#/saved', new URLSearchParams()),
    { redirect: '#/sign-in?next=%23%2Fsaved' });
  assert.deepEqual(guardDecision('signedIn', null, '#/me', new URLSearchParams()),
    { redirect: '#/sign-in?next=%23%2Fme' });
  assert.equal(guardDecision('signedIn', worker, '#/me', new URLSearchParams()), null);
  assert.deepEqual(guardDecision('worker', employer, '#/saved', new URLSearchParams()), { wrongRole: 'worker' });
  assert.deepEqual(guardDecision('employer', worker, '#/my-jobs', new URLSearchParams()), { wrongRole: 'employer' });
  // Signed out, Post a job opens the employer sign-up, not the worker one.
  assert.deepEqual(guardDecision('employer', null, '#/post-job', new URLSearchParams()),
    { redirect: '#/sign-up?role=employer&next=%23%2Fpost-job' });
  assert.equal(guardDecision('employer', employer, '#/my-jobs', new URLSearchParams()), null);
  assert.deepEqual(guardDecision('moderator', worker, '#/moderation', new URLSearchParams()), { notFound: true });
  assert.deepEqual(guardDecision('moderator', null, '#/moderation', new URLSearchParams()), { notFound: true });
  assert.equal(guardDecision('moderator', { ...worker, isModerator: true }, '#/moderation', new URLSearchParams()), null);
  assert.deepEqual(guardDecision('signedOut', worker, '#/sign-in', new URLSearchParams('next=#/saved')),
    { redirect: '#/saved' });
  assert.deepEqual(guardDecision('signedOut', worker, '#/sign-in', new URLSearchParams()), { redirect: '#/jobs' });
  assert.equal(guardDecision('signedOut', null, '#/sign-in', new URLSearchParams()), null);
});

test("signed in but the profile couldn't be loaded: never sent to Sign in or told the wrong role", () => {
  const unknown = { id: 'u', role: null, isModerator: false };
  const q = new URLSearchParams();
  assert.equal(guardDecision('signedIn', unknown, '#/messages', q), null);
  assert.deepEqual(guardDecision('worker', unknown, '#/saved', q), { retry: true });
  assert.deepEqual(guardDecision('employer', unknown, '#/my-jobs', q), { retry: true });
  assert.deepEqual(guardDecision('signedOut', unknown, '#/sign-in', q), { redirect: '#/jobs' });
  assert.deepEqual(guardDecision('moderator', unknown, '#/moderation', q), { notFound: true });
});

test('next only accepts this site\'s own screens', () => {
  assert.equal(safeNext('#/saved'), '#/saved');
  assert.equal(safeNext('#/jobs?q=pes'), '#/jobs?q=pes');
  assert.equal(safeNext('https://evil.example/'), null);
  assert.equal(safeNext('//evil.example'), null);
  assert.equal(safeNext('#/sign-in?next=x'), null);
  assert.equal(safeNext('#/nope'), null);
  assert.equal(safeNext(null), null);
});

test('settings sections and the email-off page', () => {
  assert.deepEqual(parseRoute('#/settings/emails').params, { section: 'emails' });
  assert.equal(parseRoute('#/settings/emails').name, 'settings');
  assert.equal(sectionAnchor(parseRoute('#/settings/emails')), 'settings-emails');
  assert.equal(sectionAnchor(parseRoute('#/settings')), null);
  assert.equal(parseRoute('#/settings/blocked').name, 'notFound');
  assert.deepEqual(parseRoute('#/moderation/reports').params, { section: 'reports' });
  assert.equal(parseRoute('#/moderation/emails').name, 'notFound');
  const r = parseRoute('#/email-off?t=AbC-_9&g=messages');
  assert.equal(r.name, 'emailOff');
  assert.equal(r.query.get('t'), 'AbC-_9');
  assert.equal(r.query.get('g'), 'messages');
  assert.equal(href('settings', { section: 'emails' }), '#/settings/emails');
  assert.equal(safeNext('#/settings/emails'), '#/settings/emails');
  assert.equal(isAuthFragment('#/email-off?t=x&g=messages'), false);
});
