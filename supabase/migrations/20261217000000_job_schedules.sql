-- Job schedules: when the work is.
--
-- A job can say when the work is, in one of four kinds:
--   once      one day (start_date), times optional
--   dates     a run of dates (start_date .. end_date, at most 31 days in all),
--             optionally only on some weekdays, times optional
--   weekly    the same weekdays every week, optionally from start_date and
--             until end_date, times optional
--   flexible  whenever suits; no dates, days or times
-- A job without a kind (every job from before this change, and every job the
-- 1.0-1.2 apps post) has none of the other five.
--
-- weekdays are ISO (1 = Monday .. 7 = Sunday). Times are whole minutes,
-- 00:00 to 23:59; end_time at or before start_time means the work ends the
-- next day. Dates are real days (no 'infinity'); a weekly job's until date is
-- at most 366 days after its from date, or after today without one.
--
-- The columns are nullable and appended at the end of jobs and public_jobs,
-- so `select=*` keeps every key the released apps and the website read.
-- The checks below run for every writer (apps, website, operator), but only
-- when a row is inserted or one of the six columns changes: older rows are
-- never refused for a save that leaves their schedule as it is, and a date
-- that has since passed is fine until it or the kind changes.
--
-- Day counts use plain dates (date + n), never timestamps, so a client's
-- time zone (PostgREST's `Prefer: timezone=`) can't change them.
--
-- A job open to people under 18 can't ask for night work, shifts over 8
-- hours or over 40 hours a week (section 4).
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Columns
-- -----------------------------------------------------------------------------

alter table public.jobs add column if not exists schedule_kind text;
alter table public.jobs add column if not exists start_date date;
alter table public.jobs add column if not exists end_date date;
alter table public.jobs add column if not exists weekdays smallint[];
alter table public.jobs add column if not exists start_time time;
alter table public.jobs add column if not exists end_time time;

alter table public.jobs drop constraint if exists jobs_schedule_kind_check;
alter table public.jobs add constraint jobs_schedule_kind_check
  check (schedule_kind in ('once', 'dates', 'weekly', 'flexible'));

grant select (schedule_kind, start_date, end_date, weekdays, start_time, end_time) on public.jobs to anon;

-- -----------------------------------------------------------------------------
-- 2. Helpers
-- -----------------------------------------------------------------------------

-- Today's date on Prague's calendar.
create or replace function private.prague_today(p_at timestamptz default now())
returns date
language sql stable
set search_path = ''
as $$
  select (p_at at time zone 'Europe/Prague')::date;
$$;

revoke all on function private.prague_today(timestamptz) from public, anon, authenticated;
grant execute on function private.prague_today(timestamptz) to authenticated, service_role;

-- Minutes from start to end; an end at or before the start is the next day.
-- Null when either is missing.
create or replace function private.shift_minutes(p_start time, p_end time)
returns int
language sql immutable
set search_path = ''
as $$
  select case
    when p_start is null or p_end is null then null
    else (extract(epoch from (p_end - p_start))::int / 60)
         + case when p_end <= p_start then 1440 else 0 end
  end;
$$;

revoke all on function private.shift_minutes(time, time) from public, anon, authenticated;
grant execute on function private.shift_minutes(time, time) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 3. The checks (400, 23514, hint bad_schedule)
-- -----------------------------------------------------------------------------

create or replace function private.jobs_schedule_check()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_today date := private.prague_today();
  v_start_changed boolean;
  v_end_changed boolean;
  v_shift int;
  v_reason text;
begin
  if tg_op = 'INSERT' then
    v_start_changed := true;
    v_end_changed := true;
  else
    if (new.schedule_kind, new.start_date, new.end_date, new.weekdays, new.start_time, new.end_time)
       is not distinct from
       (old.schedule_kind, old.start_date, old.end_date, old.weekdays, old.start_time, old.end_time) then
      return new;
    end if;
    -- A new kind gives the dates it keeps a new meaning: check them again.
    v_start_changed := new.start_date is distinct from old.start_date
                       or new.schedule_kind is distinct from old.schedule_kind;
    v_end_changed := new.end_date is distinct from old.end_date
                     or new.schedule_kind is distinct from old.schedule_kind;
  end if;

  if (new.start_date is not null and not isfinite(new.start_date))
     or (new.end_date is not null and not isfinite(new.end_date)) then
    v_reason := 'a date must be a real day';
  elsif new.schedule_kind is null or new.schedule_kind = 'flexible' then
    if num_nonnulls(new.start_date, new.end_date, new.weekdays, new.start_time, new.end_time) > 0 then
      v_reason := 'a job without set dates has no dates, weekdays or times';
    end if;
  elsif new.schedule_kind = 'once' then
    if new.start_date is null then
      v_reason := 'a one-day job needs its date';
    elsif new.end_date is not null or new.weekdays is not null then
      v_reason := 'a one-day job has no end date or weekdays';
    end if;
  elsif new.schedule_kind = 'dates' then
    if new.start_date is null or new.end_date is null then
      v_reason := 'a run of dates needs its first and last day';
    elsif new.end_date <= new.start_date then
      v_reason := 'the last day must come after the first';
    elsif new.end_date - new.start_date > 30 then
      v_reason := 'a run of dates is at most 31 days';
    elsif new.weekdays is not null and cardinality(new.weekdays) > 0
          and not exists (select 1
                            from generate_series(0, new.end_date - new.start_date) i
                           where extract(isodow from new.start_date + i)::int = any (new.weekdays)) then
      v_reason := 'none of the weekdays falls within the dates';
    end if;
  elsif new.schedule_kind = 'weekly' then
    if new.weekdays is null then
      v_reason := 'a weekly job needs its weekdays';
    elsif new.start_date is not null and new.end_date is not null then
      if new.end_date < new.start_date then
        v_reason := 'the until date must not come before the from date';
      elsif new.end_date - new.start_date > 366 then
        v_reason := 'from and until are at most 366 days apart';
      end if;
    end if;
  else
    v_reason := 'the kind is once, dates, weekly or flexible';
  end if;

  if v_reason is null and new.weekdays is not null then
    if cardinality(new.weekdays) = 0 or array_ndims(new.weekdays) <> 1 then
      v_reason := 'weekdays must not be empty';
    elsif array_position(new.weekdays, null) is not null
          or exists (select 1 from unnest(new.weekdays) w where w < 1 or w > 7) then
      v_reason := 'weekdays are 1 (Monday) to 7 (Sunday)';
    elsif (select count(distinct w) from unnest(new.weekdays) w) <> cardinality(new.weekdays) then
      v_reason := 'each weekday only once';
    end if;
  end if;

  if v_reason is null then
    if (new.start_time is null) <> (new.end_time is null) then
      v_reason := 'a start time needs an end time, and the other way round';
    elsif new.start_time = time '24:00' or new.end_time = time '24:00'
          or extract(second from new.start_time) <> 0 or extract(second from new.end_time) <> 0 then
      v_reason := 'times are whole minutes from 00:00 to 23:59';
    else
      v_shift := private.shift_minutes(new.start_time, new.end_time);
      if v_shift is not null and (v_shift < 15 or v_shift > 720) then
        v_reason := 'a shift is from 15 minutes to 12 hours';
      end if;
    end if;
  end if;

  if v_reason is null then
    if v_start_changed and new.start_date is not null and new.start_date < v_today then
      v_reason := 'the date has already passed';
    elsif v_end_changed and new.end_date is not null and new.end_date < v_today then
      v_reason := 'the end date has already passed';
    elsif v_start_changed and new.start_date is not null and new.start_date > v_today + 365 then
      v_reason := 'the date is at most a year ahead';
    elsif v_end_changed and new.schedule_kind = 'weekly' and new.start_date is null
          and new.end_date > v_today + 366 then
      v_reason := 'the until date is at most 366 days ahead';
    end if;
  end if;

  if v_reason is not null then
    raise exception using errcode = '23514', hint = 'bad_schedule',
      message = 'bad schedule: ' || v_reason;
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_schedule_check() from public, anon, authenticated;

drop trigger if exists jobs_schedule_check on public.jobs;
create trigger jobs_schedule_check before insert or update on public.jobs
  for each row execute function private.jobs_schedule_check();

-- -----------------------------------------------------------------------------
-- 4. Hours for people under 18 (403, 42501, hint youth_hours)
-- -----------------------------------------------------------------------------
--
-- A job open to people under 18 (min_age below 18) can't ask for work between
-- 22:00 and 06:00, a shift over 8 hours, or over 40 hours in any 7 days. Only
-- jobs with times are checked: without times there is nothing to count. The
-- rule is per job. It runs for every writer when a job is posted or its
-- min_age or schedule changes, so rows from before it are kept as they are.

-- The most minutes of work a schedule asks for in any 7 days, or null without
-- times. weekly: days x shift; dates: the busiest 7 consecutive days of the
-- run (its days on the chosen weekdays, or every day without weekdays).
create or replace function private.schedule_week_minutes(p_kind text, p_start date, p_end date,
                                                         p_weekdays smallint[], p_start_time time,
                                                         p_end_time time)
returns int
language plpgsql immutable
set search_path = ''
as $$
declare
  v_shift int := private.shift_minutes(p_start_time, p_end_time);
  v_day date;
  v_days int;
  v_most int := 0;
begin
  if v_shift is null then
    return null;
  elsif p_kind = 'once' then
    return v_shift;
  elsif p_kind = 'weekly' then
    return coalesce(cardinality(p_weekdays), 0) * v_shift;
  elsif p_kind = 'dates' and isfinite(p_start) and isfinite(p_end) and p_end >= p_start then
    -- A run is at most 31 days, so at most 31 windows of 7 days. Plain date
    -- arithmetic: the session's time zone plays no part.
    for v_day in select p_start + i from generate_series(0, least(p_end - p_start, 30)) i loop
      select count(*)::int into v_days
        from generate_series(0, least(6, p_end - v_day)) k
       where p_weekdays is null or extract(isodow from v_day + k)::int = any (p_weekdays);
      v_most := greatest(v_most, v_days);
    end loop;
    return v_most * v_shift;
  end if;
  return null;
end;
$$;

revoke all on function private.schedule_week_minutes(text, date, date, smallint[], time, time)
  from public, anon, authenticated;
grant execute on function private.schedule_week_minutes(text, date, date, smallint[], time, time)
  to authenticated, service_role;

create or replace function private.jobs_youth_hours()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE'
     and (new.min_age, new.schedule_kind, new.start_date, new.end_date, new.weekdays, new.start_time, new.end_time)
         is not distinct from
         (old.min_age, old.schedule_kind, old.start_date, old.end_date, old.weekdays, old.start_time, old.end_time) then
    return new;
  end if;
  if new.min_age is null or new.min_age >= 18 or new.start_time is null or new.end_time is null then
    return new;
  end if;
  if new.start_time < time '06:00'
     or new.end_time > time '22:00'
     or new.end_time <= new.start_time
     or private.shift_minutes(new.start_time, new.end_time) > 480
     or coalesce(private.schedule_week_minutes(new.schedule_kind, new.start_date, new.end_date, new.weekdays,
                                               new.start_time, new.end_time), 0) > 2400 then
    raise exception using errcode = '42501', hint = 'youth_hours',
      message = 'Work between 22:00 and 06:00, shifts over 8 hours and over 40 hours a week are only for '
                'people 18 or over on Gigvanta. Set the minimum age to 18, or change the times.';
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_youth_hours() from public, anon, authenticated;

-- Named to run after jobs_schedule_check, so a schedule is first checked as a
-- schedule.
drop trigger if exists jobs_youth_hours on public.jobs;
create trigger jobs_youth_hours before insert or update on public.jobs
  for each row execute function private.jobs_youth_hours();

-- -----------------------------------------------------------------------------
-- 5. public_jobs: the latest definition (20261214000100_verification.sql), with
--    the schedule at the end
-- -----------------------------------------------------------------------------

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
  left join lateral (
    select round(avg(rv.rating)::numeric, 2) as avg_rating, count(*)::int as review_count
      from public.reviews rv where rv.target_id = j.employer_id
  ) r on true
 where j.status = 'open' and not j.hidden;

grant select on public.public_jobs to anon, authenticated;

notify pgrst, 'reload schema';
