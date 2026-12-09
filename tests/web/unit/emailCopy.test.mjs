// The email strings of the website: every key in both languages, the Czech in vykání.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { assertFormalCzech } from './czech.mjs';
import { useStrings, t } from '../../../website/js/core/i18n.js';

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

const EMAIL_OFF_KEYS = ['pageTitle', 'title', 'group.applications', 'group.messages', 'group.account', 'stopOne', 'stopAll',
  'done', 'bad'];

test('email-off copy: every key in both languages, Czech formal', () => {
  for (const k of EMAIL_OFF_KEYS) {
    const key = `emailOff.${k}`;
    assert.ok(en[key] && cs[key], key);
    assertFormalCzech(cs[key], key);
  }
  useStrings('en', en);
  assert.equal(t('emailOff.title', { group: t('emailOff.group.messages') }), 'Stop emails about messages?');
  useStrings('cs', cs);
  assert.equal(t('emailOff.title', { group: t('emailOff.group.messages') }), 'Zrušit e-maily o zprávách?');
});

test('privacy email copy: Czech formal', () => {
  const paras = [...cs['privacy.emails.body'], cs['privacy.keep.body'][0], cs['privacy.delete.body'][0]];
  assert.ok(paras.length >= 5);
  paras.forEach((p, i) => assertFormalCzech(p, `privacy paragraph ${i}`));
  assert.ok(Array.isArray(en['privacy.emails.body']) && en['privacy.emails.body'].length === cs['privacy.emails.body'].length);
});
