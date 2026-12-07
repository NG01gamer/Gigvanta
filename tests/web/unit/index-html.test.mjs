// The shell page: strings the publish workflow rewrites, and the strict CSP.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const INDEX = fileURLToPath(new URL('../../../website/index.html', import.meta.url));
const html = () => readFileSync(INDEX, 'utf8');
const count = (s, sub) => s.split(sub).length - 1;

test('index.html keeps the strings the publish workflow rewrites', () => {
  const s = html();
  for (const needle of [
    '<meta name="gigvanta:supabase-url" content="">',
    '<meta name="gigvanta:supabase-anon-key" content="">',
    '<meta property="og:image" content="img/find.webp">',
  ]) assert.equal(count(s, needle), 1, needle);
});
