// The application's progress: applied → accepted → started → completed, or
// applied → declined / withdrawn.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { timelineSteps } from '../../../website/js/ui/timeline.js';

const s = (status) => timelineSteps(status).map((x) => `${x.key}:${x.state}`);

test('pending waits on acceptance', () => {
  assert.deepEqual(s('pending'), ['applied:done', 'accepted:current', 'started:todo', 'completed:todo']);
});

test('accepted waits on the start', () => {
  assert.deepEqual(s('accepted'), ['applied:done', 'accepted:done', 'started:current', 'completed:todo']);
});

test('in progress: applied and accepted done, started current', () => {
  assert.deepEqual(s('in_progress'), ['applied:done', 'accepted:done', 'started:current', 'completed:todo']);
});

test('completed: all four done', () => {
  assert.deepEqual(s('completed'), ['applied:done', 'accepted:done', 'started:done', 'completed:done']);
});

test('rejected ends at declined', () => {
  assert.deepEqual(s('rejected'), ['applied:done', 'declined:current']);
});

test('withdrawn ends at withdrawn', () => {
  assert.deepEqual(s('withdrawn'), ['applied:done', 'withdrawn:current']);
});
