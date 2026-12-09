// The schedule rules with the browser's clock in Los Angeles, behind Prague's.
process.env.TZ = 'America/Los_Angeles';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { runScheduleCases } from './scheduleCases.mjs';

test('the zone took effect', () => assert.equal(new Date('2026-01-01T00:00:00Z').getTimezoneOffset(), 480));
runScheduleCases(test, assert);
