// The privacy page with the real strings: the emails section, and the sentence
// only the owner can write, which stays off the page until it is written.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { fakeDocument } from './fakedom.mjs';
import { setDocument } from '../../../website/js/core/dom.js';
import { useStrings } from '../../../website/js/core/i18n.js';
import { render } from '../../../website/js/screens/privacy.js';

setDocument(fakeDocument());
const load = (lang) => JSON.parse(readFileSync(fileURLToPath(new URL(`../../../website/i18n/${lang}.json`, import.meta.url)), 'utf8'));
const strings = { en: load('en'), cs: load('cs') };
const PLACEHOLDER = "[[OWNER: name the safeguard in Resend's data processing agreement: EU–US Data Privacy Framework or standard contractual clauses]]";

function find(node, pred) {
  if (pred(node)) return node;
  for (const c of node.children || []) {
    const f = find(c, pred);
    if (f) return f;
  }
  return null;
}

for (const lang of ['en', 'cs']) {
  test(`privacy page (${lang}): an emails section that names Resend, and never an unwritten sentence`, async () => {
    useStrings(lang, strings[lang]);
    const page = await render();
    const sec = find(page, (n) => n.getAttribute && n.getAttribute('id') === 'privacy-emails');
    assert.ok(sec, 'the emails section is there');
    const text = sec.textContent;
    assert.ok(text.includes(strings[lang]['privacy.emails.title']));
    assert.ok(text.includes(lang === 'en' ? 'go out through Resend' : 'přes službu Resend'), text);
    assert.ok(!page.textContent.includes('[['), 'no placeholder on the page');
    assert.ok(!page.textContent.includes('OWNER'), 'no placeholder on the page');
  });
}

test('the transfer sentence: the placeholder in both languages, or written in both', () => {
  const states = ['en', 'cs'].map((lang) => {
    const p = strings[lang]['privacy.emails.body'][1];
    assert.equal(typeof p, 'string');
    if (p === PLACEHOLDER) return 'placeholder';
    assert.ok(!p.includes('[['), `${lang}: either exactly the placeholder or no [[ at all`);
    return 'written';
  });
  assert.equal(states[0], states[1], 'both languages are in the same state');
});
