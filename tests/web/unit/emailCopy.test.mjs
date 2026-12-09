// The email strings of the website: every key in both languages, the Czech in vykání.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { assertFormalCzech } from './czech.mjs';

const load = (lang) => JSON.parse(readFileSync(fileURLToPath(new URL(`../../../website/i18n/${lang}.json`, import.meta.url)), 'utf8'));
const en = load('en');
const cs = load('cs');

const SETTINGS_KEYS = ['title', 'lede', 'applicationsWorker', 'applicationsEmployer', 'messages', 'account', 'quiet',
  'unproven', 'reserved', 'sendTo', 'saved', 'loadError'];

test('Settings → Emails copy: every key in both languages, Czech formal', () => {
  for (const k of SETTINGS_KEYS) {
    const key = `settings.notifyEmails.${k}`;
    assert.ok(en[key] && cs[key], key);
    assertFormalCzech(cs[key], key);
  }
});
