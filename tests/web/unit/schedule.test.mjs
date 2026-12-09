// The schedule rules with the browser's clock at UTC+14, a day ahead of Prague's.
process.env.TZ = 'Pacific/Kiritimati';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { runScheduleCases } from './scheduleCases.mjs';

test('the zone took effect', () => assert.equal(new Date('2026-01-01T00:00:00Z').getTimezoneOffset(), -840));
runScheduleCases(test, assert);
