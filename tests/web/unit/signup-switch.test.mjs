// The website's sign-up switch: SIGNUP_OPEN, overridden on the test server only.
import test from 'node:test';
import assert from 'node:assert/strict';
import { SIGNUP_OPEN, signupOpen } from '../../../website/js/config.js';

function page(hostname, tag) {
  globalThis.location = { hostname };
  globalThis.document = {
    querySelector: (sel) => (tag !== undefined && sel === 'meta[name="gigvanta:signup-open"]'
      ? { getAttribute: () => tag } : null),
  };
}

test('sign-up is open on the website', () => {
  assert.equal(SIGNUP_OPEN, true);
  page('gigvanta.eu');
  assert.equal(signupOpen(), true);
});

test('the test switch is ignored away from 127.0.0.1', () => {
  page('gigvanta.eu', '0');
  assert.equal(signupOpen(), true);
});

test('the test switch can close or open sign-up on 127.0.0.1', () => {
  page('127.0.0.1', '0');
  assert.equal(signupOpen(), false);
  page('127.0.0.1', '1');
  assert.equal(signupOpen(), true);
  page('127.0.0.1');
  assert.equal(signupOpen(), SIGNUP_OPEN);
});
