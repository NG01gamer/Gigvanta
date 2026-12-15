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
--    anyone else's. Brand-new accounts send at most
--    support_settings.new_safety_per_hour safety requests an hour from one
--    network address (default 20; hint support_busy, as for signed-out
--    senders); an account that may be under 18, or that has an
--    application, a chat or a report, is never refused.
--    (public.mod_support_queue, public.submit_support_request)
-- 5. Trust counts only listings that were public: a draft from before the
--    review (review_state 'approved' by the column's default) doesn't make
--    its employer trusted. When a moderator's approval makes the employer
--    trusted, the employer's other open listings waiting for review (never
--    declined) go live too, each logged and noticed like the first.
--    (private.employer_trusted, private.listing_reheld,
--    public.mod_decide_listing)
--    An approved listing changed before its employer is trusted goes back to
--    the queue only on more than a small fix, measured against what the
--    moderator approved (private.job_approved): the schedule and its
--    details, the age, the place or a lower pay, more than 3 words added or
--    removed, or an added word that isn't plain letters or names a way to
--    get in touch. Fixing a typo keeps it live. (private.listing_words,
--    private.listing_material_change, private.jobs_review_hold)
--    A job for people under 18 whose schedule details are the employer's
--    own words (any for a flexible job or one without a schedule, else other
--    than the generated text) waits for a
--    moderator whoever posts it while the review is on, and again when its
--    details, schedule or age change; the queue marks it (`youth_details`).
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
--    counts too. A job for people under 18 whose title or description asks
--    for such hours is refused the same way (youth_hours).
--    (private.listing_flexible_raw_minutes,
--    private.listing_flexible_youth_problem, private.jobs_youth_hours,
--    private.listing_schedule_problem)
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
-- private.listing_schedule_problem (20261229000000_listing_quality.sql).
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
-- isn't approved.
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
-- from brand-new accounts come after the others, newest first.
create or replace function public.mod_support_queue(p_state text default 'new')
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_state text := case when p_state = 'done' then 'done' else 'new' end;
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
             -- A signed-out sender's address, to answer from staff's own mail.
             'email', case when r.user_id is null then r.email end,
             'signed_in', r.bot_state = 'signed_in',
             'replies', coalesce((select jsonb_agg(jsonb_build_object('body', x.body, 'created_at', x.created_at,
                                                                      'staff_name', sp.display_name)
                                                   order by x.created_at, x.id)
                                    from private.support_replies x
                                    left join public.profiles sp on sp.id = x.staff_id
                                   where x.request_id = r.id), '[]'::jsonb))
             order by r.rank, r.tier, r.sort_key, r.id)
      from (select s.*
              from (select q.*,
                           case when v_state = 'new'
                                then case q.topic when 'safety' then 0 when 'privacy' then 1 else 2 end
                                else 0 end as rank,
                           t.tier,
                           case when v_state = 'done'
                                then -extract(epoch from coalesce(q.done_at, q.created_at))
                                when t.tier = 1 then -extract(epoch from q.created_at)
                                else extract(epoch from q.created_at) end as sort_key
                      from private.support_requests q
                      cross join lateral (
                        select case when v_state = 'new' and private.support_from_new_account(q.user_id, q.created_at)
                                    then 1 else 0 end as tier) t
                     where q.state = v_state
                       and private.support_visible(v_me, q.topic, q.user_id, q.bot_state)) s
             order by s.rank, s.tier, s.sort_key, s.id
             limit 200) r
      left join public.profiles p on p.id = r.user_id), '[]'::jsonb);
end;
$$;

-- As in 20261229000400_listing_support_checks.sql; brand-new accounts send
-- at most new_safety_per_hour safety requests an hour from one network
-- address, unless the account may be under 18 or already deals with people
-- here (an application, a chat or a report).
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
    -- a count shared by everyone. Someone who may be under 18, or who already
    -- deals with people here (an application, a chat or a report), is never
    -- refused: the queue puts new accounts' requests after the others.
    if p_topic = 'safety' and private.support_from_new_account(v_me, now()) then
      v_ip := private.support_client_ip();
      v_ip_h := case when v_ip is not null
                     then encode(extensions.hmac(convert_to(v_ip, 'UTF8'), v_set.ip_key, 'sha256'), 'hex') end;
      if v_ip_h is not null
         and not private.possibly_minor(v_me)
         and not exists (select 1 from public.applications a
                          where a.worker_id = v_me
                             or a.job_id in (select j.id from public.jobs j where j.employer_id = v_me))
         and not exists (select 1 from public.conversations c where v_me in (c.user_a, c.user_b))
         and not exists (select 1 from public.reports r where r.reporter_id = v_me) then
        -- One request per address at a time, so the count holds.
        perform pg_advisory_xact_lock(hashtextextended('gigvanta:support:new-safety:' || v_ip_h, 0));
        if (select count(*) from private.support_requests q
             where q.topic = 'safety' and q.user_id is not null and q.ip_hash = v_ip_h
               and q.created_at > clock_timestamp() - interval '1 hour'
               and private.support_from_new_account(q.user_id, q.created_at)) >= v_set.new_safety_per_hour then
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

-- Whether an approved job changed in more than a small fix since a moderator
-- approved it: anything but the title, the description and a raised pay
-- (the schedule and its details, the age, the place, ...), a lower pay, or
-- in the title and description together more than 3 words added or 3
-- removed, or any added word that isn't plain letters (a number, an
-- address, a link) or names a way to get in touch (telegram, whatsapp,
-- email, ...). Fixing diacritics or case changes no word. Without a
-- moderator's approval on record: true.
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
begin
  select (jsonb_populate_record(null::public.jobs, a.listing)).* into v_a
    from private.job_approved a where a.job_id = j.id;
  if v_a.id is null then
    return true;
  end if;
  if (j.category, j.location, j.payment_type, j.duration, j.duration_kind, j.remote, j.skills, j.min_age,
      j.experience_level, j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time)
     is distinct from
     (v_a.category, v_a.location, v_a.payment_type, v_a.duration, v_a.duration_kind, v_a.remote, v_a.skills,
      v_a.min_age, v_a.experience_level, v_a.schedule_kind, v_a.start_date, v_a.end_date, v_a.weekdays,
      v_a.start_time, v_a.end_time) then
    return true;
  end if;
  if v_a.payment is not null and (j.payment is null or j.payment < v_a.payment) then
    return true;
  end if;
  with n as (select w, count(*) as c from unnest(private.listing_words(j.title || ' ' || j.description)) w
              group by w),
       o as (select w, count(*) as c from unnest(private.listing_words(v_a.title || ' ' || v_a.description)) w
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
  return exists (select 1 from unnest(v_added) w
                  where w !~ '^[[:alpha:]]{1,30}$'
                     or w in ('telegram', 'tg', 'whatsapp', 'whats', 'wa', 'signal', 'viber', 'messenger', 'instagram',
                              'insta', 'ig', 'snapchat', 'snap', 'discord', 'tiktok', 'facebook', 'fb', 'kik', 'skype',
                              'threema', 'wickr', 'email', 'mail', 'gmail', 'seznam', 'centrum', 'outlook', 'icloud',
                              'tel', 'telefon', 'telefonu', 'mobil', 'mobilu', 'cislo', 'cislu', 'volej', 'zavolej',
                              'zavolejte', 'volejte', 'napis', 'napiste', 'pis', 'piste', 'sms', 'dm', 'kontakt',
                              'kontaktujte', 'web', 'www', 'http', 'https', 'odkaz', 'link', 'phone', 'call', 'text',
                              'write', 'contact'));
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

-- Whether a job waits for a moderator whoever posts it: a job for people
-- under 18 with schedule details in the employer's own words, while the
-- review is on (trusted_after > 0), unless an admin posts it.
create or replace function private.listing_youth_review(j public.jobs)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce((select r.trusted_after from private.listing_rules r where r.id), 1) > 0
     and not private.is_admin(j.employer_id)
     and private.listing_youth_free_text(j);
$$;


-- Whether an approved job counts toward trust: it was public at some time
-- (not a draft, or published since: listed_at, or a moderator approved it).
-- A draft from before the review has review_state 'approved' by the column's
-- default and was never public.
create or replace function private.listing_counts_for_trust(j public.jobs)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select j.review_state = 'approved' and not j.hidden
     and (j.status <> 'draft' or j.listed_at is not null
          or exists (select 1 from private.job_reviews r where r.job_id = j.id and r.decision = 'approve'));
$$;

-- As in 20261229000100_listing_review.sql; only listings that were public count.
create or replace function private.employer_trusted(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce((select r.trusted_after from private.listing_rules r where r.id), 1) = 0
      or private.is_admin(p)
      or (select count(*) from public.jobs j
           where j.employer_id = p and private.listing_counts_for_trust(j))
         >= coalesce((select r.trusted_after from private.listing_rules r where r.id), 1);
$$;

-- As in 20261229000400_listing_support_checks.sql; only listings that were
-- public count.
create or replace function private.listing_reheld(p_job uuid, p_employer uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from private.job_reviews r where r.job_id = p_job and r.decision = 'approve')
     and coalesce((select r.trusted_after from private.listing_rules r where r.id), 1) > 0
     and not private.is_admin(p_employer)
     and (select count(*) from public.jobs j
           where j.employer_id = p_employer and j.id <> p_job and private.listing_counts_for_trust(j))
         < coalesce((select r.trusted_after from private.listing_rules r where r.id), 1);
$$;

-- As in 20261229000400_listing_support_checks.sql; an approval that makes the
-- employer trusted puts their other open listings waiting for review live
-- too (not one declined before, nor one for people under 18 with details in
-- the employer's own words), each logged and noticed like the first. An
-- approval keeps the listing as approved (private.job_approved).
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
  if not found or v_job.review_state <> 'pending' then
    raise exception 'this listing isn''t waiting for review' using errcode = '22023', hint = 'not_pending';
  end if;
  if v_job.employer_id = v_me then
    raise exception 'a moderator doesn''t review their own listing' using errcode = '42501', hint = 'own_case';
  end if;
  if p_seen is null or p_seen is distinct from private.listing_version(v_job) then
    raise exception 'the listing changed since you loaded it: read it again' using errcode = '22023',
      hint = 'listing_changed';
  end if;

  if p_decision = 'approve' then
    update public.jobs j
       set review_state = 'approved', review_reason = null, listed_at = now()
     where j.id = p_job;
    insert into private.job_approved (job_id, listing) values (p_job, to_jsonb(v_job))
    on conflict (job_id) do update set listing = excluded.listing, at = now();
  else
    update public.jobs j
       set review_state = 'declined', review_reason = v_reason
     where j.id = p_job;
  end if;

  insert into private.job_reviews (job_id, decided_by, decision, reason, title)
  values (p_job, v_me, p_decision, v_reason, v_job.title);

  -- No job title in the notice: the reason (declined) is the body.
  if p_decision = 'approve' then
    perform private.notify(v_job.employer_id, 'listing_review', 'Listing approved',
                           'A Gigvanta moderator approved your job. It is now visible on Gigvanta.', p_job);
  else
    perform private.notify(v_job.employer_id, 'listing_review', 'Listing not approved', v_reason, p_job);
  end if;

  -- The employer is trusted now: their other open listings that wait (and
  -- were never declined) go live as well.
  if p_decision = 'approve' and private.employer_trusted(v_job.employer_id) then
    for v_other in
      select * from public.jobs j
       where j.employer_id = v_job.employer_id and j.id <> p_job
         and j.review_state = 'pending' and j.status = 'open'
         and not exists (select 1 from private.job_reviews x where x.job_id = j.id and x.decision = 'decline')
         and not private.listing_youth_review(j)
       order by j.created_at, j.id
       for update
    loop
      update public.jobs j
         set review_state = 'approved', review_reason = null, listed_at = now()
       where j.id = v_other.id;
      insert into private.job_approved (job_id, listing) values (v_other.id, to_jsonb(v_other))
      on conflict (job_id) do update set listing = excluded.listing, at = now();
      insert into private.job_reviews (job_id, decided_by, decision, reason, title)
      values (v_other.id, v_me, 'approve', null, v_other.title);
      perform private.notify(v_other.employer_id, 'listing_review', 'Listing approved',
                             'A Gigvanta moderator approved your job. It is now visible on Gigvanta.', v_other.id);
    end loop;
  end if;

  return jsonb_build_object('id', p_job, 'review_state',
                            case when p_decision = 'approve' then 'approved' else 'declined' end);
end;
$$;

-- As in 20261229000400_listing_support_checks.sql, with `youth_details`: the
-- job is for people under 18 and its schedule details are the employer's
-- own words (private.listing_youth_free_text). Hidden listings and those of
-- a suspended employer are left out, and the 200 are taken in turn from
-- each employer (each one's oldest first, then the next oldest of each), so
-- one account's pile can't push anyone else's off the list. Each row has
-- `queue_total`, how many listings wait in all, so the page can say when
-- more wait than it shows.
create or replace function public.mod_listing_queue()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_total int;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  select count(*) into v_total from public.jobs x
   where x.review_state = 'pending' and x.status = 'open' and x.employer_id <> v_me
     and not coalesce(x.hidden, false) and not private.is_suspended(x.employer_id);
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
             -- For people under 18 with schedule details in the employer's
             -- own words: the details and the age are read together.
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
             'queue_total', v_total)
           order by o.turn, j.created_at, j.id)
      from (select y.id, y.turn
              from (select x.id, x.created_at,
                           row_number() over (partition by x.employer_id order by x.created_at, x.id) as turn
                      from public.jobs x
                     where x.review_state = 'pending' and x.status = 'open' and x.employer_id <> v_me
                       and not coalesce(x.hidden, false) and not private.is_suspended(x.employer_id)) y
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

-- As in 20261229000500_review_hold_fixes.sql; a draft that was never public
-- and that no moderator approved (one saved before the review existed has
-- review_state 'approved' by the column's default) is decided as a new job
-- when it is published: live now if the employer is trusted, else held. An
-- approved listing goes back to the queue only on more than a small fix
-- (private.listing_material_change). A job for people under 18 with
-- schedule details in the employer's own words waits for a moderator
-- whoever posts it (private.listing_youth_review), and again when its
-- details, schedule or age change.
-- New jobs count toward the job limits, and a listing newly waiting
-- for a moderator toward the cap on waiting ones (private.listing_hold_limits).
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
  -- For people under 18, with details in the employer's own words, and the
  -- details, the schedule or the age changed: back to the queue.
  if old.review_state = 'approved' and private.listing_youth_review(new)
     and (new.duration, new.min_age, new.schedule_kind, new.start_date, new.end_date, new.weekdays,
          new.start_time, new.end_time)
         is distinct from
         (old.duration, old.min_age, old.schedule_kind, old.start_date, old.end_date, old.weekdays,
          old.start_time, old.end_time) then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- A held draft published once the employer is trusted: it goes live now
  -- (not one for people under 18 in the employer's own words).
  if old.review_state = 'pending' and old.status = 'draft' and new.status = 'open'
     and private.employer_trusted(new.employer_id) and not private.listing_youth_review(new) then
    new.review_state := 'approved';
    new.listed_at := now();
  end if;
  -- An approved draft published: it goes live now.
  if new.review_state = 'approved' and old.status = 'draft' and new.status = 'open' and new.listed_at is null then
    new.listed_at := now();
  end if;
  -- Newly waiting and open: at most 3 at once before the employer is trusted.
  if new.review_state = 'pending' and new.status = 'open'
     and (old.review_state <> 'pending' or old.status <> 'open') then
    perform private.listing_hold_limits(new.id, new.employer_id, false, true);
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
-- Ages ("15-18 let") don't count. The same check reads a job's title and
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
  c_day  constant text := '(?:denne|daily|nonstop|v[[:space:]]+kuse|in[[:space:]]+a[[:space:]]+row|straight'
                          '|/[[:space:]]*(?:den|day|smen[[:alpha:]]*|shift[[:alpha:]]*)'
                          '|(?:za|na|per|a|each|every|kazdy|kazdou)[[:space:]]+(?:den|day|smen[[:alpha:]]*|shift)'
                          '|smen[[:alpha:]]*|shift[[:alpha:]]*)';
  v_txt  text := private.fold(private.listing_visible(coalesce(p_duration, '')));
  v_sum  text;
  v_clk  text;
  v_tot  numeric := 0;
  v_m    text[];
  v_a    int;
  v_b    int;
begin
  -- Ages ("15-18 let", "18–24 years") are no hours: left out, as the
  -- title and description are read too (private.jobs_youth_hours).
  v_txt := regexp_replace(v_txt, '[0-9]{1,2}[[:space:]]*[-–—][[:space:]]*[0-9]{1,2}[[:space:]]*'
                                 '(?:let|roku|rok|years?|yrs)(?![[:alpha:]])', ' ', 'g');
  -- The night, named.
  if v_txt ~ '\m(noc[[:alpha:]]*|night[[:alpha:]]*|overnight|midnight|nonstop|non-stop)\M'
     or v_txt ~ 'pulnoc' or v_txt ~ '24[[:space:]]*/[[:space:]]*7' then
    return true;
  end if;

  -- Hours a day or a shift, over 8: the unit then the day or shift ...
  for v_m in select regexp_matches(v_txt, '(?:^|[^0-9.,:])' || c_num || '[[:space:]]*' || c_unit
                                          || '\.?[[:space:]]*' || c_day || '(?![[:alpha:]])', 'g') loop
    if (v_m[1] || '.' || coalesce(v_m[2], '0'))::numeric > 8 then
      return true;
    end if;
  end loop;
  -- ... the day or shift first ("denně 12 hodin", "směny po 10 h") ...
  for v_m in select regexp_matches(v_txt, '\m(?:denne|daily|smen[[:alpha:]]*|shift[[:alpha:]]*|kazdy[[:space:]]+den'
                                          '|every[[:space:]]+day|per[[:space:]]+day|a[[:space:]]+day)'
                                          '[[:space:]:,=-]*(?:(?:po|of|max|asi|az|cca|up[[:space:]]+to)\.?[[:space:]]+)?'
                                          || c_num || '[[:space:]]*' || c_unit || '(?![[:alpha:]])', 'g') loop
    if (v_m[1] || '.' || coalesce(v_m[2], '0'))::numeric > 8 then
      return true;
    end if;
  end loop;
  -- ... or so many times so many hours ("5 x 10 h"), which also count in
  -- the week below.
  for v_m in select regexp_matches(v_txt, '(?:^|[^0-9.,])([0-9]{1,2})[[:space:]]*[x×*][[:space:]]*' || c_num
                                          || '[[:space:]]*' || c_unit || '(?![[:alpha:]])', 'g') loop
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
  v_sum := regexp_replace(v_txt, '\m(od|from|do|until|till|to|v|at)[[:space:]]+([0-9]{1,2})[[:space:]]*'
                                 '(?:h|hod)\.?(?![[:alpha:]])(?![[:space:]]*' || c_week || ')', ' ', 'g');
  -- All the hours named, added up.
  select v_tot + coalesce(sum((m[1] || '.' || coalesce(m[2], '0'))::numeric), 0) into v_tot
    from regexp_matches(v_sum, '(?:^|[^0-9.,:])' || c_num || '[[:space:]]*' || c_unit || '(?![[:alpha:]])', 'g') m;
  if v_tot > 40 then
    return true;
  end if;

  -- Clock times, with a colon or a dot; not an amount ("2.50 h", "5.50 Kč")
  -- nor a date ("23.12.", "1.12.2027").
  v_clk := regexp_replace(v_txt, '[0-9]+[.,][0-9]+[[:space:]]*(?:' || c_unit
                                 || '(?![[:alpha:]])|kc|czk|eur|€|\$|,-)', ' ', 'g');
  v_clk := regexp_replace(v_clk, '(^|[^0-9])[0-9]{1,2}\.(?:0?[1-9]|1[0-2])\.', '\1 ', 'g');
  for v_m in select regexp_matches(v_clk, '(?:^|[^0-9.,])([0-9]{1,2})[:.]([0-5][0-9])(?![0-9])', 'g') loop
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
  for v_m in select regexp_matches(v_clk, '(?:^|[^0-9:.,])([0-9]{1,2})(?:[:.]([0-5][0-9]))?[[:space:]]*(?:h|hod)?\.?'
                                          '[[:space:]]*(?:[-–—]|do|to|until|till)[[:space:]]*'
                                          '([0-9]{1,2})(?:[:.]([0-5][0-9]))?(?![0-9])', 'g') loop
    if (v_m[2] is not null or v_m[4] is not null) and v_m[1]::int <= 24 and v_m[3]::int <= 24 then
      v_a := v_m[1]::int * 60 + coalesce(v_m[2], '0')::int;
      v_b := v_m[3]::int * 60 + coalesce(v_m[4], '0')::int;
      if v_a >= 1320 or v_a < 360 or v_b > 1320 or v_b <= v_a or v_b - v_a > 480 then
        return true;
      end if;
    end if;
  end loop;
  -- 10pm or later, before 6am.
  for v_m in select regexp_matches(v_txt, '(?:^|[^0-9])([0-9]{1,2})(?:[:.]([0-5][0-9]))?[[:space:]]*'
                                          '(a|p)\.?m\.?(?![[:alpha:]])', 'g') loop
    v_a := v_m[1]::int;
    if v_a between 1 and 12 then
      v_a := (v_a % 12 + case when v_m[3] = 'p' then 12 else 0 end) * 60 + coalesce(v_m[2], '0')::int;
      if v_a < 360 or v_a >= 1320 then
        return true;
      end if;
    end if;
  end loop;
  -- Spans of hours over 22:00 ("22-06", "20-23", "23–4 h"); not an amount of
  -- hours a week or a month ("15-20 hodin týdně").
  v_clk := regexp_replace(v_txt, '[0-9]{1,2}[[:space:]]*[-–—][[:space:]]*[0-9]{1,3}[[:space:]]*' || c_unit
                                 || '\.?[[:space:]]*(?:za[[:space:]]+|/[[:space:]]*|a[[:space:]]+|per[[:space:]]+)?'
                                 || c_week, ' ', 'g');
  for v_m in select regexp_matches(v_clk, '(?:^|[^0-9:.,])([0-9]{1,2})[[:space:]]*(?:h|hod)?\.?[[:space:]]*[-–—]'
                                          '[[:space:]]*([0-9]{1,2})(?![0-9:.])', 'g') loop
    v_a := v_m[1]::int;
    v_b := v_m[2]::int;
    if v_a <= 24 and v_b <= 24 and v_a >= 12 and (v_b < v_a or v_b > 22) then
      return true;
    end if;
  end loop;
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
-- same way (the website shows them first): a job for people under 18 whose
-- title or description asks for night work, shifts over 8 hours or over 40
-- hours a week is refused too, on insert and whenever the title, the
-- description or the age changes.
create or replace function private.jobs_youth_hours()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_started boolean;
  v_times   boolean;
  v_text    boolean;
begin
  -- The age or the schedule changed (or a new job): the times are checked;
  -- the schedule details also when only they changed.
  v_times := tg_op = 'INSERT'
             or (new.min_age, new.schedule_kind, new.start_date, new.end_date, new.weekdays, new.start_time,
                 new.end_time)
                is distinct from
                (old.min_age, old.schedule_kind, old.start_date, old.end_date, old.weekdays, old.start_time,
                 old.end_time);
  -- The title and the description: each when it changed, or the age or the
  -- schedule did (or a new job).
  v_text := tg_op = 'INSERT' or v_times;
  if not v_times and new.duration is not distinct from old.duration
     and (new.title, new.description) is not distinct from (old.title, old.description) then
    return new;
  end if;
  -- A job for people under 18 whose title or description asks for more
  -- (only the youth_hours refusal: someone under 18 at work on an adults'
  -- job holds its times and details, not its words).
  if new.min_age is not null and new.min_age < 18
     and (((v_text or new.title is distinct from old.title)
           and private.listing_flexible_youth_problem(new.title))
          or ((v_text or new.description is distinct from old.description)
              and private.listing_flexible_youth_problem(new.description))) then
    raise exception using errcode = '42501', hint = 'youth_hours',
      message = 'Work between 22:00 and 06:00, shifts over 8 hours and over 40 hours a week are only for '
                'people 18 or over on Gigvanta. Set the minimum age to 18, or change the times.';
  end if;
  -- Times within the limits (or none) are fine for anyone: nothing more to check.
  if not (v_times and private.outside_youth_hours(new.schedule_kind, new.start_date, new.end_date, new.weekdays,
                                                  new.start_time, new.end_time))
     and not private.listing_flexible_youth_problem(new.duration) then
    return new;
  end if;
  if new.min_age is not null and new.min_age < 18 then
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
-- 8. Grants
-- -----------------------------------------------------------------------------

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
revoke all on function public.mod_support_queue(text) from public, anon, authenticated;
grant execute on function public.mod_support_queue(text) to authenticated;
revoke all on function public.submit_support_request(text, text, text, text, text, text) from public;
grant execute on function public.submit_support_request(text, text, text, text, text, text) to anon, authenticated;
-- jobs_review_hold runs as the client's role.
revoke all on function private.listing_counts_for_trust(public.jobs) from public, anon, authenticated;
grant execute on function private.listing_counts_for_trust(public.jobs) to authenticated;
revoke all on function private.employer_trusted(uuid) from public, anon, authenticated;
grant execute on function private.employer_trusted(uuid) to authenticated;
revoke all on function private.listing_reheld(uuid, uuid) from public, anon, authenticated;
grant execute on function private.listing_reheld(uuid, uuid) to authenticated;
revoke all on function private.listing_words(text) from public, anon, authenticated;
revoke all on function private.listing_material_change(public.jobs) from public, anon, authenticated;
grant execute on function private.listing_material_change(public.jobs) to authenticated;
revoke all on function private.listing_schedule_text(public.jobs, text) from public, anon, authenticated;
revoke all on function private.listing_date_text(date, text) from public, anon, authenticated;
revoke all on function private.listing_range_text(date, date, text) from public, anon, authenticated;
revoke all on function private.listing_youth_free_text(public.jobs) from public, anon, authenticated;
revoke all on function private.listing_youth_review(public.jobs) from public, anon, authenticated;
grant execute on function private.listing_youth_review(public.jobs) to authenticated;
revoke all on function public.mod_listing_queue() from public, anon, authenticated;
grant execute on function public.mod_listing_queue() to authenticated;
revoke all on function public.mod_decide_listing(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.mod_decide_listing(uuid, text, text, text) to authenticated;

notify pgrst, 'reload schema';
