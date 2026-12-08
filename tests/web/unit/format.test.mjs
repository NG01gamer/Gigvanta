// Calendar-day rules use the browser's local time; pin it so the results don't
// depend on the machine running the tests.
process.env.TZ = 'Europe/Prague';

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { useStrings } from '../../../website/js/core/i18n.js';
import {
  payParts, payText, placeText, durationText, relativeTime, memberSince, pragueYear, ageFromBirthYear,
  brandColor, categorySlug, categoryLabel, CATEGORIES, DISTRICTS, longDate,
} from '../../../website/js/core/format.js';
import { loadStrings } from './helpers.mjs';

const NNBSP = '\u202F';
const en = () => useStrings('en', loadStrings('en'));
const cs = () => useStrings('cs', loadStrings('cs'));

test('pay', () => {
  assert.deepEqual(payParts(1500, 'hourly', 'en'), { number: `1${NNBSP}500`, unit: 'Kč/h' });
  assert.equal(payParts(350.5, 'fixed', 'en').number, '350,5');
  assert.equal(payParts(12000, 'fixed', 'cs').unit, 'Kč celkem');
  assert.equal(payParts(12000, 'fixed', 'cs').number, `12${NNBSP}000`);
  assert.equal(payParts(800, 'fixed', 'en').unit, 'Kč fixed');
  assert.equal(payParts(1234567.25, 'hourly', 'cs').number, `1${NNBSP}234${NNBSP}567,25`);
  assert.equal(payParts('150.00', 'hourly', 'en').number, '150');
  assert.equal(payText(1500, 'hourly', 'en'), `1${NNBSP}500\u00A0Kč/h`);
});

test('place', () => {
  en();
  assert.equal(placeText({ location: 'Praha 2', remote: true }), 'Praha 2 · Remote possible');
  assert.equal(placeText({ location: 'Praha 2', remote: false }), 'Praha 2');
  assert.equal(placeText({ location: null, remote: true }), 'Remote');
  assert.equal(placeText({ location: null, remote: false }), 'In person');
  assert.equal(placeText({ location: 'Praha 2', remote: true }, { long: true }), 'Praha 2 · Can be done remotely');
  cs();
  assert.equal(placeText({ location: 'Praha 2', remote: false }), 'Praha 2');
  assert.notEqual(placeText({ location: null, remote: true }), 'Remote');
});

test('duration', () => {
  en();
  assert.equal(durationText({ duration_kind: 'day', duration: 'Saturday' }), 'One day (Saturday)');
  assert.equal(durationText({ duration_kind: 'ongoing', duration: '' }), 'Ongoing');
  assert.equal(durationText({ duration_kind: null, duration: '2 h' }), '2 h');
  assert.equal(durationText({}), '');
});

const NOW = new Date('2026-12-07T15:00:00+01:00');
const ago = (ms) => new Date(NOW.getTime() - ms).toISOString();
const MIN = 60e3;
const H = 60 * MIN;
const D = 24 * H;

test('relative time (en)', () => {
  assert.equal(relativeTime(ago(30e3), NOW, 'en'), 'just now');
  assert.equal(relativeTime(ago(5 * MIN), NOW, 'en'), '5 min ago');
  assert.equal(relativeTime(ago(3 * H), NOW, 'en'), '3 h ago');
  assert.equal(relativeTime('2026-12-06T23:00+01:00', NOW, 'en'), 'yesterday');
  assert.equal(relativeTime(ago(3 * D), NOW, 'en'), '3 d ago');
  const old = relativeTime(ago(20 * D), NOW, 'en');
  assert.match(old, /2026/);
  assert.match(old, /\d\d:\d\d/);
  assert.equal(relativeTime(null, NOW, 'en'), '');
});

test('relative time (cs)', () => {
  assert.equal(relativeTime(ago(30e3), NOW, 'cs'), 'právě teď');
  assert.equal(relativeTime(ago(5 * MIN), NOW, 'cs'), 'před 5 min');
  assert.equal(relativeTime(ago(3 * H), NOW, 'cs'), 'před 3 h');
  assert.equal(relativeTime('2026-12-06T23:00+01:00', NOW, 'cs'), 'včera');
  assert.equal(relativeTime(ago(3 * D), NOW, 'cs'), 'před 3 dny');
  assert.match(relativeTime(ago(20 * D), NOW, 'cs'), /2026/);
});

test('member since', () => {
  assert.equal(memberSince('2026-11-03T10:00:00Z', 'en'), 'Member since November 2026');
  assert.equal(memberSince('2026-11-03T10:00:00Z', 'cs'), 'Členem od listopadu 2026');
});

test('age', () => {
  assert.equal(ageFromBirthYear(2010, new Date('2026-12-07')), 15);
  assert.equal(pragueYear(new Date('2027-01-01T00:30+01:00')), 2027);
  assert.equal(pragueYear(new Date('2026-12-31T22:59:00Z')), 2026);
});

test('brand colours', () => {
  assert.equal(brandColor('#4F7CAC'), '#5F7480');
  assert.equal(brandColor('#7955f5'), '#7A8B2E');
  assert.equal(brandColor('#123456'), '#123456');
});

test('categories', () => {
  assert.equal(CATEGORIES.length, 11);
  assert.equal(CATEGORIES[8], 'Social media management');
  assert.deepEqual(DISTRICTS, ['Praha 1', 'Praha 2', 'Praha 3', 'Praha 4', 'Praha 5', 'Praha 6', 'Praha 7',
                               'Praha 8', 'Praha 9', 'Praha 10']);
  assert.equal(categorySlug('Social media management'), 'social-media');
  assert.equal(categorySlug('Pet sitting'), 'pet-sitting');
  en();
  assert.equal(categoryLabel('Social media management'), 'Social media management');
  assert.equal(categoryLabel('Something old'), 'Something old');
  cs();
  assert.notEqual(categoryLabel('Pet sitting'), 'Pet sitting');
  for (const c of CATEGORIES) assert.notEqual(categoryLabel(c), `category.${categorySlug(c)}`);
});

test('long dates for "last checked" lines', () => {
  assert.equal(longDate('2026-12-07', 'en'), '7 December 2026');
  assert.equal(longDate('2026-12-07', 'cs'), '7. prosince 2026');
  assert.equal(longDate('nope', 'en'), '');
});

test('locations: Prague, outside Prague, then Online, stored as they read', async () => {
  const f = await import('../../../website/js/core/format.js');
  const outside = ['Brno', 'Ostrava', 'Plzeň', 'Liberec', 'Olomouc', 'České Budějovice', 'Hradec Králové',
                   'Ústí nad Labem', 'Pardubice', 'Zlín', 'Jihlava', 'Karlovy Vary', 'Kladno', 'Jinde v ČR'];
  assert.deepEqual(f.OUTSIDE_PRAGUE, outside);
  assert.equal(f.ELSEWHERE, 'Jinde v ČR');
  assert.equal(f.ONLINE, 'Online');
  assert.deepEqual(f.LOCATIONS, [...DISTRICTS, ...outside, 'Online']);
  assert.deepEqual(f.LOCATION_GROUPS.map((g) => [g.key, g.places]), [
    ['prague', DISTRICTS], ['outside', outside], ['online', ['Online']]]);
  // Every value is NFC, as the server compares it.
  for (const p of f.LOCATIONS) assert.equal(p, p.normalize('NFC'));
  en();
  assert.equal(f.locationLabel('Jinde v ČR'), 'Elsewhere in Czechia');
  assert.equal(f.locationLabel('Online'), 'Online');
  assert.equal(f.locationLabel('Plzeň'), 'Plzeň');
  assert.equal(f.locationLabel('Praha 3'), 'Praha 3');
  assert.equal(f.locationLabel('Praha-Zbraslav'), 'Praha-Zbraslav', 'an older value is shown as it is');
  assert.deepEqual(f.LOCATION_GROUPS.map((g) => f.locationGroupLabel(g.key)), ['Prague', 'Outside Prague', 'Online']);
  cs();
  assert.equal(f.locationLabel('Jinde v ČR'), 'Jinde v ČR');
  assert.equal(f.locationLabel('Online'), 'Online');
  assert.deepEqual(f.LOCATION_GROUPS.map((g) => f.locationGroupLabel(g.key)), ['Praha', 'Mimo Prahu', 'Online']);
});

test('place: outside Prague and Online', () => {
  en();
  assert.equal(placeText({ location: 'Brno', remote: true }), 'Brno · Remote possible');
  assert.equal(placeText({ location: 'Ústí nad Labem', remote: false }), 'Ústí nad Labem');
  assert.equal(placeText({ location: 'Jinde v ČR', remote: false }), 'Elsewhere in Czechia');
  assert.equal(placeText({ location: 'Jinde v ČR', remote: true }, { long: true }), 'Elsewhere in Czechia · Can be done remotely');
  assert.equal(placeText({ location: 'Online', remote: true }), 'Online');
  assert.equal(placeText({ location: 'Online', remote: true }, { long: true }), 'Online');
  assert.equal(placeText({ location: 'Online', remote: false }), 'Online');
  cs();
  assert.equal(placeText({ location: 'Jinde v ČR', remote: false }), 'Jinde v ČR');
  assert.equal(placeText({ location: 'Online', remote: true }), 'Online');
  assert.equal(placeText({ location: 'Plzeň', remote: false }), 'Plzeň');
});
