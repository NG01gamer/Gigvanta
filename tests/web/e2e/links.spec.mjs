// Old share links from the desktop app and the old page: #job-<uuid> and #profile-<uuid>.
import { test, expect, signUpApi, newJobApi } from './fixtures.mjs';

test('old share links open the job and profile pages', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const job = await newJobApi(employer, { title: `Hlídání psa ${tag}` });

  await page.goto('/');
  await expect(page.getByRole('heading', { level: 1 })).toBeVisible();
  const home = page.url();

  await page.goto(`/#job-${job.id.toUpperCase()}`);
  await expect(page).toHaveURL(new RegExp(`#/job/${job.id}$`));
  await expect(page.getByRole('heading', { level: 1, name: `Hlídání psa ${tag}` })).toBeVisible();

  const employerLink = page.getByRole('link', { name: `Rodina ${tag}` }).first();
  await expect(employerLink).toHaveAttribute('href', `#/profile/${employer.id}`);

  await page.goBack();
  await expect(page).toHaveURL(home);
  await expect(page.getByRole('heading', { level: 1, name: `Hlídání psa ${tag}` })).toHaveCount(0);

  await page.goto(`/#profile-${employer.id}`);
  await expect(page).toHaveURL(new RegExp(`#/profile/${employer.id}$`));
  await expect(page.getByRole('heading', { level: 1, name: `Rodina ${tag}` })).toBeVisible();

  await page.goto(`/#job-${crypto.randomUUID()}`);
  await expect(page).toHaveURL(/#\/job\/[0-9a-f-]{36}$/);
  await expect(page.getByRole('heading', { level: 1, name: "This job isn't available" })).toBeVisible();
});

test('the employer name on the job page opens their profile', async ({ page, tag }) => {
  const employer = await signUpApi({ role: 'employer', age: null, name: `Rodina ${tag}` });
  const job = await newJobApi(employer, { title: `Úklid ${tag}` });
  await page.goto(`/#job-${job.id}`);
  await expect(page.getByRole('heading', { level: 1, name: `Úklid ${tag}` })).toBeVisible();
  await page.getByRole('main').getByRole('link', { name: `Rodina ${tag}` }).first().click();
  await expect(page).toHaveURL(new RegExp(`#/profile/${employer.id}$`));
  await expect(page.getByRole('heading', { level: 1, name: `Rodina ${tag}` })).toBeVisible();
});
