// Notifications in the reader's language. The server writes each notification
// once, in English (supabase/migrations, private.notify); the web reads the kind,
// the English title and body, the person it is from and the job, and writes the
// text again from i18n keys notif.<kind>.<variant>.title|body.
//
// The patterns below are written from the exact English in the latest migration
// that inserts each kind. Whatever doesn't parse comes back as the server wrote
// it: English, but correct.
//
// Nothing here touches document or window at import time (node --test imports it).
import { t, getLang } from './i18n.js';

// "<title>" at the start of a body, up to the given words. Titles may hold quotes,
// so the match runs to the last quote before the words.
const q = (rest) => new RegExp(`^"([\\s\\S]*)"${rest}`);

// 'A Gigvanta moderator <what> "<title or text>".' and then, maybe, ' Reason: <reason>'.
const modBody = (what) => new RegExp(`^A Gigvanta moderator ${what} "([\\s\\S]*?)"\\.(?: Reason: ([\\s\\S]*))?$`);

// kind -> [{title (exact English title or a RegExp), body: RegExp, variant, fields: names of the body groups}]
const RULES = {
  application: [
    { title: 'New application', body: /^([\s\S]*) applied again to "([\s\S]*)"$/, variant: 'again', fields: ['name', 'job'] },
    { title: 'New application', body: /^([\s\S]*) applied to "([\s\S]*)"$/, variant: 'new', fields: ['name', 'job'] },
  ],
  application_withdrawn: [
    { title: 'Application withdrawn', body: /^([\s\S]*) withdrew from "([\s\S]*)"$/, variant: 'withdrawn', fields: ['name', 'job'] },
    // The worker cancelled work under way (20261224200000_review_safety.sql), maybe with a reason.
    { title: 'Work cancelled', body: /^([\s\S]*?) cancelled the work on "([\s\S]*?)"\.(?: Reason: ([\s\S]*))?$/,
      variant: 'cancelled', fields: ['name', 'job', 'reason'], reason: true },
  ],
  application_status: [
    // Without the job's title, to someone the employer may not write to now
    // (20261227000000_safety_highs.sql); before the titled ones, whose "place on <job>" would match.
    { title: 'Application accepted', body: /^A job you applied to: accepted$/, variant: 'acceptedPlain', fields: [] },
    { title: 'Application rejected', body: /^A job you applied to: rejected$/, variant: 'rejectedPlain', fields: [] },
    { title: 'Job started', body: /^A job you applied to: in progress$/, variant: 'startedPlain', fields: [] },
    { title: 'Job completed', body: /^A job you applied to: completed$/, variant: 'completedPlain', fields: [] },
    { title: 'Shortlisted', body: /^A job you applied to: shortlisted$/, variant: 'shortlistedPlain', fields: [] },
    { title: 'Place cancelled', body: /^The employer cancelled your place on a job you applied to\.$/,
      variant: 'cancelledPlain', fields: [] },
    { title: 'Place cancelled', body: /^The employer cancelled the work on a job you applied to\.(?: Reason: ([\s\S]*))?$/,
      variant: 'cancelledWorkPlain', fields: ['reason'], reason: true },
    { title: 'Application accepted', body: q(': accepted$'), variant: 'accepted', fields: ['job'] },
    { title: 'Application rejected', body: q(': rejected$'), variant: 'rejected', fields: ['job'] },
    { title: 'Job started', body: q(': in progress$'), variant: 'started', fields: ['job'] },
    { title: 'Job completed', body: q(': completed$'), variant: 'completed', fields: ['job'] },
    { title: 'Shortlisted', body: q(': shortlisted$'), variant: 'shortlisted', fields: ['job'] },
    { title: 'Place cancelled', body: /^The employer cancelled your place on ([\s\S]*)\.$/, variant: 'cancelled', fields: ['job'] },
    // The employer cancelled work under way (20261224200000_review_safety.sql), maybe with a reason.
    { title: 'Place cancelled', body: /^The employer cancelled the work on "([\s\S]*?)"\.(?: Reason: ([\s\S]*))?$/,
      variant: 'cancelledWork', fields: ['job', 'reason'], reason: true },
    { title: 'Place cancelled', body: q(' is now only open to people aged (\\d+) or over, so your place was cancelled\\.$'),
      variant: 'cancelledAge', fields: ['job', 'age'] },
    { title: 'Application closed', body: q(' is now only open to people aged (\\d+) or over, so your application was closed\\.$'),
      variant: 'closedAge', fields: ['job', 'age'] },
    // The same without the job's title, to someone the employer may not write to now
    // (20261227000000_safety_highs.sql: e.g. under 18, and the employer limited after reports).
    { title: 'Place cancelled', body: /^A job you applied to is now only open to people aged (\d+) or over, so your place was cancelled\.$/,
      variant: 'cancelledAgePlain', fields: ['age'] },
    { title: 'Application closed', body: /^A job you applied to is now only open to people aged (\d+) or over, so your application was closed\.$/,
      variant: 'closedAgePlain', fields: ['age'] },
    // The worker's own birth year was made later (20261220000000_age_rechecks.sql).
    { title: 'Place cancelled', body: q(' has age rules that you no longer meet after the change to your year of birth, so your place was cancelled\\.$'),
      variant: 'cancelledAgeRules', fields: ['job'] },
    { title: 'Application closed', body: q(' has age rules that you no longer meet after the change to your year of birth, so your application was closed\\.$'),
      variant: 'closedAgeRules', fields: ['job'] },
    { title: 'Age rules not met', body: q(' has age rules that you no longer meet after the change to your year of birth\\. '),
      variant: 'ageRulesStarted', fields: ['job'] },
    // The same without the job's title, where its employer is limited toward them (20261227000000_safety_highs.sql).
    { title: 'Place cancelled', body: /^A job you applied to has age rules that you no longer meet after the change to your year of birth, so your place was cancelled\.$/,
      variant: 'cancelledAgeRulesPlain', fields: [] },
    { title: 'Application closed', body: /^A job you applied to has age rules that you no longer meet after the change to your year of birth, so your application was closed\.$/,
      variant: 'closedAgeRulesPlain', fields: [] },
    { title: 'Age rules not met', body: /^A job you applied to has age rules that you no longer meet after the change to your year of birth\. /,
      variant: 'ageRulesStartedPlain', fields: [] },
    // The job's employer is suspended (20261227100100_suspension.sql): no title, no link.
    { title: 'Application accepted', body: /^One of your applications was accepted\.$/, variant: 'plainAccepted', fields: [] },
    { title: 'Application rejected', body: /^One of your applications wasn't accepted\.$/, variant: 'plainRejected', fields: [] },
    { title: 'Place cancelled', body: /^One of your places was cancelled\.$/, variant: 'plainCancelled', fields: [] },
    { title: 'Application closed', body: /^One of your applications was closed\.$/, variant: 'plainClosed', fields: [] },
    { title: 'Shortlisted', body: /^One of your applications was shortlisted\.$/, variant: 'plainShortlisted', fields: [] },
    { title: /^[\s\S]*$/, body: /^One of your applications was updated\.$/, variant: 'plainUpdated', fields: [] },
  ],
  job_age_rules: [
    { title: 'Age rules not met', body: /^Someone working on "([\s\S]*)" no longer meets the job's age rules\./,
      variant: 'started', fields: ['job'] },
  ],
  job: [
    { title: 'Pay changed', body: /^The pay for "([\s\S]*)" is now (.+)\.$/, variant: 'pay', fields: ['job', 'pay'] },
    // Without the title and the amount, to someone the employer may not write to now
    // (20261227000000_safety_highs.sql): the employer chooses the amount, a phone number say.
    { title: 'Pay changed', body: /^The pay for a job you applied to has changed\.$/, variant: 'payPlain', fields: [] },
  ],
  job_closed: [
    // The employer is suspended (20261227100100_suspension.sql): no title, and not "the employer can still accept yours".
    { title: 'Job closed', body: /^A job you applied to is no longer taking applications\. You can withdraw your application from My applications\.$/,
      variant: 'plainClosed', fields: [] },
    { title: 'Job closed', body: q(' is no longer taking applications\\. Its last day has passed\\.$'), variant: 'ended', fields: ['job'] },
    { title: 'Job closed', body: q(' is no longer taking applications\\.'), variant: 'closed', fields: ['job'] },
    { title: 'Job closed', body: /^A job you applied to is no longer taking applications\. Its last day has passed\.$/,
      variant: 'endedPlain', fields: [] },
    { title: 'Job closed', body: /^A job you applied to is no longer taking applications\./, variant: 'closedPlain', fields: [] },
  ],
  job_ended: [
    { title: 'Job ended', body: q(' has passed its last day and was closed\\.$'), variant: 'ended', fields: ['job'] },
  ],
  job_removed: [
    { title: 'Job removed', body: /^A job you applied to was removed, so your application was closed\.$/, variant: 'plainRemoved', fields: [] },
    { title: 'Job removed', body: q(' was removed by the employer'), variant: 'removed', fields: ['job'] },
    // An admin deleted it (20261222000000_admins.sql).
    { title: 'Job removed by a moderator', body: q(' was removed by a Gigvanta moderator'), variant: 'moderator', fields: ['job'] },
    { title: 'Job removed', body: /^A job you applied to was removed by the employer/, variant: 'removedPlain', fields: [] },
    { title: 'Job removed by a moderator', body: /^A job you applied to was removed by a Gigvanta moderator/,
      variant: 'moderatorPlain', fields: [] },
  ],
  job_hidden: [
    { title: 'Job hidden after reports', body: q(' was reported'), variant: 'employer', fields: ['job'] },
    { title: 'Job on hold', body: q(' was reported'), variant: 'worker', fields: ['job'] },
    // Without the job's title, to someone the employer may not write to now (20261227000000_safety_highs.sql).
    { title: 'Job on hold', body: /^A job you applied to was reported and is hidden\./, variant: 'workerPlain', fields: [] },
    // Its employer's account was suspended (20261227100100_suspension.sql): nothing about why,
    // and never the job's title (the employer may not be someone who may contact the reader).
    { title: 'Job on hold', body: /^A job you applied to is on hold for now\. /, variant: 'onHold', fields: [] },
  ],
  // The account's own suspension (20261227100100_suspension.sql), in the app only.
  account_suspended: [
    { title: 'Account suspended',
      body: new RegExp('^A Gigvanta admin suspended your account (?:until a Gigvanta admin lifts it|until (.+?) \\(Prague time\\))\\. '
        + "You can't post, message, apply or change your profile, and what you posted is hidden\\. "
        + "You're signed out until then\\. To get your data or delete your account, use the contact below\\. "
        + "(?:To ask about it, write to (.+?)\\.|To ask about it, use the contact details on Gigvanta's website\\.)"
        + '(?: Reason: ([\\s\\S]*))?$'),
      variant: 'suspended', fields: ['until', 'contact', 'reason'], reason: true },
    { title: 'Suspension lifted', body: /^A Gigvanta admin lifted the suspension of your account\. /, variant: 'lifted', fields: [] },
    { title: 'Suspension lifted', body: /^The suspension of your Gigvanta account has ended\. /, variant: 'ended', fields: [] },
  ],
  message: [
    { title: /^New message from ([\s\S]*)$/, body: /^([\s\S]*)$/, variant: 'new', titleFields: ['name'], fields: ['text'] },
  ],
  comment: [
    { title: 'New comment on your post', body: /^([\s\S]*?): ([\s\S]*)$/, variant: 'new', fields: ['name', 'text'] },
  ],
  review: [
    // Without the reviewer's name and the job, where the reviewer may not write to them now (20261227000000_safety_highs.sql).
    { title: 'New review', body: /^You were rated ([1-5])\/5 for a job\.$/, variant: 'plain', fields: ['rating'] },
    { title: 'New review', body: /^([\s\S]*) rated you ([1-5])\/5 for "([\s\S]*)"$/, variant: 'new', fields: ['name', 'rating', 'job'] },
    // With the name but without the job's title, while the job isn't approved (20261229000600_review_followups.sql).
    { title: 'New review', body: /^([\s\S]*) rated you ([1-5])\/5 for a job\.$/, variant: 'newPlain', fields: ['name', 'rating'] },
  ],
  account_restricted: [
    { title: 'Messaging limited', body: /^Several people reported your account/, variant: 'limited', fields: [] },
    { title: 'Messaging limited', body: /^A Gigvanta moderator limited your account, so you can't message anyone under 18 for now\.(?: Reason: ([\s\S]*))?$/,
      variant: 'moderator', fields: ['reason'], reason: true },
    // The profile text a moderator's or admin's limit holds (20261228000600_abuse_followups.sql).
    { title: 'Profile text hidden', body: /^While your account is limited, your profile text/, variant: 'profileHeld', fields: [] },
  ],
  // What an admin did to the person's own job, post, comment or review (20261222000000_admins.sql);
  // the reason, when one was given, follows "Reason: " as the admin wrote it.
  moderation: [
    { title: 'Job edited by a moderator', body: modBody('edited your job'), variant: 'jobEdited', fields: ['job', 'reason'], reason: true },
    { title: 'Job removed by a moderator', body: modBody('removed your job'), variant: 'jobRemoved', fields: ['job', 'reason'], reason: true },
    { title: 'Post removed by a moderator', body: modBody('removed your post'), variant: 'postRemoved', fields: ['text', 'reason'], reason: true },
    { title: 'Comment removed by a moderator', body: modBody('removed your comment'), variant: 'commentRemoved', fields: ['text', 'reason'], reason: true },
    // 20261224200000_review_safety.sql: the start of the review, or its stars ("2/5").
    { title: 'Review removed by a moderator', body: modBody('removed your review'), variant: 'reviewRemoved', fields: ['text', 'reason'], reason: true },
  ],
  verification: [
    { title: 'Verification approved', body: /^Your account now shows the "Verified (company|person)" badge\.$/,
      variant: 'approved', fields: ['badge'] },
    { title: 'Verification not approved', body: /^([\s\S]*)$/, variant: 'notApproved', fields: ['reason'] },
    { title: 'Verification request expired', body: /^Nobody reviewed your (documents|request) within 30 days/, variant: 'expired', fields: [] },
  ],
  // A moderator's decision on a new employer's first listing (20261229000100_listing_review.sql):
  // never the job's title; a decline's body is the moderator's reason.
  listing_review: [
    { title: 'Listing approved', body: /^A Gigvanta moderator approved your job\./, variant: 'approved', fields: [] },
    // Taken out of review because the employer may be under 18 (fixed words, no moderator's).
    { title: 'Listing not approved', body: /^Employers on Gigvanta must be 18 or over, so this listing was taken out of review\.$/,
      variant: 'adultOnly', fields: [] },
    // An approved open listing taken down because the employer's year of birth says they may be under 18.
    { title: 'Listing taken off Gigvanta', body: /^Employers on Gigvanta must be 18 or over, so this listing was taken off Gigvanta\.$/,
      variant: 'adultTakenDown', fields: [] },
    { title: 'Listing not approved', body: /^([\s\S]+)$/, variant: 'declined', fields: ['reason'] },
  ],
  // A new job from an app that doesn't know the listing rules, kept as a draft
  // (20261229000400_listing_support_checks.sql). The body's English sentence says what to fix;
  // the website's form says it again in the reader's language.
  listing_quality: [
    { title: 'Job saved as a draft', body: /^Your new job was saved as a draft/, variant: 'draft', fields: [] },
  ],
  // A reply from Gigvanta support (20261229000200_support.sql): the reply is the body. To a
  // suspended account the title says how the email carries it; on the website it reads the same.
  support: [
    { title: 'Reply from Gigvanta support', body: /^([\s\S]+)$/, variant: 'reply', fields: ['text'] },
    { title: 'Reply from Gigvanta support by email', body: /^([\s\S]+)$/, variant: 'reply', fields: ['text'] },
    { title: 'Reply from Gigvanta support, an admin writes', body: /^([\s\S]+)$/, variant: 'reply', fields: ['text'] },
  ],
  // A birth year made the profile private (20261224100000_minor_privacy.sql).
  profile_private: [
    { title: 'Your profile is now private', body: /^Because your year of birth says you may be under 18, your profile is now private/,
      variant: 'switched', fields: [] },
  ],
  report_reviewed: [
    { title: 'Your report was reviewed', body: /moderator agreed and took action\.$/, variant: 'upheld', fields: [] },
    { title: 'Your report was reviewed', body: /found no rule broken\.$/, variant: 'dismissed', fields: [] },
  ],
};

// A moderator's notices by their title, for a row whose body doesn't parse (and
// for the emails' links, which know only the title).
const MODERATION_BY_TITLE = Object.fromEntries(RULES.moderation.map((r) => [r.title, r.variant]));

// Kinds sent to the employer about their own job open it in My jobs. Emails
// about notifications link the same way (supabase/tests/fixtures/email_links.json).
export function hrefFor(n, variant) {
  const id = n.link_id;
  switch (n.kind) {
    case 'application':
    case 'application_withdrawn':
    case 'job_ended':
    case 'job_age_rules':
      return id ? `#/my-jobs/${id}` : null;
    case 'job_hidden':
      if (!id) return null;
      return variant === 'employer' || n.title === 'Job hidden after reports' ? `#/my-jobs/${id}` : `#/job/${id}`;
    case 'application_status':
    case 'job':
    case 'job_closed':
      return id ? `#/job/${id}` : null;
    case 'job_removed': return '#/applications';
    case 'moderation':
      // A removed post, or a comment whose post the email left out (gone, hidden, blocked): the Community.
      switch (variant || MODERATION_BY_TITLE[n.title]) {
        case 'jobEdited': return id ? `#/my-jobs/${id}` : '#/my-jobs';
        case 'jobRemoved': return '#/my-jobs';
        case 'postRemoved': return '#/community';
        case 'commentRemoved': return id ? `#/community/${id}` : '#/community';
        default: return null;
      }
    case 'message': return id ? `#/messages/${id}` : '#/messages';
    case 'comment': return id ? `#/community/${id}` : '#/community';
    case 'review': return '#/me';
    case 'verification': return '#/verification';
    case 'listing_review':
    case 'listing_quality': return id ? `#/my-jobs/${id}` : '#/my-jobs';
    case 'profile_private': return '#/settings';
    case 'support': return '#/support';
    default: return null;
  }
}

function match(rule, n) {
  const title = String(n.title || '');
  const body = String(n.body || '');
  const out = {};
  if (rule.title instanceof RegExp) {
    const m = rule.title.exec(title);
    if (!m) return null;
    (rule.titleFields || []).forEach((f, i) => { out[f] = m[i + 1]; });
  } else if (title !== rule.title) {
    return null;
  }
  const m = rule.body.exec(body);
  if (!m) return null;
  rule.fields.forEach((f, i) => { out[f] = m[i + 1]; });
  return out;
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** "31 Dec 2026, 18:00" (the server's English) -> "31. 12. 2026 18:00" in Czech; English stays as written. */
export function pragueDateText(text, lang = getLang()) {
  const m = /^(\d{1,2}) (\w{3}) (\d{4}), (\d{2}:\d{2})$/.exec(String(text || ''));
  if (lang !== 'cs' || !m || !MONTHS.includes(m[2])) return String(text || '');
  return `${Number(m[1])}. ${MONTHS.indexOf(m[2]) + 1}. ${m[3]} ${m[4]}`;
}

/**
 * notificationText(n, facts) -> {title, body, href}
 * n: the server row. facts: {actorName?, jobTitle?}, the current name of the
 * person it is from and the current job title. The job title in the body is
 * used when the job is gone or can't be read; a deleted person (actor_id null)
 * reads "Former member".
 */
export function notificationText(n, facts = {}) {
  const rules = RULES[n && n.kind];
  const raw = { title: String((n && n.title) || ''), body: String((n && n.body) || '') };
  if (!rules) return { ...raw, href: null };
  let rule = null;
  let parsed = null;
  for (const r of rules) {
    parsed = match(r, n);
    if (parsed) { rule = r; break; }
  }
  if (!rule) return { ...raw, href: hrefFor(n, null) };

  const f = facts || {};
  const params = {};
  if ('name' in parsed) {
    params.name = f.actorName || (n.actor_id ? parsed.name : t('notif.formerMember'));
  }
  if ('job' in parsed) {
    // job_removed: the job is gone, only the body knows its title.
    params.job = n.kind !== 'job_removed' && f.jobTitle ? f.jobTitle : parsed.job;
  }
  if ('age' in parsed) params.age = parsed.age;
  if ('pay' in parsed) params.pay = parsed.pay;
  if ('rating' in parsed) params.rating = parsed.rating;
  if ('text' in parsed) params.text = parsed.text;
  // The badge's name in the reader's language; the moderator's reason as written.
  if ('badge' in parsed) params.badge = t(parsed.badge === 'company' ? 'verify.badge.companyNoName' : 'verify.badge.person');
  if ('reason' in parsed) params.reason = parsed.reason;
  // A suspension: until when (Prague's clock, as the server wrote it) and whom to write to.
  if ('until' in parsed) {
    params.until = parsed.until ? t('notif.account_suspended.untilDate', { date: pragueDateText(parsed.until) })
      : t('notif.account_suspended.untilLifted');
  }
  if ('contact' in parsed) {
    params.contact = parsed.contact ? t('notif.account_suspended.contactWrite', { contact: parsed.contact })
      : t('notif.account_suspended.contactSite');
  }

  const base = `notif.${n.kind}.${rule.variant}`;
  let text = t(`${base}.body`, params);
  // An optional reason (an admin's) follows the sentence, as written.
  if (rule.reason && parsed.reason) text = `${text} ${t('notif.moderation.reason', { reason: parsed.reason })}`;
  return { title: t(`${base}.title`, params), body: text, href: hrefFor(n, rule.variant) };
}
