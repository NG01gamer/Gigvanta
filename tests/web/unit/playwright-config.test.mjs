// The browser tests can run side by side: each run may pick its own port and
// results folder, so one run's server or traces never get in another's way.
import { test } from 'node:test';
import assert from 'node:assert/strict';

test('the port and results folder come from the environment, with the usual defaults', async () => {
  delete process.env.WEB_TEST_PORT;
  delete process.env.WEB_TEST_OUTPUT;
  const plain = (await import('../playwright.config.mjs?plain')).default;
  assert.equal(plain.use.baseURL, 'http://127.0.0.1:8765/');
  assert.match(plain.webServer.command, /--port 8765 /);
  assert.equal(plain.outputDir, undefined, 'Playwright\'s own test-results/');
  // Sign-up and verification requests are switched on for the tests; their own specs switch them off.
  assert.match(plain.webServer.command, / --signup-open\b/);
  assert.match(plain.webServer.command, / --verification-open\b/);

  process.env.WEB_TEST_PORT = '8799';
  process.env.WEB_TEST_OUTPUT = '/tmp/web-run-2';
  const own = (await import('../playwright.config.mjs?own')).default;
  assert.equal(own.use.baseURL, 'http://127.0.0.1:8799/');
  assert.equal(own.webServer.url, 'http://127.0.0.1:8799/');
  assert.match(own.webServer.command, /--port 8799 /);
  assert.equal(own.outputDir, '/tmp/web-run-2');
});
