// Notification emails link where the website links the same notification
// (the server's private.email_link reads the same fixture in pytest).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { hrefFor } from '../../../website/js/core/notifText.js';

const rows = JSON.parse(readFileSync(fileURLToPath(new URL('../../../supabase/tests/fixtures/email_links.json', import.meta.url)), 'utf8'));

test('email links follow the website', () => {
  assert.ok(rows.length > 0);
  for (const r of rows) assert.equal(hrefFor(r, null) ?? '#/notifications', r.link, `${r.kind} ${r.title}`);
});
