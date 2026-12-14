import { test } from 'node:test';
import assert from 'node:assert/strict';
import { useStrings } from '../../../website/js/core/i18n.js';
import {
  fold, filterJobs, sortJobs, filtersFromQuery, filtersToQuery, filterSummary, similarJobs, skillMatch, skillItems,
} from '../../../website/js/core/jobFilter.js';
import { loadStrings } from './helpers.mjs';

const ctx = { hiddenCategories: new Set(), reportedJobIds: new Set() };
let seq = 0;
const job = (o = {}) => ({
  id: `j${++seq}`, title: 'Job', description: '', skills: '', employer_name: '', category: 'Tutoring',
  location: 'Praha 1', remote: false, duration_kind: 'hours', experience_level: 'none', payment_type: 'hourly',
  payment: 150, min_age: 15, created_at: '2026-12-01T10:00:00Z', ...o,
});
const ids = (list) => list.map((j) => j.id);

test('fold and search', () => {
  assert.equal(fold('Hlídání PSA'), 'hlidani psa');
  const dog = job({ title: 'Hlídání psa' });
  assert.deepEqual(ids(filterJobs([dog], { q: 'hlidani PSA' }, ctx)), [dog.id]);
  assert.deepEqual(filterJobs([dog], { q: 'kocka' }, ctx), []);
  const other = job({ title: 'Doučování', description: 'Matika', skills: 'trpělivost', employer_name: 'Žofie Nováková' });
  assert.equal(filterJobs([other], { q: 'matika' }, ctx).length, 1);
  assert.equal(filterJobs([other], { q: 'TRPELIVOST' }, ctx).length, 1);
  assert.equal(filterJobs([other], { q: 'zofie' }, ctx).length, 1);
  assert.equal(filterJobs([other], { q: 'zofie psa' }, ctx).length, 0);
  assert.equal(filterJobs([other], { q: '   ' }, ctx).length, 1);
});

test('the search finds a job by its category, as stored and as shown in either language', async () => {
  const code = job({ title: 'Web pro kavárnu', description: 'HTML a CSS', category: 'Programming' });
  const garden = job({ title: 'Sekání trávy', category: 'Gardening' });
  for (const lang of ['en', 'cs']) {
    useStrings(lang, await loadStrings(lang));
    assert.deepEqual(ids(filterJobs([code, garden], { q: 'Programming' }, ctx)), [code.id], lang);
    assert.deepEqual(ids(filterJobs([code, garden], { q: 'program' }, ctx)), [code.id], lang);
  }
  useStrings('cs', await loadStrings('cs'));
  assert.deepEqual(ids(filterJobs([code, garden], { q: 'programování' }, ctx)), [code.id]);
  assert.deepEqual(ids(filterJobs([code, garden], { q: 'programovani web' }, ctx)), [code.id]);
  assert.deepEqual(filterJobs([code, garden], { q: 'programming zahrada' }, ctx), []);
});

test('filters', () => {
  const hours = job({ duration_kind: 'hours' });
  const day = job({ duration_kind: 'day' });
  const days = job({ duration_kind: 'days' });
  const ongoing = job({ duration_kind: 'ongoing' });
  assert.deepEqual(ids(filterJobs([hours, day, days, ongoing], { oneOff: true }, ctx)), [hours.id, day.id]);
  assert.deepEqual(ids(filterJobs([hours, day, days], { duration: 'days' }, ctx)), [days.id]);

  const fixed = job({ payment_type: 'fixed', payment: 5000 });
  const cheap = job({ payment: 150 });
  const good = job({ payment: 250 });
  assert.deepEqual(ids(filterJobs([fixed, cheap, good], { payType: 'hourly', minPay: 200 }, ctx)), [good.id]);
  assert.deepEqual(ids(filterJobs([fixed, cheap, good], { payType: 'fixed' }, ctx)), [fixed.id]);

  const sixteen = job({ min_age: 16 });
  const fifteen = job({ min_age: 15 });
  assert.deepEqual(ids(filterJobs([sixteen, fifteen], { maxAge: 15 }, ctx)), [fifteen.id]);

  const pets = job({ category: 'Pet sitting' });
  const tutor = job({ category: 'Tutoring' });
  assert.deepEqual(ids(filterJobs([pets, tutor], {}, { ...ctx, hiddenCategories: new Set(['Pet sitting']) })), [tutor.id]);
  assert.deepEqual(ids(filterJobs([pets, tutor], {}, { ...ctx, reportedJobIds: new Set([tutor.id]) })), [pets.id]);
  assert.deepEqual(ids(filterJobs([pets, tutor], { category: 'Pet sitting' }, ctx)), [pets.id]);

  const p7remote = job({ location: 'Praha 7', remote: true });
  const p7 = job({ location: 'Praha 7', remote: false });
  const p2remote = job({ location: 'Praha 2', remote: true });
  assert.deepEqual(ids(filterJobs([p7remote, p7, p2remote], { location: 'Praha 7', remote: true }, ctx)), [p7remote.id]);
  assert.deepEqual(ids(filterJobs([p7remote, p7, p2remote], { location: 'Praha 7' }, ctx)), [p7remote.id, p7.id]);

  const some = job({ experience_level: 'some' });
  assert.deepEqual(ids(filterJobs([some, tutor], { experience: 'some' }, ctx)), [some.id]);
  assert.equal(filterJobs([tutor], {}, {}).length, 1);
});

test('sort', () => {
  const fixedNew = job({ payment_type: 'fixed', payment: 5000, created_at: '2026-12-05T10:00:00Z' });
  const hourlyOld = job({ payment: 150, created_at: '2026-12-01T10:00:00Z' });
  const hourlyMid = job({ payment: 300, created_at: '2026-12-03T10:00:00Z' });
  const noPay = job({ payment: null, payment_type: null, created_at: '2026-12-06T10:00:00Z' });
  const list = [fixedNew, hourlyOld, hourlyMid, noPay];
  assert.deepEqual(ids(sortJobs(list, 'pay_desc')), ids([hourlyMid, hourlyOld, fixedNew, noPay]));
  assert.deepEqual(ids(sortJobs(list, 'pay_asc')), ids([hourlyOld, hourlyMid, fixedNew, noPay]));
  assert.deepEqual(ids(sortJobs(list, 'newest')), ids([noPay, fixedNew, hourlyMid, hourlyOld]));
  const tieOld = job({ payment: 200, created_at: '2026-12-01T10:00:00Z' });
  const tieNew = job({ payment: 200, created_at: '2026-12-02T10:00:00Z' });
  assert.deepEqual(ids(sortJobs([tieOld, tieNew], 'pay_desc')), ids([tieNew, tieOld]));
  assert.deepEqual(ids(sortJobs([tieOld, tieNew], 'pay_asc')), ids([tieNew, tieOld]));
  assert.deepEqual(ids(list), ids([fixedNew, hourlyOld, hourlyMid, noPay]), 'sorting returns a copy');
});

test('query round-trip', () => {
  const qs = 'q=pes&cat=pet-sitting&loc=7&remote=1&pay=hourly&min=200';
  assert.equal(filtersToQuery(filtersFromQuery(new URLSearchParams(qs))).toString(), qs);
  const all = 'q=pes&cat=tutoring&loc=10&remote=1&dur=day&oneoff=1&exp=some&pay=fixed&min=250&age=16';
  assert.equal(filtersToQuery(filtersFromQuery(new URLSearchParams(all))).toString(), all);
  const f = filtersFromQuery(new URLSearchParams('cat=pet-sitting&loc=7'));
  assert.equal(f.category, 'Pet sitting');
  assert.equal(f.location, 'Praha 7');
  const bad = filtersFromQuery(new URLSearchParams('cat=nope&loc=11&dur=x&exp=y&pay=z&min=-3&age=abc&remote=yes'));
  assert.equal(filtersToQuery(bad).toString(), '');
});

test('summary', () => {
  useStrings('en', loadStrings('en'));
  assert.equal(filterSummary({ remote: true, payType: 'hourly', minPay: 200 }), 'Remote only · Hourly rate from 200 Kč/h');
  assert.equal(filterSummary({}), 'No filters');
  assert.equal(filterSummary({ category: 'Pet sitting', location: 'Praha 7' }), 'Pet sitting · Praha 7');
  useStrings('cs', loadStrings('cs'));
  assert.notEqual(filterSummary({}), 'No filters');
});

test('similar jobs', () => {
  const me = job({ category: 'Tutoring', location: 'Praha 1' });
  const sameCatOld = job({ category: 'Tutoring', location: 'Praha 9', created_at: '2026-11-01T10:00:00Z' });
  const sameCatNew = job({ category: 'Tutoring', location: 'Praha 9', created_at: '2026-12-04T10:00:00Z' });
  const sameDistrict = job({ category: 'Gardening', location: 'Praha 1', created_at: '2026-12-06T10:00:00Z' });
  const unrelated = job({ category: 'Gardening', location: 'Praha 5' });
  assert.deepEqual(ids(similarJobs(me, [unrelated, sameDistrict, me, sameCatOld, sameCatNew])),
    ids([sameCatNew, sameCatOld, sameDistrict]));
  assert.equal(similarJobs(me, [sameDistrict, sameCatOld, sameCatNew], 2).length, 2);
});

test('location filter: one place, all of Prague, outside Prague, Online', () => {
  const p2 = job({ location: 'Praha 2' });
  const p10 = job({ location: 'Praha 10' });
  const brno = job({ location: 'Brno' });
  const plzen = job({ location: 'Plzeň', remote: true });
  const elsewhere = job({ location: 'Jinde v ČR' });
  const online = job({ location: 'Online', remote: true });
  const older = job({ location: 'Praha-Zbraslav' });
  const all = [p2, p10, brno, plzen, elsewhere, online, older];
  assert.deepEqual(ids(filterJobs(all, { location: 'prague' }, ctx)), ids([p2, p10]));
  assert.deepEqual(ids(filterJobs(all, { location: 'outside' }, ctx)), ids([brno, plzen, elsewhere]));
  assert.deepEqual(ids(filterJobs(all, { location: 'Online' }, ctx)), ids([online]));
  assert.deepEqual(ids(filterJobs(all, { location: 'Plzeň' }, ctx)), ids([plzen]));
  assert.deepEqual(ids(filterJobs(all, { location: 'Jinde v ČR' }, ctx)), ids([elsewhere]));
  assert.deepEqual(ids(filterJobs(all, { location: 'Praha 10' }, ctx)), ids([p10]));
  // "Remote only" includes Online jobs, even one sent before the server ticked remote.
  assert.deepEqual(ids(filterJobs([...all, job({ location: 'Online', remote: false })], { remote: true }, ctx)).length, 3);
  assert.deepEqual(ids(filterJobs(all, { location: 'outside', remote: true }, ctx)), ids([plzen]));
});

test('location in the address: old links and readable values', () => {
  const from = (qs) => filtersFromQuery(new URLSearchParams(qs)).location;
  for (let n = 1; n <= 10; n++) assert.equal(from(`loc=${n}`), `Praha ${n}`, 'old links keep working');
  assert.equal(from('loc=prague'), 'prague');
  assert.equal(from('loc=outside'), 'outside');
  assert.equal(from('loc=online'), 'Online');
  assert.equal(from('loc=elsewhere'), 'Jinde v ČR');
  assert.equal(from('loc=brno'), 'Brno');
  assert.equal(from('loc=plzen'), 'Plzeň');
  assert.equal(from('loc=ceske-budejovice'), 'České Budějovice');
  assert.equal(from('loc=hradec-kralove'), 'Hradec Králové');
  assert.equal(from('loc=usti-nad-labem'), 'Ústí nad Labem');
  assert.equal(from('loc=karlovy-vary'), 'Karlovy Vary');
  for (const bad of ['loc=11', 'loc=0', 'loc=Brno', 'loc=praha', 'loc=vienna', 'loc=']) assert.equal(from(bad), undefined, bad);
  const to = (location) => filtersToQuery({ location }).toString();
  assert.equal(to('Praha 7'), 'loc=7');
  assert.equal(to('prague'), 'loc=prague');
  assert.equal(to('outside'), 'loc=outside');
  assert.equal(to('Online'), 'loc=online');
  assert.equal(to('Jinde v ČR'), 'loc=elsewhere');
  assert.equal(to('Zlín'), 'loc=zlin');
  assert.equal(to('Ústí nad Labem'), 'loc=usti-nad-labem');
  assert.equal(to('Praha-Zbraslav'), '');
  // Every place and group survives the round trip.
  for (const qs of ['loc=prague', 'loc=outside', 'loc=online', 'loc=elsewhere', 'loc=brno', 'loc=ostrava', 'loc=plzen',
                    'loc=liberec', 'loc=olomouc', 'loc=ceske-budejovice', 'loc=hradec-kralove', 'loc=usti-nad-labem',
                    'loc=pardubice', 'loc=zlin', 'loc=jihlava', 'loc=karlovy-vary', 'loc=kladno', 'loc=1', 'loc=10']) {
    assert.equal(filtersToQuery(filtersFromQuery(new URLSearchParams(qs))).toString(), qs);
  }
});

test('summary names the place or the area', () => {
  useStrings('en', loadStrings('en'));
  assert.equal(filterSummary({ location: 'prague' }), 'All of Prague');
  assert.equal(filterSummary({ location: 'outside', remote: true }), 'Anywhere outside Prague · Remote only');
  assert.equal(filterSummary({ location: 'Jinde v ČR' }), 'Elsewhere in Czechia');
  assert.equal(filterSummary({ location: 'Online' }), 'Online');
  assert.equal(filterSummary({ location: 'Hradec Králové' }), 'Hradec Králové');
  useStrings('cs', loadStrings('cs'));
  assert.equal(filterSummary({ location: 'prague' }), 'Celá Praha');
  assert.equal(filterSummary({ location: 'outside' }), 'Všude mimo Prahu');
  assert.equal(filterSummary({ location: 'Jinde v ČR' }), 'Jinde v ČR');
});

test('when in the address and the summary', () => {
  assert.deepEqual(filtersFromQuery(new URLSearchParams('when=summer,bogus,weekend')).when, ['weekend', 'summer']);
  assert.equal(filtersFromQuery(new URLSearchParams('when=bogus')).when, undefined);
  assert.equal(filtersToQuery({ when: ['summer', 'weekend'] }).toString(), 'when=weekend%2Csummer');
  assert.equal(filtersToQuery({ maxAge: 16, when: ['afterschool'] }).toString(), 'age=16&when=afterschool');
  assert.equal(filtersToQuery({ when: [] }).toString(), '');
  useStrings('en', loadStrings('en'));
  assert.ok(filterSummary({ when: ['weekend'] }).includes(loadStrings('en')['jobs.when.weekend']));
  assert.equal(filterSummary({ remote: true, when: ['weekend', 'summer'] }), 'Remote only · Weekend · Summer holidays');
});

test('when narrows, and ended jobs are left out', () => {
  const today = '2027-06-01';
  const sat = job({ schedule_kind: 'weekly', weekdays: [6], start_time: '09:00:00', end_time: '13:00:00' });
  const july = job({ schedule_kind: 'once', start_date: '2027-07-10' });
  const old = job({ schedule_kind: 'once', start_date: '2027-05-31' });
  const plain = job();
  const all = [sat, july, old, plain];
  assert.deepEqual(ids(filterJobs(all, {}, { ...ctx, today })), [sat.id, july.id, plain.id]);
  assert.deepEqual(ids(filterJobs(all, { when: ['weekend'] }, { ...ctx, today })), [sat.id, july.id]);
  assert.deepEqual(ids(filterJobs(all, { when: ['weekend', 'summer'] }, { ...ctx, today })), [july.id]);
  assert.deepEqual(ids(filterJobs([old], {}, { ...ctx, today: '2027-05-31' })), [old.id]);
});

test('matches my skills', () => {
  assert.equal(skillMatch('IT, hlídání psa', job({ title: 'IT podpora' })), true);
  assert.equal(skillMatch('IT', job({ title: 'Walk with dogs' })), false);
  assert.equal(skillMatch('Hlídání psa', job({ skills: 'hlidani psa, venceni' })), true);
  assert.equal(skillMatch('a', job({ title: 'a b' })), false);
  assert.equal(skillMatch('C++', job({ title: 'Hledám C++ programátora' })), true);
  assert.equal(skillMatch('office', job({ skills: 'ms_office' })), true);       // _ is a boundary
  assert.equal(skillMatch('ms office', job({ skills: 'ms_office' })), false);
  assert.equal(skillMatch('3d', job({ title: '3D tisk' })), true);
  assert.equal(skillMatch('3d', job({ title: '23D' })), false);
  assert.equal(skillMatch('psa', job({ description: 'Venčení psa' })), false);  // only skills and title
  assert.equal(skillMatch('', job({ title: 'IT podpora' })), false);
  assert.deepEqual(skillItems(' IT , a, , Hlídání  psa '), ['it', 'hlidani  psa']);
  assert.deepEqual(skillItems(null), []);
});

test('fits my week and my skills narrow the list', () => {
  const today = '2027-06-01';
  const sat = job({ title: 'IT podpora', schedule_kind: 'weekly', weekdays: [6], start_time: '09:00:00', end_time: '13:00:00' });
  const eve = job({ title: 'Hlídání', schedule_kind: 'weekly', weekdays: [6], start_time: '18:00:00', end_time: '21:00:00' });
  const plain = job({ title: 'IT kurz' });
  const all = [sat, eve, plain];
  const mine = { ...ctx, today, availability: new Set(['sat-am', 'sat-pm']), mySkills: 'IT' };
  assert.deepEqual(ids(filterJobs(all, { fit: true }, mine)), [sat.id]);
  assert.deepEqual(ids(filterJobs(all, { mySkills: true }, mine)), [sat.id, plain.id]);
  assert.deepEqual(ids(filterJobs(all, { fit: true, mySkills: true }, mine)), [sat.id]);
  assert.deepEqual(ids(filterJobs(all, { fit: true }, { ...mine, availability: new Set() })), []);
});

test('fit without availability is ignored', () => {
  assert.equal(filterJobs([job({})], { fit: true }, { ...ctx, availability: null }).length, 1);
  assert.equal(filterJobs([job({})], { fit: true }, ctx).length, 1);
});

test('my skills without a usable skill is ignored', () => {
  assert.equal(filterJobs([job({ title: 'Walk' })], { mySkills: true }, { ...ctx, mySkills: 'a, ,' }).length, 1);
  assert.equal(filterJobs([job({ title: 'Walk' })], { mySkills: true }, ctx).length, 1);
  assert.equal(filterJobs([job({ title: 'Walk' })], { mySkills: true }, { ...ctx, mySkills: 'IT' }).length, 0);
});

test('fit and my skills in the address and the summary', () => {
  useStrings('en', loadStrings('en'));
  const f = filtersFromQuery(new URLSearchParams('myskills=1&fit=1&when=weekend'));
  assert.equal(f.fit, true);
  assert.equal(f.mySkills, true);
  assert.equal(filtersToQuery(f).toString(), 'when=weekend&fit=1&myskills=1');
  assert.equal(filtersFromQuery(new URLSearchParams('fit=yes&myskills=0')).fit, undefined);
  assert.equal(filtersFromQuery(new URLSearchParams('fit=yes&myskills=0')).mySkills, undefined);
  assert.equal(filtersToQuery({ fit: false, mySkills: false }).toString(), '');
  assert.match(filterSummary({ fit: true, mySkills: true }), /·/);              // both chip labels listed
  assert.equal(filterSummary({ when: ['weekend'], fit: true, mySkills: true }), 'Weekend · Fits my week · Matches my skills');
  useStrings('cs', loadStrings('cs'));
  assert.equal(filterSummary({ fit: true, mySkills: true }), 'Když mám volno · Podle mých dovedností');
});
