// The application's progress: applied → (shortlisted) → accepted → started →
// completed → confirmed, or applied → declined / withdrawn.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { timelineSteps } from '../../../website/js/ui/timeline.js';

const keys = (s) => s.map((x) => `${x.key}:${x.state}`);

test('pending waits on acceptance', () => {
  assert.deepEqual(keys(timelineSteps('pending')), ['applied:done', 'accepted:current', 'started:todo', 'completed:todo', 'confirmed:todo']);
});

test('a shortlisted application shows the shortlist as done', () => {
  assert.deepEqual(keys(timelineSteps('pending', { shortlisted: true })),
    ['applied:done', 'shortlisted:done', 'accepted:current', 'started:todo', 'completed:todo', 'confirmed:todo']);
});

test('accepted and in progress wait on the start', () => {
  assert.deepEqual(keys(timelineSteps('accepted')), ['applied:done', 'accepted:done', 'started:current', 'completed:todo', 'confirmed:todo']);
  assert.deepEqual(keys(timelineSteps('in_progress')), ['applied:done', 'accepted:done', 'started:current', 'completed:todo', 'confirmed:todo']);
});

test('completed waits on the worker\'s confirmation', () => {
  assert.deepEqual(keys(timelineSteps('completed')), ['applied:done', 'accepted:done', 'started:done', 'completed:done', 'confirmed:current']);
  assert.deepEqual(keys(timelineSteps('completed', { confirmed: true })).at(-1), 'confirmed:done');
});

test('rejected ends at declined, withdrawn at withdrawn', () => {
  assert.deepEqual(keys(timelineSteps('rejected')), ['applied:done', 'declined:current']);
  assert.deepEqual(keys(timelineSteps('withdrawn')), ['applied:done', 'withdrawn:current']);
});
