// The "Under 18?" box on job pages: who sees it, and what it says.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { fakeDocument } from './fakedom.mjs';
import { setDocument } from '../../../website/js/core/dom.js';
import { useStrings } from '../../../website/js/core/i18n.js';
import { showsYouthBox, youthBox } from '../../../website/js/ui/youthBox.js';
import { loadStrings } from './helpers.mjs';

setDocument(fakeDocument());

test('who sees the box', () => {
  assert.equal(showsYouthBox({ min_age: 15 }, { signedIn: false, age: null }), true);
  assert.equal(showsYouthBox({ min_age: 15 }, { signedIn: true, age: 16 }), true);
  assert.equal(showsYouthBox({ min_age: 16 }, { signedIn: true, age: 17 }), true);
  assert.equal(showsYouthBox({ min_age: 15 }, { signedIn: true, age: 20 }), false);
  assert.equal(showsYouthBox({ min_age: 18 }, { signedIn: false }), false);
  assert.equal(showsYouthBox({ min_age: 18 }, { signedIn: true, age: 16 }), false);
  assert.equal(showsYouthBox({ min_age: 15 }, { signedIn: true, age: null }), false);   // an employer
  assert.equal(showsYouthBox({}, { signedIn: false }), true);                            // no age stored: 15+
});

test('what the box says', () => {
  const en = loadStrings('en');
  useStrings('en', en);
  const box = youthBox({ min_age: 15, schedule_kind: 'weekly', weekdays: [6], start_time: '09:00:00', end_time: '13:00:00' });
  const text = box.textContent;
  assert.ok(text.includes(en['u18.title']));
  assert.ok(text.includes(en['u18.schoolYear']));
  assert.ok(!text.includes(en['u18.evening']));
  assert.ok(text.includes(en['u18.allJobs']));
  assert.ok(text.includes(en['u18.footer']));
  assert.ok(text.includes(en['u18.guide']));
  const find = (n, pred) => (pred(n) ? n : (n.childNodes || []).map((c) => find(c, pred)).find(Boolean) || null);
  const link = find(box, (n) => n.tagName && n.tagName.toLowerCase() === 'a');
  assert.equal(link.getAttribute('href'), '#/guide');
});
