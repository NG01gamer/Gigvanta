// The app's youth-safety helpers for chats (ui-reference §5.14, SafetyService and MessagingService::safetyNote).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { hasContactDetails, viewerIsMinor, safetyNoteKey, contactWarningKey } from '../../../website/js/core/safety.js';

test('contact details are found', () => {
  for (const s of ['napiš mi na eva@seznam.cz', 'www.example.com', 'instagram.com/eva', '+420 777 123 456',
                   'zavolej mi 777123456', 'https://t.me/eva', 'EVA.CZ', 'tel. (777) 123-456', 'mrkni na discord.gg']) {
    assert.equal(hasContactDetails(s), true, s);
  }
});

test('ordinary text is not contact details', () => {
  for (const s of ['mám 2 psy a 3 kočky', '12 345 678', 'v 10:30 u metra', '', 'Platím 1 500 Kč/h, 2. 3. 2027',
                   'čeština.je fajn', 'eva@', 'Hlídání 14–18 h']) {
    assert.equal(hasContactDetails(s), false, s);
  }
  assert.equal(hasContactDetails(null), false);
});

test('a phone number needs nine digits in one run', () => {
  assert.equal(hasContactDetails('77 712 345'), false);   // 8
  assert.equal(hasContactDetails('777 12 34 56'), true);  // 9
  assert.equal(hasContactDetails('777 123 45 a 6'), false);
});

test('the viewer counts as a minor by the birth year alone, whatever the role', () => {
  assert.equal(viewerIsMinor({ role: 'worker', age: 16 }), true);
  assert.equal(viewerIsMinor({ role: 'employer', age: 17 }), true);
  assert.equal(viewerIsMinor({ role: 'worker', age: 18 }), false);
  assert.equal(viewerIsMinor({ role: 'employer' }), false);
  assert.equal(viewerIsMinor({ role: 'worker', age: null }), false);
  assert.equal(viewerIsMinor(null), false);
});

test('the safety note follows the conversation flag and who is looking', () => {
  assert.equal(safetyNoteKey({ minor_adult: true }, { role: 'worker', age: 16 }), 'safety.note.minor');
  assert.equal(safetyNoteKey({ minor_adult: true }, { role: 'employer' }), 'safety.note.adult');
  assert.equal(safetyNoteKey({ minor_adult: true }, { role: 'employer', age: 16 }), 'safety.note.minor');
  assert.equal(safetyNoteKey({ minor_adult: false }, { role: 'worker', age: 16 }), null);
  assert.equal(safetyNoteKey({ minor_adult: false }, { role: 'employer' }), null);
  assert.equal(safetyNoteKey(null, { role: 'employer' }), null);
});

test('contact warnings for received messages and the composer', () => {
  assert.equal(contactWarningKey('received', { age: 16 }), 'safety.contact.received.minor');
  assert.equal(contactWarningKey('received', { age: 30 }), 'safety.contact.received.adult');
  assert.equal(contactWarningKey('composer', { age: 15 }), 'safety.contact.composer.minor');
  assert.equal(contactWarningKey('composer', { role: 'employer' }), 'safety.contact.composer.adult');
});

test('when the viewer\'s profile could not be loaded, the wording does not guess their age', () => {
  // A 16-year-old whose profile failed to load must not get the adult wording.
  assert.equal(safetyNoteKey({ minor_adult: true }, null), 'safety.note.unknown');
  assert.equal(safetyNoteKey({ minor_adult: false }, null), null);
  assert.equal(contactWarningKey('received', null), 'safety.contact.received.unknown');
  assert.equal(contactWarningKey('composer', undefined), 'safety.contact.composer.unknown');
});
