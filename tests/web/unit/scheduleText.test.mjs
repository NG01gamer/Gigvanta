import { test } from 'node:test';
import assert from 'node:assert/strict';
import { scheduleText, durationFor, derivedDurationKind, weekdayNames, weekdayFullNames, youthReviewed, reviewKey }
  from '../../../website/js/core/scheduleText.js';

const once = { schedule_kind: 'once', start_date: '2026-12-12', start_time: '18:00:00', end_time: '22:00:00' };

test('the examples in both languages', () => {
  assert.equal(scheduleText(once, 'en'), 'Sat 12 Dec, 18:00–22:00');
  assert.equal(scheduleText(once, 'cs'), 'so 12. 12., 18:00–22:00');
  const run = { schedule_kind: 'dates', start_date: '2027-07-01', end_date: '2027-07-05', weekdays: [1, 2, 3, 4, 5], start_time: '08:00', end_time: '14:00' };
  assert.equal(scheduleText(run, 'en'), '1–5 Jul, Mon–Fri, 8:00–14:00');
  assert.equal(scheduleText(run, 'cs'), '1.–5. 7., po–pá, 8:00–14:00');
  const sat = { schedule_kind: 'weekly', weekdays: [6], start_date: '2027-01-09', start_time: '09:00', end_time: '13:00' };
  assert.equal(scheduleText(sat, 'en'), 'Every Saturday, 9:00–13:00 · from 9 Jan');
  assert.equal(scheduleText(sat, 'cs'), 'Každou sobotu, 9:00–13:00 · od 9. 1.');
  assert.equal(scheduleText({ schedule_kind: 'flexible' }, 'en'), 'Flexible hours');
  assert.equal(scheduleText({ schedule_kind: 'flexible' }, 'cs'), 'Čas podle dohody');
  const late = { ...once, start_time: '20:00', end_time: '02:00' };
  assert.equal(scheduleText(late, 'en'), 'Sat 12 Dec, 20:00–2:00 (next day)');
  assert.equal(scheduleText(late, 'cs'), 'so 12. 12., 20:00–2:00 (do dalšího dne)');
});

test('more shapes', () => {
  const span = { schedule_kind: 'dates', start_date: '2026-12-28', end_date: '2027-01-03' };
  assert.equal(scheduleText(span, 'en'), '28 Dec – 3 Jan');
  assert.equal(scheduleText(span, 'cs'), '28. 12. – 3. 1.');
  const mwf = { schedule_kind: 'weekly', weekdays: [1, 3, 5] };
  assert.equal(scheduleText(mwf, 'en'), 'Every week: Mon, Wed, Fri');
  assert.equal(scheduleText(mwf, 'cs'), 'Každý týden: po, st, pá');
  assert.equal(scheduleText({ schedule_kind: 'weekly', weekdays: [1, 2, 3, 4, 5] }, 'cs'), 'Každý týden: po–pá');
  assert.equal(scheduleText({ schedule_kind: 'weekly', weekdays: [1, 2, 3, 5, 6] }, 'en'), 'Every week: Mon–Wed, Fri, Sat');
  const until = { schedule_kind: 'weekly', weekdays: [6], end_date: '2027-06-30' };
  assert.equal(scheduleText(until, 'en'), 'Every Saturday · until 30 Jun');
  assert.equal(scheduleText(until, 'cs'), 'Každou sobotu · do 30. 6.');
  const both = { ...until, start_date: '2027-01-09' };
  assert.equal(scheduleText(both, 'en'), 'Every Saturday · 9 Jan – 30 Jun');
  assert.equal(scheduleText(both, 'cs'), 'Každou sobotu · 9. 1. – 30. 6.');
  assert.deepEqual([1, 2, 3, 4, 5, 6, 7].map((w) => scheduleText({ schedule_kind: 'weekly', weekdays: [w] }, 'cs')),
    ['Každé pondělí', 'Každé úterý', 'Každou středu', 'Každý čtvrtek', 'Každý pátek', 'Každou sobotu', 'Každou neděli']);
  assert.deepEqual([1, 2, 3, 4, 5, 6, 7].map((w) => scheduleText({ schedule_kind: 'weekly', weekdays: [w] }, 'en')),
    ['Every Monday', 'Every Tuesday', 'Every Wednesday', 'Every Thursday', 'Every Friday', 'Every Saturday', 'Every Sunday']);
  assert.equal(scheduleText({ schedule_kind: 'once', start_date: '2027-03-01', start_time: '08:00', end_time: '08:15' }, 'en'),
    'Mon 1 Mar, 8:00–8:15');
  assert.equal(scheduleText({ schedule_kind: 'weekly', weekdays: null }, 'en'), 'Every week');
  assert.deepEqual(weekdayNames('cs'), ['po', 'út', 'st', 'čt', 'pá', 'so', 'ne']);
  // Screen readers read the full names: 'ne' alone is the word "no".
  assert.deepEqual(weekdayFullNames('cs'), ['pondělí', 'úterý', 'středa', 'čtvrtek', 'pátek', 'sobota', 'neděle']);
  assert.deepEqual(weekdayFullNames('en'), ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday']);
  assert.deepEqual(weekdayFullNames('xx'), weekdayFullNames('en'));
  for (const lang of ['en', 'cs']) {
    const noDates = { schedule_kind: 'dates', start_time: '09:00', end_time: '13:00' };
    assert.equal(scheduleText(noDates, lang), '', 'From-to without dates has no text yet');
    assert.equal(scheduleText({ ...noDates, weekdays: [6] }, lang), '');
    assert.equal(scheduleText({ schedule_kind: 'dates', start_date: 'x', end_date: '' }, lang), '');
  }
  assert.equal(scheduleText({ schedule_kind: 'dates', start_date: '2027-07-01', weekdays: [6], start_time: '09:00', end_time: '13:00' }, 'en'),
    '1 Jul, Sat, 9:00–13:00');
  assert.equal(scheduleText({ schedule_kind: 'dates', end_date: '2027-07-05' }, 'cs'), '5. 7.');
  assert.equal(scheduleText({}, 'en'), '');
  assert.equal(scheduleText(null, 'cs'), '');
});

test('every generated text fits in 100 characters', () => {
  let longest = '';
  for (let set = 1; set < 128; set += 1) {
    const weekdays = [1, 2, 3, 4, 5, 6, 7].filter((d) => set & (1 << (d - 1)));
    for (const kind of ['weekly', 'dates']) {
      const job = { schedule_kind: kind, weekdays, start_date: '2026-12-28', end_date: '2027-01-03', start_time: '20:00', end_time: '02:00' };
      for (const lang of ['cs', 'en']) {
        const text = scheduleText(job, lang);
        assert.ok(text.length > 0 && text.length <= 100, text);
        if (text.length > longest.length) longest = text;
      }
    }
  }
  assert.ok(longest.length > 40, longest);
});

test('regenerate or keep', () => {
  const sat = { schedule_kind: 'weekly', weekdays: [6] };
  const sun = { schedule_kind: 'weekly', weekdays: [7] };
  assert.deepEqual(durationFor('', null, sat, 'cs'), { text: 'Každou sobotu', own: false });
  assert.deepEqual(durationFor('Every Saturday', sat, sun, 'cs'), { text: 'Každou neděli', own: false });
  assert.deepEqual(durationFor('Každou sobotu ', sat, sun, 'en'), { text: 'Every Sunday', own: false });
  assert.deepEqual(durationFor('Po domluvě', sat, sun, 'cs'), { text: 'Po domluvě', own: true });
  assert.deepEqual(durationFor('Sobota ráno', null, sun, 'cs'), { text: 'Sobota ráno', own: true });
});

test('duration kind from the schedule', () => {
  assert.equal(derivedDurationKind(once, 'ongoing'), 'hours');                                    // 4 h
  assert.equal(derivedDurationKind({ ...once, end_time: '22:01' }, 'hours'), 'day');
  assert.equal(derivedDurationKind({ schedule_kind: 'once', start_date: '2026-12-12' }, 'hours'), 'day');
  assert.equal(derivedDurationKind({ schedule_kind: 'dates' }, 'hours'), 'days');
  assert.equal(derivedDurationKind({ schedule_kind: 'weekly' }, 'hours'), 'ongoing');
  assert.equal(derivedDurationKind({ schedule_kind: 'flexible' }, 'days'), 'days');
  assert.equal(derivedDurationKind({}, 'days'), 'days');                                          // old job without a kind
});

test('youthReviewed: under 18 with schedule details in the employer\'s own words, as the server holds them', () => {
  const weekly = { schedule_kind: 'weekly', weekdays: [2, 4], start_time: '16:00', end_time: '20:00', min_age: 15 };
  // A flexible job, or one without a schedule, with any details.
  assert.equal(youthReviewed({ schedule_kind: 'flexible', duration: 'Sobota dopoledne, asi 3 hodiny', min_age: 15 }), true);
  assert.equal(youthReviewed({ duration: '2 h' }), true);   // no age: 15
  // The generated text in either language, or none, isn't held.
  assert.equal(youthReviewed({ ...weekly, duration: scheduleText(weekly, 'cs') }), false);
  assert.equal(youthReviewed({ ...weekly, duration: ` ${scheduleText(weekly, 'en')} ` }), false);
  assert.equal(youthReviewed({ ...weekly, duration: '' }), false);
  assert.equal(youthReviewed({ ...weekly, duration: 'Út a čt odpoledne, občas déle' }), true);
  // Adults never.
  assert.equal(youthReviewed({ schedule_kind: 'flexible', duration: 'Kdykoli', min_age: 18 }), false);
  assert.equal(reviewKey('job.review.pendingBody', { schedule_kind: 'flexible', duration: 'Kdykoli', min_age: 16 }),
    'job.review.pendingBodyYouth');
  assert.equal(reviewKey('job.review.pendingBody', { ...weekly, min_age: 18, duration: 'x' }), 'job.review.pendingBody');
});
