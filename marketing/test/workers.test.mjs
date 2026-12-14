// The workers with a stand-in database: the generator's queue and dry run,
// the publisher's refusals, and the metrics collector.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { cleanup, generate, DRY_RUN_SETTINGS } from '../worker/generate.mjs';
import { PUBLISH_CODES, publishDue, textFor } from '../worker/publish.mjs';
import { collectMetrics } from '../worker/metrics.mjs';
import { redact, restClient } from '../worker/rest.mjs';
import { armKey, armsFor, planObjectives, seededRandom, utmLink } from '../src/concepts.mjs';
import { loadFacts } from '../check/lib.mjs';
import { codedError } from '../worker/platforms/http.mjs';
import { fakeFetch, fakeRest } from './helpers.mjs';

const SETTINGS = { id: 1, ...DRY_RUN_SETTINGS, automation_enabled: true };
const tmp = () => fs.mkdtempSync(path.join(os.tmpdir(), 'gv-mkt-'));

/** A renderer that writes small stand-in files instead of rendering (no browser in unit tests). */
function fakeRenderer() {
  const rendered = [];
  return {
    rendered,
    prepare: async () => ({ serveUrl: 'bundle', manifest: { shots: {} } }),
    renderAd: async ({ concept, format, outBase }) => {
      rendered.push({ template: concept.template, lang: concept.lang, format, variant: concept.variant });
      const exts = format.startsWith('static') ? ['png', 'jpg'] : ['mp4', 'jpg', 'srt'];
      for (const x of exts) fs.writeFileSync(`${outBase}.${x}`, `fake ${x}`);
      fs.writeFileSync(`${outBase}.concept.json`, JSON.stringify({ ...concept, format }));
      return { files: {} };
    },
  };
}
const passing = () => ({ ok: ['all good'], fails: [] });
const noVoice = async () => [];
const base = (over = {}) => ({ date: '2026-12-12', now: new Date('2026-12-12T05:17:00Z'), rng: seededRandom(1), log: () => {}, voice: noVoice, checker: passing, ...over });

test('generate does nothing while automation is off or the emergency stop is on', async () => {
  for (const s of [{ automation_enabled: false }, { emergency_stop: true, automation_enabled: true }]) {
    const rest = fakeRest({ marketing_settings: [{ ...SETTINGS, ...s }] });
    const r = fakeRenderer();
    const out = await generate(base({ rest, renderer: r, outDir: tmp() }));
    assert.equal(out.made, 0);
    assert.match(out.reason, /automation is switched off|emergency stop/);
    assert.deepEqual(rest.writes(), []);
    assert.equal(r.rendered.length, 0);
  }
});

test('generate refuses to run with a paid budget other than 0', async () => {
  const rest = fakeRest({ marketing_settings: [{ ...SETTINGS, paid_ads_budget_czk: 100 }] });
  await assert.rejects(generate(base({ rest, renderer: fakeRenderer(), outDir: tmp() })), /paid advertising is not supported/);
});

test('a dry run renders and checks into out/ and writes nothing anywhere', async () => {
  const rest = fakeRest({ marketing_settings: [{ ...SETTINGS, automation_enabled: false }], marketing_campaigns: [] });
  const dir = tmp();
  const r = fakeRenderer();
  const out = await generate(base({ rest, dryRun: true, renderer: r, outDir: dir }));
  assert.equal(out.made, 4); // 1 concept x 2 variants x 2 languages, vertical
  assert.deepEqual(rest.writes(), []);
  const rows = fs.readdirSync(dir).filter((f) => f.endsWith('.row.json')).map((f) => JSON.parse(fs.readFileSync(path.join(dir, f), 'utf8')));
  assert.equal(rows.length, 4);
  for (const row of rows) {
    assert.equal(row.status, 'pending_review');
    assert.match(row.video_path, /^ads\/2026-12-12\/[0-9a-f-]{36}\.mp4$/);
    assert.ok(row.concept.facts_used.length > 3);
  }
  assert.ok(fs.existsSync(path.join(dir, 'report.json')));
  // Without a database at all, too.
  const out2 = await generate(base({ rest: null, dryRun: true, renderer: fakeRenderer(), outDir: tmp() }));
  assert.equal(out2.made, 4);
});

test('the dry-run report keeps only the settings the generator uses: no account id, no times', async () => {
  const admin = '0b6f5a52-0000-4000-8000-00000000a11d';
  const rest = fakeRest({ marketing_settings: [{ ...SETTINGS, updated_by: admin, updated_at: '2026-12-11T20:00:00Z' }], marketing_campaigns: [] });
  const dir = tmp();
  await generate(base({ rest, dryRun: true, renderer: fakeRenderer(), outDir: dir }));
  const text = fs.readFileSync(path.join(dir, 'report.json'), 'utf8');
  assert.ok(!text.includes(admin), 'the admin\'s account id is not in the report');
  assert.deepEqual(Object.keys(JSON.parse(text).settings).sort(), Object.keys(DRY_RUN_SETTINGS).sort());
  // Nor is it read: the generator asks for its own columns only.
  const read = rest.calls.find((c) => c[0] === 'select' && c[1] === 'marketing_settings');
  assert.deepEqual(read[2].select.split(',').sort(), Object.keys(DRY_RUN_SETTINGS).sort());
});

test('generate uploads each checked ad and queues it as pending_review with its report, caption and link', async () => {
  const rest = fakeRest({ marketing_settings: [{ ...SETTINGS, formats: ['vertical', 'static-square'] }], marketing_campaigns: [] });
  const out = await generate(base({ rest, renderer: fakeRenderer(), outDir: tmp() }));
  const ads = rest.db.marketing_ads;
  assert.equal(out.made, ads.length);
  assert.ok(ads.length >= 4);
  for (const ad of ads) {
    assert.equal(ad.status, 'pending_review');
    assert.equal(ad.created_by, 'generator');
    assert.deepEqual([ad.check_report.failed, ad.check_report.passed], [0, 1]);
    assert.match(ad.link, /^https:\/\/gigvanta\.eu\/\?utm_campaign=organic-2026-12&utm_source=(tiktok|instagram|youtube|facebook)$/);
    assert.ok(ad.caption.length > 20 && ad.hashtags.includes('#gigvanta'));
    assert.equal(ad.concept.captions.youtube.title.endsWith('#Shorts'), ad.format === 'vertical');
    if (ad.format.startsWith('static')) {
      assert.equal(ad.video_path, null);
      assert.equal(ad.poster_path, `ads/2026-12-12/${ad.id}.png`);
    } else {
      assert.equal(ad.video_path, `ads/2026-12-12/${ad.id}.mp4`);
      assert.equal(ad.poster_path, `ads/2026-12-12/${ad.id}.jpg`);
    }
    assert.ok(!('published_at' in ad) && !('scheduled_for' in ad), 'the generator never schedules or publishes');
  }
  const uploads = rest.calls.filter((c) => c[0] === 'upload');
  assert.ok(uploads.some((u) => u[1].endsWith('.srt') && u[2] === 'text/plain'));
  assert.ok(uploads.every((u) => u[1].startsWith('ads/2026-12-12/')));
  const kinds = rest.db.marketing_events.map((e) => e.kind);
  assert.ok(kinds.includes('ad_created') && kinds.includes('generate_done'));
  assert.ok(rest.db.marketing_events.every((e) => e.source === 'generator'));
});

test('generate learns from an organic month\'s sign-ups, which go to that month\'s organic ads and never to a campaign\'s', async () => {
  const facts = loadFacts();
  const [plan] = planObjectives({ campaigns: [], date: '2026-12-12', n: 1 });
  const arms = armsFor(facts, plan);
  assert.ok(arms.length >= 3);
  // The last arms of the list: neither is the best by default, so only the sign-ups can make one win.
  const [organicArm, campaignArm] = arms.slice(-2);
  const published = (id, arm, campaign) => ({ id, status: 'published', template: arm.template, concept: { hook: { id: arm.hook.id } }, variant: 'A',
    platform: 'tiktok', published_at: '2026-12-08T10:00:00Z', link: utmLink(campaign, 'tiktok') });
  const rest = fakeRest({ marketing_settings: [{ ...SETTINGS }], marketing_campaigns: [],
    marketing_ads: [published('org', organicArm, 'organic-2026-12'), published('camp', campaignArm, 'jaro-2027')],
    marketing_metrics: [{ ad_id: 'org', captured_at: '2026-12-11T06:41:00Z', views: 10 }, { ad_id: 'camp', captured_at: '2026-12-11T06:41:00Z', views: 10 }],
    marketing_signups: [{ day: '2026-12-10', utm_campaign: 'organic-2026-12', utm_source: 'tiktok', role: 'worker', count: 3 }] });
  await generate(base({ rest, renderer: fakeRenderer(), outDir: tmp() }));
  // The generator reads every sign-up row of the period, organic ones too (no filter on the link name).
  const read = rest.calls.find((c) => c[0] === 'select' && c[1] === 'marketing_signups');
  assert.deepEqual(Object.keys(read[2]).sort(), ['day', 'select']);
  const first = rest.db.marketing_ads.find((a) => a.concept && a.concept.learning && a.concept.learning.weights);
  const w = first.concept.learning.weights;
  const best = Math.max(...Object.values(w));
  assert.equal(w[armKey(organicArm.template, organicArm.hook.id)], best, 'the organic ad\'s hook leads');
  assert.ok(w[armKey(campaignArm.template, campaignArm.hook.id)] < best, 'the campaign\'s ad got none of them');
});

test('an ad that fails a check never reaches the queue', async () => {
  const rest = fakeRest({ marketing_settings: [{ ...SETTINGS }], marketing_campaigns: [] });
  const failing = () => ({ ok: [], fails: ['home: "Over 500 jobs" is a phrasing of small-jobs'] });
  const out = await generate(base({ rest, renderer: fakeRenderer(), checker: failing, outDir: tmp() }));
  assert.equal(out.made, 0);
  assert.equal(out.failed, 4);
  assert.equal((rest.db.marketing_ads || []).length, 0);
  assert.ok(!rest.calls.some((c) => c[0] === 'upload'));
  assert.ok(rest.db.marketing_events.some((e) => e.kind === 'check_failed'));
});

test('with AI on, the Claude API hooks are asked for within the month spend, and the spend is recorded', async () => {
  const rest = fakeRest({ marketing_settings: [{ ...SETTINGS, ai_enabled: true, ai_monthly_budget_usd: 2 }], marketing_campaigns: [],
    marketing_spend: [{ kind: 'ai', usd: 0.5, at: '2026-12-02T00:00:00Z' }, { kind: 'ai', usd: 9, at: '2026-11-30T00:00:00Z' }] });
  const asked = [];
  const ai = async (o) => { asked.push(o.monthSpendUsd); await o.recordSpend({ usd: 0.0012, details: { model: 'claude-haiku-5-5' } }); return []; };
  await generate(base({ rest, renderer: fakeRenderer(), outDir: tmp(), ai, env: { ANTHROPIC_API_KEY: 'k' } }));
  assert.deepEqual(asked, [0.5]); // only this month's spend counts
  assert.equal(rest.db.marketing_spend.at(-1).usd, 0.0012);
  assert.equal(rest.db.marketing_spend.at(-1).kind, 'ai');
  // A dry run never calls the Claude API.
  const asked2 = [];
  await generate(base({ rest, dryRun: true, renderer: fakeRenderer(), outDir: tmp(), ai: async (o) => { asked2.push(o); return []; }, env: { ANTHROPIC_API_KEY: 'k' } }));
  assert.equal(asked2.length, 0);
});

test('files of ads rejected or withdrawn over 14 days ago, or published over 60, are removed; the rest keep theirs', async () => {
  const rest = fakeRest({ marketing_ads: [
    { id: 'r1', status: 'rejected', reviewed_at: '2026-11-20T10:00:00Z', video_path: 'ads/2026-11-19/r1.mp4', poster_path: 'ads/2026-11-19/r1.jpg' },
    { id: 'w1', status: 'withdrawn', reviewed_at: '2026-11-01T10:00:00Z', video_path: null, poster_path: 'ads/2026-10-30/w1.png' },
    { id: 'r2', status: 'rejected', reviewed_at: '2026-12-10T10:00:00Z', video_path: 'ads/2026-12-09/r2.mp4', poster_path: 'ads/2026-12-09/r2.jpg' },
    { id: 'p1', status: 'published', reviewed_at: '2026-10-01T10:00:00Z', published_at: '2026-10-02T09:00:00Z', video_path: 'ads/2026-09-30/p1.mp4', poster_path: 'ads/2026-09-30/p1.jpg' },
    { id: 'p2', status: 'published', reviewed_at: '2026-12-01T10:00:00Z', published_at: '2026-12-02T09:00:00Z', video_path: 'ads/2026-11-30/p2.mp4', poster_path: 'ads/2026-11-30/p2.jpg' },
    { id: 's1', status: 'scheduled', reviewed_at: '2026-10-01T10:00:00Z', video_path: 'ads/2026-09-30/s1.mp4', poster_path: 'ads/2026-09-30/s1.jpg' },
    { id: 'q1', status: 'pending_review', reviewed_at: null, video_path: 'ads/2026-10-01/q1.mp4', poster_path: 'ads/2026-10-01/q1.jpg' },
  ] });
  const n = await cleanup({ rest, now: new Date('2026-12-12T05:30:00Z'), log: () => {} });
  assert.equal(n, 8);
  const removed = rest.calls.find((c) => c[0] === 'remove')[1];
  assert.deepEqual(removed.sort(), ['ads/2026-09-30/p1.jpg', 'ads/2026-09-30/p1.mp4', 'ads/2026-09-30/p1.srt',
    'ads/2026-10-30/w1.jpg', 'ads/2026-10-30/w1.png', 'ads/2026-11-19/r1.jpg', 'ads/2026-11-19/r1.mp4', 'ads/2026-11-19/r1.srt']);
  assert.ok(!rest.calls.some((c) => c[0] === 'update'), 'the rows stay as they are');
});

// --- publisher -------------------------------------------------------------------------

const due = (over = {}) => ({
  id: 'a1', status: 'scheduled', platform: 'youtube', template: 'hire20', scheduled_for: '2026-12-12T09:00:00Z', reviewed_by: 'admin-1', reviewed_at: '2026-12-12T08:00:00Z',
  video_path: 'ads/2026-12-12/a1.mp4', poster_path: 'ads/2026-12-12/a1.jpg', format: 'vertical', lang: 'en', caption: 'A first job from age 15?\nMore.',
  hashtags: ['#gigvanta'], link: 'https://gigvanta.eu/?utm_campaign=organic-2026-12&utm_source=tiktok', error: null,
  concept: { captions: { youtube: { caption: 'yt caption', hashtags: ['#gigvanta'], link: 'https://gigvanta.eu/?utm_campaign=organic-2026-12&utm_source=youtube', title: 'A first job from age 15? #Shorts' } } },
  ...over,
});
const NOW = () => new Date('2026-12-12T10:23:00Z');
const connector = (fn) => ({ youtube: { publish: fn }, tiktok: { publish: fn }, instagram: { publish: fn }, facebook: { publish: fn } });

test('the publisher refuses everything while the emergency stop is on', async () => {
  const rest = fakeRest({ marketing_settings: [{ ...SETTINGS, emergency_stop: true }], marketing_ads: [due()] });
  let called = 0;
  const r = await publishDue({ rest, connectors: connector(async () => { called++; return { post_id: 'x' }; }), now: NOW, log: () => {} });
  assert.equal(r.stopped, true);
  assert.equal(called, 0);
  assert.ok(!rest.calls.some((c) => c[1] === 'marketing_ads'), 'it does not even look at the queue');
  assert.deepEqual(rest.writes(), []);
});

test('the publisher never touches an ad no person approved, nor one not yet due', async () => {
  const rest = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [
    due({ id: 'unreviewed', reviewed_by: null, reviewed_at: null }),
    due({ id: 'pending', status: 'pending_review' }),
    due({ id: 'approved-only', status: 'approved' }),
    due({ id: 'later', scheduled_for: '2026-12-13T09:00:00Z' }),
  ] });
  let called = 0;
  const r = await publishDue({ rest, connectors: connector(async () => { called++; return { post_id: 'x' }; }), now: NOW, log: () => {} });
  assert.equal(called, 0);
  assert.equal(r.refused, 1);
  assert.ok(!rest.calls.some((c) => c[0] === 'update' && c[1] === 'marketing_ads'));
  // The refusal has a code for the Marketing page, and keeps its words for older readers.
  assert.deepEqual(rest.db.marketing_events.map((e) => [e.kind, e.ad_id, e.details]),
    [['publish_refused', 'unreviewed', { code: 'not_scheduled', reason: 'not approved and scheduled by a person' }]]);
  assert.deepEqual(rest.db.marketing_ads.map((a) => a.status), ['scheduled', 'pending_review', 'approved', 'scheduled']);
});

test('a due, approved ad is posted with that platform\'s caption and link, and marked published', async () => {
  const rest = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [due()], marketing_accounts: [{ platform: 'youtube', status: 'not_connected' }] });
  const seen = [];
  const r = await publishDue({ rest, now: NOW, log: () => {}, connectors: connector(async (o) => { seen.push(o); return { post_id: 'VID1', post_url: 'https://www.youtube.com/shorts/VID1' }; }) });
  assert.equal(r.published, 1);
  assert.equal(seen[0].text.caption, 'yt caption');
  assert.equal(seen[0].media.kind, 'video');
  const ad = rest.db.marketing_ads[0];
  assert.deepEqual([ad.status, ad.post_id, ad.post_url, ad.published_at], ['published', 'VID1', 'https://www.youtube.com/shorts/VID1', '2026-12-12T10:23:00.000Z']);
  assert.equal(rest.db.marketing_accounts[0].status, 'connected');
  assert.ok(rest.db.marketing_events.some((e) => e.kind === 'published' && e.source === 'publisher'));
  // A poster goes out as its JPEG copy.
  const rest2 = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [due({ id: 'st', platform: 'instagram', template: 'static', format: 'static-square',
    video_path: null, poster_path: 'ads/2026-12-12/st.png' })] });
  const seen2 = [];
  await publishDue({ rest: rest2, now: NOW, log: () => {}, connectors: connector(async (o) => { seen2.push(o); return { post_id: 'IG1' }; }) });
  assert.equal(seen2[0].media.kind, 'image');
  assert.equal(seen2[0].media.key, 'ads/2026-12-12/st.jpg');
  assert.equal(seen[0].ad.duration_sec, 20);
  // Without a caption for the platform, the ad's own caption goes with that platform's link.
  assert.equal(textFor({ ...due(), concept: {} }, 'facebook').link, 'https://gigvanta.eu/?utm_campaign=organic-2026-12&utm_source=facebook');
});

test('a platform without its secrets is skipped: the ad stays scheduled, with a note, logged once', async () => {
  const rest = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [due()], marketing_accounts: [{ platform: 'youtube', status: 'connected' }] });
  const skip = connector(async () => ({ skipped: 'not_connected' }));
  await publishDue({ rest, now: NOW, log: () => {}, connectors: skip });
  await publishDue({ rest, now: NOW, log: () => {}, connectors: skip });
  const ad = rest.db.marketing_ads[0];
  assert.equal(ad.status, 'scheduled');
  assert.match(ad.error, /^not_connected/);
  assert.equal(rest.db.marketing_accounts[0].status, 'not_connected');
  assert.equal(rest.db.marketing_events.filter((e) => e.kind === 'publish_skipped').length, 1);
  assert.deepEqual(rest.db.marketing_events.find((e) => e.kind === 'publish_skipped').details,
    { code: 'not_connected', platform: 'youtube', reason: 'not_connected' });
});

test('an ad for a platform the publisher has no connector for is refused with a code, and left as it is', async () => {
  const rest = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [due({ platform: 'myspace' })] });
  const r = await publishDue({ rest, now: NOW, log: () => {}, connectors: { youtube: { publish: async () => ({ post_id: 'x' }) } } });
  assert.equal(r.refused, 1);
  assert.deepEqual(rest.db.marketing_events.map((e) => e.details),
    [{ code: 'unknown_platform', platform: 'myspace', reason: 'unknown platform myspace' }]);
  assert.ok(!rest.calls.some((c) => c[0] === 'update'));
});

test('each failure is logged with its code; the ad\'s note starts with it; an ad-only problem leaves the account alone', async () => {
  const run = async (fail, over = {}) => {
    const rest = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [due(over)], marketing_accounts: [{ platform: over.platform || 'youtube', status: 'connected', last_error: null }] });
    await publishDue({ rest, now: NOW, log: () => {}, connectors: connector(fail) });
    return { ad: rest.db.marketing_ads[0], account: rest.db.marketing_accounts[0], details: rest.db.marketing_events.find((e) => e.kind === 'publish_failed').details };
  };
  // A poster scheduled on YouTube: the ad's problem, not the account's.
  let x = await run(async () => { throw codedError('video_only', 'YouTube takes videos only; schedule posters on Instagram or Facebook'); });
  assert.equal(x.ad.status, 'failed');
  assert.equal(x.ad.error, 'video_only: YouTube takes videos only; schedule posters on Instagram or Facebook');
  assert.deepEqual([x.account.status, x.account.last_error], ['connected', null]);
  assert.deepEqual(x.details, { code: 'video_only', platform: 'youtube', error: 'YouTube takes videos only; schedule posters on Instagram or Facebook' });
  // TikTok's audit: the account's problem, with plain fields only.
  x = await run(async () => { throw codedError('tiktok_unaudited', 'TikTok does not let this app post as PUBLIC_TO_EVERYONE yet', { privacy: 'PUBLIC_TO_EVERYONE', allowed: ['SELF_ONLY'], code: 'x', nested: { a: 1 } }); }, { platform: 'tiktok' });
  assert.deepEqual(x.details, { privacy: 'PUBLIC_TO_EVERYONE', allowed: ['SELF_ONLY'], code: 'tiktok_unaudited', platform: 'tiktok', error: 'TikTok does not let this app post as PUBLIC_TO_EVERYONE yet' });
  assert.equal(x.account.status, 'error');
  assert.match(x.account.last_error, /^tiktok_unaudited: /);
  // A platform's own error: stored as it is, code platform_error; a code the publisher doesn't know counts as one too.
  x = await run(async () => { throw Object.assign(new Error('YouTube upload -> 403 quotaExceeded'), { code: 'ECONNRESET' }); });
  assert.equal(x.ad.error, 'YouTube upload -> 403 quotaExceeded');
  assert.deepEqual(x.details, { code: 'platform_error', platform: 'youtube', error: 'YouTube upload -> 403 quotaExceeded' });
  assert.equal(x.account.status, 'error');
  // No post id.
  x = await run(async () => ({ post_id: null }));
  assert.equal(x.ad.error, 'no_post_id: youtube returned no post id');
  assert.deepEqual(x.details, { code: 'no_post_id', platform: 'youtube', error: 'youtube returned no post id' });
  // Every code is one the publisher names.
  assert.deepEqual(PUBLISH_CODES, ['not_scheduled', 'unknown_platform', 'not_connected', 'video_only', 'too_long', 'tiktok_unaudited', 'no_post_id', 'platform_error']);
});

test('a failed post is marked failed with the reason and no secret', async () => {
  const env = { META_ACCESS_TOKEN: 'super-secret-token-123' };
  const rest = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [due({ platform: 'instagram' })], marketing_accounts: [{ platform: 'instagram' }] });
  await publishDue({ rest, env, now: NOW, log: () => {}, connectors: connector(async () => { throw new Error('Instagram container -> 400 bad token super-secret-token-123 access_token=abc'); }) });
  const ad = rest.db.marketing_ads[0];
  assert.equal(ad.status, 'failed');
  assert.ok(!ad.error.includes('super-secret-token-123') && !ad.error.includes('access_token=abc'));
  assert.equal(rest.db.marketing_accounts[0].status, 'error');
});

test('an ad withdrawn while the publisher works is left alone', async () => {
  const rest = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [due({ id: 'a1' }), due({ id: 'a2' })] });
  const posted = [];
  await publishDue({ rest, now: NOW, log: () => {}, connectors: connector(async ({ ad }) => {
    posted.push(ad.id);
    rest.db.marketing_ads[1].status = 'withdrawn'; // the admin withdraws a2 while a1 is posted
    return { post_id: 'P1' };
  }) });
  assert.deepEqual(posted, ['a1']);
  assert.deepEqual(rest.db.marketing_ads.map((a) => a.status), ['published', 'withdrawn']);
});

test('pressing the emergency stop mid-run stops before the next post', async () => {
  const rest = fakeRest({ marketing_settings: [SETTINGS], marketing_ads: [due({ id: 'a1' }), due({ id: 'a2' })] });
  let n = 0;
  await publishDue({ rest, now: NOW, log: () => {}, connectors: connector(async () => { n++; rest.db.marketing_settings[0].emergency_stop = true; return { post_id: `P${n}` }; }) });
  assert.equal(n, 1);
  assert.deepEqual(rest.db.marketing_ads.map((a) => a.status), ['published', 'scheduled']);
});

// --- metrics ---------------------------------------------------------------------------

test('metrics: rows for published ads, account states, nothing for platforms without secrets', async () => {
  const rest = fakeRest({
    marketing_ads: [
      { id: 'a1', status: 'published', platform: 'youtube', post_id: 'V1', format: 'vertical', published_at: '2026-12-10T10:00:00Z' },
      { id: 'a2', status: 'published', platform: 'tiktok', post_id: 'T1', format: 'vertical', published_at: '2026-12-10T10:00:00Z' },
      { id: 'a3', status: 'scheduled', platform: 'youtube', post_id: null, format: 'vertical', published_at: null },
    ],
    marketing_accounts: ['tiktok', 'instagram', 'youtube', 'facebook'].map((platform) => ({ platform, status: 'not_connected' })),
  });
  const connectors = {
    youtube: { configured: () => true, verify: async () => ({ ok: true }), metrics: async ({ ad }) => ({ views: ad.id === 'a1' ? 1500 : 0, likes: 9, comments: 1, shares: null }) },
    tiktok: { configured: () => true, verify: async () => { throw new Error('TikTok sign-in -> 401 invalid refresh token'); }, metrics: async () => { throw new Error('unreachable'); } },
    instagram: { configured: () => false },
    facebook: { configured: () => false },
  };
  const r = await collectMetrics({ rest, connectors, now: () => new Date('2026-12-12T06:41:00Z'), log: () => {} });
  assert.equal(r.rows, 1);
  assert.deepEqual(rest.db.marketing_metrics, [{ ad_id: 'a1', platform: 'youtube', views: 1500, likes: 9, comments: 1, shares: null, clicks: null }]);
  const acc = Object.fromEntries(rest.db.marketing_accounts.map((a) => [a.platform, a]));
  assert.equal(acc.youtube.status, 'connected');
  assert.equal(acc.tiktok.status, 'error');
  assert.match(acc.tiktok.last_error, /invalid refresh token/);
  assert.equal(acc.instagram.status, 'not_connected');
  assert.ok(rest.db.marketing_events.some((e) => e.source === 'metrics'));
});

// --- REST client -------------------------------------------------------------------------

test('the REST client sends the service key as headers, never in a message', async () => {
  const f = fakeFetch([
    ['GET', /\/rest\/v1\/marketing_settings\?id=eq\.1&select=\*$/, { body: [{ id: 1 }] }],
    ['POST', /\/storage\/v1\/object\/sign\/marketing\/ads\/x\.mp4$/, { body: { signedURL: '/object/sign/marketing/ads/x.mp4?token=t1' } }],
    ['PATCH', /\/rest\/v1\/marketing_ads\?id=eq\.a1$/, { status: 403, body: { message: 'permission denied, key service-key-value-123' } }],
  ]);
  const rest = restClient({ url: 'http://127.0.0.1:57321', key: 'service-key-value-123', fetchImpl: f, env: {} });
  assert.deepEqual(await rest.select('marketing_settings', { id: 'eq.1', select: '*' }), [{ id: 1 }]);
  assert.equal(f.requests[0].headers.apikey, 'service-key-value-123');
  assert.equal(f.requests[0].headers.Authorization, 'Bearer service-key-value-123');
  assert.equal(await rest.signedUrl('ads/x.mp4', 600), 'http://127.0.0.1:57321/storage/v1/object/sign/marketing/ads/x.mp4?token=t1');
  assert.equal(JSON.parse(f.requests[1].body).expiresIn, 600);
  await assert.rejects(rest.update('marketing_ads', { id: 'eq.a1' }, { status: 'failed' }), (e) => !e.message.includes('service-key-value-123') && /403/.test(e.message));
  assert.equal(redact('Bearer abc.def-123 and access_token=xyz', {}), 'Bearer [secret] and access_token=[secret]');
});
