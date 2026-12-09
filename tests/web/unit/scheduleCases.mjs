// The schedule rules' cases, run by schedule.test.mjs and schedule-la.test.mjs
// with the browser's clock in two time zones far from Prague's.
import {
  pragueToday, isoWeekday, addDays, hhmm, normalizeSchedule, shiftMinutes, jobDays, weekMinutes, lastDay, hasEnded,
  scheduleProblems, youthClash, youthCaution, youthNotes, matchesWhen, fitsWeek, AVAILABILITY_CODES, PARTS, SUMMER,
} from '../../../website/js/core/schedule.js';

export function runScheduleCases(test, assert) {
  test('prague dates', () => {
    assert.equal(pragueToday(new Date('2026-12-31T23:30:00Z')), '2027-01-01');
    assert.equal(pragueToday(new Date('2026-07-01T21:59:00Z')), '2026-07-01');
    assert.equal(pragueToday(new Date('2026-07-01T22:00:00Z')), '2026-07-02');
    assert.equal(pragueToday(new Date('2026-03-29T00:30:00Z')), '2026-03-29');   // the night clocks go forward
    assert.equal(pragueToday(new Date('2026-10-24T22:30:00Z')), '2026-10-25');   // the night clocks go back
    assert.equal(isoWeekday('2026-03-29'), 7);
    assert.equal(isoWeekday('2026-03-30'), 1);
    assert.equal(addDays('2026-10-24', 2), '2026-10-26');   // across the day clocks go back
    assert.equal(addDays('2026-03-28', 1), '2026-03-29');
    assert.equal(addDays('2026-03-01', -1), '2026-02-28');
    assert.deepEqual(jobDays({ schedule_kind: 'dates', start_date: '2026-10-23', end_date: '2026-10-26' }), [1, 5, 6, 7]);
    assert.deepEqual(jobDays({ schedule_kind: 'dates', start_date: '2026-10-23', end_date: '2026-10-26', weekdays: [2, 6] }), [6]);
    assert.deepEqual(jobDays({ schedule_kind: 'once', start_date: '2026-03-29' }), [7]);
    assert.deepEqual(jobDays({ schedule_kind: 'weekly', weekdays: [7, 1] }), [1, 7]);
    assert.deepEqual(jobDays({ schedule_kind: 'flexible' }), []);
    assert.deepEqual(jobDays({}), []);
  });

  test('times', () => {
    assert.equal(hhmm('09:00:00'), '09:00');
    assert.equal(hhmm('9:05'), '09:05');
    assert.equal(hhmm(''), null);
    assert.equal(hhmm(null), null);
  });

  test('normalised schedule fields', () => {
    assert.deepEqual(normalizeSchedule({ schedule_kind: 'once', start_date: '2027-07-10', end_date: '2027-07-11',
      weekdays: [6], start_time: '', end_time: '' }),
    { schedule_kind: 'once', start_date: '2027-07-10', end_date: null, weekdays: null, start_time: null, end_time: null });
    assert.deepEqual(normalizeSchedule({ schedule_kind: 'flexible', start_date: '2027-07-10', start_time: '09:00' }),
      { schedule_kind: 'flexible', start_date: null, end_date: null, weekdays: null, start_time: null, end_time: null });
    assert.deepEqual(normalizeSchedule({ schedule_kind: '', start_date: '2027-07-10' }),
      { schedule_kind: null, start_date: null, end_date: null, weekdays: null, start_time: null, end_time: null });
    assert.deepEqual(normalizeSchedule({ schedule_kind: 'weekly', weekdays: [7, 6, 6], start_time: '09:00:00', end_time: '13:00' }),
      { schedule_kind: 'weekly', start_date: null, end_date: null, weekdays: [6, 7], start_time: '09:00', end_time: '13:00' });
    assert.deepEqual(normalizeSchedule({ schedule_kind: 'dates', start_date: '2027-07-01', end_date: '2027-07-05', weekdays: [] }),
      { schedule_kind: 'dates', start_date: '2027-07-01', end_date: '2027-07-05', weekdays: null, start_time: null, end_time: null });
  });

  test('shifts and weeks', () => {
    assert.equal(shiftMinutes({ start_time: '20:00:00', end_time: '02:00' }), 360);
    assert.equal(shiftMinutes({ start_time: '18:00', end_time: '00:00' }), 360);
    assert.equal(shiftMinutes({ start_time: '18:00' }), null);
    assert.equal(weekMinutes({ schedule_kind: 'weekly', weekdays: [1, 2, 3, 4, 5, 6], start_time: '08:00', end_time: '15:00' }), 2520);
    assert.equal(weekMinutes({ schedule_kind: 'dates', start_date: '2027-07-01', end_date: '2027-07-10', start_time: '09:00', end_time: '15:00' }), 2520);
    assert.equal(weekMinutes({ schedule_kind: 'dates', start_date: '2027-07-01', end_date: '2027-07-06', start_time: '09:00', end_time: '15:00' }), 2160);
    assert.equal(weekMinutes({ schedule_kind: 'once', start_date: '2027-07-01', start_time: '09:00', end_time: '15:00' }), 360);
    assert.equal(weekMinutes({ schedule_kind: 'weekly', weekdays: [6] }), null);
  });

  test('youth clash matches the server', () => {           // the same cases as the server tests
    const once = (s, e, min_age = 15) => ({ min_age, schedule_kind: 'once', start_date: '2027-07-10', start_time: s, end_time: e });
    for (const [s, e] of [['18:00', '22:30'], ['05:30', '09:00'], ['20:00', '02:00'], ['18:00', '00:00'], ['08:00', '17:00']]) {
      assert.equal(youthClash(once(s, e)), true, `${s}-${e}`);
      assert.equal(youthClash(once(s, e, 18)), false, `${s}-${e} 18+`);
    }
    assert.equal(youthClash(once('06:00', '14:00')), false);
    assert.equal(youthClash(once('14:00', '22:00')), false);
    assert.equal(youthClash({ min_age: 15, schedule_kind: 'flexible' }), false);
    const w = { min_age: 15, schedule_kind: 'weekly', start_time: '08:00' };
    assert.equal(youthClash({ ...w, weekdays: [1, 2, 3, 4, 5, 6], end_time: '15:00' }), true);   // 42 h
    assert.equal(youthClash({ ...w, weekdays: [1, 2, 3, 4, 5], end_time: '16:00' }), false);     // 40 h
    const run = { min_age: 15, schedule_kind: 'dates', start_date: '2027-07-01', start_time: '09:00', end_time: '15:00' };
    assert.equal(youthClash({ ...run, end_date: '2027-07-10' }), true);
    assert.equal(youthClash({ ...run, end_date: '2027-07-06' }), false);
  });

  test('youth caution', () => {
    const once = (s, e) => ({ min_age: 15, schedule_kind: 'once', start_date: '2027-07-10', start_time: s, end_time: e });
    assert.equal(youthCaution(once('16:00', '21:00')), true);
    assert.equal(youthCaution(once('08:00', '15:30')), true);
    assert.equal(youthCaution(once('14:00', '20:00')), false);
    assert.equal(youthCaution({ ...once('16:00', '21:00'), min_age: 18 }), false);
  });

  test('youth notes', () => {
    assert.deepEqual(youthNotes({ min_age: 15, schedule_kind: 'weekly', weekdays: [6], start_time: '09:00', end_time: '13:00' }), ['u18.schoolYear']);
    assert.deepEqual(youthNotes({ min_age: 15, schedule_kind: 'once', start_date: '2027-07-10', start_time: '16:00', end_time: '21:00' }), ['u18.evening']);
    assert.deepEqual(youthNotes({ min_age: 15, schedule_kind: 'flexible' }), ['u18.noTimes', 'u18.schoolYear']);
    assert.deepEqual(youthNotes({ min_age: 15, schedule_kind: 'dates', start_date: '2027-07-05', end_date: '2027-07-09', start_time: '08:00', end_time: '15:30' }), ['u18.long']);   // 7.5 h, 37.5 h a week: allowed, but long
    assert.deepEqual(youthNotes({ min_age: 18, schedule_kind: 'flexible' }), []);
  });

  test('last day', () => {
    assert.equal(lastDay({ schedule_kind: 'once', start_date: '2027-07-10' }), '2027-07-10');
    assert.equal(lastDay({ schedule_kind: 'dates', start_date: '2027-07-01', end_date: '2027-07-05' }), '2027-07-05');
    assert.equal(lastDay({ schedule_kind: 'weekly', weekdays: [6], start_date: '2027-07-01' }), null);
    assert.equal(lastDay({ schedule_kind: 'weekly', weekdays: [6], end_date: '2027-08-31' }), '2027-08-31');
    assert.equal(lastDay({ schedule_kind: 'flexible' }), null);
    assert.equal(lastDay({}), null);
  });

  test('ended: the last day is before Prague\'s today', () => {
    const once = { schedule_kind: 'once', start_date: '2027-07-10' };
    assert.equal(hasEnded(once, '2027-07-10'), false);
    assert.equal(hasEnded(once, '2027-07-11'), true);
    assert.equal(hasEnded({ schedule_kind: 'weekly', weekdays: [6], start_date: '2020-01-04' }, '2027-07-11'), false);
    assert.equal(hasEnded({}, '2027-07-11'), false);
    assert.equal(hasEnded(null), false);
    assert.equal(hasEnded({ schedule_kind: 'once', start_date: addDays(pragueToday(), -1) }), true);
    assert.equal(hasEnded({ schedule_kind: 'once', start_date: pragueToday() }), false);
  });

  test('schedule problems mirror bad_schedule', () => {
    const today = '2027-06-01';
    const d = (n) => addDays(today, n);
    const good = [
      { schedule_kind: 'once', start_date: d(3) },
      { schedule_kind: 'once', start_date: d(3), start_time: '18:00', end_time: '22:00' },
      { schedule_kind: 'dates', start_date: d(3), end_date: d(33) },
      { schedule_kind: 'weekly', weekdays: [6], start_time: '09:00', end_time: '13:00' },
      { schedule_kind: 'weekly', weekdays: [6], start_date: d(1), end_date: d(367) },
      { schedule_kind: 'once', start_date: d(365), start_time: '08:00', end_time: '08:15' },
      { schedule_kind: 'once', start_date: d(3), start_time: '06:00', end_time: '18:00' },
      { schedule_kind: 'once', start_date: d(0), start_time: '20:00', end_time: '02:00' },
      { schedule_kind: 'flexible' },
      {},
    ];
    for (const s of good) assert.deepEqual(scheduleProblems(s, today), {}, JSON.stringify(s));
    const offDay = [1, 2, 3, 4, 5, 6, 7].find((w) => w !== isoWeekday(d(3)) && w !== isoWeekday(d(4)));
    const bad = [
      [{ schedule_kind: 'once' }, 'start_date', 'post_job.err.when'],
      [{ schedule_kind: 'once', start_date: d(3), end_date: d(4) }, 'end_date', 'post_job.err.when'],
      [{ schedule_kind: 'once', start_date: d(3), weekdays: [1] }, 'weekdays', 'post_job.err.when'],
      [{ schedule_kind: 'dates', start_date: d(3) }, 'end_date', 'post_job.err.when'],
      [{ schedule_kind: 'dates', start_date: d(3), end_date: d(3) }, 'end_date', 'post_job.err.endBeforeStart'],
      [{ schedule_kind: 'dates', start_date: d(3), end_date: d(34) }, 'end_date', 'post_job.err.datesTooLong'],
      [{ schedule_kind: 'dates', start_date: d(3), end_date: d(4), weekdays: [offDay] }, 'weekdays', 'post_job.err.daysOutside'],
      [{ schedule_kind: 'weekly' }, 'weekdays', 'post_job.err.days'],
      [{ schedule_kind: 'weekly', weekdays: [] }, 'weekdays', 'post_job.err.days'],
      [{ schedule_kind: 'weekly', weekdays: [0] }, 'weekdays', 'post_job.err.days'],
      [{ schedule_kind: 'weekly', weekdays: [8] }, 'weekdays', 'post_job.err.days'],
      [{ schedule_kind: 'weekly', weekdays: [6, 6] }, 'weekdays', 'post_job.err.days'],
      [{ schedule_kind: 'weekly', weekdays: [6], start_date: d(5), end_date: d(4) }, 'end_date', 'post_job.err.endBeforeStart'],
      [{ schedule_kind: 'weekly', weekdays: [6], start_date: d(1), end_date: d(368) }, 'end_date', 'post_job.err.weeklyLong'],
      [{ schedule_kind: 'weekly', weekdays: [6], end_date: d(367) }, 'end_date', 'post_job.err.farDate'],
      [{ schedule_kind: 'flexible', start_date: d(3) }, 'start_date', 'post_job.err.when'],
      [{ start_date: d(3) }, 'start_date', 'post_job.err.when'],
      [{ weekdays: [6] }, 'weekdays', 'post_job.err.when'],
      [{ schedule_kind: 'once', start_date: d(3), start_time: '09:00' }, 'end_time', 'post_job.err.when'],
      [{ schedule_kind: 'once', start_date: d(3), start_time: '09:00', end_time: '09:14' }, 'end_time', 'post_job.err.shift'],
      [{ schedule_kind: 'once', start_date: d(3), start_time: '06:00', end_time: '18:01' }, 'end_time', 'post_job.err.shift'],
      [{ schedule_kind: 'once', start_date: d(-1) }, 'start_date', 'post_job.err.pastDate'],
      [{ schedule_kind: 'once', start_date: d(366) }, 'start_date', 'post_job.err.farDate'],
    ];
    for (const [s, field, key] of bad) {
      assert.deepEqual(scheduleProblems(s, today), { [field]: key }, JSON.stringify(s));
    }
  });

  test('a date that has passed is fine until it changes', () => {
    const today = '2027-06-01';
    const stored = { schedule_kind: 'weekly', weekdays: [6], start_date: '2027-05-01', end_date: null };
    assert.deepEqual(scheduleProblems({ ...stored }, today, stored), {});
    assert.deepEqual(scheduleProblems({ ...stored, start_date: '2027-05-02' }, today, stored), { start_date: 'post_job.err.pastDate' });
    assert.deepEqual(scheduleProblems({ ...stored, schedule_kind: 'once', weekdays: null }, today, stored),   // a new kind
      { start_date: 'post_job.err.pastDate' });
    assert.deepEqual(scheduleProblems({ schedule_kind: 'flexible', start_time: '09:00', end_time: '10:00' }, today),
      { start_time: 'post_job.err.when', end_time: 'post_job.err.when' });
  });

  test('when matches', () => {
    const sat = { schedule_kind: 'weekly', weekdays: [6], start_time: '09:00', end_time: '13:00' };
    assert.equal(matchesWhen(sat, 'weekend'), true);
    assert.equal(matchesWhen(sat, 'afterschool'), false);
    assert.equal(matchesWhen({ schedule_kind: 'weekly', weekdays: [3], start_time: '14:00', end_time: '20:00' }, 'afterschool'), true);
    assert.equal(matchesWhen({ schedule_kind: 'weekly', weekdays: [3], start_time: '14:00', end_time: '20:01' }, 'afterschool'), false);
    assert.equal(matchesWhen({ schedule_kind: 'weekly', weekdays: [3], start_time: '18:00', end_time: '00:00' }, 'afterschool'), false);
    assert.equal(matchesWhen({ schedule_kind: 'weekly', weekdays: [5, 6], start_time: '16:00', end_time: '19:00' }, 'afterschool'), true);
    assert.equal(matchesWhen({ schedule_kind: 'dates', start_date: '2027-07-01', end_date: '2027-07-05' }, 'summer'), true);
    assert.equal(matchesWhen({ schedule_kind: 'dates', start_date: '2027-06-30', end_date: '2027-07-03' }, 'summer'), false);
    assert.equal(matchesWhen({ schedule_kind: 'weekly', weekdays: [6], start_date: '2027-07-03' }, 'summer'), false);
    assert.equal(matchesWhen({ schedule_kind: 'weekly', weekdays: [6], start_date: '2027-07-03', end_date: '2027-08-28' }, 'summer'), true);
    assert.equal(matchesWhen({ schedule_kind: 'once', start_date: '2027-08-31' }, 'summer'), true);
    assert.equal(matchesWhen({ schedule_kind: 'flexible' }, 'weekend'), false);
    assert.equal(matchesWhen({}, 'summer'), false);
  });

  test('fits my week', () => {
    const sat = { schedule_kind: 'weekly', weekdays: [6], start_time: '09:00', end_time: '13:00' };
    assert.equal(fitsWeek(sat, new Set(['sat-am', 'sat-pm'])), true);
    assert.equal(fitsWeek(sat, new Set(['sat-am'])), false);                     // 12-13 touches the afternoon
    assert.equal(fitsWeek({ ...sat, start_time: '09:00:00', end_time: '12:00:00' }, new Set(['sat-am'])), true);
    assert.equal(fitsWeek({ schedule_kind: 'weekly', weekdays: [6] }, new Set(['sat-eve'])), true);
    assert.equal(fitsWeek({ schedule_kind: 'weekly', weekdays: [6, 7] }, new Set(['sat-eve'])), false);
    assert.equal(fitsWeek({ ...sat, start_time: '05:00' }, new Set(AVAILABILITY_CODES)), false);
    assert.equal(fitsWeek({ ...sat, start_time: '18:00', end_time: '22:30' }, new Set(AVAILABILITY_CODES)), false);
    assert.equal(fitsWeek({ ...sat, start_time: '20:00', end_time: '02:00' }, new Set(AVAILABILITY_CODES)), false);
    assert.equal(fitsWeek({ ...sat, start_time: '06:00', end_time: '22:00' }, new Set(['sat-am', 'sat-pm', 'sat-eve'])), true);
    assert.equal(fitsWeek({ schedule_kind: 'flexible' }, new Set()), true);
    assert.equal(fitsWeek({}, new Set(AVAILABILITY_CODES)), false);
    // a run of dates: every day of it (2026-10-23 is a Friday, 2026-10-26 a Monday)
    const run = { schedule_kind: 'dates', start_date: '2026-10-23', end_date: '2026-10-26', start_time: '17:00', end_time: '20:00' };
    assert.equal(fitsWeek(run, new Set(['fri-eve', 'sat-eve', 'sun-eve', 'mon-eve'])), true);
    assert.equal(fitsWeek(run, new Set(['fri-eve', 'sat-eve', 'sun-eve'])), false);
    assert.equal(fitsWeek({ schedule_kind: 'once', start_date: '2026-03-29', start_time: '12:00', end_time: '17:00' },
      new Set(['sun-pm'])), true);
  });

  test('constants', () => {
    assert.equal(AVAILABILITY_CODES.length, 21);
    assert.deepEqual(AVAILABILITY_CODES.slice(0, 4), ['mon-am', 'mon-pm', 'mon-eve', 'tue-am']);
    assert.equal(AVAILABILITY_CODES[20], 'sun-eve');
    assert.deepEqual(PARTS.pm, [720, 1020]);
    assert.deepEqual(SUMMER, { from: '07-01', to: '08-31' });
  });
}
