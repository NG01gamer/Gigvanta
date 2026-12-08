// Browser tests for website/. Run from tests/web: npx playwright test
// Needs the local stack: supabase/dev/stack.sh up; eval "$(supabase/dev/stack.sh env)"
// To run two at once, give each its own WEB_TEST_PORT and WEB_TEST_OUTPUT folder.
import { defineConfig, devices } from '@playwright/test';

const CI = !!process.env.CI;
const PORT = Number(process.env.WEB_TEST_PORT) || 8765;
const BASE = `http://127.0.0.1:${PORT}/`;

export default defineConfig({
  testDir: './e2e',
  testMatch: '**/*.spec.mjs',
  ...(process.env.WEB_TEST_OUTPUT ? { outputDir: process.env.WEB_TEST_OUTPUT } : {}),
  // The stack is shared and never reset between runs; tests use unique tags.
  fullyParallel: false,
  workers: CI ? 1 : 2,
  retries: CI ? 1 : 0,
  forbidOnly: CI,
  reporter: CI ? [['list'], ['html', { open: 'never' }]] : 'list',
  use: {
    baseURL: BASE,
    trace: 'retain-on-failure',
  },
  projects: [
    {
      name: 'phone',
      use: { viewport: { width: 360, height: 740 }, hasTouch: true, isMobile: false,
             locale: 'en-US', browserName: 'chromium' },
    },
    {
      name: 'desktop',
      grep: /@desktop/,
      use: { ...devices['Desktop Chrome'], viewport: { width: 1280, height: 800 }, locale: 'en-US' },
    },
  ],
  webServer: {
    command: `python3 serve.py --port ${PORT} --signup-open --verification-open`,
    url: BASE,
    reuseExistingServer: !CI,
    stdout: 'ignore',
    stderr: 'pipe',
  },
});
