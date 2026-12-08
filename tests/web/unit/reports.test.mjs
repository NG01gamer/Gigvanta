// api/reports.js: the stored English reason read back for a moderator.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { REPORT_REASONS, reasonParts } from '../../../website/js/api/reports.js';

test('a stored reason gives back its key and the free text as written', () => {
  assert.deepEqual(reasonParts('Something else'), { key: 'other', details: '' });
  assert.deepEqual(reasonParts('Scam, or asks me to pay money: chce zálohu 500 Kč'),
    { key: 'scam', details: 'chce zálohu 500 Kč' });
  for (const [key, label] of Object.entries(REPORT_REASONS)) {
    assert.deepEqual(reasonParts(label), { key, details: '' });
    assert.deepEqual(reasonParts(`${label}: x: y`), { key, details: 'x: y' });
  }
});

test('anything else is shown as stored', () => {
  for (const text of ['scam', 'Something elsewhere', 'Spam from the desktop app', '', null, undefined]) {
    assert.equal(reasonParts(text), null, String(text));
  }
});
