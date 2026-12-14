// The company verification copy says what a moderator checks (20261229000400_listing_support_checks.sql §6):
// the IČO in ARES, then the link to the company, by a code to an email on its own domain (no data box:
// Gigvanta has none to receive a message, 20261229000600_review_followups.sql); and the form warns about
// a free mailbox (20261229000500_review_hold_fixes.sql).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { freeMailDomain, FREE_MAIL_DOMAINS } from '../../../website/js/core/validate.js';
import { loadStrings } from './helpers.mjs';

const en = loadStrings('en');
const cs = loadStrings('cs');
const text = (v) => (Array.isArray(v) ? v.join(' ') : String(v));

test('the company texts name the business email code and never a data box', () => {
  for (const key of ['verify.kind.companyBody', 'employers.verify.body']) {
    assert.match(text(en[key]), /ARES/, key);
    assert.match(text(en[key]), /own domain/, key);

    assert.match(text(cs[key]), /ARES/, key);
    assert.match(text(cs[key]), /vlastní doméně/, key);
  }
  for (const [lang, strings] of [['en', en], ['cs', cs]]) {
    for (const [key, value] of Object.entries(strings)) {
      assert.doesNotMatch(text(value), /data box|datov/i, `${lang} ${key}`);
    }
  }
  assert.doesNotMatch(en['verify.field.businessEmail'], /optional/i);
  assert.doesNotMatch(cs['verify.field.businessEmail'], /nepovinn/i);
  for (const key of ['verify.field.businessEmailHint', 'verify.field.businessEmailFree', 'refusal.job_under_review',
                     'post_job.err.payFixedMinHours']) {
    assert.ok(en[key] && cs[key], key);
  }
});

test('a free mailbox is recognised, a company domain is not', () => {
  assert.ok(FREE_MAIL_DOMAINS.includes('seznam.cz'));
  for (const a of ['jana@gmail.com', ' Petr@Seznam.CZ ', 'x@email.cz', 'y@proton.me']) assert.equal(freeMailDomain(a), true, a);
  for (const a of ['jana@firmatest.cz', 'jana@gmail.com.firma.cz', '', 'gmail.com', 'a@b@gmail.com']) {
    assert.equal(freeMailDomain(a), false, a);
  }
});

test('the review notice promises no time and the employers page reads well in Czech', () => {
  assert.doesNotMatch(en['post_job.publishedForReview'], /within|day/i);
  assert.doesNotMatch(cs['post_job.publishedForReview'], /do jednoho dne|obvykle/i);
  const safety = text(cs['employers.safety.body']);
  assert.doesNotMatch(safety, /18 let, jen tehdy/);
  assert.match(safety, /18 let jen tehdy, když/);
});
