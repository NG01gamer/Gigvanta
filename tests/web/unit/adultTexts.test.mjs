// The new texts about minors' privacy and adult employers: in both languages,
// Czech formal (vykání) and gender-neutral, and none of the forms the Czech
// checker flags.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { assertFormalCzech } from './czech.mjs';
import { loadStrings } from './helpers.mjs';
import { adultState } from '../../../website/js/ui/adultConfirm.js';

const en = loadStrings('en');
const cs = loadStrings('cs');
const KEYS = ['auth.err.employerTooYoung', 'auth.birthYearNoteEmployer', 'auth.notice.worker', 'settings.privateBody',
  'settings.privateMinorLocked', 'feed.rules.read', 'adult.title', 'adult.body', 'adult.button', 'adult.busy', 'adult.done',
  'adult.under18', 'refusal.adult_unconfirmed', 'refusal.birth_year_set', 'refusal.employer_under_18',
  'refusal.bad_year', 'refusal.verification_closed', 'notif.profile_private.switched.title',
  'notif.profile_private.switched.body'];

test('every new text is there in both languages', () => {
  for (const k of KEYS) {
    assert.equal(typeof en[k], 'string', `en ${k}`);
    assert.equal(typeof cs[k], 'string', `cs ${k}`);
    assert.ok(en[k].trim() && cs[k].trim(), k);
    assert.notEqual(en[k], cs[k], `${k} is translated`);
  }
});

test('the Czech is formal and names nobody by gender', () => {
  for (const k of KEYS) {
    assertFormalCzech(cs[k], k);
    assert.doesNotMatch(cs[k], /\bti, kdo\b/, `${k}: "ti, kdo"`);
    // "People signed in to Gigvanta", not "members" (členové), which names men.
    assert.doesNotMatch(cs[k], /členov|členky/u, `${k}: "členové"`);
    // No "uživatel/uživatelka" or past forms that pick a gender for the reader.
    assert.doesNotMatch(cs[k], /\b(jste|byl|byla)\s+(mohl|mohla|chtěl|chtěla|zadal|zadala)\b/u, k);
  }
  for (const k of ['privacy.keep.body', 'home.faq.data.a', 'privacy.browser.body']) {
    for (const p of cs[k]) { assertFormalCzech(p, k); assert.doesNotMatch(p, /\bti, kdo\b/, k); }
  }
});

test('in czech, the wait while the year is saved speaks as "we", like every progress message', () => {
  assert.equal(cs['adult.busy'], 'Potvrzujeme…');
});

test('employers are told the rule and that the year is entered once', () => {
  assert.match(en['adult.body'], /18 or over/);
  assert.match(en['adult.body'], /only once/);
  assert.match(cs['adult.body'], /jen jednou/);
  assert.match(en['auth.birthYearNoteEmployer'], /18 or over/);
});

test('only an employer without a year of birth, or with one under 18, sees the card', () => {
  assert.equal(adultState(null), null);
  assert.equal(adultState({ role: 'worker', birthYear: null, age: null }), null);
  assert.equal(adultState({ role: 'worker', birthYear: 2010, age: 15 }), null);
  assert.equal(adultState({ role: 'employer', birthYear: null, age: null }), 'confirm');
  assert.equal(adultState({ role: 'employer', birthYear: 2010, age: 15 }), 'under18');
  assert.equal(adultState({ role: 'employer', birthYear: 2008, age: 17 }), 'under18');
  assert.equal(adultState({ role: 'employer', birthYear: 2007, age: 18 }), null);
  assert.equal(adultState({ role: null, birthYear: null, age: null }), null);   // the profile isn't known yet
});
