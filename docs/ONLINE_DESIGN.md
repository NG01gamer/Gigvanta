# Gigvanta online: design contract

Gigvanta works in two modes:

* **Offline / demo** (today): one local SQLite file, four demo accounts, 30 demo jobs.
* **Online**: accounts and data live in a Supabase project, so everyone sees the
  same jobs, profiles, posts and messages. The app keeps a local SQLite copy per
  online account (`online-<user uuid>.db`), so the UI stays fast and works
  offline; a sync engine reconciles it with the server.

The server is the source of truth for what a person may see or do. Row-level
security (RLS) enforces privacy, age limits, blocking and moderation; the app
applies the same rules locally only for responsiveness.

## 1. Remote schema (Postgres, schema `public`)

All ids are `uuid default gen_random_uuid()` unless noted. Every table has
`created_at timestamptz default now()` and `updated_at timestamptz default now()`,
kept current by a `before update` trigger; clients pull incrementally with
`updated_at > cursor`. Rows are never hard-deleted by clients: toggles and
removals set `deleted = true` so the change reaches other devices.

| table | key columns | notes |
|---|---|---|
| `profiles` | `id uuid pk → auth.users(id) on delete cascade`, `display_name`, `role` (`worker`/`employer`), `avatar_color`, `bio`, `skills` (comma-separated), `location`, `private_profile bool` | **public** to signed-in users; `anon` (the website) only sees profiles with `private_profile = false`. `display_name` is maintained by trigger: full name, or "First L." when `private_profile`. |
| `private_details` | `user_id uuid pk → profiles`, `full_name`, `birth_year int`, `phone` | **owner only**. |
| `jobs` | `employer_id → profiles default auth.uid()`, `title`, `description`, `category`, `location`, `payment_type` (`hourly`/`fixed`), `payment numeric > 0`, `duration`, `remote bool`, `skills`, `status` (`open`/`closed`/`draft`), `min_age int 15..21`, `hidden bool default false` | `hidden` is set by trigger when 3 distinct users report the job. |
| `applications` | `job_id → jobs`, `worker_id → profiles default auth.uid()`, `cover_message`, `status` (`pending`/`accepted`/`rejected`/`in_progress`/`completed`/`withdrawn`/`cancelled`), `cancel_reason`, `cancelled_by` (`worker`/`employer`, set by the server) | `unique(job_id, worker_id)`; work under way can be cancelled by either side (final: no payment, no reviews) |
| `conversations` | `user_a`, `user_b` (`user_a < user_b`), `job_id null` (a job of one of the two), `last_message_at`, `former_job_id` (the server's: the job it was about, since deleted) | unique per pair + job among those without `former_job_id`; deleting a job never deletes a chat or a message |
| `messages` | `conversation_id`, `sender_id default auth.uid()`, `body 1..2000`, `read bool` | inserting bumps `conversations.last_message_at` |
| `reviews` | `job_id`, `reviewer_id default auth.uid()`, `target_id`, `rating 1..5`, `comment`, `hidden bool`, `deleted bool` (both the server's) | `unique(job_id, reviewer_id, target_id)`; only between the two sides of a completed application, the employer once the worker confirmed the job happened; `hidden` after 3 reporters or a moderator's decision, `deleted` by an admin: such a review is in no list, average or count |
| `saved_jobs` | pk `(user_id default auth.uid(), job_id)`, `deleted` | owner only |
| `blocked_users` | pk `(blocker_id default auth.uid(), blocked_id)`, `deleted` | owner only; effects apply both ways |
| `reports` | `reporter_id default auth.uid()`, `target_kind` (`job`/`user`/`message`/`post`/`comment`/`review`), `target_id uuid`, `reason` | `unique(reporter_id, target_kind, target_id)`; owner can read own |
| `notifications` | `user_id`, `kind`, `title`, `body`, `link_id uuid null`, `actor_id uuid null` (who an "applied", "withdrew", "rated you", message or comment is from), `read bool` | created only by `security definer` triggers. The name in the text follows `actor_id`: when that person's `display_name` changes (new name, Private profile on/off) the name, and only the name, is rewritten (`private.rename_in_notifications`). Rows written before `actor_id` existed get it filled in where it can be told (`private.notification_actor_guess`). |
| `transactions` | `application_id unique`, `amount`, `completed_at` | created by trigger when an application becomes `completed`; visible to both sides |
| `posts` | `author_id default auth.uid()`, `body 1..1000`, `deleted`, `hidden bool default false` | community feed. `hidden` is set by trigger when 3 distinct users (not the author) report the post. |
| `post_likes` | pk `(post_id, user_id default auth.uid())`, `deleted` | |
| `post_comments` | `post_id`, `author_id default auth.uid()`, `body 1..500`, `deleted`, `hidden bool default false` | `hidden` works like on posts (target kind `comment`). |

Helper functions (`security definer`, `stable`):

* `viewer_max_age()`: for a worker with a birth year, `private.prague_year() - birth_year - 1` (the calendar year in Prague, as the app counts it, not the database's UTC year); otherwise 999.
* `is_blocked(a uuid, b uuid)`: a block exists in either direction (ignoring `deleted`).

### RLS summary

| table | select | insert | update |
|---|---|---|---|
| profiles | `authenticated`: everyone. `anon`: public profiles only (`not private_profile`) | own row (on sign-up) | own row |
| private_details | owner | owner | owner |
| jobs | `anon`: open, not hidden, employer's profile public. `authenticated`: own jobs always; others if open, not hidden, not blocked either way, `min_age <= viewer_max_age()` | role = employer, `employer_id = auth.uid()` | owner |
| applications | the worker or the job's employer | worker role, job open + not hidden, age ok, not blocked, `worker_id = auth.uid()` | employer: status → accepted/rejected/in_progress/completed (not accepted/started while the job is hidden or across a block; not started or completed before the job's first day); worker: → withdrawn; either side: in_progress → cancelled |
| conversations | participants | a participant, not blocked; an adult with someone under 18 only for a reason (see *Young users*) | participants |
| messages | participants | participant + not blocked, `sender_id = auth.uid()`; not from an account limited after reports to someone under 18 | participants (mark read) |
| reviews | `authenticated`: every review not hidden or removed, and the reviewer's own. `anon`: those, only when reviewer and target profiles are both public | reviewer took part in a completed application for that job with the target (an employer: once the worker confirmed it) | none |
| saved_jobs, blocked_users | owner | owner | owner |
| reports | own | `reporter_id = auth.uid()` | none |
| notifications | owner | (triggers only) | owner (mark read) |
| transactions | worker or employer of the application | (trigger only) | none |
| posts, post_comments | `anon`: not deleted, not hidden, author's profile public (comments: post visible too). `authenticated`: own rows always (incl. deleted/hidden, so the flags sync); others if not hidden and not blocked either way (deleted rows still sync) | own; commenting/liking needs a visible, non-hidden post | own (edit/delete; `hidden` is moderation-only) |
| post_likes | everyone | own | own |

`anon` (the website) can read: public `profiles`, open non-hidden `jobs`,
non-deleted non-hidden `posts`/`post_comments`, `post_likes`, `reviews`.

**Private profiles and the website.** Gigvanta is used by teenagers, so a
profile with `private_profile = true` is not on the public website at all.
The rule is simple: `anon` sees nothing that identifies a private person, so
their profile, their posts and comments, their job ads (private employers)
and reviews they wrote or received are all left out for `anon`. Signed-in
users still see everything as before, with the masked "First L." name. Only
anonymous aggregate numbers stay: likes by private users still count in
`like_count`, and `post_likes` rows carry just a user id that `anon` cannot
resolve to a profile.

**Moderation.** 3 distinct reporters (not counting the author or employer)
hide a job, post or comment (`private.reports_auto_hide`). Hidden content is
gone for `anon` and for every other signed-in user; its author still reads the
row with `hidden = true`, and the app hides it locally too (as in offline
mode, where the local report count does the same). A hidden job takes no new
applications and no hires (accepting, starting); work agreed before it was
hidden (an accepted or started worker) can still be marked completed, so the
worker is paid. Its employer and its pending or accepted applicants are
notified (`job_hidden`) whenever a job is hidden, by reports or by a
moderator. While it is hidden the employer can't change its title or
description or delete it (`hint: job_hidden_locked`; closing it is fine), and
can't publish the same title or description again (letters and digits
compared, any case; empty text never matches). What the job said when it was
hidden is kept in `private.hidden_jobs`, which survives the job's row, and
reposts are checked against it until a moderator restores the job. Every
report keeps the reported job, post, comment or bio as it was when the
report was filed (`private.report_snapshots`). The moderator sees the text
as it is now and, below it, every different text an open report kept, each
with when it was first reported (`moderation_queue.content`, and
`reported_versions`), so neither an edit after the reports nor an early
report of a harmless version hides what was reported later. Reports on
one's own job, post, comment, profile or message (by account or by email,
decided when the report is filed: `reports.own`) are accepted but count for
nothing: they are closed (`dismissed`) at once, no text is kept for them,
they aren't in the queue, they don't count towards hiding or limiting, and
a row only its owner reported isn't kept when the account is deleted
(`20261213000000_report_versions_and_age_corrections.sql`,
`20261213000100_own_reports_closed_and_job_chat_checks.sql`). A report is
dated by the server, and once an id has been reported nobody but the
person whose text the reports kept can make a new job, post or comment
with it (`20261213000200_own_report_backfill_and_reused_ids.sql`). No
row ever moves to another id or key, so what was reported stays where the
reports point (`20261213000300_rows_keep_their_ids.sql`). When these rules
were deployed they were also applied once to the reports and blocks already
there (`20261213000400_safety_rules_catch_up.sql`). Reports about a person (`user`) or a message
count together: 3 distinct reporters stop that account from messaging anyone
under 18, in new or existing conversations, whatever the account's own age
(an account that counts as under 18 is limited too), and the account is
notified (`account_restricted`). Deleting a job keeps every chat about it
with all its messages, so a reported message is never lost that way and
keeps counting: a job's chat becomes the pair's general chat when they have
none, otherwise it stays as a chat about a deleted job (`former_job_id`;
`20261227000000_safety_highs.sql`). A message is hidden from the person who reported it
straight away (in the app; the server keeps it as evidence). Moderators
(accounts in `public.moderators`) review the reports signed in, through
functions that check they are moderators (`mod_report_queue()`,
`mod_resolve_report()`), never about their own content or account, and each
decision is logged (`moderation_log`; supabase/README.md). The operator's
service-key tools stay (`moderation_queue`, `moderation_restrictions`,
`moderation_resolve()`). Reporters are told the outcome (`report_reviewed`). Reports a moderator
dismissed no longer count; restoring after an earlier uphold (an appeal)
dismisses the upheld ones too, so one new report doesn't act again at once.

**Suspension** (`20261227100100_suspension.sql`). The strongest lever, for
fraud, harassment or exploitation: an admin (`private.admin_caller()`; the
owner can extend it to moderators, never against a moderator) suspends an
account with a reason and an optional end date
(`admin_suspend_account`). The account is signed out everywhere
(`auth.users.banned_until`, its sessions and refresh tokens go; a password
sign-in answers `user_banned`), its open jobs, visible posts and visible
comments are hidden and recorded (`private.suspension_items`; applicants of
a hidden job are told it is on hold, not why), the decision is logged and
the account gets a notice with the reason and the contact address. While
suspended, it can put nothing new in front of other people: every message,
chat, application, job, post, comment, like, review, verification request
and every change of shown profile text is refused (403 `suspended`, trigger
`a0_suspension_guard`), whether written directly or through an RPC. The
guard takes a shared lock on the account that the suspension takes
exclusively, so a job or post saved while the suspension is being made is
hidden with the rest, and one sent meanwhile waits and is refused. The
database still allows reading, reporting, blocking, the data download and
account deletion, but the ban signs the account out, so once its last
access token expires (an hour at most) a copy of the data or deleting the
account goes through the contact address; the notice says so. Notices that
reach applicants because of a suspended employer (a closed job, a rejected
application, a cancelled place, a removed job, a shortlist, the nightly
close) carry no job title, no words of the employer and no link (trigger
`a0_suspension_plain_notice`), so its title reaches nobody, in the app or
by email. Nothing is deleted. Lifting (`admin_lift_suspension`), or the end
date through the pg_cron job `gigvanta-suspensions`, shows again exactly what
the suspension hid, except what reports hid meanwhile; content moderators
had hidden before stays hidden. While the suspension lasts, a moderator's
"restore" of a report about something it hid resolves the report but leaves
the item hidden (trigger `a1_suspension_keeps_hidden`); lifting shows it. An
admin can't be suspended; a suspended moderator has no moderator rights
until the suspension ends (`private.is_moderator` says no, the moderators
row stays). Admins work it from the website's Moderation → Users (status,
history, suspend with a reason and an optional end date, at most 10 years
away, when the suspension ends as that day starts, Prague time; lift), also from a report
about the
account; the suspended person reads "Your account is suspended" with the
contact address at sign-in (website and desktop app) and on any refused
write on the website (the desktop app's refusal points to the contact
details on Gigvanta's website). An account deleted while suspended and
signed up again with the same email is suspended again at once, and while
a suspension is open nothing of the account comes back into view, not even
what reports had hidden before and a moderator restores (the lift shows
it), also a restore or reopen that is still being saved when the suspension
starts (they take turns on a per-account lock; the end-date job takes the
same lock first and skips an account an admin is changing). Only an admin lifts a moderator's suspension or one an admin imposed.

**Where to get help.** Every report and block dialog (website and desktop)
and the website's "Under 18?" box and guide say where to get help at once: 112,
Linka bezpečí (116 111) and the labour inspectorate (SÚIP) for danger at
work. Moderators read reports later; they can't send help.

**Live checks.** Every 30 minutes a GitHub workflow reads
`private.health_report()` from production as the role `gigvanta_health`,
which is granted nothing else and may log in only while nothing else is in
its reach through PUBLIC (on Supabase's image pgsodium's security definer
functions and pg_net's queue are, so until that changes the owner reads the
report in the SQL editor): counts of possible minors readable signed out,
employers without a confirmed adult birth year who have an open job, visible
reviews reported by 3 or more people, open youth jobs outside the youth
hours, and what the role could reach if it could log in. Any count above 0
fails the run and emails the owner
(`20261227100000_health_report.sql`; supabase/README.md, *Production health
check*).

**Young users.** "Under 18" is counted as everywhere else on the server,
from the birth year only and conservatively (`year - birth_year - 1 < 18`);
an account with no birth year (an employer may leave it out) counts as an
adult. A client may correct its birth year to a later one, so for **writing
to** someone under 18 an account counts as under 18 only if it is a worker
and every birth year it has given says so (the oldest is kept in
`private.birth_year_floor`; an operator's correction replaces it). Employers
always count as adults there. Rules (`20261211000000_youth_safety.sql` and
`20261211001000_youth_safety_fixes.sql`, mirrored offline by
`SafetyService::contactRefusal`):

* An adult can't **start** a conversation with someone under 18 unless that
  person has an application (not withdrawn) to one of the adult's jobs, or
  has already written to the adult. Conversations that exist keep working;
  young people may start conversations with anyone, and with each other,
  unless their own account is limited after reports (then, as for anyone,
  not with someone under 18: `restricted`).
* A client can only correct its birth year to a later one, but an
  operator's correction can make an account older. When a change of birth
  year makes an account count as an adult for writing to young people,
  every young person it has a chat with must write to it again (or apply to
  one of its jobs) before it may write to them, in that chat or a new one
  (`hint: minor_reply_needed`, also from `contact_check`;
  `private.contact_reconfirm`). Otherwise someone who signed up as 15 and
  chatted with other young people would become an adult in chats that no
  application, and no message to an adult, started. A birthday changes no
  stored year, so chats go on as they were. Offline the birth year can't
  be changed after sign-up.
* Online the app asks `rpc/contact_check` (`{"p_other": uuid}` →
  `{"refusal": hint or null}`) before opening a new chat from someone's
  profile, so nobody types into a chat the server will refuse. With a chat
  that already exists it answers what a message in it would (`restricted`
  after reports). Since it tells whether someone is under 18, each call
  counts (`contact_check` in the table below), except a young person's
  whose account isn't limited (the answer is always null; a limited one's
  counts as an adult's does) and one about someone the caller already has
  a chat with, a job's chat too (its `minor_adult` already shows); over the limit it answers HTTP 429 and
  the app says to wait a little, or opens the chat if it is already there
  (one without a job; `20261212000200_report_evidence_and_limits.sql`). With only a job's
  chat, the app opens a new chat without a job, so it answers 429 (still
  without counting) when that new chat would
  (`20261213000100_own_reports_closed_and_job_chat_checks.sql`).
* A refused new conversation counts under `contact_check` too. Both that
  limit and the one for new conversations are checked before the answer,
  so over either one every new conversation gets the same 429, whoever it is
  with. So that the count stays, a refused one is answered without an error:
  HTTP 403, nothing stored, the hint in the `X-Gigvanta-Refusal` header
  (`20261212000000_contact_limits.sql`).
* `conversations.minor_adult` (server-set) marks a conversation between
  someone under 18 and an adult. It is recomputed whenever the conversation
  changes (every message touches it) and whenever either person's birth
  year changes, so a birthday on 1 January shows by the next message. The app shows a safety note in it (Report
  and Block are in the thread's header, and each message from the other
  person has its own Report), and points out phone numbers, email addresses
  and links: under the adult's messages to the young person, and in the
  message box before either of them sends one.
* **Rate limits** per account, counted when the server first stores a row
  (sending the same row again is free), stricter on the account's first day:

  | what | first day | later |
  |---|---|---|
  | new conversations | 10 / hour, 20 / day | 30 / hour, 100 / day |
  | `contact_check` and refused new conversations | 10 / hour, 20 / day | 30 / hour, 100 / day |
  | messages | 15 / minute, 150 / hour | 30 / minute, 400 / hour |
  | posts | 10 / hour | 20 / hour |
  | comments | 30 / hour | 60 / hour |
  | reports | 15 / hour | 30 / hour |
  | applications (applying again after withdrawing isn't counted) | 30 / day | 100 / day |

  So an account gets at most 200 answers a day about whether someone is
  under 18 (100 from checks and refused chats, 100 from started chats;
  40 on its first day). The limits are per account, so they hold only as
  long as accounts can't be made in bulk: in production, email
  confirmation and GoTrue's sign-up rate limits are part of this
  protection (the local dev stack has neither).
  Each account's requests of one kind are counted one at a time (an
  advisory lock), so parallel requests can't all slip under a limit.
  Over a limit the insert answers HTTP 429 (`hint: rate_limit`). The app
  keeps the row and the rest of that table unsent, says so once, and sends
  them in later syncs as the limit allows: a backlog written offline goes
  out a bit at a time instead of being refused.
* Refusals carry a `hint` the app turns into its own message:
  `minor_contact`, `restricted`, `rate_limit`, `job_hidden`,
  `job_hidden_locked`, `repost`, `blocked`, `reason_refused`,
  `comment_refused`, `name_locked`, `job_text_locked`.
* **Job edits and other notices are no channel to applicants.** An
  applicant under 18 whose employer's account is limited (after reports,
  by an admin or by a moderator's uphold: `private.contact_refusal` says
  `restricted`; no other refusal does this) is told of a pay change
  (without the amount either), a close, a raised age limit, the job's
  removal, the job being on hold after reports, a shortlist, an accept, a
  decline, a start, a completion, a cancelled place or an application a
  later birth year closed without the job's title (the employer's own
  text), and of a review without the reviewer's name or the job; a
  review's comment is refused there (`comment_refused`, only for a review
  that would otherwise be saved, so it tells nobody who is under 18).
  Emails read the job's title when they are sent, and leave it out in the
  same case. Such an employer can't change the title, description, skills,
  duration, pay or pay type, dates and times, location, category,
  experience, duration kind or remote tick of a job someone under 18
  applied to (any status) or chats about, nor lower its minimum age
  (`job_text_locked`: they read it live, a closed job's page only its
  applicants, and a pay of 777123456 shows as "777 123 456 Kč/h", a phone
  number, with a "Pay changed" ping each time); no account can give a new
  job the id of a deleted one (409; ids kept in `private.deleted_job_ids`,
  checked after the insert so a deletion racing an upsert can't slip past),
  so old notices, kept chats and emails never name another job; closing, opening, raising the minimum age, deleting and a moderator's
  edit still go (moving the dates is refused too: the job is closed or
  deleted and posted again). "Pay
  changed" and the employer's "Job closed" come at most one unread a day
  per job and applicant: while the day's notice is unread it is brought up
  to date in place, once read the next change is a new notice; a pay cut
  is always a new notice, up to three "Pay changed" a day. A limited
  account can't comment on the post of someone under 18 (`restricted`)
  and can't change its name (`name_locked`: its name shows live in their
  chats); a name changed for it (an operator's clean-up, a private
  profile's shortened name) reaches every notice, theirs too. A reported job its owner deletes keeps its
  account in the moderators' queue (`20261227000000_safety_highs.sql`).
* **Blocks** close the applications between the two people that haven't
  started (the blocker's own withdrawn, the other person's declined) on the
  server too, without notifications, and an application can't be accepted
  or started across a block.

Views for the website (`security_invoker = on`): `public_jobs` (open,
not hidden, with employer display name and average rating) and `public_feed`
(posts that are not deleted or hidden, with author display name, like and
comment counts; hidden comments are not counted). Both join `profiles`, so for
`anon` they drop rows of private people automatically.

## 2. Auth

Supabase Auth (GoTrue), email + password. Sign-up sends
`data: { full_name, role, birth_year }`; an `after insert on auth.users`
trigger creates `profiles` + `private_details`. Worker sign-up requires
`birth_year` with conservative age `>= 15` (enforced in the trigger).

Client endpoints (base = project URL, header `apikey: <anon key>`):

* `POST /auth/v1/signup` · `POST /auth/v1/token?grant_type=password` ·
  `POST /auth/v1/token?grant_type=refresh_token` · `POST /auth/v1/logout`
* `GET/POST/PATCH /rest/v1/<table>` with `Authorization: Bearer <access token>`,
  `Prefer: return=representation`, upserts with `Prefer: resolution=merge-duplicates`.
* Settings: `PUT /auth/v1/user` (`{password}` or `{email}`), right after
  signing in again with the current password (a password grant); the app
  carries on in that new session and ends the one it replaces. The server
  checks the password that way, and with secure password change on it lets
  only a session signed in less than a day ago change the password
  (supabase/README.md). A changed email waits for the links sent to both
  addresses (`new_email` in the reply).
* Forgotten password (Sign in): `POST /auth/v1/recover {email}`, then
  `POST /auth/v1/verify {type: "recovery", email, token}` with the code from
  the email, then `PUT /auth/v1/user {password}`; this signs in.
* `rpc/delete_my_account {p_password}` and `rpc/export_my_data` (below).

### Bot check (Cloudflare Turnstile)

Off unless the owner switches on Supabase's CAPTCHA protection
(supabase/README.md, step 1.7). Then sign-up, the password grant (sign-in and
signing in again before a change) and `recover` need
`gotrue_meta_security: {captcha_token}` in the body. The app sends none at
first; when Auth refuses for that reason (`400 error_code captcha_failed`, a
`captcha protection: ...` message, or GoTrue's `500 "captcha verification
process failed"` for a missing token), it listens once on `127.0.0.1:<random
port>`, opens `<website>/check.html?port=<p>&state=<64 hex>&lang=<cs|en>` in
the browser, and the page sends the browser back to
`http://127.0.0.1:<p>/turnstile?state=<s>&token=<t>` after Turnstile passes.
The app repeats the same request once with the token; a second refusal, a
cancel, a browser that won't open, no website URL in the build or 5 minutes
without an answer end it with a message. Refresh, verify, logout and
`PUT /auth/v1/user` are never checked. The site key is public
(`website/check.html`, or the repository variable `TURNSTILE_SITE_KEY`); the
secret exists only in the Supabase dashboard.

The listener (`HumanCheck`) takes only `GET /turnstile` as sent (no decoded
path), with `Host: 127.0.0.1:<p>` (a page that points its own name at
127.0.0.1, DNS rebinding, sends its name), the right state and a token;
anything else is a 400/404 and changes nothing. It keeps at most 16
connections open (the oldest is dropped) and drops one that sends nothing
for 10 seconds. Closing the dialog that asked for the check cancels it. As
with any RFC 8252 loopback redirect, the state is in the URL handed to the
browser, so another program of another user on the same computer can read
it (`/proc/<pid>/cmdline`) and send a bogus token first; the only effect is
that the check fails and the person tries again. It can't get the real
token, which only goes to the app's own port. The check page refuses to run
inside another site's frame (a meta CSP can't say `frame-ancestors`, and
GitHub Pages sends no headers).

### Deleting an account

Settings > Delete account asks for the password and the word DELETE. The
server (`public.delete_my_account`) checks the password (five wrong ones in
15 minutes lock it for a while, also when tried in parallel). For a day after
the password changed it refuses: GoTrue lets a session signed in less than a
day ago set a new password without the old one, so a stolen session could
otherwise set one and use it to confirm the deletion; the day leaves the
owner time to take the account back with a password reset. Then, at once,
it:

* deletes the auth user (email, password, sessions) and, by the foreign keys,
  the profile and private details (full name, year of birth, phone, hidden
  categories), jobs posted with every application to them, applications made,
  conversations with all their messages (also the other person's), reviews
  written and received, saved jobs, blocks, posts, comments,
  likes, notifications received, and the payment records of the applications
  that go;
* in other people's notifications *from* the person (`actor_id`; older ones
  without it are matched first where that is certain: the conversation, the
  quoted comment, the application or review on that job) replaces the name,
  and only the name, with "Former member". No other notification text is
  searched or changed: a name can be short or shared with someone else.

What is kept, and why (GDPR art. 17(3)(b) and (e): protecting minors on the
platform, and legal claims). A one-click deletion must not erase what a
moderator needs about someone who was reported, nor a minor's only copy of
a conversation with an adult:

* **everything reported that goes with the account, whoever wrote it**:
  reports have no foreign key to what they are about, so they stay in
  `reports`, and a copy of each reported row the deletion removes is kept in
  `private.retained_records` (a trigger on jobs, posts, comments, messages
  and profiles copies it during the deletion, so no cascade path is missed).
  That is what the person wrote, and also other people's reported rows that
  go with it: the other person's messages in the person's conversations,
  comments on the person's posts. Otherwise a minor who reported an adult's
  message and then deleted their account would erase the evidence, and an
  abuser could erase a reported comment by deleting the second account that
  owned the post. For a reported profile, the copy has no name;
* **reports the person filed** stay in `reports`, without the reporter's id
  (`reporter_id` becomes empty, `former_reporter_id` holds the deleted
  account's pseudonym), and a copy with the old id is kept in
  `private.retained_records`. Reporters are counted by email
  (`private.reporter_key`: a live account by its email now, a deleted one by
  the email it had), so someone who reports, deletes the account, signs up
  again with the same email and reports again is still one reporter. The
  threshold of 3 assumes one person, one email (as the sign-up limits do):
  several addresses, or plus-addressed ones (`x+1@`, `x+2@`), are several
  reporters. These
  reports go with the deleted account's row once its year is over and none
  of them is still open. The moderation
  queue still shows them, with the kept copy of the reported row when it is
  gone and the account that wrote it, and a moderator's decision acts on
  them (upholding a report about a deleted message limits its sender);
* **an adult's conversations with someone who may be under 18** (by the
  conservative age) are copied there with all their messages, since the
  minor's copy goes with the conversation; a minor deleting their own account
  keeps nothing of this kind, except what was reported;
* `private.deleted_accounts` holds, per deleted account: its old id (the
  pseudonym every retained record uses), a SHA-256 of the lower-case email,
  whether they may have been under 18 (by the oldest birth year they gave,
  so lowering it first changes nothing), and `keep_until`. The same email can
  sign up again at once, but moderators can see that the new account had a
  deleted one with reports.

Retained records hold no names, emails or years of birth (texts people wrote
are kept as written). Only Gigvanta's moderators read them, on the
moderator page, through `mod_report_queue` (the rows of `moderation_queue`;
the `private` schema is not served by the API), and they are removed one
year after the deletion (each later deletion first removes what is past
`keep_until`), but not while a report about a kept row or a report the
person filed is still open (those reports go then too). The 1.1 desktop
app's account text said that only the operator reads them; from 1.2 it says
that only Gigvanta's moderators do, as the website's privacy page does.
Each copy of a text that a report kept (`private.report_snapshots`)
records whose text it is (`owner_id`): the account's row also stays while
such a report is open (a job they deleted themselves first included), and
when the row goes, so do the copies of their texts whose rows are gone. With
a kept row go the copies of its text that reports about it kept; the
reports themselves (who reported, why) stay while their reporters' accounts
do.
Nothing else is kept: no grace period, no archive. Only the hosting
provider's own backups hold a copy until they roll over.
Applicants to a deleted employer's open jobs are told the job was removed.
The app signs out and removes this computer's copy of the account
(`online-<uuid>.db`). Copies on other people's computers drop the deleted
rows only as far as sync already removes rows (jobs, posts, comments); their
cached profile and conversation stay there until that copy is removed.

An account kept only on this computer is deleted the same way from the
local database; its reports stay there (no moderator sees a local database,
so nothing is copied). Settings > Download my data saves everything about the
account (`public.export_my_data`, or the local database) as one JSON file.

## 3. Client sync

* Local SQLite schema v3 adds `remote_id TEXT`, `updated_at INTEGER`, `dirty
  INTEGER` (and `deleted` where needed) to synced tables, `jobs.hidden`, the
  posts tables and `sync_state(table_name, cursor)`. Schema v5 adds
  `posts.hidden` and `post_comments.hidden` (pulled from the server, never
  pushed); `SafetyService::contentVisibilityClause` filters on them.
* **Write path**: services write locally (instant UI) with `dirty = 1`; the
  sync engine pushes dirty rows in dependency order (profiles → jobs →
  applications → conversations → messages → reviews → saved/blocked/reports →
  posts → comments → likes), translating local integer foreign keys to
  `remote_id`s. A row the server rejects (RLS, constraint) is rolled back
  locally and the user is told why. Posts, comments and messages send the
  time they were written (`created_at`; the server keeps it within a week
  back, a comment no earlier than its post).
* **Field-level merge** (schema v8): `sync_base` keeps, per synced row and for
  the signed-in profile, the server's editable fields as last seen. An edit
  sends only the fields that differ from them, and a pull into a row with
  unsent edits takes the server's value for every field not changed here.
  Two devices editing different fields of one job or profile both keep their
  change; the same field edited on both ends with the later push.
* **Read path**: for each table in the same order, `GET ?updated_at=gt.<cursor>
  &order=updated_at.asc&limit=500`, upsert locally by `remote_id` (server wins
  for non-dirty rows, and for the fields not edited here of dirty ones),
  advance the cursor.
* **Reconcile**: after pulling, rows of `jobs`, `posts` and `post_comments` the
  server no longer returns (hidden, blocked, deleted on another device) are
  removed locally, except rows the account still references (e.g. jobs it
  applied to) or owns (posts, comments: the owner always sees them).
* **Refused or gone**: an edit of a row deleted elsewhere removes it here,
  saying so; an edit the server refuses takes the server's row at once, with a
  message for that edit (not the one for a new row).
* **Unblocking**: lifting a block stamps `private_details.blocks_changed_at`
  for both people; a device that sees the stamp change pulls everything again,
  since nothing in what the block hid has changed.
* **Hidden categories** of a worker live in `private_details.hidden_categories`
  (mirrored in `profiles.hidden_categories` locally), so every device of the
  account has the same list.
* **Employer verification** (schema v15; the server's
  `20261214000100_verification.sql`): `users.verification` and
  `users.verified_company_name` hold the badge from `profiles` (NULL when the
  server hasn't said, `''` when it says not verified, else `company` or
  `person`); jobs, cards, profiles and the chat header read it through the
  employer's row, so a badge changes everywhere at once. `own_verification`
  holds the account's own request from
  `employer_verifications?select=user_id,kind,state,company_name,reject_reason,rejected_by,name_changed_from,updated_at&user_id=eq.<me>`
  (columns named: `select=*` is refused there; IČO, legal name and contact
  details aren't copied). All of it is pulled only and never sent, and the
  server ignores client writes to it anyway. **Older servers:** 1.2 may be out
  before the server has verification. Profiles without the keys leave the
  badge unknown, and a 404, 400 or 403 (or any failure) from
  `employer_verifications` keeps the last known status without failing the
  sync or showing anything. After a 404, 400 or 403 the request waits an hour
  (`meta.verification_retry_at`, so restarting the app doesn't ask sooner)
  or until a pulled profile has the badge keys. The first time a server
  answers with verification, the run notes it (`meta.verification_seen`)
  when it ends, together with a pull of every profile on the next sync, since
  adding the columns didn't touch their `updated_at`; a run cut short (sign
  out, the app closing) notes nothing and the next run finds it again. A
  worker's copy stops asking for the own request once it knows. Unknown means no badge,
  no status and no Settings section; Apply still shows the safety tip, as the
  website does for anyone not verified.
* **Sign out** with changes not yet sent warns first: they stay in the local
  copy and go the next time the account signs in on that computer, online.
* Runs on sign-in, every 20 s while the app is open, and right after a local write.

## 4. Sharing

* Web links: `<site>/#/job/<uuid>` and `<site>/#/profile/<uuid>` (from 1.2;
  older apps shared `#job-<uuid>` and `#profile-<uuid>`, which the website
  still redirects) render the job or profile from `public_jobs` / `profiles` with the anon key. `<site>` is
  `MW_WEBSITE_URL` (`https://gigvanta.eu/` unless a build sets another); the
  app's other website links (`#/verification`, `#/privacy`, About) come from
  the same address (`OnlineService::websitePage`).
* App links: `gigvanta://job/<uuid>`, `gigvanta://profile/<uuid>`; the same links
  with `microwork://` (shared before the rename) still open. Both schemes are registered
  by the Windows installer (HKCU\Software\Classes\gigvanta and \microwork) and in the macOS
  Info.plist (CFBundleURLTypes). The launcher forwards the URL to the app.
* The app's Share button copies the web link.
