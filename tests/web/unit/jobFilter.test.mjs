import { test } from 'node:test';
import assert from 'node:assert/strict';
import { useStrings } from '../../../website/js/core/i18n.js';
import {
  fold, filterJobs, sortJobs, filtersFromQuery, filtersToQuery, filterSummary, similarJobs,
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
