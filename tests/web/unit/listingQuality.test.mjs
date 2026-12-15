// The listing rules (core/listingQuality.js) against the cases the server and
// the desktop app share (supabase/tests/fixtures/listing_quality_cases.json),
// and the post-a-job form's checks built on them (core/validate.js jobFields).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import * as lq from '../../../website/js/core/listingQuality.js';
import * as v from '../../../website/js/core/validate.js';
import { errorMessage } from '../../../website/js/core/refusals.js';
import { loadStrings } from './helpers.mjs';

const CASES = JSON.parse(readFileSync(new URL('../../../supabase/tests/fixtures/listing_quality_cases.json',
                                              import.meta.url), 'utf8'));

test('the rules are the server\'s', () => {
  const r = CASES.rules;
  assert.deepEqual(lq.MIN_HOURLY_WAGE, r.min_hourly_wage);
  assert.equal(lq.HOURLY_MAX, r.hourly_max);
  assert.equal(lq.FIXED_MAX, r.fixed_max);
  assert.equal(lq.ADULT_WEEK_HOURS, r.adult_week_hours);
  assert.equal(lq.TITLE_MIN_CHARS, r.title_min_chars);
  assert.equal(lq.TITLE_MIN_WORDS, r.title_min_words);
  assert.equal(lq.DESCRIPTION_MIN_CHARS, r.description_min_chars);
  assert.equal(lq.DESCRIPTION_MIN_WORDS, r.description_min_words);
});

test('the cases have unique names and both answers', () => {
  for (const list of [CASES.text_cases, CASES.schedule_cases, CASES.pay_cases, CASES.flexible_pay_cases,
    CASES.flexible_schedule_cases]) {
    assert.equal(new Set(list.map((c) => c.name)).size, list.length);
    assert.ok(list.some((c) => c.expect) && list.some((c) => !c.expect));
  }
});

for (const c of CASES.text_cases) {
  test(`text: ${c.name}`, () => assert.equal(lq.textProblem(c.title, c.description), c.expect));
}
for (const c of [...CASES.schedule_cases, ...CASES.flexible_schedule_cases]) {
  test(`schedule: ${c.name}`, () => assert.equal(lq.scheduleProblem({ duration: '', ...c.job }), c.expect));
}
for (const c of [...CASES.pay_cases, ...CASES.flexible_pay_cases]) {
  test(`pay: ${c.name}`, () => {
    const p = lq.payProblem(c.job, c.today);
    assert.equal(p ? p.hint : null, c.expect);
  });
}

test('the minimum wage by day, and the next one', () => {
  assert.equal(lq.minWageOn('2025-12-31'), null);
  assert.deepEqual(lq.minWageOn('2026-12-31'), { from: '2026-01-01', czk: 134.4 });
  assert.deepEqual(lq.minWageOn('2027-01-01'), { from: '2027-01-01', czk: 148.3 });
  assert.deepEqual(lq.wageNow('2026-12-14'), { now: { from: '2026-01-01', czk: 134.4 }, next: { from: '2027-01-01', czk: 148.3 } });
  assert.equal(lq.wageNow('2027-02-01').next, null);
});

test('counting: characters, not UTF-16 units; words have a letter', () => {
  assert.equal(lq.chars('  😀 ab  '), 4);
  assert.deepEqual(lq.words('Úklid 3 zahrad, 2x týdně'), ['uklid', 'zahrad', '2x', 'tydne']);
});

const GOOD = CASES.text_cases.find((c) => c.name === 'a good English job');
const form = (over = {}) => ({
  title: GOOD.title, description: GOOD.description, category: 'Gardening', location: 'Praha 7',
  payment_type: 'hourly', payment: '200', duration_kind: 'hours', duration: 'Saturday morning', skills: '',
  experience_level: 'none', min_age: 15, schedule_kind: 'once', start_date: '2026-12-20', start_time: '09:00',
  end_time: '12:00', ...over,
});
const TODAY = '2026-12-14';
const keys = (errs) => Object.fromEntries(Object.entries(errs).map(([k, e]) => [k, e.key]));

test('the form: a publish meets the listing rules, a draft does not', () => {
  assert.deepEqual(v.jobFields(form(), TODAY, { isNew: true, listing: true }), {});
  const short = form({ title: 'Pes', description: 'Krátce.', payment: '100' });
  assert.deepEqual(keys(v.jobFields(short, TODAY, { isNew: true })), {});
  assert.deepEqual(keys(v.jobFields(short, TODAY, { isNew: true, listing: true })), {
    title: 'post_job.err.titleShort', description: 'post_job.err.descriptionShort', payment: 'post_job.err.payMin',
  });
  assert.deepEqual(v.jobFields(short, TODAY, { isNew: true, listing: true }).payment.params, { min: 135 });
  const jan = v.jobFields(form({ start_date: '2027-01-04', payment: '140' }), TODAY, { isNew: true, listing: true });
  assert.deepEqual(jan.payment, { key: 'post_job.err.payMin', params: { min: 149 } });
  assert.equal(v.jobFields(form({ payment: '2001' }), TODAY, { listing: true }).payment.key, 'post_job.err.payHighHourly');
  assert.equal(v.jobFields(form({ payment_type: 'fixed', payment: '200001' }), TODAY, { listing: true }).payment.key,
    'post_job.err.payHighFixed');
});

test('counting as a reader sees it, and a fixed pay covers one shift (20261229000400)', () => {
  assert.equal(lq.chars('a      b'), 3);
  assert.equal(lq.chars('a\u200b\u200b\u00ad b'), 3);
  assert.deepEqual(lq.countedWords('Úklid 3 zahrad a 2x týdně'), ['uklid', 'zahrad', 'tydne']);
  assert.equal(lq.wageDay({ schedule_kind: 'weekly', start_date: '2026-12-20' }, TODAY), lq.NO_END);
  assert.equal(lq.wageDay({ schedule_kind: 'flexible' }, TODAY), lq.NO_END);
  assert.equal(lq.wageDay({ schedule_kind: 'weekly', start_date: '2026-12-20', end_date: '2026-12-31' }, TODAY), '2026-12-31');
  const once = { schedule_kind: 'once', start_date: '2026-12-20', start_time: '08:00', end_time: '20:00' };
  assert.deepEqual(lq.fixedMinimum(once, TODAY),
    { min: 1613, wage: { from: '2026-01-01', czk: 134.4 }, minutes: 720, flexible: false, shifts: 1, shiftMinutes: 720 });
  assert.equal(lq.fixedMinimum({ schedule_kind: 'weekly' }, TODAY), null);
  const e = v.jobFields(form({ payment_type: 'fixed', payment: '1', start_time: '08:00', end_time: '20:00', min_age: 18 }),
    TODAY, { isNew: true, listing: true }).payment;
  assert.deepEqual(e, { key: 'post_job.err.payFixedMin', params: { min: 1613, hours: 12 } });
  assert.equal(v.jobFields(form({ payment_type: 'fixed', payment: '1613', start_time: '08:00', end_time: '20:00',
                                  min_age: 18 }), TODAY, { isNew: true, listing: true }).payment, undefined);
});

test('the form: what is missing from the schedule is marked where it goes', () => {
  const opt = { isNew: true, listing: true };
  assert.equal(v.jobFields(form({ start_time: '', end_time: '' }), TODAY, opt).start_time.key, 'post_job.err.whenTimes');
  // Every week may leave out its from date: it starts now.
  assert.deepEqual(v.jobFields(form({ schedule_kind: 'weekly', weekdays: [6], start_date: '' }), TODAY, opt), {});
  assert.deepEqual(v.jobFields(form({ schedule_kind: 'weekly', weekdays: [1, 2, 3, 4, 5, 6], start_time: '08:00',
                                      end_time: '17:00', min_age: 18 }), TODAY, opt).end_time,
                   { key: 'post_job.err.weekHours', params: { hours: 48 } });
  // A kind is asked for as before.
  assert.equal(v.jobFields(form({ schedule_kind: null }), TODAY, opt).schedule_kind.key, 'post_job.err.when');
});

test('the form: an edit checks only what changed, as the server does', () => {
  const stored = { ...form({ title: 'Pes', description: 'Krátce.', payment: 90, schedule_kind: null, start_date: null,
                             start_time: null, end_time: null }), status: 'open' };
  const same = { ...stored, payment: '90' };
  assert.deepEqual(v.jobFields(same, TODAY, { stored, listing: true }), {});
  assert.deepEqual(keys(v.jobFields({ ...same, skills: 'psi' }, TODAY, { stored, listing: true })), {});
  // The title and the description go together, and both are marked.
  assert.deepEqual(keys(v.jobFields({ ...same, description: 'Jiný krátký popis.' }, TODAY, { stored, listing: true })),
    { title: 'post_job.err.titleShort', description: 'post_job.err.descriptionShort' });
  assert.deepEqual(keys(v.jobFields({ ...same, payment: '95' }, TODAY, { stored, listing: true })),
    { payment: 'post_job.err.payMin' });
  // A draft's publish checks everything.
  assert.deepEqual(keys(v.jobFields(same, TODAY, { stored: { ...stored, status: 'draft' }, listing: true })), {
    title: 'post_job.err.titleShort', description: 'post_job.err.descriptionShort', schedule_kind: 'post_job.err.when',
    payment: 'post_job.err.payMin',
  });
});

test('every new message is in both languages', () => {
  const en = loadStrings('en');
  const cs = loadStrings('cs');
  const used = ['post_job.err.titleShort', 'post_job.err.descriptionShort', 'post_job.err.descriptionRepetitive',
    'post_job.err.whenTimes', 'post_job.err.flexibleDetails', 'post_job.err.weekHours',
    'post_job.err.payMin', 'post_job.err.payHighHourly', 'post_job.err.payHighFixed', 'post_job.err.payFixedMin',
    'post_job.count',
    'post_job.countEnough', 'post_job.countShort', 'post_job.tips.title', 'post_job.payHint', 'post_job.payHintNext',
    ...['tasks', 'place', 'who', 'bring', 'pay'].map((k) => `post_job.tips.${k}`),
    ...['job_title_short', 'job_description_short', 'job_description_repetitive', 'job_schedule_incomplete',
        'job_schedule_unrealistic', 'job_pay_unrealistic'].map((h) => errorMessage({ status: 400, hint: h }, 'job').key)];
  for (const key of used) {
    assert.ok(key in en, `en: ${key}`);
    assert.ok(key in cs, `cs: ${key}`);
  }
  assert.match(en['guide.pay.body'].join(' '), /148\.30/);
  assert.match(cs['guide.pay.body'].join(' '), /148,30/);
});

test('blank letters and a flexible job\'s hours (20261229000500)', () => {
  assert.equal(lq.chars('a\u115f\u1160\u3164\uffa0\u2800\u034f\u180e\u17b4\u17b5\u2061\u2064 b'), 3);
  assert.deepEqual(lq.tokens('ab \u3164\uffa0 cd \u115f'), ['ab', 'cd']);
  assert.equal(lq.flexibleMinutes('40 h'), 2400);
  assert.equal(lq.flexibleMinutes('2,5 hod týdně'), 150);
  assert.equal(lq.flexibleMinutes('3 hodiny'), 180);
  assert.equal(lq.flexibleMinutes('podle domluvy'), 60);
  assert.equal(lq.flexibleMinutes('2 dny'), 60);
  assert.equal(lq.flexibleMinutes('100 h'), lq.ADULT_WEEK_HOURS * 60);
  const flexible = { payment_type: 'fixed', schedule_kind: 'flexible', duration: '40 h', min_age: 18 };
  const e = v.jobFields(form({ ...flexible, payment: '1' }), TODAY, { isNew: true, listing: true }).payment;
  assert.deepEqual(e, { key: 'post_job.err.payFixedMinHours', params: { min: 5932, hours: 40 } });
  assert.equal(v.jobFields(form({ ...flexible, payment: '5932' }), TODAY, { isNew: true, listing: true }).payment,
    undefined);
});

test('a description counts letters, digits and spaces; a run of dates pays every shift (20261229000600)', () => {
  assert.equal(lq.textChars('ab, cd!! 😀 é'), 7);
  assert.equal(lq.textChars('a\u0301\u0301\u0301 b'), 3);
  const words = 'ab cd ef gh ij kl mn op qr st uv wx yz ba dc fe hg ji lk nm';
  for (const pad of ['.'.repeat(70), '!'.repeat(70), '😀'.repeat(70), `a${'\u0301'.repeat(70)}`]) {
    assert.equal(lq.descriptionProblem('Úklid zahrady v Letňanech', `${words} ${pad}`), 'job_description_short');
  }
  // Monday 2026-12-21 to Sunday 2026-12-27, Monday and Tuesday, 12 hours: 2 shifts.
  const run = { schedule_kind: 'dates', start_date: '2026-12-21', end_date: '2026-12-27', weekdays: [1, 2],
                start_time: '08:00', end_time: '20:00' };
  assert.equal(lq.runDays(run), 2);
  assert.equal(lq.runDays({ ...run, weekdays: null }), 7);
  assert.equal(lq.fixedMinimum(run, TODAY).min, 3226);
  const e = v.jobFields(form({ payment_type: 'fixed', payment: '1613', schedule_kind: 'dates', start_date: '2026-12-21',
                               end_date: '2026-12-27', weekdays: [1, 2], start_time: '08:00', end_time: '20:00', min_age: 18 }),
    TODAY, { isNew: true, listing: true }).payment;
  assert.deepEqual(e, { key: 'post_job.err.payFixedMinRun', params: { min: 3226, hours: 12, shifts: 2 } });
});

for (const c of CASES.youth_text_cases) {
  test(`youth text: ${c.text}`, () => assert.equal(lq.youthTextProblem(c.text), c.expect));
}
