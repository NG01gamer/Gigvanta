import { test } from 'node:test';
import assert from 'node:assert/strict';
import * as v from '../../../website/js/core/validate.js';
import { loadStrings } from './helpers.mjs';

const NOW = new Date('2026-12-07');
const seen = new Set();
const check = (r) => { if (r) seen.add(r.key); return r; };

test('names, email and passwords', () => {
  assert.equal(check(v.fullName('A')).key, 'form.err.nameRequired');
  assert.equal(v.fullName('  Eva Malá  '), null);
  assert.deepEqual(check(v.fullName('x'.repeat(83))), { key: 'form.err.nameLong', params: { count: 3 } });
  assert.equal(check(v.email('eva@example')).key, 'form.err.email');
  assert.equal(v.email(' eva@example.com '), null);
  assert.equal(check(v.newPassword('1234567')).key, 'form.err.passwordShort');
  assert.equal(v.newPassword('12345678'), null);
  assert.equal(check(v.signInPassword('123')).key, 'form.err.passwordRequired');
  assert.equal(v.signInPassword('1234'), null);
});

test('validate birth year', () => {
  assert.deepEqual(check(v.birthYear('2012', 'worker', NOW)), { key: 'auth.err.tooYoung' });
  assert.deepEqual(v.birthYear('2011', 'worker', NOW), { key: 'auth.err.tooYoung' });
  assert.equal(v.birthYear('2010', 'worker', NOW), null);
  // Employers give a year too, 18 or over (20261224100000_minor_privacy.sql).
  // Their message gives an example year an employer may enter.
  assert.equal(check(v.birthYear('', 'employer', NOW)).key, 'refusal.bad_year');
  assert.equal(check(v.birthYear('', 'worker', NOW)).key, 'auth.err.birthYear');
  assert.equal(v.birthYear('19x5', 'worker', NOW).key, 'auth.err.birthYear');
  assert.equal(v.birthYear('1900', 'worker', NOW).key, 'auth.err.birthYear');
  assert.equal(v.birthYear('2030', 'employer', NOW).key, 'refusal.bad_year');
  assert.equal(v.birthYear('19x5', 'employer', NOW).key, 'refusal.bad_year');
  assert.equal(v.birthYear('1980', 'employer', NOW), null);
  const year = Number(new Intl.DateTimeFormat('en', { timeZone: 'Europe/Prague', year: 'numeric' }).format(NOW));
  assert.equal(v.birthYear(String(year - 19), 'employer', NOW), null);                 // 18
  assert.deepEqual(check(v.birthYear(String(year - 18), 'employer', NOW)), { key: 'auth.err.employerTooYoung' });  // 17
  assert.equal(v.birthYear(String(year - 18), 'worker', NOW), null);
  assert.equal(v.birthYear('', 'someone'), null);
});

test('job fields', () => {
  const ok = { title: 'Venčení psa', description: 'Procházka', category: 'Pet sitting', location: 'Praha 10',
               payment_type: 'hourly', payment: '150', duration_kind: 'hours', duration: '2 h',
               skills: 'psi', experience_level: 'none', min_age: 15 };
  assert.deepEqual(v.jobFields(ok), {});
  const bad = v.jobFields({ title: '', description: ' ', category: 'Nope', location: 'Praha 11', payment_type: 'x',
                            payment: '12.5', duration_kind: '', duration: '', skills: 'x'.repeat(1001),
                            experience_level: '', min_age: 14 });
  assert.deepEqual(Object.keys(bad).sort(), ['category', 'description', 'duration', 'duration_kind',
    'experience_level', 'location', 'min_age', 'payment', 'payment_type', 'skills', 'title']);
  for (const e of Object.values(bad)) check(e);
  check(v.jobFields({ ...ok, payment: '0' }).payment);
  check(v.jobFields({ ...ok, title: 'x'.repeat(121) }).title);
  check(v.jobFields({ ...ok, description: 'x'.repeat(5001) }).description);
  check(v.jobFields({ ...ok, duration: 'x'.repeat(101) }).duration);
  assert.equal(v.jobFields({ ...ok, payment: '1500' }).payment, undefined);
  assert.equal(v.jobFields({ ...ok, min_age: '18' }).min_age, undefined);
  // A job kept at 17+ or 21+ (the server allows 15 to 21) can be saved as it is.
  assert.equal(v.jobFields({ ...ok, min_age: '17' }).min_age, undefined);
  assert.equal(v.jobFields({ ...ok, min_age: 21 }).min_age, undefined);
  check(v.jobFields({ ...ok, min_age: 22 }).min_age);
  check(v.jobFields({ ...ok, min_age: '16.5' }).min_age);
  // Digit groups as people type them ("1 500", also with the narrow no-break space).
  assert.equal(v.jobFields({ ...ok, payment: '1 500' }).payment, undefined);
  assert.equal(v.jobFields({ ...ok, payment: '1 500' }).payment, undefined);
  assert.equal(v.jobFields({ ...ok, payment: '12,5' }).payment.key, 'post_job.err.paymentWhole');
  assert.equal(v.jobFields({ ...ok, payment: '1000000' }).payment.key, 'post_job.err.paymentHigh');
});

test('when is the work', () => {
  const valid = { title: 'Hlídání psa', description: 'Procházka', category: 'Pet sitting', location: 'Praha 7',
                  payment_type: 'hourly', payment: '150', duration_kind: 'hours', duration: '2 h',
                  skills: 'psi', experience_level: 'none', min_age: 15 };
  assert.equal(v.jobFields({ ...valid, schedule_kind: 'dates', start_date: '2027-07-01', end_date: '2027-08-15' }, '2027-06-01',
    { isNew: true }).end_date.key, 'post_job.err.datesTooLong');
  assert.equal(v.jobFields({ ...valid }, '2027-06-01', { isNew: true }).schedule_kind.key, 'post_job.err.when');
  assert.equal(v.jobFields({ ...valid }, '2027-06-01', { isNew: false }).schedule_kind, undefined);
  assert.deepEqual(v.jobFields({ ...valid, schedule_kind: 'weekly', weekdays: [6], start_time: '09:00', end_time: '13:00' },
    '2027-06-01', { isNew: true }), {});
  assert.equal(v.jobFields({ ...valid, schedule_kind: 'once', start_date: '' }, '2027-06-01', { isNew: true }).start_date.key,
    'post_job.err.when');
  // Fields the kind doesn't use are never checked (they aren't sent).
  assert.deepEqual(v.jobFields({ ...valid, schedule_kind: 'flexible', start_date: '2020-01-01', start_time: '09:00' },
    '2027-06-01', { isNew: true }), {});
  // A from-date that has passed is fine while it stays as stored.
  const stored = { schedule_kind: 'weekly', weekdays: [6], start_date: '2027-05-01' };
  assert.deepEqual(v.jobFields({ ...valid, ...stored }, '2027-06-01', { stored }), {});
  assert.equal(v.jobFields({ ...valid, ...stored, start_date: '2027-05-02' }, '2027-06-01', { stored }).start_date.key,
    'post_job.err.pastDate');
});

test('whole crowns', () => {
  assert.equal(v.wholeCrowns('1 500'), 1500);
  assert.equal(v.wholeCrowns(' 180 '), 180);
  assert.equal(v.wholeCrowns('1 500'), 1500);
  assert.equal(v.wholeCrowns('12.5'), undefined);
  assert.equal(v.wholeCrowns('abc'), undefined);
  assert.equal(v.wholeCrowns(''), undefined);
});

test('texts', () => {
  assert.equal(v.coverMessage(''), null);
  assert.deepEqual(check(v.coverMessage('x'.repeat(2001))), { key: 'apply.err.long', params: { count: 1 } });
  assert.equal(check(v.messageBody('  ')).key, 'msg.err.empty');
  assert.equal(check(v.messageBody('x'.repeat(4001))).key, 'msg.err.long');
  assert.equal(v.messageBody('ahoj'), null);
  assert.equal(check(v.postBody('')).key, 'feed.err.postEmpty');
  assert.equal(check(v.postBody('x'.repeat(1001))).key, 'feed.err.postLong');
  assert.equal(check(v.commentBody('')).key, 'feed.err.commentEmpty');
  assert.equal(check(v.commentBody('x'.repeat(501))).key, 'feed.err.commentLong');
  assert.equal(v.commentBody('x'.repeat(500)), null);
  assert.equal(check(v.reviewComment('x'.repeat(1001))).key, 'review.err.long');
  assert.equal(v.reviewComment(''), null);
  assert.equal(v.messageBody('😀'.repeat(4000)), null, 'characters, not UTF-16 units');
});

test('hours, IČO, website, phone and skills', () => {
  assert.ok(check(v.hours('3.555')));
  assert.equal(v.hours('3.5'), null);
  assert.equal(v.hours('3,5'), null);
  assert.ok(v.hours('0'));
  assert.ok(v.hours('1000.01'));
  assert.equal(v.hours('1000'), null);
  assert.ok(v.hours('abc'));
  assert.equal(v.ico('25596641'), null);
  assert.ok(check(v.ico('25596642')));
  assert.equal(v.ico('00000019'), null);
  assert.ok(v.ico('1234567'));
  assert.equal(v.website(''), null);
  assert.equal(v.website('https://example.cz/firma'), null);
  assert.equal(v.website('https://firma.cz'), null);
  assert.equal(v.website('http://firma.cz'), null);
  assert.ok(check(v.website('javascript:alert(1)')));
  assert.ok(check(v.website('firma.cz')));
  assert.equal(v.website('javascript:alert(1)').key, 'verify.err.website');
  assert.ok(check(v.website('example.cz')));
  assert.ok(v.website(`https://${'x'.repeat(200)}`));
  assert.equal(v.phone('+420 777 123 456'), null);
  assert.ok(check(v.phone('777-abc')));
  assert.equal(v.skillsList('a, b, A'), null);
  assert.ok(check(v.skillsList(Array.from({ length: 16 }, (_, i) => `s${i}`).join(','))));
  assert.ok(check(v.skillsList('x'.repeat(41))));
});

test('verification: the company name and the optional business email', () => {
  assert.equal(v.companyName('Firma Test s.r.o.'), null);
  assert.equal(check(v.companyName('  ')).key, 'verify.err.companyName');
  assert.equal(check(v.companyName('x'.repeat(201))).key, 'verify.err.companyNameLong');
  assert.equal(v.companyName('x'.repeat(200)), null);
  assert.equal(v.businessEmail(''), null);
  assert.equal(v.businessEmail('info@firma.cz'), null);
  assert.equal(v.businessEmail('firma.cz').key, 'form.err.email');
  assert.ok(check(v.businessEmail(`${'a'.repeat(250)}@b.cz`)));
});

test('every key a check gives has text in both languages', () => {
  const en = loadStrings('en');
  const cs = loadStrings('cs');
  assert.ok(seen.size > 20);
  for (const key of seen) {
    assert.ok(key in en, `en: ${key}`);
    assert.ok(key in cs, `cs: ${key}`);
  }
});

test('job location: every place in Prague, outside it and Online; nothing else', () => {
  const ok = { title: 'Doučování', description: 'Matika', category: 'Tutoring', location: 'Praha 1',
               payment_type: 'hourly', payment: '200', duration_kind: 'hours', duration: '1 h',
               skills: '', experience_level: 'none', min_age: 15 };
  for (const location of ['Praha 1', 'Praha 10', 'Brno', 'Plzeň', 'České Budějovice', 'Ústí nad Labem', 'Kladno',
                          'Jinde v ČR', 'Online']) {
    assert.equal(v.jobFields({ ...ok, location }).location, undefined, location);
  }
  for (const location of ['', 'Praha 11', 'prague', 'outside', 'online', 'Plzen', 'Vídeň', 'Praha-Zbraslav']) {
    assert.equal(v.jobFields({ ...ok, location }).location.key, 'post_job.err.location', location);
  }
});
