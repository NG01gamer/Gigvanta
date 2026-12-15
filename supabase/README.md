# Gigvanta online backend (Supabase)

Schema, security rules, a local dev stack, integration tests and a demo seeder
for the online mode described in `docs/ONLINE_DESIGN.md`.

```
supabase/
  migrations/20261202000000_microwork.sql         base schema + RLS + triggers + grants
  migrations/20261202010000_canonical_values.sql  fixed job categories / Prague districts (CHECK ... NOT VALID)
  migrations/*.sql                                later migrations apply in file-name order
  config.toml                                     Supabase CLI config (project_id "microwork", the name it was linked with)
  templates/*.html                                the account emails (pasted into the dashboard; templates/README.md)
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
7. **`updated_at` (and `created_at` on update, and a report's `created_at`
   always) are set by the server**
   (`clock_timestamp()`), never by the client.
8. `messages.read` can only be changed by the recipient; a sender's PATCH/upsert
   silently keeps the current value (no error).
9. Extra notification on withdrawal → employer (`kind = application_withdrawn`).
10. Internal helpers live in schema `private` (not exposed by the API).
   `public.viewer_max_age()` and `public.is_blocked()` exist as designed but are
   executable only by `authenticated` (not `anon`).
11. `transactions` also has `created_at`/`updated_at` (as all tables).
12. Text length limits were added (titles 200, bio 2000, cover message 2000, ...).
13. Workers who give no `birth_year` cannot sign up; employers may omit it
    (since item 40 an employer must give one that says 18 or over).
    Sign-up also requires `full_name` (1..100 chars) and `role` ∈ {worker, employer}.
14. **Posts and comments are moderated like jobs** (`20261203000000_content_moderation.sql`):
    three distinct reporters (not the author) set `hidden = true`, which clients
    cannot set or clear. Hidden rows are gone for anon and other users; the author
    still reads them, flagged.
15. **Private profiles are invisible to anon** (the website; since item 40 so is
    everyone who may be under 18, whatever their setting): the profile itself,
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

17. **Safety for young users** (`20261211000000_youth_safety.sql`, details in
    `docs/ONLINE_DESIGN.md`, "Moderation" and "Young users"): adults can only
    start a conversation with someone under 18 who applied to their job or
    wrote first (`conversations.minor_adult` marks such conversations);
    per-account rate limits (HTTP 429, `hint: rate_limit`) on new
    conversations, messages, posts, comments and reports; three reporters of
    an account or its messages stop it messaging anyone under 18; a hidden
    job takes no hires and can't be reposted with the same title or
    description; a block closes open applications between the two and no one
    is hired across it. Refusals carry a `hint` (`minor_contact`,
    `restricted`, `rate_limit`, `job_hidden`, `repost`, `blocked`).
    `reports` gained `resolution` (`upheld`/`dismissed`) and `reviewed_at`,
    set only by moderators. New notification kinds: `job_hidden`,
    `account_restricted`, `report_reviewed`.

18. **Safety fixes** (`20261211001000_youth_safety_fixes.sql`): an account
    can't make itself count as under 18 to contact young people (employers
    always count as adults; a worker counts by the oldest birth year it has
    given); `minor_adult` follows age changes; rate limits hold under
    parallel requests; a hidden job's title and description can't be edited
    and the job can't be deleted by its employer (`hint: job_hidden_locked`),
    its text is kept for moderators in `private.hidden_jobs` and reposts are
    checked against it; a moderator's `uphold` on a job notifies like an
    automatic hide; `restore` after `uphold` really clears the reports; the
    moderation views use `security_invoker`; new `rpc/contact_check` for the
    app to ask before opening a chat.

19. **Deleting an account keeps what was reported, and waits a day after a
    password change** (`20261212000100_account_deletion_keeps_reports.sql`):
    every reported job, post, comment, message or profile the deletion
    removes, whoever wrote it (e.g. the other person's messages in the
    deleted person's chats, comments on their posts), is copied into
    `private.retained_records` first; reports the person filed stay in
    `reports` with `reporter_id` empty (it may now be null) and still count
    (once per person, see 20).
    `moderation_queue` shows the kept copy (`content`, `account_id`) when the
    row is gone, and `moderation_resolve` acts on it. `rpc/delete_my_account`
    also answers `"password_changed_recently"` for a day after the account's
    password changed (`private.password_changes`).

20. **Reported text is kept as it was, and limits on age answers hold**
    (`20261212000200_report_evidence_and_limits.sql`): each report keeps
    the reported post, comment, job or bio as it was when filed
    (`private.report_snapshots`), shown in `moderation_queue.content` (see
    21); reporters are counted by email (`private.reporter_key`), so
    a deleted account's reports count once with the same email signed up
    again, and they go once reviewed and the deleted account's year is
    over (`reports.former_reporter_id`); `contact_check` no longer counts a
    young person's calls or calls about an existing chat; new
    conversations also have a daily limit; `acted_on` is right for a hidden
    job deleted with its employer.

21. **Every reported version is shown, and an account made older is written
    to again** (`20261213000000_report_versions_and_age_corrections.sql`):
    `moderation_queue.content` is the text now followed by every different
    text an open report kept (with when it was first reported), and the new
    `reported_versions` lists those; reports on one's own content are
    accepted but count for nothing (no copy, not in the queue, not counted
    for hiding or limiting); a report's copy of the text goes with the kept
    copy of a deleted account's row; `contact_check` doesn't count calls
    about someone the caller has any chat with (a job's too); when a change
    of birth year (an operator's correction) makes an account count as an
    adult for writing to young people, each young person it chats with must
    write to it again first (`hint: minor_reply_needed`); a later year also
    checks the worker's applications again (item 36).

22. **Own reports are closed when filed, and a deleted job's text goes with
    its year** (`20261213000100_own_reports_closed_and_job_chat_checks.sql`):
    whether a report is on the reporter's own content is decided when it is
    filed (`reports.own`), and such a report is closed (`dismissed`) at
    once, so it never holds a deleted account's data past its year, and a
    row only its owner reported isn't kept; each report's copy of the text
    records whose it is (`report_snapshots.owner_id`), so the copy of a job
    its employer deleted before deleting the account goes with the
    account's year (the year waits while such a report is open);
    `contact_check` about someone the caller only has a job's chat with
    answers 429 (without counting) when the new chat the app then opens
    would.

23. **Older own reports are marked, and a reported id can't be taken**
    (`20261213000200_own_report_backfill_and_reused_ids.sql`): reports filed
    before `reports.own` existed are marked; a new job, post or comment
    with an id that other people reported is refused (409, `23505`, "this
    id is already in use") unless the reports kept that same person's text
    under it; `reports.created_at` is set by the server on insert.

24. **A row keeps its id** (`20261213000300_rows_keep_their_ids.sql`): a
    client can't change the id of any row, or the key columns of
    `private_details`, `post_likes`, `saved_jobs` and `blocked_users`
    (403, `hint: id_fixed`). Moving a reported post, comment or message to
    a fresh id took it out of moderation.

25. **The safety rules catch up once** (`20261213000400_safety_rules_catch_up.sql`):
    accounts that already had three reporters before the rules existed are
    limited from messaging anyone under 18 (and told so), unless a
    moderator already reviewed them; blocks made before then close the open
    applications between the two people, without notifications.
    `private.safety_rules_catch_up()` can be run again safely.

26. **Applications are rate limited** (`20261214000300_application_limits.sql`):
    30 new applications in any 24 hours for a new account, 100 for an
    established one (see "Rate limits" under Moderation for what counts as
    established). Over the limit the insert is refused with 429
    (`code: PT429`, `hint: rate_limit`, `details: application`) and nothing
    is saved or sent to the employer.
27. **Jobs outside Prague and online** (`20261214000800_locations_outside_prague.sql`):
    a job's `location` is one of `Praha 1` .. `Praha 10`, `Brno`, `Ostrava`,
    `Plzeň`, `Liberec`, `Olomouc`, `České Budějovice`, `Hradec Králové`,
    `Ústí nad Labem`, `Pardubice`, `Zlín`, `Jihlava`, `Karlovy Vary`, `Kladno`,
    `Jinde v ČR` (elsewhere in Czechia) or `Online`, stored as written (CHECK
    `jobs_location_canonical`, NOT VALID as before). An Online job is always
    remote: a trigger sets `remote = true` for it (a request with
    `remote: false` isn't refused) and the CHECK `jobs_online_is_remote` holds
    it. The released 1.0 and 1.1 apps offer only Praha 1-10 and send nothing new.
28. **When the work is** (`20261217000000_job_schedules.sql`): `jobs` gained
    six nullable columns, also at the end of `public_jobs` and readable by
    anon: `schedule_kind` (`once`, `dates`, `weekly`, `flexible`, or null for
    a job that doesn't say), `start_date`, `end_date`, `weekdays` (ISO, 1 =
    Monday .. 7 = Sunday), `start_time`, `end_time` (an end at or before the
    start is the next day). One day needs its date and has no end date or
    weekdays; a run of dates needs both dates, at most 31 days in all, and
    its weekdays (if any) must fall within it; weekly needs its weekdays,
    and from and until (both optional) are at most 366 days apart (until
    without from: at most 366 days after today); flexible and no kind have
    none of the five. Weekdays are unique and not empty; times come both or
    neither, in whole minutes from 00:00 to 23:59 (midnight is 00:00, never
    24:00), a shift from 15 minutes to 12 hours; dates are real days (no
    `infinity`); a date that is set or changed, or kept through a change of
    kind, is not before today in Prague, and the first day at most 365 days
    ahead. A refusal is 400 (`23514`, `hint: bad_schedule`). Days are counted
    on plain dates, so a client's time zone changes nothing. The checks run
    for every writer, but only when a job is posted or its schedule changes,
    so a save from an app that doesn't know schedules keeps working, and a
    date that has since passed stays until it or the kind changes.
29. **Hours for people under 18** (`20261217000000_job_schedules.sql`): a
    job open to people under 18 (`min_age` below 18) can't ask for work
    between 22:00 and 06:00 (a start before 06:00, an end after 22:00, or
    past midnight), a shift over 8 hours, or over 40 hours in any 7 days
    (weekly: days x shift; a run of dates: its busiest 7 consecutive days).
    Refused with 403 (`42501`, `hint: youth_hours`). The rule is per job:
    hours across several jobs aren't added up. Jobs without times aren't
    checked. It runs for every writer when a job is posted or its `min_age`
    or schedule changes, so jobs from before it are kept as they are, and
    a save that leaves both alone goes through. The same limits also hold
    for a job someone under 18 is working on (an `in_progress` application,
    by `private.worker_max_age`), whatever its `min_age`
    (`20261218000000_youth_hours_started.sql`): refused with 403 (`42501`,
    `hint: youth_hours_started`), so raising `min_age` to 18 doesn't move a
    minor who has started onto night work. A birth year made later checks the
    worker's applications against the same limits (item 36).
30. **Ended jobs** (`20261217000100_ended_jobs.sql`): a job's last day is
    its date (one day), the last date of its run, or a weekly job's until
    date; flexible jobs, weekly jobs without an until date and jobs without
    a schedule never end. A save that opens a closed or draft job whose last
    day is before today in Prague is refused with 403 (`42501`, `hint:
    job_ended`), from every client, unless the same save moves the dates so
    that the last day is today or later. A save that keeps an open job open
    is never refused. Each night the database job `gigvanta-past-jobs`
    (02:47 UTC, `select private.close_past_jobs();`) closes open jobs whose
    last day has passed: their pending applicants get the usual "Job
    closed" notice ending "Its last day has passed." and their applications
    stay pending (the employer can still mark someone who did the work
    completed); the employer gets one notice per job, kind `job_ended`
    ("Job ended"). Neither is emailed. Released apps show the new kind with
    the server's text.
31. **Shortlist** (`20261217000200_shortlist_and_confirm.sql`): two
    nullable columns at the end of `applications`, `shortlisted_at` and
    `worker_confirmed_at`, so `select=*` keeps every key the released apps
    read. Only the job's employer may set or clear `shortlisted_at`, only
    while the application is pending, and not on a job hidden after reports
    (403, `42501`, `hint: job_hidden`); any other client change is refused
    with 403. The server sets the time: any timestamp sent becomes the
    current time (or stays as stored, if already set), null clears it. The
    server clears it whenever the status leaves pending, so an application
    withdrawn and sent again is off the shortlist until the employer chooses
    it again. A client insert can't preset either column. The worker is told
    once per application, ever (kind `application_status`, "Shortlisted",
    `"<title>": shortlisted`; not emailed); `private.shortlist_notices`
    remembers it. Released apps show the notice with the server's text and
    a shortlisted application as pending.
32. **Confirmed jobs** (`20261217000200_shortlist_and_confirm.sql`): the
    worker of a completed application says the job really happened with
    `rpc/confirm_completed {p_application}` (`"confirmed"`, also when it was
    confirmed before; the first time is kept). Refused with 403 (`42501`)
    `hint: not_yours` for someone else's application or none, `hint:
    not_completed` before completion. `worker_confirmed_at` is set only
    there: any client change through PATCH is refused with 403, sending the
    stored value again is fine, and it is never cleared. `reviews` gains
    `confirmed_job` (at the end, readable by anon): the server sets it on
    insert, whatever the client sends, to whether the worker had confirmed
    that job, and `confirm_completed` turns it on for the reviews the two
    wrote about that job before. A review of another job between the same
    two is left as it is.
33. **When I'm free** (`20261217000300_availability.sql`):
    `private_details.availability text[]`, null until the person sets it,
    else at most the 21 codes `mon-am` .. `sun-eve` (day `mon`..`sun`, part
    `am` 6-12, `pm` 12-17, `eve` 17-22), each once, as a plain list; anything
    else (a nested list too) is refused for every writer with 400 (`23514`,
    `hint: bad_availability`). Like the
    rest of `private_details`, only its owner can read it: employers never
    see it, not even for jobs the person applied to, and no moderator view
    shows it. It is in the data download and is deleted with the account.
    Released apps don't read or send it.
34. **Saved searches** (`20261217000400_saved_searches.sql`): table
    `public.saved_searches` (`id`, `user_id`, `name` at most 60 characters,
    not only spaces or line breaks, `filters` jsonb, `alert` `off`/`daily`,
    `last_seen_at`, `last_alert_at`, `created_at`, `updated_at`), owner only (select,
    insert, update, delete; anon nothing). `filters` holds the Find work
    filters as the website writes them into its address: an object of at
    most 15 keys `a`-`z` (1-20 letters) with text values of at most 200
    characters, else 400 (`23514`, `hint: bad_filters`) for every writer;
    the website ignores keys it doesn't know, so a new filter needs no
    migration. At most 10 per person: the 11th is refused with 403
    (`42501`, `hint: too_many_searches`), counted under a per-person
    advisory lock, so two saves at the same moment can't both pass. A
    client's `last_seen_at` is replaced by the server's time (the website
    sends it when the search is opened, and counts the matching jobs
    created after it as "new"); `last_alert_at` is server only (kept for
    the alert emails); `id` and `user_id` can't change (`id_fixed`). In the
    data download (`saved_searches`) and deleted with the account.
    Released apps don't read or send it.
35. **Alert emails** (`20261217000500_search_alerts.sql`): a saved search
    with `alert` `daily` gets its new jobs by email once a day, as a fourth
    email group `alerts` (see *Email notifications*, *Alert emails*). The
    website's Find work filters have a copy in SQL, `private.job_matches`,
    checked against the website's with the shared cases in
    `supabase/tests/fixtures/job_filter_cases.json`; `private.jobs_visible_to` and
    `private.saved_search_digest` read who may see a job without
    `auth.uid()` (empty in a cron job). `private.email_alert_items` records
    which searches an email covered; `private.alert_checks` who was checked
    and had nothing new (deleted with the account). `email_unsubscribe` takes `alerts`
    (and `all` includes it). `private.email_config.alerts_keep` (default 25)
    is the quota room alerts leave to the notification emails.
    `email_texts`, `email_run`, `email_unsubscribe` and
    `private.saved_searches_guard` (switching a search's alert on, or opening
    a search whose alerts paused, moves its `last_alert_at` to now) are
    redefined from their newest bodies.
36. **A later birth year checks the worker's applications again**
    (`20261220000000_age_rechecks.sql`): when a worker's birth year is set
    or moved later (by the worker in Settings, or by an operator's
    correction), every job they have a pending, accepted or in-progress
    application on is checked again: they no longer fit it when their age
    (`private.worker_max_age`) is under its `min_age`, or under 18 on a job
    whose times break the hours for people under 18 (item 29, one test,
    `private.outside_youth_hours`, shared with `jobs_youth_hours`). As when
    `min_age` is raised, pending applications are closed and accepted places
    cancelled (both `rejected`, the job's applications locked first), and
    the worker gets "Application closed" / "Place cancelled" saying the job
    has age rules they no longer meet after the change to their year of
    birth. Work in progress is not ended: the employer gets `job_age_rules`
    "Age rules not met" (someone working on the job no longer meets its age
    rules; no name, no age) asking them to give only work the rules allow
    and to press Confirm completion in My jobs when it is done or to end
    it, and the worker gets "Age rules not met" too; only when this change
    made them stop fitting, so saving again tells nobody twice. The
    youth-hours check on later job edits (`hint: youth_hours_started`) keeps
    the job's times within the limits meanwhile. An earlier or cleared year,
    or a worker who still fits, changes nothing. Not in the moderators'
    queue, which lists reports only.
37. **Admins** (`20261222000000_admins.sql`):
    accounts in `public.admins` are moderators everywhere and can also edit
    or delete other people's jobs, delete posts and comments, limit an
    account's messaging to under-18s and name moderators, through
    `rpc/admin_*` (see *Admins* under Moderation), with every rule of a
    client's save still holding. `moderation_log` takes `action` `admin`
    and gained `details`; a new notification kind `moderation` tells the
    person concerned; a job a moderator deleted tells its applicants
    `job_removed` "Job removed by a moderator" (`private.jobs_before_delete`
    redefined).
38. **Admins, follow-ups** (`20261223000000_admin_followups.sql`): the
    applicants' "Job removed by a moderator" is emailed again (the
    applications group, its own line naming no job and nobody, the Closed
    tag; `private.email_group`, `private.email_texts` and
    `private.email_compose` redefined); an admin lifting a limit closes the
    account's reports as a moderator's Restore does; each admin row in
    `moderation_log` names the item in `details` (a job's title, a post's or
    comment's start, an account's name, as they were then); deleting a
    draft is refused (`draft_job`); a deleted account's name leaves the log
    (trigger `profiles_log_forget_name`). The admin functions that write the
    log are redefined; no table changes.
39. **A moderator's notices are emailed**
    (`20261224000000_moderation_emails.sql`): the employer's or author's
    `moderation` notices ("Job edited by a moderator", "Job removed by a
    moderator", "Post removed by a moderator", "Comment removed by a
    moderator") are in the account group, so "Your account" in Settings
    and its stop link govern them. Each has its own line and subject and
    the new Moderation tag; only the edited job's line names the job (its
    title as it is now, as "Job hidden after reports" does); never the
    post's or comment's text, the admin's reason or a name. Links: the job
    in My jobs, My jobs, the Community, and the post a comment was on while
    its author can still see it (else the Community). `private.email_group`,
    `private.email_link`, `private.email_items_for`, `private.email_texts`
    and `private.email_compose` redefined; no table changes.
40. **Nobody under 18 on the public website, employers are adults**
    (`20261224100000_minor_privacy.sql`):
    * Signed-out visitors (anon) never see the profile of anyone whose birth
      year says they may be under 18 (`private.possibly_minor`: the oldest or
      the current year given), whatever their Private profile setting, nor
      anything that hangs on it: their posts and comments (also in
      `public_feed`), reviews written by or about them, an employer's jobs.
      `profiles_select_anon` checks `private.shown_to_anon(id)` (anon has
      USAGE on schema `private` for it and EXECUTE on that one function;
      PostgREST doesn't expose the schema, so `rpc/shown_to_anon` is a 404);
      the other anon policies find the author's profile through it. Who liked
      a post (`post_likes.user_id`) isn't readable by anon any more; the
      counts in `public_feed` are unchanged. Signed-in members see what they
      saw before.
    * A worker under 18 signs up with `private_profile = true` (name "Jana
      N."), and a birth year change that makes a worker possibly under 18 who
      wasn't (their own later year, an operator's correction) switches a
      public profile to private and tells them: kind `profile_private`, "Your
      profile is now private" (no link, not emailed). They may switch it off
      again; signed-out visitors still don't see them. The migration did the
      same once for every worker already there
      (`private.minor_privacy_catch_up()`, which records whom it looked at in
      `private.minor_privacy_applied`, so running it again switches nobody
      back). Workers only: Private profile is their switch. An employer whose
      year says under 18 keeps their profile as it is for signed-in members,
      is off the public website like everyone under 18, and publishes nothing
      (below).
    * Sign-up as an employer needs a `birth_year` saying 18 or over
      (otherwise "Database error saving new user", like any refused sign-up).
      An employer without a birth year (accounts from before) or whose year
      says under 18 can't open a job (posting it open, publishing a draft,
      opening a closed one again: 403, `42501`, hint `adult_unconfirmed`, for
      every writer) and can't start a chat with anyone under 18 when the two
      have none yet (403 `adult_unconfirmed` on the new conversation, and in
      `contact_check`; a young person may still write first). Jobs already
      open stay open and chats go on. `rpc/confirm_birth_year {p_birth_year}`
      sets the year once: `"confirmed"`; refusals `not_employer`,
      `birth_year_set` (the account has one), `employer_under_18` (403) and
      `bad_year` (400, not a year from 1900 to this one). Writing the missing
      year into `private_details` directly is refused (403
      `adult_unconfirmed`, trigger `private_details_employer_year`); a year
      once given changes as before (only to a later one).
    * `rpc/profile_completed_jobs {p_user}`: the completed jobs on a profile (a
      worker's completed applications, or those on an employer's jobs), only
      the number, the same for every viewer (row-level security let a stranger
      count none). Signed out it answers only for a profile anon can read, else
      null; null for an account that doesn't exist.
    * Employer verification is closed on the server until the owner opens it:
      `request_verification` refuses with 403 hint `verification_closed`, and
      ID uploads with `uploads_closed` (`private.id_upload_refusal`, which the
      upload policy and the upload trigger use). See *Opening verification on
      the website*.
    `private.handle_new_user`, `private.contact_refusal`,
    `private.refuse_contact`, `public.request_verification`,
    `private.id_upload_refusal` and `private.id_documents_check_upload` are
    redefined from their newest bodies.
41. **Reviews are moderated, an employer reviews only work that happened,
    work under way can be cancelled** (`20261224200000_review_safety.sql`):
    * **Reviews can be reported, hidden and removed.** `reports.target_kind`
      takes `review` (anyone signed in, the person it is about too; the
      reviewer's own report is closed when filed). `reviews` gained
      `hidden` and `deleted` (both false; a client can set neither, and
      reviews still have no update). Three reporters hide a review as they
      hide a post, with no notice; a moderator decides in Reports
      (`mod_resolve_report` / `moderation_resolve` take `review`: Restore
      shows it again, Uphold hides it; nobody decides a review they wrote
      or one about them). `moderation_queue` shows it as `<stars>/5` and
      the comment, with `account_id` its reviewer and the new last column
      `about_id` (whom it is about; null for other kinds).
      `rpc/admin_delete_review {p_review, p_reason}` removes one for good
      (`deleted`; the reviewer gets `moderation` "Review removed by a
      moderator", the log `details {"excerpt"}`: the start of the comment,
      or its stars). A hidden or removed review is read by nobody but its
      reviewer (row-level security), is out of `public_jobs`' rating and
      count for everyone, and out of `reviews_received` in
      `rpc/export_my_data`. A reported review an account deletion removes
      is kept for the moderators, and its id can't be reused, as for posts.
    * **An employer reviews a worker only after the worker confirmed the
      job** (`applications.worker_confirmed_at`, `rpc/confirm_completed`):
      before that the insert is refused, 403 `not_confirmed` (Accept, Start
      and Confirm completion in a minute, or a jump from pending to
      completed, no longer open a review of someone who never worked). A
      worker's review of the employer is as before. And no client moves an
      application to `in_progress` or `completed` before the job's first
      day (`jobs.start_date` in Prague, when it has one): 403
      `before_start`. The operator (service key) isn't held to it.
    * **Either side cancels work under way**: `applications.status` takes
      `cancelled`, from `in_progress` only, by the worker or the employer,
      with an optional `cancel_reason` (at most 150 characters, 400
      `reason_long`); the server records `cancelled_by` (`worker` or
      `employer`). Cancelled is final: no payment, no reviews, no
      confirmation. The worker is told "Place cancelled" (`The employer
      cancelled the work on "<title>".`; emailed as every "Place cancelled",
      without the reason), the employer `application_withdrawn` "Work
      cancelled" (`<name> cancelled the work on "<title>".`; **not
      emailed**: `private.email_group` knows no such title), each followed
      by ` Reason: <reason>` when one was given. The reason is a message to
      the other side, so it is refused (403 `reason_refused`; the cancel
      without one still works) across a block and where
      `private.contact_refusal` says the canceller may not write to the
      under-18 on the other side. "Review removed by a moderator" isn't
      emailed either.

    Redefined from their newest bodies: `private.applications_guard`,
    `private.applications_after`, `private.can_review`, the report helpers
    (`reports_auto_hide`, `reports_snapshot`, `report_target_owner`,
    `report_target_live`, `report_target_live_of`, `report_snapshot_text`,
    `reported_id_guard`, `keep_reported_row`), `moderation_queue`,
    `moderation_resolve`, `mod_report_queue`, `mod_resolve_report`,
    `private.notification_names_as`, `private.notification_name_slot`,
    `export_my_data` and `public_jobs`. New: `private.reviews_guard` and
    `private.applications_guard_work` (triggers), `private.review_text`,
    `private.review_subject`, `private.work_cancel_reason`. Columns are
    added at the end of their tables.
42. **Marketing** (`20261226000000_marketing.sql`): Gigvanta's own
    advertisements. Eight tables (`marketing_settings`, one row;
    `marketing_campaigns`, `marketing_ads`, `marketing_accounts`,
    `marketing_metrics`, `marketing_events`, `marketing_signups`,
    `marketing_spend`) reached only by the service key and the admins'
    `rpc/marketing_*` (row-level security on, no policies, no client
    grants); a private Storage bucket `marketing` that the service key
    writes and admins download (policy `marketing_select_admin`, which
    asks `public.am_i_admin()`). A
    trigger on `marketing_ads` lets only an admin approve, reject,
    schedule, unschedule or withdraw an ad, for every key; the paid-ads
    budget is held at 0 by a check constraint. The trigger
    `marketing_attribution` on `auth.users` counts a sign-up from a
    campaign's link per Prague day, source and role and takes the link out
    of the account's sign-up details; the trigger of the same name on
    `auth.identities` takes it out of the copy Auth keeps there (see
    *Marketing* below). No existing function is redefined.
43. **A deleted job keeps its chats, a limited account under 18 is limited
    too, job edits are no channel to applicants**
    (`20261227000000_safety_highs.sql`):
    * **No chat or message is lost to a job deletion** (the employer's
      DELETE on `jobs`, `rpc/admin_delete_job`, or the service key). A job's
      chat between two people with no general chat becomes their general
      chat, as before; one between two people who already have a general
      chat (it used to be deleted, messages, reported ones too, and all)
      stays, with `job_id` null and the new `conversations.former_job_id`
      set to the deleted job's id (no foreign key). Reports about its
      messages keep their text and account and keep counting toward the
      three reporters. A pair has one general chat (`job_id` and
      `former_job_id` null) and one chat per job, as before:
      `conversations_pair_job_key` is now a unique index over the chats
      whose `former_job_id` is null (a second general chat is still 409).
      Kept chats have no unique index (a first version of the file had
      one, `conversations_pair_former_job_key`, that made a job under a
      deleted job's id undeletable; it is dropped). A deleted job's id
      can't come back from a client any more (below), but the server
      could re-insert one. `conversations.job_id` is `ON DELETE SET NULL`.
      Clients look a general chat up with `job_id=is.null` **and**
      `former_job_id=is.null`.
    * **A chat is about a job of one of the two**: a new chat whose
      `job_id` isn't a job of `user_a` or `user_b` is 403 (`42501`, no
      hint; trigger `conversations_job_check`). `former_job_id` is the
      server's: a client setting it on an insert or changing it is 403.
    * **The limit after reports holds whatever the account's age.**
      `private.contact_refusal` looks at `private.is_restricted` before the
      sender's own age, so an account that counts as under 18 (a worker's
      self-declared birth year) and is limited, after reports or by an
      admin, gets `restricted` toward anyone under 18: on a message, on a
      new chat (403, `X-Gigvanta-Refusal: restricted`, counted under
      `contact_check`) and from `rpc/contact_check`. Such an account goes
      the way an adult does there: both limits are checked before the
      answer, and each `contact_check` about someone new counts (429 over
      the limit), so the answer can't sort profiles into under and over 18
      without limit. A young person who isn't limited still writes to
      anyone, with no other rule, and their `contact_check` is always null
      and uncounted.
    * **Job notices**: an applicant under 18 whose employer's account is
      limited (after reports, by an admin or by a moderator's uphold:
      `private.contact_refusal` says `restricted`) is told without the
      job's title:
      `The pay for a job you applied to has changed.` (no amount either: the
      employer chooses it, and `jobs.payment` takes any 10-digit number, a
      phone number say; the limited employer itself can't change the pay of
      such a job, see the job's own text below, so this is a moderator's
      change), `A job you applied
      to is no longer taking applications. The employer can still accept
      yours, or you can withdraw it from My applications.` (or `... Its last
      day has passed.`), `A job you applied to is now only open to people
      aged <n> or over, so your place was cancelled.` (`... your application
      was closed.`), `A job you applied to was removed by the employer, so
      your application was closed.` (`... by a Gigvanta moderator, ...`),
      `A job you applied to was reported and is hidden. Nobody new can be
      hired for it until a Gigvanta moderator has reviewed it.`
      (`private.tell_job_hidden`, after reports or a moderator's uphold; the
      employer's own notice names the job as before). Same kinds, titles
      and links as before. "Pay changed" and the employer's "Job closed"
      come at most one unread a day per job and applicant: while the last
      one, from the last day, is unread, its text is brought up to date
      instead of a new one; once it was read, the next change is a new
      notice. A pay cut (or a change of pay type) is a new notice at the top
      even while the last one is unread, since it may have been seen in the
      list, up to three "Pay changed" a day per job and applicant; past
      that it is brought up to date in place too. The nightly close is told
      as before.
    * **The employer's other notices** go the same way where
      `private.contact_refusal` says `restricted`: `A job you applied to: accepted`
      (`rejected`, `in progress`, `completed`, `shortlisted`), `The employer
      cancelled your place on a job you applied to.`, `The employer
      cancelled the work on a job you applied to.` (same kinds and titles).
      A review's notice there names neither the reviewer nor the job: `You
      were rated <n>/5 for a job.` (the reviewer stays its `actor_id`), and
      a review with a comment is refused (403 hint `comment_refused`, as a
      cancel reason is `reason_refused`); the stars alone still go. The
      refusal comes only for a review that would otherwise be saved (the
      caller's own, about a completed job of the two, neither blocking the
      other); any other review gets row-level security's 403, as before,
      whoever it is about, so it can't be used to find out who is under 18.
    * **Comments**: a limited account's comment on a post by someone under
      18, or a change to the text of one it wrote there, is 403 hint
      `restricted` (`private.post_comments_safety`, before the rate limit);
      deleting its comment still works. A new comment is refused so only on
      a post the account may comment on (`private.post_visible`); on any
      other, row-level security answers as before. Signed-out visitors
      don't see such posts anyway, so the refusal tells nothing new.
    * **Emails**: an email reads the job's title when it is sent, not the
      notice's text, so `private.email_items_for` now leaves the job out
      (the line's `.nojob` twin: `Jedna z vašich přihlášek byla uzavřena.`)
      when the job's employer is limited toward the recipient at send time.
    * **Only `restricted`** leaves a title or a review's comment out: a
      first version of the file did so for any refusal, so an employer
      from before birth years were asked (`adult_unconfirmed`) or one whose
      year was corrected (`minor_reply_needed`) lost their titles and
      review comments too, though nothing limits their job's text (which
      the applicant reads live anyway). A cancel reason (`reason_refused`,
      `20261224200000_review_safety.sql`) is refused for any refusal, as
      before.
    * **The job's own text and numbers**: a limited employer can't change
      the title, description, skills or duration of a job someone under 18
      applied to (any status) or chats about, nor its pay or pay type, its
      dates, weekdays and times, its location, category, experience,
      duration kind or remote tick, nor lower its minimum age: 403 hint
      `job_text_locked` (trigger `jobs_text_lock`). They read all of it
      live in My applications, on the job's page (a closed job only its
      applicants can read: a private board) and beside the chat about it,
      with the title-less notices as pings; a pay of 777123456 shows as
      "777 123 456 Kč/h", the way a phone number is written, and each
      change pings them "Pay changed", so a cap on the amount wouldn't do.
      Moving the dates is refused too (also when Schedule details only
      follows the schedule): the employer closes or deletes the job and
      posts a new one. Closing, opening, raising the minimum age (it only
      closes the applications of those too young), deleting and a
      moderator's `rpc/admin_update_job` still go; once the limit is
      lifted, edits do too. Jobs with adult applicants only are edited as
      before. (A remote tick `jobs_online_remote` sets on an online job,
      and a legacy category's new name, count as no change.)
    * **A deleted job's id is never a job's again**: no client, limited or
      not, the job's own employer included, can insert a job under it
      (409, code 23505, "this id is already in use: it was a deleted
      job's"; also an upsert). Old notices and kept chats link to it, the
      website shows the notices with the job's title as it is now, and an
      email names the job its notice links to when it is sent, so a second
      account's closed job under that id (one nobody can read) put its
      title, a phone number say, into a minor's email about the job a
      limited employer deleted. Every deleted id is kept in
      `private.deleted_job_ids` (the id and when, nothing else; no client
      access), filled by the trigger `jobs_deleted_id` (after delete) and
      checked by `jobs_deleted_id_check` **after** the insert: an insert or
      upsert sent while the job is being deleted waits for the deletion at
      the unique index and only then inserts, so a check before it saw the
      job still there and let it through (a first version of the file
      refused it only to the limited employer itself, before the insert,
      and lost that race). Jobs deleted before the file are found by the
      ids notices of a job's kinds and kept chats still point at. The
      server's own writes (service key) aren't refused. The website never
      sends a job's id; the desktop app re-sends an insert it never heard
      back about under the same id, and when that job was deleted
      meanwhile it removes its copy and says it was deleted.
    * **A later birth year** that closes an application
      (`private.private_details_age_rules`) tells the worker without the
      job's title where its employer is limited toward them: `A job you
      applied to has age rules that you no longer meet after the change to
      your year of birth, so your place was cancelled.` (`... so your
      application was closed.`, and "Age rules not met" for work under
      way).
    * **Names**: a limited account can't change its name: a change of
      `private_details.full_name` is 403 hint `name_locked` (trigger
      `private_details_name_lock`) until the limit is lifted. Its name is
      shown live in the chat list and chats of the people under 18 it wrote
      to, so a new one would be a message to them. The rest of its details
      still save, and `private_profile` (the shortened name) still changes.
      A name changed for it (an operator's clean-up with the service key,
      or the shortened name of a private profile) reaches every notice it
      caused, those of people under 18 too
      (`private.profiles_rename_notifications`, as before: a first version
      of the file kept the old name in theirs, so a clean-up never reached
      them). The website looks up today's names and job titles for every
      reader, people under 18 too (a first version showed them the texts as
      stored, so a moderator's edit of an offending title never reached
      them); a title-less notice stays title-less.
    * **Reported jobs deleted by their owner** (a job below the hiding
      threshold can be deleted) keep their account in the moderators' queue:
      `private.report_target_owner` falls back, last, to the account the
      report's copy recorded (`private.report_snapshots.owner_id`; the
      newest one), so `account_id` in `moderation_queue` and
      `rpc/mod_report_queue` is no longer null for them.

    Redefined from their newest bodies: `private.contact_refusal`,
    `private.conversations_safety`, `public.contact_check`,
    `private.conversations_guard`, `private.jobs_before_delete`,
    `private.jobs_after_update`, `private.applications_after`,
    `private.applications_shortlist_notice`, `private.reviews_after_insert`,
    `private.profiles_rename_notifications`, `private.email_items_for`,
    `private.tell_job_hidden`, `private.report_target_owner` and
    `private.private_details_age_rules`. New: `private.job_notice`,
    `private.job_read_by_minors`, `private.conversations_job_check`,
    `private.post_comments_safety`, `private.reviews_comment_check`,
    `private.private_details_name_lock`, `private.jobs_text_lock`,
    `private.jobs_deleted_id` and `private.jobs_deleted_id_check`
    (triggers), and the table `private.deleted_job_ids`. The column is
    added at the end of `conversations`. A client's change to a chat's
    `last_message_at` is ignored: only a new message moves a chat up. The
    desktop app (schema v18) and the website follow: the same lookups, the
    same notices and refusals offline, and a chat kept from a deleted job
    is labelled as such.
44. **Production is checked every 30 minutes; admins can suspend an
    account** (`20261227100000_health_report.sql`,
    `20261227100100_suspension.sql`; item 43 is the change before them):
    * `private.health_report()` (security definer, counts only: never a
      name, an id or any text) returns `{version: 1, checked_at, safety:
      {minors_public, employers_unconfirmed_open_jobs,
      reported_reviews_visible, youth_jobs_outside_hours,
      health_role_exposed}, watch:
      {youth_jobs_without_times}, net_queue_readable, notes: {net_queue,
      health_role}}`. `minors_public` counts possible minors whose profile
      signed-out visitors can read, from the anon grant, row level security
      and the profiles policies for anon as they are in the database (read
      from `pg_policies`, so a policy changed later is checked too);
      `employers_unconfirmed_open_jobs` employers without a confirmed adult
      birth year (`private.employer_unconfirmed`) who own a visible open
      job; `reported_reviews_visible` visible reviews reported by 3 or more
      different people whose reports aren't dismissed;
      `youth_jobs_outside_hours` visible open jobs open to under-18s whose
      times break the youth limits (`private.outside_youth_hours`);
      `health_role_exposed` while `gigvanta_health` can log in, how many
      things beyond the report are in its reach (below);
      `youth_jobs_without_times` (reported only, until stage 5) visible open
      youth jobs that give no start or end time. `.github/workflows/health.yml`
      reads it every 30 minutes and fails on any safety count above 0
      (`supabase/tools/health_check.py`); see *Production health check*.
    * The role `gigvanta_health`: granted USAGE on schema `private` and
      EXECUTE on `private.health_report()` only, **never a password** in the
      repository; `statement_timeout` 30 s, at most 3 connections. A role
      that can log in also gets everything PUBLIC has, and on Supabase's
      image that includes `pgsodium.mask_role` (security definer, owned by
      the superuser, runs a GRANT built from its arguments: any role can make
      itself a member of `postgres`) and pg_net's queue (keys in its
      headers). So it is created **NOLOGIN**, and
      `private.health_role_refresh()` lets it log in only while
      `private.health_role_blockers()` is empty: no security definer
      function but the report, no right on any table, view or sequence
      (pg_cron's own tables and pg_stat_statements aside) and no role
      membership in its reach, in any schema it can use. Otherwise it takes
      the login away (also one switched on by hand) and the note says why.
      Created in a DO block that records the outcome in
      `private.health_notes` (`health_role`: `ready`, or `no login: …` with
      the blockers), so the migration can't fail on a platform that refuses
      it.
    * pg_net's tables (`net.http_request_queue`, `net._http_response`) grant
      everything to PUBLIC, and the queue holds request headers (keys).
      `private.health_close_net_queue()` gives `postgres` its own grant (the
      email job and the ID-document clean-up use the tables as `postgres`)
      and only then revokes PUBLIC, anon and authenticated; it works only
      for the tables' owner. On the hosted project `supabase_admin` owns
      them, so the migration (run as `postgres`) only notes `net_queue`:
      `kept: …`, the report says `net_queue_readable: true` and the
      workflow warns (not fails). Until that changes, keep the Resend key
      out of Vault until stage 4's email sender exists.
    * **Suspension.** `rpc/admin_suspend_account {p_user, p_reason,
      p_until}` (admins; `private.suspension_settings.moderators_may_suspend`
      can let moderators too, never against a moderator; a suspended
      moderator has no moderator rights at all until the suspension ends:
      `private.is_moderator` answers no while `private.is_suspended`, the
      `moderators` row stays) records it in
      `private.suspensions`, sets `auth.users.banned_until` (`p_until`, or
      100 years as GoTrue's own "ban forever") and deletes the account's
      `auth.sessions` and `auth.refresh_tokens` (a password sign-in then
      answers 400 `user_banned`, a refresh fails), hides its open jobs,
      visible posts and visible comments (`hidden = true`, each recorded in
      `private.suspension_items`; applicants of a hidden job get
      `job_hidden` "Job on hold" without a reason and without the job's
      title, never "hidden after reports": `private.jobs_hidden_changed`
      skips `private.tell_job_hidden` for a suspension, and leaves that
      function to its newest body), logs it (`moderation_log` `admin` / `suspend`, the reason
      as `note`, `details {name, suspension, until, hidden, signed_out}`)
      and tells the account (`account_suspended` "Account suspended", with
      the end, that it is signed out until then, that a copy of its data or
      deleting it goes through the contact address, the address and the
      reason; in the app only, not emailed). Nothing is deleted. If the platform ever refuses the auth
      writes, the result says `signed_out: false` and the database guard
      below still holds.
    * While suspended, the trigger `a0_suspension_guard` (named to run first)
      refuses with 403 hint `suspended` anything the account writes from the
      API, also through an RPC, that would put new text or content in front
      of others: new messages, conversations, applications, jobs, posts,
      comments, likes, reviews and verification requests; changing a
      message's text, a job (except closing it), an application (except
      withdrawing or rejecting), a post, comment or review (except deleting
      it), any profile column except making a public profile private (an
      allowlist: a column added later is refused too), any change to a
      conversation (`last_message_at` would lift old chats up others'
      lists), and `private_details.full_name` (it becomes the shown name).
      Reports, blocking, reading, notifications,
      saved jobs and searches, email settings, `export_my_data` and
      `delete_my_account` stay allowed by the guard; what the server,
      admins, moderators and the operator do is never refused. (In practice
      the ban signs the account out, so they work only until its last access
      token expires, an hour at most; after that a copy of the data or
      deleting the account goes through the contact address, and the
      `account_suspended` notice says so.) The guard first takes a shared
      advisory lock on the account (`pg_advisory_xact_lock_shared`), the key
      `admin_suspend_account` and `admin_lift_suspension` take exclusively:
      a job, post or comment saved while a suspension is being made commits
      first and is hidden and recorded with the rest, and a write sent while
      it is being saved waits for it and is refused. `a1_suspension_keeps_hidden`
      takes the same shared lock on the owner before it lets a job, post or
      comment back into view (a moderator's restore, an admin reopening a
      job): one still open when a suspension starts makes the suspension
      wait and is then hidden and recorded, and one sent while a suspension
      is being saved waits for it and stays hidden, recorded.
    * While the job's employer is suspended (or the caller who caused it
      is), a notice to anyone else of kind `application_status`, `job`,
      `job_closed` or `job_removed` is rewritten by the BEFORE INSERT
      trigger `a0_suspension_plain_notice` on `notifications`: no job title,
      none of the employer's words (a cancel reason) and `link_id` null, so
      an email of it uses the title-less `.nojob` line. The bodies: "One of
      your applications wasn't accepted." (`Application rejected`), "One of
      your places was cancelled.", "One of your applications was
      accepted. / closed. / shortlisted. / updated.", "The pay for a job you
      applied to has changed.", "A job you applied to is no longer taking
      applications. You can withdraw your application from My
      applications." (not "the employer can still accept yours"), "A job
      you applied to was removed, so your application was closed." The
      website shows them in either language.
    * `private.job_notice` (every applicant notice about a job: closing,
      pay, removal, "Job on hold" after reports) also uses its title-less
      line while the job's employer is suspended, and then never brings an
      unread notice up to date in place (it would take the job's current
      title); `private.email_items_for` leaves the job's title out of an
      email made while its employer is suspended, also for a notice from
      before the suspension. While suspended, the account uploads no ID
      files (`private.id_upload_refusal` and the upload trigger:
      `suspended`, also through an upload link made earlier) and its
      verification can't be approved (403 `account_suspended`, trigger
      `a2_suspension_no_badge`). An admin may edit or delete a job that only
      the suspension hides (`private.jobs_hidden_lock`; a job reports hid
      stays `job_hidden_locked`), so its text can stop reaching its
      applicants without lifting the suspension. `moderation_resolve` takes
      the owner's suspension key before the item's row, so a restore and a
      lift at the same moment never deadlock.
    * `rpc/admin_lift_suspension {p_user, p_reason}` clears the ban and
      shows again exactly what the suspension hid, except what reports hid
      meanwhile (an upheld report, or 3 reporters whose reports aren't
      dismissed: those stay hidden, `kept_hidden`); a job hidden before the
      suspension isn't recorded and stays hidden (unless a moderator
      restored it meanwhile, see below). A moderator (when moderators may
      suspend) can't lift a moderator's suspension (403 `is_moderator`) or
      one an admin imposed (403 `admin_suspension`). The log gets
      `lift_suspension`, the account "Suspension lifted". A suspension whose
      `p_until` passes ends the same way through the pg_cron job
      `gigvanta-suspensions` (every 10 minutes; log `suspension_ended`);
      the guard and GoTrue stop at the end date by themselves. While the
      suspension is open, the trigger `a1_suspension_keeps_hidden` (jobs,
      posts, comments) keeps everything of the account hidden whatever would
      show it: a moderator's `restore` of a report resolves the report and
      leaves the item hidden until the lift shows it, also an item reports
      had hidden before the suspension (it is recorded then, so the lift
      shows it), and a job an admin reopens is hidden and recorded too.
    * An account deleted while suspended and signed up again with the same
      email (`private.deleted_accounts` keeps the email's hash for a year,
      and the open suspension keeps a copy, `private.suspensions.email_sha256`,
      until it ends) is suspended again at once (trigger `suspension_carry_over` on
      `profiles`): the same reason and end, in the name of the admin who
      suspended the first, signed out, logged (`details.carried_over_from`)
      and told. (A messaging restriction can't follow the same way: its row
      goes with the deleted account.)
    * Also `rpc/admin_suspension {p_user}`, `rpc/admin_list_suspensions`,
      `rpc/my_suspension` and `rpc/suspension_contact` (also signed out);
      `admin_find_users` gains `suspended` and `suspended_until`. See
      *Suspending an account*. On the website, admins suspend and lift from
      Moderation → Users (`#/moderation/users`, also linked from a report
      about an account); a refused sign-in says "Your account is suspended"
      with the contact address on the website and in the desktop app; a
      refused write says it with the address on the website, and in the
      desktop app points to the contact details on Gigvanta's website.
    * Not in a migration, but shipped with it: password-reset codes have
      **8 digits and work for 15 minutes** (`config.toml` `otp_length = 8`,
      `otp_expiry = 900`; the local stack's Auth the same through
      `GOTRUE_MAILER_OTP_LENGTH` / `GOTRUE_MAILER_OTP_EXP`;
      `tests/test_reset_code.py`). The hosted project changes in the
      dashboard together with the email templates
      (`templates/README.md`); until then it sends 6 digits for an hour,
      which still works: the website takes a code of 6 to 10 digits and the
      desktop app sends whatever code is typed (the server checks it). A session that an email
      link carries in its fragment is ended at once by the website
      (`logout?scope=local` with that link's token), and its tokens leave
      the address bar before anything else runs.
    Redefined from their newest bodies: `public.admin_find_users` and
    `private.is_moderator` (`20261222000000_admins.sql`),
    `private.jobs_hidden_changed` (`20261211001000_youth_safety_fixes.sql`,
    skipping `tell_job_hidden` while a suspension hides a job),
    `private.id_upload_refusal` and `private.id_documents_check_upload`
    (`20261224100000_minor_privacy.sql`), `private.jobs_hidden_lock`
    (`20261211001000_youth_safety_fixes.sql`), `private.job_notice` and
    `private.email_items_for` (`20261227000000_safety_highs.sql`) and
    `public.moderation_resolve` (`20261224200000_review_safety.sql`).
    `private.tell_job_hidden` itself is left alone (other changes, such as
    `20261227000000`, redefine it). New tables are private; no existing
    table's columns change. New triggers on existing tables (check their
    order against any other change that adds triggers there):
    `a0_suspension_guard` (BEFORE INSERT OR UPDATE) on `messages`,
    `conversations`, `applications`, `jobs`, `posts`, `post_comments`,
    `post_likes`, `reviews`, `profiles`, `private_details` and
    `employer_verifications`; `a1_suspension_keeps_hidden` (BEFORE UPDATE of
    `hidden` / `status`) on `jobs`, `posts` and `post_comments`;
    `a0_suspension_plain_notice` (BEFORE INSERT) on `notifications`;
    `suspension_carry_over` (AFTER INSERT) on `profiles`;
    `a2_suspension_no_badge` (BEFORE UPDATE OF `state`) on
    `employer_verifications`; and `suspension_remember_email` (AFTER INSERT
    OR UPDATE OF `email_sha256`) on `private.deleted_accounts`.

45. **Sign-ups from organic posts are counted**
    (`20261227200000_marketing_organic.sql`; it follows item 44 and changes
    item 42's functions): the generator links an ad without a campaign with
    `utm_campaign=organic-YYYY-MM` (the month it was made), and the trigger
    `marketing_attribution` counted only a campaign's link name, so those
    sign-ups were dropped. `private.marketing_attribution()` now also counts
    `organic-YYYY-MM` when the month is this one or the last one in Prague
    (`private.marketing_organic_now`; two names at any moment, so sign-up
    details can't fill `marketing_signups` with made-up names); the rest is
    as before (the source and role, both keys out of the details on every
    write, never stopping a sign-up; still a count, never a person). A
    campaign can't take a link name starting with `organic-` (trigger
    `marketing_campaigns_organic` on `marketing_campaigns`, 400
    `campaign_utm`, for the service key too; a campaign that already had one
    keeps it). `rpc/marketing_analytics` marks each sign-up row `organic`
    (true for `organic-YYYY-MM`, with `month` and no campaign) and
    `rpc/marketing_list_campaigns` never counts an organic row as a
    campaign's. Redefined: `private.marketing_attribution`,
    `marketing_list_campaigns`, `marketing_analytics` (same signatures and
    grants). New: `private.marketing_is_organic`,
    `private.marketing_organic_now`, `private.marketing_campaigns_organic`
    (trigger). No table changes and nothing in the auth schema.

46. **Moderators are adults, profiles of young people are for the people
    they deal with, slower contact between young people, and what a client
    writes can't claim more than it did** (six files, in this order; each
    safe to run again):
    * `20261228000000_staff_checks.sql`. A moderator whose year of birth
      says they may be under 18 (`private.possibly_minor`: the oldest or the
      current year) has no moderator rights, like a suspended one: every
      `mod_*` call and every moderator-gated path answers 403 hint
      `not_moderator`, and `am_i_moderator` says false (the `moderators` row
      stays; a corrected year gives the rights back). Admins are unchanged.
      `admin_add_moderator` refuses an account whose year is missing or says
      under 18 (403 hint `moderator_minor`, "moderators must be 18 or over by
      their year of birth"). `mod_report_queue` leaves out reports about the
      caller (their own post, job, comment, message, review or account) for
      a moderator; an admin still sees them, marked `own_case`.
    * `20261228000100_profile_visibility.sql`. Signed in, the profile of
      someone who may be under 18 is shown only to themselves, to people
      related to them (`private.related_to`: an application between them
      either way in any status, a chat in which they have written (since
      `20261228000500`), or a review either way, and no block; posts and
      comments make no relationship) and to admins and moderators
      (`private.is_staff`). Adults' profiles are shown to every signed-in
      member as before. The policy `profiles_select_auth` calls only definer
      helpers (`private.shown_to_member`, `private.related_to`,
      `private.is_staff`, granted to `authenticated`). `public_feed` takes
      the author line from `private.feed_author` (the display name, already
      "First L." for a private profile, and the colour; granted to `anon` and
      `authenticated`), so a post stays readable with its author line when
      the profile is hidden; the posts policies still decide which posts are
      there (signed out: none of anyone who may be under 18).
      `rpc/profile_completed_jobs` answers null for a profile the caller
      can't see. **Every new worker starts with a private profile** ("First
      L."); employers as before; **existing adults keep their choice**.
      **Nobody who may be under 18 has a public profile**: a year that makes
      a worker possibly under 18 always makes the profile private (with the
      `profile_private` notice, which no longer offers switching it off),
      and making it public is refused for every writer, the service key too
      (403 hint `minor_private`, "People under 18 always have a private
      profile on Gigvanta."). Once, every such worker still public was made
      private and told (the migration prints the count; none expected).
      **A restricted account's profile text** (bio, location, skills,
      experience; since item 47 only a moderator's or admin's restriction)
      is shown to nobody while `private.is_restricted` says so:
      the text moves to `private.restricted_profile_text` (no client access)
      and the columns read `''`; lifting the restriction (admin, moderator
      restore, or anything that sets `lifted_at`) writes it back, so nothing
      is lost. While restricted the account's own change to those columns is
      refused (403 hint `profile_text_locked`), whatever the client (old
      desktop builds too), and reading profiles costs nothing extra.
      Moderators and admins keep the reported text through the report
      snapshots; `rpc/export_my_data` gains `profile_text_held` (the held
      text, or null). Accounts restricted when the migration ran had their
      text held then.
    * `20261228000200_teen_friction.sql`. The numbers are in one row,
      `private.minor_contact_settings` (no client access); the owner changes
      them in the SQL editor, for example
      `update private.minor_contact_settings set new_chats_per_day_new = 3,
      new_chats_per_day = 10, new_account_days = 14, minor_reporters = 2;`
      (those are the defaults: **3 new chats a day with young people for an
      account younger than 14 days, then 10 a day, and 2 young reporters**).
      A young sender (unlimited) who opens a chat with someone who may be
      under 18 and has no chat with them yet counts a `minor_chat` event;
      over the cap: 429 hint `rate_limit`, details `minor_chat`. Chats with
      adults aren't counted. Between two young people, the one who wrote
      first sends one message and then waits for a reply (403 hint
      `teen_reply_needed`); once both have written, both write freely. For
      an adult, or a limited account, someone they can't see (no such
      account, or someone who may be under 18 with no relationship to them)
      gets one answer: `rpc/contact_check` returns `{"refusal":
      "unavailable"}` and a new chat is refused with 403 and
      `X-Gigvanta-Refusal: unavailable` (no foreign-key 409), both counted
      as `contact_check`; a young caller who isn't limited still hears null,
      uncounted. Reporters are counted by a normalised email
      (`private.email_key`: lower case, trimmed, no `+tag`, and for
      gmail.com / googlemail.com no dots and the one domain); a deleted
      account's key is kept in the new column
      `private.deleted_accounts.reporter_sha256` (trigger
      `deleted_accounts_reporter_key`, BEFORE INSERT, while `auth.users`
      still has the address; older rows fall back to `email_sha256`). A
      young sender reported by `minor_reporters` (2) people who may be under
      18 (`private.account_minor_reporters`; a deleted reporter by
      `deleted_accounts.was_minor`) is limited; 3 reporters of any age still
      limit anyone, new accounts' reports included.
    * `20261228000300_integrity.sql`. A client's new message is stored
      unread (trigger `messages_client_insert`, BEFORE INSERT on `messages`).
      A client's new chat can't be dated in the future: `last_message_at` is
      kept at or below now() (null stays null; not forced to null, since the
      desktop's local column is NOT NULL); the trigger `conversations_guard`
      is now BEFORE INSERT OR UPDATE. Comments and likes are read only where
      their post can be (`post_comments_select_auth`,
      `post_likes_select_auth` with `private.post_visible`: not under a
      hidden or deleted post, nor across a block with its author); everyone
      still reads their own. An open or closed job can't go back to draft
      (trigger `jobs_no_back_to_draft`, clients only, 403 hint
      `no_back_to_draft`). Applying again after withdrawing is allowed twice
      per application (`private.application_reopens`,
      `private.application_reopen`); the third time is 403 hint
      `reopen_limit`, and each reopening counts as an `application` for the
      rate limit.
    * `20261228000400_suspension_followups.sql`. An email sent after a
      suspension leaves out the suspended sender's name (application and
      message notices; the job title was already left out). A suspended
      employer deleting or editing a job its suspension hid hears 403 hint
      `suspended` with the suspension message (a job reports hid still
      answers `job_hidden_locked`). While the employer is suspended, a job's
      daily notices (an admin's pay edits) stop at three a day per kind and
      title. A sign-up with the email of a suspended, deleted account
      carries the suspension over but still gets one short session from
      Auth, which every write refuses (hint `suspended`); the website and
      the desktop app call `rpc/my_suspension` right after sign-up and show
      the suspended screen.
    * `20261228000500_visibility_followups.sql`. **A chat relates two people
      only once the one whose profile is asked for has written in it**
      (`private.in_contact`): a chat only the viewer opened, or only the
      viewer wrote in, shows them nothing (an application either way and a
      review either way still relate them). **A block either way ends the
      relationship** (`private.blocked_between`): the blocked person no
      longer sees the profile, and `rpc/contact_check` answers
      `unavailable` about them, also in a chat they already have. Admins
      and moderators keep seeing everyone. `private.related_to` is
      redefined this way, so the profiles policy and
      `private.contact_visible` follow. **Reviews** (policy
      `reviews_select_auth`): a signed-in member reads a review only when
      both its reviewer and the one reviewed are shown to them (an adult,
      someone related to them, themselves); the reviewer still reads their
      own (hidden ones too), the one reviewed the shown ones about them,
      admins and moderators every shown one. A rating on `public_jobs` then
      counts only the reviews the caller may read, as signed out already.
      **Young reporters** count toward the limit of 2
      (`private.account_minor_reporters`) only after contact with the young
      sender: a `message` report from the other person in that chat, or a
      `user` report from someone the sender is in contact with (blocks
      aside, since a reporter often blocks too). Every report still counts
      toward the 3 reporters of any age. **A profile that becomes visible
      is pulled again**: when someone who may be under 18 applies, or writes
      their first message in a chat, their profile's `updated_at` moves
      (trigger `touch_minor_profile`, AFTER INSERT on `applications` and
      `messages`), so the desktop app's incremental pull brings it. The
      desktop app also reconciles profiles: someone else's profile the
      server no longer returns goes back to the placeholder ("Gigvanta
      user", no text; the row stays), and a placeholder the server now
      shows is fetched by id.
    Redefined from their newest bodies: `private.is_moderator`
    (`20261227100100_suspension.sql`), `public.admin_add_moderator`
    (`20261223000000_admin_followups.sql`), `public.mod_report_queue`
    (`20261224200000_review_safety.sql`); `public.public_feed` and the
    policies `profiles_select_auth` and `post_comments_select_auth`
    (`20261203000000_content_moderation.sql`), the policy
    `post_likes_select_auth` (`20261202000000_microwork.sql`),
    `public.profile_completed_jobs`, `private.handle_new_user`,
    `private.private_details_minor_private` and
    `private.notify_profile_private` (`20261224100000_minor_privacy.sql`),
    `public.export_my_data` (`20261224200000_review_safety.sql`);
    `private.contact_refusal`, `private.conversations_safety`,
    `public.contact_check` and `private.conversations_guard`
    (`20261227000000_safety_highs.sql`), `private.refuse_contact`
    (`20261224100000_minor_privacy.sql`), `private.reporter_key`
    (`20261212000200_report_evidence_and_limits.sql`),
    `private.reports_auto_hide` and `private.applications_guard`
    (`20261224200000_review_safety.sql`); `private.email_items_for`,
    `private.jobs_hidden_lock` and `private.job_notice`
    (`20261227100100_suspension.sql`); `private.related_to`
    (`20261228000100_profile_visibility.sql`), `public.contact_check` and
    `private.account_minor_reporters` (`20261228000200_teen_friction.sql`),
    the policy `reviews_select_auth`
    (`20261224200000_review_safety.sql`). New tables, all private:
    `restricted_profile_text`, `minor_contact_settings`,
    `application_reopens`; one new column,
    `private.deleted_accounts.reporter_sha256`. New triggers on existing
    tables (they run in name order after the earlier ones): on `profiles`,
    `profiles_minor_stays_private` (BEFORE INSERT OR UPDATE OF
    `private_profile`) and `profiles_restricted_text_lock` (BEFORE UPDATE
    OF `bio`, `location`, `skills`, `experience`), both after
    `a0_suspension_guard`, `profiles_display_name`, `profiles_guard` and
    `profiles_keep_verification`, before `zz_touch_updated_at`; on
    `messages`, `messages_client_insert` (BEFORE INSERT; before
    `messages_safety`); on `conversations`, `conversations_guard` now
    BEFORE INSERT OR UPDATE (after `a0_suspension_guard`, before
    `conversations_job_check` and `conversations_safety`); on `jobs`,
    `jobs_no_back_to_draft` (BEFORE UPDATE OF `status`); on
    `private.account_restrictions`, `account_restrictions_profile_text`
    (AFTER INSERT OR UPDATE OF `lifted_at`); on `private.deleted_accounts`,
    `deleted_accounts_reporter_key` (BEFORE INSERT; the AFTER trigger
    `suspension_remember_email` stays); on `applications` and `messages`,
    `touch_minor_profile` (AFTER INSERT). `supabase/tools/check_migrations.py`
    also refuses `ALTER TABLE / TYPE / DOMAIN / VIEW / MATERIALIZED VIEW /
    SEQUENCE / FOREIGN TABLE ... SET SCHEMA` (a rename in all but name),
    and no longer flags an ON DELETE CASCADE that an ALTER TABLE adds to a
    table the same file creates.

47. **Parallel messages, profile text held only by a moderator, a
    moderator's log without their own cases, employer ratings for everyone,
    and names where a profile is hidden**
    (`20261228000600_abuse_followups.sql`; it follows item 46 and changes
    some of its functions; safe to run again):
    * **Messages to someone who may be under 18 are checked one at a time
      per pair**: `private.messages_safety` takes a transaction advisory
      lock on the two ids before `private.contact_refusal`, so a second
      message sent at the same moment waits for the first to commit and
      then sees it. "One message, then wait for a reply"
      (`teen_reply_needed`) and `minor_reply_needed` now hold for parallel
      sends too (before, eight messages sent at once could get several
      through).
    * **A restriction by reports alone no longer hides the profile text.**
      Three reporters of any age (or the young reporters' limit) still stop
      the account messaging anyone under 18, as before, but any three new
      accounts could otherwise blank and lock anyone's profile. The text is
      held (item 46) only while a moderator's or admin's restriction lasts
      (`private.account_restrictions.reason` other than `reports`): a
      moderator's uphold (`private.restrict_account`) or an admin's limit
      (`admin_set_restricted`, logged as `restrict`) turns a `reports`
      restriction into `moderator`. When text is held the account is told
      once (`account_restricted`, title "Profile text hidden"). The refusal
      `profile_text_locked` now answers while text is held, with "A
      Gigvanta moderator limited this account, so its profile text,
      location, skills and experience are hidden and can't be changed
      until the limit is lifted." Once, the text of accounts restricted by
      reports alone was given back (the migration prints the count).
    * **`rpc/mod_log` leaves out, for a moderator, the rows about them**
      (`private.log_row_about`: their account, a job, post, comment,
      message or review of theirs, a review about them, their
      verification), before the limit, as `mod_report_queue` does; an
      admin still sees every row.
    * **An employer's rating on `public_jobs` counts every shown review**
      (`private.review_stats`: not hidden, not deleted, whoever wrote it),
      for every reader, signed in or not; the reviews themselves stay as
      the reviews policies show them (a young worker's review text stays
      with the two).
    * **A post's author reads the comments and likes under their own
      hidden post** (`private.own_post` in the policies
      `post_comments_select_auth` and `post_likes_select_auth`); hidden
      comments and blocks as before.
    * **Held job notices are capped per job**: while the employer is
      suspended, a job's daily notices stop at three a day per worker,
      kind, title and job (`private.held_job_notices`, which remembers the
      job a held notice came from after `a0_suspension_plain_notice` took
      its link off), not across all jobs.
    * **Names where the profile is hidden**: `rpc/comment_authors(p_post)`
      (the authors of the comments the caller reads under a post),
      `rpc/notification_actors(p_ids)` (people named in the caller's own
      notifications) and `rpc/my_blocked_people()` (the people the caller
      blocked, newest first) return only the display name (already "First
      L." for a private profile) and colour, through `private.feed_author`;
      they run as the caller, so the comments, notifications and blocks
      policies decide which rows count. The website uses them for a name
      its profiles read didn't return.
    Redefined from their newest bodies: `private.messages_safety` and
    `private.restrict_account` (`20261211000000_youth_safety.sql`),
    `public.admin_set_restricted` (`20261223000000_admin_followups.sql`),
    `private.hold_profile_text`, `private.account_restrictions_profile_text`
    and `private.profiles_restricted_text_lock`
    (`20261228000100_profile_visibility.sql`), `public.mod_log`
    (`20261214000000_moderators.sql`), `public.public_jobs`
    (`20261224200000_review_safety.sql`), the policies
    `post_comments_select_auth` and `post_likes_select_auth`
    (`20261228000300_integrity.sql`), `private.job_notice`
    (`20261228000400_suspension_followups.sql`). New: the private table
    `held_job_notices`; `private.log_row_about`, `private.review_stats`,
    `private.own_post`, `public.comment_authors`,
    `public.notification_actors`, `public.my_blocked_people`. The trigger
    `account_restrictions_profile_text` on `private.account_restrictions`
    is now AFTER INSERT OR UPDATE OF `lifted_at`, `reason`. Nothing in the
    auth schema.
48. **An id with no account answers like a hidden one, moderators need a
    known year of birth, and a profile's rating is the job card's**
    (`20261228000700_existence_and_ratings.sql`; it follows item 47 and
    changes some of its functions; safe to run again):
    * **No account, no foreign key answer.** A client's block of an id
      that has no account (`POST blocked_users`) answers 403 hint
      `unavailable` ("This person isn't available.", trigger
      `blocked_users_target`, BEFORE INSERT, client writes only), as
      `rpc/contact_check` does, instead of the foreign key's 409. A young
      person's new chat with an id that has no account is refused quietly
      with `unavailable` (403 and `X-Gigvanta-Refusal`) in
      `private.conversations_safety`, before the foreign key can answer.
    * **`rpc/my_blocked_people` names only people the caller may know**:
      the name and colour come only when any signed-in member may see the
      blocked person (`private.shown_to_member`) or they have something to
      do with the caller (`private.in_contact`: an application, their
      message in a chat, a review; the block itself ends
      `private.related_to`). Otherwise both are null, as for a deleted
      account. It now runs as security definer (for `private.in_contact`)
      and reads only the caller's own blocks.
    * **A moderator with no year of birth has no moderator rights**:
      `private.is_moderator` also needs `private_details.birth_year`, as
      `admin_add_moderator` does (403 `not_moderator` everywhere,
      `am_i_moderator` false). The moderators row stays, so giving the year
      brings the rights back. `admin_add_moderator` answers a missing year
      with its own hint, `moderator_year_missing` ("moderators must have
      given their year of birth"); under 18 stays `moderator_minor`.
    * **`rpc/profile_review_stats(p_user)`** returns `[{avg_rating,
      review_count}]` from `private.review_stats` (every shown review,
      whoever wrote it, as `public_jobs` counts it) for a profile the
      caller may see (as `profile_completed_jobs` decides: signed out, a
      profile the website shows; signed in, the profiles policy), else
      `[]`. The website's profile figures and the desktop app's
      (`OnlineService::fetchReviewStats`) use it, so the profile and the
      job card agree when a young worker's review is hidden from the
      viewer.
    Redefined from their newest bodies: `private.conversations_safety`
    (`20261228000200_teen_friction.sql`), `public.my_blocked_people`
    (`20261228000600_abuse_followups.sql`), `private.is_moderator` and
    `public.admin_add_moderator` (`20261228000000_staff_checks.sql`). New:
    `private.blocked_users_target` and its trigger,
    `public.profile_review_stats`. Nothing in the auth schema.

49. **A job says what the work is, when it is and what it pays**
    (`20261229000000_listing_quality.sql`; it follows item 45. Stage 1's
    items, if merged first, come before it: renumber then). A job that
    opens (posted open, a draft published) and an edit of an open or closed
    job's title, description, schedule or pay meet the listing rules, 400
    `23514` with an English message that names the numbers (the released
    apps show a generic sentence instead; a new job from them is kept as a
    draft since item 50):
    * `job_title_short`: at least 8 characters and 2 words (runs of letters
      and digits with a letter in them, folded by `private.fold`);
    * `job_description_short`: at least 120 characters (white space around
      left out) and 20 words; `job_description_repetitive`: fewer than 10
      different words or under a quarter of them different, one letter or
      digit over 30 % of them, a letter six times in a row, or fewer than 12
      words left once each copy of the title is taken out;
    * `job_schedule_incomplete`: no kind (what the 1.0-1.2 apps send: the
      message says to update the app or post on gigvanta.eu); one day or a
      run of dates without its days, or any of them or every week without
      start and end times; every week without weekdays; Flexible with empty
      "Schedule details". A weekly job's from date stays optional.
      `job_schedule_unrealistic`: over `adult_week_hours` (48) hours in any
      7 days for a job for people 18 or over (under 18 `youth_hours` keeps
      its 40 h, 8 h shifts and 06:00-22:00). Past or far dates, the end
      after the start and 15 minutes to 12 hours a shift stay with
      `jobs_schedule_check` (`bad_schedule`), which runs first;
    * `job_pay_unrealistic`: hourly pay under the Czech minimum hourly wage
      in force on the job's last known day (one day: its day; a run: the
      last; every week: until, else from; never before today) or over
      `hourly_max` (2,000 Kč); fixed pay over `fixed_max` (200,000 Kč).
      `private.min_hourly_wage` holds the rate by the day it came into force:
      134.40 Kč from 1 January 2026 (sdělení MPSV 356/2025 Sb.) and 148.30 Kč
      from 1 January 2027 (171/2026 Sb.). A new year's rate is a new row:
      `insert into private.min_hourly_wage values ('2028-01-01', …) on
      conflict do nothing;` in a migration, and the same in
      `website/js/core/listingQuality.js`, `src/utils/ListingQuality.cpp`
      and `supabase/tests/fixtures/listing_quality_cases.json`.

    Only what changes is checked (values compared, as the desktop sync sends
    whole rows): another field's edit, closing, and opening a closed job
    again as it was never are, so existing jobs keep working until their
    text, schedule or pay changes (the title and the description go
    together; "Schedule details" counts as the schedule of a Flexible job
    only). A draft saves freely and is checked when it is published. The
    rules are for the apps and the website (`anon`, `authenticated`, as
    `jobs_guard`): the trigger `jobs_text_quality` (not security definer,
    named to run after `jobs_schedule_check` and `jobs_text_lock` and before
    `jobs_youth_hours`) calls `private.listing_check(new, old)` (security
    definer); admins' edits (`rpc/admin_update_job`), the service role and
    SQL are not checked. `private.listing_rules` (one row, no client
    access) holds the caps, `trusted_after` (for the review of new
    employers' first listings) and `checks_on`;
    `rpc/set_listing_rules(p_checks_on, p_trusted_after, p_youth_review)` changes them for
    the service role only. Production keeps `checks_on`; the test suites
    turn it off on their own stack (`supabase/tests/conftest.py`,
    `tests/web/e2e/fixtures.mjs`, `tests/tst_online.cpp`) because many tests
    post short jobs to test other things, and `test_listing_quality.py`
    turns it on for its own. New, all pure and shared with the website and
    the app through `fixtures/listing_quality_cases.json`:
    `private.listing_tokens`, `listing_chars`, `listing_text_problem`,
    `listing_schedule_problem`, `listing_wage_day`, `listing_pay_problem`,
    `min_hourly_wage_on`, `listing_day_text`. No existing function is
    redefined; no column changes. `supabase/tools/seed_demo.py` and
    `marketing/capture/seed.mjs` post jobs that meet the rules.

50. **A new employer's first listing waits for a moderator**
    (`20261229000100_listing_review.sql`; it follows item 46). A job posted
    by an employer with fewer than `private.listing_rules.trusted_after`
    (default 1; 0 turns off this review of new employers only, see
    `youth_review` below) approved listings that aren't hidden
    is held: `jobs.review_state` is `pending` and only the employer sees it
    (My jobs and the job page say "Waiting for review"; the desktop app
    from schema v19 too). Admins are trusted; so is every employer who had a
    job before this migration (the column's default, `approved`, is every
    existing row's and what the service role writes). New columns, appended:
    `jobs.review_state` (`pending` | `approved` | `declined`; `status` keeps
    its values, so the 1.2 and 1.3 apps keep working: their employer sees a
    held job as open, nobody else sees it at all), `jobs.review_reason` (a
    decline's reason, at most 500 characters; only the owner ever reads a
    declined job) and `jobs.listed_at` (when an approved job went live, if
    later than `created_at`: a moderator's approval, an approved draft
    published; null otherwise). `anon` gets the column grant on all three,
    so `select=*` keeps working. `public_jobs` keeps its columns (its
    filter changes, and its `created_at` is `coalesce(listed_at, created_at)`,
    when the job went live, so a listing approved after a wait is dated and
    sorted from its approval): a new column would stop the older files that
    define it from running again.
    The trigger `jobs_review_hold` (not security definer, as `jobs_guard`)
    sets the three columns on a client's insert and keeps them on a client's
    update, except that a declined job whose title, description, "Schedule
    details", pay or schedule changes goes back to `pending`. (Item 50 sends
    a reviewed, approved job back too while the employer isn't trusted
    without it.)
    * Nobody else sees a held or declined job: both SELECT policies on
      `jobs` (`jobs_select_anon`, `jobs_select_auth`), `public_jobs`,
      `private.job_open_for_viewer` (applying, and a withdrawn application
      taken back) and `private.jobs_visible_to` (saved-search alerts and the
      digest, which now count a job as new from `coalesce(listed_at,
      created_at)`, so a job approved after an alert's cutoff is still
      alerted once). Moderators read held jobs only through the queue, never
      through the table, so their own lists and desktop app stay as
      everyone's.
    * `rpc/mod_listing_queue()` (moderators; 403 `not_moderator`): held
      open jobs, oldest first, 200 at most, without the moderator's own, with
      the job's text and details and who posted it (name, account age,
      verification badge, request state and kind, company name and IČO, the
      name given for verification, their other jobs, suspended, restricted,
      and `resubmitted` after a decline). Since
      `20261229000600_review_followups.sql`: without hidden jobs or those of
      a suspended employer, taken in turn from each employer (each one's
      oldest, then each one's next), with `queue_total` (all that wait). An
      employer who isn't trusted has at most 3 open jobs waiting at once
      (403 `listing_pending_limit`), and every employer posts at most 10
      jobs an hour and 20 a day while the account is under a day old, 20 and
      50 after (rate limit `job`: 429 `rate_limit`, details `job`), so one
      account can't fill the queue.
    * `rpc/mod_decide_listing(p_job, p_decision, p_reason)`: `approve`
      (`listed_at` now) or `decline` with a reason the employer reads (400
      `reason_needed` without one or over 500 characters; 400 `bad_decision`,
      400 `not_pending`, 403 `own_case`). Each decision is in the
      moderators' log (`rpc/mod_log`: action `listing`, target kind `job`, decision
      `approve` | `decline`, the reason as the note, `{"title": ...}` in
      details), through `private.job_reviews` (who decided, the reason, the
      title then): `moderation_log`'s action check stays as it is, because a
      new value there would stop `20261222000000_admins.sql` from running
      again on a stack with such rows; `job_reviews` takes its ids from
      `moderation_log_id_seq` so `rpc/mod_log` lists both in one order. The
      employer gets a notice of kind `listing_review`: "Listing
      approved" or "Listing not approved" with the reason as its body, never
      the job's title, linked to the job. Emailed in the account group (the
      line names neither the job nor the reason; link `#/my-jobs/<id>`).
    Redefined from their newest bodies: the policies `jobs_select_anon`
    (20261203000000_content_moderation.sql) and `jobs_select_auth`,
    `private.job_open_for_viewer` (20261202000000_microwork.sql),
    `public_jobs` (20261228000600_abuse_followups.sql),
    `private.jobs_visible_to` (20261217000500_search_alerts.sql),
    `private.email_group`, `email_link`, `email_texts` and `email_compose`
    (20261224000000_moderation_emails.sql), `public.mod_log`
    (20261228000600_abuse_followups.sql; `20261229000200_support.sql`
    redefines it again). New: `private.job_reviews`,
    `private.employer_trusted`, `private.jobs_review_hold` (trigger), the two
    RPCs, and `anon`'s column grant on `review_state` and `listed_at`.
    Every job open to people under 18 waits for a moderator whoever posts
    it, whatever `trusted_after` says, while
    `private.listing_rules.youth_review` is on (the default; only a test
    stack turns it off). The test suites keep `trusted_after` at 0 and `youth_review` off on their
    stack (`conftest.py`, `fixtures.mjs`, `tst_online.cpp`);
    `test_listing_review.py` turns both on for its own. `seed_demo.py` approves its demo jobs when
    `SUPABASE_SERVICE_KEY` is set (otherwise approve them in Moderation, New
    listings); `marketing/capture/seed.mjs` approves its sample jobs with the
    local stack's service key.
51. **Private customer support** (`20261229000200_support.sql`; it follows
    item 47). Questions about an account, personal data, safety or employer
    verification go to Gigvanta privately on the website (`#/support`,
    linked from the footer, Privacy, the guide, the suspension texts and the
    desktop app's Settings), never to public GitHub issues (kept only for
    bugs in the open-source code). Requests live in
    `private.support_requests` and the replies in `private.support_replies`
    (RLS on, no policies, no grants: only the definer functions below and
    the service role read them).
    * `rpc/submit_support_request(p_topic, p_message, p_email, p_captcha,
      p_lang, p_website)` (anon and authenticated): topic `account` |
      `privacy` | `safety` | `verification` | `other` (400
      `support_topic`), a message of 20 to 4000 characters (400
      `support_message_short` / `support_message_long`). Signed in: tied to
      the account, rate kind `support` (3 an hour and 5 a day in the first
      day, then 5 and 10; 429 `rate_limit`, detail `support`). Signed out:
      an email address to answer to (400 `support_email`); at most 3 an hour
      from one network address, 3 a day for one email address and 30 an hour
      from everyone signed out together (`private.support_settings`; the
      addresses are kept two days only as an HMAC with a random key in that
      row, in `private.support_anon_events`); `p_website` is a field people
      never see: a request that fills it is answered `{ok: true}` and not
      kept. Returns `{ok: true}` and, signed in, the request's id.
    * The bot check for signed-out requests: with the Vault secret
      `gigvanta_turnstile_secret` and pg_net, a request needs a Turnstile
      token (400 `support_bot_check`) and waits (`bot_state` `pending`, out
      of the staff's sight) until the minute job `gigvanta-support`
      (`private.support_bot_run`) has sent the token to Cloudflare's
      siteverify and read the answer: `passed` shows it, `failed` keeps it
      hidden and deletes it a day later, no answer within 10 minutes or an
      error makes it `unchecked`. Without the secret (or pg_net) every
      signed-out request is `unchecked`: shown to staff, marked "Bot check
      not done". The token is cleared once sent.
    * `rpc/my_support_requests()` (signed in): the person's own requests,
      newest first, 50 at most, with the replies (never who wrote them).
    * `rpc/mod_support_queue(p_state)` (`new` oldest first, or `done`;
      200 at most): admins see every request; a moderator who isn't an
      admin only those that aren't about safety, sent signed in by an
      account that is 18 or over; nobody their own (403 `not_moderator` for
      anyone else). Every safety request, everything from someone who may be
      under 18 (the teen can't see who answers them, so a complaint about a
      moderator would go straight back to them), every signed-out request
      and a signed-in request whose account is gone go to admins only. A
      moderator also never sees a request whose sender has blocked them or
      was blocked by them, or has reported them (their account or an item of
      theirs), nor one from anyone they deal with (an application, a review
      or a chat between them), nor one whose message names them (their full
      name, else their display name without its place, as first and last
      name together, either way round, Czech case endings on both names; or
      their company's whole name without its legal form, its words with
      case endings too; one word alone never: `private.support_names_staff`;
      all in `private.support_visible`). A moderator whose account has any
      open restriction (one only reports made too), is suspended or may be
      under 18 is no moderator at all (`private.is_moderator`). Reply and
      done check the same (400 `not_found`). A signed-out sender's email
      address is in the row for an admin, for a reply from staff's own mail
      (the website gives a `mailto:` link).
    * `rpc/mod_support_reply(p_request, p_body)`: a reply of 1 to 4000
      characters (400 `support_reply_empty` / `support_message_long`) to a
      signed-in sender (400 `support_no_account` for a signed-out sender;
      400 `not_found` for a request the caller can't
      see; 403 `own_case`; 429 `support_reply_limit` after 3 replies to the
      request within an hour or 5 within a day, from all staff together;
      400 `support_done` for a request marked done, which
      `mod_support_done(p_request, false)` reopens first, logged). The sender
      gets a notice of kind `support`, title "Reply from Gigvanta support",
      the reply as its body, linked to the request. It is emailed in the
      account group with a fixed line that says only that a reply arrived
      (link `#/support`), never the reply, so the minors' email rules hold;
      quiet hours apply as to every email. A suspended account can't sign in
      to read it: to an adult the email carries the whole reply (title
      "Reply from Gigvanta support by email"), even with account emails off;
      to one that may be under 18 (only admins get it) the email has no text
      and says an admin will write to the account's address (title "Reply
      from Gigvanta support, an admin writes"), which the admin then does
      from the shared support mailbox. The result's `by_email` says which
      (`full` | `admin_writes`).
    * `rpc/mod_support_done(p_request, p_done)`: resolved, or open again.
    * Replies, resolved and opened again are in the moderators' log
      (`rpc/mod_log`: action `support`, target kind `support`, decision
      `reply` | `done` | `reopen`, `{"topic": ...}` in details, never the
      text; a moderator sees only the ones on a request they may open, or
      that they answered) through
      `private.support_actions`, which takes its ids from
      `moderation_log_id_seq` as `private.job_reviews` does (item 47 says
      why `moderation_log`'s action check stays as it is).
    * `rpc/export_my_data()` gains `support_requests`: the person's own, with
      the replies (no staff, network or bot-check fields).
    A request and its replies are deleted with the account that sent it
    (the log keeps only the topic), except a safety request nobody has
    marked done: it stays without the account (`on delete set null`), for
    admins only, so deleting an account never wipes an abuse report no one
    has read (`private.account_delete_reviews_and_support`,
    `20261229000600_review_followups.sql`). The minute job
    deletes a request that failed the bot check a day later and one marked
    done a year after that, and forgets a signed-out sender's email address
    a year after the request (the privacy page says so).
    Redefined from their newest bodies: `public.mod_log`,
    `private.email_group`, `email_link`, `email_texts` and `email_compose`
    (20261229000100_listing_review.sql) and `public.export_my_data`
    (20261224200000_review_safety.sql). New: the five tables,
    `private.support_turnstile_secret`, `private.support_client_ip`,
    `private.support_visible`, `private.support_bot_run`, the five RPCs, the
    `support` rate limits and the cron job `gigvanta-support`.
    **Owner's step (optional, for the bot check):** in the SQL editor, `select
    vault.create_secret('<Turnstile secret key>', 'gigvanta_turnstile_secret');`
    with the secret key of the widget whose site key is in
    `website/check.html` (the same secret as Auth's captcha, item 7 of "Create
    the Supabase project"). Never commit it. Until then, signed-out requests
    are shown as not checked, and the limits above still hold.
52. **Verification opens only when it is ready; companies verify from the
    business register** (`20261229000300_verification_ready.sql`; it follows
    item 48).
    * `public.set_verification_open(true)` (service key or SQL editor)
      refuses with 403 / 42501, hint `verification_not_ready`, until the Vault
      secrets `gigvanta_service_key` and `gigvanta_storage_url` exist and
      aren't empty (the automatic deletion of ID files needs them,
      [Automatic deletion of ID documents](#automatic-deletion-of-id-documents))
      and at least one moderator or admin can decide requests (an admin
      counts, as `private.is_moderator` treats admins as moderators; a
      suspended moderator doesn't). The message names what is missing
      (`private.verification_missing()`, owner only). Opening without pg_net
      works but says, as a notice, that the files are then deleted only by
      `supabase/tools/purge_id_documents.py`. Closing (`false`) is always
      allowed. Redefined from its only body (20261224100000_minor_privacy.sql §6).
    * `rpc/verification_is_open()` (anon and authenticated): whether it is
      open. The website follows it (`website/js/config.js`
      `verificationOpen()`), so opening no longer needs a website commit;
      `VERIFICATION_OPEN` stays as the answer for a page that can't ask.
    * Companies are verified without ID files, as before (kind `company`:
      a name and an IČO whose check digit is right, 400 `bad_ico`). New is
      the moderator page's "Business register (ARES)" panel: on the
      moderator's click, the browser reads the IČO's record from ARES
      (`https://ares.gov.cz/ekonomicke-subjekty-v-be/rest/ekonomicke-subjekty/<IČO>`,
      CORS allowed; `website/index.html`'s CSP lists `https://ares.gov.cz`
      in connect-src) and shows the registered name, seat, legal form,
      founding date and whether the business is active, and whether the
      name matches the one the employer gave. Nothing from ARES is stored or
      sent to the server. If ARES can't be read, the link to its page stays.
    * The tests open verification by writing `private.verification_settings`
      directly (the test stacks have no Vault secrets): `supabase/tests`
      (`open_verification_on_the_test_stack` in test_backend.py),
      `tests/web/e2e/fixtures.mjs` and `tests/tst_online.cpp`.
    The owner's steps are in [Opening verification](#opening-verification).
    Item 50 adds the link to the company that ARES can't show.

53. **Gaps in the listing rules, the review, signed-out support and company
    verification** (`20261229000400_listing_support_checks.sql`; it follows
    item 49).
    * **Text** (`private.listing_chars`, `listing_text_problem`): characters
      count as a reader sees them: invisible ones (U+200B-U+200D, U+2060,
      U+FEFF, U+00AD) left out and each run of white space one space, so the
      120 and 8 character minimums can't be padded; only words of 2 letters
      or more count toward the 20-word and 2-word minimums.
    * **Pay** (`listing_wage_day`, new `listing_fixed_min`,
      `listing_pay_problem` with the start and end times; the 8-argument
      form stays and calls it without times): an hourly job without an end
      (every week without an until date, Flexible) pays the newest known
      rate, as it may run into a year whose rate is higher. A fixed pay for
      a job with times (one day, a run of dates, every week) is at least the
      minimum wage of its wage day for one shift, rounded up to whole Kč
      (`job_pay_unrealistic`, the message names the amount and the hours).
      The website (`core/listingQuality.js` `fixedMinimum`, `NO_END`), the
      app (`ListingQuality.cpp` `fixedMinimum`, `noEnd`) and
      `fixtures/listing_quality_cases.json` keep the same rules.
    * **A new job from an older app is kept as a draft.** The released 1.2
      and 1.3 apps delete their own copy of a job whose insert is refused and
      show a generic sentence, so the text was lost. An insert (open or
      closed) that breaks the listing rules is now saved with status `draft`
      and the employer gets a notice (kind `listing_quality`, title "Job
      saved as a draft", the job's id as the link, never its title) whose
      body says what to fix; no email. The app pulls the draft back. A
      request with `Prefer: listing=strict` (the website's `createJob`) is
      refused with the hint, as before. Edits still raise: the released apps
      then only revert the change. (`private.listing_problem` returns the
      first problem as {hint, message}; `listing_check` raises it;
      `private.listing_strict()` reads the Prefer header;
      `private.listing_draft_notice` writes the notice for the caller's own
      job only.)
    * **The review** (`private.jobs_review_hold`, `mod_listing_queue`,
      `mod_decide_listing`): each queue row has `version`, an md5 of what the
      moderator reads (`private.listing_version`); `rpc/mod_decide_listing`
      takes it back as `p_seen` (new fourth argument; the three-argument
      form is dropped) and refuses 400 `listing_changed` when the job has
      changed since, or without it. A listing a moderator approved goes back
      to `pending` when its title, description, schedule or pay changes
      while the employer has fewer than `trusted_after` other approved
      listings (`private.listing_reheld`), so the first listing can't be
      rewritten after its approval; jobs that never went through the review
      (every job from before item 47, a trusted employer's) never go back. A
      draft held while the employer was new goes live (`approved`,
      `listed_at` now) when it is published after the employer became
      trusted.
    * **Signed-out support** (`private.support_client_ip`,
      `submit_support_request`): the shared hourly cap (`anon_per_hour`)
      counts only the requests staff can see (bot check passed or not
      checked), so made-up tokens can't use it up; requests still waiting
      for the check have their own cap, `anon_pending_per_hour` (new column,
      300). Both refuse 429 `PT429` with hint `support_busy` (`details`
      `support`), and the website then shows the contact address
      (`rpc/suspension_contact`) to write to. Each counted event keeps its
      request's id (`support_anon_events.request_id`, new). The network
      address is `cf-connecting-ip`, else the last address of
      `x-forwarded-for` (the hop the gateway added), never the first, which
      the sender writes; production must pass `cf-connecting-ip` (Supabase
      behind Cloudflare does), or every request may share the gateway's
      address and its 3-an-hour limit. Without the Turnstile secret every
      request is `unchecked`, so the shared cap still counts them all.
    * **Company verification** (`mod_decide_verification`, now seven
      arguments; the five-argument form is dropped, and a call by name with
      the old ones reaches the new one): ARES shows that a company exists,
      not that the person asking acts for it. A company's approval needs
      `p_link`, how the moderator confirmed that link: `business_email` (the
      moderator wrote to the request's business email and the person answered
      from it; a free mailbox such as gmail.com or seznam.cz, `private.free_mail_domain`, or none is
      refused 403 `company_email_not_business`), the only one; otherwise 403
      `company_link_needed`.
      And `p_registered_name`, the name in the register (2 to 200
      characters, 403 `registered_name_needed`), which
      `profiles.verified_company_name` (the "Verified company" badge) now
      holds instead of the name the employer typed. The moderators' log
      keeps both in `details` ({link, registered_name}). The website's
      request card asks for both and fills the registered name from ARES.

54. **A reviewed listing stays as the moderator read it; invisible letters;
    a flexible job's fixed pay; safety requests first**
    (`20261229000500_review_hold_fixes.sql`; it follows item 50).
    * **Any change to what the moderator read** (`private.jobs_review_hold`):
      "changed" is now a change of `private.listing_version` (title,
      description, category, location, payment type and amount, duration and
      its kind, remote, skills, minimum age, experience level and the
      schedule), so an approved first listing can't be opened to 15-year-olds,
      moved, recategorised or given new skills text without another review
      (back to `pending` while `private.listing_reheld`); a declined job goes
      back to the queue on any such change. Status changes (closing,
      reopening) don't count. `listing_version` is now executable by
      `authenticated`: the trigger runs as the client's role.
    * **Applicants see approved jobs only** (policy `jobs_select_auth`):
      someone who applied reads the job only while `review_state` is
      `approved`, so a rewrite waiting for review and a moderator's
      `review_reason` reach nobody but the owner (the website's applications
      list shows "job no longer available"; the row returns when approved).
    * **No hiring on a job under review** (`private.applications_guard_review`,
      trigger `applications_guard_review`, BEFORE UPDATE, from clients): while
      the job isn't approved, an application can't be accepted, work can't be
      started, and a pending or accepted one can't be marked completed
      (403 `job_under_review`). Rejecting, withdrawing, cancelling and
      completing work already in progress stay possible.
    * **Invisible letters** (new `private.listing_visible`;
      `private.listing_chars`, `private.listing_tokens`): every
      Default_Ignorable code point (U+00AD, U+034F, U+061C, U+115F, U+1160,
      U+17B4, U+17B5, U+180B-U+180F, U+200B-U+200F, U+202A-U+202E,
      U+2060-U+206F, U+3164, U+FE00-U+FE0F, U+FEFF, U+FFA0, U+FFF0-U+FFF8 and
      the supplementary ones) and the blank Braille pattern U+2800 are left
      out before characters and words are counted, and again after
      `private.fold` (which turns U+3164 and U+FFA0 into U+1160). The website
      (`core/listingQuality.js` `visible`) and the app (`ListingQuality.cpp`
      `invisible`) leave out the same.
    * **A flexible job's fixed pay** (new `private.listing_flexible_minutes`;
      `private.listing_fixed_min` and `private.listing_pay_problem` gain a
      last `duration` argument, the older forms stay and pass none;
      `private.listing_problem` passes the job's): a fixed pay for a flexible
      job is at least the newest minimum wage for the hours its schedule
      details start with ("40 h", "3 hodiny", "2,5 hod", "6 hours"; at most
      `adult_week_hours`), else for one hour, rounded up to whole Kč
      (`job_pay_unrealistic`, "... for 40 hours of work"). New jobs and
      edits of pay or schedule only; an older app's insert is kept as a
      draft as in item 50. The website mirrors it (`flexibleMinutes`,
      reason `fixedMinHours`, `fixtures/listing_quality_cases.json`
      `flexible_pay_cases`); the desktop app leaves it to the server.
    * **Safety first in the support list** (`public.mod_support_queue`): new
      requests are listed safety first, then privacy, then the rest, oldest
      first within each, so a pile of other requests can't push a safety or
      privacy one past the list's 200.

55. **A held job's text stays with its employer; padded descriptions; a run
    of dates' fixed pay; the support list by account age; trust; the
    company's link** (`20261229000600_review_followups.sql`; the company's
    link in `20261229000400_listing_support_checks.sql`; it follows item
    51).
    * **Notices and emails** (`private.applications_after`,
      `applications_shortlist_notice`, `jobs_after_update`,
      `jobs_before_delete`, `tell_job_hidden`, `private_details_age_rules`,
      `reviews_after_insert`, `email_items_for`): while a job's
      `review_state` isn't `approved`, what its applicants are told (minors
      included) leaves out its title, as for an employer who is suspended or
      limited toward them: the application's status, the shortlist, a pay
      change, a raised age limit, closing, deleting, hiding, a later year of
      birth that closes the application, and a review of the worker.
      Closing a held job says "You can withdraw your application from My
      applications." and not that the employer can still accept them. The
      emails read the title when they are sent and leave it out while the job
      isn't approved (`job` null, their `.nojob` lines). The employer's own
      notices still name the job.
    * **Text** (new `private.listing_text_chars`, `listing_text_problem`):
      a description's 120 characters are letters, digits and single spaces
      after NFC, so dots, exclamation marks, emoji or a letter with 70
      combining accents no longer make up the minimum. The title's 8
      characters stay as before. The website (`textChars`) and the app
      (`listing::textChars`) count the same; the shared cases have new
      ones.
    * **A run of dates' fixed pay** (new `private.listing_run_days`;
      `listing_fixed_min` and `listing_pay_problem` gain a last `weekdays`
      argument, the older forms stay and count every day of the run;
      `listing_problem` passes the job's): a fixed pay for `dates` is at
      least the minimum wage for every shift of the run (its days, only the
      chosen weekdays when there are any), "... for all 18 shifts of 12
      hours". `once` and `weekly` keep one shift. The website (`runDays`,
      reason `fixedMinRun`, `post_job.err.payFixedMinRun`) and the app
      (`listing::runDays`, `fixedMinRun`) check the same.
    * **Support** (`public.mod_support_queue`, `submit_support_request`, new
      `private.support_from_new_account`): within each topic of the new
      requests, those from accounts less than a day old when they sent them
      come after the others, newest first, so throwaway accounts can't bury a
      safety request from anyone else, nor a fresh one of their own kind.
      Brand-new accounts send at most
      `support_settings.new_safety_per_hour` (new column, 20) safety requests
      an hour from one network address (hashed with the signed-out path's
      key, kept in `support_requests.ip_hash` and cleared after 2 days as
      theirs); past it, 429 `support_busy`. It is never one count shared by
      every new account. Accounts that may be under 18
      (`private.possibly_minor`) have their own count from the address, 3
      times as high, so typing a young year of birth can't lift the cap and
      a flood can't use up a teen's; a report filed by the account itself
      lets nothing through. Only an application to a job a moderator
      approved (either side) or a chat in which an account over a day old
      has written does. Within safety, new accounts that may be under 18 come
      before the other new ones. `mod_support_queue(p_state, p_offset)`
      gives 200 rows from `p_offset` on, each with `queue_total`, and the
      website pages through them, so a buried request is never out of
      reach. Each row also has `suspended` (the sender's account is
      suspended), and for an admin `email` is then the account's address
      (the reply's email: see `rpc/mod_support_reply` above).
    * **Held jobs stay with their applicants** (new
      `public.my_application_jobs`, `private.listing_keep_shown`): sending an
      approved job back to review only takes it off the public listings,
      search and alerts. Everyone who applied (any status) gets it as it was
      last approved (`private.job_approved`: a moderator's copy, or, for a
      job that went live without one, the version that was public when the
      change sent it back, `by_moderator` false and never a measure of a
      small fix; a job without either as it is, without its title and
      description for someone who may be under 18), with the job's own
      status, so the website keeps the job page, Message, Something went
      wrong and Leave review; the chat, reports and reviews work as before.
    * **Employers who may be under 18** (new
      `private.withdraw_unconfirmed_listings`, triggers on
      `public.private_details` and `private.birth_year_floor`;
      `public.mod_listing_queue`, `public.mod_decide_listing`,
      `public.mod_verification_queue`, `private.jobs_review_hold`;
      `public.mod_decide_verification` in
      `20261229000400_listing_support_checks.sql`): when an employer's year of
      birth says they may be under 18 (or none is given:
      `private.employer_unconfirmed`), every listing of theirs waiting for
      review is taken out of it at once: declined with the fixed reason
      "Employers on Gigvanta must be 18 or over, so this listing was taken out
      of review." and a notice in the same words, no moderator's text and no
      review row; so is every approved open listing of theirs (its
      applicants keep the copy they applied to, `private.listing_keep_shown`),
      and no application on any of their jobs is accepted or started (403
      `adult_unconfirmed`, `private.applications_guard_review`). Nobody, an admin neither, can approve or decline such a
      listing (400 `not_pending`), and a change that would send it back is
      refused (403 `adult_unconfirmed`). A moderator, not an admin, doesn't
      get the verification request of such an employer or of anyone who may
      be under 18 (400 `not_pending`).
    * **Trust** (new `private.listing_counts_for_trust`,
      `private.employer_trusted`, `private.listing_reheld`,
      `public.mod_decide_listing`): only listings that were public count (not
      a draft, or published since, or approved by a moderator), so an
      employer whose only job from before item 47 was a draft (approved by
      the column's default) is reviewed like a new one. When an approval
      makes the employer trusted, their other open listings waiting for
      review that nobody reviewed and that were never public (no
      `private.job_reviews` row, no `private.job_approved` copy) and aren't
      hidden go live too (`listed_at` now), as a trusted employer's new job
      does: a "Listing approved" notice, but no log row in the deciding
      moderator's name and no moderator's copy. A listing a change sent back
      to review waits for a moderator to read it. `private.listing_reheld`
      no longer asks for a moderator's approval of the listing itself: one
      that went live without a moderator and is now the employer's only
      approved listing goes back on any change (it has no moderator's copy
      to measure a small fix against). `rpc/admin_update_job` also writes
      its change into the job's `private.job_approved` copy, so a later
      change that sends the job back never shows its applicants words an
      admin removed. `private.listing_material_change` compares the words in
      order, the title apart from the description
      (`private.listing_words_kept`, a longest common subsequence within 3
      words): moving words around is no small fix. `rpc/mod_log` leaves out,
      for a moderator who isn't an admin, verification rows about someone
      who may be under 18 or hasn't confirmed being 18 or over, and listing
      decisions on such an employer's jobs. A listing the queue leaves out (hidden after reports, a
      suspended employer's, not open) can't be decided (400 `not_pending`)
      until it is back in the queue. Trust lasts while
      those listings are there: deleting them, or a report hiding them,
      takes it away (the outreach texts say "while one of your approved
      listings is on Gigvanta").
    * **Small fixes stay live** (new `private.job_approved`,
      `private.listing_words`, `private.listing_material_change`;
      `private.jobs_review_hold`, `public.mod_decide_listing`): a moderator's
      approval keeps the listing as approved (`to_jsonb` of the row, deleted
      with the job). An approved listing changed before its employer is
      trusted without it goes back to the queue only when, against that
      copy, anything but the title, the description and a raised pay changed
      (the schedule, its details, the age, the place, a lower pay, ...), or
      the title and description together gained or lost more than 3 words
      (folded, so fixing diacritics or case changes none), or gained a word
      that isn't plain letters (a number, an address, a link) or names a way
      to get in touch (telegram, whatsapp, email, ...). Fixing a typo keeps
      it live and the employer trusted. The employers page and the outreach
      texts say so.
    * **Under 18 in the employer's own words** (new
      `private.listing_schedule_text`, `listing_date_text`,
      `listing_range_text`, `listing_youth_free_text`,
      `listing_youth_review`; `jobs_review_hold`, `mod_decide_listing`,
      `public.mod_listing_queue`, from 20261229000400): while the review is
      on, a job with `min_age` under 18 whose "Schedule details" are the
      employer's own words (any for a flexible job or one without a
      schedule; otherwise text other than the generated one in either
      language, as `website/js/core/scheduleText.js` and
      `src/utils/Schedule.cpp` write it) waits for a moderator whoever posts
      it (not an admin), again when its details, schedule or age change, and
      isn't put live by the approval that makes its employer trusted. The
      queue gives `youth_details` and the website marks the card.
    * **Old drafts** (`private.jobs_review_hold`, new
      `private.listing_ever_approved`): publishing a draft that was never
      public and no moderator approved is decided as a new job (live if the
      employer is trusted, else held); the migration also sets such drafts of
      untrusted employers to `pending` once.
    * **A job's schedule details and the youth hours** (`private.jobs_youth_hours`,
      `private.listing_schedule_problem`, new
      `private.listing_flexible_raw_minutes` and
      `private.listing_flexible_youth_problem`): for under-18s, schedule
      details (of every kind of schedule: the website and the app show them
      next to the times) naming over 40 hours in all ("35 h + 15 h",
      "5 × 10 h"), over 8 a day or a shift ("12 hodin denně", "denně 12
      hodin", "12 h/směna", "12h směny", "10 hodin v kuse"), the night
      ("noční", "půlnoci", "night", "midnight", "nonstop", "24/7") or a time
      outside 06:00-22:00 ("23:30", "23.30", "11 PM", "23–4 h", "do 23 h";
      not a date such as "23.12." or an amount of hours a week such as
      "15-20 h týdně") are refused with `youth_hours`, whatever the
      listing checks' switch; for adults, details starting with more than
      48 hours are `job_schedule_unrealistic` (the website checks the same;
      the app leaves it to the server).
      The check uses a fixed set of patterns (compiled once per session) and
      skips those whose words aren't in the text, so a job's four texts take
      a few milliseconds at most; it reads a text only when it is new or
      changed, or the age is, and the words only for a job open to under-18s
      (an adults' job's schedule details on an edit, for someone under 18 at
      work on it): 101 jobs go in one request well inside the 8 s statement
      timeout (`test_listing_quality.py`).
    * **Restricted moderators** (`private.is_moderator`): a moderator whose
      account has any open restriction, one that only reports made too, is
      no moderator until it is lifted (another moderator's restore of the
      account in the reports does that); an admin stays an admin.
    * **Alerts** (`private.saved_search_digest`,
      `20261229000100_listing_review.sql`): a job is new from `listed_at`
      there too, so one approved after a search's last alert is in the next
      one.
    * **Counting spaces** (`private.listing_text_chars`): every Unicode space
      (a no-break space after a one-letter word, U+202F, ...) is a space and
      numbers such as ½ are digits, circled letters are not letters, as the
      website and the app count them. The post-job counters show this count
      ("letters and digits; spaces count, punctuation doesn't").
    * **Main's bodies kept**: `20261229000100_listing_review.sql`
      (`public.public_jobs`, `public.mod_log`) and `20261229000200_support.sql`
      (`public.mod_log`, `public.export_my_data`) start from the bodies
      `20261228000600_abuse_followups.sql` and
      `20261228000100_profile_visibility.sql` give them (the employer's rating
      from `private.review_stats`, a moderator's log without the rows about
      them, `profile_text_held` in the download) and add this branch's
      (approved jobs only; listing and support rows, also left out when about
      the moderator; `support_requests`).
    * **Reports** (`public.mod_report_queue`, `public.mod_resolve_report`,
      new `private.report_conflict`): a moderator who isn't an admin doesn't
      get, and can't decide (403 `own_case`), the reports about an item
      whose owner, whose review subject or any of whose open reporters is
      too close to them (`private.mod_conflict`: blocked either way,
      reported either way, dealing with each other), as the listing,
      verification and support paths. An admin does.
    * **A company's link** (`public.mod_decide_verification`,
      `20261229000400_listing_support_checks.sql`): `p_link` is
      `business_email` only. Gigvanta has no data box (datová schránka), so
      `databox` is refused (403 `company_link_needed`) and no text offers it;
      nor does any text promise a code: the website sends none. A company
      without an address on its own domain can't be verified as a company;
      its owner can verify as a private person. Moderators write to the
      business email from the shared support mailbox, never their own
      ([Opening verification](#opening-verification), step 3).

## Marketing

The admins' Marketing page on the website (`#/marketing`) is the approval
queue and the controls of the advertisement generator (`marketing/`). The
generator and the publisher run with the service key (a GitHub Actions
secret, never in the repository or the database); the website only calls
`rpc/marketing_*`, which answer admins only (403 `not_admin`).

- **Nothing goes out without a person.** The generator adds ads as
  `pending_review` only. An admin approves or rejects each one, then
  schedules it on one platform at a time; the publisher only records
  `published` or `failed` for an ad an admin scheduled. The trigger
  `marketing_ads_guard` refuses anything else (42501 `review_first` or
  `ad_state`), for the service key too. Published, rejected and withdrawn
  are final.
- **No paid advertising.** `marketing_settings.paid_ads_budget_czk` is 0
  and the check constraint `marketing_settings_no_paid_ads` keeps it there
  for every role, the SQL editor included. Starting paid advertising is a
  separate decision and needs a new migration.
- **The emergency stop** (`rpc/marketing_emergency_stop`, the red button
  on the page) switches automation off and sends every scheduled ad back
  to approved, so nothing goes out by itself afterwards. While it is on,
  automation can't be switched on (`marketing_settings_stop_holds`); only
  the button lifts it, and automation then stays off until an admin
  switches it on. From the SQL editor:
  `update public.marketing_settings set automation_enabled = false, emergency_stop = true;`
  (scheduled ads then stay scheduled; the publisher doesn't run them while
  the stop is on).
- **The optional Claude API** is off by default; `ai_monthly_budget_usd`
  (0 to 50) caps it, and the generator writes a `marketing_spend` row for
  each call. The overview shows the sum for the current Prague month.
- **Sign-ups from an ad's link** (`https://gigvanta.eu/?utm_campaign=<link name>&utm_source=<platform>`):
  the website adds both to the sign-up details; the trigger counts one in
  `marketing_signups` (day in Prague, link name, source, role) when the link
  name is a campaign's, or an organic post's `organic-YYYY-MM` (an ad
  without a campaign, named after the month it was made) of this month or
  the last one in Prague, then removes both keys before the account is
  stored, and again on any later change of the details. Any other name
  counts nothing, so the table can't be filled with made-up names. Link
  names starting with `organic-` are kept for organic posts (a campaign
  can't take one), and the dashboard shows their sign-ups as their own row
  per month, never in a campaign's numbers. Auth copies the
  sign-up details into the account's email identity too
  (`auth.identities.identity_data`, written again when it confirms the
  account); a second trigger removes both keys there, before every write.
  No row anywhere
  says which account came from which link. A campaign's link name is fixed
  once it leaves draft.
- **Files** go to `marketing/ads/<YYYY-MM-DD>/<ad id>.<mp4|jpg|png|srt>`
  (private, 60 MB, MP4, JPEG, PNG or plain text). Admins download them with
  their own session to preview; nobody else can read them.

## Moderation

Reports are reviewed by Gigvanta's **moderators**: accounts named in
`public.moderators`, who decide from the website while signed in, through
functions that check they are moderators. Every decision goes in
`public.moderation_log`. Nobody decides reports about their own content or
account. The service key (never shipped in the app or the website; it
bypasses row-level security) stays for the operator's own tools further down.

### Adding or removing a moderator

In the Supabase SQL editor, with the account's id (Authentication → Users):
```sql
insert into public.moderators(user_id, note) values ('<uuid>', '<who>');
delete from public.moderators where user_id = '<uuid>';   -- no longer a moderator
```
`note` (up to 200 characters) says who they are. Deleting the account also
removes it from `moderators`; its log rows stay, under its old id. Neither
table can be read or written with the anon key or a user's token.

### What a moderator calls

All with the moderator's own token (`Authorization: Bearer <access token>`).
For anyone else they answer 403 with hint `not_moderator`.

* `POST /rest/v1/rpc/am_i_moderator` — `true` or `false`; never refused for a
  signed-in account.
* `POST /rest/v1/rpc/mod_report_queue` — the rows of `moderation_queue`
  (below), most recently reported first (at most 500), each with `own_case`:
  `true` when the item is the caller's own (a review: also when it is
  about the caller).
* `POST /rest/v1/rpc/mod_resolve_report` with
  `{"p_target_kind": "job", "p_target_id": "<uuid>", "p_decision": "restore" | "uphold", "p_note": "optional"}`
  — the same effect as `moderation_resolve` (below), plus a log row
  (`action` `report`). The caller's own item or account (or a review
  about the caller): 403 with hint `own_case`, nothing changed. A decision
  other than `restore`/`uphold` or an unknown kind: 400. The kinds are
  `job`, `post`, `comment`, `review`, `user` and `message`.
* `POST /rest/v1/rpc/mod_log` with `{"p_limit": 50}` — the newest decisions of
  all moderators (1 to 200, default 50), newest first: `id`, `moderator_id`,
  `moderator_name` (while the account exists), `action` (`report`,
  `verification`, `view` for opening someone's ID documents, or `admin` for
  an admin's action, below), `target_kind`, `target_id`, `decision`, `note`,
  `details` (an admin's row: which item, as it was then, see *Admins*;
  otherwise null), `created_at`.
* The verification functions (`mod_verification_queue`, `mod_open_document`,
  `mod_decide_verification`, `mod_documents_deleted`) are under "Employer
  verification" below.

### Admins

Accounts named in `public.admins` are moderators everywhere
(`private.is_moderator` says yes for them: the queues, the decisions, the
log, the ID-document window) and can also act on other people's content
and accounts, from the website while signed in (job page: *Edit as
moderator*, *Delete job*; Community and a review's menu on a profile:
*Delete as moderator*; Moderation → *Admin*). Every rule a client's save meets still holds, each action goes in
`moderation_log` (`action` `admin`, the reason as `note`) and the person it
concerns is told. Nobody acts on their own job, post, comment, review or
account this way (`own_case`; nor on a review about them). An admin reads nothing a moderator can't: no
messages, no private details, no passwords, ID documents only in the
moderators' window, and there is no way to act as someone else.

**Adding or removing an admin** happens only here, in the SQL editor (no
function adds or removes one), with the account's id (Authentication →
Users, or `select id from auth.users where email = '<email>';`):
```sql
insert into public.admins(user_id, note) values ('<uuid>', '<who>');
delete from public.admins where user_id = '<uuid>';   -- no longer an admin
```
Deleting the account also removes it from `admins`.

**What an admin calls** (own token; anyone else, moderators too, gets 403
with hint `not_admin`). A reason is optional, at most 200 characters (400
`reason_long`), its spaces and line breaks folded; it goes in the log and,
where someone is told, at the end of their notification (` Reason: …`),
never in an email.
A missing or already deleted target is 404 with hint `not_found`.

* `POST /rest/v1/rpc/am_i_admin` — `true` or `false`.

Each admin row in `moderation_log` says in `details` which item it was
about, as it was at the time: `{"title": …}` for a job (an edit also has
`"fields"`, the columns it changed, and the title as saved), `{"excerpt":
…}` for a post, comment or review (its first 80 characters, as in the
author's notification; a review without words: its stars, `2/5`), `{"name": …}` for an account (the name everyone sees, "Jana
N." for a private profile). Never an email, a year of birth or a message.
Rows from before `20261223000000_admin_followups.sql` have only the fields
of an edit. When an account is deleted, the `name` in the rows about it is
removed; the rows stay.

* `rpc/admin_update_job {p_job, p_patch, p_reason}` — edits a published
  (open or closed) job of someone else: `p_patch` is an object of the
  fields the employer's own save writes (`title`, `description`,
  `category`, `location`, `payment_type`, `payment`, `duration`,
  `duration_kind`, `experience_level`, `remote`, `skills`, `min_age`,
  `schedule_kind`, `start_date`, `end_date`, `weekdays`, `start_time`,
  `end_time`) and `status` `open` or `closed`; anything else is 400
  `bad_patch`. Only the fields whose value changes are written, in one
  UPDATE through every trigger on `jobs`, so the youth hours
  (`youth_hours`, `youth_hours_started`), ended jobs (`job_ended`), the
  schedule (`bad_schedule`), pay once someone is accepted, a raised minimum
  age closing applications, closing telling the applicants, and the
  hidden-job and repost locks (`job_hidden_locked`, `repost`) hold as for
  the employer. Returns the job as saved. The employer gets `moderation`
  "Job edited by a moderator" (emailed in the account group, naming the
  job as it is now); the log row's `details` is
  `{"fields": [...], "title": "..."}`. An edit that changes nothing tells
  nobody. 403 `draft_job` for a draft, `own_case` for the caller's own job.
* `rpc/admin_delete_job {p_job, p_reason}` — deletes it where the
  employer's own delete would: not with work under way or done or with
  reviews (403 `work_under_way`; close it instead), not while hidden after
  reports (403 `job_hidden_locked`: decide its reports first), not a draft
  (403 `draft_job`). Its pending and accepted applicants get `job_removed`
  "Job removed by a moderator" (emailed like the employer's own "Job
  removed": no job title, no names), the employer `moderation` "Job removed
  by a moderator" (emailed in the account group, without the job's title).
* `rpc/admin_delete_post {p_post, p_reason}`, `rpc/admin_delete_comment
  {p_comment, p_reason}` — deleted as by the author (the text becomes
  `[deleted]` for good); the author gets `moderation` "Post removed by a
  moderator" / "Comment removed by a moderator" with the start of the text
  (emailed in the account group, without the text).
  A post hidden after reports can be deleted too; the reports keep their
  copy of the text.
* `rpc/admin_delete_review {p_review, p_reason}` — removes a review for
  good (`reviews.deleted`): nobody but its reviewer reads it any more and
  no rating or count has it; the row and its text stay for the moderators.
  The reviewer gets `moderation` "Review removed by a moderator" with the
  start of the comment (or its stars). Also for a review hidden after
  reports. 403 `own_case` for a review the caller wrote or one about them.
  A moderator's later *Restore* doesn't bring it back.
* `rpc/admin_set_restricted {p_user, p_on, p_reason}` — `true` limits the
  account from messaging anyone under 18 (the same limit three reporters or
  a moderator's uphold set; `moderation_restrictions` shows `reason`
  `moderator`) and tells it (`account_restricted` "Messaging limited", "A
  Gigvanta moderator limited your account, …"); `false` lifts it as a
  moderator's *Restore* of the account in Reports does
  (`moderation_resolve`): the reports about the account and its messages
  are closed (`dismissed`), so the next report counts from one, the
  reporters of the open ones are told "found no rule broken", the account
  itself is told nothing, and the log gets the restore (`action`
  `report`) before the `lift` when there were reports. Returns whether it
  is limited now; asking for what already is changes nothing (lifting an
  account that isn't limited closes no reports).
* `rpc/admin_list_moderators` — `[{user_id, display_name, role, is_admin,
  note, created_at}]`, admins first.
* `rpc/admin_add_moderator {p_user}` — `"added"`, `"already"` or `"admin"`
  (an admin moderates already; nothing changes). 403 `moderator_minor` for
  someone whose year of birth says under 18.
* `rpc/admin_remove_moderator {p_user}` — `"removed"` or
  `"not_moderator"`. An admin is never removed this way (403 `is_admin`).
* `rpc/admin_find_users {p_query}` — accounts by the name everyone sees
  (`display_name`: "Jana N." for a private profile), ignoring case and
  accents, or by their id; at most 20, the same name first, then names
  that start with it: `[{id, display_name, role, created_at, is_moderator,
  is_admin, restricted}]`. Never an email, a year of birth or another
  private detail. 400 `query_short` under 2 characters.

### Suspending an account

The strongest lever, for fraud, harassment or exploitation
(`20261227100100_suspension.sql`, item 44). Admins only; the owner can let
moderators suspend too (never another moderator or an admin) with
`update private.suspension_settings set moderators_may_suspend = true;`.
An admin is never suspended (403 `is_admin`), nobody suspends themselves
(`own_case`), and nothing is ever deleted: lifting puts back exactly what
the suspension hid.

**Before the first suspension, set the contact address** a suspended person
writes to (shown in their notice and on the sign-in screen after
`user_banned`; at most 100 characters; never commit it):
```sql
update private.suspension_settings set contact = '<address>';
```
Without it the notice says to use the contact details on the website, and
`rpc/suspension_contact` returns null (the website's suspend dialog warns then).

* `rpc/admin_suspend_account {p_user, p_reason, p_until}` — `p_reason` is
  required (400 `reason_required`; at most 200 characters, 400
  `reason_long`), `p_until` optional (null: until lifted; in the past, more
  than 10 years away or not a finite time such as `infinity`: 400
  `bad_until`, since GoTrue can't answer for an account banned until
  `infinity` or past the year 9999). Returns `{user_id, suspended: true, reason, until,
  created_at, signed_out, hidden: {jobs, posts, comments}}`. 404
  `not_found`, 409 `already_suspended` (lift first to change it), 403
  `not_admin`, `own_case`, `is_admin`, `is_moderator`.
* `rpc/admin_lift_suspension {p_user, p_reason}` — `{user_id, lifted: true,
  restored: {jobs, posts, comments}, kept_hidden, signed_in}`, or `{user_id,
  lifted: false}` when the account isn't suspended. An item that reports
  hid meanwhile stays hidden for the moderators (`kept_hidden`).
* `rpc/admin_suspension {p_user}` — `{user_id, display_name, role,
  is_admin, is_moderator, suspended, current: {id, reason, until,
  created_at, suspended_by, suspended_by_name, signed_out, hidden} | null,
  history: [{id, reason, until, created_at, lifted_at, lift_reason, ended:
  "open" | "lifted" | "ended"}]}`, newest first.
* `rpc/admin_list_suspensions` — `[{user_id, display_name, role, reason,
  until, created_at}]`, the accounts suspended now.
* `rpc/admin_find_users` — each account also has `suspended` and
  `suspended_until`.
* `rpc/my_suspension` (any signed-in account) — `{until, reason, contact}`
  or null; `rpc/suspension_contact` (also signed out) — the address or null.

A suspended account's write is refused with 403, `42501`, hint `suspended`
(the list is in item 44); its sign-in with GoTrue's 400 `user_banned`.
Check a suspension in the SQL editor (read-only):
```sql
select user_id, reason, until, created_at, lifted_at from private.suspensions order by id desc limit 20;
select jobname, schedule from cron.job where jobname = 'gigvanta-suspensions';   -- */10 * * * *
```

### The operator's tools (service key)

Nothing in this part is reachable with the anon key or a user's token.

* `GET /rest/v1/moderation_queue` — one row per reported item no moderator
  has reviewed: `target_kind`, `target_id`, `reporters` (distinct people),
  `first_reported`, `last_reported`, `reasons`, `acted_on` (hidden already,
  or the account already limited), `account_id` (whose it is), `content`
  (the text now, or the kept copy if the row has gone: the job's title and
  description, the post, comment or message, a review's `<stars>/5` and
  comment, or the person's name and bio;
  then, each under `--- As reported from <time> UTC:`, every different text
  the open reports kept when they were filed, so an edit before or after
  the reports hides nothing) and `reported_versions` (those texts as
  `[{first_reported, text}]`, oldest first), and `about_id` (a review:
  whom it is about; otherwise null). Reports on one's own content
  are closed when filed and aren't in it. Filter it like any table, e.g.
  `?order=reporters.desc` or `?account_id=eq.<uuid>`.
* `GET /rest/v1/moderation_restrictions` — accounts that can't message
  anyone under 18 now, with why (`reports` or `moderator`) and since when.
* `POST /rest/v1/rpc/moderation_resolve` with
  `{"p_target_kind": "job", "p_target_id": "<uuid>", "p_decision": "restore" | "uphold", "p_note": "optional"}`:
  * `restore` — nothing wrong: a hidden job, post, comment or review is
    shown again (a job takes applications and hires again, and its words
    may be posted again; a review an admin removed stays removed), an account's limit is lifted (for `user`/`message`), and the
    reports are marked `dismissed` so they no longer count: open ones and
    ones upheld earlier (an appeal); for an account, every report about it
    or its messages.
  * `uphold` — the reports were right: the job, post, comment or review
    stays (or becomes) hidden; a job hidden now notifies its employer and its pending
    or accepted applicants (`job_hidden`), as an automatic hide does; for
    `user`/`message` the account (the message's sender) can't message
    anyone under 18. Open reports are marked `upheld`.

  Either way every reporter of a report still open gets a `report_reviewed`
  notification, and the call returns how many open reports it reviewed.
  Both views run with the reader's rights (`security_invoker`); only
  `service_role` may read them.
* `POST /rest/v1/rpc/moderation_reset_rate_limits` with `{"p_user": "<uuid>"}`
  clears an account's rate-limit counters (e.g. after a mistake).

Example (local stack):
```bash
eval "$(supabase/dev/stack.sh env)"
curl -s "$SUPABASE_URL/rest/v1/moderation_queue?order=reporters.desc" \
     -H "apikey: $SUPABASE_SERVICE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_KEY"
curl -s -X POST "$SUPABASE_URL/rest/v1/rpc/moderation_resolve" \
     -H "apikey: $SUPABASE_SERVICE_KEY" -H "Authorization: Bearer $SUPABASE_SERVICE_KEY" \
     -H "Content-Type: application/json" \
     -d '{"p_target_kind":"job","p_target_id":"<uuid>","p_decision":"restore"}'
```
### Rate limits

Every limit is per account and counts only what the person sends from the
app or the website (rows the server or the service key writes don't count,
nor a copy the server already has under the same id). Over a limit, the
request is refused with HTTP 429, `code: PT429`, `hint: rate_limit` and
`details: <kind>`, and nothing is saved.

**New and established accounts.** An account is *new* for its first 24
hours and *established* from then on: established means the account's
profile (`public.profiles.created_at`) was created at least 24 hours ago.
The profile is made by the server at sign-up and its `created_at` never
changes afterwards, so an account can't make itself established. An account
without a profile counts as new. The same rule holds for every kind.

| kind | window | new | established |
|---|---|---|---|
| `application` | 24 h | 30 | 100 |
| `conversation` | 1 h / 24 h | 10 / 20 | 30 / 100 |
| `contact_check` | 1 h / 24 h | 10 / 20 | 30 / 100 |
| `message` | 1 min / 1 h | 15 / 150 | 30 / 400 |
| `post` | 1 h | 10 | 20 |
| `comment` | 1 h | 30 | 60 |
| `report` | 1 h | 15 | 30 |
| `verification` | 24 h | 3 | 3 |
| `id_upload` | 24 h | 10 | 10 |
| `minor_chat` | 24 h | 3 (first 14 days) | 10 |

The windows roll: an action stops counting 24 hours (or the window) after it
was sent. For `application`, applying again to a job after withdrawing
reopens the same application and counts as an application too
(`20261228000300_integrity.sql`); an application can be reopened twice, the
third time is 403 hint `reopen_limit`. An application that was refused for
another reason isn't counted.

`minor_chat` counts the new chats a young sender opens with someone who may
be under 18 (no chat between them yet); chats with adults don't count. Its
numbers aren't in `private.rate_limits` but in
`private.minor_contact_settings` (item 46): an account younger than
`new_account_days` (14) days gets `new_chats_per_day_new` (3) a day, an
older one `new_chats_per_day` (10). Change them with an UPDATE of that row
in the SQL editor.

The limits live in `private.rate_limits` (kind, window, `new_account` and
`established`); change them there in the SQL editor. Counted actions are in
`private.rate_events` and are kept for a day. `moderation_reset_rate_limits`
(above) clears all of one account's counts.

## Employer verification

Companies are checked by their IČO, private persons by a photo of their ID
and a selfie. Unverified employers reach everyone as before; a verified one
shows a badge.

* `POST /rest/v1/rpc/request_verification` (signed in) with
  `{"p_kind": "company", "p_company_name": "…", "p_ico": "12345678", "p_business_email": "optional", "p_website": "optional, https://…"}`
  or `{"p_kind": "person", "p_legal_name": "optional, the account's full name by default"}`
  returns the new state, `pending`. Refusals (403, code `42501`, by hint):
  `not_employer`; `bad_ico` (a company without a name, or an IČO whose check
  digit is wrong); `under_18` (a person whose birth year says under 18);
  `documents_missing` (a person without both `document` and `selfie` files,
  below). Over 3 requests a day: 429 with hint `rate_limit`. A website that
  doesn't start with `http://` or `https://`: 400 (`23514`). Sending the same
  details as the waiting or approved request changes nothing and isn't
  counted; new details from a verified employer take the badge away until a
  moderator approves them.
* `GET /rest/v1/employer_verifications?select=kind,state,…` — the caller's
  own row: `kind`, `state` (`unverified`, `pending`, `verified`,
  `rejected`), the details sent, `legal_name`, `adult_confirmed`,
  `reject_reason`, `rejected_by` (`moderator` or `expired`),
  `name_changed_from`, `requested_at`, `decided_at`, `documents_deleted_at`.
  Name the columns: the deciding moderator (`decided_by`) is not readable, so
  `select=*` answers 403. Clients can't write the row.
* `profiles.verification` (`company`, `person` or null) and
  `profiles.verified_company_name` are the public badge, readable by
  everyone (also as `public_jobs.employer_verification` and
  `employer_company_name`). Only the server sets them: values a client sends
  are replaced by the stored ones without an error.
* A verified person whose full name changes (not just its case or spacing)
  goes back to `pending` with `name_changed_from`, loses the badge and can
  upload new documents for the new check.

**ID documents** live in the private Storage bucket `id-documents` (JPEG,
PNG or PDF, up to 8 MB), as
`<user id>/<document|document-back|selfie>-<32 lowercase hex digits>.<jpg|png|pdf>`,
one file per slot, at most 3 files and 10 uploads a day. The random part is
new for every upload, so a name is never used twice: a signed link to a
file stops working for good once that file is deleted. The employer uploads
with `POST /storage/v1/object/id-documents/<user id>/<slot>-<hex>.<ext>` and
can list, read back and remove their own files until they send the request,
after a decision, and during the new check after a rename. While an
ordinary request waits, the folder is closed to them. A request counts only
the files uploaded after the last decision (`decided_at`, which a new
request keeps): older ones belong to that decision and wait for the
clean-up. Moderators reach someone's files only right after a logged look
or their decision. There is no overwrite (`x-upsert`): replace a file by
removing it first. The rules hold on every upload route, also for a signed
upload URL made earlier: a trigger checks each new row and refuses with
Storage's `AccessDenied` and a message that starts with a code
(`not_owner`, `bad_name`, `not_employer`, `folder_closed`,
`moderator_block`, `slot_taken`, `too_many_files`, `rate_limit`).
Deleting a file with SQL leaves the file itself behind; always delete
through the Storage API.

Two limits of Storage itself, not of the rules above:
* A resumable (TUS) upload is checked only when its last part arrives. If
  the trigger refuses it then (`slot_taken` or `folder_closed`: the slot was
  filled or the request sent after the upload started), Storage answers 403
  but keeps the bytes it received, with no `storage.objects` row, so the
  clean-up never sees them. The website doesn't use resumable uploads; a
  refused plain, signed-URL or copy upload leaves nothing behind.
* Moving or renaming a file (`POST /storage/v1/object/move`) is an UPDATE of
  `name` and `bucket_id`, which the BEFORE INSERT trigger never sees. It stays
  closed only because `id-documents` has no UPDATE policy (owners and
  moderators get `Object not found`). Before adding one, add a second
  trigger, `before update of name, bucket_id` with
  `when (old.name is distinct from new.name or old.bucket_id is distinct
  from new.bucket_id)`, that runs the same checks without counting the moved
  row itself (one trigger for both events can't have that `when`: an INSERT
  trigger's condition may not use `old`).

### Moderators decide

With the moderator's own token; anyone else gets 403 with hint
`not_moderator`, and a moderator's own request gets `own_case`.

* `POST /rest/v1/rpc/mod_verification_queue` —
  `{"requests": [...], "overdue_documents": n}`. The waiting requests, oldest
  first (at most 200), each with the details sent, the account's
  `display_name`, `full_name`, `birth_year` and `created_at`, `documents`
  (the file names, `<user id>/<slot>-<hex>.<ext>`, those uploaded after the last decision; empty unless the request is a
  private person's and both the ID photo and the selfie are there) and `waiting_for_documents` (a
  person without both an ID photo and a selfie, e.g. after a rename).
  `overdue_documents` counts ID files more than a day past their deletion
  date: if it isn't 0, the daily clean-up isn't running.
* `POST /rest/v1/rpc/mod_open_document` with `{"p_user": "<uuid>"}` — call it
  each time before opening someone's files (signed links come from Storage
  directly, so this log row, `action` `view`, is the only record of who
  looked). It opens the folder to this moderator in Storage for 5 minutes,
  for this request only. Hint `not_pending` when there is no waiting request,
  `no_documents` for a company's request or a person's folder without both
  the ID photo and the selfie.
* `POST /rest/v1/rpc/mod_decide_verification` with
  `{"p_user": "<uuid>", "p_decision": "verify" | "reject", "p_reason": "…", "p_legal_name": "…", "p_adult_confirmed": true}`
  returns `verified` or `rejected`. Refusals (hints): `not_pending`;
  `reason_needed` (a rejection needs a reason of 1 to 500 characters, which
  the employer sees; approving a person needs the legal name as checked and
  the 18-or-over confirmation); `name_mismatch` (the legal name must be the
  account's full name, ignoring case and spacing, because the badge stands
  next to it); `documents_missing` (a person's ID photo or selfie is
  missing). On success the badge is set (verify), the employer gets a
  `verification` notification ("Verification approved" or "Verification not
  approved" with the reason) and the decision goes in the log.
* `POST /rest/v1/rpc/mod_documents_deleted` with `{"p_user": "<uuid>"}` —
  after deleting the files through Storage, records `documents_deleted_at`.
  Hint `documents_remain` while files from before the decision are left.

The decision is recorded before any file is deleted. If deleting fails, the
decision stands and the clean-up below deletes the files within a day.

### Automatic deletion of ID documents

A file in `id-documents` is due for deletion:
* once a moderator has decided (the files that were there at the decision,
  also while a new request or a re-check after a rename waits);
* a day after upload, when its owner has no waiting request or a company's
  (an upload that was never sent), and during the re-check after a rename
  until the ID photo and the selfie are both there;
* a day after upload, or at the account's deletion if later, when the account
  is gone (`delete_my_account` needs no change: Storage keeps no foreign key
  to the user);
* 30 days after upload in any case.

Requests nobody decided within 30 days are closed as `rejected` with
`rejected_by` `expired`, and the employer is told.

**The daily database job (the main clean-up).** The migration
`20261214000200_verification_decisions.sql` enables `pg_net` and `pg_cron`
where they are available and schedules the job `gigvanta-id-documents` at
03:17 UTC:
```sql
select private.verification_housekeeping(); select private.purge_id_documents_http();
```
The first part closes stale requests and records emptied folders (pure SQL).
The second asks the Storage API to delete each due file (up to 500 a run)
through `pg_net`, with two secrets kept in **Supabase Vault**, which the
owner adds once in the SQL editor:
```sql
select vault.create_secret('<service_role key>', 'gigvanta_service_key');
select vault.create_secret('https://<project>.supabase.co/storage/v1', 'gigvanta_storage_url');
```
Until both exist the job deletes nothing and returns 0 with the notice
`ID documents not deleted: a Vault secret is missing (gigvanta_service_key, gigvanta_storage_url). See supabase/README.md.`
(naming the missing ones); the housekeeping still runs. Check the setup by
running `select private.purge_id_documents_http();` in the SQL editor: it
must not print that notice. Check that the job is scheduled with
`select jobname, schedule from cron.job;`. If `pg_cron` wasn't enabled when
the migration ran, enable it (Database → Extensions) and schedule the job
yourself:
```sql
select cron.schedule('gigvanta-id-documents', '17 3 * * *',
  'select private.verification_housekeeping(); select private.purge_id_documents_http();');
```
The nightly close of jobs whose last day has passed (`gigvanta-past-jobs`,
02:47 UTC, pure SQL, no Vault secrets) is scheduled by
`20261217000100_ended_jobs.sql` in the same way; if it is missing, schedule
it yourself:
```sql
select cron.schedule('gigvanta-past-jobs', '47 2 * * *', 'select private.close_past_jobs();');
```
When the service key is rotated, update the Vault secret too
(`select vault.update_secret((select id from vault.secrets where name = 'gigvanta_service_key'), '<new key>');`).
The moderator page warns when files are overdue. Deleting files needs no
GitHub at all.

**The backup.** `supabase/tools/purge_id_documents.py` (standard library
only) does the same from outside with `SUPABASE_URL` and
`SUPABASE_SERVICE_KEY`: `rpc/verification_expire_stale`, then
`rpc/verification_documents_to_purge`, then deletes through Storage 100 at a
time, then the housekeeping again. It prints counts only and fails on any
HTTP error. The workflow `.github/workflows/id-documents.yml` ("Delete old ID
documents (backup)") runs it daily at 04:47 UTC and on demand, with the
repository variable `SUPABASE_URL` (or the default project) and the
repository secret `SUPABASE_SERVICE_KEY`. Without that secret it prints "The
database job is the main clean-up; set SUPABASE_SERVICE_KEY to run this
backup" and succeeds. Locally:
```bash
set -a; eval "$(supabase/dev/stack.sh env)"; set +a
python3 supabase/tools/purge_id_documents.py
```

**What the employer can take with them.** `rpc/export_my_data` includes
`verification`: their own row without the deciding moderator.

### Opening verification

Verification (the request and the ID uploads) is closed on the server until
the owner opens it (`20261224100000_minor_privacy.sql`; hints
`verification_closed` and `uploads_closed`). The website asks the server
(`rpc/verification_is_open`) and says that verification opens soon while it
is closed (My jobs, Settings, `#/verification`, `#/employers`); badges, the
moderator page and the application limit work either way. The switch refuses
to open until it is ready (item 49, hint `verification_not_ready`), so ID
files can always be deleted as the privacy page promises. The owner's three
steps:
1. add the two Vault secrets, in the SQL editor (never commit them):
   ```sql
   select vault.create_secret('<service_role key>', 'gigvanta_service_key');
   select vault.create_secret('https://<project-ref>.supabase.co/storage/v1', 'gigvanta_storage_url');
   ```
   and check that `select private.purge_id_documents_http();` prints no
   notice about them;
2. make sure at least one moderator (or admin) exists ([Adding or removing a
   moderator](#adding-or-removing-a-moderator)), then open it:
   ```sql
   select public.set_verification_open(true);
   ```
   If something is missing, the error says what. `false` closes it again;
   `select private.verification_open();` says which it is.
3. set up a shared support mailbox on Gigvanta's own domain and give the
   moderators access to it. A company is verified by its IČO in ARES and a
   moderator's review; to check that the person acts for the company, the
   moderator writes to the business email in its request and waits for an
   answer from it. Moderators write from that mailbox only, never from their
   own address, which would then be known to everyone who asks. The website's
   moderator card says so. (Nothing else is offered: Gigvanta has no data box
   of its own, and the website sends no code. Once it has a data box, a
   migration can accept `databox` in `mod_decide_verification` again and the
   copy can name its ID.)

No website commit is needed: the website follows the server.
`VERIFICATION_OPEN` in `website/js/config.js` is only what a page shows when
it can't ask the server.

The desktop app shows badges and the employer's own status from 1.2.0 on and
sends employers to `#/verification` on the website to ask; it works the same
whether verification is open or not (the website page says when it opens).
1.2.0 also works with a server that doesn't have these migrations yet: it
then shows no badges and no status.

## Notes for the client author

* **Headers:** every request: `apikey: <anon key>`. Signed-in requests:
  `Authorization: Bearer <access_token>`. Writes: `Content-Type: application/json`,
  `Prefer: return=representation`.
* **Sign-up:** `POST /auth/v1/signup {email, password, data:{full_name, role, birth_year}}`
  (min. password length 8 locally). With confirmations off the response contains
  `access_token`/`refresh_token`/`user`. An invalid sign-up (a worker under 15,
  an employer under 18, a missing birth year...) fails with HTTP 500
  `"Database error saving new user"` — validate age locally first to show a
  useful message.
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
  `comment` (to the post's author, `link_id` = post), `job_hidden` (to the
  employer and pending/accepted applicants of a job hidden after reports,
  `link_id` = job), `account_restricted`, `report_reviewed` and
  `profile_private` (no link). The
  ones that name a person carry `actor_id`, and their text changes when that
  person's name does. Clients may only flip `read`.
* **Account:** change the password or email with `PUT /auth/v1/user`
  (`{password}` / `{email}`), from a session signed in with the password
  less than a day ago (the app signs in again right before; see "Secure
  password change" below); a forgotten password with `POST /auth/v1/recover
  {email}`, then `POST /auth/v1/verify {type: "recovery", email, token}` (the
  code from the email) and `PUT /auth/v1/user {password}`. Deleting and
  exporting: `rpc/delete_my_account`, `rpc/export_my_data` (above).
* **Views:** `public_jobs` (job columns + `employer_name`, `employer_avatar_color`,
  `employer_rating`, `employer_review_count`, and at the end
  `employer_verification`, `employer_company_name`) and `public_feed`
  (`author_name`, `author_avatar_color`, `body`, `like_count`, `comment_count`).
* `viewer_max_age()` is 999 for employers, as designed: an employer can *see*
  18+ jobs but can never apply. (Since `20261224100000_minor_privacy.sql` an
  employer signs up only with a birth year that says 18 or over.)

## Email notifications

Short emails, Czech first and then English, tell people that something on
Gigvanta waits for them: a new application or an answer to theirs, a message
they haven't opened for 15 minutes, news about their verification or account,
or a moderator's change to their job, post or comment.
They never carry message, comment, post or review text; names only reach
adults (both the oldest birth year given and the current one say 18 or over,
so a worker who corrected their year to a later one counts as under 18), and
a message email to someone either year counts as under 18 carries the
chat's safety line. Everyone gets them until they turn a group off in
Settings → Emails on the website or with the stop link in every email. Everything runs in the
database: the minute job `gigvanta-email` plans the due emails, writes them
and posts them to Resend in one request through `pg_net`, with the API key in
Vault; the next run reads Resend's answer. **Sending stays off until the owner
switches it on** (below).

**Getting it to production.** A push to `main` applies new files in
`migrations/` to production (Supabase's GitHub integration) and publishes the
website. Order on `main`: `20261215000000_report_lookups_by_uuid.sql`, then
`20261216000000_email_settings.sql` (settings, stop links, the email record
in the data export; the website's Emails section needs it), then
`20261216000100_email_sending.sql` (sending, off). Any later `20261217*` file
goes to `main` only after `20261216000100_email_sending.sql` is applied: a
migration older than one already applied is refused. After the push, check in
the SQL editor:
```sql
select private.email_health()->'missing';
-- ["sending is off", "Vault secret gigvanta_resend_key is missing"]
select jobname, schedule from cron.job where jobname like 'gigvanta-email%';
-- gigvanta-email * * * * *, gigvanta-email-daily 47 3 * * *
```
If the jobs are missing (`pg_cron` wasn't enabled when the migration ran;
`missing` then also says "the gigvanta-email job is missing or inactive"),
enable `pg_cron` and `pg_net` (Database → Extensions) and schedule them:
```sql
select cron.schedule('gigvanta-email', '* * * * *', 'select private.email_run()');
select cron.schedule('gigvanta-email-daily', '47 3 * * *', 'select private.email_housekeeping()');
```

**Switching it on (about 10 minutes), in this order:**
1. Privacy page: open Resend's data processing agreement and replace the
   `[[OWNER: …]]` paragraph in both `website/i18n/en.json` and
   `website/i18n/cs.json` with the safeguard it names for the transfer to the
   US (the EU–US Data Privacy Framework or standard contractual clauses), in
   each language, and push it before switching on. Until then the page leaves
   that paragraph out; the tests accept the filled sentence as it is.
2. Resend → *API Keys* → *Create API key*: name `gigvanta-notifications`,
   permission **Sending access**, domain `gigvanta.eu`. Copy it.
3. Supabase → *Authentication* → *SMTP Settings*: check that the sender's
   domain is `gigvanta.eu`. If it is another one, set the same sender here:
   `update private.email_config set from_address = 'Gigvanta <upozorneni@…>';`
4. SQL editor: `select vault.create_secret('re_…', 'gigvanta_resend_key');`
5. `select private.email_send_test('<your address>');` sends one sample email
   of each group (it works while sending is off). Two minutes later,
   `select private.email_health();` should show `failed_24h` 0 and nothing
   missing but "sending is off". Check that the three emails arrived and look
   right on your phone, and that "Stop these emails" opens the website.
6. Resend → *Domains* → `gigvanta.eu`: open tracking and click tracking
   **off**.
7. `select private.email_switch(true);` Only notifications made from now on
   are emailed.

**First week:** `select private.email_health();` daily; in Resend's
dashboard the bounce rate stays under 2 % and complaints under 0.1 %. When
emails wait for the quota (`quota_left` 0, `waiting_over_1h` growing),
upgrade the Resend plan and raise the limits in one update:
`update private.email_config set daily_limit = …, monthly_limit = …;`
(null means no limit; `daily_reserve` and `monthly_reserve` keep room for
sign-up and password emails, which go through Resend too).

**Stopping.** `select private.email_switch(false);` stops at the next minute,
retries included (the kill switch). The job pauses by itself when Resend
refuses the key (`paused_reason` `key`: put the new key in with
`select vault.update_secret((select id from vault.secrets where name = 'gigvanta_resend_key'), 're_…');`,
then `select private.email_switch(true);`) and for an hour or a day when
Resend's daily or monthly quota is used up (`paused_until`; it goes on by
itself, and the emails it held back are planned again).

**Alert emails.** Someone who turns on "Email me new jobs once a day" for a
saved search on the website gets at most one email a day (07:00 to 21:00
Prague time) with the jobs posted since that search's last email (or since
its email was switched on, and never before the emails were first switched
on with `private.email_switch(true)`) that match it, that they may see and
that no earlier alert email to them counted. A job is mailed once it is 3 hours old,
so one hidden after early reports is rarely sent; the search's
`last_alert_at` moves to that cutoff (the run's time less 3 hours) only once
Resend has taken the email, so a job younger than that comes the next day
and a failed email loses nothing. One email lists at most 10 jobs by title
(each job once, under the oldest search that has it), then "and n more"
per search with its link; someone under 18 (or without a birth year) gets
only each search's name, how many jobs are new (each job counted once too)
and the link. The link opens Find work with only the filters it reads
(`q`, `cat`, `loc`, `remote`, `dur`, `oneoff`, `exp`, `pay`, `min`, `age`,
`when`, `fit`, `myskills`), as that search; one over 600 bytes opens Saved
searches instead. A search nobody opened for 90 days stops sending until it
is opened again; its next email then starts with the jobs posted after that.
Alerts share the limits of the other emails and are planned
only once every notification email due has been (a notification email that
couldn't be written leaves its room to alerts only then), and they only use the quota's room above `alerts_keep`
(in `private.email_config`, default 25), which stays for the notification
emails of the rest of the day; so they are the first to wait when the quota
runs low. People take turns: whoever had an alert email longest ago (or
never) goes first, so someone kept back one day is ahead the next. An alert
email counts toward the 6 a day. The stop link in an alert email turns
alerts off for every saved search of that account.

One request to Resend stays under 60,000 bytes (an alert email is about
14 KB, a notification email about 11 KB): `pg_net` 0.14.x sends only the
first 64 KB of a request body, so a bigger batch would never arrive and its
emails would fail. What doesn't fit waits for the next minute's run, alerts
first. No single email is ever bigger than that (`private.email_too_big`):
an alert email that would be is written again with every link going to Saved
searches, and an email still too big is recorded as failed (`compose`) and
never posted, so it can't hold up the runs with retries. If Supabase moves `pg_net` to a new version, check that limit again
with the local stack's tests; the version in use (read only):
`select extversion from pg_extension where extname = 'pg_net';`

From 07:00 to 21:00 each minute's run goes through the people with a daily
search who have had no alert email that day, in turn, and works out one
person's new jobs at a time, only as long as the run still has room (quota
and the 60,000 bytes) and for at most 50 people or 5 seconds; whoever is
left comes the next minute. Someone with nothing new is noted in
`private.alert_checks` and not checked again that Prague day: jobs posted
after that check come in the next day's email. So once everyone has been
checked or mailed, a run costs a few milliseconds. On the local stack, 25
people with 10 daily searches each over 1,300 open jobs: about 0.4 s for
one person whose searches match many jobs, 0.08 s for one with nothing new;
a run checking all 25 with nothing new about 1.8 s, every later run that
day about 5 ms. If the minute job starts taking seconds (`select * from
cron.job_run_details where jobid = (select jobid from cron.job where
jobname = 'gigvanta-email') order by start_time desc limit 20;`), look at
how many people and searches have alerts and at `private.job_matches`.

Before alerts go out, check: the notification emails are switched on as
above (the same Resend key and sender; nothing new in Resend or Vault), and
Supabase → *Authentication* → *Sign In / Providers* → *Email* has *Confirm
email* on (alerts go only to a proven address; while it is off, nobody gets
them). The website's switch for these emails should go live only once
sending is on; before that, people could turn on emails that never come.
That website change also adds a paragraph to the privacy page: when it goes
to `main`, set `LAST_UPDATED` in `website/js/screens/privacy.js` to that day.
Once alerts are in use, watch `quota_left` in `select private.email_health();`
(its `waiting_over_1h` counts only notification emails): if it keeps
reaching `alerts_keep` or 0 in the mornings, alerts are waiting for the
quota, and a paid Resend plan and higher limits (above) are the fix.

| SQL editor | what it does |
|---|---|
| `private.email_switch(true / false)` | sending on (clears a pause) / off |
| `private.email_send_test('<address>')` | one sample email of each group to that address |
| `private.email_health()` | sent against the limits, room left, waiting, failed, pauses, what is missing, accounts whose address was never proven (they get no emails) |
| `private.email_run()` | the minute job by hand; prints why nothing went |
| `private.email_housekeeping()` | the daily job by hand |

The record of each email (`private.emails`: when, which group, how many
notifications, whether it went; no address or content) is kept 90 days and
is in the person's data export; a batch's content is cleared once Resend has
answered and the row is deleted after 24 hours.

## 1. Create the Supabase project

1. <https://supabase.com/dashboard> → *New project* (region: Central EU / Frankfurt).
   Postgres 15 or newer is required (`unique nulls not distinct`).
2. *Authentication → Sign In / Providers → Email*: enabled; for the MVP turn
   **Confirm email off**. *Production should consider enabling email
   confirmations* (and a custom SMTP); the app must then handle a sign-up
   response without a session.
3. Optional hardening: *Authentication → Rate limits*, leaked-password protection.
4. *Authentication → Emails → Templates*: paste the Czech/English emails from
   `templates/` (Confirm sign up, Reset password, Change email address), each
   with its subject; the table and steps are in `templates/README.md`. "Forgot
   your password?" in the app and on the website asks for the **code** from
   the reset email, so that template must keep `{{ .Token }}`. Set *Email OTP
   Expiration* to **900** seconds and *Email OTP Length* to **8** on the day
   you paste the templates (the emails say 15 minutes; the code box fits
   eight digits; `config.toml` and the local stack use the same values). The
   website takes a code of 6 to 10 digits and the desktop app sends whatever
   code is typed (the server checks it), so nothing breaks in between.
   Sending email needs SMTP (Supabase's built-in sender is rate-limited; use a
   custom SMTP in production).
5. *Authentication → Sign In / Providers → Email → **Secure email change***:
   keep it **on** (the default). A new email then only takes effect once the
   links sent to it and to the old address are opened; the app says so. Off,
   anyone holding a signed-in session (a stolen token) could move the
   account to their own email and take it over.
6. *Authentication → Sign In / Providers → Email → **Secure password
   change***: turn it **on** (`secure_password_change` in `config.toml`,
   `GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_REAUTHENTICATION` in
   `dev/stack.sh`). Then `PUT /auth/v1/user {password}` is refused
   (`reauthentication_needed`) from a session signed in more than 24 hours
   ago, unless it carries a code from `POST /auth/v1/reauthenticate`. The app
   signs in again with the current password right before changing it, so it
   always has a fresh session. This is all GoTrue offers: a session signed
   in less than a day ago can still change the password without the old one
   (GoTrue, checked up to v2.180, has no setting that requires the current
   password). So the database adds its own check: `delete_my_account`
   refuses for a day after a password change, which leaves the owner time to
   take the account back with "Forgot your password?" (a new password ends
   every other session).
7. **Bot check (Cloudflare Turnstile), later.** Sign-up, password sign-in and
   password reset can ask for Cloudflare's bot check. Leave it **off** until
   the app that can pass it (1.1 or newer) has reached everyone, or older apps
   can no longer sign in. Then, in this order:
   1. The Turnstile widget already exists: its public **site key**
      `0x4AAAAAAGkrjC0I94Kq4QPs` is in `website/check.html`. In the
      Cloudflare dashboard → *Turnstile*, check that this widget is listed
      with the website's host (`gigvanta.eu`)
      and mode *Managed*, and copy its **secret key** for step 5. If it
      isn't there (or to use another widget): *Add widget* with that host,
      then set the repository variable `TURNSTILE_SITE_KEY` to the new site
      key (*Settings → Secrets and variables → Actions → Variables*).
   2. The Website workflow puts `TURNSTILE_SITE_KEY` into the page when it
      is set; an empty or missing variable keeps the key in the file. (With
      no key at all, the page says the check isn't set up.)
   3. Publish the site (*Actions → Website → Run workflow*) and open
      `<site>/check.html?port=50000&state=` followed by 64 `0`s: the check
      should show and, once passed, try to open `127.0.0.1:50000` (which
      fails in a normal browser: that is the app's part).
   4. Release the app and wait until the updater has brought it to most
      users (older apps show the server's refusal as an error).
   5. Supabase → *Authentication → Attack Protection → Enable Captcha
      protection*: provider **Turnstile by Cloudflare**, the **secret key**
      from step 1, *Save*. The secret goes only there, never into the
      repository. To switch it off again, untick it.

   The app calls Auth as before; only when Auth refuses for the bot check
   does it open `check.html` in the browser and repeat the request once with
   the token (`gotrue_meta_security.captcha_token`). Refreshing a session is
   never checked. In `config.toml` it is `[auth.captcha]`, off.

## 2. Apply the migrations

**On the live project nothing needs doing:** today a push to `main` applies
new files in `migrations/` in file-name order through Supabase's GitHub
integration. Once the switch below is made, `.github/workflows/deploy-db.yml`
applies them instead, only after the tests passed (*Deploying migrations*
below). The SQL editor and the CLI below are only for a new project that
isn't connected to the repository.

**SQL editor:** open *SQL Editor → New query*, paste the whole
`migrations/20261202000000_microwork.sql`, *Run*; then the same with
`migrations/20261202010000_canonical_values.sql`, and so on for every file in
`migrations/`, in file-name order. The SQL editor runs as `postgres`, which can
create the trigger on `auth.users`.

**Before the first push that brings `20261214000100_verification.sql`:** that
file creates policies and a trigger on `storage.objects`. On a hosted project
`postgres` is not a member of `supabase_storage_admin` and doesn't need to be:
Supabase lets it create both there. Check it with a dry run in the SQL
editor, which changes nothing (each block ends with `rollback`); both must
finish without an error:
```sql
begin;
create policy gv_dry_run_probe on storage.objects for select to authenticated using (false);
rollback;

begin;
create trigger gv_dry_run_probe before update on storage.objects
  for each row when (false) execute function suppress_redundant_updates_trigger();
rollback;
```
If either fails (for example `must be owner of table objects`), don't push
`main` yet: applying the migrations would stop at that file (each file runs in
its own transaction, so the files before it stay applied and the desktop apps
keep working, but nothing after it is applied).

**Before the first push that brings `20261226000000_marketing.sql`:** besides
its trigger on `auth.users`, that file creates one on `auth.identities` (owned
by `supabase_auth_admin`; `postgres` holds the TRIGGER privilege on it, as on
`auth.users`). Check it with the same kind of dry run, which must finish
without an error:
```sql
begin;
create trigger gv_dry_run_probe before update on auth.identities
  for each row when (false) execute function suppress_redundant_updates_trigger();
rollback;
```
If it fails, don't push `main` yet, for the same reason.

**`20261214000100_verification.sql` can't be applied a second time on the
hosted project.** It begins its trigger section with `drop trigger if exists
id_documents_count_upload on storage.objects`, which only the table's owner
(`supabase_storage_admin`) may run once the trigger exists. The first push
is fine; after a `supabase migration repair` or a manual re-run, skip that
file. A later migration that changes a trigger on `storage.objects` must use
`create or replace trigger`, never `drop trigger` (as
`20261214000600_id_documents_never_reused.sql` does).

**After the push that brings the verification files,** check in the SQL
editor (read-only):
```sql
select jobname, schedule from cron.job;                                   -- gigvanta-id-documents
select extname from pg_extension where extname in ('pg_cron', 'pg_net');  -- both
select rolbypassrls, has_table_privilege('postgres', 'storage.objects', 'select')
  from pg_roles where rolname = 'postgres';                               -- t, t
```
The functions that read the ID folders run as `postgres`; without
`rolbypassrls` they would see no files (every person's request refused as
`documents_missing`, the clean-up finding nothing). Without the job or the
extensions, enable them and schedule the job as shown under *Automatic
deletion of ID documents*; the backup workflow deletes files meanwhile.

**Once `20261217000100_ended_jobs.sql` is applied,** check in the SQL editor
(read-only):
```sql
select jobname, schedule from cron.job;                                   -- gigvanta-past-jobs | 47 2 * * *
select count(*) from pg_trigger where tgname = 'jobs_ended_guard';        -- 1
```
Without the job, schedule it as shown under *Automatic deletion of ID
documents*.

**Once `20261217000200_shortlist_and_confirm.sql` is applied,** check in the
SQL editor (read-only):
```sql
select count(*) from pg_trigger where tgname in ('applications_guard_schedule', 'reviews_confirmed_job'); -- 2
select has_function_privilege('anon', 'public.confirm_completed(uuid)', 'execute');                     -- f
```

**Once `20261217000300_availability.sql` is applied,** check in the SQL
editor (read-only):
```sql
select count(*) from pg_trigger where tgname = 'private_details_availability_check';  -- 1
```

**Once `20261217000400_saved_searches.sql` is applied,** check in the SQL
editor (read-only):
```sql
select count(*) from pg_trigger where tgname = 'saved_searches_guard';                    -- 1
select relrowsecurity from pg_class where oid = 'public.saved_searches'::regclass;        -- t
select has_table_privilege('anon', 'public.saved_searches', 'select');                    -- f
```

**CLI** (a new project not connected to the repository only):
```bash
supabase login
supabase link --project-ref <ref>      # from the project URL
supabase db push                       # applies supabase/migrations/*
```
Run the CLI from the repository root (it finds `supabase/config.toml`).

Note: the migration revokes Supabase's default "grant everything to anon/
authenticated" for future tables created by `postgres` in `public`; new tables
need explicit GRANTs and RLS policies.

### The migration rules

`supabase/tools/check_migrations.py` runs first in the required "Online
accounts" job of `release.yml` and in the test job of `web.yml`, against the
pull request's base (on a push: the previous commit; on a new branch or after
a force push: `origin/main`, or the commit's parent when that is the commit
itself). CI runs the base commit's copy of the script (`origin/main`'s when
the base is unknown, the pushed copy only when neither has one), so a change
to the rules takes effect from the push after the one that makes it, and a
push can't switch off the check that judges it. Run it before opening a pull
request:
`python3 supabase/tools/check_migrations.py` (it reads the working tree,
untracked files too). It refuses:
* **editing, deleting or renaming a migration that is on `main`:**
  production has run it, so the change would never reach production. Add a
  new migration that redefines what needs to change (`create or replace`,
  `drop … if exists` + `create`), as every file since the first does;
* **a version not above the newest on `main`**, or two files with one
  version. The versions run ahead of the calendar (the newest is
  `20261226000000` while it is still December 2026), so `supabase migration
  new` would name a file below them and production would refuse it. Name a
  new file by hand: the newest version plus a step (`20261227100000_…`,
  then `20261227100100_…`), lower case with underscores;
* **destructive statements** in a new migration: `DROP TABLE`, `DROP
  SCHEMA`, `DROP [COLUMN]` and `ALTER [COLUMN] … [SET DATA] TYPE` in an
  `ALTER TABLE` (the keyword `COLUMN` is optional in PostgreSQL), `DROP
  TYPE`, `DOMAIN`, `EXTENSION` or `OWNED`, any other `DROP … CASCADE` but a
  constraint's (a view's `CASCADE` would take the policies that use it
  along, and a function's the triggers and policies that call it, such as
  the suspension guard or a minors' message rule: change a body with `create
  or replace`; a signature change without `CASCADE` fails and names what to
  re-create), a `DROP` whose kind is a placeholder or a concatenation (`drop
  %s`), `ON DELETE CASCADE` given to an existing table in an `ALTER TABLE`
  (`ADD CONSTRAINT` or a new column's `REFERENCES`: every later delete of
  the row it points to deletes these rows too, as a job's deletion once took
  its chats and reported messages; a new table's own keys may cascade),
  `RENAME` (of anything but a function, procedure, policy, trigger,
  index, constraint or view), `TRUNCATE`, `DELETE` or `UPDATE` of any table
  (with or without a schema, quoted or not, `table *` too) without a `WHERE` of its own (a
  `WHERE` inside a subquery doesn't count), and `EXECUTE` of anything but a
  string written out in the statement (`EXECUTE '…'`, `EXECUTE format('…',
  …)`; not a variable, not a literal joined to a variable), `INSERT … SELECT
  … ON CONFLICT … DO UPDATE` whose `SELECT` has no `WHERE` of its own (it can
  rewrite every row of a table, itself included; `INSERT … VALUES … ON
  CONFLICT … DO UPDATE` stays allowed), and any `INSERT`, `UPDATE`, `DELETE`
  or `TRUNCATE` of `cron.job` or `cron.job_run_details` (jobs change only
  through `cron.schedule`, `cron.schedule_in_database` and `cron.unschedule`;
  clearing old run logs with `DELETE FROM cron.job_run_details … WHERE …`
  is allowed); also, with no marker that allows it, a carriage return not
  followed by a line feed (PostgreSQL ends a line and a `--` comment there,
  so save migrations with LF line endings) and any mention of
  `standard_conforming_strings` outside comments (`SET`, `set_config`,
  `ALTER … SET`: with it off a backslash escapes a quote, and the rules would
  read the strings differently from PostgreSQL). Comments and top-level
  quoted strings aren't read; function and `DO` bodies are, and so is every
  string in them that starts like a statement (`alter …`, `drop …`, `delete
  …`, …; not a `RAISE` message) and the text of a string that a statement
  runs (`EXECUTE`, `cron.schedule`, `cron.alter_job`). Strings are read as
  PostgreSQL reads them: two literals separated by a line break are one,
  `E'\164runcate'` and `U&'\0074runcate'` (with or without `UESCAPE`) are
  `truncate`, and `U&"messag\0065s"` is `"messages"`. A quoted identifier
  is read as its name when that is a plain lower-case name and not a
  keyword (`"cron"."job"` is `cron.job`); anything else in quotes (a `;`, a
  parenthesis, `"where"`) is never read as SQL. Function bodies copied
  forward from their newest version pass as they stand (the rules above
  allow what the existing bodies do). File names are read as
  they are (also one with a non-ASCII letter, which is refused by the name
  rule). Data is never thrown away or reshaped by a migration.
  Dropping and adding constraints, policies, triggers, functions and views
  (without `CASCADE`) stays allowed, and so does dropping or emptying a
  temporary table the same file created. A line ending in `--
  check_migrations: allow (why)` is not checked, for a statement the owner
  reviewed (reloading a lookup table, as
  `20261210000000_notification_previews.sql` does with `delete from
  private.grapheme_breaks;`, needs it now). A change that really needs one
  of them is done by the owner, by hand, after a backup.

Every migration must also be safe to run twice (`if not exists`, `create or
replace`, guarded DDL), and anything the hosted platform may refuse (a
`CREATE ROLE`, grants on Supabase's own schemas) goes in a `DO` block with an
exception handler that records what happened: a failed migration blocks
every later one.

### Deploying migrations

`deploy-db.yml` ("Deploy database") runs when "Build & release" succeeded for
a push to `main`, then waits for "Website tests" on the same commit (every
30 s, up to 60 minutes; a failed, cancelled or missing run fails it and GitHub
emails the owner), then runs a pinned Supabase CLI in the GitHub environment
`production`: `supabase db push --db-url "$PROD_DB_URL"`. Only main's newest
commit deploys: a run for a commit that `main` has moved past (checked while
it waits and again right before the push) prints a notice and succeeds, since
production may already hold the newer commit's migrations and the newer
commit's run applies everything. Runs for pull requests never start it, and
"Website tests" runs on `main` are never cancelled or replaced while queued
(every push to `main` runs its whole browser suite; Pages, too, publishes
only main's newest commit). The CLI records each
version in `supabase_migrations.schema_migrations`, the table the
integration uses too, so a version is applied once.

**It is in dry-run mode now:** it lists the pending versions and applies
nothing. The owner's one-time set-up:
1. *Settings → Environments → New environment* `production`; *Deployment
   branches*: `main` only (the health check below has an environment of its
   own, `production-health`).
2. Secret `PROD_DB_URL` in that environment: the **session pooler**
   connection string (*Connect → Session pooler*, port 5432; GitHub's
   runners have no IPv6 for the direct host), with the `postgres` password,
   percent-encoded. Without it the workflow prints a notice and succeeds.
3. Watch a few dry runs list the right versions.
4. **The switch:** turn off the Supabase GitHub integration's automatic
   apply on push (*Project Settings → Integrations → GitHub*), then change
   one line in `.github/workflows/deploy-db.yml`: `APPLY: 'false'` →
   `APPLY: 'true'`. The next merged migration is applied by the workflow,
   exactly once.
5. After the switch, chain the website to it: in `pages.yml` the main-branch
   deploy follows `'Deploy database'` instead of `'Website tests'`, so the
   site never runs ahead of the schema it needs (until then the Pages
   deploy stays chained to "Website tests", as now).

Repository rules (owner, *Settings → Rules → Rulesets*): `main` needs a pull
request, an up-to-date branch and the checks "Online accounts (local
Supabase stack)", "Linux build + tests" and "Website tests" (it reports on
every pull request, see `web.yml`), with the owner as the audited bypass;
`v*` tags may be created by maintainers only. Secret scanning and push
protection on (*Settings → Code security*).

**Backups.** Before the first stage 1 migration (`20261227100000`) the owner
takes an encrypted manual dump on their own computer (`supabase db dump
--db-url … --role-only`, then the schema, then `--data-only`; encrypt the
files, never commit them) and records the date here:
* Manual dump before stage 1: **not recorded yet** (owner: replace with the
  date, e.g. 2026-12-20).

### Production health check

`.github/workflows/health.yml` runs at :07 and :37 every hour in the GitHub
environment `production-health` (its own, so 48 runs a day don't fill
`production`'s deployment history): `psql "$HEALTH_DB_URL" -c 'select
private.health_report()'`, read by `supabase/tools/health_check.py`. It fails
(GitHub emails the owner) when a safety count isn't 0 and warns about youth
jobs without times and an open pg_net queue (item 44). Without the secret it
prints a notice and succeeds.

`gigvanta_health` may log in only while nothing but the report is in its
reach (item 44). On Supabase's image today PUBLIC can run pgsodium's
security definer functions and use pg_net's queue, so it **can't log in**,
and the owner reads the report by hand instead, in the SQL editor:
```sql
select private.health_report();                 -- every safety count 0
select value from private.health_notes;         -- health_role: ready, or no login: <what blocks it>
select private.health_role_refresh();           -- looks again (after the platform's grants changed)
```
Once `health_role_refresh()` answers `ready` (and never by switching LOGIN on
by hand: the refresh takes such a login away again):
1. In the SQL editor, give the role a long random password (never commit
   it): `alter role gigvanta_health with password '<random>';`
2. *Settings → Environments → New environment* `production-health`
   (*Deployment branches*: `main`; no required reviewers), secret
   `HEALTH_DB_URL`: the session pooler string with the user
   `gigvanta_health.<project-ref>` and that password.
3. Run it by hand once (*Actions → Production health → Run workflow*): every
   safety count must be 0. If the platform later opens something to PUBLIC,
   `health_role_exposed` goes above 0 and the run fails: run
   `select private.health_role_refresh();` (it takes the login away) and
   delete the secret.

## 3. URL and anon key

*Project Settings → API* (or *Data API*): **Project URL**
(`https://<ref>.supabase.co`) and the **anon / publishable** key. These two
go into the app and the website. Never ship the `service_role` key.

## 4. Local stack and tests

Requires Docker. The images (`public.ecr.aws/supabase/postgres:15.8.1.020`,
`public.ecr.aws/supabase/gotrue:v2.164.0`, `public.ecr.aws/supabase/postgrest:v12.2.3`,
`public.ecr.aws/supabase/storage-api:v1.100.1`) are pulled on first use (about
1 GB to download, 4 GB on disk). CI runs these tests in the `online` job.

```bash
supabase/dev/stack.sh up      # starts db (54322), GoTrue, Storage, PostgREST, gateway (54321); applies new migrations
supabase/dev/stack.sh env     # SUPABASE_URL / SUPABASE_ANON_KEY / SUPABASE_SERVICE_KEY
supabase/dev/stack.sh reset   # fresh database
supabase/dev/stack.sh down
CAPTCHA=1 supabase/dev/stack.sh reset   # the same with Cloudflare's bot check on (see below)

python3 -m venv supabase/.venv && supabase/.venv/bin/pip install pytest requests
supabase/.venv/bin/pytest -q supabase/tests
```

A second, independent stack can run beside the first (for example for a
second checkout): give it a name and its own ports, and load its settings with
`set -a` so the tests see the container names too.

```bash
export MICROWORK_STACK=mw2 MICROWORK_GW_PORT=55321 MICROWORK_DB_PORT=55322 MICROWORK_AUTH_PORT=55331 \
       MICROWORK_REST_PORT=55332 MICROWORK_STORAGE_PORT=55333 MICROWORK_FAKE_RESEND_PORT=55334
supabase/dev/stack.sh reset
set -a; eval "$(supabase/dev/stack.sh env)"; set +a
supabase/.venv/bin/pytest -q supabase/tests
```

`stack.sh up` starts `dockerd` if needed, verifies the image created the
Supabase roles, waits for GoTrue to migrate the `auth` schema, starts Storage
and waits for it to migrate the `storage` schema, then applies the migrations
as `postgres` (like the SQL editor; they may create policies on
`storage.objects`) and starts PostgREST. Applied files are recorded in
`private.dev_migrations`, so running `up` again on a running stack applies only
migration files added since, starts any service that isn't running and
restarts the gateway if `gateway.py` changed; `reset` starts over with a fresh
database. The gateway (`dev/gateway.py`, stdlib) maps `/auth/v1/*` → GoTrue,
`/rest/v1/*` → PostgREST and `/storage/v1/*` → Storage, requires `apikey` =
anon or service key, and adds `Authorization: Bearer <apikey>` when none is
sent, like Kong. Its CORS preflight allows `authorization, apikey,
content-type, prefer, range, x-client-info, accept-profile, content-profile,
x-upsert, cache-control`; production allows any requested header, so a header
the web starts sending must be added here too. Email is auto-confirmed.

Storage (`microwork-storage`, host port 54333, or `MICROWORK_STORAGE_PORT`)
runs the same Storage API version as the hosted project (its
`/storage/v1/version`; check it when you move the image tag). It keeps files
inside the container, so `down` and `reset` discard them with the database. A
SQL `delete from storage.objects` removes only the row, never the file: delete
files through the Storage API. Dev keys are signed with a fixed, public dev secret — never use
them anywhere else. DB access: `psql postgres://postgres:postgres@127.0.0.1:54322/postgres`.

`CAPTCHA=1` starts GoTrue with the Turnstile check on and Cloudflare's
always-pass **test** secret (`1x0000000000000000000000000000000AA`); the app
and `website/check.html?sitekey=1x00000000000000000000AA` then pass it with
Cloudflare's always-pass test site key. Every other test expects the check
off, so with `CAPTCHA=1` run only `CAPTCHA=1 pytest -q supabase/tests -k turnstile`
(it is skipped otherwise), then `stack.sh reset` without it. GoTrue checks each
token with `challenges.cloudflare.com`; when its container can't reach that
host, the part with a token is skipped and says why. GoTrue 2.164 answers a
call without a token with `500 {"msg": "captcha verification process
failed"}` and a refused token with `400 {"error_code": "captcha_failed"}`; the
app takes both as "do the check". `stack.sh status` shows whether it is on.

The listing rules (item 46) are off for the test run: `conftest.py`,
`tests/web/e2e/fixtures.mjs` and `tst_online` call `rpc/set_listing_rules`
with `p_checks_on: false` on their stack. `stack.sh reset` turns them on
again.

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
