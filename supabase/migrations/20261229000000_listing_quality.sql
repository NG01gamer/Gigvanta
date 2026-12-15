-- Listing quality: a job says what the work is, when it is and what it pays
--
-- A job that opens (posted open, a draft published) has to read like a real
-- job, and an edit of an open or closed job's title, description, schedule or
-- pay keeps to the same rules:
--
--   title        at least 8 characters and 2 words                 job_title_short
--   description  at least 120 characters and 20 words              job_description_short
--                not mostly the same words or letters, and not
--                just the title over again                          job_description_repetitive
--   schedule     a kind (1.0-1.2 apps send none); for one day or a
--                run of dates its days, and for those and every week
--                the start and end times (a weekly job's from date
--                stays optional: without one it starts now); for a
--                flexible job the "Schedule details" text            job_schedule_incomplete
--                at most 48 hours of work in any 7 days for a job
--                for people 18 or over (under 18 it stays 40 hours,
--                jobs_youth_hours)                                  job_schedule_unrealistic
--   pay          hourly: at least the Czech minimum hourly wage on
--                the job's last known day (134.40 Kc in 2026,
--                148.30 Kc from 1 January 2027) and at most
--                2,000 Kc; fixed: at most 200,000 Kc                job_pay_unrealistic
--
-- The rest of a schedule (dates not in the past, at most a year ahead, the
-- end after the start, shifts of 15 minutes to 12 hours) stays with
-- jobs_schedule_check (bad_schedule), which runs first; under 18 the hours
-- stay with jobs_youth_hours.
--
-- Existing jobs keep working: only what changes is checked (values compared,
-- as the desktop sync sends whole rows), a draft saves freely, and a closed
-- job opened again as it was is never refused. The rules are for the apps and
-- the website (anon and authenticated, as jobs_guard); admins' edits
-- (rpc/admin_update_job), the service role and SQL are not checked.
--
-- Every refusal is 400 (23514) with its hint and an English sentence that
-- names the numbers. The released apps (1.2, 1.3) don't show it: they show a
-- generic sentence, and for a refused insert they delete their own copy, so
-- 20261229000400_listing_support_checks.sql keeps such an insert as a draft
-- with a notice instead.
--
-- private.listing_rules holds the caps and a switch for test stacks, and
-- trusted_after for the review of new employers' first listings. The minimum
-- wage is a dated table (private.min_hourly_wage), so a new year's rate is a
-- new row. supabase/tests/fixtures/listing_quality_cases.json holds the same
-- rules and cases for the website (core/listingQuality.js) and the desktop
-- app (src/utils/ListingQuality.cpp).
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Settings and the minimum wage
-- -----------------------------------------------------------------------------

create table if not exists private.listing_rules (
  id               boolean primary key default true check (id),
  checks_on        boolean not null default true,
  hourly_max       numeric(12, 2) not null default 2000 check (hourly_max > 0),
  fixed_max        numeric(12, 2) not null default 200000 check (fixed_max > 0),
  adult_week_hours int not null default 48 check (adult_week_hours between 1 and 168),
  trusted_after    int not null default 1 check (trusted_after >= 0),
  youth_review     boolean not null default true
);
-- A stack that ran an earlier version of this file.
alter table private.listing_rules add column if not exists youth_review boolean not null default true;

insert into private.listing_rules (id) values (true) on conflict (id) do nothing;

alter table private.listing_rules enable row level security;
revoke all on table private.listing_rules from public, anon, authenticated;

create table if not exists private.min_hourly_wage (
  valid_from date primary key,
  czk        numeric(8, 2) not null check (czk > 0)
);

-- Nařízení vlády / sdělení MPSV 356/2025 Sb. (2026) and 171/2026 Sb. (2027).
insert into private.min_hourly_wage (valid_from, czk)
values ('2026-01-01', 134.40), ('2027-01-01', 148.30)
on conflict (valid_from) do nothing;

alter table private.min_hourly_wage enable row level security;
revoke all on table private.min_hourly_wage from public, anon, authenticated;

-- The rate in force on a day, with the day it came into force; no row before
-- the first rate.
create or replace function private.min_hourly_wage_on(p_day date)
returns table (valid_from date, czk numeric)
language sql stable security definer
set search_path = ''
as $$
  select w.valid_from, w.czk from private.min_hourly_wage w
   where w.valid_from <= p_day
   order by w.valid_from desc
   limit 1;
$$;

-- -----------------------------------------------------------------------------
-- 2. The rules, as pure functions (the website and the app keep the same)
-- -----------------------------------------------------------------------------

-- The text's tokens: runs of letters and digits, folded (lower case, accents
-- removed), in order.
create or replace function private.listing_tokens(p_text text)
returns text[]
language sql immutable security definer
set search_path = ''
as $$
  select coalesce(array_agg(m[1] order by n), '{}')
    from regexp_matches(private.fold(p_text), '([[:alpha:]0-9]+)', 'g') with ordinality as r(m, n);
$$;

-- Characters with white space around them left out.
create or replace function private.listing_chars(p_text text)
returns int
language sql immutable security definer
set search_path = ''
as $$
  select char_length(btrim(coalesce(p_text, ''), private.filter_space()));
$$;

-- job_title_short, job_description_short, job_description_repetitive or null.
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
  v_distinct int;
  v_joined  text;
  v_most    int;
  v_k       int;
  v_i       int;
  v_left    int := 0;
begin
  if private.listing_chars(p_title) < 8
     or (select count(*) from unnest(v_title) t where t ~ '[[:alpha:]]') < 2 then
    return 'job_title_short';
  end if;

  select coalesce(array_agg(t order by n), '{}') into v_words
    from unnest(v_tokens) with ordinality as u(t, n) where t ~ '[[:alpha:]]';
  v_n := cardinality(v_words);
  if private.listing_chars(p_description) < 120 or v_n < 20 then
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

-- job_schedule_incomplete, job_schedule_unrealistic or null, for a schedule
-- jobs_schedule_check has already accepted.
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

-- The day whose minimum wage an hourly job must pay: its last known day (one
-- day: the day; a run of dates: the last; every week: until, else from), and
-- never before today.
create or replace function private.listing_wage_day(p_kind text, p_start date, p_end date, p_today date)
returns date
language sql immutable
set search_path = ''
as $$
  select greatest(p_today, coalesce(case p_kind
                                      when 'once' then p_start
                                      when 'dates' then p_end
                                      when 'weekly' then coalesce(p_end, p_start)
                                    end, p_today));
$$;

-- job_pay_unrealistic or null: hourly pay under the minimum wage of the job's
-- wage day or over the hourly cap, a fixed pay over its cap.
create or replace function private.listing_pay_problem(p_type text, p_payment numeric, p_kind text, p_start date,
                                                       p_end date, p_today date, p_hourly_max numeric,
                                                       p_fixed_max numeric)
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
  elsif p_payment > p_fixed_max then
    return 'job_pay_unrealistic';
  end if;
  return null;
end;
$$;

-- 'January' .. 'December' for the refusal's English sentence.
create or replace function private.listing_day_text(p_day date)
returns text
language sql immutable
set search_path = ''
as $$
  select extract(day from p_day)::int || ' '
         || (array['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
                   'October', 'November', 'December'])[extract(month from p_day)::int]
         || ' ' || extract(year from p_day)::int;
$$;

-- -----------------------------------------------------------------------------
-- 3. The check (400, 23514)
-- -----------------------------------------------------------------------------

-- p_old is null for an insert. Raises the first problem; returns nothing.
create or replace function private.listing_check(p_new public.jobs, p_old public.jobs)
returns void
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
  v_day    date;
  v_from   date;
  v_min    numeric;
  v_msg    text;
begin
  select * into r from private.listing_rules where id;
  if not found or not r.checks_on or p_new.status not in ('open', 'closed') then
    return;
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
      raise exception using errcode = '23514', hint = v_hint,
        message = 'The title is too short: use at least 8 characters and 2 words that say what the work is.';
    elsif v_hint = 'job_description_short' then
      raise exception using errcode = '23514', hint = v_hint,
        message = 'The description is too short: write at least 120 characters and 20 words about the tasks, '
                  'the place, who the job suits and what to bring.';
    elsif v_hint = 'job_description_repetitive' then
      raise exception using errcode = '23514', hint = v_hint,
        message = 'The description repeats itself or the title: describe the tasks, the place, who the job '
                  'suits and what to bring.';
    end if;
  end if;

  if v_when then
    v_hint := private.listing_schedule_problem(p_new.schedule_kind, p_new.start_date, p_new.end_date,
                                               p_new.weekdays, p_new.start_time, p_new.end_time, p_new.duration,
                                               p_new.min_age, r.adult_week_hours);
    if v_hint = 'job_schedule_incomplete' then
      raise exception using errcode = '23514', hint = v_hint,
        message = 'Say when the work is: the date or the days with start and end times, or for a flexible job '
                  'how much time it takes. Older versions of the app can''t do this: update the app, or post '
                  'the job on gigvanta.eu.';
    elsif v_hint = 'job_schedule_unrealistic' then
      raise exception using errcode = '23514', hint = v_hint,
        message = format('A job can ask for at most %s hours of work in any 7 days.', r.adult_week_hours);
    end if;
  end if;

  if v_pay and private.listing_pay_problem(p_new.payment_type, p_new.payment, p_new.schedule_kind,
                                           p_new.start_date, p_new.end_date, private.prague_today(),
                                           r.hourly_max, r.fixed_max) is not null then
    if p_new.payment_type = 'hourly' then
      v_day := private.listing_wage_day(p_new.schedule_kind, p_new.start_date, p_new.end_date,
                                        private.prague_today());
      select w.valid_from, w.czk into v_from, v_min from private.min_hourly_wage_on(v_day) w;
      if v_min is not null and p_new.payment < v_min then
        v_msg := format('Hourly pay must be at least %s Kč, the Czech minimum wage from %s.',
                        to_char(v_min, 'FM999990.00'), private.listing_day_text(v_from));
      elsif p_new.payment > r.hourly_max then
        v_msg := format('Hourly pay can be at most %s Kč.', to_char(r.hourly_max, 'FM999999990'));
      end if;
    elsif p_new.payment > r.fixed_max then
      v_msg := format('A fixed pay can be at most %s Kč.', to_char(r.fixed_max, 'FM999999990'));
    end if;
    if v_msg is not null then
      raise exception using errcode = '23514', hint = 'job_pay_unrealistic', message = v_msg;
    end if;
  end if;
end;
$$;

-- Not security definer: current_user is the caller's role here (as in
-- jobs_guard), and the definer's inside rpc/admin_update_job. Named to run
-- after jobs_schedule_check and jobs_text_lock and before jobs_youth_hours.
create or replace function private.jobs_text_quality()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('anon', 'authenticated') then
    perform private.listing_check(new, case when tg_op = 'UPDATE' then old end);
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_text_quality on public.jobs;
create trigger jobs_text_quality before insert or update on public.jobs
  for each row execute function private.jobs_text_quality();

-- -----------------------------------------------------------------------------
-- 4. The switch for test stacks (service role only)
-- -----------------------------------------------------------------------------

-- set_listing_rules(checks_on, trusted_after, youth_review) -> the rules as
-- they are now. A null leaves that setting as it is. Production keeps the
-- defaults; test suites that post short jobs turn the checks off on their
-- own stack. trusted_after 0 turns off only the review of new employers'
-- listings; youth_review (default on) is the moderator's check of every job
-- open to people under 18 (private.listing_youth_review), which only a test
-- stack turns off.
drop function if exists public.set_listing_rules(boolean, int);
create or replace function public.set_listing_rules(p_checks_on boolean default null,
                                                    p_trusted_after int default null,
                                                    p_youth_review boolean default null)
returns jsonb
language plpgsql security definer
set search_path = ''
as $$
declare
  r private.listing_rules;
begin
  update private.listing_rules
     set checks_on = coalesce(p_checks_on, checks_on),
         trusted_after = coalesce(p_trusted_after, trusted_after),
         youth_review = coalesce(p_youth_review, youth_review)
   where id
  returning * into r;
  return jsonb_build_object('checks_on', r.checks_on, 'trusted_after', r.trusted_after,
                            'youth_review', r.youth_review,
                            'hourly_max', r.hourly_max, 'fixed_max', r.fixed_max,
                            'adult_week_hours', r.adult_week_hours);
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Grants
-- -----------------------------------------------------------------------------

revoke all on function private.min_hourly_wage_on(date) from public, anon, authenticated;
revoke all on function private.listing_tokens(text) from public, anon, authenticated;
revoke all on function private.listing_chars(text) from public, anon, authenticated;
revoke all on function private.listing_text_problem(text, text) from public, anon, authenticated;
revoke all on function private.listing_schedule_problem(text, date, date, smallint[], time, time, text, int, int)
  from public, anon, authenticated;
revoke all on function private.listing_wage_day(text, date, date, date) from public, anon, authenticated;
revoke all on function private.listing_pay_problem(text, numeric, text, date, date, date, numeric, numeric)
  from public, anon, authenticated;
revoke all on function private.listing_day_text(date) from public, anon, authenticated;
revoke all on function private.listing_check(public.jobs, public.jobs) from public, anon, authenticated;
revoke all on function private.jobs_text_quality() from public, anon, authenticated;
revoke all on function public.set_listing_rules(boolean, int, boolean) from public, anon, authenticated;
grant execute on function public.set_listing_rules(boolean, int, boolean) to service_role;

-- The trigger runs as the client's role and calls the check, which runs as
-- its owner. Signed-out visitors write no jobs (and keep only
-- private.shown_to_anon in schema private).
grant execute on function private.listing_check(public.jobs, public.jobs) to authenticated;

notify pgrst, 'reload schema';
