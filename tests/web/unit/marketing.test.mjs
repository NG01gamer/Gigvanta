// Marketing: the campaign link kept until sign-up (core/utm.js), the admins'
// Marketing page calls (api/marketing.js), its pure helpers, the route and
// guard, the refusals in words and the page's strings.
import { test, beforeEach } from 'node:test';
import assert from 'node:assert/strict';
import { configure } from '../../../website/js/api/http.js';
import { acceptSession, signOut, accessToken, signUp } from '../../../website/js/api/auth.js';
import { readUtm, captureUtm, signupUtm, forgetUtm, UTM_KEY } from '../../../website/js/core/utm.js';
import * as mk from '../../../website/js/api/marketing.js';
import { parseRoute, href, guardDecision } from '../../../website/js/core/router.js';
import { errorMessage } from '../../../website/js/core/refusals.js';
import { useStrings, t, hasText } from '../../../website/js/core/i18n.js';
import { adTitle, adProblem, codedText, eventText, eventDetail, whyText, WHY_CODES, SECRETS, SHARED_SECRETS } from '../../../website/js/screens/marketing.js';
import { loadStrings } from './helpers.mjs';
import { assertFormalCzech } from './czech.mjs';

const ME = '11111111-1111-4111-8111-111111111111';
const AD = '3f2504e0-4f89-11d3-9a0c-0305e82c3301';
const MP4 = new Uint8Array([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6d, 0x70, 0x34, 0x32, 0, 0, 0, 0, 1, 2, 3]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0x10, 0x4a, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1, 0, 1]);
const HTML = new TextEncoder().encode('<html><script>alert(1)</script></html>');

let calls = [];
let answers = new Map();

beforeEach(async () => {
  calls = [];
  answers = new Map();
  globalThis.fetch = async (url, init = {}) => {
    const u = new URL(String(url));
    const body = typeof init.body === 'string' ? JSON.parse(init.body) : init.body;
    calls.push({ path: u.pathname, method: init.method || 'GET', body, auth: (init.headers || {}).Authorization });
    const a = answers.get(u.pathname);
    if (!a) return new Response(null, { status: 204 });
    if (a.bytes) return new Response(a.bytes, { status: 200 });
    return new Response(JSON.stringify(a.body), { status: a.status || 200, headers: { 'content-type': 'application/json' } });
  };
  configure({ url: 'http://sb.test', anonKey: 'anon', getToken: (o) => accessToken(o) });
  await signOut();
  calls = [];
  acceptSession({ accessToken: 'at', refreshToken: 'rt', expiresAt: Math.floor(Date.now() / 1000) + 3600,
                  user: { id: ME, email: 'me@example.com' } });
});

const answer = (fn, body, status = 200) => answers.set(`/rest/v1/rpc/${fn}`, { body, status });

/** A Storage stand-in: a Map with the Web Storage calls; `broken` throws on every call. */
function memoryStorage({ broken = false } = {}) {
  const m = new Map();
  const guard = () => { if (broken) throw new Error('SecurityError'); };
  return {
    map: m,
    getItem: (k) => { guard(); return m.has(k) ? m.get(k) : null; },
    setItem: (k, v) => { guard(); m.set(k, String(v)); },
    removeItem: (k) => { guard(); m.delete(k); },
  };
}

// ---------------------------------------------------------------------------
// the campaign link, kept until sign-up
// ---------------------------------------------------------------------------

test('a campaign link is read once, checked like the server does, and only its two values kept', () => {
  assert.deepEqual(readUtm('?utm_campaign=jaro-2027&utm_source=tiktok'), { utm_campaign: 'jaro-2027', utm_source: 'tiktok' });
  assert.deepEqual(readUtm('?utm_source=tiktok&utm_campaign=abc&utm_medium=x&fbclid=y'),
    { utm_campaign: 'abc', utm_source: 'tiktok' });
  // A source that doesn't fit is left out (the server counts it as "unknown").
  assert.deepEqual(readUtm('?utm_campaign=jaro&utm_source=Bad%20One'), { utm_campaign: 'jaro' });
  assert.deepEqual(readUtm('?utm_campaign=jaro&utm_source=' + 'x'.repeat(21)), { utm_campaign: 'jaro' });
  for (const bad of ['', '?', '?utm_source=tiktok', '?utm_campaign=ab', '?utm_campaign=Jaro', '?utm_campaign=jaro%202027',
    `?utm_campaign=${'a'.repeat(41)}`, '?utm_campaign=<script>', null, undefined]) {
    assert.equal(readUtm(bad), null, String(bad));
  }
});

test('boot keeps a new link in the tab, an address without one leaves it, and sign-up forgets it', () => {
  const s = memoryStorage();
  assert.equal(captureUtm('', s), null);
  assert.equal(s.map.size, 0);
  captureUtm('?utm_campaign=jaro&utm_source=tiktok', s);
  assert.deepEqual(JSON.parse(s.map.get(UTM_KEY)), { utm_campaign: 'jaro', utm_source: 'tiktok' });
  captureUtm('?q=pes', s);
  assert.deepEqual(signupUtm(s), { utm_campaign: 'jaro', utm_source: 'tiktok' });
  captureUtm('?utm_campaign=leto', s);
  assert.deepEqual(signupUtm(s), { utm_campaign: 'leto' });
  forgetUtm(s);
  assert.equal(s.map.size, 0);
  assert.equal(signupUtm(s), null);
  // Whatever else is in the tab's storage is never sent.
  s.map.set(UTM_KEY, JSON.stringify({ utm_campaign: 'jaro', utm_source: 'x y', email: 'a@b.c' }));
  assert.deepEqual(signupUtm(s), { utm_campaign: 'jaro' });
  s.map.set(UTM_KEY, '{nonsense');
  assert.equal(signupUtm(s), null);
  // Storage that can't be used is simply not used.
  const broken = memoryStorage({ broken: true });
  assert.deepEqual(captureUtm('?utm_campaign=jaro', broken), { utm_campaign: 'jaro' });
  assert.equal(signupUtm(broken), null);
  assert.doesNotThrow(() => forgetUtm(broken));
  assert.equal(signupUtm(null), null);
});

test('sign-up sends the link with the account details, and nothing else of it', async () => {
  await signOut();
  answers.set('/auth/v1/signup', { body: {} });
  await signUp({ email: ' a@example.com ', password: 'Heslo-123456', fullName: 'Jana', role: 'worker', birthYear: '2008',
                 attribution: { utm_campaign: 'jaro', utm_source: 'tiktok', email: 'x' } });
  const sent = calls.find((c) => c.path === '/auth/v1/signup').body;
  assert.deepEqual(sent.data, { full_name: 'Jana', role: 'worker', birth_year: 2008, utm_campaign: 'jaro', utm_source: 'tiktok' });
  calls = [];
  await signUp({ email: 'b@example.com', password: 'Heslo-123456', fullName: 'Firma', role: 'employer' });
  assert.deepEqual(calls.find((c) => c.path === '/auth/v1/signup').body.data, { full_name: 'Firma', role: 'employer' });
});

// ---------------------------------------------------------------------------
// the calls
// ---------------------------------------------------------------------------

test('each Marketing call sends what the server takes, as the signed-in admin', async () => {
  answer('marketing_overview', { settings: { automation_enabled: false }, counts: { pending_review: 2 }, accounts: [],
                                 events: [], ai_spend_month_usd: 1.5, campaigns_active: 1 });
  const ov = await mk.overview();
  assert.deepEqual(ov, { settings: { automation_enabled: false }, counts: { pending_review: 2 }, accounts: [], events: [],
                         aiSpend: 1.5, campaignsActive: 1 });
  answer('marketing_list_ads', [{ id: AD }]);
  assert.deepEqual(await mk.listAds('pending_review', 20), [{ id: AD }]);
  answer('marketing_review', { id: AD, status: 'approved' });
  await mk.reviewAd(AD, 'approve', '   ');
  await mk.reviewAd(AD, 'reject', ' Slabý úvod ');
  const at = new Date('2027-01-05T17:00:00Z');
  await mk.scheduleAd(AD, 'youtube', at);
  await mk.withdrawAd(AD);
  answer('marketing_save_campaign', 'c1');
  assert.equal(await mk.saveCampaign({ name: 'Jaro' }), 'c1');
  answer('marketing_list_campaigns', null);
  assert.deepEqual(await mk.listCampaigns(), []);
  await mk.updateSettings({ concepts_per_day: 2 });
  answer('marketing_emergency_stop', { settings: { emergency_stop: true }, unscheduled: 3 });
  assert.deepEqual(await mk.emergencyStop(1), { settings: { emergency_stop: true }, unscheduled: 3 });
  await mk.listEvents(10);
  answer('marketing_analytics', { days: 7, since: '2026-12-06', ads: [1], signups: null, variants: [] });
  assert.deepEqual(await mk.analytics(7), { days: 7, since: '2026-12-06', ads: [1], signups: [], variants: [] });
  await mk.setAccount('tiktok', '  @gigvanta ');
  assert.deepEqual(calls.map((c) => [c.path.replace('/rest/v1/rpc/', ''), c.body]), [
    ['marketing_overview', {}],
    ['marketing_list_ads', { p_status: 'pending_review', p_limit: 20 }],
    ['marketing_review', { p_ad: AD, p_decision: 'approve', p_note: null }],
    ['marketing_review', { p_ad: AD, p_decision: 'reject', p_note: 'Slabý úvod' }],
    ['marketing_schedule', { p_ad: AD, p_platform: 'youtube', p_at: '2027-01-05T17:00:00.000Z' }],
    ['marketing_withdraw', { p_ad: AD }],
    ['marketing_save_campaign', { p: { name: 'Jaro' } }],
    ['marketing_list_campaigns', {}],
    ['marketing_update_settings', { p: { concepts_per_day: 2 } }],
    ['marketing_emergency_stop', { p_on: true }],
    ['marketing_events_list', { p_limit: 10 }],
    ['marketing_analytics', { p_days: 7 }],
    ['marketing_set_account', { p_platform: 'tiktok', p_handle: '@gigvanta' }],
  ]);
  for (const c of calls) assert.equal(c.auth, 'Bearer at');
});

test('nothing here can start paid advertising', () => {
  // No call takes a budget for ads, and the settings the page sends never hold one.
  const res = mk.checkSettings({ concepts_per_day: '1', variants_per_concept: '2', formats: ['vertical'], languages: ['cs'],
                                 ai_enabled: false, ai_monthly_budget_usd: '0', paid_ads_budget_czk: 500 });
  assert.equal(res.ok, true);
  assert.equal('paid_ads_budget_czk' in res.changes, false);
  assert.equal(Object.keys(mk).some((k) => /paid|spend|budget/i.test(k)), false);
});

test('a preview is downloaded with the admin\'s session and typed by its bytes only', async () => {
  const path = `ads/2026-12-12/${AD}.mp4`;
  const made = [];
  const makeUrl = (blob) => { made.push(blob); return `blob:test/${made.length}`; };
  answers.set(`/storage/v1/object/authenticated/marketing/${path.split('/').join('/')}`, { bytes: MP4 });
  const v = await mk.loadMedia(path, { makeUrl });
  assert.deepEqual(v, { kind: 'video', type: 'video/mp4', url: 'blob:test/1' });
  assert.equal(made[0].type, 'video/mp4');
  assert.equal(calls[0].method, 'GET');
  assert.equal(calls[0].auth, 'Bearer at');
  const jpg = `ads/2026-12-12/${AD}.jpg`;
  answers.set(`/storage/v1/object/authenticated/marketing/${jpg}`, { bytes: JPEG });
  assert.equal((await mk.loadMedia(jpg, { makeUrl })).kind, 'image');
  // Stored as an MP4 but really a web page: no URL at all.
  const bad = `ads/2026-12-12/${AD}-b.mp4`;
  answers.set(`/storage/v1/object/authenticated/marketing/${bad}`, { bytes: HTML });
  assert.deepEqual(await mk.loadMedia(bad, { makeUrl }), { kind: 'refused' });
  // A path that isn't the generator's is never fetched.
  calls = [];
  for (const p of ['../id-documents/x.jpg', `ads/2026-12-12/${AD}.html`, 'other/2026-12-12/a.mp4', null, `ads/x/${AD}.mp4`]) {
    assert.deepEqual(await mk.loadMedia(p, { makeUrl }), { kind: 'refused' }, String(p));
  }
  assert.equal(calls.length, 0);
  assert.equal(mk.mediaType(new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0])), 'image/png');
  assert.equal(mk.mediaType(new Uint8Array([0x25, 0x50, 0x44, 0x46, 0x2d])), null, 'a PDF is not a preview');
});

// ---------------------------------------------------------------------------
// the page's helpers
// ---------------------------------------------------------------------------

test('the check report reads in any of the generator\'s shapes', () => {
  assert.deepEqual(mk.checkSummary({ passed: ['30 s long', 'H.264'], failed: [] }),
    { state: 'passed', passed: ['30 s long', 'H.264'], failed: [] });
  assert.deepEqual(mk.checkSummary({ ok: ['a'], fails: ['loudness -9 LUFS'] }),
    { state: 'failed', passed: ['a'], failed: ['loudness -9 LUFS'] });
  assert.deepEqual(mk.checkSummary({ checks: [{ name: 'facts', ok: true }, { label: 'length', passed: false }] }),
    { state: 'failed', passed: ['facts'], failed: ['length'] });
  assert.equal(mk.checkSummary({ passed: true }).state, 'passed');
  assert.equal(mk.checkSummary({ ok: false }).state, 'failed');
  for (const r of [null, undefined, 'ok', [1], {}]) assert.equal(mk.checkSummary(r).state, 'unknown');
});

// An ad as the generator stores it (marketing/worker/generate.mjs adRow and conceptRecord,
// marketing/src/story.mjs buildConcept, marketing/check), trimmed of its captions and storyboard.
const GENERATED = {
  template: 'feature15', lang: 'cs', format: 'vertical', variant: 'A',
  concept: {
    version: 1, template: 'feature15', objective: 'feature', audience: 'workers', lang: 'cs', variant: 'A',
    feature: 'messages',
    hook: { id: 'ask-employer', source: 'library', facts: ['messages'],
            lines: [{ text: 'Otázka k nabídce?', accent: '' }, { text: 'Napište zaměstnavateli.', accent: 'Napište' }] },
    lines: [
      { slot: 'line', fact: 'messages', text: 'Pište si se zaměstnavatelem', accent: 'Pište' },
      { slot: 'sub', fact: 'chat-safety-note', text: 'V chatu s dospělým uvidíte bezpečnostní tipy', accent: 'bezpečnostní' },
      { slot: 'slogan1', fact: 'slogan', text: 'Začněte v malém.', accent: '' },
      { slot: 'slogan2', fact: 'slogan', text: 'Dojděte dál.', accent: '' },
      { slot: 'cta', fact: 'cta-find-work', text: 'Najít práci', accent: '' },
      { slot: 'sample', fact: 'sample-data', text: 'Ukázka s vymyšlenými daty', accent: '' },
    ],
    screens: ['phone-chat'], url: 'gigvanta.eu', utm_campaign: 'organic-2026-12', format: 'vertical',
    facts_used: ['messages', 'chat-safety-note', 'slogan', 'cta-find-work', 'sample-data'],
  },
  check_report: { passed: 3, failed: 0, fails: [], checked_at: '2026-12-12T05:20:00.000Z',
                  ok: ['concept: known template (feature15)', 'hook ask-employer: is the library hook, word for word',
                       'line: "Pište si se zaměstnavatelem" is a phrasing of messages'] },
};

test('the generator\'s concept gives its opening, its lines and the facts each one uses', () => {
  const c = GENERATED.concept;
  assert.deepEqual(mk.conceptLines(c), { hook: 'Otázka k nabídce? Napište zaměstnavateli.', lines: [
    'Pište si se zaměstnavatelem', 'V chatu s dospělým uvidíte bezpečnostní tipy', 'Začněte v malém.', 'Dojděte dál.',
    'Najít práci', 'Ukázka s vymyšlenými daty'] });
  assert.deepEqual(mk.conceptFacts(c), ['messages', 'chat-safety-note', 'slogan', 'cta-find-work', 'sample-data']);
  assert.deepEqual(mk.conceptFactWords(c), [
    { id: 'messages', words: ['Otázka k nabídce? Napište zaměstnavateli.', 'Pište si se zaměstnavatelem'] },
    { id: 'chat-safety-note', words: ['V chatu s dospělým uvidíte bezpečnostní tipy'] },
    { id: 'slogan', words: ['Začněte v malém.', 'Dojděte dál.'] },
    { id: 'cta-find-work', words: ['Najít práci'] },
    { id: 'sample-data', words: ['Ukázka s vymyšlenými daty'] },
  ]);
  // Without facts_used (an older concept), the hook's and the lines' facts, in order, once each;
  // a fact a line uses that facts_used left out is listed too.
  const { facts_used: _, ...older } = c;
  assert.deepEqual(mk.conceptFacts(older), ['messages', 'chat-safety-note', 'slogan', 'cta-find-work', 'sample-data']);
  assert.deepEqual(mk.conceptFacts({ ...c, facts_used: ['slogan'] }),
    ['slogan', 'messages', 'chat-safety-note', 'cta-find-work', 'sample-data']);
  assert.deepEqual(mk.checkSummary(GENERATED.check_report), { state: 'passed', passed: GENERATED.check_report.ok, failed: [] });
  assert.deepEqual(mk.checkSummary({ passed: 1, failed: 1, ok: ['a'], fails: ['line: "Nejlepší" uses a NEVER word'] }),
    { state: 'failed', passed: ['a'], failed: ['line: "Nejlepší" uses a NEVER word'] });
});

test('a concept of another shape, or none, still reads', () => {
  assert.deepEqual(mk.conceptFacts({ facts: ['small-jobs', { id: 'free' }, 3, ''] }), ['small-jobs', 'free']);
  assert.deepEqual(mk.conceptFacts({ facts_used: 'messages', hook: { facts: 'x' }, lines: [null, 4] }), []);
  for (const c of [null, undefined, 'x', [], {}]) {
    assert.deepEqual(mk.conceptFacts(c), []);
    assert.deepEqual(mk.conceptFactWords(c), []);
    assert.deepEqual(mk.conceptLines(c), { hook: '', lines: [] });
  }
  assert.deepEqual(mk.conceptLines({ hook: [{ text: 'Brigáda' }, { text: 'už od 15 let?' }], lines: ['Zdarma.', { text: 'Bez poplatků.' }, 4] }),
    { hook: 'Brigáda už od 15 let?', lines: ['Zdarma.', 'Bez poplatků.'] });
  assert.deepEqual(mk.conceptLines({ hook: 'A first job' }), { hook: 'A first job', lines: [] });
  assert.deepEqual(mk.conceptLines({ hook: { text: 'A first job' } }), { hook: 'A first job', lines: [] });
  assert.deepEqual(mk.conceptLines({ hook: { lines: [{ text: 'Brigáda' }, 'už od 15 let?', null] } }),
    { hook: 'Brigáda už od 15 let?', lines: [] });
});

test('a campaign has a link for each of its platforms, or one without a source', () => {
  assert.deepEqual(mk.campaignLinks({ utm_campaign: 'jaro-2027', platforms: ['youtube', 'tiktok'] }), [
    { platform: 'youtube', url: 'https://gigvanta.eu/?utm_campaign=jaro-2027&utm_source=youtube' },
    { platform: 'tiktok', url: 'https://gigvanta.eu/?utm_campaign=jaro-2027&utm_source=tiktok' }]);
  assert.deepEqual(mk.campaignLinks({ utm_campaign: 'jaro-2027', platforms: [] }),
    [{ platform: null, url: 'https://gigvanta.eu/?utm_campaign=jaro-2027' }]);
  assert.deepEqual(mk.campaignLinks({ utm_campaign: 'jaro-2027', platforms: ['myspace'] }),
    [{ platform: null, url: 'https://gigvanta.eu/?utm_campaign=jaro-2027' }]);
});

test('the calendar prints Prague\'s clock, as it groups by Prague\'s day', () => {
  assert.equal(mk.pragueTime('2026-12-12T17:30:00Z', 'en'), '18:30');
  assert.equal(mk.pragueTime('2026-07-01T16:05:00Z', 'cs'), '18:05');
  assert.equal(mk.pragueTime('nope', 'en'), '');
  const now = new Date('2026-12-12T10:00:00Z');
  assert.equal(mk.isOverdue({ status: 'scheduled', scheduled_for: '2026-12-12T09:00:00Z' }, now), true);
  assert.equal(mk.isOverdue({ status: 'scheduled', scheduled_for: '2026-12-12T11:00:00Z' }, now), false);
  assert.equal(mk.isOverdue({ status: 'published', scheduled_for: '2026-12-12T09:00:00Z' }, now), false);
});

test('the calendar groups the next and the last 30 days by day in Prague', () => {
  const now = new Date('2026-12-12T10:00:00Z');
  const ads = [
    { id: 1, status: 'scheduled', scheduled_for: '2026-12-12T23:30:00Z' }, // 13 Dec in Prague
    { id: 2, status: 'scheduled', scheduled_for: '2026-12-12T15:00:00Z' },
    { id: 3, status: 'scheduled', scheduled_for: '2026-12-12T12:00:00Z' },
    { id: 4, status: 'scheduled', scheduled_for: '2027-02-20T12:00:00Z' }, // beyond 30 days
    { id: 5, status: 'published', published_at: '2026-12-10T09:00:00Z' },
    { id: 6, status: 'published', published_at: '2026-12-11T09:00:00Z' },
    { id: 7, status: 'published', published_at: '2026-10-01T09:00:00Z' }, // too long ago
    { id: 8, status: 'approved', scheduled_for: '2026-12-13T09:00:00Z' },
  ];
  const { next, last } = mk.calendarDays(ads, now);
  assert.deepEqual(next.map((d) => [d.day, d.ads.map((a) => a.id)]), [['2026-12-12', [3, 2]], ['2026-12-13', [1]]]);
  assert.deepEqual(last.map((d) => [d.day, d.ads.map((a) => a.id)]), [['2026-12-11', [6]], ['2026-12-10', [5]]]);
  assert.equal(mk.pragueDay('2026-06-30T22:30:00Z'), '2026-07-01');
  assert.equal(mk.pragueDay('nope'), '');
});

test('sign-ups add up per campaign and source, and per day, and bars never overflow', () => {
  const rows = [
    { day: '2026-12-11', utm_campaign: 'jaro', campaign_name: 'Jaro', utm_source: 'tiktok', role: 'worker', count: 2 },
    { day: '2026-12-12', utm_campaign: 'jaro', campaign_name: 'Jaro', utm_source: 'tiktok', role: 'employer', count: 1 },
    { day: '2026-12-12', utm_campaign: 'jaro', campaign_name: 'Jaro', utm_source: 'unknown', role: 'unknown', count: 4 },
  ];
  assert.deepEqual(mk.signupsBySource(rows), [
    { utm_campaign: 'jaro', campaign_name: 'Jaro', utm_source: 'unknown', organic: false, month: null, worker: 0, employer: 0, unknown: 4, total: 4 },
    { utm_campaign: 'jaro', campaign_name: 'Jaro', utm_source: 'tiktok', organic: false, month: null, worker: 2, employer: 1, unknown: 0, total: 3 },
  ]);
  assert.deepEqual(mk.signupsByDay(rows), [{ day: '2026-12-12', total: 5 }, { day: '2026-12-11', total: 2 }]);
  assert.equal(mk.barShare(5, 10), 50);
  assert.equal(mk.barShare(1, 1000), 1, 'a small number still shows');
  assert.equal(mk.barShare(20, 10), 100);
  assert.equal(mk.barShare(0, 10), 0);
  assert.equal(mk.barShare(5, 0), 0);
});

test('sign-ups from posts without a campaign are their month\'s, never a campaign\'s', () => {
  // As rpc/marketing_analytics sends them (20261227200000_marketing_organic.sql).
  const rows = [
    { day: '2026-12-11', utm_campaign: 'organic-2026-12', campaign_id: null, campaign_name: null, utm_source: 'tiktok', role: 'worker', count: 2, organic: true, month: '2026-12' },
    { day: '2026-12-01', utm_campaign: 'organic-2026-11', campaign_id: null, campaign_name: null, utm_source: 'tiktok', role: 'employer', count: 1, organic: true, month: '2026-11' },
    { day: '2026-12-11', utm_campaign: 'jaro', campaign_id: 'c1', campaign_name: 'Jaro', utm_source: 'tiktok', role: 'worker', count: 1, organic: false, month: null },
    // An older server's row: known by its name, and a campaign's name on it is not taken.
    { day: '2026-12-10', utm_campaign: 'organic-2026-12', campaign_name: 'Stará', utm_source: 'youtube', role: 'unknown', count: 5 },
  ];
  assert.deepEqual(mk.signupsBySource(rows).map((x) => [x.utm_campaign, x.utm_source, x.organic, x.month, x.campaign_name, x.total]), [
    ['organic-2026-12', 'youtube', true, '2026-12', null, 5],
    ['organic-2026-12', 'tiktok', true, '2026-12', null, 2],
    ['jaro', 'tiktok', false, null, 'Jaro', 1],
    ['organic-2026-11', 'tiktok', true, '2026-11', null, 1],
  ]);
  assert.deepEqual(mk.signupsByDay(rows).map((x) => x.total), [3, 5, 1]);
  assert.ok(mk.isOrganic('organic-2026-12') && !mk.isOrganic('organic-2026-13') && !mk.isOrganic('jaro') && !mk.isOrganic(null));
  assert.equal(mk.monthLabel('2026-12', 'en'), 'December 2026');
  assert.equal(mk.monthLabel('2026-12', 'cs'), 'prosinec 2026');
  assert.equal(mk.monthLabel('2026-1', 'en'), '');
  for (const lang of ['en', 'cs']) {
    useStrings(lang, loadStrings(lang));
    assert.equal(t('mkt.analytics.organicRow', { month: mk.monthLabel('2026-12', lang) }),
      lang === 'en' ? 'Posts without a campaign, December 2026' : 'Příspěvky bez kampaně, prosinec 2026');
  }
});

test('the forms check what the server checks', () => {
  const good = { concepts_per_day: '3', variants_per_concept: '2', formats: ['square', 'vertical'], languages: ['en', 'cs'],
                 ai_enabled: true, ai_monthly_budget_usd: '12.5' };
  assert.deepEqual(mk.checkSettings(good).changes, { concepts_per_day: 3, variants_per_concept: 2,
    formats: ['vertical', 'square'], languages: ['cs', 'en'], ai_enabled: true, ai_monthly_budget_usd: 12.5 });
  const errs = (over) => Object.keys(mk.checkSettings({ ...good, ...over }).errors);
  assert.deepEqual(errs({ concepts_per_day: '11' }), ['concepts_per_day']);
  assert.deepEqual(errs({ concepts_per_day: '' }), ['concepts_per_day']);
  assert.deepEqual(errs({ variants_per_concept: '1.5' }), ['variants_per_concept']);
  assert.deepEqual(errs({ formats: [] }), ['formats']);
  assert.deepEqual(errs({ languages: [] }), ['languages']);
  assert.deepEqual(errs({ ai_monthly_budget_usd: '50.01' }), ['ai_monthly_budget_usd']);
  assert.deepEqual(errs({ ai_monthly_budget_usd: '1.234' }), ['ai_monthly_budget_usd']);
  assert.deepEqual(errs({ ai_monthly_budget_usd: '' }), ['ai_monthly_budget_usd']);

  const camp = { name: '  Jaro   2027 ', objective: 'worker_signups', audience: 'workers', languages: ['en', 'cs'],
                 platforms: ['youtube', 'tiktok', 'myspace'], status: 'draft', utm_campaign: ' jaro-2027 ',
                 starts_on: '2027-03-01', ends_on: '', notes: '  ' };
  assert.deepEqual(mk.checkCampaign(camp).fields, { name: 'Jaro 2027', objective: 'worker_signups', audience: 'workers',
    languages: ['cs', 'en'], platforms: ['tiktok', 'youtube'], status: 'draft', utm_campaign: 'jaro-2027',
    starts_on: '2027-03-01', ends_on: null, notes: null });
  assert.equal(mk.checkCampaign({ ...camp, id: 'c1' }).fields.id, 'c1');
  const cerr = (over) => Object.keys(mk.checkCampaign({ ...camp, ...over }).errors);
  assert.deepEqual(cerr({ name: ' ' }), ['name']);
  assert.deepEqual(cerr({ name: 'x'.repeat(81) }), ['name']);
  assert.deepEqual(cerr({ utm_campaign: 'Jaro' }), ['utm_campaign']);
  assert.deepEqual(cerr({ utm_campaign: 'ab' }), ['utm_campaign']);
  // organic- names are the posts' without a campaign; one a campaign already had stays its own.
  assert.equal(mk.checkCampaign({ ...camp, utm_campaign: 'organic-2027-01' }).errors.utm_campaign, 'mkt.err.campaignUtmOrganic');
  assert.equal(mk.checkCampaign({ ...camp, utm_campaign: 'organic-x' }).errors.utm_campaign, 'mkt.err.campaignUtmOrganic');
  assert.equal(mk.checkCampaign({ ...camp, id: 'c1', current_utm: 'jaro', utm_campaign: 'organic-x' }).errors.utm_campaign,
    'mkt.err.campaignUtmOrganic');
  assert.equal(mk.checkCampaign({ ...camp, id: 'c1', current_utm: 'organic-2001-01', utm_campaign: 'organic-2001-01' }).fields.utm_campaign,
    'organic-2001-01');
  assert.ok(!('current_utm' in mk.checkCampaign({ ...camp, id: 'c1', current_utm: 'jaro' }).fields));
  assert.deepEqual(cerr({ ends_on: '2027-02-01' }), ['ends_on']);
  assert.deepEqual(cerr({ notes: 'x'.repeat(2001) }), ['notes']);
  assert.deepEqual(cerr({ objective: 'sales', audience: 'kids', status: 'live', languages: [] }),
    ['objective', 'audience', 'languages', 'status']);

  assert.equal(mk.localDateTime('2027-01-05', '18:30').getHours(), 18);
  assert.equal(mk.localDateTime('2027-01-05', ''), null);
  assert.equal(mk.localDateTime('5.1.2027', '18:30'), null);
  assert.equal(mk.campaignLink('jaro-2027', 'tiktok'), 'https://gigvanta.eu/?utm_campaign=jaro-2027&utm_source=tiktok');
});

// ---------------------------------------------------------------------------
// the route, the refusals and the words
// ---------------------------------------------------------------------------

test('the Marketing route has its sections, and only admins get in', () => {
  assert.deepEqual(parseRoute('#/marketing'), { name: 'marketing', params: {}, query: new URLSearchParams() });
  for (const s of ['queue', 'calendar', 'campaigns', 'accounts', 'analytics', 'brand', 'log']) {
    assert.deepEqual(parseRoute(`#/marketing/${s}`).params, { section: s });
    assert.equal(href('marketing', { section: s }), `#/marketing/${s}`);
  }
  assert.equal(parseRoute('#/marketing/overview').name, 'notFound');
  assert.equal(parseRoute('#/marketing/paid-ads').name, 'notFound');
  const q = new URLSearchParams();
  const worker = { id: 'w', role: 'worker', isModerator: false, isAdmin: false };
  assert.deepEqual(guardDecision('admin', null, '#/marketing', q), { notFound: true });
  assert.deepEqual(guardDecision('admin', { ...worker, isModerator: true }, '#/marketing', q), { notFound: true });
  assert.equal(guardDecision('admin', { ...worker, isModerator: true, isAdmin: true }, '#/marketing', q), null);
});

test('Marketing refusals have their own words, and the fallback is the page\'s', () => {
  for (const h of ['ad_not_pending', 'ad_not_approved', 'ad_not_withdrawable', 'bad_platform', 'bad_time', 'note_long',
    'paid_ads_off', 'emergency_stopped', 'stop_separate', 'bad_concepts', 'campaign_utm', 'utm_taken', 'utm_locked',
    'bad_handle', 'not_admin']) {
    assert.deepEqual(errorMessage({ status: 403, hint: h }, 'marketing'), { key: `refusal.${h}` });
  }
  assert.deepEqual(errorMessage({ status: 500 }, 'marketing'), { key: 'error.marketing' });
  const en = loadStrings('en');
  assert.equal(en['refusal.paid_ads_off'], 'Paid advertising is off. Turning it on is a separate decision, not a setting.');
});

test('the page names ads, the log and the secrets in both languages, in formal Czech', () => {
  for (const lang of ['en', 'cs']) {
    useStrings(lang, loadStrings(lang));
    const title = adTitle({ template: 'ad30', lang: 'cs', format: 'vertical', variant: 'B' });
    assert.equal(title, lang === 'en' ? '30-second ad · Czech · 9:16 vertical · Version B'
      : '30sekundová reklama · Čeština · 9:16 na výšku · Verze B');
    assert.equal(adTitle({ template: 'static', lang: 'en', format: 'static-square', variant: 'A' }),
      lang === 'en' ? 'Picture ad · English · 1:1 square · Version A' : 'Obrázková reklama · Angličtina · 1:1 čtverec · Verze A');
    assert.equal(adTitle({ template: 'ad30', lang: 'cs', format: 'square' }),
      lang === 'en' ? '30-second ad · Czech · 1:1 square' : '30sekundová reklama · Čeština · 1:1 čtverec');
    assert.equal(eventText({ kind: 'emergency_stop_on' }), lang === 'en' ? 'Emergency stop' : 'Nouzové zastavení');
    assert.equal(eventText({ kind: 'something_new' }), 'something_new');
    // Every kind the generator, the publisher and the statistics write has words (marketing/worker).
    for (const kind of ['ad_created', 'generate_done', 'render_failed', 'check_failed', 'files_removed', 'metrics_collected',
      'publish_refused', 'publish_skipped', 'publish_failed', 'published']) {
      assert.notEqual(eventText({ kind }), kind, `${lang} ${kind}`);
    }
    assert.equal(eventDetail({ kind: 'ad_created', details: { template: 'ad30', lang: 'cs', format: 'vertical', variant: 'B', hook: 'first-job-15' } }),
      title);
    assert.equal(eventDetail({ kind: 'render_failed', details: { template: 'hire20', lang: 'en', format: 'landscape', error: 'ffmpeg exited 1' } }),
      lang === 'en' ? '20-second ad for employers · English · 16:9 landscape · ffmpeg exited 1'
        : '20sekundová reklama pro zaměstnavatele · Angličtina · 16:9 na šířku · ffmpeg exited 1');
    assert.equal(eventDetail({ kind: 'check_failed', details: { template: 'ad30', lang: 'cs', format: 'square', fails: ['a', 'b'] } }),
      lang === 'en' ? '30-second ad · Czech · 1:1 square · Failed checks: 2' : '30sekundová reklama · Čeština · 1:1 čtverec · Neprošlé kontroly: 2');
    assert.equal(eventDetail({ kind: 'generate_done', details: { date: '2026-12-12', made: 4, failed: 1 } }),
      lang === 'en' ? 'Made: 4 · Left out: 1' : 'Připraveno: 4 · Vynecháno: 1');
    assert.equal(eventDetail({ kind: 'files_removed', details: { ads: 3, files: 9 } }), lang === 'en' ? 'Files: 9' : 'Soubory: 9');
    const notConnected = lang === 'en' ? 'Add the platform\'s secrets (listed under Accounts); until then the ad stays scheduled.'
      : 'Přidejte tajné položky sítě (najdete je v části Účty); do té doby reklama zůstane naplánovaná.';
    // An older skip (its reason was its code) and a new one read the same.
    assert.equal(eventDetail({ kind: 'publish_skipped', source: 'publisher', details: { platform: 'tiktok', reason: 'not_connected' } }),
      `TikTok · ${notConnected}`);
    assert.equal(eventDetail({ kind: 'publish_skipped', source: 'publisher', details: { code: 'not_connected', platform: 'tiktok', reason: 'not_connected' } }),
      `TikTok · ${notConnected}`);
    // Refusals: a sentence per code; an older refusal shows the reason it stored, as does a code this page doesn't know.
    assert.equal(eventDetail({ kind: 'publish_refused', source: 'publisher', details: { code: 'not_scheduled', reason: 'not approved and scheduled by a person' } }),
      lang === 'en' ? 'It isn\'t an ad a person approved and scheduled, so it wasn\'t posted.'
        : 'Tuto reklamu nikdo neschválil a nenaplánoval, proto se nezveřejnila.');
    assert.equal(eventDetail({ kind: 'publish_refused', source: 'publisher', details: { code: 'unknown_platform', platform: 'myspace', reason: 'unknown platform myspace' } }),
      lang === 'en' ? 'myspace · The publisher has no connection for this platform.' : 'myspace · Pro tuto síť zveřejňování nemá připojení.');
    assert.equal(eventDetail({ kind: 'publish_refused', source: 'publisher', details: { reason: 'not approved and scheduled by a person' } }),
      'not approved and scheduled by a person');
    assert.equal(eventDetail({ kind: 'publish_refused', source: 'publisher', details: { code: 'something_new', reason: 'a new reason' } }), 'a new reason');
    // Failures: a known code's sentence instead of the stored English, a platform's own message as it is.
    assert.equal(eventDetail({ kind: 'publish_failed', source: 'publisher', details: { code: 'video_only', platform: 'youtube', error: 'YouTube takes videos only' } }),
      lang === 'en' ? 'YouTube · YouTube takes videos only. Schedule a picture ad on Instagram or Facebook.'
        : 'YouTube · YouTube přijímá jen videa. Obrázkovou reklamu naplánujte na Instagram nebo Facebook.');
    assert.equal(eventDetail({ kind: 'publish_failed', source: 'publisher', details: { code: 'platform_error', platform: 'youtube', error: 'YouTube upload -> 403 quotaExceeded' } }),
      'YouTube · YouTube upload -> 403 quotaExceeded');
    assert.equal(eventDetail({ kind: 'publish_failed', source: 'publisher', details: { platform: 'youtube', error: 'youtube returned no post id' } }),
      'YouTube · youtube returned no post id');
    // An admin's reason is in the event's own words already.
    assert.equal(eventDetail({ kind: 'unscheduled', source: 'admin', details: { platform: 'tiktok', reason: 'emergency_stop' } }), 'TikTok');
    // Every code the publisher names has words, except a platform's own error (marketing/worker/publish.mjs PUBLISH_CODES).
    for (const code of WHY_CODES) assert.ok(hasText(`mkt.why.${code}`), `${lang} ${code}`);
    assert.equal(whyText('platform_error', 'youtube'), '');
    assert.equal(whyText(undefined), '');
    assert.equal(eventDetail({ kind: 'approved', details: { note: 'x' } }), '');
    assert.equal(eventDetail({ kind: 'ad_created', details: null }), '');
    // The publisher's note on a scheduled ad it couldn't post yet (marketing/worker/publish.mjs).
    assert.equal(adProblem({ status: 'scheduled', platform: 'instagram',
      error: 'not_connected: add the instagram secrets to post this ad; it stays scheduled' }),
    lang === 'en' ? 'Waiting: Instagram isn\'t connected yet. Its secrets are listed under Accounts.'
      : 'Čeká: Instagram zatím není připojený. Jeho tajné položky najdete v části Účty.');
    assert.equal(adProblem({ status: 'failed', platform: 'youtube', error: 'youtube said 403' }), 'youtube said 403');
    // The publisher's other notes start with their code.
    assert.equal(adProblem({ status: 'failed', platform: 'youtube', error: 'no_post_id: youtube returned no post id' }),
      lang === 'en' ? 'YouTube gave no post id, so it isn\'t clear whether the ad went out. Check the account before you schedule it again.'
        : 'YouTube nevrátil číslo příspěvku, takže není jasné, jestli reklama vyšla. Než ji naplánujete znovu, podívejte se na účet.');
    assert.equal(adProblem({ status: 'failed', platform: 'tiktok', error: 'too_long: the video is longer than this account may post (60 s)' }),
      lang === 'en' ? 'The video is longer than this TikTok account may post.' : 'Video je delší, než smí tento účet na síti TikTok zveřejnit.');
    assert.equal(adProblem({ status: 'failed', platform: 'tiktok', error: 'spam_risk: TikTok said so' }), 'spam_risk: TikTok said so');
    // The account's last error too (the Accounts tab).
    assert.match(codedText('tiktok_unaudited: TikTok does not let this app post as PUBLIC_TO_EVERYONE yet', 'tiktok'),
      lang === 'en' ? /^TikTok hasn't approved the app/ : /^TikTok zatím aplikaci neschválil/);
    assert.equal(codedText('TikTok sign-in -> 401 invalid refresh token', 'tiktok'), 'TikTok sign-in -> 401 invalid refresh token');
    assert.equal(codedText(null), '');
    assert.equal(adProblem({ status: 'scheduled', platform: 'youtube', error: null }), '');
    assert.equal(adProblem({ status: 'published', platform: 'youtube', error: 'old' }), '');
  }
  // The names the publisher and the statistics read (.github/workflows/marketing.yml, marketing/README.md).
  assert.deepEqual(SECRETS, {
    tiktok: ['TIKTOK_CLIENT_KEY', 'TIKTOK_CLIENT_SECRET', 'TIKTOK_REFRESH_TOKEN'],
    instagram: ['META_ACCESS_TOKEN', 'INSTAGRAM_USER_ID'],
    youtube: ['YOUTUBE_CLIENT_ID', 'YOUTUBE_CLIENT_SECRET', 'YOUTUBE_REFRESH_TOKEN'],
    facebook: ['META_ACCESS_TOKEN', 'FACEBOOK_PAGE_ID'],
  });
  assert.deepEqual(SHARED_SECRETS, ['SUPABASE_SERVICE_KEY', 'ANTHROPIC_API_KEY', 'ELEVENLABS_API_KEY', 'ELEVENLABS_VOICE_ID']);
  for (const lang of ['en', 'cs']) {
    const strings = loadStrings(lang);
    for (const secret of SHARED_SECRETS) assert.ok(strings[`mkt.accounts.secret.${secret}`], `${lang} ${secret}`);
  }
  const cs = loadStrings('cs');
  const en = loadStrings('en');
  const mine = Object.keys(cs).filter((k) => k.startsWith('mkt.') || k === 'nav.marketing' || k.startsWith('mod.admin.marketing')
    || ['ad_not_pending', 'paid_ads_off', 'utm_locked', 'campaign_utm', 'emergency_stopped'].some((h) => k === `refusal.${h}`));
  assert.ok(mine.length > 200);
  for (const k of mine) {
    assertFormalCzech(cs[k], k);
    assert.doesNotMatch(cs[k], /\bti, kdo\b|\bten, kdo\b|\btoho, kdo\b/i, k);
    // The page never promises numbers or reviews it doesn't have.
    assert.doesNotMatch(en[k], /guarantee|thousands of|best |verified/i, k);
  }
});
