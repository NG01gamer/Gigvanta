// The website's verification switch: VERIFICATION_OPEN, overridden on the test server only.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { VERIFICATION_OPEN, verificationOpen } from '../../../website/js/config.js';

const SOURCE = readFileSync(new URL('../../../website/js/config.js', import.meta.url), 'utf8');
const LINE = /export const VERIFICATION_OPEN = (true|false);/;

/** config.js with VERIFICATION_OPEN set to `open`, as the owner's commit would set it. */
async function configWith(open) {
  assert.match(SOURCE, LINE);
  const text = SOURCE.replace(LINE, `export const VERIFICATION_OPEN = ${open};`);
  return import(`data:text/javascript,${encodeURIComponent(text)}`);
}

function page(hostname, tag) {
  globalThis.location = { hostname };
  globalThis.document = {
    querySelector: (sel) => (tag !== undefined && sel === 'meta[name="gigvanta:verification-open"]'
      ? { getAttribute: () => tag } : null),
  };
}

test('without the test switch, the constant decides', async () => {
  for (const open of [false, true]) {
    const config = await configWith(open);
    page('gigvanta.eu');
    assert.equal(config.verificationOpen(), open);
    page('127.0.0.1');
    assert.equal(config.verificationOpen(), open);
  }
  page('gigvanta.eu');
  assert.equal(verificationOpen(), VERIFICATION_OPEN);
});

test('the test switch can close or open verification on 127.0.0.1, whatever the constant', async () => {
  for (const open of [false, true]) {
    const config = await configWith(open);
    page('127.0.0.1', '0');
    assert.equal(config.verificationOpen(), false);
    page('127.0.0.1', '1');
    assert.equal(config.verificationOpen(), true);
  }
});

test('the test switch is ignored away from 127.0.0.1', async () => {
  for (const open of [false, true]) {
    const config = await configWith(open);
    for (const host of ['gigvanta.eu', 'localhost', 'ng01gamer.github.io']) {
      page(host, open ? '0' : '1');
      assert.equal(config.verificationOpen(), open, host);
    }
  }
});

test("the server's answer decides over the constant; the test switch still wins on 127.0.0.1", async () => {
  for (const open of [false, true]) {
    const config = await configWith(open);
    for (const server of [false, true]) {
      config.setServerVerificationOpen(server);
      page('gigvanta.eu');
      assert.equal(config.verificationOpen(), server);
      page('127.0.0.1', server ? '0' : '1');
      assert.equal(config.verificationOpen(), !server);
    }
    // An answer that isn't true or false (an older server, an error) is forgotten.
    config.setServerVerificationOpen(undefined);
    page('gigvanta.eu');
    assert.equal(config.verificationOpen(), open);
  }
});
