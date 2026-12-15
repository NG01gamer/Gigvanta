# Gigvanta server reference for the browser client (anon key + user session)

Source of truth: every file in `supabase/migrations/` (28 files, 20261202000000 .. 20261213000400, read in order,
later definitions win), `supabase/README.md`, `supabase/config.toml`, `supabase/dev/stack.sh`, `supabase/dev/gateway.py`,
`supabase/tests/test_backend.py`, and the desktop client (`src/online/SupabaseClient.*`, `SyncEngine.*`,
`OnlineService.*`, `src/services/SafetyService.cpp`, `qml/pages/Messages.qml`).
Production facts marked **[prod, checked 2026-12-07]** come from read-only calls with the public anon key to
`https://sdgsjpczhbdfxgtkvayw.supabase.co` (the URL/key the Pages workflow already ships).

---------------------------------------------------------------------------------------------------------

## 0. Headline facts the web must respect

1. **Email confirmation is ON in production** [prod: `/auth/v1/settings` -> `"mailer_autoconfirm": false`,
   `disable_signup: false`, email is the only provider, anonymous sign-in off]. `config.toml` and the README say
   "off for the MVP", but production already confirms. So `POST /auth/v1/signup` returns a user **without a
   session**; the web must show a "check your email" step. The profile + private_details rows are created at
   sign-up anyway (trigger on `auth.users` insert). Sign-in before confirming fails with "Email not confirmed".
   Confirmation links land on the project's Site URL: the website address (https://gigvanta.eu/) must be in Site URL / redirect URLs.
   The local stack auto-confirms (`GOTRUE_MAILER_AUTOCONFIRM=true`) so local tests get a session at once.
2. **`X-Gigvanta-Refusal` is NOT readable cross-origin**, locally or in production.
   - Local gateway: `Access-Control-Expose-Headers: content-range, content-location` (fixed).
   - Production [prod]: `access-control-expose-headers: Content-Encoding, Content-Location, Content-Range,
     Content-Type, Date, Location, Server, Transfer-Encoding, Range-Unit` (PostgREST's list). No custom header.
   - So: call `rpc/contact_check` before starting a chat (see ../WEB_DESIGN.md). If a conversation insert still
     returns **403 with body `[]`** (no JSON hint), treat it as a contact refusal and, if you need the reason,
     ask `contact_check` again (note: that may count against the `contact_check` limit).
3. **`X-Written-Ago` must not be sent by the web.** Local gateway preflight allows only
   `authorization, apikey, content-type, prefer, range, x-client-info, accept-profile, content-profile, x-upsert,
   cache-control` (the last two for Storage uploads); a custom
   header breaks the preflight there. Production reflects any requested header [prod]. Without the header the
   server dates posts/comments/messages `now()` (correct for an online client).
4. **Storage locally and in production.** Local stack = Postgres + GoTrue + PostgREST + Storage
   (`storage-api:v1.100.1`, the version production reports at `/storage/v1/version`, file backend) + a Python
   gateway mapping `/auth/v1`, `/rest/v1` and `/storage/v1` (everything else 404 "no Route matched"). No
   `/realtime/v1`, no `/functions/v1`, no mail server. Production answered `GET /storage/v1/bucket` with `200 []`
   before `20261214000100_verification.sql`, which creates the private bucket `id-documents` and its
   `storage.objects` policies (section 3, "employer_verifications"). Storage checks an upload's insert policy in a
   transaction it rolls back and then writes the row as its own role, so anything an upload must count is counted
   by a trigger on `storage.objects`, not in the policy. A signed upload URL (`POST /object/upload/sign/…`) is
   checked against the policy only when it is made, and the upload with it (up to 2 hours later) runs as Storage's
   own role, so every rule an upload must follow is also checked by a BEFORE INSERT trigger on `storage.objects`
   (`20261214000600_id_documents_never_reused.sql`). A signed download link carries only the path and its expiry.
   In this Storage version `storage.objects` has no foreign key to `auth.users`. On the hosted project `postgres`
   doesn't own `storage.objects`: a migration may create (`create or replace trigger`) but never drop a trigger
   there.
5. **No Realtime use.** No table is in a `supabase_realtime` publication in any migration; the app polls every
   20 s. Web: poll (messages/notifications) while visible.
6. **Notification text is English, written by the server.** Kinds + `actor_id` + `link_id` let the web compose
   its own text, but some kinds carry facts only inside the English body (see section 6).
7. Production schema is at least at the youth-safety level (`rpc/contact_check` exists: anon gets
   `42501 permission denied for function contact_check`; `public_jobs.duration_kind` readable). Whether every
   2026-12-13 migration is deployed was not verifiable anonymously; main must be pushed before the web ships.

---------------------------------------------------------------------------------------------------------

## 1. Transport, headers, error shapes

- Base: `<SUPABASE_URL>/auth/v1/*` (GoTrue) and `/rest/v1/*` (PostgREST). Every request: `apikey: <anon>`.
  Signed in: `Authorization: Bearer <access_token>` (without it the gateway adds `Bearer <apikey>` = anon role).
  Writes: `Content-Type: application/json`, `Prefer: return=representation` (or `return=minimal`).
- Counts: `Prefer: count=exact` + `Content-Range` (exposed in both environments). Max rows per request 1000.
- CORS: local `Access-Control-Allow-Origin: *`; production `*` on preflight and the request Origin echoed on GET.
- PostgREST error body: `{code, message, details, hint}`. GoTrue: `{code|error_code, msg|error_description|message}`.
- Status mapping used by the server:
  - `42501` (RLS / guard / safety raise) -> **403** for authenticated (401 for anon).
  - `PT429` (rate limit) -> **429**, `hint: "rate_limit"`, `details: <kind>`.
  - `PT403` (a stop link that isn't valid) -> **403** for anon too, `hint: "bad_link"`.
  - `23505` unique violation -> **409** (also "this id is already in use").
  - `23514` CHECK violation -> **400**. `22023` (sign-up meta) -> GoTrue **500** "Database error saving new user".
  - PATCH whose row RLS hides / doesn't match -> **200 `[]`** (nothing changed, no error).
  - Refused new conversation -> **403, body `[]`**, reason only in `X-Gigvanta-Refusal` (unreadable, see 0.2).
- No DELETE anywhere except `jobs` (own, deletable ones). Soft delete via `deleted=true`, `status`.
- Every table has `created_at`, `updated_at`; `updated_at` always server-set (`clock_timestamp()`);
  `created_at` kept on update (exception: a job going draft -> open gets `created_at = now()`).
- Upserts: `Prefer: resolution=merge-duplicates` (+ `?on_conflict=` for composite/unique keys).
- The app generates uuid v4 ids client-side and upserts by id; the web may do the same or let the default run.
- A client can never change a row's id/key (403, `hint: id_fixed`, see 5).

---------------------------------------------------------------------------------------------------------

## 2. Auth (GoTrue)

| Call | Body / notes |
|---|---|
| `POST /auth/v1/signup` | `{email, password, data: {full_name, role, birth_year}}`. `full_name` 1..100 chars after trim (required); `role` `worker`/`employer` (lowercased); `birth_year` 4-digit string/number, 1900..Prague year; **workers must give it and be >= 15** by `prague_year - birth_year - 1`; **employers must give it and be >= 18** (`20261224100000_minor_privacy.sql`; before it they could omit it). Every worker starts with `private_profile = true` ("First L."; `20261228000100_profile_visibility.sql`; before it only one under 18 did); an adult may make it public, an employer starts public. Invalid -> 500 "Database error saving new user" (validate first; app wording: "Enter your full name.", "Use at least 8 characters for your password.", "You need to be at least 15 to join Gigvanta as a worker."). App sends `birth_year` as an int, only when > 0. No birth *date* exists anywhere: ages are year-only, conservative, Prague calendar year. |
| `POST /auth/v1/token?grant_type=password` | `{email, password}` -> session. |
| `POST /auth/v1/token?grant_type=refresh_token` | `{refresh_token}`. JWT expiry 3600 s; refresh-token rotation on. App refreshes 60 s before expiry; a 4xx on refresh = signed out. |
| `POST /auth/v1/logout?scope=local` | ends this session only (without `scope=local` every device is signed out). |
| `POST /auth/v1/recover` | `{email}`; answers the same whether or not the account exists. Email must contain the `{{ .Token }}` code: 8 digits, valid 15 minutes (`otp_length = 8`, `otp_expiry = 900`; the hosted project may still send 6 digits until its dashboard is changed, so the clients take 6 to 10). |
| `POST /auth/v1/verify` | `{type:"recovery", email, token}` -> session; then `PUT /auth/v1/user {password}`. |
| `PUT /auth/v1/user` | `{password}` or `{email}`. **Secure password change on**: a session > 24 h old gets 400 `error_code: reauthentication_needed`; the app signs in again with the current password right before (and logs out the replaced session with `scope=local`). **Secure email change on** (`double_confirm_changes`): the new email only takes effect after links to old and new address; response user has `new_email`. Duplicate email -> error containing "already been registered"/"email_exists". |

- Password: minimum 8 (config.toml/stack.sh; production value not visible anonymously, assume 8).
  Leaked-password protection: optional project setting.
- Auth preflight in production allows `apikey, content-type, x-client-info` (reflects what is asked).
- App error wording (OnlineService::friendlyAuthError): status 0 "Can't reach Gigvanta. Check your internet
  connection."; "Invalid login" -> "That email and password don't match an account."; "already registered" ->
  "There's already an account with that email. Sign in instead."; "Email not confirmed" -> "Confirm your email
  address first: open the link we sent you."; "Password should be" -> "Choose a longer password (at least 8
  characters)."; >= 500 -> "Gigvanta couldn't create the account. Check your details and try again.".
  Recovery: "If %1 has a Gigvanta account, we've sent it an email with a code. It can take a minute or two to
  arrive."; bad code: "That code isn't right or has expired. Ask for a new one."
- GoTrue's own rate limits (emails/hour etc.) apply in production; built-in mailer is heavily limited -> custom
  Custom SMTP is needed, because confirmations are on.

---------------------------------------------------------------------------------------------------------

## 3. Tables and views (final state)

Legend: A = anon, U = authenticated. U has **table-level** grants (so every column, incl. ones added later);
A has **column-level** SELECT only (a new column is invisible to anon until granted by name).

### profiles
Columns: `id` (= auth uid), `display_name` (server-computed: full name, or "First L." when private; client
value ignored), `role` (`worker|employer`, immutable), `avatar_color` (<=32, random at sign-up), `bio` (<=2000),
`skills` (<=1000), `location` (<=200, free text), `private_profile` bool, `experience` (<=2000), `created_at`, `updated_at`,
`verification` (`company|person`, null = not verified), `verified_company_name` (<=200). The last two are the
public badge: server only (a client's value is replaced by the stored one without an error).
- Grants: A select (all listed columns); U select/insert/update.
- RLS: A sees only `not private_profile` and nobody whose birth year says they may be under 18
  (`private.shown_to_anon`, `20261224100000_minor_privacy.sql`), whatever their setting. U
  (`20261228000100_profile_visibility.sql`) sees: their own row; every adult's row; the row of someone who may be
  under 18 only when related to them (`private.related_to`: an application between the two either way, any status;
  a chat in which the person whose row it is has written (a chat only the caller opened or wrote in doesn't count,
  `20261228000500_visibility_followups.sql`); a review either way; posts and comments are no relationship; a block
  either way ends it); and admins and moderators see all. When someone who may be under 18 applies, or writes their
  first message in a chat, their row's `updated_at` moves, so an incremental pull (`updated_at=gt.<cursor>`) brings
  the row that has just become visible. A row U
  can't see is simply absent (an embed such as `post_comments?select=*,profiles(display_name)` gives `null`). U
  insert/update own row only (`id = uid`).
- New workers start private (see 2); adults keep the choice they made. Someone who may be under 18 is always
  private: a birth year set or corrected that way switches a public profile to private and tells them
  (`profile_private`, §6), and a change to `private_profile = false` is refused for every writer -> 403
  `hint: minor_private`. Workers only: an employer's profile is never switched.
- **Restricted accounts' text** (same migration): while the account is limited by a moderator or admin (a limit
  by reports alone stops messages to anyone under 18 but leaves the text, since
  `20261228000600_abuse_followups.sql`; a moderator's uphold or an admin's limit turns it into a moderator's),
  `bio`, `location`, `skills` and `experience` read `''` for everyone, the account
  included (the text is held server-side and written back when the limit is lifted; `rpc/export_my_data` shows it
  as `profile_text_held`). The account's own change to any of the four -> 403 `hint: profile_text_locked`; sending
  the same `''` back is fine. When text is held the account gets one `account_restricted` notice titled "Profile
  text hidden" (§6).
- Rules: id/role can't change (403; id -> `hint id_fixed`). Changing display name (via full_name or private
  toggle) rewrites the name in every notification this person caused (section 6).

### private_details (owner only, never readable by anyone else)
`user_id` (PK), `full_name` (1..100 trimmed), `birth_year` (1900..2100, nullable), `phone` (<=32),
`blocks_changed_at` (server only), `unblocked_by_others_at` (server only), `hidden_categories text[]`
(NULL = never chosen; <=50 entries of <=100 chars, else 400/23514), `created_at`, `updated_at`,
`availability text[]` (when the person is free; NULL = never set; each of `mon`..`sun` + `-am` (6-12) /
`-pm` (12-17) / `-eve` (17-22), at most once, in a plain one-dimensional list, else 400/23514
`hint: bad_availability`; any writer).
- availability is for the owner only: no other function returns it (employers of an application, moderator
  queues), and the website uses it only to filter jobs for its owner. Part of `export_my_data`.
- U select/insert/update own (`user_id = uid`).
- full_name: an account limited after reports or by an admin can't change it (403 `hint: name_locked`, until the
  limit is lifted; the rest of the row still saves; 20261227000000_safety_highs.sql).
- birth_year: may be filled if empty (not by an employer: their missing year goes through
  `rpc/confirm_birth_year`, a PATCH is 403 `adult_unconfirmed`, `20261224100000_minor_privacy.sql`);
  afterwards only moved **later** (younger), never earlier or to null
  (403 "birth_year can only be corrected to a later year"); never in the future, workers never under 15
  (403 "workers must be at least 15 years old"). The oldest year ever given is kept in
  `private.birth_year_floor` and is what counts for "may write to minors as a minor".
- A birth year set or moved later (by the worker, or an operator's correction) checks the worker's pending,
  accepted and in-progress applications again (`20261220000000_age_rechecks.sql`): on a job they no longer fit (age
  under its `min_age`, or under 18 and its times break the youth hours, §3 jobs) a pending application is closed
  and an accepted place cancelled (`rejected`, as for a raised min_age); work in progress goes on, and the
  employer and worker are told (`job_age_rules` / "Age rules not met", see 6). An earlier year changes nothing.
- A birth year that makes a worker possibly under 18 who wasn't turns a public profile private and tells them
  (`profile_private`, see 6; `20261224100000_minor_privacy.sql`).
- Changing full_name recomputes `profiles.display_name`.

### jobs
`id`, `employer_id` (default uid; immutable), `title` (1..200 trimmed), `description` (<=10000),
`category` (CHECK, new/edited rows: one of `Tutoring, Programming, Graphic design, Pet sitting, Gardening,
Photography, Event assistance, Retail assistance, Social media management, Freelancing, Household assistance`;
legacy "Social media" renamed on the way in), `location` (CHECK on new/edited rows: `Praha 1`..`Praha 10`, `Brno`, `Ostrava`,
`Plzeň`, `Liberec`, `Olomouc`, `České Budějovice`, `Hradec Králové`, `Ústí nad Labem`, `Pardubice`, `Zlín`,
`Jihlava`, `Karlovy Vary`, `Kladno`, `Jinde v ČR` or `Online`, stored as written; an Online job is always
remote: the server sets `remote = true` for it, `20261214000800_locations_outside_prague.sql`), `payment_type` (`hourly|fixed`), `payment` numeric(12,2) > 0, `duration` (<=100
free text), `duration_kind` (`hours|day|days|ongoing`, default hours), `experience_level`
(`none|some|experienced`, default none), `remote` bool, `skills` (<=1000), `status` (`open|closed|draft`),
`min_age` 15..21 (default 15), `hidden` (moderation only; silently kept), `created_at`, `updated_at`,
then the schedule (`20261217000000_job_schedules.sql`, all nullable): `schedule_kind`
(`once|dates|weekly|flexible`, null = not given), `start_date` date, `end_date` date, `weekdays` smallint[]
(ISO 1 = Mon .. 7 = Sun), `start_time` time, `end_time` time (returned as `"HH:MM:SS"`; an end at or before
the start is the next day).
- A: select columns id, employer_id, title, description, category, location, payment_type, payment, duration,
  remote, skills, status, min_age, hidden, created_at, updated_at, duration_kind, experience_level,
  schedule_kind, start_date, end_date, weekdays, start_time, end_time.
  RLS A: `status='open' and not hidden and review_state='approved'` and employer profile not private.
- Review of a new employer's first listings (`20261229000100_listing_review.sql`), appended:
  `review_state` (`pending|approved|declined`, default `approved`), `review_reason` (a decline's reason,
  <=500), `listed_at` (when an approved job went live, if later than `created_at`: a moderator's approval or
  a published draft; null otherwise; alerts count a job as new from it). A may select all three (it only
  ever sees approved rows, whose reason is null). The server sets all three (a client's values are
  ignored): an insert by an employer with fewer approved, not hidden listings than
  `private.listing_rules.trusted_after` (default 1) is `pending`; admins and employers with an older job are
  trusted. Only the owner sees a `pending` or `declined` job (no feed, page, apply, alert or email). A
  declined job any of whose reviewed fields changes (`private.listing_version`: title, description, category,
  location, pay and its type, `duration` and `duration_kind`, `remote`, `skills`, `min_age`, `experience_level`,
  the schedule; not `status`) goes back to `pending`. So does an approved job a moderator reviewed, while the
  employer has fewer than `trusted_after` other approved listings (`20261229000500_review_hold_fixes.sql`);
  jobs that never went through the review never go back. A `pending` draft published once the employer is
  trusted goes live (`approved`, `listed_at` now) (`20261229000400_listing_support_checks.sql`). Moderators
  decide through `rpc/mod_decide_listing` (§4). Only listings that were public count toward trust (not a draft,
  or published since, or approved by a moderator): a draft from before the review, `approved` by the column's
  default, doesn't (`20261229000600_review_followups.sql`). Publishing a draft that was never public and that
  no moderator approved is decided as a new job: live (`listed_at` now) when the employer is trusted, else
  `pending`; the migration also sets such drafts of untrusted employers to `pending` (same file, §6). Trust
  lasts while the approved listings are there: deleting them, or a report hiding them, takes it away.
  Every job open to people under 18 (`min_age` < 18) is `pending` whoever posts it, whatever `trusted_after`
  says (an admin's own too; `private.listing_youth_review`; only `private.listing_rules.youth_review`, which
  test stacks turn off, switches this off), and an approved one (one that was open to under-18s before the
  change included, so raising its age to 18 with new words waits too) goes back to `pending` on any change of
  its title, description, skills, `duration`, `min_age` or schedule (`20261229000600_review_followups.sql`): the youth-hours text checks only refuse early, the moderator is the
  guarantee.
- U select: own jobs always; others if not blocked either way AND `review_state='approved'` AND ((open, not
  hidden, `min_age <= viewer_max_age()`) OR caller has an application to it (any status) and the job is open
  to under-18s or `min_age <= viewer_max_age()`). So an applicant doesn't read a `pending` rewrite or a
  decline's `review_reason` (`20261229000500_review_hold_fixes.sql`), and a teen's old application doesn't open
  a job whose age was raised to 18 (`20261229000600_review_followups.sql`); the application's `jobs` embed is
  null then.
- While a job's `review_state` isn't `approved`, its employer can't move an application to `accepted` or
  `in_progress`, or to `completed` from anything but `in_progress`: 403 `job_under_review`.
- While the employer hasn't confirmed being 18 or over (`private.employer_unconfirmed`), nobody is moved to
  `accepted` or `in_progress` on any of their jobs: 403 `adult_unconfirmed` (`20261229000500_review_hold_fixes.sql`).
- U insert: `employer_id = uid` and caller role = employer. U update: own.
- U **delete**: own and `job_deletable` (no application in_progress/completed, no reviews). Pending/accepted
  applicants get `job_removed` (link_id NULL); job conversations detached (job_id -> NULL): the pair's general
  chat when they have none, otherwise kept with `former_job_id` = the deleted job (never deleted, messages and
  all; 20261227000000_safety_highs.sql).
- Triggers / rules on update:
  - pay lock: once someone is accepted/in_progress, `payment` can't go down nor `payment_type` change
    (403, message contains "pay can't go down"); an accepted worker whose place the same save cancels by a
    raised min_age doesn't hold the lock.
  - raising `min_age` rejects pending/accepted applications of workers now under it (notified, see 6).
    A worker's later birth year does the same from their side (see private_details).
  - the youth-hours check below (`youth_hours_started`) also holds while someone whose later birth year made them
    under 18 is working on the job: other fields, times within the limits and Confirm completion still save.
  - pay change notifies pending/accepted/in_progress applicants (`job`, "Pay changed").
  - open -> closed notifies pending applicants (`job_closed`); their applications stay pending.
  - While the job isn't `approved` (held for review or declined), every notice to its applicants leaves the title
    out (the application's status, "Shortlisted", "Pay changed", "Place cancelled"/"Application closed" by a raised
    age, "Job closed", "Job removed", "Job on hold"), and "Job closed" says "You can withdraw your application from
    My applications." instead of "The employer can still accept yours"; the emails leave the job out too
    (`private.email_items_for` `job` null, their `.nojob` lines). The employer's own notices keep it
    (`20261229000600_review_followups.sql`).
  - "Pay changed" and the employer's "Job closed" come at most one unread a day per job and applicant: while the last
    one (from the last day) is unread its body is updated in place (not created_at); once read, the next change is a
    new notice. A pay cut (lower pay, or another pay type) is a new notice even while the last one is unread, up to
    three "Pay changed" a day per job and applicant. An applicant under 18 whose employer is limited
    (`private.contact_refusal` = `restricted`) gets every job notice without the title (see 6;
    `20261227000000_safety_highs.sql`).
  - text lock: an employer limited after reports, by an admin or by a moderator can't change `title`, `description`,
    `skills`, `duration`, `location`, `category`, `experience_level`, `duration_kind`, `remote`, `payment`,
    `payment_type` or the schedule (`schedule_kind`, `start_date`, `end_date`, `weekdays`, `start_time`, `end_time`) of
    a job someone under 18 applied to (any status) or has a chat about, nor lower its `min_age` (403
    `hint: job_text_locked`; a pay of 777123456 shows as "777 123 456 Kč/h", a phone number, and pings "Pay changed").
    Moving the dates is refused too, also when the duration only follows the schedule. Status (close, reopen), a higher
    `min_age`, delete and `rpc/admin_update_job` still go; lifted, edits go again (`private.jobs_text_lock`,
    20261227000000_safety_highs.sql).
  - nightly close (`private.close_past_jobs()`, pg_cron `gigvanta-past-jobs` at 02:47 UTC,
    `20261217000100_ended_jobs.sql`): open jobs whose last day is before today in Prague become `closed`; pending
    applicants get `job_closed` with the "Its last day has passed." body (applications stay pending) and the
    employer gets one `job_ended` (see 6). Flexible, weekly without an until date and jobs without a schedule
    never close this way.
  - draft -> open sets created_at = now. open|closed -> draft is refused for clients (403
    `hint: no_back_to_draft`, `20261228000300_integrity.sql`): close the job instead.
  - hidden job: title/description can't change and job can't be deleted (403 `hint: job_hidden_locked`);
    closing is fine. A job a suspension hid answers its suspended employer 403 `hint: suspended` instead
    (`20261228000400_suspension_followups.sql`).
  - repost guard (insert or title/description change): if any non-restored hidden job of this employer has the
    same title key or description key (letters+digits, lowercased; empty never matches) -> 403 `hint: repost`.
  - new id that other people reported -> 409 `23505` "this id is already in use".
  - new job under the id of a deleted job, whoever inserts it (also an upsert; the service key may) -> 409 `23505`
    "this id is already in use: it was a deleted job's". Every deleted job's id is kept in `private.deleted_job_ids`
    (trigger `jobs_deleted_id`) and checked after the insert (`jobs_deleted_id_check`), so an upsert racing the
    deletion can't slip past; old notices, kept chats and emails link to it (20261227000000_safety_highs.sql).
- Schedule checks (insert, or an update that changes one of the six schedule columns; every writer) -> 400
  `23514` `hint: bad_schedule`:
  - `once`: `start_date` required; no `end_date`, no `weekdays`.
  - `dates`: `start_date` and `end_date` required, `end_date > start_date`, at most 31 days in all; `weekdays`
    optional (null = every day), and at least one of them falls within the dates.
  - `weekly`: `weekdays` required; `start_date` (from) and `end_date` (until) optional; with both,
    `end_date >= start_date` and at most 366 days apart; without a from date, a set or changed until date is at
    most 366 days after today in Prague.
  - `flexible` or null kind: none of the other five.
  - `weekdays` unique, 1..7, not empty; both times or neither; times are whole minutes from `00:00` to `23:59`
    (no seconds, no `24:00`: midnight is `00:00`); a shift from 15 minutes to 12 hours.
  - Dates are real days (`infinity` and `-infinity` are refused). A date that is set or changed, or kept through
    a change of `schedule_kind`, is not before today in Prague; `start_date` at most 365 days ahead. A date that
    has passed since is fine while it and the kind stay as they are (send it again unchanged, or leave it out).
  - Day counts use plain dates, so a client's time zone (`Prefer: timezone=...`) changes nothing.
- Youth hours (insert, or an update that changes `min_age` or a schedule column; every writer; after the schedule
  checks) -> 403 `42501` `hint: youth_hours`: with `min_age < 18` and both times set, refused when the work starts
  before 06:00, ends after 22:00 or past midnight (`end_time <= start_time`), a shift is over 8 hours, or the
  schedule asks for over 40 hours in any 7 days (`weekly`: days x shift; `dates`: the busiest 7 consecutive days
  of the run). Per job; jobs without times are not checked. The same limits hold, with `hint: youth_hours_started`,
  for any `min_age` while a worker who may be under 18 (`private.worker_max_age`) has an `in_progress` application.
- Listing rules (`20261229000000_listing_quality.sql`; anon and authenticated only: admins' RPCs, the service
  key and SQL are not checked; after the schedule checks, before youth hours) -> 400 `23514`, the message in
  English with the numbers. They apply to an insert with `status` `open` (or `closed`) and to publishing a draft
  (everything), and to an update of an open or closed job for what it changes (values compared, so a whole row
  sent again unchanged, another field's edit, closing and reopening a closed job as it was are never refused):
  - title or description changed (checked together): `job_title_short` (under 8 characters or 2 words),
    `job_description_short` (under 120 characters or 20 words; the 120 are letters, digits and single spaces
    after NFC, so punctuation, emoji and combining marks don't count: `20261229000600_review_followups.sql`), `job_description_repetitive` (fewer than 10
    different words or under a quarter different, one letter or digit over 30 %, a letter six times in a row, or
    fewer than 12 words left once each copy of the title is taken out). Characters are code points as a reader
    sees them: invisible ones (U+200B-U+200D, U+2060, U+FEFF, U+00AD) left out, each run of white space one
    space, none around; a word is a run of letters and digits with a letter in it, folded, and only words of 2
    letters or more count toward the minimums (`20261229000400_listing_support_checks.sql`).
  - schedule changed (the six columns; `duration` too for `flexible`): `job_schedule_incomplete` (no kind, which
    is what 1.0-1.2 send; `once`/`dates` without their dates; `once`/`dates`/`weekly` without both times;
    `weekly` without weekdays; `flexible` with an empty `duration`; a weekly from date stays optional),
    `job_schedule_unrealistic` (over 48 hours in any 7 days with `min_age >= 18`).
  - pay, type or schedule changed: `job_pay_unrealistic` (hourly under the Czech minimum hourly wage in force on
    the job's last known day, never before today: 134.40 Kč in 2026, 148.30 Kč from 1 January 2027; a job without
    an end, every week without `end_date` or `flexible`, takes the newest known rate; hourly over 2,000 Kč; fixed
    over 200,000 Kč, or, for a job with times (`once`, `dates`, `weekly`), under that minimum wage for one shift,
    rounded up to whole Kč (for `dates`, for every shift of the run: its days, only the chosen `weekdays` when
    there are any, "... for all 18 shifts of 12 hours", `20261229000600_review_followups.sql`); the message names
    the amount and the hours; for a `flexible` job under the newest
    rate for the hours `duration` starts with ("40 h", "3 hodiny", "2,5 hod", "6 hours", at most 48), else for
    one hour: "... for 40 hours of work", `20261229000500_review_hold_fixes.sql`). Characters and words are
    counted without Unicode's Default_Ignorable code points, the Hangul fillers and U+2800.
  - A new job (insert) that breaks these rules is **not refused** unless the request sends
    `Prefer: listing=strict` (the website does): it is saved with `status 'draft'` and the employer gets a
    `listing_quality` notification (§6) that says what to fix, because the released 1.2 and 1.3 apps delete their
    own copy of a refused insert. Updates are always refused (`20261229000400_listing_support_checks.sql`).
  - Drafts save freely. The same rules and cases: `website/js/core/listingQuality.js`,
    `supabase/tests/fixtures/listing_quality_cases.json`.
- Ended jobs (`20261217000100_ended_jobs.sql`; every writer) -> 403 `42501` `hint: job_ended`: a save that sets
  `status = 'open'` on a job that wasn't open (closed or draft) is refused when its last day is before today in
  Prague. Last day: `once` -> `start_date`; `dates` -> `end_date`; `weekly` -> `end_date` if set; flexible, weekly
  without an until date and jobs without a schedule never end. The check reads the row as it would be stored, so
  the same save may move the dates forward and reopen it. A save that leaves an open job open is never refused.

### public_jobs (view, security_invoker) — A and U select
`id, employer_id, employer_name, employer_avatar_color, employer_rating (avg, 2 dp), employer_review_count,
title, description, category, location, payment_type, payment, duration, remote, skills, min_age, created_at,
updated_at, duration_kind, experience_level, employer_verification, employer_company_name, schedule_kind, start_date,
end_date, weekdays, start_time, end_time`, where `status='open' and not hidden and review_state='approved'` (`20261229000100_listing_review.sql`). Caller's RLS applies to jobs
and profiles, so for U it also applies the age filter and blocks. No `status`/`hidden` columns. The rating and
count cover every review of the employer that is neither hidden nor removed, whoever wrote it and whoever reads
(`private.review_stats`, `20261228000600_abuse_followups.sql`); the reviews themselves still read only as below.

### employer_verifications (owner only)
`user_id` (PK), `kind` (`company|person`), `state` (`unverified|pending|verified|rejected`), `company_name`
(1..200), `ico` (8 digits), `business_email` (<=254), `website` (<=200, `http(s)://…`, else 400/23514),
`legal_name` (2..100), `adult_confirmed`, `reject_reason` (<=500), `rejected_by` (`moderator|expired`),
`name_changed_from`, `requested_at`, `decided_at` (the last decision; it stays while a new request or a rename
re-check waits), `decided_by` (not readable by U), `documents_deleted_at`, `created_at`, `updated_at`.
- U select own row, **naming columns** (column grant without `decided_by`; `select=*` -> 403 42501). No client
  writes: `rpc/request_verification` (section 4) and the moderators' functions only.
- A verified person whose `private_details.full_name` really changes (compared lower-cased with spaces folded)
  goes back to `pending` with `name_changed_from` and loses the badge.
- Storage bucket `id-documents` (private, 8 MB, JPEG/PNG/PDF):
  `<uid>/(document|document-back|selfie)-<32 lowercase hex digits>.(jpg|png|pdf)`, a new random part for every
  upload, so a path is never used twice and a link to a deleted file answers 404 for good. One file per slot, at
  most 3 files, 10 uploads a day (rate kind `id_upload`), employers only. Every upload route (plain, signed upload
  URL, resumable, copy) is checked when the row is written, with the row's owner as the uploader; a refusal is
  Storage's `AccessDenied` (inner status 403) with a message that starts with a code: `not_owner`, `bad_name`,
  `not_employer`, `folder_closed`, `moderator_block`, `slot_taken`, `too_many_files`, `rate_limit`. Only the files
  uploaded after the last decision (`decided_at`) count for a request: older ones were covered by that decision, are
  due at it, and nobody but the clean-up reaches them. The uploader can insert, and select and delete the files
  that count, in their own folder while it is open (no row, `unverified`, `rejected`, `verified`, or `pending`
  after a rename). A moderator can select (list, sign) and delete in someone else's folder only through
  `private.moderator_may_open(folder, uploaded_at)`: they have a `view` log row for it from the last 5 minutes,
  made after the waiting request was sent (or after the rename), while that request is a private person's and the
  folder holds both `document` and `selfie` (written by `rpc/mod_open_document`); or their own decision row from the
  last 15 minutes on a private person's request, and the file went up before that decision. A moderator who isn't
  an admin gets neither while the folder's owner may be under 18, hasn't confirmed being 18 or over, or is too close
  to them (`private.possibly_minor`, `private.employer_unconfirmed`, `private.mod_conflict`). Files that were never
  sent (also those left in the folder when a company request was sent instead), a renamed person's files until both
  the ID photo and the selfie are there, and the moderator's own folder are out of reach; a root listing shows only
  the folders in reach. The window bounds when a moderator can list, sign or delete through Storage, not what they
  can keep: a link lasts as long as it was asked for (the moderator page asks for 60 seconds) but only until that
  file is deleted (a later upload never has the same path), and anything opened can be saved. A moderator can't
  upload into their own folder for 15 minutes after a look or a decision on a private person's request
  (`moderator_block`), so a Storage copy can't put someone else's file there. No update policy, so no `x-upsert`.
- The bucket refuses declared types other than JPEG, PNG and PDF (415), but it stores whatever bytes come with an
  allowed type. The check of the first bytes is client-side only (`core/fileCheck.js` before upload, and the
  moderator page types every file it fetches by its bytes), so any future viewer must sniff the bytes too.
- Moderators decide through `rpc/mod_decide_verification` (section 4). The decision is recorded first; the files
  are deleted after it, through the Storage API (never a SQL delete), by the moderator page and then
  `rpc/mod_documents_deleted`, which sets `documents_deleted_at`. A daily database job (pg_cron 03:17 UTC, pg_net
  with a service key in Vault) closes requests nobody decided within 30 days (`rejected`, `rejected_by =
  'expired'`) and deletes every file that is due: files a decision covered (uploaded before `decided_at`, whatever
  the state now); files of a user with no waiting request, or whose waiting request is a company's, a day after
  upload; during the re-check after a rename, files a day after upload until the ID photo and the selfie are both
  there; files of a deleted account, a day after upload or at the deletion if later; any file after 30 days. `.github/workflows/id-documents.yml` runs the same steps as a backup.

### applications
`id`, `job_id`, `worker_id` (default uid), `cover_message` (<=2000), `status`
(`pending|accepted|rejected|in_progress|completed|withdrawn|cancelled`), `hours` numeric(6,2) (0 < h <= 1000, null),
`created_at`, `updated_at`, `shortlisted_at` timestamptz (null), `worker_confirmed_at` timestamptz (null),
`cancel_reason` text (null, 1..150), `cancelled_by` (`worker|employer`, null; server).
Unique (job_id, worker_id).
- U select: worker or the job's employer. U insert: `worker_id = uid`, status pending, role worker, job open
  for viewer (open, not hidden, age OK, not own, not blocked) — else 403 RLS. Insert with hours -> 403.
- U update by either party; state machine (403 otherwise):
  - worker: pending|accepted -> withdrawn; withdrawn -> pending (re-apply, only if job still open for them,
    else "this job is no longer accepting applications"); in_progress -> cancelled; cover_message editable while
    pending or when re-applying.
  - employer: pending -> accepted|in_progress|completed|rejected; accepted -> in_progress|completed|rejected;
    in_progress -> completed|cancelled (forward jumps allowed; the app moves one step at a time).
  - `hours` only set by employer in the same update that moves to completed; never changed after.
  - Same status again = no-op.
- Extra refusals on status -> accepted / in_progress / (pending -> completed):
  under job's min_age -> 403 "this worker is under the job's minimum age of N";
  block either way -> 403 `hint: blocked`; hidden job -> 403 `hint: job_hidden`.
  accepted|in_progress -> completed is still allowed on a hidden job.
- `shortlisted_at`: only the job's employer, only while pending, not on a hidden job (403 `hint: job_hidden`);
  anyone else, or another status -> 403. Send any timestamp to shortlist (the server stores its own time, or
  keeps the stored one) and `null` to remove. Cleared by the server whenever the status leaves pending
  (accepted, rejected, withdrawn, ...), so a re-applied application starts off the shortlist. The worker is told
  once per application, ever (see 6). A client insert stores null in `shortlisted_at` and `worker_confirmed_at`.
- `worker_confirmed_at`: set only by `rpc/confirm_completed` (see 4); any PATCH changing it -> 403, the stored
  value sent again is fine. Never cleared. The employer's review of the worker waits for it (see reviews).
- **No work before the job's first day** (`20261224200000_review_safety.sql`): a client's move to `in_progress`
  or `completed` while `jobs.start_date` is after today in Prague -> 403 `hint: before_start` (message names the
  date). A job without a `start_date` (flexible, a weekly one without a first day, an older job) is as before.
  Accepting, rejecting and withdrawing are not held to the date.
- **Cancelling work under way** (same migration): either side PATCHes `status: 'cancelled'` from `in_progress`
  (from any other status -> 403), optionally with `cancel_reason` in the same PATCH (spaces and line breaks
  folded, empty -> null, over 150 characters -> 400 `hint: reason_long`). The server sets `cancelled_by`
  (`worker` or `employer`; a client's value is ignored). Final: no status leaves `cancelled`, no `transactions`
  row, no reviews (`can_review` needs `completed`), `rpc/confirm_completed` -> `not_completed`. `cancel_reason`
  can't be written at any other time (403), and an insert stores null in both. The reason is a message to the
  other side, so with one the cancel is refused, 403 `hint: reason_refused`, where the two can't write to each
  other: a block either way, or `private.contact_refusal` (an adult limited after reports writing to someone
  under 18); the same cancel without a reason goes through. The other side is told (see 6). A job whose only
  started work was cancelled can be deleted again (`job_deletable` counts `in_progress` and `completed`).
- On completed: `transactions` row (amount = rate x hours for hourly with hours, else payment).
- Notifications: see 6.
- Rate limit `application` on new rows (429 `rate_limit`, `details: application`): 30 per 24 h for a new account,
  100 for an established one. Reopening a withdrawn application (withdrawn -> pending) counts too, and works twice
  per application; the third -> 403 `hint: reopen_limit` (`20261228000300_integrity.sql`).

### transactions (U select only, rows from trigger)
`id, application_id (unique), amount numeric(12,2), completed_at, created_at, updated_at`. Visible to the
worker or employer of the application.

### conversations
`id`, `user_a`, `user_b` (**must have user_a < user_b**), `job_id` (nullable), `last_message_at` (server bumps),
`minor_adult` bool (server-only, recomputed on every change and on any birth-year change), timestamps,
`former_job_id` (server-only: the job a kept chat was about, since deleted; a client setting or changing it -> 403).
Unique (user_a, user_b, job_id) NULLS NOT DISTINCT among rows with `former_job_id` null -> one general chat per
pair + one per job; look the general chat up with `job_id=is.null&former_job_id=is.null`. A new row's `job_id`
must be a job of user_a or user_b (else 403, no hint).
- U select/update: participants. U insert: participant and not blocked.
- Safety on insert (from client, new pair+job only; an existing row just conflicts -> 409):
  - caller counted as minor sender (worker whose oldest birth year says < 18) and not limited: only `conversation`
    limit counted, and a chat with someone who may be under 18 they have no chat with yet counts `minor_chat`
    (3 a day while the account is younger than 14 days, then 10; `private.minor_contact_settings`; over it 429
    `rate_limit`, `details: minor_chat`; `20261228000200_teen_friction.sql`). A limited one goes the way below
    (`restricted` toward someone under 18).
  - else: `contact_check` and `conversation` limits checked first (429 `rate_limit`); then someone the caller can't
    see (no such account, or someone who may be under 18 with no relationship to them, as for profiles) ->
    `unavailable`; then contact refusal (`restricted`, `minor_reply_needed`, `minor_contact`) -> **403, body `[]`,
    header X-Gigvanta-Refusal**, nothing inserted, counted under `contact_check` (a random id is no 409 any more);
    else counted under `conversation`.
  - `last_message_at` on a client insert is kept at or below now() (null stays null; a past value is kept);
    a client's change of it on update is ignored (`20261228000300_integrity.sql`).
- participants/job immutable (403); id `id_fixed`.

### messages
`id`, `conversation_id`, `sender_id` (default uid), `body` (1..4000), `read` bool, timestamps.
- U select: participants. U insert: `sender_id = uid`, participant, not blocked; a client's new message is
  always stored with `read = false` (`20261228000300_integrity.sql`). U update: participants, but only
  `read` may change, and only the recipient's change sticks (sender's is silently ignored).
- Insert safety (new id only): contact refusal for existing chats (`restricted`, `minor_reply_needed`,
  `teen_reply_needed`; never `minor_contact`) -> 403 raised error with `hint`; then `message` rate limit (429).
  `teen_reply_needed`: between two people under 18, the one who wrote first sends one message and waits for a
  reply; once both have written both write freely (`20261228000200_teen_friction.sql`).
- created_at: now (or X-Written-Ago, not for web), never before the conversation or the sender's last message.
- Insert bumps `last_message_at` and notifies the other side (`message`).

### reviews
`id, job_id, reviewer_id (default uid), target_id, rating 1..5, comment (<=1000 new rows), timestamps,
confirmed_job` bool (A and U select). `confirmed_job` is the server's: on insert it is whether the worker of that
job's completed application between the two had confirmed it (`rpc/confirm_completed`), whatever the client sends;
confirming later turns it on for the reviews the two wrote about that job. Show "Confirmed by both sides" when true.
`hidden` bool and `deleted` bool (A and U select; server, `20261224200000_review_safety.sql`): hidden after
reports (three reporters, or a moderator's Uphold; a Restore shows it again) / removed for good by an admin
(`rpc/admin_delete_review`; the row and its text stay for the moderators). A client's values are ignored (stored
false) and there is no update.
Unique (job_id, reviewer_id, target_id). No update. A select: only when both profiles are public and the review is
neither hidden nor deleted. U select: every review that is neither and whose reviewer and target are both shown
to the caller (an adult, someone related to them, themselves; `20261228000500_visibility_followups.sql`: a review
about or by someone who may be under 18 reads only for the two sides, people related to that person, and admins and
moderators), every one about the caller that is neither, plus the caller's own (as reviewer) whatever its flags, so
"Reviewed" still shows (a rating computed from this list counts only the reviews the caller may read;
`public_jobs` counts them all); **filter `hidden=is.false&deleted=is.false` in every list, average and
count** (the person a hidden or removed review is about never reads it: not by id, and not in `reviews_received`
of `rpc/export_my_data`). `public_jobs.employer_rating` / `employer_review_count` leave hidden and removed ones out for everyone.
U insert: as self, not self-review, only the two sides of a **completed** application for that job, not
across a block; **the employer only once the worker confirmed the job** (`applications.worker_confirmed_at`):
before that 403 `hint: not_confirmed`. The worker's review of the employer needs no confirmation. A `comment` from
an account limited toward the target (`private.contact_refusal` = `restricted`: an account limited after reports
or by an admin reviewing someone under 18) -> 403 `hint: comment_refused`; the stars alone go (20261227000000_safety_highs.sql).
Only for a review that would otherwise be saved; any other gets row-level security's 403 (no hint) whoever the target.
Re-push: `Prefer: resolution=ignore-duplicates` or treat 409 as done. Notifies target (`review`).
Reviews can be reported (`reports.target_kind = 'review'`, by anyone signed in, the person it is about too).

### saved_jobs (pair table)
PK (user_id, job_id); `deleted` toggles. U select/insert/update own. Upsert with
`on_conflict=user_id,job_id` + `resolution=merge-duplicates`. Key can't change (`id_fixed`).

### blocked_users (pair table)
PK (blocker_id, blocked_id), `deleted` (true = unblocked), check blocker<>blocked. U own rows only (the blocked
person can't see it). Effects: new block (or re-block) closes not-started applications between the two
(blocker's own -> withdrawn, the other's -> rejected) **without notifications**; blocks hide jobs/posts/comments
both ways, stop new messages, conversations, reviews, comment notifications, hiring. Unblock stamps
`blocks_changed_at` (blocker) / `unblocked_by_others_at` (blocked) in private_details (pull-again signal).
A client insert naming an id with no account answers 403 hint `unavailable` ("This person isn't available."),
never the foreign key's 409 (`20261228000700_existence_and_ratings.sql`).

### reports
`id`, `reporter_id` (default uid; nullable — set null when reporter deletes account), `target_kind`
(`job|user|message|post|comment|review`), `target_id`, `reason` (<=1000), `resolution` (`upheld|dismissed`, server),
`reviewed_at` (server), `former_reporter_id` (server), `own` bool (server), `created_at` (server), `updated_at`.
Unique (reporter_id, target_kind, target_id). U select own, insert own; no update.
- Re-push: `on_conflict=reporter_id,target_kind,target_id` + `resolution=ignore-duplicates`, or 409 = done.
- Rate limit `report` (429). A report on one's own content: accepted, `own=true`, closed at once (dismissed),
  counts for nothing.
- Effects: 3 distinct reporters (by email key, not owner, not dismissed) -> job/post/comment/review `hidden=true`
  (job: employer + pending/accepted applicants get `job_hidden`; a post, comment or review: nobody is told; a
  review's owner is its reviewer); reports on a user or their messages ->
  account restricted from messaging under-18s (`account_restricted` notification). Reporter's text snapshot
  kept for moderators. Reporters get `report_reviewed` when a moderator decides.
- App shows "already reported" from its own report rows (`reports_select_own`).

### notifications
`id, user_id, kind, title (<=200), body (<=500), link_id, actor_id (nullable, FK profiles on delete set null),
read, created_at, updated_at`. U select/update own; **only `read` may change** (403 otherwise). Created by
triggers only. Mark all read: `PATCH notifications?user_id=eq.<me>&read=eq.false {read:true}`.

### email_settings (owner only)
`user_id (PK, default uid, FK profiles on delete cascade), applications, messages, account` (each `on|off`,
default `on`), `created_at`, `updated_at` (both server-set). No row = all three groups `on` (emails are on by
default for everyone, under-18s included). U select own; insert own (`user_id, applications, messages, account`);
update own (`applications, messages, account`); A nothing. Save one group with
`POST email_settings?on_conflict=user_id` + `Prefer: resolution=merge-duplicates` and only that group in the body:
the other groups keep their value (`on` for a new row). Another value than `on|off` -> 400; writing
`created_at`/`updated_at` or another account's row -> 403. Deleted with the account.

### saved_searches (owner only)
`id` (PK, default random), `user_id` (default uid, FK profiles on delete cascade), `name` (at most 60 characters, not only spaces or line breaks, else 400/23514),
`filters` jsonb (default `{}`; the Find work address filters as `{key: text}`: at most 15 keys matching
`^[a-z]{1,20}$`, text values of at most 200 characters, else 400/23514 `hint: bad_filters`; any writer), `alert`
(`off|daily`, default `off`), `last_seen_at` (a client's value is replaced by `now()`; send any value when the
search is opened), `last_alert_at` (server only; a client's value is ignored; a client's change of `alert` from `off`
to `daily`, or a client's change of `last_seen_at` while it is 90 days old or older and `alert` is `daily`, moves it to
`now()`, never back), `created_at`, `updated_at` (server).
U select/insert/update/delete own; A nothing. At most 10 per person: the 11th insert -> 403 `too_many_searches`
(counted under a per-person lock). `id`/`user_id` can't change (`id_fixed`). Real deletes. Part of
`export_my_data`; deleted with the account. `alert: 'daily'` (the owner PATCHes it) asks for the daily alert email
(§6, *Alert emails*); it pauses while `last_seen_at` is 90 days old or older and goes on once the search is opened.

### posts / post_comments / post_likes (community)
- posts: `id, author_id (default uid), body 1..1000, deleted, hidden (moderation), timestamps`.
- post_comments: `id, post_id, author_id, body 1..500, deleted, hidden, timestamps`; created_at >= post's. An account
  limited after reports commenting on the post of someone under 18, or changing the body of its comment there ->
  403 `hint: restricted` (deleting it still works; 20261227000000_safety_highs.sql). A new comment only on a post
  the caller may comment on; otherwise row-level security's 403, as before.
- post_likes: PK (post_id, user_id), `deleted` toggle.
- A select: non-deleted, non-hidden, author public (comments: also post visible); likes non-deleted.
  "Author public" means a profile anon can read: not private and not possibly under 18.
  A column grants: posts (id, author_id, body, deleted, hidden, created_at, updated_at); comments
  (id, post_id, author_id, body, deleted, hidden, created_at, updated_at); likes (post_id, deleted,
  created_at, updated_at; `user_id` no longer, since `20261224100000_minor_privacy.sql`).
- U select: posts: own always (incl. deleted/hidden), others' unless hidden or blocked either way. Comments: own
  always; others' unless hidden or blocked either way, and only while the post is visible to the caller (not
  deleted, not hidden, no block with its author: `private.post_visible`). Likes: own always; others' only while
  the post is visible to the caller (`20261228000300_integrity.sql`; before it, all). The post's author reads
  them under their own post also while it is hidden (`private.own_post`, `20261228000600_abuse_followups.sql`).
- Names of comment authors whose profile the caller can't read: `POST rpc/comment_authors {p_post}` (§4).
- U insert own; comment/like only on a visible post (not deleted, not hidden, not blocked). Insert with
  `deleted=true` -> 403. Soft delete scrubs body to `[deleted]`, final. author/post_id immutable, hidden kept.
- Rate limits `post`, `comment`. Comment notifies post author (`comment`), not self, not deleted post, not across a block.
- Hidden after 3 reporters; author still sees own hidden rows (flag).

### public_feed (view, security_invoker) — A and U select
`id, author_id, author_name, author_avatar_color, body, created_at, updated_at, like_count, comment_count`
(non-deleted, non-hidden posts; counts exclude deleted/hidden comments). `author_name` and `author_avatar_color`
come from `private.feed_author` (`20261228000100_profile_visibility.sql`): the display name ("First L." for a
private profile) and colour only, also when the author's profile row is hidden from the caller. The posts policies
still decide which posts are there (anon: none by anyone who may be under 18).

### Service-only (never from the web)
`rpc/set_listing_rules {p_checks_on, p_trusted_after, p_youth_review}` (service role only; test stacks turn the listing rules off
with it; production keeps them on). Tables `moderators`, `moderation_log` (RLS on, no client grants; moderators read the log through `rpc/mod_log`).
Views `moderation_queue`, `moderation_restrictions`; RPCs `moderation_resolve(p_target_kind, p_target_id,
p_decision 'restore'|'uphold', p_note)`, `moderation_reset_rate_limits(p_user)`, `verification_expire_stale()`
(the clean-up's housekeeping; returns how many requests expired), `verification_documents_to_purge()` (the
`id-documents` names due for deletion); everything in schema `private` (not exposed by the API), among it the
owner's email tools for the SQL editor: `private.email_switch(true|false)`, `private.email_send_test(address)`,
`private.email_health()`, `private.email_run()` (the minute job `gigvanta-email`) and
`private.email_housekeeping()` (the daily job `gigvanta-email-daily`); see `supabase/README.md`, *Email notifications*;
and `private.close_past_jobs()` (the nightly job `gigvanta-past-jobs`; returns how many jobs it closed).
`rpc/set_verification_open(p_open)` (service key, or `select public.set_verification_open(true);` in the SQL editor):
opens or closes employer verification on the server (requests and ID uploads), closed until the owner opens it.
Opening is refused (403, hint `verification_not_ready`, the message names what is missing) until the Vault secrets
`gigvanta_service_key` and `gigvanta_storage_url` exist and a moderator or admin can decide requests
(`20261229000300_verification_ready.sql`, `private.verification_missing()`); closing always works.

Support (`20261229000200_support.sql`; RLS on, no policies, no grants to anon or authenticated: only the RPCs in §4
and the service role reach them): `private.support_requests` (id, created_at, user_id (null when signed out; the request
and its replies are deleted with the account), email (a signed-out sender's), topic, message, lang, state `new`|`done`, bot_state
`signed_in`|`unchecked`|`pending`|`passed`|`failed`, bot_token (until sent), ip_hash, done_at, done_by),
`private.support_replies` (request_id, staff_id, body, created_at), `private.support_actions` (the log rows),
`private.support_anon_events` (signed-out sends, hashed, kept two days) and `private.support_settings` (one row: the
signed-out limits, the hashing key, the siteverify address). The minute job `gigvanta-support`
(`private.support_bot_run()`) checks the Turnstile tokens of signed-out requests when the Vault secret
`gigvanta_turnstile_secret` is set (`supabase/README.md`, item 48).

Marketing (`20261226000000_marketing.sql`; RLS on, no policies, no grants to anon or authenticated: the generator,
publisher and metrics workers use the service key, admins the `rpc/marketing_*` in §4):
- `marketing_settings`, one row (`id` 1): `automation_enabled` (false), `emergency_stop` (false; never both on:
  `marketing_settings_stop_holds`), `concepts_per_day` 0..10 (1), `variants_per_concept` 1..4 (2), `formats` a non-empty
  subset of `vertical, square, landscape, static-square, static-vertical` (`{vertical}`), `languages` of `cs, en`
  (`{cs,en}`), `ai_enabled` (false), `ai_monthly_budget_usd` numeric(8,2) 0..50 (0), `paid_ads_budget_czk` always 0
  (check constraint `marketing_settings_no_paid_ads`, for every role), `updated_at`, `updated_by`.
- `marketing_campaigns`: `id`, `name` 1..80, `objective` (`awareness, worker_signups, employer_signups, feature`),
  `audience` (`workers, employers, parents, all`), `languages`, `platforms` (subset of `tiktok, instagram, youtube,
  facebook`), `status` (`draft, active, paused, ended`), `utm_campaign` unique `^[a-z0-9-]{3,40}$`, `starts_on`,
  `ends_on` (not before the start), `notes` <= 2000, `created_at`, `created_by`.
- `marketing_ads`: `id`, `campaign_id` (set null when the campaign goes), `template` (`ad30, hire20, feature15,
  static`), `concept` (object, the generator's: `hook` {`id`, `source`, `facts`, `lines` [{`text`, `accent`}]},
  `lines` [{`slot`, `fact`, `text`, `accent`}], `facts_used` (the fact ids), `storyboard`, …), `lang`, `format`,
  `variant` (`^[A-Za-z0-9-]{1,16}$`, 'A'), `status` (`pending_review, approved, rejected, scheduled, published, failed,
  withdrawn`), `check_report`, `video_path` / `poster_path` (object keys `ads/<YYYY-MM-DD>/<name>.<mp4|jpg|png|srt>` in
  the `marketing` bucket), `caption` <= 2200, `hashtags` (<= 30), `link` (`^https://gigvanta\.eu(/|$)`), `platform`,
  `scheduled_for`, `published_at`, `post_id`, `post_url` (https), `error`, `created_at`, `created_by` ('generator'),
  `reviewed_by`, `reviewed_at`, `review_note` <= 500. A scheduled ad has a platform and a time. Trigger
  `marketing_ads_guard`, for every key: a new ad is `pending_review` with no reviewer; only an admin (in the RPCs)
  moves it pending_review -> approved/rejected, approved -> scheduled/withdrawn, scheduled -> approved (the emergency
  stop)/withdrawn, failed -> scheduled/withdrawn; anyone with the key may record scheduled -> published/failed; any
  other change of status is refused (403 `review_first` or `ad_state`).
- `marketing_accounts`: `platform` (the four, seeded `not_connected`), `handle` <= 100, `status` (`not_connected,
  connected, error`; the worker's), `last_checked_at`, `last_error`.
- `marketing_metrics`: `id`, `ad_id` (cascade), `platform`, `captured_at`, `views`, `likes`, `comments`, `shares`,
  `clicks` (null when the platform doesn't say), all >= 0.
- `marketing_events` (the log): `id`, `at`, `actor` (an admin, or null), `source` (`admin, generator, publisher,
  metrics, system`), `kind`, `ad_id`, `details`.
- `marketing_signups`: `day` (Prague), `utm_campaign`, `utm_source` (`^[a-z0-9-]{1,20}$`), `role` (`worker, employer,
  unknown`), `count`; primary key the first four. Written only by the trigger `marketing_attribution` on
  `auth.users` (before insert, and before an update of `raw_user_meta_data`): a new account whose sign-up details
  (`data`) have a `utm_campaign` naming a campaign, or `organic-YYYY-MM` of this or last month in Prague (a post
  without a campaign; 20261227200000_marketing_organic.sql), counts one; `utm_source` that doesn't match is `unknown`; the role
  is the sign-up's. Both keys are then removed from the details. Auth also copies the sign-up details into the
  account's email identity (`auth.identities.identity_data`) and writes that copy again later (it merges
  `email_verified` in on confirmation): the trigger `marketing_attribution` on `auth.identities` (before insert, and
  before an update of `identity_data`) removes both keys there too, and changes nothing else. So no account keeps
  them; nothing stores who signed up from which link. A bad value is ignored, never refused.
- `marketing_spend`: `id`, `at`, `kind` (`ai`), `usd` numeric(10,4) >= 0, `details` (model, tokens). One row per
  Claude API call the generator makes.
- Storage bucket `marketing`: private, 60 MB, `video/mp4, image/jpeg, image/png, text/plain`. Only the service key
  writes; admins download (`GET /storage/v1/object/authenticated/marketing/<key>` with their own token; policy
  `marketing_select_admin`, `public.am_i_admin()`, i.e. `private.is_admin(auth.uid())`); everyone else gets 400/404.

---------------------------------------------------------------------------------------------------------

## 4. RPCs callable by authenticated (and the anon ones)

| RPC | Returns / raises |
|---|---|
| `POST rpc/contact_check {p_other uuid}` (volatile) | `{"refusal": null | "minor_contact" | "minor_reply_needed" | "restricted" | "adult_unconfirmed" | "unavailable"}`. `unavailable` (`20261228000200_teen_friction.sql`): about someone new the caller can't see (no such account, or someone who may be under 18 with no relationship to the caller), counted like any other answer about someone new; a random id and a hidden young person get the same answer. Also `unavailable` in a chat they already have when a
block either way hides that person (`20261228000500_visibility_followups.sql`). Not signed in -> 42501. Caller a minor sender who isn't limited -> always null, not counted (a limited one goes the way below and can hear `restricted` toward someone under 18). Existing general chat with them -> refusal for sending a message (not counted). Only a job chat with them -> checks `contact_check` + `conversation` limits without counting (429 `rate_limit` possible) and answers. Otherwise counts one `contact_check` (429 over limit). App: on 429 shows "You're starting a lot of chats in a short time. Wait a little and try again." unless it already has the general chat. |
| `POST rpc/delete_my_account {p_password}` | JSON string: `"deleted"`, `"wrong_password"`, `"too_many_attempts"` (5 wrong in 15 min; slow on purpose), `"password_changed_recently"` (within 1 day of any password change). App wording: "That password isn't right." / "Too many wrong passwords. Wait 15 minutes, then try again." / "Your password was changed less than a day ago. To keep your account safe, it can be deleted a day after that change. Try again tomorrow." / "Your account and everything in it has been deleted." Then sign out locally. Other people's notifications from the person say "Former member". Reported content, reports filed, adult–minor chats kept one year for moderators. The listing reviews of the account's jobs (`private.job_reviews`, but a reported job's) and the support requests it sent, signed in or signed out from its address, are deleted with it, except a safety request nobody has marked done: it stays without the account, for admins only, and goes a year after it is done (`20261229000600_review_followups.sql` §12). |
| `POST rpc/export_my_data {}` | One JSON object: `format: "gigvanta-export-1"`, `exported_at`, `account` {id, email, new_email, created_at, last_sign_in_at}, `profile`, `private_details`, `jobs`, `applications`, `conversations`, `messages`, `reviews_written`, `reviews_received` (without the ones hidden after reports or removed by a moderator), `transactions`, `saved_jobs`, `blocked_users`, `reports`, `posts`, `post_comments`, `post_likes`, `notifications`, `verification` (the own `employer_verifications` row without `decided_by`, or null), `email_settings` {applications, messages, account, updated_at} (`on, on, on, null` without a row), `emails` (each email sent to the account, oldest first: {group, item_count, state, created_at, sent_at}; never its address, subject or content), `saved_searches` (the own rows, oldest first), `support_requests` (the requests sent while signed in, oldest first: {id, created_at, topic, message, lang, state, done_at, replies: [{body, created_at}]}; never who replied). `profile_text_held` (the profile text a restriction holds, or null; on stacks with `20261228000100_profile_visibility.sql`, kept by `20261229000600_review_followups.sql`). |
| `POST rpc/email_unsubscribe {p_token, p_group}` (**anon and authenticated**) | The stop link in an email (`#/email-off?t=<token>&g=<group>`): turns `p_group` (`applications`, `messages`, `account`, `alerts` = the alert email of every saved search, which become `alert: 'off'`, or `all` = all four) off for the account the token was made for, without signing in. Always `{"group": p_group}`, also for an account that no longer exists (nothing is written then). 400 hint `bad_group` (22023) for another or a missing group; 403 hint `bad_link` (PT403) for a token that isn't valid. The token (44 characters, base64url) is signed by the server and names no account to the page. |
| `POST rpc/confirm_completed {p_application}` | JSON string `"confirmed"`: the worker says a completed job happened. Sets `applications.worker_confirmed_at` (once; again -> `"confirmed"`, the first time kept) and `confirmed_job` on the reviews between that worker and the employer for that job. 403 hints `not_yours` (not the caller's application, or none), `not_completed` (status isn't `completed`). |
| `POST rpc/confirm_birth_year {p_birth_year int}` | JSON string `"confirmed"`: an employer without a birth year (accounts from before `20261224100000_minor_privacy.sql`) gives one, once, 18 or over. 403 hints `not_employer`, `birth_year_set` (the account has a year; also a new employer), `employer_under_18`; 400 `bad_year` (not 1900..this Prague year, or null). Until then the employer can't open a job or start a chat with someone under 18 (`adult_unconfirmed`, §5). The only way to give the missing year: a PATCH of `private_details.birth_year` from null by an employer is 403 `adult_unconfirmed`. |
| `POST rpc/profile_completed_jobs {p_user uuid}` (**anon and authenticated**) | int or null: the completed jobs on a profile (a worker's completed applications; an employer's: the completed applications on their jobs), counted by the server, the same for every viewer. Signed out: null unless anon can read the profile (public, not possibly under 18). null for an unknown id. |
| `POST rpc/viewer_max_age {}` | int: workers with birth year -> `prague_year - birth_year - 1`; everyone else 999 (employers see 18+ jobs but can't apply). |
| `POST rpc/is_blocked {a, b}` | bool, only answers for pairs including the caller (else false). |
| `POST rpc/request_verification {p_kind 'company'\|'person', p_company_name, p_ico, p_business_email, p_website, p_legal_name}` | JSON string, the new state (`"pending"`, or the current `"pending"`/`"verified"` when the same details are sent again, not counted). 403 hints `not_employer`, `verification_closed` (the owner hasn't opened verification on the server), `bad_ico`, `under_18`, `documents_missing`; 429 `rate_limit` (kind `verification`, 3 a day); 400 for an unknown kind or a bad website. New details from a verified employer clear the badge. |
| `POST rpc/verification_is_open {}` (**anon and authenticated**) | bool: whether employer verification is open on the server (`20261229000300_verification_ready.sql`). The website follows it (`config.js` `verificationOpen()`, with `VERIFICATION_OPEN` as the answer when it can't ask). |
| `POST rpc/am_i_moderator {}` | bool: the caller is in `public.moderators`. Never refused for a signed-in account. Every `mod_*` function and the `id-documents` storage policy ask `private.is_moderator`, which is false while the moderator's own account has any open restriction (`private.account_restrictions`: `private.is_restricted`, one that only reports made too), is suspended or may be under 18: such a moderator gets 403 `not_moderator` everywhere, the verification queue, the ID documents, the reports, support and the log included; an admin stays an admin (`20261229000600_review_followups.sql`). The reports go to other moderators; restoring the account (`mod_resolve_report` `restore`) lifts the restriction and the rights come back. |
| `POST rpc/mod_report_queue {}` | Moderators only (else 403 hint `not_moderator`). JSON array of `moderation_queue` rows (`target_kind, target_id, reporters, first_reported, last_reported, reasons, acted_on, account_id, content, reported_versions, about_id`), most recently reported first, at most 500, each with `own_case` bool (the item or account is the caller's own; a review also when it is about the caller). A moderator's queue leaves out such rows; an admin's keeps them, marked (`20261228000000_staff_checks.sql`). A moderator's queue also leaves out an item whose owner, whose review subject or any of whose open reporters is too close to them (`private.mod_conflict`: blocked either way, reported either way, dealing with each other; `20261229000600_review_followups.sql` §13). A moderator whose year of birth says they may be under 18, or who has no year of birth (`20261228000700_existence_and_ratings.sql`), has no moderator rights (every `mod_*` call 403 `not_moderator`, `am_i_moderator` false), as a suspended one. A reported review: `target_kind` `review`, `content` `"<stars>/5"` and the comment on the next line, `account_id` its reviewer, `about_id` the person it is about (null for every other kind), `acted_on` true while hidden or removed. |
| `POST rpc/mod_resolve_report {p_target_kind, p_target_id, p_decision 'restore'\|'uphold', p_note}` | Moderators only. Same effect as `moderation_resolve`, plus a `moderation_log` row (`action 'report'`). Returns nothing (204). The caller's own item or account -> 403 hint `own_case`; a bad decision or kind -> 400 (22023). `p_target_kind` `review`: Restore shows it again, Uphold hides it (or keeps it hidden); a review an admin removed stays removed; `own_case` also for a review about the caller, and for a moderator who isn't an admin when the owner, the person a review is about or any open reporter is too close to them (`private.mod_conflict`, `20261229000600_review_followups.sql` §13). |
| `POST rpc/comment_authors {p_post}` | Signed in. `[{id, display_name, avatar_color}]`: the authors of the comments the caller reads under that post (the comments policy decides), the display name ("First L." for a private profile) and colour only, also when their profile is hidden from the caller (`20261228000600_abuse_followups.sql`). |
| `POST rpc/notification_actors {p_ids}` | Signed in. `[{id, display_name, avatar_color}]` for those of `p_ids` who are `actor_id` of one of the caller's own notifications; name and colour only (same migration). |
| `POST rpc/my_blocked_people {}` | Signed in. `[{id, display_name, avatar_color, updated_at}]`: the people the caller blocked (not unblocked), newest first; name and colour only, given when any signed-in member may see the person or they have something to do with the caller (an application, their message in a chat, a review), also after the block hides their profile; otherwise null name and colour, as for a deleted account (`20261228000700_existence_and_ratings.sql`). |
| `POST rpc/profile_review_stats {p_user uuid}` (**anon and authenticated**) | `[{avg_rating numeric, review_count int}]`: a profile's rating (2 decimals, null with no reviews) and review count over every shown review (not hidden, not deleted, whoever wrote it), as `public_jobs` counts `employer_rating` / `employer_review_count`. `[]` for a profile the caller may not see (decided as for `profile_completed_jobs`) or an unknown id (same migration). |
| `POST rpc/mod_log {p_limit}` | Moderators only. JSON array of the newest log rows (1..200, default 50), newest first: `id, moderator_id, moderator_name, action ('report'\|'verification'\|'view'\|'admin'\|'listing'\|'support'), target_kind, target_id, decision, note, details, created_at`. An admin's row: `target_kind` `job`/`post`/`comment`/`user`, `decision` `edit`, `delete`, `restrict`, `lift`, `add_moderator` or `remove_moderator`; `details` names the item as it was then (`20261223000000_admin_followups.sql`): `{"title"}` for a job (an edit also `"fields"`, and the title as saved), `{"excerpt"}` for a post or comment (its first 80 characters), `{"name"}` for an account (`display_name`, masked for a private profile); never an email, birth year or message. Older admin rows: `{"fields"}` for an edit, else null. Other rows: null. A moderator's log (not an admin's) leaves out the rows about them: their account, their items, a review about them, their verification (`private.log_row_about`), a listing decision on their own job (`20261229000100_listing_review.sql`) and a support action on a request they may not open (`private.support_visible`: their own, one about them, one from someone they deal with; unless they acted on it themselves) or on a request since deleted (`20261229000200_support.sql`); nor the rows about someone too close to them (`private.mod_conflict`): a listing decision on their job, a verification decision on them, a decision on their account or an item of theirs (`private.log_row_person`; for a review, its subject too), `20261229000200_support.sql`; nor a verification row (a decision with its note, an ID opened) about someone who may be under 18 or hasn't confirmed being 18 or over (`private.possibly_minor`, `private.employer_unconfirmed`), nor a listing decision on such an employer's job. |
| `POST rpc/mod_verification_queue {}` | Moderators only. `{"requests": [...], "overdue_documents": n}`. `requests`: pending rows except the caller's own (and, for a moderator who isn't an admin, those of someone too close to them: `private.mod_conflict`, `20261229000600_review_followups.sql`), oldest `requested_at` first (at most 200), each `user_id, kind, company_name, ico, business_email, website, legal_name, name_changed_from, requested_at, display_name, full_name, birth_year, created_at` (the account's), `documents` (full object names, `<uid>/<slot>-<hex>.<ext>`, only those uploaded after the last decision, sorted; empty unless the request is a private person's and both `document` and `selfie` are there) and `waiting_for_documents` (a person without both `document` and `selfie`). `overdue_documents`: ID files more than a day past their deletion date; not 0 means the clean-up isn't running. |
| `POST rpc/my_listing_change_rechecked {p_job}` | Signed in. bool: whether a bigger change to this approved job of the caller sends it back to a moderator (`private.listing_reheld`: none of the employer's other approved listings is on Gigvanta, the review is on), or the job is open to people under 18 (any change to its words, schedule or age sends it back: `private.listing_youth_review`); false for anyone else's job. Edit job shows a note when true (`20261229000600_review_followups.sql`). |
| `POST rpc/mod_listing_queue {}` | Moderators only (403 `not_moderator`). JSON array of the open jobs waiting for review (`review_state 'pending'`), at most 200, without the caller's own, hidden jobs (`hidden`), those of a suspended employer, those of an employer who hasn't confirmed being 18 or over (`private.employer_unconfirmed`; such listings are taken out of review at once anyway, `private.withdraw_unconfirmed_listings`), or (for a moderator who isn't an admin) those of an employer too close to them (`private.mod_conflict`: either has blocked the other, either reported the other or their content, or they deal with each other; also left out of `queue_total`), taken in turn from each employer (each one's oldest first, then each one's next; `20261229000600_review_followups.sql`): `id, title, description, category, location, payment_type, payment, duration, duration_kind, remote, skills, min_age, experience_level, schedule_kind, start_date, end_date, weekdays, start_time, end_time, created_at, updated_at, resubmitted` (changed after a decline), and the employer: `employer_id, employer_name, employer_created_at` (the account's), `employer_verification` (the badge), `verification_state, verification_kind, company_name, ico, full_name` (their verification request, if any), `other_jobs` (count), `suspended, restricted` (bools), `version` (an md5 of what the moderator reads, to send back to `mod_decide_listing`; `20261229000400_listing_support_checks.sql`), `youth` (bool: `min_age` under 18; every such job waits for a moderator whoever posts it, and the page lists the youth rules to check: no work 22:00-06:00, shifts at most 8 h, at most 40 h in 7 days), `youth_details` (bool: also "Schedule details" in the employer's own words; `20261229000600_review_followups.sql`), `queue_total` (how many such jobs wait in all, the same on every row, so the page can say when more wait than it shows). `20261229000100_listing_review.sql`. |
| `POST rpc/mod_decide_listing {p_job, p_decision 'approve'\|'decline', p_reason, p_seen}` | Moderators only. JSON `{id, review_state}`. `p_seen` is the queue row's `version`: a job changed since (or no `p_seen`) -> 400 `listing_changed`, and the website draws the card again. Approve: the job goes live (`listed_at` now); when that makes the employer trusted, their other open listings waiting for review that nobody reviewed and that were never public go live too, each with a notice but no log row in the moderator's name (a listing a change sent back waits for a moderator; `20261229000600_review_followups.sql`). Decline: `review_reason` = the reason (1..500 characters after trimming, else 400 `reason_needed`), only the employer sees it. 400 `bad_decision` (another decision), 400 `not_pending` (not waiting, or no such job, or one the queue leaves out: hidden after reports, a suspended employer's, an employer's who hasn't confirmed being 18 or over (for an admin too), not open; the approval that makes the employer trusted doesn't put those live either), 403 `own_case` (the caller's own job, or for a moderator who isn't an admin an employer too close to them, `private.mod_conflict`). Each decision: a row in the log (`rpc/mod_log`: `action 'listing'`, `target_kind 'job'`, `decision 'approve'\|'decline'`, `note` the reason, `details {"title", "deleted"}`; kept in `private.job_reviews`, not `moderation_log`; when the job is deleted, or the account with it, the title and the reason are cleared and `deleted` is true, unless the job was reported: then they go a year after the decision, `20261229000600_review_followups.sql`) and a `listing_review` notification to the employer (§6). |
| `POST rpc/submit_support_request {p_topic, p_message, p_email, p_captcha, p_lang, p_website}` (**anon and authenticated**) | Help and support (`#/support`). `p_topic` `account`\|`privacy`\|`safety`\|`verification`\|`other` (400 `support_topic`); `p_message` 20..4000 characters after trimming (400 `support_message_short` / `support_message_long`). Signed in: the request is the account's (`p_email` ignored), rate kind `support` (§7); returns `{ok: true, id}`. Signed out: `p_email` an address to answer to (400 `support_email`); `p_captcha` the Turnstile token, required (400 `support_bot_check`) once the owner has set the Vault secret `gigvanta_turnstile_secret`; at most 3 an hour from one network address (`cf-connecting-ip`, else the last `x-forwarded-for` address) and 3 a day for one email address (429 `rate_limit`, `details` `support`); 30 an hour from everyone signed out, counting only requests whose bot check passed or wasn't done, and 300 an hour still waiting for the check (429 `support_busy`, `details` `support`: the website shows `rpc/suspension_contact` to write to); signed in, accounts less than a day old send at most 20 `safety` requests an hour from one network address (`support_settings.new_safety_per_hour`; 429 `support_busy`, `20261229000600_review_followups.sql`), and accounts that may be under 18 at most 60 (3 times that, counted apart); only an application to a job a moderator approved (either side) or a chat in which an account over a day old has written lets one through; `p_website` is a hidden field: when filled, `{ok: true}` and nothing is kept. Returns `{ok: true}`. |
| `POST rpc/my_application_jobs {}` | Signed in. JSON array of the jobs the caller applied to (any status of the application) that aren't approved now (back in review after an edit, or declined), which `jobs` no longer lets them read: as they were last approved (`private.job_approved`: a moderator's copy, or the version that was public when a trusted employer's change sent the job back, `private.listing_keep_shown`; `approved_copy` true), else as they are (no title, description or schedule details for someone who may be under 18), with the job's own `status`, `under_review: true`. Not when either has blocked the other. The website's My applications and job page fall back to it (`20261229000600_review_followups.sql` §14). |
| `POST rpc/my_support_requests {}` | Signed in (else 42501). JSON array of the caller's requests, newest first, at most 50: `id, created_at, topic, message, state ('new'\|'done'), replies [{body, created_at}]` (oldest first; never who wrote them). |
| `POST rpc/mod_support_queue {p_state, p_offset}` | Moderators only (403 `not_moderator`). JSON array, `p_state` `new` (default; `safety` first, then `privacy`, then the rest, oldest first within each, `20261229000500_review_hold_fixes.sql`; within each topic, requests from accounts less than a day old when they sent them come after the others, newest first, those that may be under 18 before the other new ones, `20261229000600_review_followups.sql`) or `done` (newest first), at most 200 from `p_offset` on (default 0), each row with `queue_total` (all the requests in that state the caller may open). Admins: every request but their own and those waiting for or failing the bot check. A moderator who isn't an admin: only requests that aren't about `safety`, sent signed in by an account that is 18 or over (`private.possibly_minor` false), never one whose sender has blocked them or was blocked by them, or has reported them (their account or an item of theirs), nor one from anyone they deal with (an application, a review or a chat between them), nor one whose message names them (their full name, else their display name without its place, as first and last name together, either way round, Czech case endings on both; or their company's whole name without its legal form, its words with case endings too; accents and case aside; one word alone never, `private.support_names_staff`). Every safety request, everything from someone who may be under 18, every signed-out request and a signed-in request whose account is gone go to admins only (`private.support_visible`, `20261229000200_support.sql`; reply and done refuse the others with `not_found`). A moderator whose account has any open restriction, is suspended or may be under 18 is no moderator (`private.is_moderator`). Fields: `id, created_at, topic, message, lang, state, done_at, bot_state ('signed_in'\|'passed'\|'unchecked'), signed_in, user_id, display_name, role, account_created_at, email` (only to an admin: a signed-out sender's, or a suspended account's), `suspended` (the sender's account is suspended), `possible_minor` (the sender's account, or for a signed-out request the account with its email address, may be under 18: no names or message text in the reply), `replies [{body, created_at, staff_name}]`. |
| `POST rpc/mod_support_reply {p_request, p_body}` | Moderators only, for a request they see (else 400 `not_found`). JSON `{id, replied: true, by_email}`. 1..4000 characters (400 `support_reply_empty` / `support_message_long`); 403 `own_case`; 400 `support_no_account` when the sender wasn't signed in or the account is gone (only admins see a signed-out request, and answer it by email from Gigvanta's shared support mailbox); 429 `support_reply_limit` after 3 replies to the request in the last hour or 5 in the last day, from all staff together; 400 `support_done` for a request marked done (reopen it first). The sender gets a `support` notice (§6). A suspended account can't sign in to read it: `by_email` `full` for an adult (title "Reply from Gigvanta support by email": the email carries the whole reply, even with account emails off), `admin_writes` for one that may be under 18 (title "Reply from Gigvanta support, an admin writes": the email has no text and says an admin will write to the account's address; the admin then does, from the shared mailbox), else null (`20261229000200_support.sql`). Logged (`rpc/mod_log`, action `support`, decision `reply`). |
| `POST rpc/mod_support_done {p_request, p_done}` | Moderators only, for a request they see (else 400 `not_found`); 403 `own_case`. `p_done` true (default): resolved; false: open again. JSON `{id, state}`. Logged (`done` / `reopen`). |
| `POST rpc/mod_open_document {p_user}` | Moderators only. Call before listing or signing someone's files: writes a `moderation_log` row (`action 'view'`, `target_kind 'verification'`, `decision 'opened'`), which opens that folder to this moderator in Storage for 5 minutes, for this request only. 204. Hints `own_case` (own folder, or someone too close to a moderator who isn't an admin), `not_pending` (no waiting request, or, for a moderator who isn't an admin, someone who may be under 18 or hasn't confirmed being 18 or over), `no_documents` (a company's request, or a person's folder without both `document` and `selfie`). |
| `POST rpc/mod_decide_verification {p_user, p_decision 'verify'\|'reject', p_reason, p_legal_name, p_adult_confirmed, p_registered_name, p_link}` | Moderators only. JSON string, the new state (`"verified"`/`"rejected"`). A company's approval needs `p_link` `business_email` (the moderator wrote to the request's business email and the person answered from it; 403 `company_email_not_business` when there is none or it is a free mailbox), else 403 `company_link_needed` (`databox` too: Gigvanta has no data box, `20261229000400_listing_support_checks.sql`); and `p_registered_name`, the name in the business register, 2..200 characters (403 `registered_name_needed`), which the badge shows (`verified_company_name`); the log row's `details` is `{link, registered_name}` (`20261229000400_listing_support_checks.sql`). Hints: `own_case`; `not_pending`; `reason_needed` (reject without a 1..500 character reason; person approval without `p_adult_confirmed` and `p_legal_name`); `name_mismatch` (legal name, lower-cased with spaces folded, isn't the account's full name); `documents_missing` (person folder lacks `document` or `selfie`). Bad decision -> 400 (22023). On success: row decided (person: `legal_name` as checked, spaces tidied, `adult_confirmed`), badge set on verify, a `verification` notification, a log row (`note` = the reason on reject). Files stay until deleted; the deciding moderator can list and delete them (the ones uploaded before the decision) in Storage for 15 minutes. |
| `POST rpc/mod_documents_deleted {p_user}` | Moderators only. After deleting the files: sets `documents_deleted_at`. 403 hint `documents_remain` while files from before the decision are left; nothing happens for a request that isn't decided. Hint `own_case` for the own row. |
| `POST rpc/am_i_admin {}` | bool: the caller is in `public.admins` (`20261222000000_admins.sql`). Every admin is a moderator too (`am_i_moderator` is true; every `mod_*` call answers them). Never refused for a signed-in account. |
| `POST rpc/admin_update_job {p_job, p_patch, p_reason}` | Admins only (everyone else, moderators too: 403 hint `not_admin`). `p_patch`: an object of the fields the employer's own save writes (`title, description, category, location, payment_type, payment, duration, duration_kind, experience_level, remote, skills, min_age, schedule_kind, start_date, end_date, weekdays, start_time, end_time`) plus `status` `'open'\|'closed'`; any other key or status, an empty object or not an object -> 400 `bad_patch`. `p_reason` optional, at most 200 characters after folding white space (400 `reason_long`). Only the fields whose value changes are written, in one UPDATE through every jobs trigger: `youth_hours`, `youth_hours_started`, `job_ended`, `bad_schedule`, `job_hidden_locked` (title/description of a hidden job), `repost`, the pay refusal by message (§5), a raised `min_age` closing applications and closing notifying applicants as for the employer. Returns the job row as saved (JSON). Changed nothing -> the row, nobody told, no log row. The change also goes into the job's last approved copy (`private.job_approved`), which its applicants are shown while a later change waits for review (`20261229000600_review_followups.sql`). Otherwise the employer gets `moderation` "Job edited by a moderator" (§6, emailed) and the log a row (`action 'admin'`, `decision 'edit'`, `note` the reason, `details {"fields": [...], "title": "<as saved>"}`). 403 `own_case` (the caller's own job), `draft_job` (a draft); 404 `not_found` (PT404). |
| `POST rpc/admin_delete_job {p_job, p_reason}` | Admins only. Deletes another employer's job where the employer's own delete would: 403 `work_under_way` with an `in_progress` or `completed` application or a review; 403 `job_hidden_locked` while hidden after reports; 403 `draft_job` for a draft; `own_case`; 404 `not_found`. Pending/accepted applicants get `job_removed` "Job removed by a moderator" (emailed, §6), the employer `moderation` "Job removed by a moderator" (emailed); log `decision 'delete'`, `details {"title"}`. 204. |
| `POST rpc/admin_delete_post {p_post, p_reason}` / `rpc/admin_delete_comment {p_comment, p_reason}` | Admins only. A soft delete as the author's (body `[deleted]`, final), also of a hidden post; the author gets `moderation` "Post removed by a moderator" / "Comment removed by a moderator" with the start of the text (comment: `link_id` = the post; emailed without it, §6); log `details {"excerpt"}`, the same start. `own_case`; 404 `not_found` when missing or deleted already. 204. |
| `POST rpc/admin_delete_review {p_review, p_reason}` | Admins only (`20261224200000_review_safety.sql`). Removes a review for good: `reviews.deleted = true` (the row and its text stay for the moderators; nobody but its reviewer reads it, and no list, average or count has it). The reviewer gets `moderation` "Review removed by a moderator" with the start of the comment, or `<stars>/5` when it has none (`link_id` null); log `target_kind 'review'`, `decision 'delete'`, `details {"excerpt"}`, the same text. 204. `own_case` for a review the caller wrote or one about them; 404 `not_found` (no such review, or removed already); 400 `reason_long`. A moderator's later Restore doesn't bring it back. |
| `POST rpc/admin_set_restricted {p_user, p_on, p_reason}` | Admins only. bool, whether the account is limited now. `true`: the account can't message anyone under 18 (`private.account_restrictions`, reason `moderator`, the same limit as three reporters or an uphold) and gets `account_restricted` "Messaging limited" with the moderator's wording (§6); `false`: lifted as a moderator's Restore of the account does (`moderation_resolve` 'user' 'restore'): the reports about the account and its messages dismissed (so the next one counts from one), the reporters of the open ones told (`report_reviewed`, "found no rule broken"), the account told nothing; the log gets `action 'report'` `decision 'restore'` (when reports counted) and then the admin's `lift`. Log rows' `details {"name"}` (removed when the account is deleted). Asking for the current state changes nothing (lifting an account that isn't limited closes no reports), except that `true` on an account limited by reports alone makes the limit the admin's (its profile text is then held, and the log gets `restrict`; `20261228000600_abuse_followups.sql`). 400 without `p_on`; `own_case`; 404 `not_found`. |
| `POST rpc/admin_list_moderators {}` | Admins only. `[{user_id, display_name, role, is_admin, note, created_at}]`, admins first, then moderators, longest first. |
| `POST rpc/admin_add_moderator {p_user}` | Admins only. JSON string `"added"`, `"already"`, or `"admin"` (an admin moderates already; nothing changes). 403 `moderator_minor` when the account's birth year says under 18; 403 `moderator_year_missing` when the account has no year of birth (`20261228000700_existence_and_ratings.sql`); 404 `not_found`. |
| `POST rpc/admin_remove_moderator {p_user}` | Admins only. `"removed"` or `"not_moderator"`. 403 `is_admin` for an admin (the owner removes admins in SQL). |
| `POST rpc/admin_find_users {p_query}` | Admins only. At most 20 accounts whose `display_name` contains the text (case and accents ignored; `%` and `_` are plain characters), or the one with that id: exact name first, then names starting with it. `[{id, display_name, role, created_at, is_moderator (in moderators), is_admin, restricted, suspended, suspended_until}]` (`suspended_until` null: until lifted, or not suspended); never an email, birth year or other private detail; a private profile is found only by its masked name. 400 `query_short` under 2 characters (after trimming). |
| `POST rpc/admin_suspend_account {p_user, p_reason, p_until}` | Admins only (`20261227100100_suspension.sql`; the owner can let moderators, never against a moderator). Suspends the account: banned at Auth (`p_until`, or for good) and signed out everywhere, its open jobs, visible posts and comments hidden (recorded; nothing deleted), logged (`admin` `suspend`, `details {name, suspension, until, hidden, signed_out}`), and it gets `account_suspended` "Account suspended" (§6). Returns `{user_id, suspended: true, reason, until, created_at, signed_out, hidden: {jobs, posts, comments}}`. `p_reason` required (400 `reason_required`, `reason_long` over 200); `p_until` an ISO timestamp in the future, at most 10 years away, or null (400 `bad_until`; never `infinity`); 403 `not_admin`, `own_case`, `is_admin` (an admin can't be suspended), `is_moderator`; 404 `not_found`; 409 `already_suspended`. A suspended moderator has no moderator rights until it ends (every `mod_*` call answers 403 `not_moderator`, and suspending answers `not_admin`), and while it lasts a moderator's `restore` of a report about something it hid leaves that item hidden until the lift. |
| `POST rpc/admin_lift_suspension {p_user, p_reason}` | Admins only. `{user_id, lifted: true, restored: {jobs, posts, comments}, kept_hidden, signed_in}` (what reports hid meanwhile stays hidden: `kept_hidden`), or `{user_id, lifted: false}` when the account isn't suspended. Logs `lift_suspension`; the account gets "Suspension lifted". `p_reason` optional (`reason_long`); 403 `not_admin`, `own_case`, and for a moderator (once moderators may suspend) `is_moderator` (a moderator's suspension) and `admin_suspension` (one an admin imposed); 404 `not_found`. |
| `POST rpc/admin_suspension {p_user}` | Admins only. `{user_id, display_name, role, is_admin, is_moderator, suspended, current: {id, reason, until, created_at, suspended_by, suspended_by_name, signed_out, hidden: {jobs, posts, comments}} or null, history: [{id, reason, until, created_at, lifted_at, lift_reason, ended: "open"\|"lifted"\|"ended"}] newest first}`. 404 `not_found`. |
| `POST rpc/admin_list_suspensions {}` | Admins only. `[{user_id, display_name, role, reason, until, created_at}]`, the accounts suspended now, newest first. |
| `POST rpc/my_suspension {}` | Any signed-in account: `{until, reason, contact}` while it is suspended, else `null`. |
| `POST rpc/suspension_contact {}` | Anon and signed in: the address a suspended person writes to (JSON string), or `null` until the owner sets it. For the sign-in screen after `user_banned`. |
| `POST rpc/marketing_overview {}` | Admins only (everyone else, moderators too: 403 `not_admin`; anon 401). `{settings, counts: {<status>: n} for the seven statuses, accounts: [the four, tiktok, instagram, youtube, facebook], events: [the newest 20, as in marketing_events_list], ai_spend_month_usd (marketing_spend this month in Prague), campaigns_active}`. |
| `POST rpc/marketing_list_ads {p_status, p_limit}` | Admins only. Ads newest first, `p_status` one status or null for all (400 `bad_status`), `p_limit` 1..200 (default 50): each the `marketing_ads` row plus `campaign_name`, `campaign_utm`. |
| `POST rpc/marketing_review {p_ad, p_decision 'approve'\|'reject', p_note}` | Admins only. The ad must be `pending_review` (403 `ad_not_pending`); sets the status, `reviewed_by`, `reviewed_at`, `review_note` (spaces folded, empty -> null, <= 500: 400 `note_long`). Logs `approved`/`rejected` (`details {"note"}`). Returns the ad as in list_ads. 400 `bad_decision`; 404 `not_found`. |
| `POST rpc/marketing_schedule {p_ad, p_platform, p_at}` | Admins only. An `approved`, `scheduled` (moved) or `failed` (tried again) ad (else 403 `ad_not_approved`) goes `scheduled` on `p_platform` (the four, else 400 `bad_platform`) at `p_at` (from 5 minutes ago up to 400 days ahead, else 400 `bad_time`); `error` cleared. Logs `scheduled` (`{"platform", "at"}`). Returns the ad. |
| `POST rpc/marketing_withdraw {p_ad}` | Admins only. `approved`, `scheduled` or `failed` -> `withdrawn` (final; else 403 `ad_not_withdrawable`). Logs `withdrawn` (`{"was"}`). Returns the ad. |
| `POST rpc/marketing_save_campaign {p}` | Admins only. JSON string, the campaign's id. `p` without `id` adds one (needs `name`, `objective`, `audience`, `utm_campaign`; `languages` default cs+en, `platforms` none, `status` draft); with `id` changes only the keys given. 400: `bad_campaign` (not an object, another key), `campaign_name` (1..80 after folding spaces), `campaign_objective`, `campaign_audience`, `campaign_languages` (non-empty subset of cs, en), `campaign_platforms`, `campaign_status`, `campaign_utm` (`^[a-z0-9-]{3,40}$`, and not starting with `organic-` unless the campaign already has it: those are posts' without a campaign, for the service key too), `campaign_dates` (YYYY-MM-DD, the end not before the start), `campaign_notes` (<= 2000); 403 `utm_locked` (changing the link name of a campaign that left draft); 404 `not_found`; 409 `utm_taken`. Logs `campaign_created`/`campaign_updated` (`{"campaign", "name", "utm_campaign"}`). |
| `POST rpc/marketing_list_campaigns {}` | Admins only. Campaigns newest first, each the row plus `ads` (how many) and `signups` (all counted under its link name, never an organic post's `organic-YYYY-MM`). |
| `POST rpc/marketing_update_settings {p}` | Admins only. Changes the keys given and returns the settings row. `automation_enabled`, `ai_enabled` booleans (400 `bad_switch`); `concepts_per_day` integer 0..10 (`bad_concepts`); `variants_per_concept` 1..4 (`bad_variants`); `formats` (`bad_formats`), `languages` (`bad_languages`), non-empty, kept in a fixed order without repeats; `ai_monthly_budget_usd` 0..50 in cents (`bad_ai_budget`); `paid_ads_budget_czk` only 0 (else 403 `paid_ads_off`); `emergency_stop` true stops as below, false while stopped 403 `stop_separate`; automation on while stopped 403 `emergency_stopped`; any other key 400 `bad_setting`. A change logs one `settings_updated` (`{"changed": {key: new value}}`); the same values log nothing. |
| `POST rpc/marketing_emergency_stop {p_on}` | Admins only. `{settings, unscheduled}`. On: `emergency_stop` true, `automation_enabled` false, every scheduled ad back to `approved` (each logged `unscheduled`), logged `emergency_stop_on`. Off: the stop lifted (`emergency_stop_off`), automation stays off. 400 `bad_switch` without `p_on`. |
| `POST rpc/marketing_events_list {p_limit}` | Admins only. The log newest first, 1..500 (default 100): `{id, at, actor, actor_name, source, kind, ad_id, details}`. |
| `POST rpc/marketing_analytics {p_days}` | Admins only. `p_days` 1..365 (default 30). `{days, since (the first Prague day), ads: [{ad_id, template, variant, lang, format, status, platform, campaign_id, campaign_name, published_at, post_url, captured_at, views, likes, comments, shares, clicks}] (the latest numbers of each ad whose numbers were captured since then, most viewed first), signups: [{day, utm_campaign, campaign_id, campaign_name, utm_source, role, count, organic, month}] (`organic` true for a post without a campaign, `organic-YYYY-MM`: then `month` is `YYYY-MM` and the campaign fields are null; else false and null), variants: [{template, variant, ads, views, likes, comments, shares, clicks}] (sums of those latest numbers)}`. |
| `POST rpc/marketing_set_account {p_platform, p_handle}` | Admins only. Sets the handle (trimmed; empty -> null; one line of at most 100 characters, else 400 `bad_handle`) of one of the four platforms (400 `bad_platform`); the status stays the worker's. Logs `account_handle`. Returns the account row. |

---------------------------------------------------------------------------------------------------------

## 5. Refusal hints: where raised, and the app's wording (SafetyService::refusalText)

| hint | Raised by | HTTP | App wording |
|---|---|---|---|
| `minor_contact` | conversation insert (header only), contact_check | 403 (`[]` body) / 200 JSON | "To keep young people safe, adults can only start a chat with someone under 18 who applied to one of their jobs or wrote to them first." |
| `minor_reply_needed` | conversation insert (header), message insert (raised), contact_check | 403 / 200 JSON | "Your year of birth was corrected, so you now count as an adult here. To keep young people safe, you can write to this person again once they write to you." |
| `restricted` | conversation insert (header), message insert to a minor (raised), contact_check; post_comments insert or body change on a minor's post (raised) | 403 / 200 JSON | "Several people reported this account, so it can't message anyone under 18 until a Gigvanta moderator has reviewed the reports."; on a comment (web `refusal.restricted_comment`): "Several people reported this account, so it can't comment on posts by anyone under 18 until a Gigvanta moderator has reviewed the reports." |
| `rate_limit` | posts, post_comments, reports, messages, conversations, applications inserts; contact_check | 429, `details` = kind | App (sync queue): "You're sending a lot in a short time. The rest waits here and goes out later, as the limit allows." Server message: "You're sending a lot in a short time. Wait a little and it will go through." (Web has no queue: use the server's wording.) |
| `contact_rate_limit` | app-side label for 429 from contact_check | 429 | "You're starting a lot of chats in a short time. Wait a little and try again." |
| `job_hidden` | application status -> accepted/in_progress/(pending->completed) on a hidden job; setting or clearing `shortlisted_at` on one | 403 | "This job was hidden after reports. Nobody can be hired for it until a moderator has reviewed it." |
| `minor_private` | profiles update to `private_profile = false` for a worker who may be under 18 (any writer; `20261228000100_profile_visibility.sql`) | 403 | Server: "People under 18 always have a private profile on Gigvanta." |
| `profile_text_locked` | profiles update of `bio`, `location`, `skills` or `experience` while a moderator's or admin's limit holds the text (same migration; `20261228000600_abuse_followups.sql`) | 403 | Server: "A Gigvanta moderator limited this account, so its profile text, location, skills and experience are hidden and can't be changed until the limit is lifted." |
| `teen_reply_needed` | message insert (raised) between two people under 18 before the other one has written (`20261228000200_teen_friction.sql`) | 403 | Server: "You can send one message to someone under 18 you haven't talked to before. Wait for their reply before you write again." |
| `unavailable` | conversation insert (header only), contact_check (200 JSON): someone new the caller can't see, or no such account (same migration; a young caller's new chat with no such account too, and a blocked_users insert naming no such account, as an error with this hint: `20261228000700_existence_and_ratings.sql`) | 403 (`[]` body) / 200 JSON | Server: "This person isn't available." |
| `no_back_to_draft` | jobs update of an open or closed job to `draft` (`20261228000300_integrity.sql`) | 403 | Server: "A published job can't go back to being a draft. You can close it instead." |
| `reopen_limit` | applications update withdrawn -> pending a third time for the same application (same migration) | 403 | Server: "You've applied again to this job twice already, so this application can't be reopened." |
| `job_hidden_locked` | edit title/description or delete a hidden job | 403 | "This job was hidden after reports. It can't be edited or deleted until a moderator has reviewed it, but you can close it." |
| `repost` | job insert / title-description change matching a hidden job's text | 403 | "A job with this title or description was hidden after reports, so it can't be posted again until a moderator has reviewed it." |
| `not_employer` | rpc/request_verification by a worker | 403 | (web) "Only employer accounts can be verified." |
| `verification_closed` | rpc/request_verification while verification is closed on the server (`20261224100000_minor_privacy.sql`) | 403 | (web) the "opens soon" text of `#/verification`. ID uploads are refused then too (Storage 403, message starting `uploads_closed`). |
| `verification_not_ready` | rpc/set_verification_open(true) (owner only: service key or SQL editor) while a Vault secret for deleting ID files or a moderator is missing | 403 | Owner only, never shown on the website: "verification can't open yet: missing …. See "Opening verification" in supabase/README.md." |
| `adult_unconfirmed` | job insert or status change to open (a new open job, a draft published, a closed job opened again) by an employer without a birth year or whose year says under 18; an application moved to `accepted` or `in_progress` on such an employer's job; a new chat (header), contact_check, with someone under 18 by such an employer when the two have no chat yet | 403 / 200 JSON | (web) "Employers on Gigvanta must be 18 or over. Confirm your year of birth in Settings first.", and the confirm card on Settings, My jobs and Post a job. Server: "Employers on Gigvanta must be 18 or over. Confirm your year of birth first, then publish the job." |
| `birth_year_set` / `employer_under_18` / `bad_year` | rpc/confirm_birth_year | 403 / 403 / 400 | (web) "Your year of birth is already saved." / "Employers on Gigvanta must be 18 or over." / "Enter the year you were born, e.g. 1990." |
| `bad_ico` | rpc/request_verification: company without a name or with an IČO failing its check digit | 403 | (web) "That IČO isn't valid. It has 8 digits; check it in the business register." |
| `under_18` | rpc/request_verification: a person whose birth year says under 18 | 403 | (web) "You need to be 18 or over to be verified as a private person." |
| `documents_missing` | rpc/request_verification: a person without `document` and `selfie` files uploaded since the last decision; rpc/mod_decide_verification approving such a person | 403 | (web) "Upload a photo of your ID and a selfie holding it first." |
| `not_moderator` | every `rpc/mod_*` for a non-moderator | 403 | (web) "Only Gigvanta moderators can do this." |
| `own_case` | `rpc/mod_*` on the caller's own report, verification, folder or listing; a moderator who isn't an admin on the listing, verification or folder of someone too close to them (blocked either way, reported either way, or dealing with them: `private.mod_conflict`) | 403 | (web) "You can't decide on your own verification, your own listing or reports about you. Another moderator has to." |
| `not_pending` | rpc/mod_decide_verification, rpc/mod_open_document without a waiting request; rpc/mod_decide_listing on a listing no longer waiting (400) | 403 | (web) "Someone already decided on this. Refresh the list." |
| `no_documents` | rpc/mod_open_document: a company's request, or a person's folder without both `document` and `selfie` | 403 | (web) "This request doesn't have both the photo of the ID and the selfie yet, so there is nothing to open. Refresh the list." |
| `reason_needed` | rpc/mod_decide_verification: reject without a reason; person approval without 18+ and legal name; rpc/mod_decide_listing: a decline without a reason (400) | 403 | (web) "Write a reason the employer will see." / "Confirm the person is 18 or over and enter their legal name as checked." |
| `name_mismatch` | rpc/mod_decide_verification: legal name isn't the account's full name | 403 | (web) "The legal name must match the name on the account. Reject with a reason if the ID shows another name." |
| `documents_remain` | rpc/mod_documents_deleted while files are left | 403 | (web) "The decision is saved, but the documents couldn't be deleted yet. They'll be deleted automatically within a day." |
| `bad_link` | rpc/email_unsubscribe: a token that isn't one the server signed (damaged, cut short, missing) | 403 | (web) the `#/email-off` page's "this link isn't valid" text. |
| `bad_group` | rpc/email_unsubscribe: a group other than `applications`, `messages`, `account`, `alerts`, `all` | 400 | (web) never sent: the page checks the group first. |
| `blocked` | application status -> accepted/in_progress across a block | 403 | "One of you has blocked the other, so this application can't go ahead." |
| `youth_hours` | job insert / change of `min_age`, schedule or `duration` on a job open to under-18s with night work, a shift over 8 h or over 40 h in 7 days (§3 jobs); for a flexible job, its schedule details (`duration`) naming more than 40 hours, more than 8 hours a day or a shift, the night or a time before 06:00 or after 22:00, or a span of clock times with minutes over the night or over 8 hours (`22:00-06:00`, `od 22:00 do 6:00`, `8:00-20:00`), or a day's length times the days in a week over 40 hours (`každý den 8 hodin`, `po-ne 7 hodin denně`, `6x týdně 8 hodin`, `8 hours a day, 7 days a week`; 5 days when none are named) (`private.listing_flexible_youth_problem`, `20261229000600_review_followups.sql`; whatever the listing checks' switch); the same read of the `title`, `description` and `skills` on insert and whenever they or `min_age` change, for a job open to under-18s only (each text only when it is new or changed; under 1.5 ms a text with fixed patterns, so 101 jobs go in one request well inside the 8 s statement timeout) | 403 | "Work between 22:00 and 06:00, shifts over 8 hours and over 40 hours a week are only for people 18 or over on Gigvanta. Set the minimum age to 18, or change the times." (the server's message; Czech: "Práce mezi 22:00 a 6:00, směny delší než 8 hodin a víc než 40 hodin týdně jsou na Gigvantě jen pro lidi od 18 let. Nastavte minimální věk 18, nebo změňte čas."). 1.0-1.2 show their generic "couldn't be published / saved"; 1.3 marks the end time in the job form with the English text first, and shows it if the server still refuses. |
| `youth_hours_started` | change of `min_age` or schedule on a job someone under 18 is working on (an `in_progress` application), whatever its `min_age`, to night work, a shift over 8 h or over 40 h in 7 days (§3 jobs) | 403 | "Someone under 18 is working on this job, so it can't ask for work between 22:00 and 06:00, shifts over 8 hours or over 40 hours a week. Change the times, or confirm completion first." (Czech: "Na této nabídce pracuje někdo mladší 18 let, proto tato nabídka nemůže obsahovat práci mezi 22:00 a 6:00, směny delší než 8 hodin ani víc než 40 hodin týdně. Změňte časy, nebo nejdřív potvrďte dokončení.") 1.0-1.2 show their generic "couldn't be saved"; 1.3 marks the end time in the job form with the English text first, and shows it if the server still refuses. |
| `job_ended` | job update setting `status` to open on a closed or draft job whose last day has passed (§3 jobs) | 403 | "This job's last day has passed. Change the dates before you open it again." (the server's message; Czech: "Poslední den této nabídky už uplynul. Než ji znovu otevřete, změňte termín."). 1.0 takes the server's version; 1.2 shows its generic "couldn't be saved"; 1.3 shows the English text and takes the server's version. |
| `bad_schedule` | job insert / schedule change breaking a schedule check (§3 jobs) | 400 (`23514`) | none in 1.0-1.2 (they send no schedule); web: the form's own checks come first, then a generic "couldn't be saved"; 1.3: the form's own checks come first, then "The dates or times of this job can't be saved. Check them and try again." |
| `job_title_short` | job opened (insert open, draft published) / title or description edit of an open or closed job (§3 jobs, listing rules) | 400 (`23514`) | "The title is too short. Use at least 8 characters and 2 words that say what the work is." (Czech: "Název je příliš krátký. Napište aspoň 8 znaků a 2 slova, která říkají, o jakou práci jde."). Web: the form's own check comes first (`post_job.err.titleShort` at Title); a refusal is shown at Title. 1.4 app: same text; 1.0-1.3 show their generic "couldn't be published / saved". |
| `job_description_short` | as `job_title_short` | 400 (`23514`) | "The description is too short. Write at least 120 letters and digits (spaces count, punctuation doesn't) and 20 words: the tasks, the place, who the job suits and what to bring." (Czech: "Popis je příliš krátký. Napište aspoň 120 písmen a číslic (mezery se počítají, interpunkce ne) a 20 slov: úkoly, místo, pro koho se práce hodí a co si vzít s sebou."). Shown at Description. |
| `job_description_repetitive` | as `job_title_short` | 400 (`23514`) | "The description repeats itself or the title. Describe the tasks, the place, who the job suits and what to bring." (Czech: "Popis opakuje sám sebe nebo název. Popište úkoly, místo, pro koho se práce hodí a co si vzít s sebou."). Shown at Description. |
| `job_schedule_incomplete` | job opened / schedule edit with no kind, no times for a dated kind, or Flexible without details (§3 jobs) | 400 (`23514`) | "Say when the work is: the date or the days with start and end times, or for a flexible job how much time it takes." (Czech: "Uveďte, kdy se pracuje: datum nebo dny s časem začátku a konce, nebo u práce kdykoli, kolik času zabere."). The server's own message also tells 1.0-1.2 users to update the app or post on gigvanta.eu. |
| `job_schedule_unrealistic` | job opened / schedule edit asking an adult for over 48 h in 7 days (§3 jobs); a flexible job for adults whose schedule details start with more than 48 hours (`20261229000600_review_followups.sql`) | 400 (`23514`) | "A job can ask for at most {hours} hours of work in any 7 days." (Czech: "Nabídka může požadovat nejvýš {hours} hodin práce za 7 dní."), `{hours}` 48. Shown at Ends. |
| `job_pay_unrealistic` | job opened / pay, pay type or schedule edit: hourly under the minimum wage of the job's last day or over 2,000 Kč, fixed over 200,000 Kč (§3 jobs) | 400 (`23514`) | "Check the pay: hourly pay must be at least the Czech minimum wage ({min} Kč an hour now) and at most {hourlyMax} Kč; a fixed pay at least the minimum wage for one shift (for a run of dates, for all its shifts; for a job with no set times, for its hours) and at most {fixedMax} Kč." (Czech: "Zkontrolujte odměnu: hodinová musí být aspoň česká minimální mzda (teď {min} Kč za hodinu) a nejvýš {hourlyMax} Kč, pevná aspoň minimální mzda za jednu směnu (u více termínů za všechny směny, u práce bez pevného času za její hodiny) a nejvýš {fixedMax} Kč."). Shown at Pay. The server's message names the exact rate and the day it came into force. |
| `listing_pending_limit` | job insert, or a job that becomes open and waiting for review (a published draft, a changed declined job), while the employer already has 3 open jobs waiting for review and isn't trusted (`20261229000600_review_followups.sql`) | 403 (`42501`) | "Three of your listings are already waiting for a Gigvanta moderator. Wait until they are checked, or save this one as a draft." Website: "Three of your jobs are already waiting for a Gigvanta moderator. Once they are checked you can publish more; until then, save this one as a draft." (Czech: "Tři vaše nabídky už čekají na kontrolu moderátorem Gigvanty. Až je zkontroluje, můžete zveřejnit další; do té doby si tuto uložte jako koncept."); the desktop app the website's English. A job insert also counts toward the rate limit `job` (10 an hour and 20 a day for an account under a day old, 20 and 50 after; 429 `rate_limit`, details `job`). |
| `job_under_review` | application update to `accepted`/`in_progress`, or to `completed` from `pending`/`accepted`, while the job's `review_state` isn't `approved` (`20261229000500_review_hold_fixes.sql`) | 403 (`42501`) | "This job is waiting for a moderator's review. You can accept applications and start work once it is approved." (Czech: "Nabídka čeká na kontrolu moderátorem. Přihlášky můžete přijímat a práci zahájit, až ji schválí."). 1.4 app: the same text; 1.2-1.3 show their generic sentence. |
| `listing_changed` | rpc/mod_decide_listing: the job changed since the moderator loaded it, or no `p_seen` | 400 (`22023`) | (web) "The employer changed this job while you were reading it. Here it is as it is now: read it again before you decide." The card is drawn again. |
| `company_link_needed` | rpc/mod_decide_verification approving a company without `p_link` `business_email` (`databox` is refused: `20261229000400_listing_support_checks.sql`) | 403 | (web) "Choose how you confirmed that this person acts for the company." |
| `company_email_not_business` | rpc/mod_decide_verification, `p_link 'business_email'`, but the request has no business email or one on a free mailbox | 403 | (web) "The request has no business email on the company's own domain, so the company can't be verified. Ask the person for an address on the company's domain, or to verify as a private person instead." |
| `registered_name_needed` | rpc/mod_decide_verification approving a company without the registered name (2..200 characters) | 403 | (web) "Enter the company's name as the business register (ARES) shows it." |
| `support_busy` | rpc/submit_support_request signed out: too many requests from everyone signed out this hour; signed in from an account less than a day old: too many `safety` requests from such accounts this hour | 429 (`PT429`, `details` `support`) | (web) "Many requests are arriving right now. Please try again in an hour, or write to us at {contact}." (without a contact address, the sentence ends after "an hour"). |
| `support_topic` | rpc/submit_support_request: no topic, or another one | 400 (`22023`) | (web) "Choose what your question is about." |
| `support_message_short` | rpc/submit_support_request: under 20 characters | 400 | (web) "Write at least 20 characters, so we know how to help." |
| `support_message_long` | rpc/submit_support_request, rpc/mod_support_reply: over 4000 characters | 400 | (web) "The message can be at most 4000 characters." |
| `support_email` | rpc/submit_support_request signed out: no usable email address | 400 | (web) "Enter an email address we can reply to." |
| `support_bot_check` | rpc/submit_support_request signed out, without a Turnstile token while the check is set up | 400 | (web) "Finish the check that you're not a bot, then send again." |
| `support_reply_empty` | rpc/mod_support_reply: an empty reply | 400 | (web) "Write the reply first." |
| `support_no_account` | rpc/mod_support_reply: the sender wasn't signed in, or the account is gone | 400 | (web) "This request was sent without an account, so it can't get a notice. Reply by email." |
| `support_reply_limit` | rpc/mod_support_reply: 3 replies to the request in the last hour, or 5 in the last day, already | 429 (`PT429`) | (web) "This request has had as many replies as it may for now (3 an hour, 5 a day). Please wait before you write again." |
| `support_done` | rpc/mod_support_reply: the request is marked done | 400 (`22023`) | (web) "This request is marked done. Mark it as new again before you reply." |
| `bad_availability` | private_details insert/update with an availability code other than `mon`..`sun` + `-am`/`-pm`/`-eve`, a null, a repeat or a nested list (§3 private_details) | 400 (`23514`) | none in 1.0-1.2 (they don't send it); web: the grid sends only valid codes, else a generic "couldn't be saved". |
| `bad_filters` | saved_searches insert/update with filters that aren't an object of at most 15 keys `a`-`z` (1-20 letters) with text values of at most 200 characters (§3 saved_searches) | 400 (`23514`) | none in 1.0-1.2 (they don't use it); web: "The search couldn't be saved. Please try again." (Czech: "Hledání se nepodařilo uložit. Zkuste to prosím znovu."); the website cuts each value at 200 characters and Find work's search box takes at most 200, so it doesn't send one. |
| `too_many_searches` | saved_searches insert when the person already has 10 (§3 saved_searches) | 403 | "You can keep up to 10 saved searches. Delete one first." (the server's message; Czech: "Uložit můžete nejvýš 10 hledání. Nejdřív jedno smažte.") |
| `not_yours` | rpc/confirm_completed on an application that isn't the caller's (as its worker), or none | 403 | (web) generic "couldn't be saved". |
| `not_completed` | rpc/confirm_completed before the employer marked the application completed | 403 | (web) generic "couldn't be saved". |
| `not_admin` | every `rpc/admin_*` for a non-admin (moderators too) | 403 | (web) "Only Gigvanta admins can do this." |
| `own_case` (admins) | `rpc/admin_*` on the caller's own job, post, comment or account | 403 | (web) the job page, Community and the Admin tab offer nothing there. |
| `work_under_way` | rpc/admin_delete_job: an `in_progress`/`completed` application or a review | 403 | (web) "Work on this job is under way or done, so it can't be deleted. You can close it instead." |
| `draft_job` | rpc/admin_update_job on a draft | 403 | (web) "A draft belongs to its employer until it is published." |
| `not_found` | `rpc/admin_*`: the job, post, comment or account is gone (or the post/comment deleted already) | 404 (`PT404`) | (web) "It isn't here any more. Refresh the page." |
| `bad_patch` | rpc/admin_update_job: not an object of the employer's fields, or a status other than open/closed | 400 | (web) never sent: the form sends only those; generic "couldn't be saved". |
| `reason_long` | `rpc/admin_*`: a reason over 200 characters | 400 (`22001`) | (web) "The reason can be at most 200 characters." (the fields stop at 200) |
| `moderator_minor` | rpc/admin_add_moderator: the account's birth year says under 18 (`20261228000000_staff_checks.sql`; server: "moderators must be 18 or over by their year of birth") | 403 | (web, app) "Moderators must be 18 or over." |
| `moderator_year_missing` | rpc/admin_add_moderator: the account has no year of birth (`20261228000700_existence_and_ratings.sql`; server: "moderators must have given their year of birth") | 403 | (web, app) "This account has no year of birth, and moderators must have given one. The account holder can add it, then try again." |
| `is_admin` | rpc/admin_remove_moderator on an admin | 403 | (web) "Admins can't be removed here. The site owner does that." |
| `query_short` | rpc/admin_find_users under 2 characters | 400 | (web) "Type at least 2 characters of the name, or the account ID." |
| `suspended` | any write by a suspended account that would put text or content in front of others (new message, conversation, application, job, post, comment, like, review, verification request; editing a message, job other than closing, application other than withdraw/reject, post/comment/review other than deleting, any profile column but making a public profile private, any change to a conversation, `private_details.full_name`), directly or through an RPC; also the suspended employer's delete or title/description edit of a job its suspension hid (`20261228000400_suspension_followups.sql`; a job reports hid still answers `job_hidden_locked`) | 403 (`42501`) | (web) "Your account is suspended" with the contact address (`rpc/suspension_contact`). |
| `user_banned` (Auth, `error_code`) | password sign-in of a suspended account; its refresh fails too | 400 | (web, desktop) "Your account is suspended" with the contact address (`rpc/suspension_contact`, anon). |
| `reason_required` | rpc/admin_suspend_account without a reason | 400 | (web) "Say why the account is suspended." |
| `bad_until` | rpc/admin_suspend_account with an end that isn't a finite time in the future, at most 10 years away | 400 | (web) "Pick an end in the future, at most 10 years away, or none." |
| `already_suspended` | rpc/admin_suspend_account on a suspended account | 409 (`23505`) | (web) "This account is suspended already. Refresh." |
| `is_admin` (suspension) | rpc/admin_suspend_account on an admin | 403 | (web) "Admins can't be suspended." |
| `is_moderator` | rpc/admin_suspend_account or rpc/admin_lift_suspension by a moderator on a moderator (only when moderators may suspend) | 403 | (web) "Only an admin can suspend a moderator or lift a moderator's suspension." |
| `admin_suspension` | rpc/admin_lift_suspension by a moderator on a suspension an admin imposed | 403 | (web) "An admin suspended this account, so only an admin can lift it." |
| `account_suspended` | rpc/mod_decide_verification `verify` (or any approval) while the account is suspended; rejecting stays possible | 403 (`42501`) | (web) "This account is suspended, so its verification can't be approved until the suspension ends." |
| `suspended:` (Storage message) | an ID file upload by a suspended account, also through an upload link made before the suspension | 400/403 | (web) "Your account is suspended, …" |
| `not_admin` (marketing) | every `rpc/marketing_*` for a non-admin | 403 | (web) the page is "Page not found" for anyone but an admin. |
| `ad_not_pending` | rpc/marketing_review on an ad already decided | 403 | (web) "Someone already decided on this ad. Refresh the list." |
| `ad_not_approved` | rpc/marketing_schedule on an ad that isn't approved, scheduled or failed | 403 | (web) "Only an approved ad can be scheduled. Refresh the list." |
| `ad_not_withdrawable` | rpc/marketing_withdraw on a pending, rejected, published or withdrawn ad | 403 | (web) "This ad can't be withdrawn any more. Refresh the list." |
| `review_first` / `ad_state` | trigger `marketing_ads_guard` (service key or a bug) | 403 | (web) never sent: the page calls the RPCs. |
| `bad_platform`, `bad_time`, `note_long` | rpc/marketing_schedule, rpc/marketing_set_account; rpc/marketing_review | 400 | (web) "Pick TikTok, Instagram, YouTube or Facebook." / "Pick a time from now on, within 400 days." / "The note can be at most 500 characters." |
| `paid_ads_off` | rpc/marketing_update_settings with a paid budget other than 0 | 403 | (web) "Paid advertising is off. Turning it on is a separate decision, not a setting." |
| `emergency_stopped`, `stop_separate` | rpc/marketing_update_settings | 403 | (web) "The emergency stop is on. Lift it first, then switch automation on." / "Lift the emergency stop with its own button." |
| `bad_concepts`, `bad_variants`, `bad_formats`, `bad_languages`, `bad_ai_budget`, `bad_switch`, `bad_setting` | rpc/marketing_update_settings | 400 | (web) the field's own sentence (the form checks first). |
| `campaign_*`, `bad_campaign`, `utm_taken`, `utm_locked` | rpc/marketing_save_campaign | 400 / 409 / 403 | (web) the field's own sentence; "Another campaign already uses this link name."; "A campaign's link name stays once it has started: sign-ups are counted under it." |
| `bad_handle` | rpc/marketing_set_account | 400 | (web) "The handle is one line of at most 100 characters." |
| `id_fixed` | any client UPDATE changing id / pair key (jobs, applications, conversations, messages, posts, post_comments, notifications, profiles, private_details.user_id, post_likes, saved_jobs, blocked_users, saved_searches) | 403 | none in the app (it never changes ids); web: generic "couldn't be saved". |
| `before_start` | application status -> in_progress / completed by a client before the job's `start_date` (`20261224200000_review_safety.sql`) | 403 | "This job hasn't reached its first day yet. The work can be started, and confirmed complete, from that day." (the website shows no Start job until then, and names the day) |
| `not_confirmed` | review insert by the employer before the worker confirmed the job (`rpc/confirm_completed`) | 403 | "You can review this person once they confirm the job happened." |
| `reason_refused` | cancelling work under way with a `cancel_reason` across a block, or from an account that may not write to the under-18 on the other side | 403 | "You can't write to this person, so the work can only be cancelled without a reason. Clear the reason and try again." |
| `comment_refused` | a review with a `comment` from an account limited toward the target (`private.contact_refusal` = `restricted`; 20261227000000_safety_highs.sql) | 403 | "You can't write to this person, so the review can only be left without a comment. Clear the comment and try again." |
| `name_locked` | a change of `private_details.full_name` by an account limited after reports or by an admin (20261227000000_safety_highs.sql) | 403 | "Several people reported this account, so its name can't be changed until a Gigvanta moderator has reviewed the reports." |
| `job_text_locked` | a limited employer's change of a job's text (`title`/`description`/`skills`/`duration`), pay (`payment`/`payment_type`), schedule, `location`/`category`/`experience_level`/`duration_kind`/`remote`, or a lower `min_age`, while someone under 18 applied to it or chats about it (20261227000000_safety_highs.sql) | 403 | "Several people reported this account, so a job that someone under 18 applied to or chats about can't be changed (its text, pay, dates or other details) until a Gigvanta moderator has reviewed the reports. You can still close the job, raise its minimum age or delete it." |

Refusals recognised by message (no hint):
- `this worker is under the job's minimum age of N` -> app: `"<title>" is only open to people aged N or over,
  and <name> is younger, so your decision wasn't saved.`
- `pay can't go down or change between hourly and fixed once someone is accepted` -> app: `Your changes to
  "<title>" weren't saved: you've accepted someone for this job, so its pay can't go down or change between
  hourly and fixed. You can still raise it.`
- `this id is already in use` (409 23505; also `... : it was a deleted job's`: the desktop app, re-sending a job it
  never heard back about, finds no job under the id and removes its copy with `"<title>" was deleted on another
  device, so your changes to it weren't saved.`).
- state-machine 403s (`employer cannot change status from X to Y`, `workers can only withdraw ...`,
  `this job is no longer accepting applications`, `hours can only be set ...`, `cover_message can only be edited ...`).
- RLS insert refusals: 403 "new row violates row-level security policy ..." (e.g. applying to a closed/over-age/
  blocked job; app: "Your application couldn't be sent. The job may no longer be available.").
- Generic app fallbacks per table: messages "Your message couldn't be delivered. Its text is back in the message
  box."; jobs "Your job couldn't be published."; posts "Your post couldn't be published."; comments "Your comment
  couldn't be published."; reviews "Your review couldn't be saved."; conversations "That conversation couldn't be
  started."; other "A change couldn't be saved online and was undone."

Client-side safety UI (no server data needed beyond `minor_adult` and own birth year):
- Safety note in a `minor_adult` chat. You are the minor: "You're chatting with an adult. Keep it about the job and
  on Gigvanta: don't share your address, photos or other apps, never pay anything, meet only in public, and tell a
  parent or another adult you trust. If anything feels wrong, use Report or Block above." You are the adult:
  "You're chatting with someone under 18. Keep it about the job and on Gigvanta, and don't ask for their phone,
  address, photos or other apps. An account several people report can't message anyone under 18."
- Contact-details warning (regexes in SafetyService::hasContactDetails: email, links/common TLDs, 9+ digit
  phone runs) shown under such messages and in the composer.

---------------------------------------------------------------------------------------------------------

## 6. Notifications written by the server (kind, to whom, link_id, actor_id, English text)

| kind | to | link_id | actor | title / body |
|---|---|---|---|---|
| `application` | employer | job | worker | "New application" / `<name> applied to "<title>"` or `applied again to` |
| `application_withdrawn` | employer | job | worker | "Application withdrawn" / `<name> withdrew from "<title>"`; the worker cancelled work under way (`20261224200000_review_safety.sql`): "Work cancelled" / `<name> cancelled the work on "<title>".` + ` Reason: <reason>` when one was given (the name follows renames, as in "withdrew from") |
| `application_status` | worker | job | — | "Application accepted" / "Application rejected" / "Job started" / "Job completed" / "Place cancelled" (`The employer cancelled your place on <title>.`, or age-raise variant; the employer cancelled work under way: `The employer cancelled the work on "<title>".` + ` Reason: <reason>` when one was given) / "Application closed" (age raise) ; body `"<title>": <status>` |
| `application_status` | worker | job | — | after the worker's birth year was made later (`20261220000000_age_rechecks.sql`): "Application closed" / `"<title>" has age rules that you no longer meet after the change to your year of birth, so your application was closed.`; "Place cancelled" / `… so your place was cancelled.`; work in progress: "Age rules not met" / `"<title>" has age rules that you no longer meet after the change to your year of birth. You can only do work the rules allow; the employer was asked to confirm completion once that is done, or now to end the work.` |
| `job_age_rules` | employer | job | — (no name, no age) | "Age rules not met" / `Someone working on "<title>" no longer meets the job's age rules. Give them no work outside what the rules allow, and press Confirm completion in My jobs when their work is done, or now to end it.` (once per worker whose later birth year made them stop fitting a job they are working on) |
| `application_status` | worker | job | — | "Shortlisted" / `"<title>": shortlisted` (the first time the employer shortlists the application; never again for it, not on removal) |
| `job` | pending/accepted/in_progress applicants | job | — | "Pay changed" / `The pay for "<title>" is now 1 500 Kč/h.` (Czech number format, narrow nbsp) |
| `job_closed` | pending applicants | job | — | "Job closed" / `"<title>" is no longer taking applications. The employer can still accept yours, or you can withdraw it from My applications.`; closed by the nightly job: `"<title>" is no longer taking applications. Its last day has passed.` |
| `job_ended` | employer | job | — | "Job ended" / `"<title>" has passed its last day and was closed.` (the nightly close; once per close) |
| `job_removed` | pending/accepted applicants | **NULL** | — | "Job removed" / `"<title>" was removed by the employer, so your application was closed.`; deleted by an admin (`rpc/admin_delete_job`): "Job removed by a moderator" / `"<title>" was removed by a Gigvanta moderator, so your application was closed.` (both emailed, each with its own line and no title) |
| (job notices without the title) | an applicant under 18 whose employer is limited (`private.contact_refusal` = `restricted`; `20261227000000_safety_highs.sql`) | as above | — | same kinds and titles, bodies: `A job you applied to: accepted` / `rejected` / `in progress` / `completed` / `shortlisted`; `The employer cancelled your place on a job you applied to.`; `The employer cancelled the work on a job you applied to.`; `The pay for a job you applied to has changed.` (no amount: the employer chooses it); `A job you applied to is no longer taking applications. The employer can still accept yours, or you can withdraw it from My applications.` / `… Its last day has passed.`; `A job you applied to is now only open to people aged <n> or over, so your place was cancelled.` / `… so your application was closed.`; `A job you applied to was removed by the employer, so your application was closed.` / `… by a Gigvanta moderator, …`; `job_hidden` "Job on hold": `A job you applied to was reported and is hidden. Nobody new can be hired for it until a Gigvanta moderator has reviewed it.`; a later birth year (`private.private_details_age_rules`): `A job you applied to has age rules that you no longer meet after the change to your year of birth, so your place was cancelled.` / `… so your application was closed.` / "Age rules not met" `A job you applied to has age rules that you no longer meet after the change to your year of birth. You can only do work the rules allow; …` (web variants `*Plain`, `workerPlain`) |
| `job_hidden` | employer; pending/accepted applicants | job | — | "Job hidden after reports" / "Job on hold" |
| `message` | other participant | conversation | sender | `New message from <name>` / preview elided to 120 UTF-16 units with "…" |
| `comment` | post author | post | commenter | "New comment on your post" / `<name>: <comment elided to 80>` |
| `review` | target | job | reviewer | "New review" / `<name> rated you N/5 for "<title>"`; where the reviewer is limited toward the target (`private.contact_refusal`): `You were rated N/5 for a job.` (web variant `plain`) |
| `account_restricted` | restricted account | NULL | — | "Messaging limited" / `Several people reported your account, so you can't message anyone under 18 for now. A Gigvanta moderator will review the reports.`; limited by an admin (`rpc/admin_set_restricted`): `A Gigvanta moderator limited your account, so you can't message anyone under 18 for now.` + ` Reason: <reason>` when given; when a moderator's or admin's limit holds the profile text (`20261228000600_abuse_followups.sql`): "Profile text hidden" / `While your account is limited, your profile text, location, skills and experience are hidden and can't be changed. They come back when the limit is lifted.` |
| `account_suspended` | the suspended account | NULL | — | `20261227100100_suspension.sql`, in the app only (not emailed): "Account suspended" / `A Gigvanta admin suspended your account until <d Mon YYYY, HH:MI> (Prague time)` (or `until a Gigvanta admin lifts it`) `. You can't post, message, apply or change your profile, and what you posted is hidden. You're signed out until then. To get your data or delete your account, use the contact below. To ask about it, write to <contact>.` (or `… use the contact details on Gigvanta's website.`) + ` Reason: <reason>`; "Suspension lifted" / `A Gigvanta admin lifted the suspension of your account. What it hid is visible again.` (end date: `The suspension of your Gigvanta account has ended. …`) |
| `job_hidden` | pending/accepted applicants of a job a suspension hid | job | — | "Job on hold" / `A job you applied to is on hold for now. Nobody new can be hired for it until it is back.` (never says why, never the title; not emailed) |
| `moderation` | the employer / author concerned | job (edited), post (comment removed), else NULL | — | an admin's action (`20261222000000_admins.sql`), each + ` Reason: <reason>` when one was given: "Job edited by a moderator" / `A Gigvanta moderator edited your job "<title>".`; "Job removed by a moderator" / `A Gigvanta moderator removed your job "<title>".`; "Post removed by a moderator" / `A Gigvanta moderator removed your post "<start, 80 max, …>".`; "Comment removed by a moderator" / `A Gigvanta moderator removed your comment "<start>".`; "Review removed by a moderator" / `A Gigvanta moderator removed your review "<start, or N/5>".` (the reviewer; `20261224200000_review_safety.sql`, not emailed). The first four are emailed (account group, `20261224000000_moderation_emails.sql`): a line of its own, never the text or the reason. Web (by the title when the body doesn't parse, as the email links): My jobs (`#/my-jobs/<id>`, `#/my-jobs`), the post (`#/community/<id>`), or the Community (`#/community`: a removed post, or a comment without its post); a removed review has no link. |
| `report_reviewed` | each reporter of an open report | NULL | — | "Your report was reviewed" / upheld vs no rule broken |
| `profile_private` | a worker a birth year (theirs, an operator's correction, or the migration's one-time catch-up) made possibly under 18 while their profile was public | NULL | — | "Your profile is now private" / `Because your year of birth says you may be under 18, your profile is now private: signed-in members you have no contact with don't see it, others see only your first name and the first letter of your surname. People under 18 always have a private profile.` (`20261228000100_profile_visibility.sql`; before it, `20261224100000_minor_privacy.sql` offered turning Private profile off; the website shows its own text for both, `notif.profile_private.switched.body`, which says the profile stays private; not emailed; web link `#/settings`) |
| `verification` | the employer | NULL | — | "Verification approved" / `Your account now shows the "Verified company" badge.` or `"Verified person"`; "Verification not approved" / the moderator's reason as written; "Verification request expired" / "Nobody reviewed your request within 30 days, so it was closed and your documents will be deleted. You can ask again." (also for a company request; before `20261214000400` it read "Nobody reviewed your documents within 30 days, so we deleted them. You can ask again.") |
| `listing_quality` | the employer | job | — | "Job saved as a draft" / "Your new job was saved as a draft, so nobody else sees it yet. <what to fix> Change it in My jobs, Drafts, then publish it." A new job from an app that doesn't send `Prefer: listing=strict` and breaks the listing rules. Never the job's title; no email (`20261229000400_listing_support_checks.sql`). The website shows its own sentence. |
| `listing_review` | the employer | job | — | "Listing approved" / "A Gigvanta moderator approved your job. It is now visible on Gigvanta."; "Listing not approved" / the moderator's reason as written, or, when the employer hasn't confirmed being 18 or over and the listing was taken out of review without a moderator, "Employers on Gigvanta must be 18 or over, so this listing was taken out of review."; "Listing taken off Gigvanta" / "Employers on Gigvanta must be 18 or over, so this listing was taken off Gigvanta." for an approved open listing taken down because the employer's year of birth says they may be under 18 (only on a real change of the year; an employer with no year keeps their open jobs; `20261229000600_review_followups.sql` §15). Never the job's title. Emailed in the account group without the job or the reason (`20261229000100_listing_review.sql`). |
| `support` | the sender of a support request (signed in) | the request | — | "Reply from Gigvanta support" / the reply as written (the notice keeps its first 500 characters; the whole reply is on `#/support`). Emailed in the account group with a fixed line, "Gigvanta support replied to your question", never the reply; link `#/support` (`20261229000200_support.sql`). To a suspended account: "Reply from Gigvanta support by email" (an adult: the email carries the whole reply, even with account emails off) or "Reply from Gigvanta support, an admin writes" (may be under 18: no text, the email says an admin will write to the account's address). |

Names follow renames/private toggles; a deleted actor shows "Former member" and actor_id NULL. To localise, the
web needs the job title (fetch by link_id; for `job_removed` the job is gone: only the English body has it),
the new pay (only in the body), the rating (only in body), the age (only in body), and the upheld/dismissed
outcome of `report_reviewed` (only in body). Blocked notifications are filtered client-side by actor_id.

**Which notifications are emailed** (`private.email_group`; the emails' links are `hrefFor`'s, kept equal by
`supabase/tests/fixtures/email_links.json`): group **applications** = `application`, `application_status` with
"Application accepted" / "Application rejected" / "Place cancelled" / "Application closed", `job_removed` ("Job removed", and
"Job removed by a moderator" since `20261223000000_admin_followups.sql`, whose line says Gigvanta's moderators removed it);
**messages** = `message`; **account** = `verification` (all three titles), `account_restricted`, the employer's
`job_hidden` "Job hidden after reports", and `moderation` ("Job edited by a moderator", "Job removed by a moderator", "Post removed by a moderator" and
"Comment removed by a moderator": the employer's or author's notice of an admin's action, since
`20261224000000_moderation_emails.sql`; each its own line with the Moderation tag, naming only an edited job,
by its title as it is now, never the post's or comment's text or the admin's reason; a removed comment links to its post
while its author can still see it, else to `#/community`). The worker's "Place cancelled" for work under way the
employer cancelled (`20261224200000_review_safety.sql`) is emailed as every "Place cancelled" (the job's title only, never
the reason). Everything else (withdrawals, the employer's "Work cancelled", "Review removed by a moderator", shortlisted, pay changed, job
closed, started or completed, the applicants' "Job on hold", `job_ended`, "Age rules not met" (both), reviews, comments,
reviewed reports, any later kind) stays in the app only. Only
unread notifications are emailed, after a wait (applications 10 min, messages 15, account 5), never between 21:00
and 07:00 Prague time (a retry after a failed send neither: one still open at 21:00 is given up), at most one email per group per 3 hours (account: per hour), 6 a day, one per chat until it
is opened, never across a block, and only to an address that was proven (confirmed after a confirmation or
email-change email was really sent) and not on a reserved domain. Reading a notification (`read:true`) is what
stops its email; the web needs to do nothing else.

**Alert emails** (group **alerts**, `20261217000500_search_alerts.sql`): for each saved search with
`alert: 'daily'` opened in the last 90 days, the jobs created since its last alert email (or since it was saved, or
since its alert was last switched from `off` to `daily`, or since it was opened again after its alerts paused), not
before the emails were first switched on (`email_config.sending_since`) and at least 3 hours ago, not already in an alert email to
that person, that its owner may see (open, not hidden, their age, no block either way, not in a hidden
category, not reported by them; under 18, by the birth year now or an earlier one, also no report still waiting
for a moderator) and that match its filters
as Find work would (`private.job_matches`, the server's copy of `filterJobs`, checked against it with
`supabase/tests/fixtures/job_filter_cases.json`). At most one alert email a day per person, planned once every
notification email due has been and only in the quota's room above `email_config.alerts_keep` (default 25, kept for the
notification emails of the rest of the day), within the same quiet hours and 6 a day. It lists at most 10
jobs by title (each job once, under the oldest search; then "and n more" per search, never counting a job an earlier
search of the email listed or counted); when the quota has room for only some people, whoever had an alert email
longest ago goes first; under 18 (or without a birth
year, or when the birth year now or an earlier one says under 18) only each search's name and how many of its jobs are new, again counting each job once, under the oldest search. Every link is the search's
`#/jobs?<its filters>&saved=<id>`, so opening one counts as opening the search; the link holds only the filters Find
work reads (`q`, `cat`, `loc`, `remote`, `dur`, `oneoff`, `exp`, `pay`, `min`, `age`, `when`, `fit`, `myskills`), and
one that would be over 600 bytes is `#/saved?tab=searches` instead (`20261219000100_alert_email_size.sql`). An alert
email too big for one request (over 60,000 bytes) is written again with every link going to `#/saved?tab=searches`;
any email still too big is recorded as failed (`compose`) and never posted. The stop link is
`#/email-off?t=<token>&g=alerts`. `last_alert_at` moves only once Resend has taken the email. Someone checked with
nothing new is not checked again that Prague day (`private.alert_checks`, deleted with the account): a job posted after
that check comes in the next day's email.

---------------------------------------------------------------------------------------------------------

## 7. Rate limits (`private.rate_limits`; "new" = profile created < 24 h ago, "established" = 24 h or more)

| kind | window | new | established |
|---|---|---|---|
| conversation | 1 h / 1 day | 10 / 20 | 30 / 100 |
| message | 1 min / 1 h | 15 / 150 | 30 / 400 |
| post | 1 h | 10 | 20 |
| comment | 1 h | 30 | 60 |
| report | 1 h | 15 | 30 |
| contact_check | 1 h / 1 day | 10 / 20 | 30 / 100 |
| application | 1 day | 30 | 100 |
| minor_chat | 1 day | 3 (account younger than 14 days) | 10 |

`minor_chat` (`20261228000200_teen_friction.sql`): new chats a young sender opens with someone who may be under 18
(no chat between the two yet); its numbers are in the one row `private.minor_contact_settings`
(`new_account_days` 14, `new_chats_per_day_new` 3, `new_chats_per_day` 10, and `minor_reporters` 2: that many
reporters who may be under 18 limit a young sender; since `20261228000500_visibility_followups.sql` only reporters
who had contact with the sender count toward it: a `message` report from the other person in that chat, or a `user`
report from someone the sender wrote to, applied with or reviewed), which the owner changes with an UPDATE in the
SQL editor.
Applying again after withdrawing counts as an `application` (`20261228000300_integrity.sql`).
| support | 1 h / 1 day | 3 / 5 | 5 / 10 |

Signed-out support requests have their own limits (`private.support_settings`): 3 an hour from one network address,
3 a day for one email address, 30 an hour from everyone signed out together (429 `rate_limit`, `details` `support`).
Only new rows count (re-sending an existing id is free). Not limited: jobs, reviews, likes,
saved jobs, blocks, profile edits. GoTrue's own auth limits apply separately.

---------------------------------------------------------------------------------------------------------

## 8. Age rules (server, all year-only, Prague calendar year)

- age = `prague_year - birth_year - 1` (conservative). Workers >= 15 at sign-up and on any birth-year change.
- Jobs: `min_age` 15..21; viewer sees/applies only if `min_age <= viewer_max_age()`; employers count 999.
- Minor (for being protected) = any account whose current birth year gives < 18. Minor *sender* (may write to
  minors freely) = worker whose **oldest** given birth year gives < 18; employers and no-birth-year accounts are adults.
- `minor_adult` on a conversation = one side minor and the other not a minor sender.
- Youth hours: a job with `min_age < 18` and times can't ask for work between 22:00 and 06:00, a shift over 8 h or
  over 40 h in any 7 days (403 `youth_hours`, §3 jobs), nor can any job someone under 18 is working on (403
  `youth_hours_started`).
- A birth year made later rechecks the worker's applications against `min_age` and, under 18, the youth hours:
  pending/accepted ones are closed (`rejected`), in-progress work goes on and both sides are told (§3
  private_details, §6). The employer is never told an age or birth year.

---------------------------------------------------------------------------------------------------------

## 9. Pull patterns the app uses (useful for the web)

- Incremental: `GET /rest/v1/<t>?select=*&updated_at=gt.<cursor-5s>&order=updated_at.asc&limit=500`
  (URL-encode `+00:00`). Soft-deleted rows come back to U so they can be removed. Rows that become invisible
  (new block, hidden, closed) simply stop appearing.
- Unread counts: `Prefer: count=exact` + `limit=0`, read `Content-Range` (exposed).
- Messages read: `PATCH messages?conversation_id=eq.<c>&sender_id=neq.<me>&read=eq.false {read:true}`.

---------------------------------------------------------------------------------------------------------

## 10. Local stack vs production

| | Local (`stack.sh` + `gateway.py`) | Production |
|---|---|---|
| Services | Postgres 15.8, GoTrue v2.164.0, PostgREST v12.2.3, Storage v1.100.1, Python gateway | Full Supabase (Kong, Storage v1.100.1, Realtime present but unused) |
| Routes | `/auth/v1`, `/rest/v1`, `/storage/v1` | + `/realtime/v1`, `/functions/v1` |
| apikey | anon or service dev JWT (fixed public dev secret) | anon JWT in pages.yml |
| Email confirm | off (autoconfirm) | **on** |
| Mail | none (recover/verify/email change can't be tested end to end) | built-in sender unless custom SMTP |
| Site URL / redirects | `http://127.0.0.1:3000`, allow list `*` | production lists https://gigvanta.eu/ |
| CORS allow headers | fixed list (no `x-written-ago`) | reflects requested headers |
| CORS expose | content-range, content-location | PostgREST list (no custom headers) |
| Secure password change | on | on per README (not visible anonymously) |
| Notification emails | `private.email_config.api_url` points the tests at a fake Resend (container `microwork-fake-resend`, `http://microwork-fake-resend:8025` inside the stack, `127.0.0.1:54334` from the host) that records each request and answers as a test tells it; sending is off unless a test switches it on | Resend (`https://api.resend.com`), off until the owner runs `private.email_switch(true)` |

---------------------------------------------------------------------------------------------------------

## 11. What the web (and ../WEB_DESIGN.md) needs that the server lacks

Items 1, 2 and 3 are done: `20261214000000_moderators.sql` (moderators, log, report queue),
`20261214000100_verification.sql` (state, request, badge fields, bucket and policies) and
`20261214000200_verification_decisions.sql` (decisions, notifications, the export's `verification` key and the
daily clean-up in the database). `20261214000400_moderator_document_window.sql` limits a moderator's Storage
access to a folder they looked at in the last 5 minutes or decided on in the last 15, rewords the 30-day expiry
notice and gives `export_my_data` an empty search_path. `20261214000500_id_documents_only_when_sent.sql` lets a
look count only for a private person's request with both the ID photo and the selfie in the folder, and only for the
request that was waiting when it was made; makes files left behind by a company request due a day after upload; and
stops a moderator uploading into their own folder for 15 minutes after a look or a decision.
`20261214000600_id_documents_never_reused.sql` gives every upload a path that is never used again, checks every
upload route with a trigger, counts only files uploaded after the last decision (a new request keeps `decided_at`),
makes a renamed person's lone file due a day after upload, limits the moderator's upload block to looks and person
decisions, and finds pg_net by name. `delete_my_account` needed no change: `storage.objects` has no foreign key to
`auth.users`, so the files of a deleted account stay until the clean-up removes them within two days (a file uploaded in the last day before the deletion waits a day, then the next daily run).

1. **Verification (all new):** `verification` state per employer (`unverified|pending|verified|rejected` +
   reason), kind (`company|person`), company name + IČO, optional business email/website, legal name as checked,
   "18+ confirmed", decided_at/by; client can request (-> pending) and read own; only moderators decide;
   edits of company name/IČO/legal name after verification -> back to pending; public read-only
   `verification` + verified company name on profiles **and** `public_jobs` (+ explicit anon column grants);
   upload rate limit kind; export_my_data / delete_my_account updates.
2. **Private storage bucket** for ID photo + selfie: `storage.buckets` row (private, size limit, MIME
   jpeg/png/pdf), `storage.objects` policies (uploader insert into own folder only, no client read, moderator
   read through signed URLs), auto-delete on decision and after 30 days (needs a scheduled job: pg_cron or an
   Edge Function — neither exists today), and local-stack support (storage-api container + gateway route) or
   tests that skip it.
3. **Moderators:** a `moderators` table and security-definer RPCs that check it (queue read incl. kept copies,
   resolve restore/uphold, verification queue/decide, signed-URL issuing), refusing decisions about oneself, plus
   a decision log. Today all moderation is service-key only.
4. **Refusal reason for refused new chats** is unreadable from a browser (header not exposed); fine if
   contact_check is called first, but a dedicated RPC or a JSON body would be cleaner.
5. **Notification facts for localisation**: no structured params (job title, pay, age, rating, outcome);
   `job_removed` has no link. A `data jsonb` column filled by the triggers would let the web translate fully.
6. **Search**: no full-text index or search RPC; web uses PostgREST `ilike`/`or=` filters on `public_jobs`
   (fine at current size). No "similar jobs" RPC.
7. **Sign-up errors** are an opaque 500: the web must validate name/role/birth year/password itself.
8. **Email confirmation already on + no custom SMTP known**: sign-up from the web will hit the built-in
   mailer's tiny hourly limit; set up custom SMTP and the confirm/recovery templates (recovery needs `{{ .Token }}`).
9. **No Realtime**: polling only (no publication); acceptable for the web (see ../WEB_DESIGN.md).
10. **Applications are rate limited** since `20261214000300_application_limits.sql` (30 a day new, 100 established).
11. Local gateway: if the web ever needs another header (e.g. `x-written-ago`, `range-unit`), add it to
    `gateway.py` `_cors()`.
