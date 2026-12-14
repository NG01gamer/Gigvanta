// Where to get help at once (ui/helpLine.js): 112, Linka bezpečí 116 111 and the
// labour inspectorate (SÚIP), next to every report and block dialog, in the
// "Under 18?" box and in the guide.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fakeDocument } from './fakedom.mjs';
import { setDocument } from '../../../website/js/core/dom.js';
import { useStrings } from '../../../website/js/core/i18n.js';
import { helpLine, HELP_LINES } from '../../../website/js/ui/helpLine.js';
import { loadStrings, SITE } from './helpers.mjs';
import { assertFormalCzech } from './czech.mjs';

setDocument(fakeDocument());

const all = (n, pred, out = []) => { if (pred(n)) out.push(n); for (const c of n.childNodes || []) all(c, pred, out); return out; };
const links = (node) => all(node, (n) => n.tagName === 'A');

test('the strings exist in both languages, each sentence with its one link', () => {
  for (const lang of ['en', 'cs']) {
    const s = loadStrings(lang);
    assert.ok(s['help.title'], `${lang}: help.title`);
    for (const line of HELP_LINES) {
      assert.equal(s[line.key].split('{link}').length, 2, `${lang}: ${line.key} has one {link}`);
      // The accessible name starts from, or holds, the text people see (WCAG label in name).
      assert.ok(s[line.label].includes(line.text), `${lang}: ${line.label} contains "${line.text}"`);
    }
  }
  const cs = loadStrings('cs');
  for (const k of ['help.title', 'help.emergency', 'help.linka', 'help.work', 'help.emergencyLabel', 'help.linkaLabel', 'help.workLabel']) {
    assertFormalCzech(cs[k], k);
  }
  assert.match(cs['help.linka'], /Linka bezpečí/);
  assert.match(loadStrings('en')['help.work'], /labour inspectorate/);
});

test('the links are tel:112, tel:116111 and the labour inspectorate\'s website', () => {
  assert.deepEqual(HELP_LINES.map((l) => l.href), ['tel:112', 'tel:116111', 'https://www.suip.cz/']);
  for (const lang of ['en', 'cs']) {
    const s = loadStrings(lang);
    useStrings(lang, s);
    const box = helpLine();
    const found = links(box);
    assert.deepEqual(found.map((a) => a.getAttribute('href')), ['tel:112', 'tel:116111', 'https://www.suip.cz/']);
    assert.deepEqual(found.map((a) => a.textContent), ['112', '116 111', 'SÚIP']);
    assert.deepEqual(found.map((a) => a.getAttribute('aria-label')), [s['help.emergencyLabel'], s['help.linkaLabel'], s['help.workLabel']]);
    // The outside site opens in its own tab and learns nothing about the page.
    assert.equal(found[2].getAttribute('target'), '_blank');
    assert.match(found[2].getAttribute('rel'), /noopener/);
    assert.ok(box.textContent.includes(s['help.title']));
    assert.ok(box.textContent.includes(s['help.emergency'].replace('{link}', '112')));
    assert.ok(box.textContent.includes(s['help.linka'].replace('{link}', '116 111')));
    assert.ok(box.textContent.includes(s['help.work'].replace('{link}', 'SÚIP')));
  }
});

test('in a dialog the title is a strong line; on a page or in a box, a heading', () => {
  useStrings('en', loadStrings('en'));
  assert.equal(all(helpLine(), (n) => /^H\d$/.test(n.tagName || '')).length, 0);
  const h = all(helpLine({ level: 2, id: 'x-h' }), (n) => n.tagName === 'H2');
  assert.equal(h.length, 1);
  assert.equal(h[0].getAttribute('id'), 'x-h');
});

test('every report and block dialog, the youth box and the guide show it', () => {
  for (const f of ['ui/reportDialog.js', 'ui/blockDialog.js', 'ui/youthBox.js', 'screens/guide.js']) {
    const src = readFileSync(join(SITE, 'js', f), 'utf8');
    assert.match(src, /import \{ helpLine \} from '\.\.?\/(ui\/)?helpLine\.js';/, f);
    assert.match(src, /helpLine\(/, f);
  }
});
