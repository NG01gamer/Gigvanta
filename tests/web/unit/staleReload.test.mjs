// A screen whose import() fails reloads the page once (a tab from before a
// deploy), never twice in a row, and never while the site doesn't answer.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { reloadAfterFailedImport, importWorked, RELOAD_KEY } from '../../../website/js/core/staleReload.js';

function memory() {
  const m = new Map();
  return { getItem: (k) => (m.has(k) ? m.get(k) : null), setItem: (k, v) => m.set(k, String(v)),
           removeItem: (k) => m.delete(k) };
}
const up = async () => true;
const down = async () => false;

test('the first failed import reloads, the next one right after does not', async () => {
  const storage = memory();
  let reloads = 0;
  const reload = () => { reloads += 1; };
  assert.equal(await reloadAfterFailedImport({ storage, reload, reachable: up }), true);
  assert.equal(reloads, 1);
  assert.ok(storage.getItem(RELOAD_KEY));
  // After the reload the import fails again: the screen shows its error instead.
  assert.equal(await reloadAfterFailedImport({ storage, reload, reachable: up }), false);
  assert.equal(reloads, 1);
});

test('a screen that loads clears the note, so a later deploy may reload once again', async () => {
  const storage = memory();
  let reloads = 0;
  const reload = () => { reloads += 1; };
  await reloadAfterFailedImport({ storage, reload, reachable: up });
  importWorked({ storage });
  assert.equal(storage.getItem(RELOAD_KEY), null);
  assert.equal(await reloadAfterFailedImport({ storage, reload, reachable: up }), true);
  assert.equal(reloads, 2);
});

test('offline (the site does not answer) it shows the screen\'s message instead of reloading', async () => {
  const storage = memory();
  let reloads = 0;
  assert.equal(await reloadAfterFailedImport({ storage, reload: () => { reloads += 1; }, reachable: down }), false);
  assert.equal(reloads, 0);
  assert.equal(storage.getItem(RELOAD_KEY), null, 'the one reload is kept for when the site answers');
});

test('without sessionStorage, or when it throws, it never reloads (it could loop)', async () => {
  let reloads = 0;
  const reload = () => { reloads += 1; };
  assert.equal(await reloadAfterFailedImport({ storage: null, reload, reachable: up }), false);
  const broken = { getItem() { throw new Error('denied'); }, setItem() { throw new Error('denied'); },
                   removeItem() { throw new Error('denied'); } };
  assert.equal(await reloadAfterFailedImport({ storage: broken, reload, reachable: up }), false);
  const full = { getItem: () => null, setItem() { throw new Error('quota'); }, removeItem() {} };
  assert.equal(await reloadAfterFailedImport({ storage: full, reload, reachable: up }), false);
  assert.doesNotThrow(() => importWorked({ storage: broken }));
  assert.equal(reloads, 0);
});

test('the router reloads only for a failed import, not for a screen that fails to draw', () => {
  const src = readFileSync(new URL('../../../website/js/core/router.js', import.meta.url), 'utf8');
  const at = src.indexOf('mod = await def.load();');
  assert.ok(at > 0, 'the router loads screens with def.load()');
  const block = src.slice(src.lastIndexOf('try {', at), src.indexOf('importWorked();', at));
  assert.match(block, /catch \(err\) \{[\s\S]*await reloadAfterFailedImport\(\)[\s\S]*throw err;/);
  assert.doesNotMatch(block, /mod\.render/);
});

test('Message, the one other lazy import, reloads the same way instead of only saying it failed', () => {
  const src = readFileSync(new URL('../../../website/js/ui/messageButton.js', import.meta.url), 'utf8');
  const at = src.indexOf("await import('../api/messages.js')");
  assert.ok(at > 0, 'Message loads the chat module lazily');
  const block = src.slice(src.lastIndexOf('try {', at), src.indexOf('openConversation(', at));
  assert.match(block, /catch \(err\) \{[\s\S]*await reloadAfterFailedImport\(\)[\s\S]*throw err;/);
  // No other lazy import is left without it.
  const lazy = [];
  const walk = (dir) => {
    for (const f of readdirSync(dir, { withFileTypes: true })) {
      const p = new URL(`${f.name}${f.isDirectory() ? '/' : ''}`, dir);
      if (f.isDirectory()) walk(p);
      else if (f.name.endsWith('.js') && /\bimport\(\s*['"]/.test(readFileSync(p, 'utf8'))) lazy.push(f.name);
    }
  };
  walk(new URL('../../../website/js/', import.meta.url));
  assert.deepEqual(lazy.sort(), ['main.js', 'messageButton.js']);
});
