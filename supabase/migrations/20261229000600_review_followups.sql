-- The review of new employers' listings, follow-ups: a held job's text in
-- notices and emails, padded descriptions, fixed pay for a run of dates, the
-- support list's order, trust, and the bodies other branches changed
--
-- 1. While a job isn't approved (held for review or declined), what its
--    applicants are told leaves out its title, as for an employer who is
--    suspended or limited toward them: the application's status, the
--    shortlist, a changed pay, a raised age limit, closing, deleting and
--    hiding. Closing a held job doesn't say the employer can still accept
--    them (they can't while it is held). The emails read the title when they
--    are sent and leave it out too while the job isn't approved (their .nojob
--    lines). The employer's own notices still name the job.
--    (private.applications_after, private.applications_shortlist_notice,
--    private.jobs_after_update, private.jobs_before_delete,
--    private.tell_job_hidden, private.email_items_for)
-- 2. A description's 120 characters are counted on letters, digits and
--    single spaces (after NFC): punctuation, emoji and combining marks don't
--    make up the minimum. (private.listing_text_chars,
--    private.listing_text_problem)
-- 3. A fixed pay for a run of dates covers every shift of the run (its days,
--    only the chosen weekdays when there are any), not one shift.
--    (private.listing_run_days, private.listing_fixed_min with the weekdays,
--    private.listing_pay_problem with the weekdays, private.listing_problem)
-- 4. Staff's support list (new requests): within each topic, requests from
--    accounts that were less than a day old when they sent them come after
--    the others, newest first, so a pile of them can't hide a fresh one or
--    anyone else's. Brand-new accounts together send at most
--    support_settings.new_safety_per_hour safety requests an hour (default
--    20; hint support_busy, as for signed-out senders).
--    (public.mod_support_queue, public.submit_support_request)
-- 5. Trust counts only listings that were public: a draft from before the
--    review (review_state 'approved' by the column's default) doesn't make
--    its employer trusted. When a moderator's approval makes the employer
--    trusted, the employer's other open listings waiting for review (never
--    declined) go live too, each logged and noticed like the first.
--    (private.employer_trusted, private.listing_reheld,
--    public.mod_decide_listing)
-- 6. public.public_jobs, public.mod_log and public.export_my_data keep what
--    20261228000100_profile_visibility.sql and 20261228000600_abuse_followups.sql
--    (on main) give them when those have run: the rating from
--    private.review_stats, a moderator's log without the rows about them
--    (private.log_row_about; listing and support rows too), and
--    profile_text_held in the download (read only when its table is
--    there). The two helpers are made here with main's bodies, unchanged.
-- 7. A company's approval confirms the person's link to it only by a code
--    sent to the business email on the company's own domain: p_link
--    'databox' is refused (company_link_needed), as Gigvanta has no data box
--    to receive such a message. (public.mod_decide_verification)
--
-- Redefined from their newest bodies: private.applications_after,
-- private.applications_shortlist_notice, private.jobs_after_update,
-- private.jobs_before_delete and private.tell_job_hidden
-- (20261227000000_safety_highs.sql); private.email_items_for
-- (20261228000400_suspension_followups.sql on main, which only adds the
-- suspended sender's name to 20261227100100_suspension.sql);
-- private.listing_text_problem, private.listing_reheld,
-- public.mod_decide_listing and public.submit_support_request
-- (20261229000400_listing_support_checks.sql); private.listing_fixed_min,
-- private.listing_pay_problem, private.listing_problem and
-- public.mod_support_queue (20261229000500_review_hold_fixes.sql);
-- private.employer_trusted and public.public_jobs
-- (20261229000100_listing_review.sql; 20261228000600_abuse_followups.sql on
-- main); public.mod_log and public.export_my_data
-- (20261229000200_support.sql; 20261228000600_abuse_followups.sql and
-- 20261228000100_profile_visibility.sql on main); public.mod_decide_verification
-- (20261229000400_listing_support_checks.sql).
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

-- -----------------------------------------------------------------------------
-- 2. A description's characters: letters, digits and single spaces
-- -----------------------------------------------------------------------------

-- The letters and digits of the text (NFC: a letter with its accents is one),
-- each run of white space as one space, none at the ends; invisible
-- characters, punctuation, symbols, emoji and combining marks left out.
create or replace function private.listing_text_chars(p_text text)
returns int
language sql immutable security definer
set search_path = ''
as $$
  select char_length(btrim(regexp_replace(
           regexp_replace(normalize(private.listing_visible(p_text), NFC), '[^[:alnum:][:space:]]', '', 'g'),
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
        'The description is too short: write at least 120 characters and 20 words about the tasks, '
        'the place, who the job suits and what to bring.');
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

create index if not exists support_requests_safety_new_idx on private.support_requests (created_at)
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

-- As in 20261229000400_listing_support_checks.sql; brand-new accounts
-- together send at most new_safety_per_hour safety requests an hour.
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
    if p_topic = 'safety' and private.support_from_new_account(v_me, now()) then
      -- One brand-new account's safety request at a time, so the count holds.
      perform pg_advisory_xact_lock(hashtextextended('gigvanta:support:new-safety', 0));
      if (select count(*) from private.support_requests q
           where q.topic = 'safety' and q.user_id is not null
             and q.created_at > clock_timestamp() - interval '1 hour'
             and private.support_from_new_account(q.user_id, q.created_at)) >= v_set.new_safety_per_hour then
        raise exception using errcode = 'PT429', hint = 'support_busy', detail = 'support',
          message = 'Many requests are arriving right now. Try again in an hour, or write to us by email.';
      end if;
    end if;
    insert into private.support_requests (user_id, topic, message, lang, bot_state)
    values (v_me, p_topic, v_msg, v_lang, 'signed_in')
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
-- too (not one declined before), each logged and noticed like the first.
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
       order by j.created_at, j.id
       for update
    loop
      update public.jobs j
         set review_state = 'approved', review_reason = null, listed_at = now()
       where j.id = v_other.id;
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

-- -----------------------------------------------------------------------------
-- 6. What main's 20261228 files give public_jobs, mod_log and export_my_data
-- -----------------------------------------------------------------------------

-- As in 20261228000600_abuse_followups.sql (main), the same bodies: made
-- here too so this file runs on a stack without that one.
create or replace function private.review_stats(p_target uuid)
returns table (avg_rating numeric, review_count int)
language sql stable security definer
set search_path = ''
as $$
  select round(avg(rv.rating)::numeric, 2), count(*)::int
    from public.reviews rv
   where rv.target_id = p_target and not rv.hidden and not rv.deleted;
$$;

revoke all on function private.review_stats(uuid) from public, anon, authenticated;
-- public_jobs (security_invoker) calls it as the reader.
grant execute on function private.review_stats(uuid) to anon, authenticated;

create or replace function private.log_row_about(p_kind text, p_target uuid, p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case
    when p_kind = 'verification' then p_target = p_user
    when p_kind in ('job', 'post', 'comment', 'message', 'review', 'user') then
      coalesce(private.report_target_owner(p_kind, p_target) = p_user, false)
      or coalesce(private.reported_account(p_kind, p_target) = p_user, false)
      or (p_kind = 'review' and coalesce(private.review_subject(p_target) = p_user, false))
    else false
  end;
$$;

revoke all on function private.log_row_about(text, uuid, uuid) from public, anon, authenticated;

-- As in 20261228000600_abuse_followups.sql (the rating from
-- private.review_stats), approved jobs only (20261229000100_listing_review.sql).
create or replace view public.public_jobs with (security_invoker = on) as
select j.id,
       j.employer_id,
       p.display_name                  as employer_name,
       p.avatar_color                  as employer_avatar_color,
       r.avg_rating                    as employer_rating,
       coalesce(r.review_count, 0)     as employer_review_count,
       j.title, j.description, j.category, j.location,
       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.min_age,
       j.created_at, j.updated_at,
       j.duration_kind, j.experience_level,
       p.verification                  as employer_verification,
       p.verified_company_name         as employer_company_name,
       j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time
  from public.jobs j
  join public.profiles p on p.id = j.employer_id
  left join lateral private.review_stats(j.employer_id) r on true
 where j.status = 'open' and not j.hidden and j.review_state = 'approved';

grant select on public.public_jobs to anon, authenticated;

-- As in 20261229000200_support.sql (listing decisions and support actions as
-- rows) and 20261228000600_abuse_followups.sql (a moderator's log leaves out
-- the rows about them, before the limit; an admin's keeps every row): a
-- listing decision about the moderator's own job and a support action on
-- their own request are left out too.
create or replace function public.mod_log(p_limit int default 50)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_n     int := greatest(1, least(coalesce(p_limit, 50), 200));
  v_admin boolean;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  v_admin := private.is_admin(v_me);
  return coalesce((
    select jsonb_agg(to_jsonb(l) || jsonb_build_object('moderator_name', p.display_name) order by l.id desc)
      from (select * from (
              (select ml.id, ml.moderator_id, ml.action, ml.target_kind, ml.target_id, ml.decision, ml.note,
                      ml.created_at, ml.details
                 from public.moderation_log ml
                where v_admin or not private.log_row_about(ml.target_kind, ml.target_id, v_me)
                order by ml.id desc
                limit v_n)
              union all
              (select r.id, r.decided_by, 'listing', 'job', r.job_id, r.decision, r.reason, r.decided_at,
                      jsonb_build_object('title', r.title)
                 from private.job_reviews r
                where v_admin
                   or not exists (select 1 from public.jobs j where j.id = r.job_id and j.employer_id = v_me)
                order by r.id desc
                limit v_n)
              union all
              (select a.id, a.staff_id, 'support', 'support', a.request_id, a.action, null::text, a.created_at,
                      jsonb_build_object('topic', a.topic)
                 from private.support_actions a
                where v_admin
                   or (a.topic = 'safety'
                       and not exists (select 1 from private.support_requests q
                                        where q.id = a.request_id and q.user_id = v_me))
                order by a.id desc
                limit v_n)) u
             order by u.id desc
             limit v_n) l
      left join public.profiles p on p.id = l.moderator_id), '[]'::jsonb);
end;
$$;

-- As in 20261229000200_support.sql (support_requests) and
-- 20261228000100_profile_visibility.sql (profile_text_held: the profile text
-- a restriction holds, when that file has run).
create or replace function public.export_my_data()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_uid  uuid := auth.uid();
  v_held jsonb;
begin
  if v_uid is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  if to_regclass('private.restricted_profile_text') is not null then
    execute 'select to_jsonb(h) - ''user_id'' from private.restricted_profile_text h where h.user_id = $1'
      into v_held using v_uid;
  end if;
  return jsonb_build_object(
    'format', 'gigvanta-export-1',
    'exported_at', now(),
    'account', (select jsonb_build_object('id', u.id, 'email', u.email, 'new_email', nullif(u.email_change, ''),
                                          'created_at', u.created_at, 'last_sign_in_at', u.last_sign_in_at)
                  from auth.users u where u.id = v_uid),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = v_uid),
    'private_details', (select to_jsonb(d) from public.private_details d where d.user_id = v_uid),
    'jobs', coalesce((select jsonb_agg(to_jsonb(j) order by j.created_at)
                        from public.jobs j where j.employer_id = v_uid), '[]'),
    'applications', coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at)
                                from public.applications a where a.worker_id = v_uid), '[]'),
    'conversations', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.conversations c where v_uid in (c.user_a, c.user_b)), '[]'),
    'messages', coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at)
                            from public.messages m
                            join public.conversations c on c.id = m.conversation_id
                           where v_uid in (c.user_a, c.user_b)), '[]'),
    'reviews_written', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                   from public.reviews r where r.reviewer_id = v_uid), '[]'),
    -- Not the ones hidden after reports or removed by a moderator.
    'reviews_received', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                    from public.reviews r
                                   where r.target_id = v_uid and not r.hidden and not r.deleted), '[]'),
    'transactions', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at)
                                from public.transactions t
                                join public.applications a on a.id = t.application_id
                                join public.jobs j on j.id = a.job_id
                               where v_uid in (a.worker_id, j.employer_id)), '[]'),
    'saved_jobs', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at)
                              from public.saved_jobs s where s.user_id = v_uid), '[]'),
    'blocked_users', coalesce((select jsonb_agg(to_jsonb(b) order by b.created_at)
                                 from public.blocked_users b where b.blocker_id = v_uid), '[]'),
    'reports', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                           from public.reports r where r.reporter_id = v_uid), '[]'),
    'posts', coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at)
                         from public.posts p where p.author_id = v_uid), '[]'),
    'post_comments', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.post_comments c where c.author_id = v_uid), '[]'),
    'post_likes', coalesce((select jsonb_agg(to_jsonb(l) order by l.created_at)
                              from public.post_likes l where l.user_id = v_uid), '[]'),
    'notifications', coalesce((select jsonb_agg(to_jsonb(n) order by n.created_at)
                                 from public.notifications n where n.user_id = v_uid), '[]'),
    -- The deciding moderator stays private, as on the row itself.
    'verification', (select to_jsonb(v) - 'decided_by'
                       from public.employer_verifications v where v.user_id = v_uid),
    -- No row means every group is on.
    'email_settings', coalesce((select jsonb_build_object('applications', s.applications, 'messages', s.messages,
                                                          'account', s.account, 'updated_at', s.updated_at)
                                  from public.email_settings s where s.user_id = v_uid),
                               jsonb_build_object('applications', 'on', 'messages', 'on',
                                                  'account', 'on', 'updated_at', null)),
    -- What is kept about each email: never its address, subject or content.
    'emails', coalesce((select jsonb_agg(jsonb_build_object('group', e.grp, 'item_count', e.item_count,
                                                            'state', e.state, 'created_at', e.created_at,
                                                            'sent_at', e.sent_at)
                                         order by e.created_at)
                          from private.emails e where e.user_id = v_uid), '[]'),
    'saved_searches', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at, s.id)
                                  from public.saved_searches s where s.user_id = v_uid), '[]'),
    -- The profile text a restriction holds until it is lifted.
    'profile_text_held', v_held,
    -- Support requests sent while signed in, with the replies (not who wrote them).
    'support_requests', coalesce((select jsonb_agg(jsonb_build_object(
                                           'id', r.id, 'created_at', r.created_at, 'topic', r.topic,
                                           'message', r.message, 'lang', r.lang, 'state', r.state,
                                           'done_at', r.done_at,
                                           'replies', coalesce((select jsonb_agg(jsonb_build_object(
                                                                         'body', x.body, 'created_at', x.created_at)
                                                                       order by x.created_at, x.id)
                                                                  from private.support_replies x
                                                                 where x.request_id = r.id), '[]'::jsonb))
                                         order by r.created_at, r.id)
                                    from private.support_requests r where r.user_id = v_uid), '[]'));
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. A company's link: the business email code only
-- -----------------------------------------------------------------------------

-- As in 20261229000400_listing_support_checks.sql; p_link is
-- 'business_email' only. Gigvanta has no data box (datová schránka) of its
-- own yet, so a message from the company's data box had nowhere to go; a
-- company without an address on its own domain can't be verified as a
-- company until it has one (its owner can verify as a private person).
create or replace function public.mod_decide_verification(p_user uuid, p_decision text, p_reason text default null,
                                                          p_legal_name text default null,
                                                          p_adult_confirmed boolean default false,
                                                          p_registered_name text default null,
                                                          p_link text default null)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_row    public.employer_verifications;
  v_reason text := nullif(btrim(p_reason), '');
  v_legal  text := nullif(regexp_replace(btrim(p_legal_name), '\s+', ' ', 'g'), '');
  v_reg    text := nullif(regexp_replace(btrim(p_registered_name), '\s+', ' ', 'g'), '');
  v_full   text;
  v_badge  text;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_user is null or p_user = v_me then
    raise exception 'moderators can''t decide their own verification' using errcode = '42501', hint = 'own_case';
  end if;
  if p_decision is null or p_decision not in ('verify', 'reject') then
    raise exception 'decision must be verify or reject' using errcode = '22023';
  end if;

  select * into v_row from public.employer_verifications v where v.user_id = p_user for update;
  if not found or v_row.state <> 'pending' then
    raise exception 'this request isn''t waiting for a decision' using errcode = '42501', hint = 'not_pending';
  end if;

  if p_decision = 'reject' then
    if v_reason is null or char_length(v_reason) > 500 then
      raise exception 'write a reason the employer will see' using errcode = '42501', hint = 'reason_needed';
    end if;
    update public.employer_verifications v
       set state = 'rejected', rejected_by = 'moderator', reject_reason = v_reason, adult_confirmed = false,
           name_changed_from = null, decided_at = now(), decided_by = v_me, documents_deleted_at = null
     where v.user_id = p_user;
    perform private.clear_verification_badge(p_user);
    perform private.notify(p_user, 'verification', 'Verification not approved', v_reason, null::uuid, null::uuid);
  else
    if v_row.kind = 'person' then
      if not coalesce(p_adult_confirmed, false) or v_legal is null or char_length(v_legal) not between 2 and 100 then
        raise exception 'confirm the person is 18 or over and enter their legal name as checked'
          using errcode = '42501', hint = 'reason_needed';
      end if;
      select d.full_name into v_full from public.private_details d where d.user_id = p_user;
      if private.norm_name(v_legal) is distinct from private.norm_name(v_full) then
        raise exception 'the legal name must match the name on the account'
          using errcode = '42501', hint = 'name_mismatch';
      end if;
      if not (private.has_id_document(p_user, 'document') and private.has_id_document(p_user, 'selfie')) then
        raise exception 'the photo of the ID or the selfie is missing' using errcode = '42501', hint = 'documents_missing';
      end if;
    else
      if p_link is null or p_link <> 'business_email' then
        raise exception 'say how you confirmed that this person acts for the company: a code sent to the '
                        'company''s business email came back'
          using errcode = '42501', hint = 'company_link_needed';
      end if;
      if p_link = 'business_email'
         and (v_row.business_email is null or private.free_mail_domain(v_row.business_email)) then
        raise exception 'the request has no business email on the company''s own domain, so the company can''t '
                        'be verified: ask the person for an address on the company''s domain, or to verify as a '
                        'private person instead'
          using errcode = '42501', hint = 'company_email_not_business';
      end if;
      if v_reg is null or char_length(v_reg) not between 2 and 200 then
        raise exception 'enter the company''s name as the business register (ARES) shows it'
          using errcode = '42501', hint = 'registered_name_needed';
      end if;
    end if;
    update public.employer_verifications v
       set state = 'verified', rejected_by = null, reject_reason = null,
           legal_name = case when v.kind = 'person' then v_legal else v.legal_name end,
           adult_confirmed = (v.kind = 'person'),
           name_changed_from = null, decided_at = now(), decided_by = v_me, documents_deleted_at = null
     where v.user_id = p_user;
    perform set_config('gigvanta.verification_write', 'on', true);
    update public.profiles p
       set verification = v_row.kind,
           verified_company_name = case when v_row.kind = 'company' then v_reg end
     where p.id = p_user;
    perform set_config('gigvanta.verification_write', 'off', true);
    v_badge := case v_row.kind when 'company' then 'Verified company' else 'Verified person' end;
    perform private.notify(p_user, 'verification', 'Verification approved',
                           'Your account now shows the "' || v_badge || '" badge.', null::uuid, null::uuid);
  end if;

  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note, details)
  values (v_me, 'verification', 'verification', p_user, p_decision,
          case when p_decision = 'reject' then v_reason end,
          case when p_decision = 'verify' and v_row.kind = 'company'
               then jsonb_build_object('link', p_link, 'registered_name', v_reg) end);
  return case p_decision when 'verify' then 'verified' else 'rejected' end;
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
revoke all on function private.email_items_for(uuid, uuid[]) from public, anon, authenticated;
revoke all on function private.listing_text_chars(text) from public, anon, authenticated;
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
revoke all on function public.mod_decide_listing(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.mod_decide_listing(uuid, text, text, text) to authenticated;
revoke all on function public.mod_log(int) from public, anon, authenticated;
grant execute on function public.mod_log(int) to authenticated;
revoke all on function public.export_my_data() from public, anon, authenticated;
grant execute on function public.export_my_data() to authenticated;
revoke all on function public.mod_decide_verification(uuid, text, text, text, boolean, text, text)
  from public, anon, authenticated;
grant execute on function public.mod_decide_verification(uuid, text, text, text, boolean, text, text) to authenticated;

notify pgrst, 'reload schema';
