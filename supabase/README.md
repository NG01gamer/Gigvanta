# Gigvanta online backend (Supabase)

Schema, security rules, a local dev stack, integration tests and a demo seeder
for the online mode described in `docs/ONLINE_DESIGN.md`.

```
supabase/
  migrations/20261202000000_microwork.sql         base schema + RLS + triggers + grants
  migrations/20261202010000_canonical_values.sql  fixed job categories / Prague districts (CHECK ... NOT VALID)
  migrations/*.sql                                later migrations apply in file-name order
  config.toml                                     Supabase CLI config (project_id "microwork", the name it was linked with)
  dev/stack.sh, dev/gateway.py                    local Postgres + GoTrue + PostgREST + gateway
  tests/test_backend.py                           integration tests (through the gateway only)
  tools/seed_demo.py                              demo employers, jobs and posts
```

## Deviations from ONLINE_DESIGN.md

No table or column was renamed or removed. The differences are additions or
stricter rules:

1. **Write-once / immutable fields.** Clients cannot change `profiles.role`,
   ids/owner columns, `jobs.hidden`, or message bodies. `private_details.birth_year`
   can be filled in if empty and afterwards only corrected to a *later* year
   (younger = stricter; workers still >= 15), never earlier or to null.
   Sending the *same* value again is fine, so PATCHes/upserts of unchanged rows
   still work. A refused change returns **403** (code 42501).
   (Otherwise a minor could edit their birth year or role to unlock 18+ jobs.)
2. **`display_name` is always server-computed.** Values sent by clients are ignored.
3. **Application status transitions** are a state machine:
   employer forward along `pending→accepted→in_progress→completed` (several
   steps may arrive as one jump, since a device syncs only its latest state)
   or `pending|accepted→rejected`; worker `pending|accepted→withdrawn`, and may
   edit `cover_message` only while `pending`. Anything else → 403. The app
   itself allows one step at a time (`20261203010000_spec_fields.sql`).
4. **Amendment (client author): jobs stay readable to their applicants**: a
   worker can read any job they have an application for (any status), even if
   closed, hidden or above their age. Blocking (either way) still hides it.
5. **Soft-deleting a post/comment scrubs its body to `[deleted]`** and is final
   (a deleted row can't be undeleted). Likes, saved jobs and blocks toggle freely.
6. **`is_blocked()` ignores rows with `deleted = true`** (an unblock), and only
   answers for pairs that include the caller.
7. **`updated_at` (and `created_at` on update) are set by the server**
   (`clock_timestamp()`), never by the client.
8. `messages.read` can only be changed by the recipient; a sender's PATCH/upsert
   silently keeps the current value (no error).
9. Extra notification on withdrawal → employer (`kind = application_withdrawn`).
10. Internal helpers live in schema `private` (not exposed by the API).
   `public.viewer_max_age()` and `public.is_blocked()` exist as designed but are
   executable only by `authenticated` (not `anon`).
11. `transactions` also has `created_at`/`updated_at` (as all tables).
12. Text length limits were added (titles 200, bio 2000, cover message 2000, ...).
13. Workers who give no `birth_year` cannot sign up; employers may omit it.
    Sign-up also requires `full_name` (1..100 chars) and `role` ∈ {worker, employer}.
14. **Posts and comments are moderated like jobs** (`20261203000000_content_moderation.sql`):
    three distinct reporters (not the author) set `hidden = true`, which clients
    cannot set or clear. Hidden rows are gone for anon and other users; the author
    still reads them, flagged.
15. **Private profiles are invisible to anon** (the website): the profile itself,
    its jobs, posts, comments, and reviews written by or about it. Signed-in users
    still see them, with the masked name.
16. **Spec fields** (`20261203010000_spec_fields.sql`): `jobs.duration_kind`
    (`hours|day|days|ongoing`), `jobs.experience_level` (`none|some|experienced`),
    `profiles.experience` (<= 2000), readable by anon (also via `public_jobs`).
    Category "Social media" is now "Social media management". Review comments
    <= 1000 characters, message bodies <= 4000.
17. **A notification names the person as they are now**
    (`20261211010000_notification_names.sql`): messages and comments also set
    `actor_id`, and when someone's `display_name` changes (a new name, Private
    profile on or off) the name in every notification from them is rewritten
    with the new one. Older notifications get `actor_id` filled in where it can
    be told. Before, Private profile replaced the *current* full name wherever
    any notification had it (that trigger is dropped), so a name changed after
    a notification stayed in full there.
18. **Self-service account deletion and data export**
    (`20261211010001_account_self_service.sql`): `rpc/delete_my_account
    {p_password}` answers `"deleted"`, `"wrong_password"` or
    `"too_many_attempts"` (5 wrong in 15 minutes), and `rpc/export_my_data` returns
    one JSON document. What a deletion removes, and what it keeps for
    moderators for a year (`private.deleted_accounts`,
    `private.retained_records`), is in `docs/ONLINE_DESIGN.md` ("Deleting an
    account").

## Notes for the client author

* **Headers:** every request: `apikey: <anon key>`. Signed-in requests:
  `Authorization: Bearer <access_token>`. Writes: `Content-Type: application/json`,
  `Prefer: return=representation`.
* **Sign-up:** `POST /auth/v1/signup {email, password, data:{full_name, role, birth_year}}`
  (min. password length 8 locally). With confirmations off the response contains
  `access_token`/`refresh_token`/`user`. An invalid sign-up (under 15, missing
  birth year...) fails with HTTP 500 `"Database error saving new user"` —
  validate age locally first to show a useful message.
* **Upserts** (`Prefer: resolution=merge-duplicates`): the conflict target is
  the primary key unless you pass `?on_conflict=`. Composite keys:
  `saved_jobs (user_id, job_id)`, `blocked_users (blocker_id, blocked_id)`,
  `post_likes (post_id, user_id)`; include both key columns in the body.
  Other unique keys: `applications (job_id, worker_id)`,
  `reviews (job_id, reviewer_id, target_id)`, `reports (reporter_id, target_kind, target_id)`,
  `conversations (user_a, user_b, job_id)` (NULL job counts as one value; `user_a < user_b`).
  `reviews` and `reports` cannot be updated, so re-push them with
  `Prefer: resolution=ignore-duplicates` (+ `on_conflict=` for reports) or treat 409 as done.
* **Generating ids client-side** (uuid v4) and upserting by `id` makes re-pushes idempotent.
* **No DELETE** on any table: use `deleted = true` (posts, comments, likes,
  saved jobs, blocks) or `status = 'closed'` (jobs) / `withdrawn` (applications).
* **Pulls:** `GET /rest/v1/<t>?updated_at=gt.<cursor>&order=updated_at.asc&limit=500`.
  URL-encode the cursor (the `+00:00` must become `%2B00:00`). Soft-deleted rows
  (`deleted = true`) are returned to signed-in users so devices can remove them;
  rows that become invisible (job hidden by moderation, a new block, a job
  closing for a non-applicant) simply stop appearing, so re-validate local
  copies occasionally. Because timestamps are taken inside transactions, pull
  with a small overlap (e.g. cursor − 5 s) and upsert idempotently.
* **Errors:** RLS/guard rejections → 401/403 (code `42501`), constraint
  violations → 400/409. Roll back the local row and tell the user.
* **Notifications** are created by triggers: `application` (to employer,
  `link_id` = job), `application_status` (to worker, `link_id` = job),
  `application_withdrawn` (to employer), `message` (to the other participant,
  `link_id` = conversation), `review` (to the target, `link_id` = job),
  `comment` (to the post's author, `link_id` = post). The ones that name a
  person carry `actor_id`, and their text changes when that person's name does.
  Clients may only flip `read`.
* **Account:** change the password or email with `PUT /auth/v1/user`
  (`{password}` / `{email}`); a forgotten password with `POST /auth/v1/recover
  {email}`, then `POST /auth/v1/verify {type: "recovery", email, token}` (the
  code from the email) and `PUT /auth/v1/user {password}`. Deleting and
  exporting: `rpc/delete_my_account`, `rpc/export_my_data` (above).
* **Views:** `public_jobs` (job columns + `employer_name`, `employer_avatar_color`,
  `employer_rating`, `employer_review_count`) and `public_feed`
  (`author_name`, `author_avatar_color`, `body`, `like_count`, `comment_count`).
* `viewer_max_age()` is 999 for employers, as designed: a minor who signs up
  as an employer can *see* 18+ jobs but can never apply.

## 1. Create the Supabase project

1. <https://supabase.com/dashboard> → *New project* (region: Central EU / Frankfurt).
   Postgres 15 or newer is required (`unique nulls not distinct`).
2. *Authentication → Sign In / Providers → Email*: enabled; for the MVP turn
   **Confirm email off**. *Production should consider enabling email
   confirmations* (and a custom SMTP); the app must then handle a sign-up
   response without a session.
3. Optional hardening: *Authentication → Rate limits*, leaked-password protection.
4. *Authentication → Emails → Reset Password*: the app's "Forgot your password?"
   asks for the **code** from this email, so the template must include
   `{{ .Token }}`, e.g. `<p>Your Gigvanta code: <b>{{ .Token }}</b></p><p>Enter it in
   the app with your new password. If you didn't ask for it, ignore this email.</p>`.
   Sending email needs SMTP (Supabase's built-in sender is rate-limited; use a
   custom SMTP in production).
5. *Change email*: with **Secure email change** on (the default), a new email
   only takes effect once the link sent to it (and to the old address) is
   opened; the app says so. Off, it changes at once. Either works.

## 2. Apply the migrations

**SQL editor:** open *SQL Editor → New query*, paste the whole
`migrations/20261202000000_microwork.sql`, *Run*; then the same with
`migrations/20261202010000_canonical_values.sql`, and so on for every file in
`migrations/`, in file-name order. The SQL editor runs as `postgres`, which can
create the trigger on `auth.users`.

**CLI:**
```bash
supabase login
supabase link --project-ref <ref>      # from the project URL
supabase db push                       # applies supabase/migrations/*
```
Run the CLI from the repository root (it finds `supabase/config.toml`).

Note: the migration revokes Supabase's default "grant everything to anon/
authenticated" for future tables created by `postgres` in `public`; new tables
need explicit GRANTs and RLS policies.

## 3. URL and anon key

*Project Settings → API* (or *Data API*): **Project URL**
(`https://<ref>.supabase.co`) and the **anon / publishable** key. These two
go into the app and the website. Never ship the `service_role` key.

## 4. Local stack and tests

Requires Docker. The images (`public.ecr.aws/supabase/postgres:15.8.1.020`,
`public.ecr.aws/supabase/gotrue:v2.164.0`, `public.ecr.aws/supabase/postgrest:v12.2.3`)
are pulled on first use. CI runs these tests in the `online` job.

```bash
supabase/dev/stack.sh up      # starts db (54322), GoTrue, PostgREST, gateway (54321); applies new migrations
supabase/dev/stack.sh env     # SUPABASE_URL / SUPABASE_ANON_KEY / SUPABASE_SERVICE_KEY
supabase/dev/stack.sh reset   # fresh database
supabase/dev/stack.sh down

python3 -m venv supabase/.venv && supabase/.venv/bin/pip install pytest requests
supabase/.venv/bin/pytest -q supabase/tests
```

`stack.sh up` starts `dockerd` if needed, verifies the image created the
Supabase roles, waits for GoTrue to migrate the `auth` schema, then applies the
migrations as `postgres` (like the SQL editor) and starts PostgREST. Applied
files are recorded in `private.dev_migrations`, so running `up` again on a
running stack applies only migration files added since; `reset` starts over
with a fresh database. The gateway
(`dev/gateway.py`, stdlib) maps `/auth/v1/*` → GoTrue and `/rest/v1/*` →
PostgREST, requires `apikey` = anon or service key, and adds
`Authorization: Bearer <apikey>` when none is sent, like Kong. Email is
auto-confirmed. Dev keys are signed with a fixed, public dev secret — never use
them anywhere else. DB access: `psql postgres://postgres:postgres@127.0.0.1:54322/postgres`.

## 5. Demo data

```bash
export SUPABASE_URL=... SUPABASE_ANON_KEY=...
export MICROWORK_DEMO_PASSWORD='<long random password>'   # not needed for a local stack
python3 supabase/tools/seed_demo.py
```
Creates two demo employers (`demo-employer-{1,2}@microwork-demo.example`, set
`MICROWORK_DEMO_EMAIL_DOMAIN` to change; these names date from before the app
was renamed Gigvanta and stay so that projects seeded earlier are recognised), 12 Prague jobs whose descriptions start
with `(Demo) ` and 3 posts. Re-running is a no-op once the first demo employer
exists. Email confirmations must be off while seeding.
