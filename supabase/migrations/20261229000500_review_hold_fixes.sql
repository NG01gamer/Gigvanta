-- The review of new employers' listings, after its approval; invisible
-- letters; fixed pay for flexible jobs; the support queue's order
--
-- 1. A listing a moderator approved goes back to the queue (while the
--    employer isn't trusted without it) when anything the moderator read
--    changes: private.listing_version of the row before and after, so the
--    lowest age, skills, category, place, remote and experience level count
--    as well as the title, description, schedule and pay. The same goes for
--    a declined job: any such change sends it back. (private.jobs_review_hold)
-- 2. Someone who applied sees the job only while it is approved: a held or
--    declined job's new text, and a moderator's reason, reach nobody but its
--    owner (the applications list shows "job no longer available"). While a
--    job isn't approved, its employer can't accept an application or start
--    the work (hint job_under_review); work already under way can still be
--    completed or cancelled. (policy jobs_select_auth,
--    private.applications_guard_review)
-- 3. Characters nobody sees (U+115F, U+1160, U+3164, U+FFA0, U+2800, U+034F,
--    U+180E, U+17B4, U+17B5, U+2061-U+2064 and the rest of Unicode's
--    Default_Ignorable code points) are left out before characters and words
--    of a listing are counted, also after private.fold (which turns U+3164
--    and U+FFA0 into U+1160). (private.listing_visible, private.listing_chars,
--    private.listing_tokens)
-- 4. A fixed pay for a flexible job must be at least the newest minimum wage
--    for the hours its schedule details start with ("40 h", "3 hodiny",
--    "2,5 hod"; at most adult_week_hours), or for one hour when they don't
--    start with hours. (private.listing_flexible_minutes,
--    private.listing_fixed_min and private.listing_pay_problem with the
--    duration, private.listing_problem)
-- 5. Staff's support list (new requests) shows safety requests first, then
--    privacy, then the rest, oldest first within each: a pile of other
--    requests can't push a safety one past the list's 200. (public.mod_support_queue)
--
-- Redefined from their newest bodies: private.jobs_review_hold,
-- private.listing_chars, private.listing_fixed_min,
-- private.listing_pay_problem (both forms) and private.listing_problem
-- (20261229000400_listing_support_checks.sql); policy jobs_select_auth
-- (20261229000100_listing_review.sql); private.listing_tokens
-- (20261229000000_listing_quality.sql); public.mod_support_queue
-- (20261229000200_support.sql).
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Any change to what the moderator read
-- -----------------------------------------------------------------------------

-- As in 20261229000400_listing_support_checks.sql; "changed" is a change of
-- private.listing_version.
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
    new.review_state := case when private.employer_trusted(new.employer_id) then 'approved' else 'pending' end;
    new.review_reason := null;
    new.listed_at := null;
    return new;
  end if;

  new.review_state := old.review_state;
  new.review_reason := old.review_reason;
  new.listed_at := old.listed_at;
  v_changed := private.listing_version(new) is distinct from private.listing_version(old);
  -- Declined, then changed: back to the queue.
  if old.review_state = 'declined' and v_changed then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- Approved by a moderator, then changed before the employer is trusted
  -- without it: back to the queue.
  if old.review_state = 'approved' and v_changed and private.listing_reheld(old.id, old.employer_id) then
    new.review_state := 'pending';
    new.review_reason := null;
  end if;
  -- A held draft published once the employer is trusted: it goes live now.
  if old.review_state = 'pending' and old.status = 'draft' and new.status = 'open'
     and private.employer_trusted(new.employer_id) then
    new.review_state := 'approved';
    new.listed_at := now();
  end if;
  -- An approved draft published: it goes live now.
  if new.review_state = 'approved' and old.status = 'draft' and new.status = 'open' and new.listed_at is null then
    new.listed_at := now();
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_review_hold on public.jobs;
create trigger jobs_review_hold before insert or update on public.jobs
  for each row execute function private.jobs_review_hold();

-- -----------------------------------------------------------------------------
-- 2. Applicants see approved jobs only; no hiring on a job under review
-- -----------------------------------------------------------------------------

-- As in 20261229000100_listing_review.sql; someone who applied reads the job
-- only while it is approved.
drop policy if exists jobs_select_auth on public.jobs;
create policy jobs_select_auth on public.jobs
  for select to authenticated using (
    employer_id = (select auth.uid())
    or (not public.is_blocked((select auth.uid()), employer_id)
        and review_state = 'approved'
        and ((status = 'open' and not hidden and min_age <= (select public.viewer_max_age()))
             or private.has_applied(id))));

-- BEFORE UPDATE, from clients: while the job isn't approved, an application
-- isn't accepted and work isn't started (or completed without having been
-- started); nor, on any job, while its employer hasn't confirmed being 18 or
-- over (hint adult_unconfirmed).
create or replace function private.applications_guard_review()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if not private.from_client() or new.status is not distinct from old.status then
    return new;
  end if;
  -- Nor by an employer who hasn't confirmed being 18 or over
  -- (private.employer_unconfirmed: no year of birth, or one that says they
  -- may be under 18), whatever the job's state.
  if new.status in ('accepted', 'in_progress')
     and exists (select 1 from public.jobs j where j.id = old.job_id and private.employer_unconfirmed(j.employer_id)) then
    raise exception using errcode = '42501', hint = 'adult_unconfirmed',
      message = 'Employers on Gigvanta must be 18 or over. Confirm your year of birth first.';
  end if;
  if (new.status in ('accepted', 'in_progress') or (new.status = 'completed' and old.status <> 'in_progress'))
     and exists (select 1 from public.jobs j where j.id = old.job_id and j.review_state <> 'approved') then
    raise exception using errcode = '42501', hint = 'job_under_review',
      message = 'This job is waiting for a moderator''s review. You can accept applications once it is approved.';
  end if;
  return new;
end;
$$;

drop trigger if exists applications_guard_review on public.applications;
create trigger applications_guard_review before update on public.applications
  for each row execute function private.applications_guard_review();

-- -----------------------------------------------------------------------------
-- 3. Characters nobody sees
-- -----------------------------------------------------------------------------

-- The text without Default_Ignorable code points, the Hangul fillers and the
-- blank Braille pattern.
create or replace function private.listing_visible(p_text text)
returns text
language sql immutable
set search_path = ''
as $$
  select regexp_replace(coalesce(p_text, ''),
    '[­͏؜ᅟᅠ឴឵᠋-᠏​-‏‪-‮⁠-⁯⠀ㅤ'
    '︀-️﻿ﾠ￰-￸\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0000-\U000E0FFF]',
    '', 'g');
$$;

-- As in 20261229000400_listing_support_checks.sql, with every invisible
-- character left out.
create or replace function private.listing_chars(p_text text)
returns int
language sql immutable security definer
set search_path = ''
as $$
  select char_length(btrim(regexp_replace(private.listing_visible(p_text),
                                          '[ ' || private.filter_space() || ']+', ' ', 'g'),
                           private.filter_space()));
$$;

-- As in 20261229000000_listing_quality.sql, with invisible characters left
-- out before and after folding.
create or replace function private.listing_tokens(p_text text)
returns text[]
language sql immutable security definer
set search_path = ''
as $$
  select coalesce(array_agg(m[1] order by n), '{}')
    from regexp_matches(private.listing_visible(private.fold(private.listing_visible(p_text))),
                        '([[:alpha:]0-9]+)', 'g') with ordinality as r(m, n);
$$;

-- -----------------------------------------------------------------------------
-- 4. Fixed pay for a flexible job
-- -----------------------------------------------------------------------------

-- The minutes a flexible job's schedule details start with ("40 h",
-- "3 hodiny", "2,5 hod", "6 hours"), at least 60 and at most
-- adult_week_hours; 60 when they don't start with hours.
create or replace function private.listing_flexible_minutes(p_duration text)
returns int
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_m   text[] := regexp_match(btrim(private.fold(private.listing_visible(p_duration))),
                               '^([0-9]{1,3})(?:[.,]([0-9]{1,2}))?[[:space:]]*(h|hod|hodin|hodina|hodiny|hour|hours|hr|hrs)\.?([^[:alpha:]]|$)');
  v_cap int := coalesce((select r.adult_week_hours from private.listing_rules r where r.id), 48) * 60;
  v_min numeric;
begin
  if v_m is null then
    return 60;
  end if;
  v_min := round((v_m[1] || '.' || coalesce(v_m[2], '0'))::numeric * 60);
  return least(greatest(v_min, 60), v_cap)::int;
end;
$$;

-- As in 20261229000400_listing_support_checks.sql, and a flexible job: the
-- newest minimum wage for listing_flexible_minutes of its schedule details.
create or replace function private.listing_fixed_min(p_kind text, p_start date, p_end date, p_start_time time,
                                                     p_end_time time, p_today date, p_duration text)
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
  end if;
  select w.czk into v_min from private.min_hourly_wage_on(private.listing_wage_day(p_kind, p_start, p_end, p_today)) w;
  if v_min is null then
    return null;
  end if;
  return ceil(round(v_min * 100) * v_minutes / 6000.0);
end;
$$;

-- The older form, without the duration (a flexible job: one hour).
create or replace function private.listing_fixed_min(p_kind text, p_start date, p_end date, p_start_time time,
                                                     p_end_time time, p_today date)
returns numeric
language sql stable security definer
set search_path = ''
as $$
  select private.listing_fixed_min(p_kind, p_start, p_end, p_start_time, p_end_time, p_today, null::text);
$$;

-- As in 20261229000400_listing_support_checks.sql, with the duration.
create or replace function private.listing_pay_problem(p_type text, p_payment numeric, p_kind text, p_start date,
                                                       p_end date, p_today date, p_hourly_max numeric,
                                                       p_fixed_max numeric, p_start_time time, p_end_time time,
                                                       p_duration text)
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
                                                 p_duration) then
    return 'job_pay_unrealistic';
  end if;
  return null;
end;
$$;

create or replace function private.listing_pay_problem(p_type text, p_payment numeric, p_kind text, p_start date,
                                                       p_end date, p_today date, p_hourly_max numeric,
                                                       p_fixed_max numeric, p_start_time time, p_end_time time)
returns text
language sql stable security definer
set search_path = ''
as $$
  select private.listing_pay_problem(p_type, p_payment, p_kind, p_start, p_end, p_today, p_hourly_max, p_fixed_max,
                                     p_start_time, p_end_time, null::text);
$$;

create or replace function private.listing_pay_problem(p_type text, p_payment numeric, p_kind text, p_start date,
                                                       p_end date, p_today date, p_hourly_max numeric,
                                                       p_fixed_max numeric)
returns text
language sql stable security definer
set search_path = ''
as $$
  select private.listing_pay_problem(p_type, p_payment, p_kind, p_start, p_end, p_today, p_hourly_max, p_fixed_max,
                                     null::time, null::time, null::text);
$$;

-- As in 20261229000400_listing_support_checks.sql, with the duration for a
-- flexible job's fixed pay.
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
                                           p_new.start_time, p_new.end_time, p_new.duration) is not null then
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
                                           p_new.start_time, p_new.end_time, v_today, p_new.duration);
      if p_new.schedule_kind = 'flexible' then
        v_msg := format('A fixed pay must be at least %s Kč: the Czech minimum wage of %s Kč an hour for %s '
                        'of work.', to_char(v_fixed, 'FM999999990'), to_char(v_min, 'FM999990.00'),
                        case when private.listing_flexible_minutes(p_new.duration) = 60 then '1 hour'
                             else rtrim(rtrim(to_char(private.listing_flexible_minutes(p_new.duration) / 60.0,
                                                      'FM990.00'), '0'), '.') || ' hours' end);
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
-- 5. The support queue: safety first
-- -----------------------------------------------------------------------------

-- As in 20261229000200_support.sql; new requests by topic (safety, privacy,
-- the rest), oldest first within each. The message and a signed-out
-- sender's email go to private.support_visible too (a request that names
-- the moderator, or comes from someone they deal with).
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
             -- A signed-out sender's address, for an admin to answer by email.
             'email', case when r.user_id is null then r.email end,
             'signed_in', r.bot_state = 'signed_in',
             'replies', coalesce((select jsonb_agg(jsonb_build_object('body', x.body, 'created_at', x.created_at,
                                                                      'staff_name', sp.display_name)
                                                   order by x.created_at, x.id)
                                    from private.support_replies x
                                    left join public.profiles sp on sp.id = x.staff_id
                                   where x.request_id = r.id), '[]'::jsonb))
             order by r.rank, r.sort_key, r.id)
      from (select s.*
              from (select q.*,
                           case when v_state = 'new'
                                then case q.topic when 'safety' then 0 when 'privacy' then 1 else 2 end
                                else 0 end as rank,
                           case when v_state = 'new' then extract(epoch from q.created_at)
                                else -extract(epoch from coalesce(q.done_at, q.created_at)) end as sort_key
                      from private.support_requests q
                     where q.state = v_state
                       and private.support_visible(v_me, q.topic, q.user_id, q.bot_state, q.message, q.email)) s
             order by s.rank, s.sort_key, s.id
             limit 200) r
      left join public.profiles p on p.id = r.user_id), '[]'::jsonb);
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. Grants
-- -----------------------------------------------------------------------------

revoke all on function private.jobs_review_hold() from public, anon, authenticated;
revoke all on function private.applications_guard_review() from public, anon, authenticated;
revoke all on function private.listing_visible(text) from public, anon, authenticated;
revoke all on function private.listing_chars(text) from public, anon, authenticated;
revoke all on function private.listing_tokens(text) from public, anon, authenticated;
revoke all on function private.listing_flexible_minutes(text) from public, anon, authenticated;
revoke all on function private.listing_fixed_min(text, date, date, time, time, date, text)
  from public, anon, authenticated;
revoke all on function private.listing_fixed_min(text, date, date, time, time, date) from public, anon, authenticated;
revoke all on function private.listing_pay_problem(text, numeric, text, date, date, date, numeric, numeric, time, time,
                                                   text)
  from public, anon, authenticated;
revoke all on function private.listing_pay_problem(text, numeric, text, date, date, date, numeric, numeric, time, time)
  from public, anon, authenticated;
revoke all on function private.listing_pay_problem(text, numeric, text, date, date, date, numeric, numeric)
  from public, anon, authenticated;
revoke all on function private.listing_problem(public.jobs, public.jobs) from public, anon, authenticated;
revoke all on function public.mod_support_queue(text) from public, anon, authenticated;
grant execute on function public.mod_support_queue(text) to authenticated;

-- jobs_review_hold runs as the client's role: the hash of the row it is
-- handed, nothing else.
revoke all on function private.listing_version(public.jobs) from public, anon, authenticated;
grant execute on function private.listing_version(public.jobs) to authenticated;
grant execute on function private.listing_problem(public.jobs, public.jobs) to authenticated;

notify pgrst, 'reload schema';
