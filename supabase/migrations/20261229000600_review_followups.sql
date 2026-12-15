-- The review of new employers' listings, follow-ups: a held job's text in
-- notices and emails, padded descriptions, fixed pay for a run of dates, the
-- support list's order, trust, old drafts and a flexible job's hours
--
-- 1. While a job isn't approved (held for review or declined), what its
--    applicants are told leaves out its title, as for an employer who is
--    suspended or limited toward them: the application's status, the
--    shortlist, a changed pay, a raised age limit, closing, deleting and
--    hiding. Closing a held job doesn't say the employer can still accept
--    them (they can't while it is held). The emails read the title when they
--    are sent and leave it out too while the job isn't approved (their .nojob
--    lines). The employer's own notices still name the job.
--    A later year of birth that closes an application, and a review of the
--    worker, leave it out too. (private.applications_after,
--    private.applications_shortlist_notice, private.jobs_after_update,
--    private.jobs_before_delete, private.tell_job_hidden,
--    private.private_details_age_rules, private.reviews_after_insert,
--    private.email_items_for)
-- 2. A description's 120 characters are counted on letters, digits and
--    single spaces (after NFC): punctuation, emoji and combining marks don't
--    make up the minimum. Any Unicode space (a no-break space too) is a
--    space and numbers such as ½ are digits, as the website and the desktop
--    app count them. (private.listing_text_chars,
--    private.listing_text_problem)
-- 3. A fixed pay for a run of dates covers every shift of the run (its days,
--    only the chosen weekdays when there are any), not one shift.
--    (private.listing_run_days, private.listing_fixed_min with the weekdays,
--    private.listing_pay_problem with the weekdays, private.listing_problem)
-- 4. Staff's support list (new requests): within each topic, requests from
--    accounts that were less than a day old when they sent them come after
--    the others, newest first, so a pile of them can't hide a fresh one or
--    anyone else's; those that may be under 18 come before the other new
--    ones. Each row has queue_total and staff page on with p_offset, so no
--    request is out of reach. Brand-new accounts send at most
--    support_settings.new_safety_per_hour safety requests an hour from one
--    network address (default 20; hint support_busy, as for signed-out
--    senders), and those that may be under 18 at most 3 times that,
--    counted apart; only an application to an approved job, or a chat in
--    which an account over a day old has written, lets one through.
--    (public.mod_support_queue, public.submit_support_request)
-- 5. Trust counts only approved listings that are on Gigvanta (open, not
--    hidden): a draft from before the review (review_state 'approved' by the
--    column's default) doesn't make its employer trusted, nor does a closed
--    listing. (private.listing_counts_for_trust) When a moderator's approval makes the employer
--    trusted, the employer's other open listings waiting for review (never
--    declined, not hidden, as the queue shows them) go live too, each logged
--    and noticed like the first. A listing the queue leaves out (hidden
--    after reports, a suspended employer's, not open) can't be decided
--    (not_pending) until it is back in the queue.
--    (private.employer_trusted, private.listing_reheld,
--    public.mod_decide_listing) Edit job asks
--    rpc/my_listing_change_rechecked(p_job) whether a bigger change to the
--    employer's approved job would send it back, to say so before the save.
--    An approved listing changed before its employer is trusted goes back to
--    the queue only on more than a small fix, measured against what the
--    moderator approved (private.job_approved): the schedule and its
--    details, the age, the place or a lower pay, more than 3 words added or
--    removed, or an added word that isn't plain letters or names a way to
--    get in touch in any of its known forms ("snapchatu", "mailem"; whole
--    words, so "telocvicna" or "pisek" is a word like any other). Fixing a
--    typo in the title, the description or Skills keeps it live. A job open to people under 18 gets no small fix:
--    any word added or removed sends it back. (private.listing_words,
--    private.listing_material_change, private.jobs_review_hold)
--    Every job open to people under 18 waits for a moderator whoever
--    posts it (an admin's own too; trusted_after 0 doesn't turn this off,
--    only listing_rules.youth_review on a test stack does), and
--    again when its words (title, description, skills, schedule details),
--    schedule or age change, raising the age to 18 included; Edit job says so (my_listing_change_rechecked).
--    The queue marks it (`youth`, for the checklist of the youth rules),
--    and marks schedule details in the employer's own words (any for a
--    flexible job or one without a schedule, else other than the generated
--    text) as `youth_details`.
--    (private.listing_schedule_text, private.listing_date_text,
--    private.listing_range_text, private.listing_youth_free_text,
--    private.listing_youth_review, public.mod_listing_queue)
-- 6. Publishing a draft that was never public and that no moderator
--    approved (one from before the review is 'approved' by the column's
--    default) is decided as a new job: live if the employer is trusted, else
--    held; such drafts of employers who aren't trusted are set to 'pending'
--    once. (private.listing_ever_approved, private.jobs_review_hold)
-- 7. A job's schedule details, for every kind of schedule, are held to the
--    youth limits (over 40 hours in all, over 8 a day or a shift, the night
--    or a time outside 06:00-22:00, with H:MM, H.MM or am/pm times:
--    youth_hours, whatever the listing checks' switch), and a flexible job
--    for adults whose details start with more than adult_week_hours is
--    job_schedule_unrealistic. A span of clock times written with minutes
--    ("22:00-06:00", "od 22:00 do 6:00") over the night or over 8 hours
--    counts too, and so do spans of whole hours ("od 22 do 6", "22 až 6",
--    "8-20") and a start "ve 23 hodin". So do "22:00 až 6:00", a length
--    glued to its unit ("12hodinové směny", not "40hodinový týden"), "po
--    12 hodinách", a whole hour in the morning ("do 2 ráno", "4 ráno"),
--    "až do rána", a bare start before 6 in a morning shift ("ranní směna
--    od 4"), a bare late hour ("do 23", "zavírání ve 23"), and numbers in
--    words, nula to dvacet čtyři in their case forms ("od čtyř ráno",
--    "od deseti večer do šesti ráno", "dvanáctihodinové"), read as digits
--    first, and so are English ones ("twelve-hour", "forty-five hours"). In
--    English also "12-hour shifts", "shifts of up to 12 hours", "work 10
--    hours" and am/pm spans ("8am-8pm", "8am to 8pm"); and shift patterns
--    ("nepřetržitý provoz", "třísměnný provoz", "dvanáctky", "krátký a
--    dlouhý týden", "three-shift", "continuous operation").
--    "12 h" alone stays hours in all. A job for people under 18 whose
--    title, description or skills ask for such hours is refused the same
--    way (youth_hours). The check uses a fixed set of patterns, compiled
--    once per session, and skips those whose words aren't in the text; a
--    text is read only when it is new or changed, or the age is, and the
--    words only for a job open to people under 18 (under 1.5 ms a text,
--    so 101 jobs go in one request well inside the 8 s statement timeout).
--    (private.listing_flexible_raw_minutes,
--    private.listing_flexible_youth_problem, private.jobs_youth_hours,
--    private.listing_schedule_problem)
-- 8. A moderator whose account has any open restriction
--    (private.account_restrictions: private.is_restricted, one that only
--    reports made too) is no moderator: not in any rpc/mod_* function (the
--    verification queue, ID documents, reports, the log, listings, support)
--    nor in the id-documents storage policy, all of which ask
--    private.is_moderator. The reports reach other moderators, whose
--    restore lifts it. An admin stays an admin. (private.is_moderator)
-- 9. A moderator too close to someone (private.mod_conflict,
--    20261229000200_support.sql: either has blocked the other, the person
--    reported the moderator or their content, or they deal with each other)
--    gets neither their listings nor their verification: not in the queues,
--    and the decisions and the ID photos refuse (own_case); an admin does.
--    (public.mod_listing_queue, public.mod_decide_listing,
--    public.mod_verification_queue, public.mod_open_document; and
--    public.mod_decide_verification in 20261229000400_listing_support_checks.sql)
-- 10. A signed-out support request goes to admins only, as its sender's age
--    is unknown (private.support_visible, 20261229000200_support.sql); the
--    queue gives its address to admins only, and says when the sender's
--    account, or the account with that address, may be under 18
--    (possible_minor). (public.mod_support_queue)
-- 11. Deleting a job clears the listing review's copy of its title and the
--    moderator's reason, unless the job was reported (then after a year,
--    private.support_bot_run). (private.jobs_before_delete)
-- 12. Deleting an account deletes its jobs' listing review rows (unless the
--    job was reported: as 11) and the support requests it sent, signed in or
--    signed out from its address, but a safety request nobody has marked
--    done: that one stays without the account, for admins only, and goes a
--    year after it is done (support_requests.user_id is on delete set null,
--    20261229000200_support.sql).
--    (private.job_reviews.employer_id, private.account_delete_reviews_and_support)
-- 13. The report queue and its decisions leave out, for a moderator who
--    isn't an admin, an item whose owner, whose review subject or any of
--    whose open reporters is too close to them (private.mod_conflict), as
--    the listing, verification and support paths do: own_case.
--    (public.mod_report_queue, public.mod_resolve_report)
-- 14. Sending an approved job back to review only takes it off the public
--    listings, search and alerts: everyone who applied (any status of the
--    application) keeps it. rpc/my_application_jobs gives them the version a
--    moderator last approved (never the unchecked words), so the job page,
--    Message, Something went wrong and Leave review stay on the website.
--    (public.my_application_jobs)
-- 15. Support: every safety request and every request of someone who may
--    be under 18 goes to Gigvanta's admins only; a moderator who isn't an
--    admin gets only other topics from adults (private.support_visible,
--    20261229000200_support.sql), and a moderator whose account has any
--    open restriction is no moderator (8). A suspended account, which can't
--    sign in to read a reply, is shown as such, with its address to an
--    admin; an adult's reply email carries the whole reply, while to someone
--    who may be under 18 it carries no text and says an admin will write to
--    their address (public.mod_support_reply, private.email_group and the
--    email texts in 20261229000200_support.sql; private.email_items_for,
--    private.email_candidates; public.mod_support_queue).
-- 16. An employer who hasn't confirmed being 18 or over
--    (private.employer_unconfirmed: no year of birth, or one that says they
--    may be under 18, typed after posting too) has no listing waiting for
--    review: each is declined at once with a fixed reason and fixed words
--    to them, no moderator's text, and no moderator or admin can approve
--    one (not_pending); a change that would send their job back to the
--    queue is refused (adult_unconfirmed). One whose year says they may be
--    under 18 has their open approved listings taken off Gigvanta too (their
--    own fixed words); one with no year keeps theirs open, as before. Only a
--    real change of the year (or of the oldest year given) does this. Nor is their verification
--    request (nor that of anyone who may be under 18) in a moderator's
--    queue; an admin still sees it, and only an admin opens, signs or
--    deletes their ID photos (public.mod_open_document refuses with
--    not_pending; private.moderator_may_open, which the id-documents storage
--    policies ask, says no). (private.withdraw_unconfirmed_listings,
--    public.mod_listing_queue, public.mod_decide_listing,
--    public.mod_verification_queue, public.mod_open_document,
--    private.moderator_may_open, private.jobs_review_hold;
--    public.mod_decide_verification in
--    20261229000400_listing_support_checks.sql)
--
-- Redefined from their newest bodies: private.applications_after,
-- private.applications_shortlist_notice, private.jobs_after_update,
-- private.jobs_before_delete, private.tell_job_hidden,
-- private.private_details_age_rules and private.reviews_after_insert
-- (20261227000000_safety_highs.sql); private.email_items_for
-- (20261228000400_suspension_followups.sql on main, which only adds the
-- suspended sender's name to 20261227100100_suspension.sql);
-- private.listing_text_problem, private.listing_reheld,
-- public.mod_decide_listing and public.submit_support_request
-- (20261229000400_listing_support_checks.sql); private.listing_fixed_min,
-- private.listing_pay_problem, private.listing_problem and
-- public.mod_support_queue (20261229000500_review_hold_fixes.sql);
-- public.mod_listing_queue (20261229000400_listing_support_checks.sql);
-- private.employer_trusted (20261229000100_listing_review.sql);
-- private.jobs_review_hold (20261229000500_review_hold_fixes.sql);
-- private.jobs_youth_hours (20261220000000_age_rechecks.sql);
-- policy jobs_select_auth (20261229000500_review_hold_fixes.sql);
-- private.listing_schedule_problem (20261229000000_listing_quality.sql);
-- private.is_moderator (20261228000700_existence_and_ratings.sql);
-- public.mod_verification_queue (20261214000600_id_documents_never_reused.sql);
-- public.mod_open_document (20261214000500_id_documents_only_when_sent.sql);
-- private.moderator_may_open (20261214000700_moderator_decision_window.sql);
-- public.mod_report_queue (20261228000000_staff_checks.sql);
-- public.mod_resolve_report (20261224200000_review_safety.sql).
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. A held job's text reaches nobody but its employer
-- -----------------------------------------------------------------------------

-- As in 20261227000000_safety_highs.sql; the worker's notices leave out the
-- title while the job isn't approved.
create or replace function private.applications_after()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_job    public.jobs%rowtype;
  v_worker text;
  v_plain  boolean;
begin
  select * into v_job from public.jobs where id = new.job_id;
  select display_name into v_worker from public.profiles where id = new.worker_id;

  if tg_op = 'INSERT' then
    perform private.notify(v_job.employer_id, 'application', 'New application',
                           format('%s applied to "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    return null;
  end if;

  if new.status is distinct from old.status then
    -- What the worker is told names the job unless the employer is limited
    -- toward them or the job isn't approved.
    v_plain := private.contact_refusal(v_job.employer_id, new.worker_id, false) = 'restricted'
               or v_job.review_state is distinct from 'approved';
    if new.status = 'withdrawn' then
      perform private.notify(v_job.employer_id, 'application_withdrawn', 'Application withdrawn',
                             format('%s withdrew from "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    elsif new.status = 'pending' then
      -- reopened after a withdrawal -> employer
      perform private.notify(v_job.employer_id, 'application', 'New application',
                             format('%s applied again to "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    elsif new.status = 'rejected' and current_setting('gigvanta.closing_for_age', true) = 'on' then
      null;   -- jobs_after_update says why
    elsif new.status = 'rejected' and old.status = 'accepted' then
      perform private.notify(new.worker_id, 'application_status', 'Place cancelled',
                             case when v_plain then 'The employer cancelled your place on a job you applied to.'
                                  else format('The employer cancelled your place on %s.', v_job.title) end,
                             new.job_id);
    elsif new.status = 'cancelled' and new.cancelled_by = 'worker' then
      perform private.notify(v_job.employer_id, 'application_withdrawn', 'Work cancelled',
                             format('%s cancelled the work on "%s".', v_worker, v_job.title)
                               || coalesce(' Reason: ' || new.cancel_reason, ''),
                             new.job_id, new.worker_id);
    elsif new.status = 'cancelled' then
      -- (A reason is refused where the employer may not write: applications_guard_work.)
      perform private.notify(new.worker_id, 'application_status', 'Place cancelled',
                             case when v_plain then 'The employer cancelled the work on a job you applied to.'
                                  else format('The employer cancelled the work on "%s".', v_job.title) end
                               || coalesce(' Reason: ' || new.cancel_reason, ''),
                             new.job_id);
    else
      perform private.notify(new.worker_id, 'application_status',
                             case new.status
                               when 'accepted'    then 'Application accepted'
                               when 'rejected'    then 'Application rejected'
                               when 'in_progress' then 'Job started'
                               when 'completed'   then 'Job completed'
                               else 'Application updated' end,
                             case when v_plain then 'A job you applied to: ' || replace(new.status, '_', ' ')
                                  else format('"%s": %s', v_job.title, replace(new.status, '_', ' ')) end,
                             new.job_id);
    end if;

    if new.status = 'completed' then
      -- An hourly job is paid for the hours the employer confirmed.
      insert into public.transactions (application_id, amount, completed_at)
      values (new.id,
              case when v_job.payment_type = 'hourly' and new.hours is not null
                   then round(v_job.payment * new.hours, 2) else v_job.payment end,
              now())
      on conflict (application_id) do nothing;
    end if;
  end if;
  return null;
end;
$$;

-- As in 20261227000000_safety_highs.sql; without the title while the job
-- isn't approved.
create or replace function private.applications_shortlist_notice()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_new      int;
  v_title    text;
  v_employer uuid;
  v_state    text;
begin
  insert into private.shortlist_notices (application_id) values (new.id)
  on conflict (application_id) do nothing;
  get diagnostics v_new = row_count;
  if v_new > 0 then
    select j.title, j.employer_id, j.review_state into v_title, v_employer, v_state
      from public.jobs j where j.id = new.job_id;
    perform private.notify(new.worker_id, 'application_status', 'Shortlisted',
                           case when private.contact_refusal(v_employer, new.worker_id, false) = 'restricted'
                                     or v_state is distinct from 'approved'
                                then 'A job you applied to: shortlisted'
                                else format('"%s": shortlisted', v_title) end,
                           new.job_id);
  end if;
  return null;
end;
$$;

-- As in 20261227000000_safety_highs.sql; while the job isn't approved, its
-- applicants get the lines without the title (the employer's own notice keeps
-- it), and closing it doesn't say the employer can still accept them.
create or replace function private.jobs_after_update()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_cancelled uuid[] := '{}';   -- were accepted: their place is cancelled
  v_closed    uuid[] := '{}';   -- were pending: their application is closed
  v_held      boolean := new.review_state is distinct from 'approved';
begin
  -- 1. A raised age limit closes the applications of workers now under it.
  if new.min_age > old.min_age then
    -- Wait for an accept or start still being saved, and keep any from
    -- starting until this is saved (section 3); the update below then reads
    -- the applications as they are now.
    perform private.lock_job_applications(new.id);
    perform set_config('gigvanta.closing_for_age', 'on', true);
    with under_age as (
      select a.id, a.worker_id, a.status as was
        from public.applications a
       where a.job_id = new.id and a.status in ('pending', 'accepted')
         and private.worker_max_age(a.worker_id) < new.min_age),
    closed as (
      update public.applications a set status = 'rejected'
        from under_age u
       where a.id = u.id and a.status = u.was
      returning a.worker_id, u.was)
    select coalesce(array_agg(worker_id) filter (where was = 'accepted'), '{}'),
           coalesce(array_agg(worker_id) filter (where was = 'pending'), '{}')
      into v_cancelled, v_closed
      from closed;
    perform set_config('gigvanta.closing_for_age', '', true);

    perform private.job_notice(w, new.employer_id, new.id, 'application_status', 'Place cancelled',
                               case when v_held
                                    then format('A job you applied to is now only open to people aged %s or over, '
                                                'so your place was cancelled.', new.min_age)
                                    else format('"%s" is now only open to people aged %s or over, so your place '
                                                'was cancelled.', new.title, new.min_age) end,
                               format('A job you applied to is now only open to people aged %s or over, '
                                      'so your place was cancelled.', new.min_age),
                               false)
       from unnest(v_cancelled) w;
    perform private.job_notice(w, new.employer_id, new.id, 'application_status', 'Application closed',
                               case when v_held
                                    then format('A job you applied to is now only open to people aged %s or over, '
                                                'so your application was closed.', new.min_age)
                                    else format('"%s" is now only open to people aged %s or over, so your '
                                                'application was closed.', new.title, new.min_age) end,
                               format('A job you applied to is now only open to people aged %s or over, '
                                      'so your application was closed.', new.min_age),
                               false)
       from unnest(v_closed) w;
  end if;

  -- 2. A real change of pay tells everyone still waiting or working (not
  -- those the age just closed out), at most one unread a day; a cut (or a
  -- new pay type) as a new notice, up to three a day.
  if new.payment_type is distinct from old.payment_type or new.payment is distinct from old.payment then
    -- (Without the title, without the amount too: the employer chooses it,
    -- and any 10-digit number can be a phone number.)
    perform private.job_notice(a.worker_id, new.employer_id, new.id, 'job', 'Pay changed',
                               case when v_held then 'The pay for a job you applied to has changed.'
                                    else format('The pay for "%s" is now %s.', new.title,
                                                private.format_pay(new.payment_type, new.payment)) end,
                               'The pay for a job you applied to has changed.',
                               true,
                               new.payment_type is distinct from old.payment_type or new.payment < old.payment)
       from public.applications a
      where a.job_id = new.id and a.status in ('pending', 'accepted', 'in_progress')
        and a.worker_id <> all (v_cancelled || v_closed);
  end if;

  -- 3. Closing an open job tells the people waiting on it. Closed by the
  -- nightly job (close_past_jobs) because its last day has passed, it says
  -- so, and the employer is told too. Closed by the employer, at most one
  -- unread a day.
  if old.status = 'open' and new.status = 'closed' then
    if coalesce(current_setting('gigvanta.closing_for_end', true), '') = 'on' then
      perform private.job_notice(a.worker_id, new.employer_id, new.id, 'job_closed', 'Job closed',
                                 case when v_held
                                      then 'A job you applied to is no longer taking applications. Its last day '
                                           'has passed.'
                                      else format('"%s" is no longer taking applications. Its last day has passed.',
                                                  new.title) end,
                                 'A job you applied to is no longer taking applications. Its last day has passed.',
                                 false)
         from public.applications a
        where a.job_id = new.id and a.status = 'pending';
      perform private.notify(new.employer_id, 'job_ended', 'Job ended',
                             format('"%s" has passed its last day and was closed.', new.title),
                             new.id);
    elsif v_held then
      -- Nobody is accepted while the job waits for review.
      perform private.job_notice(a.worker_id, new.employer_id, new.id, 'job_closed', 'Job closed',
                                 'A job you applied to is no longer taking applications. You can withdraw your '
                                 'application from My applications.',
                                 'A job you applied to is no longer taking applications. You can withdraw your '
                                 'application from My applications.',
                                 true)
         from public.applications a
        where a.job_id = new.id and a.status = 'pending';
    else
      perform private.job_notice(a.worker_id, new.employer_id, new.id, 'job_closed', 'Job closed',
                                 format('"%s" is no longer taking applications. The employer can still accept yours, '
                                        'or you can withdraw it from My applications.', new.title),
                                 'A job you applied to is no longer taking applications. The employer can still '
                                 'accept yours, or you can withdraw it from My applications.',
                                 true)
         from public.applications a
        where a.job_id = new.id and a.status = 'pending';
    end if;
  end if;
  return null;
end;
$$;

-- As in 20261227000000_safety_highs.sql; without the title while the job
-- isn't approved. The listing review's copy of the title and the
-- moderator's reason (private.job_reviews, often quoting the listing) go
-- with the job, unless it was reported: then they stay like the reported job
-- itself (private.retained_records), and the minute job clears them after a
-- year (private.support_bot_run). The log keeps who decided what, and when.
create or replace function private.jobs_before_delete()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_mod   boolean := coalesce(current_setting('gigvanta.removed_by_moderator', true), '') = 'on';
  v_plain text := case when v_mod
                       then 'A job you applied to was removed by a Gigvanta moderator, so your application was closed.'
                       else 'A job you applied to was removed by the employer, so your application was closed.' end;
begin
  perform private.job_notice(a.worker_id, old.employer_id, null, 'job_removed',
                             case when v_mod then 'Job removed by a moderator' else 'Job removed' end,
                             case when old.review_state is distinct from 'approved' then v_plain
                                  else format(case when v_mod
                                                   then '"%s" was removed by a Gigvanta moderator, so your application was closed.'
                                                   else '"%s" was removed by the employer, so your application was closed.' end,
                                              old.title) end,
                             v_plain,
                             false)
     from public.applications a
    where a.job_id = old.id and a.status in ('pending', 'accepted');

  -- (The subquery reads the chats as they were before this update.)
  update public.conversations c
     set job_id = null,
         former_job_id = case when exists (select 1 from public.conversations o
                                            where o.user_a = c.user_a and o.user_b = c.user_b
                                              and o.job_id is null and o.former_job_id is null)
                              then old.id end
   where c.job_id = old.id;

  if not exists (select 1 from public.reports r where r.target_kind = 'job' and r.target_id = old.id) then
    update private.job_reviews r
       set title = null, reason = null
     where r.job_id = old.id and (r.title is not null or r.reason is not null);
  end if;
  return old;
end;
$$;

-- As in 20261227000000_safety_highs.sql; applicants hear of it without the
-- title while the job isn't approved.
create or replace function private.tell_job_hidden(p_job uuid)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare v_job public.jobs%rowtype; v_worker uuid;
begin
  select * into v_job from public.jobs where id = p_job;
  if not found then return; end if;
  perform private.notify(v_job.employer_id, 'job_hidden', 'Job hidden after reports',
    format('"%s" was reported and is hidden. It takes no new applications or hires, and can''t be edited '
           'or deleted, until a Gigvanta moderator has reviewed it. Work already agreed can be finished.',
           v_job.title), p_job);
  for v_worker in select a.worker_id from public.applications a
                   where a.job_id = p_job and a.status in ('pending', 'accepted') loop
    perform private.job_notice(v_worker, v_job.employer_id, p_job, 'job_hidden', 'Job on hold',
      case when v_job.review_state is distinct from 'approved'
           then 'A job you applied to was reported and is hidden. Nobody new can be hired for it until a Gigvanta '
                'moderator has reviewed it.'
           else format('"%s" was reported and is hidden. Nobody new can be hired for it until a Gigvanta '
                       'moderator has reviewed it.', v_job.title) end,
      'A job you applied to was reported and is hidden. Nobody new can be hired for it until a Gigvanta '
      'moderator has reviewed it.',
      false);
  end loop;
end;
$$;

-- As in 20261228000400_suspension_followups.sql (main; there it adds the
-- suspended sender's name to 20261227100100_suspension.sql's body); the
-- job's title is also left out while the job isn't approved, unless the
-- email goes to its employer.
-- A support reply to a suspended adult ("Reply from Gigvanta support by
-- email") carries the reply (`reply`: the whole of it, from
-- private.support_replies, as the notice keeps only 500 characters; on one
-- line); to anyone who may be under 18 (private.email_adult false) never.
create or replace function private.email_items_for(p_user uuid, p_ids uuid[])
returns jsonb
language sql stable
set search_path = ''
as $$
  with n as (
    select n.id, n.kind, n.title, n.link_id, n.actor_id, n.created_at,
           row_number() over (partition by n.kind = 'message' and n.link_id is not null,
                                           case when n.kind = 'message' then coalesce(n.link_id, n.id) else n.id end
                              order by n.created_at, n.id) as rn
      from public.notifications n
     where n.user_id = p_user
       and n.id = any (p_ids)
  ), adult as (
    select private.email_adult(p_user) as yes
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', n.kind,
           'title', case when n.kind <> 'message' then n.title end,
           'link_id', case when n.kind = 'moderation' and n.title = 'Comment removed by a moderator'
                            and not exists (select 1 from public.posts po
                                             where po.id = n.link_id and not po.deleted
                                               and (po.author_id = p_user
                                                    or (not po.hidden and not public.is_blocked(p_user, po.author_id))))
                           then null else n.link_id end,
           'job', case when (n.kind in ('application', 'application_status', 'job_hidden')
                             or (n.kind = 'moderation' and n.title = 'Job edited by a moderator'))
                        and not exists (select 1 from public.jobs j
                                         where j.id = n.link_id and j.employer_id <> p_user
                                           and (private.contact_refusal(j.employer_id, p_user, false) = 'restricted'
                                                or private.is_suspended(j.employer_id)
                                                or j.review_state <> 'approved'))
                       then private.email_clean((select j.title from public.jobs j where j.id = n.link_id), 80) end,
           'name', case when a.yes and n.kind in ('application', 'message')
                         and not private.is_suspended(private.email_sender(n.kind, n.actor_id, n.link_id, p_user))
                        then private.email_clean((select p.display_name from public.profiles p
                                                   where p.id = private.email_sender(n.kind, n.actor_id, n.link_id,
                                                                                     p_user)), 60) end)
           -- A support reply to a suspended adult, who can't sign in to read
           -- it (20261229000200_support.sql): the whole reply, to an adult
           -- only (no other item has the key). Staff wrote it, so links and
           -- the name Gigvanta stay (private.email_clean is for what members
           -- write); control characters become spaces.
           || case when a.yes and n.kind = 'support' and n.title = 'Reply from Gigvanta support by email'
                   then jsonb_build_object('reply', nullif(btrim(regexp_replace(regexp_replace(normalize(
                          (select x.body from private.support_replies x
                            where x.request_id = n.link_id and x.created_at <= n.created_at
                            order by x.created_at desc, x.id limit 1), NFKC), '[[:cntrl:]]', ' ', 'g'),
                          ' {2,}', ' ', 'g')), ''))
                   else '{}'::jsonb end
         order by n.created_at, n.id), '[]'::jsonb)
    from n cross join adult a
   where n.rn = 1;
$$;

-- As in 20261227000000_safety_highs.sql; the worker's notices also leave out
-- the title while the job isn't approved (the employer's own notice keeps it).
create or replace function private.private_details_age_rules()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_new_age int;
  v_old_age int;
  v_job_id  uuid;
  v_job     public.jobs%rowtype;
  v_row     record;
  v_plain   boolean;
begin
  -- Only a year that is new or later: an earlier or cleared one makes nobody
  -- fit less.
  if new.birth_year is null
     or (tg_op = 'UPDATE' and old.birth_year is not null and new.birth_year <= old.birth_year) then
    return null;
  end if;
  v_new_age := private.worker_max_age(new.user_id);
  if v_new_age >= 999 then
    return null;                               -- not a worker
  end if;
  v_old_age := case when tg_op = 'UPDATE' and old.birth_year is not null
                    then v_new_age + (new.birth_year - old.birth_year) else 999 end;

  for v_job_id in
    select distinct a.job_id from public.applications a
     where a.worker_id = new.user_id and a.status in ('pending', 'accepted', 'in_progress')
     order by a.job_id
  loop
    -- The job first, then its applications, the order a job's own update
    -- takes (lock_job_applications). Read after the lock: as it is now.
    select * into v_job from public.jobs j where j.id = v_job_id for share;
    continue when not found or private.age_fits_job(v_new_age, v_job);
    perform private.lock_job_applications(v_job.id);
    v_plain := private.contact_refusal(v_job.employer_id, new.user_id, false) = 'restricted'
               or v_job.review_state is distinct from 'approved';

    perform set_config('gigvanta.closing_for_age', 'on', true);
    for v_row in
      update public.applications a set status = 'rejected'
        from (select x.id, x.status from public.applications x
               where x.job_id = v_job.id and x.worker_id = new.user_id
                 and x.status in ('pending', 'accepted')) u
       where a.id = u.id and a.status = u.status
      returning u.status as was
    loop
      if v_row.was = 'accepted' then
        perform private.notify(new.user_id, 'application_status', 'Place cancelled',
                               case when v_plain
                                    then 'A job you applied to has age rules that you no longer meet after the change '
                                         'to your year of birth, so your place was cancelled.'
                                    else format('"%s" has age rules that you no longer meet after the change to your '
                                                'year of birth, so your place was cancelled.', v_job.title) end,
                               v_job.id);
      else
        perform private.notify(new.user_id, 'application_status', 'Application closed',
                               case when v_plain
                                    then 'A job you applied to has age rules that you no longer meet after the change '
                                         'to your year of birth, so your application was closed.'
                                    else format('"%s" has age rules that you no longer meet after the change to your '
                                                'year of birth, so your application was closed.', v_job.title) end,
                               v_job.id);
      end if;
    end loop;
    perform set_config('gigvanta.closing_for_age', '', true);

    -- Work in progress goes on; told once, when this change made it not fit.
    if private.age_fits_job(v_old_age, v_job)
       and exists (select 1 from public.applications a
                    where a.job_id = v_job.id and a.worker_id = new.user_id and a.status = 'in_progress') then
      perform private.notify(v_job.employer_id, 'job_age_rules', 'Age rules not met',
                             format('Someone working on "%s" no longer meets the job''s age rules. Give them no '
                                    'work outside what the rules allow, and press Confirm completion in My jobs '
                                    'when their work is done, or now to end it.', v_job.title),
                             v_job.id);
      perform private.notify(new.user_id, 'application_status', 'Age rules not met',
                             case when v_plain
                                  then 'A job you applied to has age rules that you no longer meet after the change to '
                                       'your year of birth. You can only do work the rules allow; the employer was '
                                       'asked to confirm completion once that is done, or now to end the work.'
                                  else format('"%s" has age rules that you no longer meet after the change to your year '
                                              'of birth. You can only do work the rules allow; the employer was asked to '
                                              'confirm completion once that is done, or now to end the work.', v_job.title) end,
                             v_job.id);
    end if;
  end loop;
  return null;
end;
$$;

-- As in 20261227000000_safety_highs.sql; a review of a worker on a job that
-- isn't approved leaves out the job's title (a review of its employer keeps it).
create or replace function private.reviews_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_reviewer text; v_title text; v_held boolean;
begin
  if private.contact_refusal(new.reviewer_id, new.target_id, false) = 'restricted' then
    perform private.notify(new.target_id, 'review', 'New review',
                           format('You were rated %s/5 for a job.', new.rating), new.job_id, new.reviewer_id);
    return null;
  end if;
  select display_name into v_reviewer from public.profiles where id = new.reviewer_id;
  select j.title, (j.review_state is distinct from 'approved' and j.employer_id <> new.target_id)
    into v_title, v_held
    from public.jobs j where j.id = new.job_id;
  perform private.notify(new.target_id, 'review', 'New review',
                         case when v_held then format('%s rated you %s/5 for a job.', v_reviewer, new.rating)
                              else format('%s rated you %s/5 for "%s"', v_reviewer, new.rating, v_title) end,
                         new.job_id, new.reviewer_id);
  return null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. A description's characters: letters, digits and single spaces
-- -----------------------------------------------------------------------------

-- The letters and digits of the text (NFC: a letter with its accents is one),
-- each run of white space as one space, none at the ends; invisible
-- characters, punctuation, symbols, emoji and combining marks left out.
-- Counted as the website (\s, \p{L}\p{N}) and the desktop app
-- (QChar::isSpace, isLetterOrNumber) count them, not by the database's
-- locale: every Unicode space (a no-break space after a one-letter word, as
-- Word and Docs put it, U+202F, U+3000, ...) is a space; numbers such as
-- ², ½ and ① are digits; circled letters (ⓐ, a symbol) are not letters.
create or replace function private.listing_text_chars(p_text text)
returns int
language sql immutable security definer
set search_path = ''
as $$
  select char_length(btrim(regexp_replace(
           regexp_replace(
             regexp_replace(
               regexp_replace(
                 regexp_replace(normalize(private.listing_visible(p_text), NFC),
                                '[\u00a0\u0085\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]', ' ', 'g'),
                 '[\u24b6-\u24e9\U0001f130-\U0001f149\U0001f150-\U0001f169\U0001f170-\U0001f189]', '', 'g'),
               '[\u00b2\u00b3\u00b9\u00bc-\u00be\u2070\u2074-\u2079\u2080-\u2089\u2150-\u215f\u2189'
               '\u2460-\u249b\u24ea-\u24ff\u2776-\u2793\u3220-\u3229\u3248-\u324f\u3251-\u325f'
               '\u3280-\u3289\u32b1-\u32bf]', '0', 'g'),
             '[^[:alnum:][:space:]]', '', 'g'),
           '[[:space:]]+', ' ', 'g')));
$$;

-- As in 20261229000400_listing_support_checks.sql; the description's 120
-- characters are private.listing_text_chars.
create or replace function private.listing_text_problem(p_title text, p_description text)
returns text
language plpgsql immutable security definer
set search_path = ''
as $$
declare
  v_title   text[] := private.listing_tokens(p_title);
  v_tokens  text[] := private.listing_tokens(p_description);
  v_words   text[];
  v_n       int;
  v_long    int;
  v_distinct int;
  v_joined  text;
  v_most    int;
  v_k       int;
  v_i       int;
  v_left    int := 0;
begin
  if private.listing_chars(p_title) < 8
     or (select count(*) from unnest(v_title) t where t ~ '[[:alpha:]].*[[:alpha:]]') < 2 then
    return 'job_title_short';
  end if;

  select coalesce(array_agg(t order by n), '{}') into v_words
    from unnest(v_tokens) with ordinality as u(t, n) where t ~ '[[:alpha:]]';
  v_n := cardinality(v_words);
  select count(*) into v_long from unnest(v_words) t where t ~ '[[:alpha:]].*[[:alpha:]]';
  if private.listing_text_chars(p_description) < 120 or v_long < 20 then
    return 'job_description_short';
  end if;

  -- The same few words over and over.
  select count(distinct t) into v_distinct from unnest(v_words) t;
  if v_distinct < 10 or v_distinct * 4 < v_n then
    return 'job_description_repetitive';
  end if;
  -- One letter or digit for more than 30 % of them, or a letter six times in a row.
  v_joined := array_to_string(v_tokens, '');
  select max(c) into v_most
    from (select count(*) as c from regexp_split_to_table(v_joined, '') ch group by ch) s;
  if v_most * 10 > char_length(v_joined) * 3 or private.fold(p_description) ~ '([[:alpha:]])\1{5}' then
    return 'job_description_repetitive';
  end if;
  -- The title over again: with each time it appears taken out, fewer than 12 words are left.
  v_k := cardinality(v_title);
  v_i := 1;
  while v_i <= cardinality(v_tokens) loop
    if v_tokens[v_i:v_i + v_k - 1] = v_title then
      v_i := v_i + v_k;
    else
      if v_tokens[v_i] ~ '[[:alpha:]]' then
        v_left := v_left + 1;
      end if;
      v_i := v_i + 1;
    end if;
  end loop;
  if v_left < 12 then
    return 'job_description_repetitive';
  end if;
  return null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. A fixed pay for a run of dates covers the whole run
-- -----------------------------------------------------------------------------

-- The working days of a run of dates: its days, only the chosen weekdays
-- when there are any; at least 1. (A run is at most 31 days; 366 at most
-- are counted.)
create or replace function private.listing_run_days(p_start date, p_end date, p_weekdays smallint[])
returns int
language sql immutable
set search_path = ''
as $$
  select case
    when p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) or p_end < p_start then 1
    else greatest(1, (select count(*)::int
                        from generate_series(0, least(p_end - p_start, 365)) i
                       where coalesce(cardinality(p_weekdays), 0) = 0
                          or extract(isodow from p_start + i)::int = any (p_weekdays)))
  end;
$$;

-- As in 20261229000500_review_hold_fixes.sql, and a run of dates: the
-- minimum wage for every shift of it (private.listing_run_days).
create or replace function private.listing_fixed_min(p_kind text, p_start date, p_end date, p_start_time time,
                                                     p_end_time time, p_today date, p_duration text,
                                                     p_weekdays smallint[])
returns numeric
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_min     numeric;
  v_minutes int;
begin
  if p_kind = 'flexible' then
    v_minutes := private.listing_flexible_minutes(p_duration);
  elsif p_kind not in ('once', 'dates', 'weekly') or p_start_time is null or p_end_time is null then
    return null;
  else
    v_minutes := private.shift_minutes(p_start_time, p_end_time);
    if p_kind = 'dates' and p_end >= p_start then
      v_minutes := v_minutes * private.listing_run_days(p_start, p_end, p_weekdays);
    end if;
  end if;
  select w.czk into v_min from private.min_hourly_wage_on(private.listing_wage_day(p_kind, p_start, p_end, p_today)) w;
  if v_min is null then
    return null;
  end if;
  return ceil(round(v_min * 100) * v_minutes / 6000.0);
end;
$$;

-- The older forms: a run of dates counts every day.
create or replace function private.listing_fixed_min(p_kind text, p_start date, p_end date, p_start_time time,
                                                     p_end_time time, p_today date, p_duration text)
returns numeric
language sql stable security definer
set search_path = ''
as $$
  select private.listing_fixed_min(p_kind, p_start, p_end, p_start_time, p_end_time, p_today, p_duration,
                                   null::smallint[]);
$$;

-- As in 20261229000500_review_hold_fixes.sql, with the weekdays.
create or replace function private.listing_pay_problem(p_type text, p_payment numeric, p_kind text, p_start date,
                                                       p_end date, p_today date, p_hourly_max numeric,
                                                       p_fixed_max numeric, p_start_time time, p_end_time time,
                                                       p_duration text, p_weekdays smallint[])
returns text
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_min numeric;
begin
  if p_type = 'hourly' then
    select w.czk into v_min
      from private.min_hourly_wage_on(private.listing_wage_day(p_kind, p_start, p_end, p_today)) w;
    if p_payment < v_min or p_payment > p_hourly_max then
      return 'job_pay_unrealistic';
    end if;
  elsif p_payment > p_fixed_max
        or p_payment < private.listing_fixed_min(p_kind, p_start, p_end, p_start_time, p_end_time, p_today,
                                                 p_duration, p_weekdays) then
    return 'job_pay_unrealistic';
  end if;
  return null;
end;
$$;

create or replace function private.listing_pay_problem(p_type text, p_payment numeric, p_kind text, p_start date,
                                                       p_end date, p_today date, p_hourly_max numeric,
                                                       p_fixed_max numeric, p_start_time time, p_end_time time,
                                                       p_duration text)
returns text
language sql stable security definer
set search_path = ''
as $$
  select private.listing_pay_problem(p_type, p_payment, p_kind, p_start, p_end, p_today, p_hourly_max, p_fixed_max,
                                     p_start_time, p_end_time, p_duration, null::smallint[]);
$$;

-- As in 20261229000500_review_hold_fixes.sql; the pay is checked with the
-- weekdays, and a run of dates says how many shifts its minimum covers.
create or replace function private.listing_problem(p_new public.jobs, p_old public.jobs)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  r        private.listing_rules;
  v_all    boolean := p_old.id is null or p_old.status = 'draft';
  v_text   boolean;
  v_when   boolean;
  v_pay    boolean;
  v_hint   text;
  v_today  date := private.prague_today();
  v_day    date;
  v_from   date;
  v_min    numeric;
  v_fixed  numeric;
  v_msg    text;
  v_shifts int;
begin
  select * into r from private.listing_rules where id;
  if not found or not r.checks_on or p_new.status not in ('open', 'closed') then
    return null;
  end if;
  v_text := v_all or (p_new.title, p_new.description) is distinct from (p_old.title, p_old.description);
  -- "Schedule details" is the schedule of a flexible job.
  v_when := v_all
            or (p_new.schedule_kind, p_new.start_date, p_new.end_date, p_new.weekdays, p_new.start_time,
                p_new.end_time)
               is distinct from
               (p_old.schedule_kind, p_old.start_date, p_old.end_date, p_old.weekdays, p_old.start_time,
                p_old.end_time)
            or (p_new.schedule_kind = 'flexible' and p_new.duration is distinct from p_old.duration);
  v_pay := v_all or v_when
           or (p_new.payment_type, p_new.payment) is distinct from (p_old.payment_type, p_old.payment);

  if v_text then
    v_hint := private.listing_text_problem(p_new.title, p_new.description);
    if v_hint = 'job_title_short' then
      return jsonb_build_object('hint', v_hint, 'message',
        'The title is too short: use at least 8 characters and 2 words that say what the work is.');
    elsif v_hint = 'job_description_short' then
      return jsonb_build_object('hint', v_hint, 'message',
        'The description is too short: write at least 120 letters and digits (spaces count, punctuation '
        'doesn''t) and 20 words about the tasks, the place, who the job suits and what to bring.');
    elsif v_hint = 'job_description_repetitive' then
      return jsonb_build_object('hint', v_hint, 'message',
        'The description repeats itself or the title: describe the tasks, the place, who the job '
        'suits and what to bring.');
    end if;
  end if;

  if v_when then
    v_hint := private.listing_schedule_problem(p_new.schedule_kind, p_new.start_date, p_new.end_date,
                                               p_new.weekdays, p_new.start_time, p_new.end_time, p_new.duration,
                                               p_new.min_age, r.adult_week_hours);
    if v_hint = 'job_schedule_incomplete' then
      return jsonb_build_object('hint', v_hint, 'message',
        'Say when the work is: the date or the days with start and end times, or for a flexible job '
        'how much time it takes. Older versions of the app can''t do this: update the app, or post '
        'the job on gigvanta.eu.');
    elsif v_hint = 'job_schedule_unrealistic' then
      return jsonb_build_object('hint', v_hint, 'message',
        format('A job can ask for at most %s hours of work in any 7 days.', r.adult_week_hours));
    end if;
  end if;

  if v_pay and private.listing_pay_problem(p_new.payment_type, p_new.payment, p_new.schedule_kind,
                                           p_new.start_date, p_new.end_date, v_today, r.hourly_max, r.fixed_max,
                                           p_new.start_time, p_new.end_time, p_new.duration,
                                           p_new.weekdays) is not null then
    v_day := private.listing_wage_day(p_new.schedule_kind, p_new.start_date, p_new.end_date, v_today);
    select w.valid_from, w.czk into v_from, v_min from private.min_hourly_wage_on(v_day) w;
    if p_new.payment_type = 'hourly' then
      if v_min is not null and p_new.payment < v_min then
        v_msg := format('Hourly pay must be at least %s Kč, the Czech minimum wage from %s.',
                        to_char(v_min, 'FM999990.00'), private.listing_day_text(v_from));
      elsif p_new.payment > r.hourly_max then
        v_msg := format('Hourly pay can be at most %s Kč.', to_char(r.hourly_max, 'FM999999990'));
      end if;
    elsif p_new.payment > r.fixed_max then
      v_msg := format('A fixed pay can be at most %s Kč.', to_char(r.fixed_max, 'FM999999990'));
    else
      v_fixed := private.listing_fixed_min(p_new.schedule_kind, p_new.start_date, p_new.end_date,
                                           p_new.start_time, p_new.end_time, v_today, p_new.duration,
                                           p_new.weekdays);
      if p_new.schedule_kind = 'flexible' then
        v_msg := format('A fixed pay must be at least %s Kč: the Czech minimum wage of %s Kč an hour for %s '
                        'of work.', to_char(v_fixed, 'FM999999990'), to_char(v_min, 'FM999990.00'),
                        case when private.listing_flexible_minutes(p_new.duration) = 60 then '1 hour'
                             else rtrim(rtrim(to_char(private.listing_flexible_minutes(p_new.duration) / 60.0,
                                                      'FM990.00'), '0'), '.') || ' hours' end);
      elsif p_new.schedule_kind = 'dates' and p_new.end_date >= p_new.start_date
            and private.listing_run_days(p_new.start_date, p_new.end_date, p_new.weekdays) > 1 then
        v_shifts := private.listing_run_days(p_new.start_date, p_new.end_date, p_new.weekdays);
        v_msg := format('A fixed pay must be at least %s Kč: the Czech minimum wage of %s Kč an hour for all %s '
                        'shifts of %s hours.', to_char(v_fixed, 'FM999999990'), to_char(v_min, 'FM999990.00'),
                        v_shifts,
                        rtrim(rtrim(to_char(private.shift_minutes(p_new.start_time, p_new.end_time) / 60.0,
                                            'FM990.00'), '0'), '.'));
      else
        v_msg := format('A fixed pay must be at least %s Kč: the Czech minimum wage of %s Kč an hour for one '
                        'shift of %s hours.', to_char(v_fixed, 'FM999999990'), to_char(v_min, 'FM999990.00'),
                        rtrim(rtrim(to_char(private.shift_minutes(p_new.start_time, p_new.end_time) / 60.0,
                                            'FM990.00'), '0'), '.'));
      end if;
    end if;
    if v_msg is not null then
      return jsonb_build_object('hint', 'job_pay_unrealistic', 'message', v_msg);
    end if;
  end if;
  return null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. The support list: brand-new accounts after the others
-- -----------------------------------------------------------------------------

alter table private.support_settings add column if not exists new_safety_per_hour int not null default 20;
alter table private.support_settings drop constraint if exists support_settings_new_safety_per_hour_check;
alter table private.support_settings add constraint support_settings_new_safety_per_hour_check
  check (new_safety_per_hour >= 0);

-- Whether a signed-in request came from an account less than a day old when
-- it was sent (the same "new" as private.rate_limit's).
create or replace function private.support_from_new_account(p_user uuid, p_at timestamptz)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p_user is not null
     and coalesce((select p.created_at > p_at - interval '1 day' from public.profiles p where p.id = p_user), false);
$$;

drop index if exists private.support_requests_safety_new_idx;
create index if not exists support_requests_safety_ip_idx on private.support_requests (ip_hash, created_at)
  where topic = 'safety' and user_id is not null;

-- As in 20261229000500_review_hold_fixes.sql; within each topic, requests
-- from brand-new accounts come after the others, newest first (those from
-- an account that may be under 18 before the other new ones). The message
-- and a signed-out sender's email go to private.support_visible too (a
-- request that names the moderator, or comes from someone they deal with;
-- a signed-out one goes to admins only). A signed-out sender's address only
-- to an admin, and possible_minor: the sender's account, or the account with
-- a signed-out sender's address, may be under 18 (no names or message text
-- in the reply). 200 rows from p_offset on (0 first), each with
-- queue_total, how many requests in this state the caller may open, so
-- staff can tell when more wait and page to them. The 1-argument version
-- is replaced.
-- As in 20261229000500_review_hold_fixes.sql; `suspended`: the sender's
-- account is suspended (private.is_suspended), so it can't sign in to read
-- a reply (mod_support_reply emails it: whole to an adult, no text to
-- someone who may be under 18), and for an admin `email` is then the
-- account's address, to write to from the shared support mailbox.
drop function if exists public.mod_support_queue(text);
create or replace function public.mod_support_queue(p_state text default 'new', p_offset int default 0)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_state  text := case when p_state = 'done' then 'done' else 'new' end;
  v_offset int := least(greatest(coalesce(p_offset, 0), 0), 1000000);
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', r.id, 'created_at', r.created_at, 'topic', r.topic, 'message', r.message, 'lang', r.lang,
             'state', r.state, 'done_at', r.done_at, 'bot_state', r.bot_state,
             'user_id', r.user_id, 'display_name', p.display_name, 'role', p.role,
             'account_created_at', p.created_at,
             -- A signed-out or suspended sender's address, for an admin to
             -- answer by email.
             'email', case when not private.is_admin(v_me) then null
                           when r.user_id is null then r.email
                           when private.is_suspended(r.user_id)
                           then (select u.email from auth.users u where u.id = r.user_id) end,
             'suspended', coalesce(r.user_id is not null and private.is_suspended(r.user_id), false),
             'possible_minor', coalesce(private.possibly_minor(
                                 coalesce(r.user_id,
                                          (select u.id from auth.users u
                                            where r.email is not null and lower(u.email) = lower(btrim(r.email))
                                            order by u.created_at limit 1))), false),
             'signed_in', r.bot_state = 'signed_in',
             'queue_total', r.queue_total,
             'replies', coalesce((select jsonb_agg(jsonb_build_object('body', x.body, 'created_at', x.created_at,
                                                                      'staff_name', sp.display_name)
                                                   order by x.created_at, x.id)
                                    from private.support_replies x
                                    left join public.profiles sp on sp.id = x.staff_id
                                   where x.request_id = r.id), '[]'::jsonb))
             order by r.rank, r.tier, r.sort_key, r.id)
      from (select s.*, count(*) over () as queue_total
              from (select q.*,
                           case when v_state = 'new'
                                then case q.topic when 'safety' then 0 when 'privacy' then 1 else 2 end
                                else 0 end as rank,
                           t.tier,
                           case when v_state = 'done'
                                then -extract(epoch from coalesce(q.done_at, q.created_at))
                                when t.tier > 0 then -extract(epoch from q.created_at)
                                else extract(epoch from q.created_at) end as sort_key
                      from private.support_requests q
                      cross join lateral (
                        select case when v_state = 'new' and private.support_from_new_account(q.user_id, q.created_at)
                                    then case when private.possibly_minor(q.user_id) then 1 else 2 end
                                    else 0 end as tier) t
                     where q.state = v_state
                       and private.support_visible(v_me, q.topic, q.user_id, q.bot_state, q.message, q.email)) s
             order by s.rank, s.tier, s.sort_key, s.id
             offset v_offset
             limit 200) r
      left join public.profiles p on p.id = r.user_id), '[]'::jsonb);
end;
$$;

-- As in 20261229000400_listing_support_checks.sql; brand-new accounts send
-- at most new_safety_per_hour safety requests an hour from one network
-- address, and those that may be under 18 by the year of birth they typed
-- at most 3 times that, counted apart (a claimed age or a report filed by
-- the account itself skips nothing). Only a tie a throwaway can't make on
-- its own lets one through: an application to a job a moderator approved
-- (as the worker or the employer), or a chat in which someone whose account
-- is over a day old has written.
create or replace function public.submit_support_request(p_topic text, p_message text, p_email text default null,
                                                         p_captcha text default null, p_lang text default null,
                                                         p_website text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_msg    text := btrim(coalesce(p_message, ''));
  v_email  text := lower(btrim(coalesce(p_email, '')));
  v_lang   text := case when p_lang in ('cs', 'en') then p_lang end;
  v_token  text := nullif(btrim(coalesce(p_captcha, '')), '');
  v_set    private.support_settings;
  v_ip     text;
  v_ip_h   text;
  v_mail_h text;
  v_bot    text;
  v_id     uuid;
  v_shown  int;
  v_wait   int;
  v_minor  boolean;
  v_cap    int;
begin
  if p_topic is null or p_topic not in ('account', 'privacy', 'safety', 'verification', 'other') then
    raise exception 'choose what your question is about' using errcode = '22023', hint = 'support_topic';
  end if;
  if char_length(v_msg) < 20 then
    raise exception 'write at least 20 characters, so we know how to help' using errcode = '22023',
      hint = 'support_message_short';
  end if;
  if char_length(v_msg) > 4000 then
    raise exception 'the message is at most 4000 characters' using errcode = '22023', hint = 'support_message_long';
  end if;

  select * into v_set from private.support_settings s where s.id;

  if v_me is not null then
    perform private.rate_limit('support');
    -- A brand-new account's safety request: at most new_safety_per_hour an
    -- hour from one network address (hashed, as for signed-out senders), never
    -- a count shared by everyone. Accounts that may be under 18 have their
    -- own count, 3 times as high, so a flood of throwaways can't use up a
    -- teen's, and typing a young year of birth can't lift the cap. Only a tie
    -- a throwaway can't make alone lets one through: an application to an
    -- approved job (either side), or a chat in which an account over a day
    -- old has written. The queue puts new accounts' requests after the
    -- others (those that may be under 18 first) and counts them all.
    if p_topic = 'safety' and private.support_from_new_account(v_me, now()) then
      v_ip := private.support_client_ip();
      v_ip_h := case when v_ip is not null
                     then encode(extensions.hmac(convert_to(v_ip, 'UTF8'), v_set.ip_key, 'sha256'), 'hex') end;
      v_minor := coalesce(private.possibly_minor(v_me), false);
      v_cap := v_set.new_safety_per_hour * (case when v_minor then 3 else 1 end);
      if v_ip_h is not null
         and not exists (select 1 from public.applications a
                          join public.jobs j on j.id = a.job_id
                         where (a.worker_id = v_me or j.employer_id = v_me)
                           and j.review_state = 'approved'
                           and a.worker_id <> j.employer_id)
         and not exists (select 1 from public.conversations c
                          join public.messages m on m.conversation_id = c.id
                          join public.profiles o on o.id = m.sender_id
                         where v_me in (c.user_a, c.user_b) and m.sender_id <> v_me
                           and o.created_at <= now() - interval '1 day') then
        -- One request per address at a time, so the count holds.
        perform pg_advisory_xact_lock(hashtextextended('gigvanta:support:new-safety:' || v_ip_h, 0));
        if (select count(*) from private.support_requests q
             where q.topic = 'safety' and q.user_id is not null and q.ip_hash = v_ip_h
               and q.created_at > clock_timestamp() - interval '1 hour'
               and private.support_from_new_account(q.user_id, q.created_at)
               and coalesce(private.possibly_minor(q.user_id), false) = v_minor)
           >= v_cap then
          raise exception using errcode = 'PT429', hint = 'support_busy', detail = 'support',
            message = 'Many requests are arriving right now. Try again in an hour, or write to us by email.';
        end if;
      end if;
    end if;
    insert into private.support_requests (user_id, topic, message, lang, bot_state, ip_hash)
    values (v_me, p_topic, v_msg, v_lang, 'signed_in', v_ip_h)
    returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);
  end if;

  -- Signed out.
  if v_email = '' or char_length(v_email) > 254 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'give an email address we can answer to' using errcode = '22023', hint = 'support_email';
  end if;
  if nullif(btrim(coalesce(p_website, '')), '') is not null then
    return jsonb_build_object('ok', true);
  end if;

  v_ip := private.support_client_ip();
  v_ip_h := case when v_ip is not null
                 then encode(extensions.hmac(convert_to(v_ip, 'UTF8'), v_set.ip_key, 'sha256'), 'hex') end;
  v_mail_h := encode(extensions.hmac(convert_to(v_email, 'UTF8'), v_set.ip_key, 'sha256'), 'hex');

  if private.support_turnstile_secret() is not null then
    if v_token is null or char_length(v_token) > 2048 then
      raise exception 'finish the check that you''re not a bot' using errcode = '22023', hint = 'support_bot_check';
    end if;
    v_bot := 'pending';
  else
    v_bot := 'unchecked';
    v_token := null;
  end if;

  -- One signed-out request at a time, so the counts hold.
  perform pg_advisory_xact_lock(hashtextextended('gigvanta:support:anon', 0));
  -- One sender: its network address and its email address, whatever became of the requests.
  if (v_ip_h is not null
      and (select count(*) from private.support_anon_events e
            where e.ip_hash = v_ip_h and e.at > clock_timestamp() - interval '1 hour') >= v_set.anon_per_ip_hour)
     or (select count(*) from private.support_anon_events e
          where e.email_hash = v_mail_h and e.at > clock_timestamp() - interval '1 day') >= v_set.per_email_day then
    raise exception using errcode = 'PT429', hint = 'rate_limit', detail = 'support',
      message = 'You''re sending a lot in a short time. Wait a little and it will go through.';
  end if;
  -- Everyone signed out together: the requests staff can see, and those waiting for the check.
  select count(*) filter (where r.id is null and e.request_id is null or r.bot_state in ('passed', 'unchecked')),
         count(*) filter (where r.bot_state = 'pending')
    into v_shown, v_wait
    from private.support_anon_events e
    left join private.support_requests r on r.id = e.request_id
   where e.at > clock_timestamp() - interval '1 hour';
  if (v_bot = 'unchecked' and v_shown >= v_set.anon_per_hour)
     or (v_bot = 'pending' and v_wait >= v_set.anon_pending_per_hour) then
    raise exception using errcode = 'PT429', hint = 'support_busy', detail = 'support',
      message = 'Many requests are arriving right now. Try again in an hour, or write to us by email.';
  end if;

  insert into private.support_requests (email, topic, message, lang, bot_state, bot_token, ip_hash)
  values (v_email, p_topic, v_msg, v_lang, v_bot, v_token, v_ip_h)
  returning id into v_id;
  insert into private.support_anon_events (ip_hash, email_hash, request_id) values (v_ip_h, v_mail_h, v_id);
  delete from private.support_anon_events e where e.at < clock_timestamp() - interval '2 days';
  return jsonb_build_object('ok', true);
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Trust: listings that were public; the employer's other waiting listings
-- -----------------------------------------------------------------------------

-- What a moderator approved last, per job: the listing as it was then
-- (to_jsonb of the row). A small fix of an approved listing is measured
-- against it, so small fixes can't add up to another listing. Goes with the
-- job.
create table if not exists private.job_approved (
  job_id  uuid primary key references public.jobs (id) on delete cascade,
  at      timestamptz not null default now(),
  listing jsonb not null
);
alter table private.job_approved enable row level security;
revoke all on table private.job_approved from public, anon, authenticated;
-- false: no moderator approved this copy; it is the listing as it was last
-- public before a change sent it back to review (a trusted employer's job,
-- private.listing_keep_shown), kept for its applicants
-- (public.my_application_jobs) and never a measure of a small fix.
alter table private.job_approved add column if not exists by_moderator boolean not null default true;

-- The words of a text, folded (no case, no diacritics) and without the
-- punctuation around them.
create or replace function private.listing_words(p_text text)
returns text[]
language sql immutable security definer
set search_path = ''
as $$
  select coalesce(array_agg(x.w), '{}')
    from (select regexp_replace(m[1], '^[[:punct:]]+|[[:punct:]]+$', '', 'g') as w
            from regexp_matches(private.fold(private.listing_visible(coalesce(p_text, ''))),
                                '([^[:space:]]+)', 'g') m) x
   where x.w <> '';
$$;

-- How many words of p_old stay in p_new in the same order (the longest
-- common subsequence of the two lists), counted only along alignments that
-- skip at most p_band words of either list: a lower figure (never a higher
-- one) when more differ, which is all a check for "at most p_band words
-- added or removed" needs, in time linear in the text's length.
create or replace function private.listing_words_kept(p_old text[], p_new text[], p_band int)
returns int
language plpgsql immutable
set search_path = ''
as $$
declare
  m    int := coalesce(cardinality(p_old), 0);
  n    int := coalesce(cardinality(p_new), 0);
  prev int[];
  cur  int[];
  i    int;
  j    int;
begin
  if m = 0 or n = 0 then
    return 0;
  end if;
  prev := array_fill(0, array[n + 1], array[0]);
  for i in 1 .. m loop
    cur := array_fill(0, array[n + 1], array[0]);
    for j in greatest(1, i - p_band) .. least(n, i + p_band) loop
      if p_old[i] = p_new[j] then
        cur[j] := prev[j - 1] + 1;
      else
        cur[j] := greatest(prev[j], cur[j - 1]);
      end if;
    end loop;
    prev := cur;
  end loop;
  return prev[n];
end;
$$;

-- Whether an approved job changed in more than a small fix since a moderator
-- approved it: anything but the title, the description and a raised pay
-- (the schedule and its details, the age, the place, ...), a lower pay, or
-- in the title and description together more than 3 words added or 3
-- removed, or any added word that isn't plain letters (a number, an
-- address, a link) or names a way to get in touch, in any of its forms
-- (telegram, whatsappu, mailem, kontaktujte, ...). A job open to people
-- under 18 gets no small fix: any word added or removed counts. Fixing
-- diacritics or case changes no word. Without a moderator's approval on
-- record (private.job_approved.by_moderator): true.
-- As in 20261229000600_review_followups.sql; the words are compared in
-- order, the title apart from the description: a word moved (within the
-- description, or between it and the title) counts as removed and added
-- (private.listing_words_kept), so reordering the words, a "not" included,
-- is no small fix.
-- As in 20261229000600_review_followups.sql; Skills is words like the title
-- and the description (on its own, in order), not an exact match, so a typo
-- fixed there is a small fix too; and a way to get in touch is matched on
-- whole known forms (the name with its Czech case endings: "telefonem",
-- "whatsappu", "mailem", "napiste", "kontaktujte"), not on any word that
-- starts like one, so ordinary words such as "telocvicna", "pisek",
-- "textilni", "webinar", "cislo" or "instalater" are words like any other (a
-- number, an address or a link is never plain letters, and counts anyway).
create or replace function private.listing_material_change(j public.jobs)
returns boolean
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_a       public.jobs;
  v_added   text[];
  v_plus    int;
  v_removed int;
  v_ot      text[];
  v_nt      text[];
  v_od      text[];
  v_nd      text[];
  v_os      text[];
  v_ns      text[];
  v_kept    int;
begin
  select (jsonb_populate_record(null::public.jobs, a.listing)).* into v_a
    from private.job_approved a where a.job_id = j.id and a.by_moderator;
  if v_a.id is null then
    return true;
  end if;
  if (j.category, j.location, j.payment_type, j.duration, j.duration_kind, j.remote, j.min_age,
      j.experience_level, j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time)
     is distinct from
     (v_a.category, v_a.location, v_a.payment_type, v_a.duration, v_a.duration_kind, v_a.remote,
      v_a.min_age, v_a.experience_level, v_a.schedule_kind, v_a.start_date, v_a.end_date, v_a.weekdays,
      v_a.start_time, v_a.end_time) then
    return true;
  end if;
  if v_a.payment is not null and (j.payment is null or j.payment < v_a.payment) then
    return true;
  end if;
  with n as (select w, count(*) as c
               from unnest(private.listing_words(j.title || ' ' || j.description || ' ' || coalesce(j.skills, ''))) w
              group by w),
       o as (select w, count(*) as c
               from unnest(private.listing_words(v_a.title || ' ' || v_a.description || ' '
                                                 || coalesce(v_a.skills, ''))) w
              group by w),
       d as (select w, coalesce(n.c, 0) - coalesce(o.c, 0) as diff from n full join o using (w))
  select coalesce(array_agg(d.w) filter (where d.diff > 0), '{}'),
         coalesce(sum(d.diff) filter (where d.diff > 0), 0),
         coalesce(-sum(d.diff) filter (where d.diff < 0), 0)
    into v_added, v_plus, v_removed
    from d;
  if v_plus > 3 or v_removed > 3 then
    return true;
  end if;
  -- In order, the title, the description and Skills each on its own: what
  -- isn't kept in place was removed, and what is new there was added.
  v_ot := private.listing_words(v_a.title);
  v_nt := private.listing_words(j.title);
  v_od := private.listing_words(v_a.description);
  v_nd := private.listing_words(j.description);
  v_os := private.listing_words(v_a.skills);
  v_ns := private.listing_words(j.skills);
  v_kept := private.listing_words_kept(v_ot, v_nt, 3) + private.listing_words_kept(v_od, v_nd, 3)
            + private.listing_words_kept(v_os, v_ns, 3);
  v_plus := greatest(v_plus, cardinality(v_nt) + cardinality(v_nd) + cardinality(v_ns) - v_kept);
  v_removed := greatest(v_removed, cardinality(v_ot) + cardinality(v_od) + cardinality(v_os) - v_kept);
  if v_plus > 3 or v_removed > 3 then
    return true;
  end if;
  -- A job open to people under 18 gets no small fix: any word added or
  -- removed (a bare handle such as "petrnovak" is a plain word) goes back to
  -- a moderator.
  if coalesce(j.min_age, 15) < 18 and (v_plus > 0 or v_removed > 0) then
    return true;
  end if;
  -- Anything but plain letters (a number, an address, a link), or a way to
  -- get in touch in one of its known forms (the whole word: "snapchatu",
  -- "mailem", "telefonem", "napiste", "kontaktujte", "tel").
  return exists (select 1 from unnest(v_added) w
                  where w !~ '^[[:alpha:]]{1,30}$'
                     or w ~ ('^(?:'
                             'telegram[[:alpha:]]*|tg|whats[[:alpha:]]*|wa|signal(?:u|em)?|viber[[:alpha:]]*'
                             '|messeng[[:alpha:]]*|insta|instagram[[:alpha:]]*|ig|snap(?:chat[[:alpha:]]*)?'
                             '|discord[[:alpha:]]*|tiktok[[:alpha:]]*|faceb[[:alpha:]]*|fb|kik|skyp[[:alpha:]]*'
                             '|threema[[:alpha:]]*|wickr[[:alpha:]]*'
                             '|e?-?mail[[:alpha:]]*|gmail[[:alpha:]]*|outlook[[:alpha:]]*|icloud[[:alpha:]]*'
                             '|tel|telefon[[:alpha:]]*|mobil(?:u|em|y|e|ech|um)?|mobile|phone[[:alpha:]]*'
                             '|(?:na)?pis(?:te)?|napsat|sms[[:alpha:]]*|dm'
                             '|vol(?:ej|ejte|at)|zavol[[:alpha:]]*'
                             '|kontakt[[:alpha:]]*|contact[[:alpha:]]*|ozv(?:i|ete|at|u|ou|eme)'
                             '|web(?:u|em|y|ech|ovky|ovka|ovce|ovku|ove|ova|ovy|ovych|ovou|ovem|site|sites)?'
                             '|www[[:alpha:]]*|http[[:alpha:]]*|odkaz(?:u|em|y|ech)?|link(?:u|em|y|s|ech)?'
                             '|call|text(?:uj|ujte|me)?|write'
                             ')$'));
end;
$$;

-- A job's schedule as one line, as the website and the desktop app generate
-- it for "Schedule details" (website/js/core/scheduleText.js,
-- src/utils/Schedule.cpp): 'cs' or 'en'; '' without a schedule.
create or replace function private.listing_schedule_text(j public.jobs, p_lang text)
returns text
language plpgsql immutable security definer
set search_path = ''
as $$
declare
  v_cs     boolean := p_lang = 'cs';
  v_days   text[] := case when v_cs then array['po', 'út', 'st', 'čt', 'pá', 'so', 'ne']
                          else array['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'] end;
  v_every  text[] := case when v_cs then array['Každé pondělí', 'Každé úterý', 'Každou středu', 'Každý čtvrtek',
                                               'Každý pátek', 'Každou sobotu', 'Každou neděli']
                          else array['Every Monday', 'Every Tuesday', 'Every Wednesday', 'Every Thursday',
                                     'Every Friday', 'Every Saturday', 'Every Sunday'] end;
  v_list   text[] := '{}';
  v_tail   text := '';
  v_times  text := '';
  v_wd     int[];
  v_run    text[] := '{}';
  v_i      int;
  v_k      int;
  v_line   text;
begin
  if j.schedule_kind = 'flexible' then
    return case when v_cs then 'Čas podle dohody' else 'Flexible hours' end;
  end if;
  if j.start_time is not null and j.end_time is not null then
    v_times := to_char(j.start_time, 'FMHH24:MI') || '–' || to_char(j.end_time, 'FMHH24:MI')
               || case when j.end_time <= j.start_time
                       then case when v_cs then ' (do dalšího dne)' else ' (next day)' end else '' end;
  end if;
  -- The weekdays, Monday first; three or more in a row as a range.
  select coalesce(array_agg(distinct d order by d), '{}') into v_wd
    from unnest(j.weekdays) d where d between 1 and 7;
  v_i := 1;
  while v_i <= coalesce(cardinality(v_wd), 0) loop
    v_k := v_i;
    while v_k < cardinality(v_wd) and v_wd[v_k + 1] = v_wd[v_k] + 1 loop
      v_k := v_k + 1;
    end loop;
    if v_k - v_i >= 2 then
      v_run := v_run || (v_days[v_wd[v_i]] || '–' || v_days[v_wd[v_k]]);
    else
      for d in v_i .. v_k loop
        v_run := v_run || v_days[v_wd[d]];
      end loop;
    end if;
    v_i := v_k + 1;
  end loop;

  if j.schedule_kind = 'once' then
    if j.start_date is null then
      return '';
    end if;
    v_list := v_list || (v_days[extract(isodow from j.start_date)::int] || ' ' || private.listing_date_text(j.start_date, p_lang));
  elsif j.schedule_kind = 'dates' then
    if j.start_date is null and j.end_date is null then
      return '';
    end if;
    v_list := v_list || private.listing_range_text(j.start_date, j.end_date, p_lang);
    if coalesce(cardinality(j.weekdays), 0) > 0 then
      v_list := v_list || array_to_string(v_run, ', ');
    end if;
  elsif j.schedule_kind = 'weekly' then
    if (select count(distinct d) from unnest(j.weekdays) d) = 1 then
      v_list := v_list || v_every[(select min(d) from unnest(j.weekdays) d)];
    elsif cardinality(v_run) > 0 then
      v_list := v_list || (case when v_cs then 'Každý týden' else 'Every week' end || ': ' || array_to_string(v_run, ', '));
    else
      v_list := v_list || case when v_cs then 'Každý týden' else 'Every week' end;
    end if;
    if j.start_date is not null and j.end_date is not null then
      v_tail := private.listing_range_text(j.start_date, j.end_date, p_lang);
    elsif j.start_date is not null then
      v_tail := case when v_cs then 'od ' else 'from ' end || private.listing_date_text(j.start_date, p_lang);
    elsif j.end_date is not null then
      v_tail := case when v_cs then 'do ' else 'until ' end || private.listing_date_text(j.end_date, p_lang);
    end if;
  else
    return '';
  end if;
  if v_times <> '' then
    v_list := v_list || v_times;
  end if;
  select string_agg(x, ', ' order by o) into v_line
    from unnest(v_list) with ordinality u(x, o) where coalesce(x, '') <> '';
  return coalesce(v_line, '') || case when v_tail <> '' then ' · ' || v_tail else '' end;
end;
$$;

-- "12. 5." in Czech, "12 May" in English.
create or replace function private.listing_date_text(p_day date, p_lang text)
returns text
language sql immutable security definer
set search_path = ''
as $$
  select case when p_day is null then ''
              when p_lang = 'cs' then extract(day from p_day)::int || '. ' || extract(month from p_day)::int || '.'
              else extract(day from p_day)::int || ' '
                   || (array['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov',
                             'Dec'])[extract(month from p_day)::int] end;
$$;

-- "1.–5. 7." / "1–5 Jul" within a month, else "30. 6. – 2. 7."; one date
-- when the other is missing.
create or replace function private.listing_range_text(p_start date, p_end date, p_lang text)
returns text
language sql immutable security definer
set search_path = ''
as $$
  select case when p_start is null or p_end is null
              then coalesce(nullif(private.listing_date_text(p_start, p_lang), ''),
                            private.listing_date_text(p_end, p_lang))
              when date_trunc('month', p_start) = date_trunc('month', p_end)
              then case when p_lang = 'cs'
                        then extract(day from p_start)::int || '.–' || extract(day from p_end)::int || '. '
                             || extract(month from p_end)::int || '.'
                        else extract(day from p_start)::int || '–' || extract(day from p_end)::int || ' '
                             || (array['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov',
                                       'Dec'])[extract(month from p_end)::int] end
              else private.listing_date_text(p_start, p_lang) || ' – ' || private.listing_date_text(p_end, p_lang) end;
$$;

-- Whether a job for people under 18 has schedule details in the employer's
-- own words: any details of a flexible job or of a job without a schedule,
-- or details other than the generated text (in either language).
create or replace function private.listing_youth_free_text(j public.jobs)
returns boolean
language sql immutable security definer
set search_path = ''
as $$
  select coalesce(coalesce(j.min_age, 15) < 18
                  and coalesce(private.listing_chars(j.duration), 0) > 0
                  and (j.schedule_kind is null or j.schedule_kind = 'flexible'
                       or btrim(j.duration) not in (private.listing_schedule_text(j, 'cs'),
                                                    private.listing_schedule_text(j, 'en'))), false);
$$;

-- Whether a job waits for a moderator whoever posts it: every job open to
-- people under 18 (min_age below 18), while the review is on
-- (trusted_after > 0), an admin's own too (another moderator or admin
-- checks it: nobody reviews their own listing). The text checks
-- (youth_hours) are only an early refusal; the moderator, who sees the
-- youth rules as a checklist (mod_listing_queue's `youth`), is the
-- guarantee.
-- As in 20261229000600_review_followups.sql; independent of trusted_after
-- (0 turns off only the review of new employers' listings): its own switch,
-- private.listing_rules.youth_review, is on unless a test stack turns it off.
create or replace function private.listing_youth_review(j public.jobs)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce((select r.youth_review from private.listing_rules r where r.id), true)
     and coalesce(j.min_age, 15) < 18;
$$;


-- Whether an approved job counts toward trust: it is on Gigvanta now (open,
-- not hidden). A draft from before the review has review_state 'approved' by
-- the column's default and was never public; a closed listing no longer
-- counts, so an employer whose approved listings are all closed (or
-- drafts again) waits for a moderator again, as the employers page says.
create or replace function private.listing_counts_for_trust(j public.jobs)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select j.review_state = 'approved' and not j.hidden and j.status = 'open';
$$;

-- As in 20261229000100_listing_review.sql; only listings that were public
-- count, and an employer whose account is restricted (after reports) or
-- suspended isn't trusted however many there are: their new and changed
-- listings wait for a moderator again.
create or replace function private.employer_trusted(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce((select r.trusted_after from private.listing_rules r where r.id), 1) = 0
      or private.is_admin(p)
      or ((select count(*) from public.jobs j
            where j.employer_id = p and private.listing_counts_for_trust(j))
          >= coalesce((select r.trusted_after from private.listing_rules r where r.id), 1)
          and not private.is_restricted(p) and not private.is_suspended(p));
$$;

-- As in 20261229000400_listing_support_checks.sql; only listings that were
-- public count, and a restricted or suspended employer's change waits again
-- (as private.employer_trusted).
-- As in 20261229000600_review_followups.sql; whether or not a moderator
-- approved this listing: one that went live without a moderator (posted
-- while the employer was trusted) and is now their only approved one goes
-- back too, as the employers page says (and with no moderator's copy to
-- measure a small fix against, any change is a bigger one:
-- private.listing_material_change).
create or replace function private.listing_reheld(p_job uuid, p_employer uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce((select r.trusted_after from private.listing_rules r where r.id), 1) > 0
     and not private.is_admin(p_employer)
     and ((select count(*) from public.jobs j
            where j.employer_id = p_employer and j.id <> p_job and private.listing_counts_for_trust(j))
          < coalesce((select r.trusted_after from private.listing_rules r where r.id), 1)
          or private.is_restricted(p_employer) or private.is_suspended(p_employer));
$$;

-- For Edit job: whether a bigger change to this approved job of the caller
-- would send it back to a moderator (private.listing_reheld), or, for a job
-- open to people under 18, any change to its words, schedule or age
-- (private.listing_youth_review), so the page can say so before the save.
-- False for anyone else's job.
create or replace function public.my_listing_change_rechecked(p_job uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.jobs j
                  where j.id = p_job and j.employer_id = (select auth.uid()) and j.review_state = 'approved'
                    and (private.listing_reheld(p_job, (select auth.uid())) or private.listing_youth_review(j)));
$$;

-- As in 20261229000400_listing_support_checks.sql; only a listing the queue
-- shows (open, not hidden, the employer not suspended; else not_pending),
-- so "It is now visible" is true. An approval that makes the
-- employer trusted puts their other open listings waiting for review live
-- too (not hidden ones, not one declined before, nor one for people under 18 with details in
-- the employer's own words, nor any of a restricted or suspended employer:
-- private.employer_trusted), each logged and noticed like the first. An
-- approval keeps the listing as approved (private.job_approved). A
-- moderator whose own account is restricted decides nothing (not_moderator),
-- nor one too close to the employer (private.mod_conflict, 20261229000200:
-- blocked either way, reported either way, dealing with them; own_case):
-- the decline reason would reach someone who blocked or reported them. Each
-- review row holds the employer (private.job_reviews.employer_id), so it
-- goes with their account.
-- As in 20261229000400_listing_support_checks.sql; nor, for anyone (an
-- admin too), the listing of an employer who hasn't confirmed being 18
-- or over (private.employer_unconfirmed; not_pending, as
-- public.mod_listing_queue leaves it out).
-- As in 20261229000600_review_followups.sql; the approval that makes the
-- employer trusted puts live only their other listings that nobody reviewed
-- and that were never public (no private.job_reviews row, no
-- private.job_approved copy), as if posted now: a listing a change sent
-- back to review (private.listing_reheld) waits for a moderator to read it.
-- Those it puts live are neither logged as this moderator's approval nor
-- kept as a moderator's copy, as a trusted employer's new job isn't.
create or replace function public.mod_decide_listing(p_job uuid, p_decision text, p_reason text default null,
                                                     p_seen text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_job    public.jobs%rowtype;
  v_other  public.jobs%rowtype;
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_decision is null or p_decision not in ('approve', 'decline') then
    raise exception 'the decision is approve or decline' using errcode = '22023', hint = 'bad_decision';
  end if;
  if p_decision = 'decline' and (v_reason is null or char_length(v_reason) > 500) then
    raise exception 'say why the listing is declined, in at most 500 characters'
      using errcode = '22023', hint = 'reason_needed';
  end if;
  if v_reason is not null and char_length(v_reason) > 500 then
    raise exception 'the note is at most 500 characters' using errcode = '22023', hint = 'reason_needed';
  end if;

  select * into v_job from public.jobs j where j.id = p_job for update;
  -- Only what the queue shows (public.mod_listing_queue): not a hidden job,
  -- one of a suspended employer, or one that isn't open. Such a listing
  -- waits until the report is decided or the suspension lifted.
  if not found or v_job.review_state <> 'pending' or v_job.status <> 'open' or coalesce(v_job.hidden, false)
     or private.is_suspended(v_job.employer_id)
     or private.employer_unconfirmed(v_job.employer_id) then
    raise exception 'this listing isn''t waiting for review' using errcode = '22023', hint = 'not_pending';
  end if;
  if v_job.employer_id = v_me then
    raise exception 'a moderator doesn''t review their own listing' using errcode = '42501', hint = 'own_case';
  end if;
  -- Nor the listing of someone too close to them (blocked either way,
  -- reported by them, dealing with them: private.mod_conflict).
  if not private.is_admin(v_me) and private.mod_conflict(v_me, v_job.employer_id) then
    raise exception 'another moderator reviews this listing' using errcode = '42501', hint = 'own_case';
  end if;
  if p_seen is null or p_seen is distinct from private.listing_version(v_job) then
    raise exception 'the listing changed since you loaded it: read it again' using errcode = '22023',
      hint = 'listing_changed';
  end if;

  if p_decision = 'approve' then
    update public.jobs j
       set review_state = 'approved', review_reason = null, listed_at = now()
     where j.id = p_job;
    insert into private.job_approved (job_id, listing, by_moderator) values (p_job, to_jsonb(v_job), true)
    on conflict (job_id) do update set listing = excluded.listing, at = now(), by_moderator = true;
  else
    update public.jobs j
       set review_state = 'declined', review_reason = v_reason
     where j.id = p_job;
  end if;

  insert into private.job_reviews (job_id, decided_by, decision, reason, title, employer_id)
  values (p_job, v_me, p_decision, v_reason, v_job.title, v_job.employer_id);

  -- No job title in the notice: the reason (declined) is the body.
  if p_decision = 'approve' then
    perform private.notify(v_job.employer_id, 'listing_review', 'Listing approved',
                           'A Gigvanta moderator approved your job. It is now visible on Gigvanta.', p_job);
  else
    perform private.notify(v_job.employer_id, 'listing_review', 'Listing not approved', v_reason, p_job);
  end if;

  -- The employer is trusted now: their other open listings that wait and
  -- were never reviewed nor public go live as well, as a trusted employer's
  -- new job does (no review row, no moderator's copy).
  if p_decision = 'approve' and private.employer_trusted(v_job.employer_id) then
    for v_other in
      select * from public.jobs j
       where j.employer_id = v_job.employer_id and j.id <> p_job
         and j.review_state = 'pending' and j.status = 'open'
         and not coalesce(j.hidden, false) and not private.is_suspended(j.employer_id)
         and not exists (select 1 from private.job_reviews x where x.job_id = j.id)
         and not exists (select 1 from private.job_approved x where x.job_id = j.id)
         and not private.listing_youth_review(j)
       order by j.created_at, j.id
       for update
    loop
      update public.jobs j
         set review_state = 'approved', review_reason = null, listed_at = now()
       where j.id = v_other.id;
      perform private.notify(v_other.employer_id, 'listing_review', 'Listing approved',
                             'A Gigvanta moderator approved your job. It is now visible on Gigvanta.', v_other.id);
    end loop;
  end if;

  return jsonb_build_object('id', p_job, 'review_state',
                            case when p_decision = 'approve' then 'approved' else 'declined' end);
end;
$$;

-- As in 20261229000400_listing_support_checks.sql (not to a moderator whose
-- own account is restricted: not_moderator), with `youth`: the job is open
-- to people under 18 (the page lists the youth rules to check), and
-- `youth_details`: its schedule details are also the employer's own words
-- (private.listing_youth_free_text). Hidden listings and those of
-- a suspended employer are left out, and the 200 are taken in turn from
-- each employer (each one's oldest first, then the next oldest of each), so
-- one account's pile can't push anyone else's off the list. Each row has
-- `queue_total`, how many listings wait in all, so the page can say when
-- more wait than it shows. A moderator doesn't get the listings of an
-- employer too close to them (private.mod_conflict: blocked either way,
-- reported by them, dealing with them), in the count or the list; an admin
-- does. Nor the listings of an employer who hasn't confirmed being 18 or
-- over (private.employer_unconfirmed: no year of birth, or one that says
-- they may be under 18, which they can type after posting): approving one
-- would publish a job the account itself can't publish, and a decline
-- reason would be a free-text message to someone who may be a minor. Nobody
-- does, an admin neither: such listings are taken out of review at once
-- (private.withdraw_unconfirmed_listings).
create or replace function public.mod_listing_queue()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_admin boolean := private.is_admin(auth.uid());
  v_total int;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  select count(*) into v_total from public.jobs x
   where x.review_state = 'pending' and x.status = 'open' and x.employer_id <> v_me
     and not coalesce(x.hidden, false) and not private.is_suspended(x.employer_id)
     and (v_admin or not private.mod_conflict(v_me, x.employer_id))
     and not private.employer_unconfirmed(x.employer_id);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', j.id, 'title', j.title, 'description', j.description, 'category', j.category,
             'location', j.location, 'payment_type', j.payment_type, 'payment', j.payment,
             'duration', j.duration, 'duration_kind', j.duration_kind, 'remote', j.remote,
             'skills', j.skills, 'min_age', j.min_age, 'experience_level', j.experience_level,
             'schedule_kind', j.schedule_kind, 'start_date', j.start_date, 'end_date', j.end_date,
             'weekdays', j.weekdays, 'start_time', j.start_time, 'end_time', j.end_time,
             'created_at', j.created_at, 'updated_at', j.updated_at,
             'version', private.listing_version(j),
             -- Open to people under 18: the page shows the youth rules as a
             -- checklist (no work 22:00-06:00, shifts at most 8 h, at most
             -- 40 h in 7 days). With schedule details in the employer's own
             -- words, the details and the age are read together.
             'youth', coalesce(j.min_age, 15) < 18,
             'youth_details', private.listing_youth_free_text(j),
             'resubmitted', exists (select 1 from private.job_reviews x where x.job_id = j.id),
             'employer_id', j.employer_id, 'employer_name', p.display_name,
             'employer_created_at', coalesce(u.created_at, p.created_at),
             'employer_verification', p.verification,
             'verification_state', v.state, 'verification_kind', v.kind,
             'company_name', v.company_name, 'ico', v.ico, 'full_name', d.full_name,
             'other_jobs', (select count(*) from public.jobs o where o.employer_id = j.employer_id and o.id <> j.id),
             'suspended', private.is_suspended(j.employer_id),
             'restricted', private.is_restricted(j.employer_id),
             'employer_unconfirmed', private.employer_unconfirmed(j.employer_id),
             'queue_total', v_total)
           order by o.turn, j.created_at, j.id)
      from (select y.id, y.turn
              from (select x.id, x.created_at,
                           row_number() over (partition by x.employer_id order by x.created_at, x.id) as turn
                      from public.jobs x
                     where x.review_state = 'pending' and x.status = 'open' and x.employer_id <> v_me
                       and not coalesce(x.hidden, false) and not private.is_suspended(x.employer_id)
                       and (v_admin or not private.mod_conflict(v_me, x.employer_id))
                       and not private.employer_unconfirmed(x.employer_id)) y
             order by y.turn, y.created_at, y.id
             limit 200) o
      join public.jobs j on j.id = o.id
      join public.profiles p on p.id = j.employer_id
      left join auth.users u on u.id = j.employer_id
      left join public.employer_verifications v on v.user_id = j.employer_id
      left join public.private_details d on d.user_id = j.employer_id),
    '[]'::jsonb);
end;
$$;

-- As in 20261214000600_id_documents_never_reused.sql; a moderator doesn't get
-- the request of someone too close to them (private.mod_conflict,
-- 20261229000200: blocked either way, reported by them, dealing with them),
-- as mod_decide_verification refuses it; an admin does.
-- As in 20261214000600_id_documents_never_reused.sql; nor, for a moderator
-- (not an admin), the request of someone who may be under 18 or an employer
-- who hasn't confirmed being 18 or over (private.possibly_minor,
-- private.employer_unconfirmed): a reject reason is a free-text message to
-- them.
create or replace function public.mod_verification_queue()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_admin boolean := private.is_admin(auth.uid());
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return jsonb_build_object(
    'requests', coalesce((
      select jsonb_agg(jsonb_build_object(
               'user_id', v.user_id, 'kind', v.kind, 'company_name', v.company_name, 'ico', v.ico,
               'business_email', v.business_email, 'website', v.website, 'legal_name', v.legal_name,
               'name_changed_from', v.name_changed_from, 'requested_at', v.requested_at,
               'display_name', p.display_name, 'full_name', d.full_name, 'birth_year', d.birth_year,
               'created_at', coalesce(u.created_at, p.created_at),
               'documents', docs.names,
               'waiting_for_documents', v.kind = 'person'
                 and not (private.has_id_document(v.user_id, 'document')
                          and private.has_id_document(v.user_id, 'selfie')))
             order by v.requested_at, v.user_id)
        from (select * from public.employer_verifications ev
               where ev.state = 'pending' and ev.user_id <> v_me
                 and (v_admin or not private.mod_conflict(v_me, ev.user_id))
                 and (v_admin or not (private.possibly_minor(ev.user_id)
                                      or private.employer_unconfirmed(ev.user_id)))
               order by ev.requested_at, ev.user_id
               limit 200) v
        join public.profiles p on p.id = v.user_id
        left join public.private_details d on d.user_id = v.user_id
        left join auth.users u on u.id = v.user_id
        cross join lateral (
          select coalesce(jsonb_agg(c.name order by c.name), '[]'::jsonb) as names
            from private.current_id_documents(v.user_id) c
           where private.id_documents_sent(v.user_id)) docs),
      '[]'::jsonb),
    'overdue_documents', (select count(*) from private.id_documents_due() due
                           where due.due_at < now() - interval '24 hours'));
end;
$$;

-- As in 20261214000500_id_documents_only_when_sent.sql; nor the ID photos of
-- someone too close to the moderator (private.mod_conflict; own_case), nor
-- of someone who may be under 18 or hasn't confirmed being 18 or over
-- (private.possibly_minor, private.employer_unconfirmed; not_pending, as
-- their request is in no moderator's queue), unless they are an admin.
create or replace function public.mod_open_document(p_user uuid)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_user is null or p_user = v_me then
    raise exception 'moderators can''t look at their own verification' using errcode = '42501', hint = 'own_case';
  end if;
  if not private.is_admin(v_me) and private.mod_conflict(v_me, p_user) then
    raise exception 'another moderator decides this one' using errcode = '42501', hint = 'own_case';
  end if;
  if not private.is_admin(v_me)
     and (private.possibly_minor(p_user) or private.employer_unconfirmed(p_user)) then
    raise exception 'this request isn''t waiting for a decision' using errcode = '42501', hint = 'not_pending';
  end if;
  if not exists (select 1 from public.employer_verifications v where v.user_id = p_user and v.state = 'pending') then
    raise exception 'this request isn''t waiting for a decision' using errcode = '42501', hint = 'not_pending';
  end if;
  if not private.id_documents_sent(p_user) then
    raise exception 'this request has no ID photo and selfie to look at' using errcode = '42501', hint = 'no_documents';
  end if;
  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision)
  values (v_me, 'view', 'verification', p_user, 'opened');
end;
$$;

-- As in 20261214000700_moderator_decision_window.sql; a moderator who isn't
-- an admin reads and deletes no ID file of someone who may be under 18, who
-- hasn't confirmed being 18 or over (private.possibly_minor,
-- private.employer_unconfirmed) or who is too close to them
-- (private.mod_conflict), not even inside the 5- and 15-minute windows of a
-- look or a decision from before: the storage policies (id_docs_select_moderator,
-- id_docs_delete) follow the verification queue. create or replace keeps
-- the function's rights from 20261214000400_moderator_document_window.sql.
create or replace function private.moderator_may_open(p_folder text, p_uploaded_at timestamptz)
returns boolean
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_folder uuid;
  v_req    public.employer_verifications;
  v_sent   boolean;
begin
  if v_me is null or p_folder is null
     or p_folder !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;
  v_folder := p_folder::uuid;
  if v_folder = v_me or not private.is_moderator(v_me) then
    return false;
  end if;
  if not private.is_admin(v_me)
     and (coalesce(private.possibly_minor(v_folder), true)
          or private.employer_unconfirmed(v_folder)
          or private.mod_conflict(v_me, v_folder)) then
    return false;
  end if;
  select * into v_req from public.employer_verifications v where v.user_id = v_folder;
  if not found or v_req.kind <> 'person' then
    return false;
  end if;
  v_sent := private.id_documents_sent(v_folder);
  return exists (
    select 1
      from public.moderation_log ml
     where ml.moderator_id = v_me
       and ml.target_kind = 'verification'
       and ml.target_id = v_folder
       and ((ml.action = 'view'
             and v_sent
             and private.id_document_current(v_folder, p_uploaded_at)
             and ml.created_at > now() - interval '5 minutes'
             and ml.created_at >= v_req.requested_at)
            or (ml.action = 'verification'
                and ml.created_at > now() - interval '15 minutes'
                and p_uploaded_at <= ml.created_at
                and v_req.requested_at <= ml.created_at)));
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. A draft from before the review is reviewed when it is published
-- -----------------------------------------------------------------------------

-- Whether a moderator ever approved the job (the trigger below runs as the
-- employer, who can't read private.job_reviews).
create or replace function private.listing_ever_approved(p_job uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from private.job_reviews r where r.job_id = p_job and r.decision = 'approve');
$$;

-- Limits on new listings, so one account can't flood the moderators'
-- queue: at most 10 new jobs an hour and 20 a day for a new account, 20 and
-- 50 for an established one (private.rate_limit 'job', hint rate_limit with
-- detail job), and, while the employer isn't trusted, at most 3 open
-- listings waiting for a moderator at once (hint listing_pending_limit).
insert into private.rate_limits (kind, per, new_account, established) values
  ('job', interval '1 hour', 10, 20),
  ('job', interval '1 day',  20, 50)
on conflict (kind, per) do nothing;

-- Called by private.jobs_review_hold, as the client: p_insert counts a new
-- job; p_pending says the job will be open and waiting for a moderator (and
-- wasn't before), which an employer who isn't trusted has at most 3 times.
create or replace function private.listing_hold_limits(p_job uuid, p_employer uuid, p_insert boolean,
                                                       p_pending boolean)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  if p_insert then
    perform private.rate_limit('job');
  end if;
  if p_pending and not private.employer_trusted(p_employer) then
    -- One at a time per employer, so two at once can't both pass.
    perform pg_advisory_xact_lock(hashtextextended(p_employer::text || ':pending_listings', 0));
    if (select count(*) from public.jobs j
         where j.employer_id = p_employer and j.review_state = 'pending' and j.status = 'open'
           and j.id is distinct from p_job) >= 3 then
      raise exception using errcode = '42501', hint = 'listing_pending_limit',
        message = 'Three of your listings are already waiting for a Gigvanta moderator. Wait until they are '
                  'checked, or save this one as a draft.';
    end if;
  end if;
end;
$$;

-- Keeps p_old, a public listing that a change sends back to review, as its
-- applicants' copy (private.job_approved, by_moderator false) when no
-- moderator's approved copy is on record (a trusted employer's job): they
-- go on seeing what they applied to, never the words nobody checked yet
-- (public.my_application_jobs); a copy of an earlier time is replaced by
-- this one. A moderator's copy stays as it is.
create or replace function private.listing_keep_shown(p_old public.jobs)
returns void
language sql volatile security definer
set search_path = ''
as $$
  insert into private.job_approved (job_id, listing, by_moderator)
  values (p_old.id, to_jsonb(p_old), false)
  on conflict (job_id) do update set listing = excluded.listing, at = now()
   where not private.job_approved.by_moderator;
$$;

revoke all on function private.listing_keep_shown(public.jobs) from public, anon, authenticated;
-- jobs_review_hold runs as the client's role; only its own trigger calls it.
grant execute on function private.listing_keep_shown(public.jobs) to authenticated;

-- As in 20261229000500_review_hold_fixes.sql; a draft that was never public
-- and that no moderator approved (one saved before the review existed has
-- review_state 'approved' by the column's default) is decided as a new job
-- when it is published: live now if the employer is trusted, else held. An
-- approved listing goes back to the queue only on more than a small fix
-- (private.listing_material_change). Every job open to people under 18
-- waits for a moderator whoever posts it (private.listing_youth_review),
-- and again when its words (title, description, skills, schedule details),
-- schedule or age change.
-- New jobs count toward the job limits, and a listing newly waiting
-- for a moderator toward the cap on waiting ones (private.listing_hold_limits).
-- As in 20261229000500_review_hold_fixes.sql; a change that would put a job
-- back in the queue (declined then changed, a draft published, an approved
-- job held again) is refused with hint adult_unconfirmed while the employer
-- hasn't confirmed being 18 or over (private.employer_unconfirmed), as
-- publishing is (private.jobs_adult_employer): a moderator's queue leaves
-- such an employer's listings out. An approved, public listing sent back to
-- review keeps a copy of itself as it was for its applicants, when no
-- moderator's copy is on record (private.listing_keep_shown): one that was
-- open or closed counts as public even with listed_at null, as a trusted
-- employer's jobs and jobs approved before the review existed have it.
-- As in 20261229000600_review_followups.sql; the youth check also covers a
-- job that was open to people under 18 before the change: raising its age to
-- 18 together with new words sends it back to a moderator too, so its
-- applicants under 18 (closed out by the new age) never read or are told the
-- unchecked words (private.jobs_after_update leaves the title out of a held
-- job's notice; private.listing_keep_shown keeps the checked copy).
create or replace function private.jobs_review_hold()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_changed boolean;
begin
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.review_state := case when private.employer_trusted(new.employer_id) and not private.listing_youth_review(new)
                             then 'approved' else 'pending' end;
    new.review_reason := null;
    new.listed_at := null;
    perform private.listing_hold_limits(new.id, new.employer_id, true,
                                        new.review_state = 'pending' and new.status = 'open');
    return new;
  end if;

  new.review_state := old.review_state;
  new.review_reason := old.review_reason;
  new.listed_at := old.listed_at;
  -- A draft published for the first time, never approved by a moderator: as
  -- an insert.
  if old.status = 'draft' and new.status in ('open', 'closed') and old.listed_at is null
     and old.review_state = 'approved' and not private.listing_ever_approved(old.id) then
    if private.employer_trusted(new.employer_id) and not private.listing_youth_review(new) then
      new.listed_at := now();
    else
      new.review_state := 'pending';
      new.review_reason := null;
      perform private.listing_hold_limits(new.id, new.employer_id, false, new.status = 'open');
    end if;
    return new;
  end if;
  v_changed := private.listing_version(new) is distinct from private.listing_version(old);
  -- Declined, then changed: back to the queue.
  if old.review_state = 'declined' and v_changed then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- Approved by a moderator, then changed in more than a small fix before
  -- the employer is trusted without it: back to the queue.
  if old.review_state = 'approved' and v_changed and private.listing_reheld(old.id, old.employer_id)
     and private.listing_material_change(new) then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- Open to people under 18 (before or after the change), and its words
  -- (title, description, skills, schedule details), the schedule or the age
  -- changed: back to the queue.
  if old.review_state = 'approved' and (private.listing_youth_review(new) or private.listing_youth_review(old))
     and (new.title, new.description, new.skills, new.duration, new.min_age, new.schedule_kind, new.start_date,
          new.end_date, new.weekdays, new.start_time, new.end_time)
         is distinct from
         (old.title, old.description, old.skills, old.duration, old.min_age, old.schedule_kind, old.start_date,
          old.end_date, old.weekdays, old.start_time, old.end_time) then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- A held draft published once the employer is trusted: it goes live now
  -- (not one open to people under 18).
  if old.review_state = 'pending' and old.status = 'draft' and new.status = 'open'
     and private.employer_trusted(new.employer_id) and not private.listing_youth_review(new) then
    new.review_state := 'approved';
    new.listed_at := now();
  end if;
  -- An approved draft published: it goes live now.
  if new.review_state = 'approved' and old.status = 'draft' and new.status = 'open' and new.listed_at is null then
    new.listed_at := now();
  end if;
  -- Newly waiting: not while the employer hasn't confirmed being 18 or over.
  if new.review_state = 'pending' and old.review_state <> 'pending'
     and private.employer_unconfirmed(new.employer_id) then
    raise exception using errcode = '42501', hint = 'adult_unconfirmed',
      message = 'Employers on Gigvanta must be 18 or over. Confirm your year of birth first, then save the job.';
  end if;
  -- Newly waiting and open: at most 3 at once before the employer is trusted.
  if new.review_state = 'pending' and new.status = 'open'
     and (old.review_state <> 'pending' or old.status <> 'open') then
    perform private.listing_hold_limits(new.id, new.employer_id, false, true);
  end if;
  -- A public listing sent back to review: its applicants keep the version
  -- they saw (private.listing_keep_shown).
  -- A listing that was open or closed was public even with listed_at null
  -- (a trusted employer's job goes live at once and keeps it null).
  if new.review_state = 'pending' and old.review_state = 'approved'
     and (old.listed_at is not null or old.status <> 'draft') then
    perform private.listing_keep_shown(old);
  end if;
  return new;
end;
$$;

-- The drafts saved before the review, of employers who aren't trusted:
-- waiting for review, so publishing one shows it to a moderator first (the
-- trigger above does that too; this keeps the employer's own list honest).
-- Runs again harmlessly: a held draft no longer matches.
update public.jobs j
   set review_state = 'pending'
 where j.status = 'draft'
   and j.review_state = 'approved'
   and j.listed_at is null
   and not exists (select 1 from private.job_reviews r where r.job_id = j.id and r.decision = 'approve')
   and not private.employer_trusted(j.employer_id);

-- -----------------------------------------------------------------------------
-- 7. A flexible job's hours: the youth limits, and the adult week
-- -----------------------------------------------------------------------------

-- The minutes a flexible job's schedule details start with ("60 h", "12
-- hodin denně"), as private.listing_flexible_minutes reads them but without
-- its floor and cap; null when they don't start with hours.
create or replace function private.listing_flexible_raw_minutes(p_duration text)
returns int
language sql immutable security definer
set search_path = ''
as $$
  select round((m[1] || '.' || coalesce(m[2], '0'))::numeric * 60)::int
    from (select regexp_match(btrim(private.fold(private.listing_visible(p_duration))),
                              '^([0-9]{1,3})(?:[.,]([0-9]{1,2}))?[[:space:]]*(h|hod|hodin|hodina|hodiny|hour|hours|hr|hrs)\.?([^[:alpha:]]|$)') m) x;
$$;

-- A weekday's number, Monday 1 to Sunday 7, from its Czech or English name
-- or abbreviation, folded ("po", "pondeli", "mon", "sunday").
create or replace function private.listing_weekday(p_name text)
returns int
language sql immutable
set search_path = ''
as $$
  select case left(p_name, 2)
           when 'po' then 1 when 'mo' then 1 when 'ut' then 2 when 'tu' then 2 when 'st' then 3 when 'we' then 3
           when 'ct' then 4 when 'th' then 4 when 'pa' then 5 when 'fr' then 5 when 'so' then 6 when 'sa' then 6
           when 'ne' then 7 when 'su' then 7 end;
$$;

-- Whether a job's schedule details ask for more than someone under 18 may
-- work. Read loosely, on purpose: a job for people under 18 whose details
-- are the employer's own words also goes to a moderator
-- (private.listing_youth_free_text), whatever this reads.
--  * Hours: all the hours named, added up ("35 h + 15 h", "5 x 10 h"),
--    over 40 (the week's limit). A clock time said as "od 14 h", "do 18 h"
--    isn't counted.
--  * Over 8 hours a day or a shift: "12 hodin denně", "denně 12 hodin",
--    "10 h a day", "9 h/den", "12 h/směna", "12h směny", "směny po 10 h",
--    "10 hodin v kuse", "5 x 10 h".
--  * The night: the word ("noční", "v noci", "půlnoc", "night",
--    "midnight", "nonstop", "24/7"); a clock time before 06:00 or after
--    22:00, with a colon or a dot ("23:30", "23.30"; not a date such as
--    "23.12." nor an amount such as "2.50 h" or "5.50 Kč"); 10pm or later,
--    or before 6am; a span over 22:00 ("22-06", "20-23", "23–4 h"; not an
--    amount of hours a week such as "15-20 h týdně"); "od 22 h", "do 23 h";
--    "od 22:00", "do 6:00"; a span of clock times with minutes that starts
--    at 22:00 or later or before 06:00, ends after 22:00 or wraps past
--    midnight ("22:00-06:00", "od 22:00 do 6:00").
--  * A span of clock times with minutes over 8 hours ("8:00-20:00").
--  * A span of whole hours, also "od 22 do 6", "22 až 6", "from 8 to 20"
--    and "od 11 večer do 6 ráno": the night when it starts at 22 or later,
--    ends after 22 or wraps past midnight ("9-5" is 9 to 17), over 8 hours
--    ("8-20", "6-18", "9-18"), or starting before 6 ("5-13"; not an amount
--    such as "2-3 hodiny"). Not when a count follows ("2-3 lidi", "22-25
--    Kč", "1-2x", "15-30 minut") nor hours a week or a month.
--  * A start "ve 23 hodin", "v 5 h", "začátek ve 23" at 22 or later or
--    before 6 ("večer" and "odpoledne" are 12 hours later); "10 hodin bez
--    přestávky" is a shift of 10 hours.
--  * "22:00 až 6:00"; "12hodinové směny", "12-hodinová směna" and "po 12
--    hodinách" over 8 (not "40hodinový pracovní týden"); "do 2 ráno", "4
--    ráno", "až do rána"; "od 4" in a morning shift ("ranní směna od 4");
--    "do 23", "ve 22", "zavírání ve 23" with nothing after.
--  * Numbers in words, nula to dvacet čtyři in their case forms ("od čtyř
--    ráno", "dvanáctihodinové"), and in English one to twenty-four and
--    thirty to eighty-nine ("twelve-hour", "forty-five hours"), are read as
--    digits first ("ten" only before hours, a time or a span: it is also
--    a Czech word).
--  * English hours with a hyphen ("12-hour shifts", "10-hr shift", "12-hour
--    days"), "shifts of up to 12 hours", "work 10 hours" (not a week).
--  * A span of am/pm times ("8am-8pm", "8am to 8pm", "9-5pm"): over 8
--    hours, ending after 22:00, starting before 06:00 or wrapping past
--    midnight.
--  * Shift patterns that mean the night or long shifts: "nepřetržitý
--    provoz", "třísměnný provoz", "dvanáctky", "krátký a dlouhý týden",
--    "three-shift", "continuous operation".
--  * A day's length times the days in a week, over 40 ("každý den 8
--    hodin", "po-ne 7 hodin denně", "6x týdně 8 hodin", "8 hours a day, 7
--    days a week"). The day's length: hours with a day or a shift ("7
--    hodin denně", "každý den 8 hodin", "po 6 hodinách", "8hodinové
--    směny"), or, when the days are named, the longest amount of hours up
--    to 12 that isn't a week's or a total ("pondělí až neděle 7 hodin").
--    The days: "N dní v týdnu", "Nx týdně", "N days a week"; a span of
--    weekdays ("po-so" 6, "po-ne", "pondělí až neděle", "Mon-Sun" 7);
--    else 7 for "každý den", "every day", "celý týden", "i o víkendech", "including
--    weekends", or "denně" / "daily" not next to hours; else 5. Numbers
--    in words before "krát" count too ("šestkrát týdně").
-- Ages ("15-18 let") don't count, nor a number that ends a word
-- ("COVID19-23", "MP3 22 h"). The same check reads a job's title and
-- description (private.jobs_youth_hours).
create or replace function private.listing_flexible_youth_problem(p_duration text)
returns boolean
language plpgsql immutable security definer
set search_path = ''
as $$
declare
  c_unit constant text := '(?:h|hod|hodin|hodina|hodiny|hodinu|hour|hours|hr|hrs)';
  c_num  constant text := '([0-9]{1,3})(?:[.,]([0-9]{1,2}))?';
  c_week constant text := '(?:tydne|tydenne|tyden|tydnu|week|weekly|mesicne|mesic|month|monthly)';
  c_day  constant text := '(?:denne|daily|days?|nonstop|v[[:space:]]+kuse|in[[:space:]]+a[[:space:]]+row|straight'
                          '|/[[:space:]]*(?:den|day|smen[[:alpha:]]*|shift[[:alpha:]]*)'
                          '|(?:za|na|per|a|each|every|kazdy|kazdou)[[:space:]]+(?:den|day|smen[[:alpha:]]*|shift)'
                          '|smen[[:alpha:]]*|shift[[:alpha:]]*'
                          '|bez[[:space:]]+prestavky|without[[:space:]]+(?:a[[:space:]]+)?break)';
  -- A part of the day after a whole hour ("11 večer", "6 ráno").
  c_part constant text := '(?:vecer|odpoledne|rano|dopoledne)';
  -- A full stop that ends a sentence, not a date ("do 23. 12.", "od 4. ledna").
  c_stop constant text := '\.(?![[:space:]]*[0-9])(?![[:space:]]*(?:ledn|unor|brezn|dubn|kvetn|cerv|srpn|zari|rijn'
                          '|listop|prosin))';
  -- What a span of whole numbers counts when it isn't hours: ages, money,
  -- people, things, days, distances, times ("2-3 lidi", "22-25 Kč", "1-2x").
  c_cnt  constant text := '^(?:let|roku?|years?|yrs|kc|czk|eur|korun[[:alpha:]]*|tisic[[:alpha:]]*|%|€|\$|,-'
                          '|min[[:alpha:]]*|lid[[:alpha:]]*|osob[[:alpha:]]*|people|persons?|det[[:alpha:]]*|kids?'
                          '|children|kus[[:alpha:]]*|ks|pcs|dn[[:alpha:]]*|den|days?|tyd[[:alpha:]]*|weeks?'
                          '|mesic[[:alpha:]]*|months?|km|kg|g|l|m|cm|mm|x|krat|times|stup[[:alpha:]]*'
                          '|trid[[:alpha:]]*|rocnik[[:alpha:]]*|bod[[:alpha:]]*)$';
  v_txt  text := private.fold(private.listing_visible(coalesce(p_duration, '')));
  v_sum  text;
  v_clk  text;
  v_tot  numeric := 0;
  v_m    text[];
  v_a    int;
  v_b    int;
  v_unit boolean;
  v_s1   text;
  v_s2   text;
  -- The longest day or shift named, and the days in a week.
  v_daily numeric;
  v_days  int;
  v_seven text;
  -- Numbers in words: the words and their values, in the same order.
  c_tens   constant text[] := array['twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty'];
  c_units  constant text[] := array['one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine'];
  c_en     constant text[] := array['one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'eleven',
                                    'twelve', 'thirteen', 'fourteen', 'fifteen', 'sixteen', 'seventeen', 'eighteen',
                                    'nineteen', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty'];
  c_en_n   constant int[] := array[1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 30, 40, 50, 60,
                                   70, 80];
  c_cs     constant text[] := array['jednadvacet', 'dvaadvacet', 'triadvacet', 'ctyriadvacet', 'nula', 'nuly', 'nule', 'jedna',
                                    'jeden', 'jedno', 'jedne', 'jednu', 'jednoho', 'jednom', 'dva', 'dve', 'dvou',
                                    'dvema', 'tri', 'trech', 'trem', 'tremi', 'ctyri', 'ctyr', 'ctyrech', 'ctyrem',
                                    'ctyrmi', 'pet', 'peti', 'sest', 'sesti', 'sedm', 'sedmi', 'osm', 'osmi', 'devet',
                                    'deviti', 'deset', 'deseti', 'jedenact', 'jedenacti', 'dvanact', 'dvanacti',
                                    'trinact', 'trinacti', 'ctrnact', 'ctrnacti', 'patnact', 'patnacti', 'sestnact',
                                    'sestnacti', 'sedmnact', 'sedmnacti', 'osmnact', 'osmnacti', 'devatenact',
                                    'devatenacti', 'dvacet', 'dvaceti'];
  c_cs_n   constant int[] := array[21, 22, 23, 24, 0, 0, 0, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3,
                                   3, 4, 4, 4, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14,
                                   14, 15, 15, 16, 16, 17, 17, 18, 18, 19, 19, 20, 20];
begin
  -- Every pattern below is a constant (the same text on every call), so
  -- Postgres compiles each once per session and keeps it; most checks run
  -- only when the words they look for are there at all (strpos), which
  -- keeps a job's insert well under a few milliseconds.
  -- English tens and units ("forty-five", "twenty one"), then the words,
  -- one occurrence at a time.
  loop
    v_m := regexp_match(v_txt, '\m(twenty|thirty|forty|fifty|sixty|seventy|eighty)[-–—[:space:]]+'
                               '(one|two|three|four|five|six|seven|eight|nine)(?![[:alpha:]])');
    exit when v_m is null;
    v_txt := regexp_replace(v_txt, '\m(twenty|thirty|forty|fifty|sixty|seventy|eighty)[-–—[:space:]]+'
                                   '(one|two|three|four|five|six|seven|eight|nine)(?![[:alpha:]])',
                            ((array_position(c_tens, v_m[1]) + 1) * 10 + array_position(c_units, v_m[2]))::text);
  end loop;
  loop
    v_m := regexp_match(v_txt, '\m(one|two|three|four|five|six|seven|eight|nine|eleven|twelve|thirteen|fourteen'
                               '|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty'
                               '|seventy|eighty)(?![[:alpha:]])');
    exit when v_m is null;
    v_txt := regexp_replace(v_txt, '\m(one|two|three|four|five|six|seven|eight|nine|eleven|twelve|thirteen|fourteen'
                                   '|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty'
                                   '|seventy|eighty)(?![[:alpha:]])',
                            c_en_n[array_position(c_en, v_m[1])]::text);
  end loop;
  -- "ten" is also a Czech word ("ten den"): only before hours, a time or a span.
  v_txt := regexp_replace(v_txt, '\mten(?=[-–—[:space:]]*(?:hours?\M|hrs?\M|h\M|[ap]\.?m\M|o.?clock|to\M|until|till'
                                 '|[-–—]|[0-9]))', '10', 'g');
  -- Numbers in words, nula to dvacet čtyři in their case forms ("od čtyř
  -- ráno", "do šesti", "dvanáctihodinové"), read as digits first (the
  -- longest form that fits: "dvacet jedna" is 21, not 20 and 1: its
  -- second word comes as v_m[1], any other form as v_m[2]).
  loop
    v_m := regexp_match(v_txt, '\m(?:dvacet[[:space:]]+(jedna|dva|tri|ctyri)|(jednadvacet|dvaadvacet|triadvacet'
                               '|ctyriadvacet|nula|nuly|nule|jedna|jeden|jedno|jedne|jednu|jednoho|jednom|dva|dve'
                               '|dvou|dvema|tri|trech|trem|tremi|ctyri|ctyr|ctyrech|ctyrem|ctyrmi|pet|peti|sest'
                               '|sesti|sedm|sedmi|osm|osmi|devet|deviti|deset|deseti|jedenact|jedenacti|dvanact'
                               '|dvanacti|trinact|trinacti|ctrnact|ctrnacti|patnact|patnacti|sestnact|sestnacti'
                               '|sedmnact|sedmnacti|osmnact|osmnacti|devatenact|devatenacti|dvacet|dvaceti))'
                               '(?=hodin|krat|[^[:alpha:]]|$)');
    exit when v_m is null;
    v_txt := regexp_replace(v_txt, '\m(?:dvacet[[:space:]]+(jedna|dva|tri|ctyri)|(jednadvacet|dvaadvacet|triadvacet'
                                   '|ctyriadvacet|nula|nuly|nule|jedna|jeden|jedno|jedne|jednu|jednoho|jednom|dva|dve'
                                   '|dvou|dvema|tri|trech|trem|tremi|ctyri|ctyr|ctyrech|ctyrem|ctyrmi|pet|peti|sest'
                                   '|sesti|sedm|sedmi|osm|osmi|devet|deviti|deset|deseti|jedenact|jedenacti|dvanact'
                                   '|dvanacti|trinact|trinacti|ctrnact|ctrnacti|patnact|patnacti|sestnact|sestnacti'
                                   '|sedmnact|sedmnacti|osmnact|osmnacti|devatenact|devatenacti|dvacet|dvaceti))'
                                   '(?=hodin|krat|[^[:alpha:]]|$)',
                            case when v_m[1] is not null then 20 + c_cs_n[array_position(c_cs, v_m[1])]
                                 else c_cs_n[array_position(c_cs, v_m[2])] end::text);
  end loop;
  -- Ages ("15-18 let", "18–24 years") are no hours: left out, as the
  -- title and description are read too (private.jobs_youth_hours).
  v_txt := regexp_replace(v_txt, '[0-9]{1,2}[[:space:]]*[-–—][[:space:]]*[0-9]{1,2}[[:space:]]*'
                                 '(?:let|roku|rok|years?|yrs)(?![[:alpha:]])', ' ', 'g');
  -- The night, named, and shift patterns that mean the night or shifts of
  -- 12 hours.
  if v_txt ~ ('\m(noc[[:alpha:]]*|night[[:alpha:]]*|overnight|midnight|nonstop|non-stop)\M'
              '|pulnoc|24[[:space:]]*/[[:space:]]*7'
              '|\m(?:do|until|till)[[:space:]]+(?:the[[:space:]]+)?(?:rana|rano|morning)\M'
              '|\mnepretrzit[[:alpha:]]*[[:space:]]+provoz|\m(?:trismenn|3[-–—[:space:]]*smenn)'
              '|\mdvanactk|\mkratk[[:alpha:]]*[[:space:]]+a[[:space:]]+dlouh[[:alpha:]]*[[:space:]]+tyd'
              '|\m[0-9]{1,2}[-–—]?hodinovk|\m3[-–—[:space:]]*shift'
              '|\mcontinuous[[:space:]]+(?:operation|production|shifts?)\M') then
    return true;
  end if;
  -- Everything below reads numbers: without a digit, nothing to find.
  if strpos(v_txt, '0') + strpos(v_txt, '1') + strpos(v_txt, '2') + strpos(v_txt, '3') + strpos(v_txt, '4')
     + strpos(v_txt, '5') + strpos(v_txt, '6') + strpos(v_txt, '7') + strpos(v_txt, '8') + strpos(v_txt, '9') = 0 then
    return false;
  end if;
  -- A shift's length glued to its unit ("12hodinové směny", "12-hodinová
  -- směna"), over 8; not a week ("40hodinový pracovní týden", "úvazek").
  for v_m in select regexp_matches(v_txt, '(?:^|[^0-9.,:[:alpha:]])([0-9]{1,3})[[:space:]]*[-–—]?[[:space:]]*hodinov[[:alpha:]]*'
                                          '(?:[[:space:]]+([[:alpha:]]+))?(?:[[:space:]]+([[:alpha:]]+))?', 'g')
               where strpos(v_txt, 'hodinov') > 0 loop
    if not coalesce(v_m[2] ~ '^(?:tyd|week|mesic|month|uvaz)', false)
       and not coalesce(v_m[3] ~ '^(?:tyd|week|mesic|month|uvaz)', false) then
      if v_m[1]::int > 8 then
        return true;
      end if;
      v_daily := greatest(v_daily, v_m[1]::numeric);
    end if;
  end loop;
  -- "po 12 hodinách": shifts of so many hours.
  for v_m in select regexp_matches(v_txt, '\mpo[[:space:]]+([0-9]{1,2})[[:space:]]*(?:hodinach|hodinkach)\M', 'g')
               where strpos(v_txt, 'hodin') > 0 loop
    if v_m[1]::int > 8 then
      return true;
    end if;
    v_daily := greatest(v_daily, v_m[1]::numeric);
  end loop;
  -- A whole hour in the morning ("4 ráno", "od 4 ráno", "do 2 ráno"): the
  -- night before 6, or until 6.
  for v_m in select regexp_matches(v_txt, '(?:^|[^0-9:.,[:alpha:]])(?:(od|do|az|v|ve|from|until|till|at)[[:space:]]+)?'
                                          '([0-9]{1,2})[[:space:]]*(?:h|hod|hodin|hodiny)?\.?[[:space:]]+(?:rano|rana)\M', 'g')
               where strpos(v_txt, 'ran') > 0 loop
    v_a := v_m[2]::int;
    if v_a < 6 or (v_a = 6 and v_m[1] in ('do', 'az', 'until', 'till')) then
      return true;
    end if;
  end loop;
  -- A bare start "od 4" in a morning shift ("ranní směna od 4"): the night.
  if (strpos(v_txt, 'ran') > 0 or strpos(v_txt, 'morning') > 0 or strpos(v_txt, 'early') > 0)
     and v_txt ~ '\m(?:rann[[:alpha:]]*|rano|rana|morning|early)\M' then
    for v_m in select regexp_matches(v_txt, '\m(?:od|from)[[:space:]]+([0-9]{1,2})'
                                            '(?=[[:space:]]*(?:$|[,;)!?]|' || c_stop || '))', 'g') loop
      if v_m[1]::int < 6 then
        return true;
      end if;
    end loop;
  end if;
  -- A bare late hour: "do 23" (until after 22), "ve 22", "zavírání ve 23"
  -- (from 22 on); not when a word follows ("ve 23 obcích", "do 24 hodin")
  -- other than "večer".
  for v_m in select regexp_matches(v_txt, '\m(do|until|till|ve|v|at|zavirani|zavreni|zaviracka|closing)'
                                          '[[:space:]]+(?:(?:ve?|at)[[:space:]]+)?([0-9]{1,2})(?![0-9])'
                                          '(?![:.,][0-9])(?=[[:space:]]*(?:$|[,;)!?/]|vecer\M|' || c_stop || '))', 'g') loop
    v_a := v_m[2]::int;
    if v_a <= 24 and ((v_m[1] in ('do', 'until', 'till') and v_a >= 23)
                      or (v_m[1] not in ('do', 'until', 'till') and v_a >= 22)) then
      return true;
    end if;
  end loop;

  -- Hours a day or a shift, over 8: the unit then the day or shift ...
  for v_m in select regexp_matches(v_txt, '(?:^|[^0-9.,:[:alpha:]])' || c_num || '[[:space:]]*[-–—]?[[:space:]]*'
                                          || c_unit || '\.?[[:space:]]*' || c_day || '(?![[:alpha:]])', 'g') loop
    if (v_m[1] || '.' || coalesce(v_m[2], '0'))::numeric > 8 then
      return true;
    end if;
    v_daily := greatest(v_daily, (v_m[1] || '.' || coalesce(v_m[2], '0'))::numeric);
  end loop;
  -- ... the day or shift first ("denně 12 hodin", "směny po 10 h", "shifts
  -- of up to 12 hours", "work 10 hours"; not a week: "work 10 hours a week") ...
  for v_m in select regexp_matches(v_txt, '\m(?:denne|daily|smen[[:alpha:]]*|shift[[:alpha:]]*|kazdy[[:space:]]+den'
                                          '|every[[:space:]]+day|per[[:space:]]+day|a[[:space:]]+day|work|works|working)'
                                          '[[:space:]:,=-]*(?:(?:po|of|max|asi|az|cca|up[[:space:]]+to|are|is|last|lasting'
                                          '|about|around)\.?[[:space:]]+){0,3}'
                                          || c_num || '[[:space:]]*' || c_unit || '(?![[:alpha:]])'
                                          '(?!\.?[[:space:]]*(?:(?:za|na|a|per|each|every|in[[:space:]]+a|/)[[:space:]]*)?'
                                          || c_week || ')', 'g')
               where strpos(v_txt, 'denne') > 0 or strpos(v_txt, 'daily') > 0 or strpos(v_txt, 'smen') > 0
                  or strpos(v_txt, 'shift') > 0 or strpos(v_txt, 'kazdy') > 0 or strpos(v_txt, 'day') > 0
                  or strpos(v_txt, 'work') > 0 loop
    if (v_m[1] || '.' || coalesce(v_m[2], '0'))::numeric > 8 then
      return true;
    end if;
    v_daily := greatest(v_daily, (v_m[1] || '.' || coalesce(v_m[2], '0'))::numeric);
  end loop;
  -- ... or so many times so many hours ("5 x 10 h"), which also count in
  -- the week below.
  for v_m in select regexp_matches(v_txt, '(?:^|[^0-9.,[:alpha:]])([0-9]{1,2})[[:space:]]*[x×*][[:space:]]*' || c_num
                                          || '[[:space:]]*' || c_unit || '(?![[:alpha:]])', 'g')
               where strpos(v_txt, 'x') > 0 or strpos(v_txt, '×') > 0 or strpos(v_txt, '*') > 0 loop
    if (v_m[2] || '.' || coalesce(v_m[3], '0'))::numeric > 8 then
      return true;
    end if;
    v_tot := v_tot + (v_m[1]::int - 1) * (v_m[2] || '.' || coalesce(v_m[3], '0'))::numeric;
  end loop;

  -- A clock time said with hours: "od 22 h" (from 22 on) or "do 23 h" (until
  -- after 22) is the night; neither counts as hours of work.
  for v_m in select regexp_matches(v_txt, '\m(od|from|do|until|till|to|v|at)[[:space:]]+([0-9]{1,2})[[:space:]]*'
                                          '(?:h|hod)\.?(?![[:alpha:]])(?![[:space:]]*' || c_week || ')', 'g') loop
    v_a := v_m[2]::int;
    if v_a <= 24 and ((v_m[1] in ('od', 'from', 'v', 'at') and (v_a >= 22 or v_a < 5))
                      or (v_m[1] not in ('od', 'from', 'v', 'at') and (v_a >= 23 or v_a = 0))) then
      return true;
    end if;
  end loop;
  -- A start said as "ve 23 hodin", "v 5 h", "začátek ve 23", "start at 5": the
  -- night when it is 22 or later or before 6 (after "večer" or "odpoledne",
  -- 12 hours later). After "v", "ve" or "at" only with hours or a part of
  -- the day ("v 5 lidech" is no time).
  for v_m in select regexp_matches(v_txt, '\m(ve|v|at|zacatek(?:[[:space:]]+ve?)?|nastup(?:[[:space:]]+ve?)?'
                                          '|starts?(?:[[:space:]]+at)?|starting(?:[[:space:]]+at)?)[[:space:]]+([0-9]{1,2})'
                                          '[[:space:]]*(h|hod|hodin|hodiny|hodinu)?\.?[[:space:]]*(' || c_part || ')?'
                                          '(?![[:alpha:]0-9:.,])', 'g') loop
    v_a := v_m[2]::int;
    if v_a <= 24 and (v_m[3] is not null or v_m[4] is not null or v_m[1] not in ('v', 've', 'at')) then
      if v_m[4] in ('vecer', 'odpoledne') and v_a < 12 then
        v_a := v_a + 12;
      end if;
      if v_a >= 22 or v_a < 6 then
        return true;
      end if;
    end if;
  end loop;
  v_sum := regexp_replace(v_txt, '\m(od|from|do|until|till|to|v|at)[[:space:]]+([0-9]{1,2})[[:space:]]*'
                                 '(?:h|hod)\.?(?![[:alpha:]])(?![[:space:]]*' || c_week || ')', ' ', 'g');
  v_sum := regexp_replace(v_sum, '\m(?:v|ve|at|zacatek|nastup)[[:space:]]+[0-9]{1,2}[[:space:]]*(?:hodin|hodiny|hodinu)'
                                 '(?![[:alpha:]])(?![[:space:]]*' || c_week || ')', ' ', 'g');
  -- All the hours named, added up.
  select v_tot + coalesce(sum((m[1] || '.' || coalesce(m[2], '0'))::numeric), 0) into v_tot
    from regexp_matches(v_sum, '(?:^|[^0-9.,:[:alpha:]])' || c_num || '[[:space:]]*' || c_unit || '(?![[:alpha:]])', 'g') m;
  if v_tot > 40 then
    return true;
  end if;

  -- A day's length times the days in a week, over 40. The days: "6 dní v
  -- týdnu", "6x týdně", "6 days a week" ...
  select max(m[1]::int) into v_days
    from regexp_matches(v_txt, '\m([0-9]{1,2})[[:space:]]*[-–—]?[[:space:]]*(?:x|×|krat|dn[[:alpha:]]*|den|days?|times)\.?'
                               '[[:space:]]*(?:(?:v|ve|za|na|a|per|each|in[[:space:]]+a|/)[[:space:]]*)?'
                               '(?:tydnu|tydne|tydenne|tyden|week|weekly)\M', 'g') m
   where strpos(v_txt, 'tyd') > 0 or strpos(v_txt, 'week') > 0;
  -- ... a span of weekdays ("po-so", "pondělí až neděle", "Mon-Sun") ...
  select greatest(v_days, max(((private.listing_weekday(m[2]) - private.listing_weekday(m[1]) + 7) % 7) + 1))
    into v_days
    from regexp_matches(v_txt, '\m(pondeli|po|utery|ut|streda|st|ctvrtek|ct|patek|pa|sobota|so|nedele|ne|monday|mon'
                               '|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)'
                               '\.?(?:[[:space:]]*[-–—][[:space:]]*|[[:space:]]+(?:az|do|to|through|thru|until|till)[[:space:]]+)'
                               '(pondeli|po|utery|ut|streda|st|ctvrtek|ct|patek|pa|sobota|so|nedele|ne|monday|mon'
                               '|tuesday|tues|tue|wednesday|wed|thursday|thurs|thur|thu|friday|fri|saturday|sat|sunday|sun)'
                               '\M', 'g') m;
  -- ... else every day ("každý den", "i o víkendech", "denně" not next to
  -- hours: "8 hodin denně" is a day's length).
  if v_days is null
     and (strpos(v_txt, 'kazd') > 0 or strpos(v_txt, 'every') > 0 or strpos(v_txt, 'denne') > 0
          or strpos(v_txt, 'daily') > 0 or strpos(v_txt, 'tyden') > 0 or strpos(v_txt, 'week') > 0
          or strpos(v_txt, 'vikend') > 0) then
    v_seven := regexp_replace(v_txt, c_num || '[[:space:]]*[-–—]?[[:space:]]*' || c_unit || '\.?[[:space:]]*(?:denne|daily)', ' ', 'g');
    v_seven := regexp_replace(v_seven, '\m(?:denne|daily)[[:space:]:,=-]*(?:(?:po|max|asi|az|cca|up[[:space:]]+to|about|around)\.?'
                                       '[[:space:]]+){0,3}[0-9]', ' ', 'g');
    if v_seven ~ ('\m(?:kazdy[[:space:]]+den|kazdodenne|every[[:space:]]+(?:single[[:space:]]+)?day|denne|daily'
                  '|cely[[:space:]]+tyden|(?:the[[:space:]]+)?whole[[:space:]]+week|all[[:space:]]+week'
                  '|i[[:space:]]+o[[:space:]]+vikend[[:alpha:]]*|vcetne[[:space:]]+vikend[[:alpha:]]*'
                  '|including[[:space:]]+(?:the[[:space:]]+)?weekends?|weekends?[[:space:]]+included'
                  '|(?:and|plus)[[:space:]]+(?:the[[:space:]]+)?weekends?)\M') then
      v_days := 7;
    end if;
  end if;
  -- The day's length when no hours name a day or a shift but the days are
  -- named ("pondělí až neděle 7 hodin", "6x týdně 8 hodin"): the longest
  -- amount up to 12 hours that isn't a week's or a total ("celkem 20 h").
  if v_daily is null and v_days is not null then
    select max((m[1] || '.' || coalesce(m[2], '0'))::numeric) into v_daily
      from regexp_matches(regexp_replace(v_sum, '\m(?:celkem|dohromady|souhrnne|total|altogether|overall|in[[:space:]]+all)'
                                                '[[:space:]:,=-]*(?:(?:asi|cca|max|about|around|up[[:space:]]+to)\.?[[:space:]]+){0,2}'
                                                '[0-9]{1,3}(?:[.,][0-9]{1,2})?', ' ', 'g'),
                          '(?:^|[^0-9.,:[:alpha:]])' || c_num || '[[:space:]]*' || c_unit || '(?![[:alpha:]])'
                          '(?!\.?[[:space:]]*(?:(?:za|na|a|per|each|every|in[[:space:]]+a|/)[[:space:]]*)?' || c_week || ')', 'g') m
     where (m[1] || '.' || coalesce(m[2], '0'))::numeric <= 12;
  end if;
  if v_daily * coalesce(v_days, 5) > 40 then
    return true;
  end if;

  -- Clock times and spans with minutes need a colon or a dot.
  if v_txt ~ '[0-9][:.][0-5][0-9]' then
    -- Clock times, with a colon or a dot; not an amount ("2.50 h", "5.50 Kč")
    -- nor a date ("23.12.", "1.12.2027").
    v_clk := regexp_replace(v_txt, '[0-9]+[.,][0-9]+[[:space:]]*(?:' || c_unit
                                   || '(?![[:alpha:]])|kc|czk|eur|€|\$|,-)', ' ', 'g');
    v_clk := regexp_replace(v_clk, '(^|[^0-9])[0-9]{1,2}\.(?:0?[1-9]|1[0-2])\.', '\1 ', 'g');
    for v_m in select regexp_matches(v_clk, '(?:^|[^0-9.,[:alpha:]])([0-9]{1,2})[:.]([0-5][0-9])(?![0-9])', 'g') loop
      v_a := v_m[1]::int * 60 + v_m[2]::int;
      if v_m[1]::int <= 24 and (v_a < 360 or v_a > 1320) then
        return true;
      end if;
    end loop;
    -- A clock time with minutes that starts the work at 22:00 or later or
    -- before 06:00 ("od 22:00", "from 5.30"), or ends it after 22:00 or at
    -- 06:00 or earlier ("do 6:00").
    for v_m in select regexp_matches(v_clk, '\m(od|from|v|at|do|until|till|to)[[:space:]]+([0-9]{1,2})[:.]([0-5][0-9])'
                                            '(?![0-9])', 'g') loop
      v_a := v_m[2]::int * 60 + v_m[3]::int;
      if v_m[2]::int <= 24 and ((v_m[1] in ('od', 'from', 'v', 'at') and (v_a >= 1320 or v_a < 360))
                                or (v_m[1] not in ('od', 'from', 'v', 'at') and (v_a > 1320 or v_a <= 360))) then
        return true;
      end if;
    end loop;
    -- Spans of clock times, at least one with minutes ("22:00-06:00",
    -- "22:00–6", "od 22:00 do 6:00", "from 8:00 to 20"): the night when the
    -- span starts at 22:00 or later or before 06:00, ends after 22:00 or
    -- wraps past midnight; a shift over 8 hours when it is longer.
    for v_m in select regexp_matches(v_clk, '(?:^|[^0-9:.,[:alpha:]])([0-9]{1,2})(?:[:.]([0-5][0-9]))?[[:space:]]*(?:h|hod)?\.?'
                                            '[[:space:]]*(?:[-–—]|do|to|until|till|az)[[:space:]]*'
                                            '([0-9]{1,2})(?:[:.]([0-5][0-9]))?(?![0-9])', 'g') loop
      if (v_m[2] is not null or v_m[4] is not null) and v_m[1]::int <= 24 and v_m[3]::int <= 24 then
        v_a := v_m[1]::int * 60 + coalesce(v_m[2], '0')::int;
        v_b := v_m[3]::int * 60 + coalesce(v_m[4], '0')::int;
        if v_a >= 1320 or v_a < 360 or v_b > 1320 or v_b <= v_a or v_b - v_a > 480 then
          return true;
        end if;
      end if;
    end loop;
  end if;
  -- Times with am or pm.
  if v_txt ~ '[0-9][[:space:]]*[ap]\.?m' then
    -- Spans of am/pm times, one side at least with am or pm ("8am-8pm", "8am
    -- to 8pm", "9-5pm", "10am-2"): over 8 hours, ending after 22:00, starting
    -- before 06:00 or wrapping past midnight.
    for v_m in select regexp_matches(v_txt, '(?:^|[^0-9[:alpha:]])([0-9]{1,2})(?:[:.]([0-5][0-9]))?[[:space:]]*'
                                            '(?:(a|p)\.?m\.?)?[[:space:]]*(?:[-–—]|\mto\M|\muntil\M|\mtill\M)[[:space:]]*'
                                            '([0-9]{1,2})(?:[:.]([0-5][0-9]))?[[:space:]]*(?:(a|p)\.?m\.?)?(?![[:alpha:]0-9])',
                                     'g') loop
      v_s1 := coalesce(v_m[3], v_m[6]);
      v_s2 := coalesce(v_m[6], v_m[3]);
      if v_s1 is null or v_m[1]::int not between 1 and 12 or v_m[4]::int not between 1 and 12 then
        continue;
      end if;
      v_a := (v_m[1]::int % 12 + case when v_s1 = 'p' then 12 else 0 end) * 60 + coalesce(v_m[2], '0')::int;
      v_b := (v_m[4]::int % 12 + case when v_s2 = 'p' then 12 else 0 end) * 60 + coalesce(v_m[5], '0')::int;
      -- "9-5pm" is 9am to 5pm; "10am-2" is 10am to 2pm.
      if v_m[3] is null and v_a > v_b and v_a >= 720 then
        v_a := v_a - 720;
      elsif v_m[6] is null and v_b <= v_a and v_b < 720 then
        v_b := v_b + 720;
      end if;
      if v_a < 360 or v_a >= 1320 or v_b > 1320 or v_b <= v_a or v_b - v_a > 480 then
        return true;
      end if;
    end loop;
    -- 10pm or later, before 6am.
    for v_m in select regexp_matches(v_txt, '(?:^|[^0-9[:alpha:]])([0-9]{1,2})(?:[:.]([0-5][0-9]))?[[:space:]]*'
                                            '(a|p)\.?m\.?(?![[:alpha:]])', 'g') loop
      v_a := v_m[1]::int;
      if v_a between 1 and 12 then
        v_a := (v_a % 12 + case when v_m[3] = 'p' then 12 else 0 end) * 60 + coalesce(v_m[2], '0')::int;
        if v_a < 360 or v_a >= 1320 then
          return true;
        end if;
      end if;
    end loop;
  end if;
  -- Spans of whole hours: a number, then a dash or words that become one
  -- below, then a number.
  if v_txt ~ '[0-9][^0-9]*(?:[-–—]|\m(?:az|to|do|until|till)\M)[[:space:]]*[0-9]' then
    -- Spans of whole hours ("22-06", "20-23", "23–4 h", "8-20", "od 22 do 6",
    -- "22 až 6", "od 11 večer do 6 ráno"); not an amount of hours a week or a
    -- month ("15-20 hodin týdně") nor a count ("2-3 lidi", "22-25 Kč", "1-2x").
    v_clk := regexp_replace(v_txt, '[0-9]{1,2}[[:space:]]*[-–—][[:space:]]*[0-9]{1,3}[[:space:]]*' || c_unit
                                   || '\.?[[:space:]]*(?:za[[:space:]]+|/[[:space:]]*|a[[:space:]]+|per[[:space:]]+)?'
                                   || c_week, ' ', 'g');
    -- "od 22 do 6", "from 8 to 20", "22 až 6", "9 to 5": read as "22 - 6".
    v_clk := regexp_replace(v_clk, '\m(?:od|from)[[:space:]]+([0-9]{1,2})((?:[[:space:]]*(?:h|hod|hodin|hodiny)\.?)?'
                                   '(?:[[:space:]]+' || c_part || ')?)[[:space:]]+(?:do|to|until|till)[[:space:]]+(?=[0-9])',
                            ' \1\2 - ', 'g');
    v_clk := regexp_replace(v_clk, '(^|[^0-9:.,[:alpha:]])([0-9]{1,2})((?:[[:space:]]*(?:h|hod|hodin|hodiny)\.?)?'
                                   '(?:[[:space:]]+' || c_part || ')?)[[:space:]]+(?:az|to)[[:space:]]+(?=[0-9])',
                            '\1\2\3 - ', 'g');
    for v_m in select regexp_matches(v_clk, '(?:^|[^0-9:.,[:alpha:]])([0-9]{1,2})[[:space:]]*(?:(?:h|hod|hodin|hodiny)\.?)?'
                                            '[[:space:]]*(' || c_part || ')?[[:space:]]*[-–—]'
                                            '[[:space:]]*([0-9]{1,2})(?![0-9:]|\.[0-9])[[:space:]]*'
                                            '([[:alpha:]]+|%|€|\$|,-)?(?:[[:space:]]+([[:alpha:]]+))?', 'g') loop
      v_a := v_m[1]::int;
      v_b := v_m[3]::int;
      if v_a > 24 or v_b > 24 or coalesce(v_m[4] ~ c_cnt, false) then
        continue;
      end if;
      v_unit := coalesce(v_m[4] = any (array['h', 'hod', 'hodin', 'hodina', 'hodiny', 'hodinu', 'hour', 'hours', 'hr', 'hrs']),
                          false);
      if v_m[2] in ('vecer', 'odpoledne') and v_a < 12 then
        v_a := v_a + 12;
      end if;
      -- "od 2 do 4 odpoledne": both in the afternoon.
      if (v_m[4] in ('vecer', 'odpoledne') or (v_unit and v_m[5] in ('vecer', 'odpoledne'))) and v_b < 12 then
        v_b := v_b + 12;
        if v_a < 12 and v_a + 12 < v_b then
          v_a := v_a + 12;
        end if;
      end if;
      -- "9-5", "10-2": the afternoon.
      if v_b < v_a and v_a < 12 then
        v_b := v_b + 12;
      end if;
      -- The night (starts at 22 or later, ends after 22, wraps past midnight),
      -- or over 8 hours ("8-20", "6-18", "9-18").
      if v_a >= 22 or v_b > 22 or v_b < v_a or v_b - v_a > 8 then
        return true;
      end if;
      -- Starts before 6 ("5-13", "směna 1-5."); not an amount of hours ("2-3
      -- hodiny") nor a small count of something else ("3-4 brigádníky").
      if v_a < 6 and v_b > v_a and not v_unit
         and (v_b >= 6 or v_m[4] is null or v_m[4] in ('vecer', 'odpoledne', 'rano', 'dopoledne')) then
        return true;
      end if;
    end loop;
  end if;
  return false;
end;
$$;

-- As in 20261220000000_age_rechecks.sql; the schedule details: a job for
-- people under 18 whose schedule details ask for more than they may work
-- (private.listing_flexible_youth_problem) is refused as times would be
-- (youth_hours, youth_hours_started), whatever the listing checks' switch
-- and whoever saves it; the details are compared too. Every kind of
-- schedule, not only a flexible one: the website and the desktop app show
-- the details next to the times. The title and the description are read the
-- same way (the website shows them first), and so are the skills (free
-- text the job page shows under "Skills"; the category and the place are
-- chosen from lists): a job for people under 18 whose title, description or
-- skills ask for night work, shifts over 8 hours or over 40 hours a week is
-- refused too. Each text is read only when it is new or changed, or the age
-- is (a new job, a changed minimum age), and the words only for a job open
-- to people under 18; the schedule details of an adults' job only on an
-- edit (someone under 18 may be at work on it), never on its insert.
create or replace function private.jobs_youth_hours()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_started boolean;
  v_age     boolean;
  v_times   boolean;
  v_youth   boolean := new.min_age is not null and new.min_age < 18;
begin
  -- A new job or a changed age: everything is read again.
  v_age := tg_op = 'INSERT' or new.min_age is distinct from old.min_age;
  -- The times: when the age or the schedule changed.
  v_times := v_age
             or (new.schedule_kind, new.start_date, new.end_date, new.weekdays, new.start_time, new.end_time)
                is distinct from
                (old.schedule_kind, old.start_date, old.end_date, old.weekdays, old.start_time, old.end_time);
  if not v_times and new.duration is not distinct from old.duration
     and (new.title, new.description, new.skills) is not distinct from (old.title, old.description, old.skills) then
    return new;
  end if;
  -- A job for people under 18 whose title, description or skills ask for more
  -- (only the youth_hours refusal: someone under 18 at work on an adults'
  -- job holds its times and details, not its words).
  if v_youth
     and (((v_age or new.title is distinct from old.title)
           and private.listing_flexible_youth_problem(new.title))
          or ((v_age or new.description is distinct from old.description)
              and private.listing_flexible_youth_problem(new.description))
          or ((v_age or new.skills is distinct from old.skills)
              and private.listing_flexible_youth_problem(new.skills))) then
    raise exception using errcode = '42501', hint = 'youth_hours',
      message = 'Work between 22:00 and 06:00, shifts over 8 hours and over 40 hours a week are only for '
                'people 18 or over on Gigvanta. Set the minimum age to 18, or change the times.';
  end if;
  -- Times within the limits (or none) and schedule details that didn't
  -- change, or an adults' new job, or details within the limits: nothing
  -- more to check.
  if not (v_times and private.outside_youth_hours(new.schedule_kind, new.start_date, new.end_date, new.weekdays,
                                                  new.start_time, new.end_time))
     and (not (v_age or new.duration is distinct from old.duration)
          or (tg_op = 'INSERT' and not v_youth)
          or not private.listing_flexible_youth_problem(new.duration)) then
    return new;
  end if;
  if v_youth then
    raise exception using errcode = '42501', hint = 'youth_hours',
      message = 'Work between 22:00 and 06:00, shifts over 8 hours and over 40 hours a week are only for '
                'people 18 or over on Gigvanta. Set the minimum age to 18, or change the times.';
  end if;
  if tg_op = 'UPDATE' then
    -- Wait for a start still being saved, and keep any from starting until
    -- this is saved, so the check reads the applications as they are.
    perform private.lock_job_applications(new.id);
    select exists (select 1 from public.applications a
                    where a.job_id = new.id and a.status = 'in_progress'
                      and private.worker_max_age(a.worker_id) < 18)
      into v_started;
    if v_started then
      raise exception using errcode = '42501', hint = 'youth_hours_started',
        message = 'Someone under 18 is working on this job, so it can''t ask for work between 22:00 and 06:00, '
                  'shifts over 8 hours or over 40 hours a week. Change the times, or confirm completion first.';
    end if;
  end if;
  return new;
end;
$$;

-- As in 20261229000000_listing_quality.sql; a flexible job for adults whose
-- schedule details start with more hours than adult_week_hours is
-- job_schedule_unrealistic too.
create or replace function private.listing_schedule_problem(p_kind text, p_start date, p_end date,
                                                            p_weekdays smallint[], p_start_time time,
                                                            p_end_time time, p_duration text, p_min_age int,
                                                            p_adult_week_hours int)
returns text
language plpgsql immutable security definer
set search_path = ''
as $$
begin
  if p_kind is null then
    return 'job_schedule_incomplete';
  elsif p_kind = 'flexible' then
    if private.listing_chars(p_duration) = 0 then
      return 'job_schedule_incomplete';
    end if;
    if coalesce(p_min_age, 15) >= 18
       and coalesce(private.listing_flexible_raw_minutes(p_duration), 0) > p_adult_week_hours * 60 then
      return 'job_schedule_unrealistic';
    end if;
    return null;
  end if;
  if p_start_time is null or p_end_time is null
     or (p_kind in ('once', 'dates') and p_start is null)
     or (p_kind = 'dates' and p_end is null)
     or (p_kind = 'weekly' and coalesce(cardinality(p_weekdays), 0) = 0) then
    return 'job_schedule_incomplete';
  end if;
  if coalesce(p_min_age, 15) >= 18
     and coalesce(private.schedule_week_minutes(p_kind, p_start, p_end, p_weekdays, p_start_time, p_end_time), 0)
         > p_adult_week_hours * 60 then
    return 'job_schedule_unrealistic';
  end if;
  return null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. A restricted moderator is no moderator
-- -----------------------------------------------------------------------------

-- As in 20261228000700_existence_and_ratings.sql; not while the account has
-- any open restriction (private.is_restricted), one that only reports made
-- too: the minors' rules already treat that account as unsafe for anyone
-- under 18, and nothing a moderator does is safe to leave to it. Three
-- throwaway reports can take a moderator's rights away until a moderator or
-- an admin looks at them (mod_report_queue: another moderator's restore
-- lifts the restriction, mod_resolve_report); an admin stays an admin.
create or replace function private.is_moderator(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null
     and (exists (select 1 from public.admins a where a.user_id = p)
          or (exists (select 1 from public.moderators m where m.user_id = p)
              and exists (select 1 from public.private_details d where d.user_id = p and d.birth_year is not null)
              and not private.is_suspended(p)
              and not private.possibly_minor(p)
              and not private.is_restricted(p)));
$$;

-- -----------------------------------------------------------------------------
-- 9. Grants
-- -----------------------------------------------------------------------------

revoke all on function private.is_moderator(uuid) from public, anon, authenticated;
-- Storage policies (a signed-in moderator reading ID documents) call it.
grant execute on function private.is_moderator(uuid) to authenticated, service_role;

revoke all on function private.applications_after() from public, anon, authenticated;
revoke all on function private.applications_shortlist_notice() from public, anon, authenticated;
revoke all on function private.jobs_after_update() from public, anon, authenticated;
revoke all on function private.jobs_before_delete() from public, anon, authenticated;
revoke all on function private.tell_job_hidden(uuid) from public, anon, authenticated;
revoke all on function private.private_details_age_rules() from public, anon, authenticated;
revoke all on function private.reviews_after_insert() from public, anon, authenticated;
revoke all on function private.email_items_for(uuid, uuid[]) from public, anon, authenticated;
revoke all on function private.listing_text_chars(text) from public, anon, authenticated;
revoke all on function private.jobs_review_hold() from public, anon, authenticated;
revoke all on function private.listing_hold_limits(uuid, uuid, boolean, boolean) from public, anon, authenticated;
-- jobs_review_hold runs as the client's role.
grant execute on function private.listing_hold_limits(uuid, uuid, boolean, boolean) to authenticated;
revoke all on function private.listing_ever_approved(uuid) from public, anon, authenticated;
grant execute on function private.listing_ever_approved(uuid) to authenticated;
revoke all on function private.listing_flexible_raw_minutes(text) from public, anon, authenticated;
revoke all on function private.listing_flexible_youth_problem(text) from public, anon, authenticated;
revoke all on function private.listing_weekday(text) from public, anon, authenticated;
revoke all on function private.jobs_youth_hours() from public, anon, authenticated;
revoke all on function private.listing_schedule_problem(text, date, date, smallint[], time, time, text, int, int)
  from public, anon, authenticated;
revoke all on function private.listing_text_problem(text, text) from public, anon, authenticated;
revoke all on function private.listing_run_days(date, date, smallint[]) from public, anon, authenticated;
revoke all on function private.listing_fixed_min(text, date, date, time, time, date, text, smallint[])
  from public, anon, authenticated;
revoke all on function private.listing_fixed_min(text, date, date, time, time, date, text)
  from public, anon, authenticated;
revoke all on function private.listing_pay_problem(text, numeric, text, date, date, date, numeric, numeric, time, time,
                                                   text, smallint[])
  from public, anon, authenticated;
revoke all on function private.listing_pay_problem(text, numeric, text, date, date, date, numeric, numeric, time, time,
                                                   text)
  from public, anon, authenticated;
revoke all on function private.listing_problem(public.jobs, public.jobs) from public, anon, authenticated;
grant execute on function private.listing_problem(public.jobs, public.jobs) to authenticated;
revoke all on function private.support_from_new_account(uuid, timestamptz) from public, anon, authenticated;
revoke all on function public.mod_support_queue(text, int) from public, anon, authenticated;
grant execute on function public.mod_support_queue(text, int) to authenticated;
revoke all on function public.submit_support_request(text, text, text, text, text, text) from public;
grant execute on function public.submit_support_request(text, text, text, text, text, text) to anon, authenticated;
-- jobs_review_hold runs as the client's role.
revoke all on function private.listing_counts_for_trust(public.jobs) from public, anon, authenticated;
grant execute on function private.listing_counts_for_trust(public.jobs) to authenticated;
revoke all on function private.employer_trusted(uuid) from public, anon, authenticated;
grant execute on function private.employer_trusted(uuid) to authenticated;
revoke all on function private.listing_reheld(uuid, uuid) from public, anon, authenticated;
grant execute on function private.listing_reheld(uuid, uuid) to authenticated;
revoke all on function public.my_listing_change_rechecked(uuid) from public, anon, authenticated;
grant execute on function public.my_listing_change_rechecked(uuid) to authenticated;
revoke all on function private.listing_words_kept(text[], text[], int) from public, anon, authenticated;
revoke all on function private.listing_words(text) from public, anon, authenticated;
revoke all on function private.listing_material_change(public.jobs) from public, anon, authenticated;
grant execute on function private.listing_material_change(public.jobs) to authenticated;
revoke all on function private.listing_schedule_text(public.jobs, text) from public, anon, authenticated;
revoke all on function private.listing_date_text(date, text) from public, anon, authenticated;
revoke all on function private.listing_range_text(date, date, text) from public, anon, authenticated;
revoke all on function private.listing_youth_free_text(public.jobs) from public, anon, authenticated;
revoke all on function private.listing_youth_review(public.jobs) from public, anon, authenticated;
grant execute on function private.listing_youth_review(public.jobs) to authenticated;
-- private.jobs_review_hold runs as the client and asks whether the employer
-- confirmed being 18 or over (their own account).
grant execute on function private.employer_unconfirmed(uuid) to authenticated;
revoke all on function public.mod_listing_queue() from public, anon, authenticated;
grant execute on function public.mod_listing_queue() to authenticated;
revoke all on function public.mod_decide_listing(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.mod_decide_listing(uuid, text, text, text) to authenticated;

-- -----------------------------------------------------------------------------
-- 12. A deleted account takes its listing reviews and support requests along
-- -----------------------------------------------------------------------------

-- Before an account is deleted (rpc/delete_my_account, or by staff): the
-- listing review rows of the employer's jobs (private.job_reviews: the
-- title and the moderator's reason, often quoting the listing) are deleted,
-- except a reported job's, which stay like the reported job itself
-- (private.retained_records) and lose their text after a year
-- (private.support_bot_run). The support requests the account sent signed
-- in are deleted (their replies with them), and those sent signed out from
-- the account's email address, except a safety request nobody has marked
-- done: it stays without the account (support_requests.user_id, on delete
-- set null), for admins only (private.support_visible), so deleting an
-- account, in a panic or because someone pushed for it, never wipes an
-- abuse report no one has read. It goes a year after it is marked done
-- (private.support_bot_run). The log of what staff did
-- (private.support_actions) holds no text and stays.
create or replace function private.account_delete_reviews_and_support()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  delete from private.job_reviews r
   where r.employer_id = old.id
     and not exists (select 1 from public.reports x where x.target_kind = 'job' and x.target_id = r.job_id);
  delete from private.support_requests q
   where q.user_id = old.id and not (q.topic = 'safety' and q.state = 'new');
  if old.email is not null then
    delete from private.support_requests q
     where q.user_id is null and q.email is not null and lower(btrim(q.email)) = lower(btrim(old.email))
       and not (q.topic = 'safety' and q.state = 'new');
  end if;
  return old;
end;
$$;

revoke all on function private.account_delete_reviews_and_support() from public, anon, authenticated;

drop trigger if exists account_delete_reviews_and_support on auth.users;
create trigger account_delete_reviews_and_support before delete on auth.users
  for each row execute function private.account_delete_reviews_and_support();

-- -----------------------------------------------------------------------------
-- 13. Reports: not for a moderator too close to the people involved
-- -----------------------------------------------------------------------------

-- Whether moderator p_me is too close (private.mod_conflict) to anyone in the
-- open reports about one item: its owner (p_account), the person a review is
-- about (p_about), or anyone who reported it.
create or replace function private.report_conflict(p_me uuid, p_kind text, p_target uuid, p_account uuid,
                                                   p_about uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.mod_conflict(p_me, p_account)
      or private.mod_conflict(p_me, p_about)
      or exists (select 1 from public.reports r
                  where r.target_kind = p_kind and r.target_id = p_target
                    and r.resolution is null and not r.own and r.reporter_id is not null
                    and private.mod_conflict(p_me, r.reporter_id));
$$;

revoke all on function private.report_conflict(uuid, text, uuid, uuid, uuid) from public, anon, authenticated;

-- As in 20261228000000_staff_checks.sql; not for a moderator too close to the
-- people involved: a moderator's queue also leaves out an item whose owner,
-- whose review subject or any of whose open reporters has blocked them or
-- been blocked by them, reported them or been reported by them, or deals
-- with them (private.report_conflict, private.mod_conflict), as the listing,
-- verification and support paths do. An admin's keeps them.
create or replace function public.mod_report_queue()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(q) || jsonb_build_object('own_case', coalesce(q.account_id = v_me, false)
                                                                   or coalesce(q.about_id = v_me, false))
                     order by q.last_reported desc, q.target_kind, q.target_id)
      from (select * from public.moderation_queue mq
             where private.is_admin(v_me)
                or not (coalesce(mq.account_id = v_me, false) or coalesce(mq.about_id = v_me, false)
                        or private.report_conflict(v_me, mq.target_kind, mq.target_id, mq.account_id, mq.about_id))
             order by mq.last_reported desc, mq.target_kind, mq.target_id
             limit 500) q), '[]'::jsonb);
end;
$$;

-- As in 20261224200000_review_safety.sql; not for a moderator too close to the
-- people involved (private.report_conflict: the owner, the person a review is
-- about, or an open reporter): own_case, as the queue leaves it out. An
-- admin decides it.
create or replace function public.mod_resolve_report(p_target_kind text, p_target_id uuid, p_decision text,
                                                     p_note text default null)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me   uuid := auth.uid();
  v_note text := nullif(btrim(p_note), '');
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_decision is null or p_decision not in ('restore', 'uphold') then
    raise exception 'decision must be restore or uphold' using errcode = '22023';
  end if;
  if p_target_kind is null or p_target_kind not in ('job', 'post', 'comment', 'user', 'message', 'review') then
    raise exception 'unknown target kind %', p_target_kind using errcode = '22023';
  end if;
  if p_target_id is null then
    raise exception 'target is missing' using errcode = '22023';
  end if;
  if v_note is not null and char_length(v_note) > 2000 then
    raise exception 'the note is too long' using errcode = '22001';
  end if;
  if private.report_target_owner(p_target_kind, p_target_id) = v_me
     or private.reported_account(p_target_kind, p_target_id) = v_me
     or (p_target_kind = 'review' and private.review_subject(p_target_id) = v_me) then
    raise exception 'moderators can''t decide reports about their own content or account'
      using errcode = '42501', hint = 'own_case';
  end if;
  if not private.is_admin(v_me)
     and private.report_conflict(v_me, p_target_kind, p_target_id,
                                 coalesce(private.report_target_owner(p_target_kind, p_target_id),
                                          private.reported_account(p_target_kind, p_target_id)),
                                 case when p_target_kind = 'review' then private.review_subject(p_target_id) end) then
    raise exception 'another moderator decides this report' using errcode = '42501', hint = 'own_case';
  end if;

  perform public.moderation_resolve(p_target_kind, p_target_id, p_decision, v_note);

  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note)
  values (v_me, 'report', p_target_kind, p_target_id, p_decision, v_note);
end;
$$;

revoke all on function public.mod_report_queue(), public.mod_resolve_report(text, uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.mod_report_queue(), public.mod_resolve_report(text, uuid, text, text)
  to authenticated;

-- -----------------------------------------------------------------------------
-- 14. Applicants keep a job while it is held again
-- -----------------------------------------------------------------------------

-- The caller's jobs they applied to (any status of the application: waiting,
-- hired, at work, done, turned down or withdrawn) that aren't approved now
-- (held for review again after an edit, or declined), which policy
-- jobs_select_auth
-- (20261229000500_review_hold_fixes.sql) no longer lets them read: as they
-- were last approved (private.job_approved: a moderator's copy, or the
-- version that was public when a change sent a trusted employer's job back,
-- private.listing_keep_shown), so words nobody has checked yet don't reach
-- them, with the job's own status now. A job with neither comes as it is,
-- except to someone who may be under 18, who gets no title or description
-- of it (approved_copy says which). Not when either has blocked the other
-- (as the policy). The website keeps the job page, Message, Something went
-- wrong and Leave review on these, so an employer's edit can't take them
-- away from anyone who applied.
create or replace function public.my_application_jobs()
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', j.id, 'employer_id', j.employer_id, 'status', j.status, 'review_state', j.review_state,
           'created_at', j.created_at, 'listed_at', j.listed_at, 'under_review', true,
           'approved_copy', v.id is not null,
           'title', case when v.id is not null then v.title
                         when not private.possibly_minor((select auth.uid())) then j.title end,
           'description', case when v.id is not null then v.description
                               when not private.possibly_minor((select auth.uid())) then j.description end,
           'category', coalesce(v.category, j.category), 'location', coalesce(v.location, j.location),
           'remote', coalesce(v.remote, j.remote),
           'payment_type', coalesce(v.payment_type, j.payment_type), 'payment', coalesce(v.payment, j.payment),
           'min_age', coalesce(v.min_age, j.min_age),
           'experience_level', coalesce(v.experience_level, j.experience_level),
           'duration', case when v.id is not null then v.duration
                            when not private.possibly_minor((select auth.uid())) then j.duration end,
           'duration_kind', coalesce(v.duration_kind, j.duration_kind),
           'schedule_kind', case when v.id is not null then v.schedule_kind else j.schedule_kind end,
           'start_date', case when v.id is not null then v.start_date else j.start_date end,
           'end_date', case when v.id is not null then v.end_date else j.end_date end,
           'weekdays', case when v.id is not null then v.weekdays else j.weekdays end,
           'start_time', case when v.id is not null then v.start_time else j.start_time end,
           'end_time', case when v.id is not null then v.end_time else j.end_time end)
         order by j.created_at desc, j.id), '[]'::jsonb)
    from public.applications a
    join public.jobs j on j.id = a.job_id
    left join lateral (select (jsonb_populate_record(null::public.jobs, ja.listing)).*
                         from private.job_approved ja where ja.job_id = j.id) v on true
   where a.worker_id = (select auth.uid())
     and j.review_state <> 'approved'
     and not public.is_blocked((select auth.uid()), j.employer_id);
$$;

revoke all on function public.my_application_jobs() from public, anon, authenticated;
grant execute on function public.my_application_jobs() to authenticated;

-- As in 20261229000500_review_hold_fixes.sql; an application keeps a job for
-- adults (min_age 18) readable only to someone whose age lets them see it
-- (public.viewer_max_age, as Find work counts it): a teen who applied while
-- it was open to people under 18 never reads the words it has for adults
-- now. A job open to people under 18 stays readable to its applicants, as
-- before (every change to its words waits for a moderator first).
drop policy if exists jobs_select_auth on public.jobs;
create policy jobs_select_auth on public.jobs
  for select to authenticated using (
    employer_id = (select auth.uid())
    or (not public.is_blocked((select auth.uid()), employer_id)
        and review_state = 'approved'
        and ((status = 'open' and not hidden and min_age <= (select public.viewer_max_age()))
             or (private.has_applied(id) and (min_age < 18 or min_age <= (select public.viewer_max_age()))))));


-- As in 20261223000000_admin_followups.sql; the admin's change also goes
-- into the job's last approved copy (private.job_approved), so a later
-- change by the employer that sends the job back to review never shows its
-- applicants the words the admin removed.
create or replace function public.admin_update_job(p_job uuid, p_patch jsonb, p_reason text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  -- The fields an employer's own save writes, and only those. Never add
  -- employer_id, hidden or id: jobs_guard (employer_id can't change, hidden
  -- is the moderators') and row_key_fixed (ids never change) only check a
  -- client's write, by current_user, and inside this security-definer
  -- function current_user is the owner, so they let anything through here.
  c_fields constant text[] := array['title', 'description', 'category', 'location', 'payment_type', 'payment',
    'duration', 'duration_kind', 'experience_level', 'remote', 'skills', 'min_age', 'schedule_kind', 'start_date',
    'end_date', 'weekdays', 'start_time', 'end_time', 'status'];
  v_me      uuid := private.admin_caller();
  v_reason  text := private.admin_reason(p_reason);
  v_keys    text[];
  v_changed text[];
  v_old     public.jobs;
  v_new     public.jobs;
begin
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' or p_patch = '{}'::jsonb then
    raise exception 'the changes must be an object of job fields' using errcode = '22023', hint = 'bad_patch';
  end if;
  select array_agg(k order by k) into v_keys from jsonb_object_keys(p_patch) k;
  if not v_keys <@ c_fields then
    raise exception 'only these fields can be changed: %', array_to_string(c_fields, ', ')
      using errcode = '22023', hint = 'bad_patch';
  end if;
  if p_patch ? 'status' and coalesce(p_patch ->> 'status', '') not in ('open', 'closed') then
    raise exception 'the status can only be open or closed' using errcode = '22023', hint = 'bad_patch';
  end if;

  select * into v_old from public.jobs j where j.id = p_job for update;
  if not found then
    raise exception 'there is no such job' using errcode = 'PT404', hint = 'not_found';
  end if;
  if v_old.employer_id = v_me then
    raise exception 'admins edit their own jobs in My jobs' using errcode = '42501', hint = 'own_case';
  end if;
  if v_old.status = 'draft' then
    raise exception 'a draft is its employer''s until it is published' using errcode = '42501', hint = 'draft_job';
  end if;

  v_new := jsonb_populate_record(v_old, p_patch);
  select coalesce(array_agg(k order by k), '{}') into v_changed
    from unnest(v_keys) k
   where to_jsonb(v_new) -> k is distinct from to_jsonb(v_old) -> k;
  if cardinality(v_changed) = 0 then
    return to_jsonb(v_old);
  end if;

  execute format('update public.jobs j set %s from jsonb_populate_record(null::public.jobs, $1) r '
                 'where j.id = $2 returning j.*',
                 (select string_agg(format('%I = r.%I', k, k), ', ') from unnest(v_changed) k))
     using p_patch, p_job
      into v_new;
  -- The job's last approved copy (private.job_approved) takes the same
  -- changes: its applicants are shown that copy while a later change waits
  -- for a moderator (public.my_application_jobs), and a small fix is
  -- measured against it (private.listing_material_change), so words an
  -- admin took out never come back through it.
  update private.job_approved ja
     set listing = ja.listing || (select jsonb_object_agg(k, to_jsonb(v_new) -> k) from unnest(v_changed) k),
         at = now()
   where ja.job_id = p_job;

  perform private.notify(v_new.employer_id, 'moderation', 'Job edited by a moderator',
                         format('A Gigvanta moderator edited your job "%s".', v_new.title)
                           || private.admin_reason_text(v_reason),
                         v_new.id);
  perform private.admin_log(v_me, 'job', v_new.id, 'edit', v_reason,
                            jsonb_build_object('fields', to_jsonb(v_changed), 'title', v_new.title));
  return to_jsonb(v_new);
end;
$$;

-- -----------------------------------------------------------------------------
-- 15. An employer who may be under 18 has nothing waiting for review
-- -----------------------------------------------------------------------------

-- Takes every listing of p_employer that waits for review (review_state
-- 'pending', open or a draft) out of the queue when the account hasn't
-- confirmed being 18 or over (private.employer_unconfirmed: no year of
-- birth, or one that says they may be under 18): declined at once with a
-- fixed reason, and the employer told in fixed words. No moderator writes
-- anything to them, nor decides (no private.job_reviews row: nobody did);
-- a moderator or an admin can't approve such a listing (mod_decide_listing,
-- not_pending), and a change that would send it back is refused
-- (adult_unconfirmed, private.jobs_review_hold). Returns how many.
-- As in 20261229000600_review_followups.sql; also takes the employer's
-- approved open listings off Gigvanta the same way (declined with the same
-- fixed reason), so nobody new applies to a job of someone who may be under
-- 18; its applicants keep the copy they applied to
-- (private.listing_keep_shown), and no application is accepted or started
-- on it (private.applications_guard_review).
-- As in 20261229000600_review_followups.sql; the approved open listings are
-- taken down only when the year of birth says the employer may be under 18
-- (private.possibly_minor), with their own fixed words ("taken off
-- Gigvanta": they were never in review). An employer with no year of birth
-- keeps their open jobs, as main's rule for them says
-- (20261224100000_minor_privacy.sql): they reopen none, hire nobody and
-- contact nobody under 18 until they confirm one; only what waits for
-- review is taken out of it.
create or replace function private.withdraw_unconfirmed_listings(p_employer uuid)
returns int
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  c_reason constant text := 'Employers on Gigvanta must be 18 or over, so this listing was taken out of review.';
  c_down   constant text := 'Employers on Gigvanta must be 18 or over, so this listing was taken off Gigvanta.';
  v_minor  boolean;
  v_job    public.jobs;
  v_n      int := 0;
begin
  if p_employer is null or not private.employer_unconfirmed(p_employer) then
    return 0;
  end if;
  v_minor := private.possibly_minor(p_employer);
  for v_job in
    select * from public.jobs j
     where j.employer_id = p_employer
       and (j.review_state = 'pending' or (v_minor and j.review_state = 'approved' and j.status = 'open'))
     order by j.created_at, j.id
     for update
  loop
    if v_job.review_state = 'approved' then
      perform private.listing_keep_shown(v_job);
      update public.jobs j set review_state = 'declined', review_reason = c_down where j.id = v_job.id;
      perform private.notify(p_employer, 'listing_review', 'Listing taken off Gigvanta', c_down, v_job.id);
    else
      update public.jobs j set review_state = 'declined', review_reason = c_reason where j.id = v_job.id;
      perform private.notify(p_employer, 'listing_review', 'Listing not approved', c_reason, v_job.id);
    end if;
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- After a year of birth is saved (private_details) or the oldest year given
-- changes (private.birth_year_floor, which private.may_be_minor reads): on a
-- new row, or when the year really changes (a save of the same year, as the
-- desktop app's first push of a profile sends, changes nothing).
create or replace function private.withdraw_unconfirmed_listings_after()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  perform private.withdraw_unconfirmed_listings(new.user_id);
  return null;
end;
$$;

revoke all on function private.withdraw_unconfirmed_listings(uuid) from public, anon, authenticated;
revoke all on function private.withdraw_unconfirmed_listings_after() from public, anon, authenticated;

drop trigger if exists private_details_withdraw_listings on public.private_details;
drop trigger if exists private_details_withdraw_listings_new on public.private_details;
create trigger private_details_withdraw_listings_new after insert on public.private_details
  for each row execute function private.withdraw_unconfirmed_listings_after();
create trigger private_details_withdraw_listings after update of birth_year on public.private_details
  for each row when (old.birth_year is distinct from new.birth_year)
  execute function private.withdraw_unconfirmed_listings_after();
drop trigger if exists birth_year_floor_withdraw_listings on private.birth_year_floor;
drop trigger if exists birth_year_floor_withdraw_listings_new on private.birth_year_floor;
create trigger birth_year_floor_withdraw_listings_new after insert on private.birth_year_floor
  for each row execute function private.withdraw_unconfirmed_listings_after();
create trigger birth_year_floor_withdraw_listings after update of birth_year on private.birth_year_floor
  for each row when (old.birth_year is distinct from new.birth_year)
  execute function private.withdraw_unconfirmed_listings_after();

-- Listings that already wait from such an employer (a stack that ran an
-- earlier version of this file).
select private.withdraw_unconfirmed_listings(p.id)
  from public.profiles p
 where p.role = 'employer'
   and exists (select 1 from public.jobs j where j.employer_id = p.id and j.review_state = 'pending');

notify pgrst, 'reload schema';
