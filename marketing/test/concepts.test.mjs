// The concept engine: objectives, the bandit, lines, captions and tracked links.
import test from 'node:test';
import assert from 'node:assert/strict';
import { checkConcept, loadFacts, loadSite, neverHits } from '../check/lib.mjs';
import {
  armWeights, armsFor, captionsFor, chooseArms, chooseLines, generateConcepts, isOrganicCampaign, learn, linkCampaign, linkFor, organicCampaign,
  planObjectives, seededRandom, utmLink,
} from '../src/concepts.mjs';
import { buildConcept, libraryHook } from '../src/story.mjs';
import { ROTATION } from '../src/templates/specs.mjs';

const facts = loadFacts();
const site = loadSite();
const SETTINGS = { automation_enabled: true, emergency_stop: false, concepts_per_day: 1, variants_per_concept: 2, formats: ['vertical'], languages: ['cs', 'en'], ai_enabled: false };
const fixed = (...values) => { let i = 0; return () => values[i++ % values.length]; };

test('with no campaign the objective rotates awareness, workers, employers, feature', () => {
  const seen = [];
  for (let d = 1; d <= 4; d++) seen.push(planObjectives({ campaigns: [], date: `2026-12-0${d}`, n: 1 })[0].objective);
  assert.deepEqual([...seen].sort(), [...ROTATION].sort());
  const plan = planObjectives({ campaigns: [], date: '2026-12-12', n: 4 });
  assert.deepEqual(new Set(plan.map((p) => p.objective)).size, 4);
  assert.equal(plan[0].utm_campaign, 'organic-2026-12');
  assert.equal(plan[0].campaign, null);
});

test('an active campaign sets the objective, audience, link and languages; paused or ended ones do not', () => {
  const campaigns = [
    { id: 'c1', status: 'active', objective: 'employer_signups', audience: 'employers', utm_campaign: 'xmas-hiring', languages: ['cs'], platforms: ['facebook'], starts_on: '2026-12-01', ends_on: '2026-12-31' },
    { id: 'c2', status: 'paused', objective: 'awareness', audience: 'all', utm_campaign: 'paused-one' },
    { id: 'c3', status: 'active', objective: 'awareness', audience: 'all', utm_campaign: 'over-already', ends_on: '2026-11-30' },
  ];
  const [p] = planObjectives({ campaigns, date: '2026-12-12', n: 1 });
  assert.equal(p.objective, 'employer_signups');
  assert.equal(p.utm_campaign, 'xmas-hiring');
  assert.deepEqual(p.languages, ['cs']);
  assert.deepEqual(p.platforms, ['facebook']);
});

test('tracked links carry utm_campaign and utm_source', () => {
  assert.equal(utmLink('organic-2026-12', 'tiktok'), 'https://gigvanta.eu/?utm_campaign=organic-2026-12&utm_source=tiktok');
  assert.equal(linkFor('https://gigvanta.eu/?utm_campaign=xmas-hiring&utm_source=tiktok', 'youtube'), 'https://gigvanta.eu/?utm_campaign=xmas-hiring&utm_source=youtube');
  assert.throws(() => utmLink('Bad Campaign', 'tiktok'));
  assert.throws(() => utmLink('organic-2026-12', 'myspace'));
  assert.equal(organicCampaign('2026-01-05'), 'organic-2026-01');
});

test('captions for each platform are built from the concept and facts only', () => {
  const c = buildConcept(facts, { template: 'ad30', lang: 'en', hook: libraryHook(facts, 'first-job-15', 'en') });
  const caps = captionsFor(c, facts, { campaign: 'organic-2026-12', format: 'vertical' });
  assert.deepEqual(Object.keys(caps).sort(), ['facebook', 'instagram', 'tiktok', 'youtube']);
  for (const [platform, cap] of Object.entries(caps)) {
    assert.equal(cap.link, `https://gigvanta.eu/?utm_campaign=organic-2026-12&utm_source=${platform}`);
    assert.ok(cap.caption.startsWith('A first job from age 15?'));
    assert.ok(cap.caption.includes('Small jobs in Prague and across Czechia.'));
    assert.ok(cap.caption.length <= 2200);
    assert.deepEqual(neverHits(cap.caption, 'en', facts), []);
    assert.ok(cap.hashtags.length <= 5 && cap.hashtags.includes('#gigvanta'));
  }
  assert.ok(caps.youtube.caption.includes(caps.youtube.link));
  assert.ok(caps.facebook.caption.includes('Shown with made-up sample data.'));
  assert.ok(!caps.tiktok.caption.includes('utm_'), 'links are not clickable on TikTok: the address is written out');
  assert.equal(caps.youtube.title, 'A first job from age 15? #Shorts');
  assert.ok(!captionsFor(c, facts, { campaign: 'organic-2026-12', format: 'landscape' }).youtube.title.includes('#Shorts'));
});

const NOW = Date.parse('2026-12-12T12:00:00Z');
const ad = (id, hook, { template = 'ad30', platform = 'tiktok', campaign = 'organic-2026-12', published = '2026-12-10T10:00:00Z' } = {}) => ({
  id, template, platform, published_at: published, link: utmLink(campaign, platform), concept: { hook: { id: hook } },
});

test('learning: a sign-up weighs far more than views, shared by views among the ads with that link', () => {
  const ads = [ad('a', 'first-job-15'), ad('b', 'few-hours'), ad('c', 'job-kinds', { platform: 'youtube' })];
  const metrics = [
    { ad_id: 'a', captured_at: '2026-12-11T00:00:00Z', views: 100 },
    { ad_id: 'a', captured_at: '2026-12-12T00:00:00Z', views: 300 },   // the latest counts
    { ad_id: 'b', captured_at: '2026-12-12T00:00:00Z', views: 100 },
    { ad_id: 'c', captured_at: '2026-12-12T00:00:00Z', views: 15000 },
  ];
  const signups = [
    { day: '2026-12-11', utm_campaign: 'organic-2026-12', utm_source: 'tiktok', role: 'worker', count: 4 },
    { day: '2026-12-11', utm_campaign: 'other-campaign', utm_source: 'tiktok', role: 'worker', count: 50 },
    { day: '2026-11-01', utm_campaign: 'organic-2026-12', utm_source: 'tiktok', role: 'worker', count: 50 },
  ];
  const s = learn({ ads, metrics, signups, now: NOW });
  assert.equal(s.ads.a.views, 300);
  assert.equal(s.ads.a.signups, 3);   // 4 sign-ups split 300:100
  assert.equal(s.ads.b.signups, 1);
  assert.equal(s.ads.c.signups, 0);
  // 15,000 views in two days but no sign-ups loses to a few hundred views with sign-ups.
  assert.ok(s.arms['ad30:first-job-15'].mean > s.arms['ad30:job-kinds'].mean);
  assert.ok(s.arms['ad30:few-hours'].mean > s.arms['ad30:job-kinds'].mean);
  assert.equal(s.arms['ad30:first-job-15'].n, 1);
});

test('organic sign-ups go to the organic ads of their month only, a campaign\'s to its own ads only', () => {
  // On the same platform and days: December's and November's organic ads, and a campaign's.
  const ads = [
    ad('dec', 'first-job-15'),
    ad('nov', 'few-hours', { campaign: 'organic-2026-11', published: '2026-11-30T10:00:00Z' }),
    ad('jaro', 'job-kinds', { campaign: 'jaro-2027' }),
  ];
  const metrics = ads.map((a) => ({ ad_id: a.id, captured_at: '2026-12-12T00:00:00Z', views: 100 }));
  const signups = [
    { day: '2026-12-11', utm_campaign: 'organic-2026-12', utm_source: 'tiktok', role: 'worker', count: 6 },
    { day: '2026-12-11', utm_campaign: 'organic-2026-11', utm_source: 'tiktok', role: 'employer', count: 2 },
    { day: '2026-12-11', utm_campaign: 'jaro-2027', utm_source: 'tiktok', role: 'worker', count: 1 },
    { day: '2026-12-11', utm_campaign: 'organic-2026-12', utm_source: 'youtube', role: 'worker', count: 40 }, // no December ad on YouTube
  ];
  const s = learn({ ads, metrics, signups, now: NOW });
  assert.deepEqual(Object.fromEntries(Object.entries(s.ads).map(([id, x]) => [id, [x.utm_campaign, x.signups]])),
    { dec: ['organic-2026-12', 6], nov: ['organic-2026-11', 2], jaro: ['jaro-2027', 1] });
  assert.ok(s.arms['ad30:first-job-15'].mean > s.arms['ad30:few-hours'].mean);
  assert.ok(s.arms['ad30:few-hours'].mean > s.arms['ad30:job-kinds'].mean);
  // The names the database counts organic sign-ups under, and what an ad's link says.
  assert.equal(organicCampaign('2026-12-12'), 'organic-2026-12');
  for (const name of ['organic-2026-12', 'organic-2027-01']) assert.ok(isOrganicCampaign(name), name);
  for (const name of ['organic-2026-13', 'organic-26-12', 'jaro-2027', 'organic-', null]) assert.ok(!isOrganicCampaign(name), name);
  assert.equal(linkCampaign(utmLink('organic-2026-12', 'youtube')), 'organic-2026-12');
  assert.equal(linkCampaign(null), null);
});

test('unpublished ads and ads without a platform do not count', () => {
  const s = learn({ ads: [{ ...ad('x', 'first-job-15'), published_at: null }, { ...ad('y', 'few-hours'), platform: null }], metrics: [], signups: [], now: NOW });
  assert.deepEqual(s.arms, {});
});

test('epsilon-greedy: the best arm 80 % of the time, a random one 20 %, variants use other hooks', () => {
  const arms = armsFor(facts, { objective: 'worker_signups', audience: 'workers' });
  assert.ok(arms.length >= 5);
  const stats = { arms: { 'ad30:few-hours': { n: 3, reward: 30, mean: 10 }, 'ad30:first-job-15': { n: 3, reward: 3, mean: 1 } } };
  // rng: ties, then 0.9 (no exploring)
  const greedy = chooseArms(arms, stats, { rng: fixed(0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.9), count: 2 });
  assert.equal(greedy[0].hook.id, 'few-hours');
  assert.equal(greedy[0].explored, false);
  assert.notEqual(greedy[1].hook.id, greedy[0].hook.id);
  assert.equal(greedy[1].template, greedy[0].template);
  let explored = 0;
  const rng = seededRandom(42);
  for (let i = 0; i < 2000; i++) if (chooseArms(arms, stats, { rng, count: 1 })[0].explored) explored++;
  assert.ok(explored > 300 && explored < 500, `explored ${explored} of 2000`);
  const w = armWeights(arms, stats);
  assert.ok(Math.abs(Object.values(w).reduce((a, b) => a + b, 0) - 1) < 1e-9);
  assert.ok(w['ad30:few-hours'] > 0.8);
});

test('an arm never tried is valued at the average, so it beats a poor one', () => {
  const arms = armsFor(facts, { objective: 'worker_signups', audience: 'workers' }).filter((a) => ['first-job-15', 'few-hours'].includes(a.hook.id));
  const stats = { arms: { 'ad30:first-job-15': { n: 2, reward: 0, mean: 0 }, 'feature15:x': { n: 1, reward: 4, mean: 4 } } };
  const [pick] = chooseArms(arms, stats, { rng: fixed(0.5, 0.5, 0.9), count: 1 });
  assert.equal(pick.hook.id, 'few-hours');
});

test('daily concepts: variants A and B differ only in the hook; every one passes the fact check', () => {
  const list = generateConcepts({ facts, settings: SETTINGS, date: '2026-12-12', rng: seededRandom(7), now: NOW });
  assert.equal(list.length, 4); // 1 concept x 2 variants x 2 languages
  const byLang = (l) => list.filter((c) => c.lang === l);
  const [a, b] = byLang('en');
  assert.equal(a.variant, 'A'); assert.equal(b.variant, 'B');
  assert.notEqual(a.hook.id, b.hook.id);
  if (a.feature === b.feature) assert.deepEqual(a.lines.map((l) => [l.slot, l.fact, l.text]), b.lines.map((l) => [l.slot, l.fact, l.text]));
  for (const c of list) {
    assert.deepEqual(checkConcept(c, facts, site).fails, [], `${c.template} ${c.lang} ${c.variant}`);
    assert.deepEqual(c.formats, ['vertical']);
    assert.ok(c.captions.tiktok.link.includes('utm_campaign=organic-2026-12'));
    assert.match(c.learning.arm, /^(ad30|hire20|feature15):/);
  }
});

test('each objective gets its own template; posters come when the formats ask for them', () => {
  const settings = { ...SETTINGS, concepts_per_day: 4, variants_per_concept: 1, languages: ['cs'], formats: ['vertical', 'static-square'] };
  const list = generateConcepts({ facts, settings, date: '2026-12-12', rng: seededRandom(3), now: NOW });
  const templates = new Set(list.map((c) => c.template));
  assert.ok(templates.has('hire20'), 'employer_signups -> hire20');
  assert.ok(templates.has('feature15') || list.some((c) => c.objective === 'feature' && c.template === 'feature15'));
  assert.ok(templates.has('static'));
  for (const c of list) {
    assert.deepEqual(checkConcept(c, facts, site).fails, [], `${c.template} ${c.hook.id}`);
    if (c.template === 'static') assert.deepEqual(c.formats, ['static-square']);
    if (c.objective === 'employer_signups') assert.equal(c.audience, 'employers');
  }
});

test('an employer campaign makes hire20 with its utm_campaign in every link', () => {
  const campaigns = [{ id: 'c1', status: 'active', objective: 'awareness', audience: 'employers', utm_campaign: 'shops-dec', languages: ['cs', 'en'], platforms: ['instagram'] }];
  const list = generateConcepts({ facts, settings: SETTINGS, campaigns, date: '2026-12-12', rng: seededRandom(5), now: NOW });
  assert.ok(list.length > 0);
  for (const c of list) {
    assert.equal(c.template, 'hire20');
    assert.equal(c.campaign_id, 'c1');
    assert.equal(c.captions.instagram.link, 'https://gigvanta.eu/?utm_campaign=shops-dec&utm_source=instagram');
    assert.equal(c.lines.find((l) => l.slot === 'cta').fact, 'cta-post-job');
  }
});

test('nothing is planned when concepts_per_day is 0', () => {
  assert.deepEqual(generateConcepts({ facts, settings: { ...SETTINGS, concepts_per_day: 0 }, date: '2026-12-12' }), []);
});

test('feature15 variants keep the feature when another hook shows it', () => {
  const arms = armsFor(facts, { objective: 'feature', audience: 'workers' });
  const stats = { arms: { 'feature15:no-night': { n: 1, reward: 5, mean: 5 }, 'feature15:saved-later': { n: 1, reward: 0, mean: 0 } } };
  const picks = chooseArms(arms, stats, { rng: fixed(0.5, 0.5, 0.5, 0.5, 0.5, 0.5, 0.9), count: 2 });
  assert.equal(picks[0].hook.id, 'no-night');
  assert.equal(picks[1].hook.id, 'under-18-rules');
});

test('a checked AI hook takes part like a library hook', () => {
  const extra = [{ id: 'ai-1234567890', source: 'ai', facts: ['ages-15', 'small-jobs'], audiences: ['workers'], objectives: ['worker_signups'], templates: ['ad30'],
    cs: [{ text: 'Od 15 let?', accent: '' }, { text: 'Brigády pro mladé od 15 let', accent: '' }],
    en: [{ text: 'From 15?', accent: '' }, { text: 'Jobs for young people from 15', accent: '' }] }];
  const settings = { ...SETTINGS, variants_per_concept: 4 };
  const plan = planObjectives({ campaigns: [], date: '2026-12-12', n: 1 })[0];
  const campaigns = [{ id: 'w', status: 'active', objective: 'worker_signups', audience: 'workers', utm_campaign: 'workers-dec' }];
  const list = generateConcepts({ facts, settings, campaigns, date: '2026-12-12', rng: seededRandom(11), extraHooks: extra, now: NOW });
  assert.ok(plan);
  const ai = list.filter((c) => c.hook.source === 'ai');
  for (const c of list) assert.deepEqual(checkConcept(c, facts, site).fails, []);
  assert.ok(ai.every((c) => c.hook.id === 'ai-1234567890'));
});

const said = (t) => t.toLowerCase().replace(/[.,?!]/g, '').trim();

test('a line never says the hook again: a slot whose only fact a hook uses takes that fact\'s other phrasing', () => {
  const choices = chooseLines(facts, 'hire20', ['post-job'], seededRandom(1));
  assert.deepEqual(choices.post, { fact: 'post-job', phrasing: 1 });
  for (const lang of ['cs', 'en']) {
    const hook = libraryHook(facts, 'hire-minute', lang);
    const c = buildConcept(facts, { template: 'hire20', lang, hook, choices });
    const post = c.lines.find((l) => l.slot === 'post').text;
    assert.notEqual(said(post), said(hook.lines.map((l) => l.text).join(' ')), `${lang}: "${post}"`);
    assert.deepEqual(checkConcept(c, facts, site).fails, []);
  }
  // The same without explicit choices, as the example renders and the preview build it.
  for (const lang of ['cs', 'en']) {
    const hook = libraryHook(facts, 'hire-minute', lang);
    const c = buildConcept(facts, { template: 'hire20', lang, hook });
    assert.equal(c.lines.find((l) => l.slot === 'post').text, facts.facts['post-job'][lang][1].text);
    const other = buildConcept(facts, { template: 'hire20', lang, hook: libraryHook(facts, 'hire-hours', lang) });
    assert.equal(other.lines.find((l) => l.slot === 'post').text, facts.facts['post-job'][lang][0].text);
  }
  // feature15 keeps its feature's line and sub as they are, though its hook names the same fact.
  const feat = buildConcept(facts, { template: 'feature15', lang: 'en', hook: libraryHook(facts, 'saved-later', 'en') });
  assert.deepEqual(feat.lines.filter((l) => ['line', 'sub'].includes(l.slot)).map((l) => l.text), ['Save jobs to look at later', 'On your phone or your computer']);
  // A hook that doesn't use the slot's fact leaves its default phrasing.
  assert.equal(chooseLines(facts, 'hire20', ['employers-lede'], seededRandom(1)).post, undefined);
  // A fact with one phrasing has nothing else to say.
  assert.equal(chooseLines(facts, 'hire20', ['free'], seededRandom(1)).free, undefined);
});

test('the lines shared by variants A and B repeat neither hook', () => {
  // hire-hours and hire-minute are the two employer hooks of hire20: whichever comes first, neither is said again.
  const campaigns = [{ id: 'c1', status: 'active', objective: 'employer_signups', audience: 'employers', utm_campaign: 'shops-dec', languages: ['cs', 'en'] }];
  for (let seed = 1; seed <= 12; seed++) {
    const list = generateConcepts({ facts, settings: { ...SETTINGS, variants_per_concept: 3 }, campaigns, date: '2026-12-12', rng: seededRandom(seed), now: NOW });
    for (const c of list) {
      const hook = said(c.hook.lines.map((l) => l.text).join(' '));
      for (const l of c.lines) assert.notEqual(said(l.text), hook, `seed ${seed} ${c.lang} ${c.variant} ${c.hook.id}: ${l.slot}`);
      assert.deepEqual(checkConcept(c, facts, site).fails, []);
    }
  }
});
