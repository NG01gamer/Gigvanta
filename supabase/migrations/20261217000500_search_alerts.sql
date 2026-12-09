-- Daily emails with new jobs for saved searches.
--
-- A saved search whose alert is 'daily' gets at most one email a day listing
-- the jobs posted since its last email that match its filters and that its
-- owner may see. The emails go through the notification email pipeline of
-- 20261216000100_email_sending.sql as a fourth group, alerts, planned after
-- every notification email of a run.
--
-- The filters are a copy of Find work's (website/js/core/jobFilter.js
-- filterJobs and filtersFromQuery), checked against the website's with the
-- shared cases in supabase/tests/fixtures/job_filter_cases.json.
--
-- private.email_texts, private.email_run and public.email_unsubscribe are
-- redefined from their bodies in 20261216000100_email_sending.sql and
-- 20261216000000_email_settings.sql, private.saved_searches_guard from
-- 20261217000400_saved_searches.sql. Additive only: existing tables keep their
-- columns, so apps that read with select=* keep working.
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Find work's filters in SQL
-- -----------------------------------------------------------------------------
--
-- Each function below follows its namesake in website/js/core/jobFilter.js or
-- website/js/core/schedule.js; a value the website ignores is ignored here.
-- A job is an object with the public.jobs columns as to_jsonb writes them
-- (dates 'YYYY-MM-DD', times 'HH:MM:SS', weekdays a number array) plus
-- employer_name.

-- 'Hlídání PSA' -> 'hlidani psa': decomposed (NFKD), lower case, the
-- combining marks U+0300-U+036F removed (every mark a Czech letter
-- decomposes to is in that range).
create or replace function private.fold(p_text text)
returns text
language sql immutable
set search_path = ''
as $$
  select regexp_replace(lower(normalize(coalesce(p_text, ''), NFKD)), E'[̀-ͯ]', '', 'g');
$$;

-- JavaScript's String.prototype.trim and \s: these characters are white space.
create or replace function private.filter_space()
returns text
language sql immutable
set search_path = ''
as $$
  select E'\t\n\u000b\f\r              '
         || E'    　﻿';
$$;

-- JavaScript's Number(text) for a filter value: white space around is
-- ignored, empty text is 0, a decimal number (with an exponent), Infinity,
-- or 0x / 0o / 0b digits; anything else is null (NaN).
create or replace function private.filter_number(p_text text)
returns double precision
language plpgsql immutable
set search_path = ''
as $$
declare
  v_text  text := btrim(p_text, private.filter_space());
  v_base  int;
  v_value numeric := 0;
  v_digit text;
begin
  if p_text is null then
    return null;
  end if;
  if v_text = '' then
    return 0;
  end if;
  if v_text ~ '^[+-]?Infinity$' then
    return case when v_text like '-%' then '-Infinity' else 'Infinity' end::double precision;
  end if;
  if v_text ~ '^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$' then
    begin
      return v_text::double precision;
    exception when numeric_value_out_of_range then
      -- Too large is Infinity, too small 0, as in JavaScript.
      if v_text ~ '[eE]-' then
        return 0;
      end if;
      return case when v_text like '-%' then '-Infinity' else 'Infinity' end::double precision;
    end;
  end if;
  v_base := case when v_text ~ '^0[xX][0-9a-fA-F]+$' then 16
                 when v_text ~ '^0[oO][0-7]+$' then 8
                 when v_text ~ '^0[bB][01]+$' then 2 end;
  if v_base is null then
    return null;
  end if;
  foreach v_digit in array regexp_split_to_array(lower(substr(v_text, 3)), '') loop
    v_value := v_value * v_base + strpos('0123456789abcdef', v_digit) - 1;
    if v_value > 1e309 then
      return 'Infinity';
    end if;
  end loop;
  return v_value::double precision;
end;
$$;

-- A date as the website reads one ('YYYY-MM-DD'), or null.
create or replace function private.filter_date(p_text text)
returns date
language plpgsql immutable
set search_path = ''
as $$
begin
  if p_text is null or p_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    return null;
  end if;
  return p_text::date;
exception when others then
  return null;
end;
$$;

-- '09:30:00' -> 570 (minutes from midnight); null when it isn't a time.
create or replace function private.filter_minutes(p_text text)
returns int
language sql immutable
set search_path = ''
as $$
  select m[1]::int * 60 + m[2]::int
    from (select regexp_match(p_text, '^([0-9]{1,2}):([0-9]{2})') as m) x;
$$;

-- The job's weekdays, each once and sorted; null when none.
create or replace function private.filter_weekdays(p_job jsonb)
returns int[]
language sql immutable
set search_path = ''
as $$
  select case when jsonb_typeof(p_job -> 'weekdays') = 'array' then
    (select nullif(array_agg(distinct d order by d), '{}')
       from (select private.filter_number(e #>> '{}') as v
               from jsonb_array_elements(p_job -> 'weekdays') e) x
      cross join lateral (select x.v::int as d) y
      where x.v = trunc(x.v) and abs(x.v) < 1e9)
  end;
$$;

-- The ISO weekdays the job works on, sorted; empty without a schedule
-- (schedule.js jobDays). A run of dates gives the weekdays of its first 7 days,
-- narrowed to its chosen weekdays.
create or replace function private.schedule_days(p_job jsonb)
returns int[]
language sql immutable
set search_path = ''
as $$
  with v as (
    select p_job ->> 'schedule_kind' as kind,
           private.filter_date(p_job ->> 'start_date') as s,
           private.filter_date(p_job ->> 'end_date') as e,
           private.filter_weekdays(p_job) as chosen
  )
  select case v.kind
    when 'once' then case when v.s is null then '{}' else array[extract(isodow from v.s)::int] end
    when 'weekly' then coalesce(v.chosen, '{}')
    when 'dates' then
      case when v.s is null or v.e is null or v.e < v.s then '{}'::int[]
           else coalesce((select array_agg(distinct x.d order by x.d)
                            from generate_series(0, least(v.e - v.s, 6)) i
                           cross join lateral (select extract(isodow from v.s + i)::int as d) x
                           where v.chosen is null or x.d = any (v.chosen)), '{}')
      end
    else '{}'
  end
  from v;
$$;

-- Find work's When filter: 'weekend', 'afterschool' or 'summer'
-- (schedule.js matchesWhen). Weekend: every working day is a Saturday or a
-- Sunday. After school: on a school day, within 14:00-20:00. Summer: within
-- 1 July - 31 August of one year.
create or replace function private.schedule_matches_when(p_job jsonb, p_when text)
returns boolean
language sql immutable
set search_path = ''
as $$
  with v as (
    select p_job ->> 'schedule_kind' as kind,
           private.schedule_days(p_job) as days,
           private.filter_minutes(p_job ->> 'start_time') as s,
           private.filter_minutes(p_job ->> 'end_time') as e,
           p_job ->> 'start_date' as sd,
           p_job ->> 'end_date' as ed
  ), summer as (
    select v.*,
           private.filter_date(v.sd) is not null and substr(v.sd, 6) collate "C" between '07-01' and '08-31'
             as s_in,
           private.filter_date(v.ed) is not null and substr(v.ed, 6) collate "C" between '07-01' and '08-31'
             as e_in
      from v
  )
  select coalesce(case
    when kind is null or kind not in ('once', 'dates', 'weekly', 'flexible') then false
    when p_when = 'weekend' then cardinality(days) > 0 and 6 <= all (days)
    when p_when = 'afterschool' then s is not null and e is not null and 5 >= any (days)
                                     and s >= 840 and e <= 1200 and e > s
    when p_when = 'summer' then case kind
      when 'once' then s_in
      when 'dates' then s_in and e_in and left(sd, 4) = left(ed, 4)
      when 'weekly' then s_in and e_in and left(sd, 4) = left(ed, 4)
      else false end
    else false
  end, false)
  from summer;
$$;

-- "Fits my week" (schedule.js fitsWeek): p_free holds codes like 'sat-am'. A
-- flexible job always fits, one without a schedule never does. On each of the
-- job's days every part of the day the shift touches (mornings 6-12,
-- afternoons 12-17, evenings 17-22) must be free; without times, at least one
-- part that day. A shift before 06:00, after 22:00 or overnight never fits.
create or replace function private.schedule_fits_week(p_job jsonb, p_free text[])
returns boolean
language sql immutable
set search_path = ''
as $$
  with v as (
    select p_job ->> 'schedule_kind' as kind,
           private.schedule_days(p_job) as days,
           private.filter_minutes(p_job ->> 'start_time') as s,
           private.filter_minutes(p_job ->> 'end_time') as e
  ), parts(part, starts, ends) as (
    values ('am', 360, 720), ('pm', 720, 1020), ('eve', 1020, 1320)
  ), free(day, part) as (
    select d, p.part
      from v cross join unnest(v.days) d cross join parts p
     where (case when d between 1 and 7
                 then (array['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'])[d] else 'undefined' end)
           || '-' || p.part = any (coalesce(p_free, '{}'))
  )
  select case
    when v.kind is null or v.kind not in ('once', 'dates', 'weekly', 'flexible') then false
    when v.kind = 'flexible' then true
    when cardinality(v.days) = 0 then false
    when v.s is null or v.e is null then
      not exists (select 1 from unnest(v.days) d where not exists (select 1 from free f where f.day = d))
    when v.e <= v.s or v.s < 360 or v.e > 1320 then false
    else not exists (select 1 from unnest(v.days) d cross join parts p
                      where v.s < p.ends and v.e > p.starts
                        and not exists (select 1 from free f where f.day = d and f.part = p.part))
  end
  from v;
$$;

-- The skills of a profile as "Matches my skills" uses them (jobFilter.js
-- skillItems): split on commas, trimmed, folded, at least 2 characters as
-- JavaScript counts them (a character outside the Basic Multilingual Plane
-- counts 2).
create or replace function private.skill_items(p_skills text)
returns text[]
language sql immutable
set search_path = ''
as $$
  select coalesce(array_agg(f.item order by o), '{}')
    from unnest(string_to_array(coalesce(p_skills, ''), ',')) with ordinality s(x, o)
   cross join lateral (select private.fold(btrim(s.x, private.filter_space())) as item) f
   where char_length(f.item) + char_length(regexp_replace(f.item, E'[^\U00010000-\U0010ffff]', '', 'g')) >= 2;
$$;

-- True when one of the profile's skills appears as a whole word or phrase in
-- the job's skills or title, folded (jobFilter.js skillMatch). Letters and
-- digits are word characters; anything else is a boundary.
create or replace function private.skill_match(p_skills text, p_job jsonb)
returns boolean
language sql immutable
set search_path = ''
as $$
  select exists (
    select 1
      from unnest(private.skill_items(p_skills)) i
     where private.fold(coalesce(p_job ->> 'skills', '') || E'\n' || coalesce(p_job ->> 'title', ''))
           ~ ('(^|[^[:alnum:]])' || regexp_replace(i, '([^[:alnum:]])', '\\\1', 'g') || '($|[^[:alnum:]])'));
$$;

-- Find work's filters (as a saved search keeps them: the address's keys and
-- texts) applied to one job: filtersFromQuery then filterJobs. p_me is
-- {"availability": [...] or null, "skills": "..."}; p_today is Prague's today.
-- A job whose last day is before p_today never matches. Hidden categories,
-- reports, age and blocks are job_visible_to's part.
create or replace function private.job_matches(p_filters jsonb, p_job jsonb, p_me jsonb, p_today date)
returns boolean
language plpgsql immutable
set search_path = ''
as $$
declare
  c_space    constant text := private.filter_space();
  v_f        jsonb := case when jsonb_typeof(p_filters) = 'object' then p_filters else '{}' end;
  v_kind     text := p_job ->> 'schedule_kind';
  v_last     text;
  v_q        text;
  v_words    text[];
  v_hay      text;
  v_category text;
  v_loc      text;
  v_area     text[];
  v_min      double precision;
  v_age      text;
  v_when     text;
begin
  -- Jobs whose last day has passed.
  v_last := nullif(case v_kind when 'once' then p_job ->> 'start_date'
                               when 'dates' then p_job ->> 'end_date'
                               when 'weekly' then p_job ->> 'end_date' end, '');
  if v_last is not null and v_last collate "C" < to_char(p_today, 'YYYY-MM-DD') collate "C" then
    return false;
  end if;

  -- when=weekend,afterschool,summer: each one given.
  foreach v_when in array array['weekend', 'afterschool', 'summer'] loop
    if v_when = any (string_to_array(coalesce(v_f ->> 'when', ''), ','))
       and not private.schedule_matches_when(p_job, v_when) then
      return false;
    end if;
  end loop;

  -- fit=1, once the person has set when they're free.
  if v_f ->> 'fit' = '1' and jsonb_typeof(p_me -> 'availability') = 'array'
     and not private.schedule_fits_week(p_job, array(select jsonb_array_elements_text(p_me -> 'availability'))) then
    return false;
  end if;

  -- myskills=1, once the profile has a skill of 2 characters or more.
  if v_f ->> 'myskills' = '1' and cardinality(private.skill_items(p_me ->> 'skills')) > 0
     and not private.skill_match(p_me ->> 'skills', p_job) then
    return false;
  end if;

  -- cat=<slug>
  v_category := case v_f ->> 'cat'
    when 'tutoring' then 'Tutoring' when 'programming' then 'Programming'
    when 'graphic-design' then 'Graphic design' when 'pet-sitting' then 'Pet sitting'
    when 'gardening' then 'Gardening' when 'photography' then 'Photography'
    when 'event-assistance' then 'Event assistance' when 'retail-assistance' then 'Retail assistance'
    when 'social-media' then 'Social media management' when 'freelancing' then 'Freelancing'
    when 'household-assistance' then 'Household assistance' end;
  if v_category is not null and (p_job ->> 'category') is distinct from v_category then
    return false;
  end if;

  -- loc=1..10 | prague | outside | <place slug>
  v_loc := v_f ->> 'loc';
  v_area := case v_loc
    when 'prague' then array['Praha 1', 'Praha 2', 'Praha 3', 'Praha 4', 'Praha 5', 'Praha 6', 'Praha 7',
                             'Praha 8', 'Praha 9', 'Praha 10']
    when 'outside' then array['Brno', 'Ostrava', 'Plzeň', 'Liberec', 'Olomouc', 'České Budějovice',
                              'Hradec Králové', 'Ústí nad Labem', 'Pardubice', 'Zlín', 'Jihlava', 'Karlovy Vary',
                              'Kladno', 'Jinde v ČR'] end;
  if v_area is null then
    v_area := case
      when v_loc ~ '^([1-9]|10)$' then array['Praha ' || v_loc]
      else (select array[p.place]
              from (values ('brno', 'Brno'), ('ostrava', 'Ostrava'), ('plzen', 'Plzeň'), ('liberec', 'Liberec'),
                           ('olomouc', 'Olomouc'), ('ceske-budejovice', 'České Budějovice'),
                           ('hradec-kralove', 'Hradec Králové'), ('usti-nad-labem', 'Ústí nad Labem'),
                           ('pardubice', 'Pardubice'), ('zlin', 'Zlín'), ('jihlava', 'Jihlava'),
                           ('karlovy-vary', 'Karlovy Vary'), ('kladno', 'Kladno'), ('elsewhere', 'Jinde v ČR'),
                           ('online', 'Online')) p(slug, place)
             where p.slug = v_loc)
    end;
  end if;
  if v_area is not null and not coalesce((p_job ->> 'location') = any (v_area), false) then
    return false;
  end if;

  -- remote=1: remote possible, or Online.
  if v_f ->> 'remote' = '1' and (p_job -> 'remote') is distinct from 'true'::jsonb
     and (p_job ->> 'location') is distinct from 'Online' then
    return false;
  end if;

  -- dur=hours|day|days|ongoing, oneoff=1 (hours or one day)
  if v_f ->> 'dur' in ('hours', 'day', 'days', 'ongoing')
     and (p_job ->> 'duration_kind') is distinct from (v_f ->> 'dur') then
    return false;
  end if;
  if v_f ->> 'oneoff' = '1' and not coalesce((p_job ->> 'duration_kind') in ('hours', 'day'), false) then
    return false;
  end if;

  -- exp=none|some|experienced, pay=hourly|fixed
  if v_f ->> 'exp' in ('none', 'some', 'experienced')
     and (p_job ->> 'experience_level') is distinct from (v_f ->> 'exp') then
    return false;
  end if;
  if v_f ->> 'pay' in ('hourly', 'fixed') and (p_job ->> 'payment_type') is distinct from (v_f ->> 'pay') then
    return false;
  end if;

  -- min=<a positive number>: pay at least that (a job without pay never).
  if v_f ->> 'min' <> '' then
    v_min := private.filter_number(v_f ->> 'min');
    if v_min > 0 and v_min < 'Infinity'
       and not coalesce(case when p_job ? 'payment' then coalesce(private.filter_number(p_job ->> 'payment'), 0) end
                        >= v_min, false) then
      return false;
    end if;
  end if;

  -- age=15..99: jobs open from that age or younger (no age counts as 15).
  v_age := v_f ->> 'age';
  if v_age ~ '^[0-9]{2}$' and v_age::int between 15 and 99
     and coalesce(nullif(private.filter_number(p_job ->> 'min_age'), 0), 15) > v_age::int then
    return false;
  end if;

  -- q=<words>: every word in the title, description, skills or employer's name.
  v_q := btrim(coalesce(v_f ->> 'q', ''), c_space);
  v_words := array(select w from regexp_split_to_table(private.fold(v_q), '[' || c_space || ']+') w where w <> '');
  if cardinality(v_words) > 0 then
    v_hay := private.fold(concat_ws(E'\n', nullif(p_job ->> 'title', ''), nullif(p_job ->> 'description', ''),
                                    nullif(p_job ->> 'skills', ''), nullif(p_job ->> 'employer_name', '')));
    if exists (select 1 from unnest(v_words) w where strpos(v_hay, w) = 0) then
      return false;
    end if;
  end if;

  return true;
end;
$$;

revoke all on function private.fold(text) from public, anon, authenticated;
revoke all on function private.filter_space() from public, anon, authenticated;
revoke all on function private.filter_number(text) from public, anon, authenticated;
revoke all on function private.filter_date(text) from public, anon, authenticated;
revoke all on function private.filter_minutes(text) from public, anon, authenticated;
revoke all on function private.filter_weekdays(jsonb) from public, anon, authenticated;
revoke all on function private.schedule_days(jsonb) from public, anon, authenticated;
revoke all on function private.schedule_matches_when(jsonb, text) from public, anon, authenticated;
revoke all on function private.schedule_fits_week(jsonb, text[]) from public, anon, authenticated;
revoke all on function private.skill_items(text) from public, anon, authenticated;
revoke all on function private.skill_match(text, jsonb) from public, anon, authenticated;
revoke all on function private.job_matches(jsonb, jsonb, jsonb, date) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Who may see a job, and the daily list of new jobs per saved search
-- -----------------------------------------------------------------------------

-- True when p_user, signed in, would find p_job on Find work: open, not
-- hidden, open to their age (private.worker_max_age; 999 for employers), not
-- their own, no block either way, not in a category they hid and not reported
-- by them. A private employer's jobs count: only anon is limited to public
-- employers. It reads the tables itself: public.is_blocked and
-- public.viewer_max_age answer for auth.uid(), which is empty in a cron job.
create or replace function private.job_visible_to(p_job public.jobs, p_user uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p_job.status = 'open'
     and not p_job.hidden
     and coalesce(p_job.min_age, 15) <= private.worker_max_age(p_user)
     and p_job.employer_id is distinct from p_user
     and not exists (select 1 from public.blocked_users b
                      where not b.deleted
                        and ((b.blocker_id = p_user and b.blocked_id = p_job.employer_id)
                             or (b.blocker_id = p_job.employer_id and b.blocked_id = p_user)))
     and not exists (select 1 from public.private_details d
                      where d.user_id = p_user and p_job.category = any (d.hidden_categories))
     and not exists (select 1 from public.reports r
                      where r.reporter_id = p_user and r.target_kind = 'job' and r.target_id = p_job.id);
$$;

revoke all on function private.job_visible_to(public.jobs, uuid) from public, anon, authenticated;

-- Which searches an alert email covered: all of each search's new jobs
-- (job_ids, also those it only counted), the ones it listed by title (shown;
-- none to someone under 18, who gets counts), and the cutoff the search was
-- planned with. Once Resend
-- has taken the email, the search's last_alert_at moves to that cutoff.
create table if not exists private.email_alert_items (
  email_id  uuid not null references private.emails (id) on delete cascade,
  search_id uuid not null references public.saved_searches (id) on delete cascade,
  job_ids   uuid[] not null,
  shown     uuid[] not null,
  cutoff    timestamptz not null,
  primary key (email_id, search_id)
);

create index if not exists email_alert_items_search_idx on private.email_alert_items (search_id);

revoke all on table private.email_alert_items from public, anon, authenticated;

-- The new jobs of each saved search with a daily alert at p_now: (user_id,
-- search_id, job_ids, cutoff, total). A search counts while it was opened in
-- the last 90 days. Its new jobs were created after its last alert (or after
-- it was saved), after the emails were first switched on
-- (email_config.sending_since) and at least 3 hours before p_now (cutoff =
-- p_now - 3 hours, so a job hidden after early reports is rarely mailed), are
-- visible to its owner (job_visible_to) and match its filters as Find work
-- would show them to the owner now: their availability and skills, Prague's
-- today. For someone who may be under 18 (by their birth year now or by an
-- earlier one, as the email decides), a job with a report still waiting for
-- a moderator is left out. A job already counted in an alert email Resend
-- took for that person is never new again, whichever search it came under.
-- All of a search's new jobs, newest first, and total, how many there are; a
-- search without one is left out. p_users, when given, narrows it to those
-- people's searches.
create or replace function private.saved_search_digest(p_now timestamptz default now(), p_users uuid[] default null)
returns table (user_id uuid, search_id uuid, job_ids uuid[], cutoff timestamptz, total int)
language sql stable
set search_path = ''
as $$
  with s as (
    select s.id, s.user_id, s.filters,
           greatest(coalesce(s.last_alert_at, s.created_at),
                    (select c.sending_since from private.email_config c where c.id)) as since,
           p_now - interval '3 hours' as cutoff,
           jsonb_build_object('availability', to_jsonb(d.availability), 'skills', coalesce(pr.skills, '')) as me,
           private.worker_max_age(s.user_id) < 18 or private.may_be_minor(s.user_id) as minor,
           array(select distinct x.j
                   from private.emails e
                   join private.email_alert_items i on i.email_id = e.id
                  cross join unnest(i.job_ids) x(j)
                  where e.user_id = s.user_id and e.grp = 'alerts' and e.state = 'sent') as mailed
      from public.saved_searches s
      join public.profiles pr on pr.id = s.user_id
      left join public.private_details d on d.user_id = s.user_id
     where s.alert = 'daily'
       and s.last_seen_at > p_now - interval '90 days'
       and (p_users is null or s.user_id = any (p_users))
  )
  select s.user_id, s.id, m.ids, s.cutoff, m.total
    from s
   cross join lateral (
     select array_agg(x.id order by x.created_at desc, x.id desc) as ids, count(*)::int as total
       from (select j.id, j.created_at
               from public.jobs j
               join public.profiles p on p.id = j.employer_id
              where j.status = 'open' and not j.hidden
                and j.created_at > s.since
                and j.created_at <= s.cutoff
                and j.id <> all (s.mailed)
                and private.job_visible_to(j, s.user_id)
                and not (s.minor and exists (select 1 from public.reports r
                                              where r.target_kind = 'job' and r.target_id = j.id
                                                and r.resolution is null))
                and private.job_matches(s.filters, to_jsonb(j) || jsonb_build_object('employer_name', p.display_name),
                                        s.me, private.prague_today(p_now))) x
   ) m
   where m.ids is not null;
$$;

revoke all on function private.saved_search_digest(timestamptz, uuid[]) from public, anon, authenticated;

-- The saved searches' guard: as in 20261217000400_saved_searches.sql, and a
-- search whose alert is switched from off to daily, or whose alerts were
-- paused (not opened for 90 days) and is opened again, moves its
-- last_alert_at to now (never back), so its next email holds only jobs posted
-- after that, not everything since it was saved or since its last email.
create or replace function private.saved_searches_guard()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  -- Every writer: the filters as the website keeps them in its address.
  if jsonb_typeof(new.filters) is distinct from 'object'
     or (select count(*) from jsonb_object_keys(new.filters)) > 15
     or exists (select 1 from jsonb_each(new.filters) f
                 where f.key !~ '^[a-z]{1,20}$'
                    or jsonb_typeof(f.value) <> 'string'
                    or char_length(f.value #>> '{}') > 200) then
    raise exception using errcode = '23514', hint = 'bad_filters',
      message = 'saved_searches.filters: at most 15 keys a-z (1-20 letters), each with text of at most 200 characters';
  end if;

  if not private.from_client() then
    return new;
  end if;

  if tg_op = 'INSERT' then
    -- Held until the request's transaction ends, so a second save at the
    -- same moment counts this one.
    perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text || ':saved_searches', 0));
    if (select count(*) from public.saved_searches s where s.user_id = auth.uid()) >= 10 then
      raise exception using errcode = '42501', hint = 'too_many_searches',
        message = 'You can keep up to 10 saved searches. Delete one first.';
    end if;
    new.created_at := now();
    new.last_seen_at := now();
    new.last_alert_at := null;
  else
    if new.id is distinct from old.id then
      raise exception 'id cannot change' using errcode = '42501', hint = 'id_fixed';
    end if;
    if new.user_id is distinct from old.user_id then
      raise exception 'user_id cannot change' using errcode = '42501', hint = 'id_fixed';
    end if;
    if new.last_seen_at is distinct from old.last_seen_at then
      new.last_seen_at := now();
    end if;
    new.last_alert_at := old.last_alert_at;
    -- Switched on (again), or opened after its alerts paused: its emails
    -- start with the jobs posted from now (the person has just seen the rest).
    if new.alert = 'daily'
       and (old.alert = 'off'
            or (new.last_seen_at is distinct from old.last_seen_at
                and old.last_seen_at <= now() - interval '90 days')) then
      new.last_alert_at := greatest(coalesce(old.last_alert_at, '-infinity'), now());
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.saved_searches_guard() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. The alert emails
-- -----------------------------------------------------------------------------

-- A fourth email group, alerts.
alter table private.emails drop constraint if exists emails_grp_check,
  add constraint emails_grp_check check (grp in ('applications', 'messages', 'account', 'alerts'));

-- How much of the quota's room the alert emails leave to the notification
-- emails: alerts go out in the morning, the others come all day, and the
-- daily quota counts the last 24 hours. With no limits it does nothing.
alter table private.email_config add column if not exists alerts_keep int not null default 25;
alter table private.email_config drop constraint if exists email_config_alerts_keep_check,
  add constraint email_config_alerts_keep_check check (alerts_keep >= 0);

-- Text for a link's query, as the website's URLSearchParams writes it: letters,
-- digits and * - . _ stay, a space is +, every other byte of its UTF-8 is %XX.
create or replace function private.email_query_text(p_text text)
returns text
language sql immutable
set search_path = ''
as $$
  select coalesce(string_agg(case
           when x.b between 48 and 57 or x.b between 65 and 90 or x.b between 97 and 122 or x.b in (42, 45, 46, 95)
             then chr(x.b)
           when x.b = 32 then '+'
           else '%' || upper(lpad(to_hex(x.b), 2, '0'))
         end, '' order by x.i), '')
    from (select i, get_byte(convert_to(coalesce(p_text, ''), 'UTF8'), i) as b
            from generate_series(0, octet_length(convert_to(coalesce(p_text, ''), 'UTF8')) - 1) i) x;
$$;

-- Where a saved search's alert links: Find work with its filters, opened as
-- that search (which counts as opening it): '#/jobs?when=weekend%2Csummer&saved=<id>'.
create or replace function private.email_search_link(p_search uuid, p_filters jsonb)
returns text
language sql immutable
set search_path = ''
as $$
  select '#/jobs?'
         || coalesce((select string_agg(private.email_query_text(f.key) || '=' || private.email_query_text(f.value), '&'
                                        order by f.o) || '&'
                        from jsonb_each_text(case when jsonb_typeof(p_filters) = 'object' then p_filters else '{}' end)
                             with ordinality f(key, value, o)), '')
         || 'saved=' || p_search;
$$;

revoke all on function private.email_query_text(text) from public, anon, authenticated;
revoke all on function private.email_search_link(uuid, jsonb) from public, anon, authenticated;

-- The alert emails due at p_now, one row per person: searches is
-- [{search_id, name, link, job_ids, shown, total, more, cutoff}], the person's
-- searches with new jobs (saved_search_digest) in the order they were saved.
-- Not in quiet hours (21:00 to 07:00 in Prague), only to a proven address, at
-- most one a Prague day (an alert email that failed counts too) and not once
-- the person has had 6 emails that day. People come in turn: whoever had an
-- alert email longest ago (or never) first, so when the quota has room for
-- only some of them, the others are first the next time. A job comes under
-- the first search of the email that has it. One email lists at most 10 jobs:
-- each search its jobs that no earlier search has, newest first (shown), and
-- more is how many of those it didn't list (total counts all its jobs).
create or replace function private.email_alerts_due(p_now timestamptz)
returns table (user_id uuid, searches jsonb)
language plpgsql stable
set search_path = ''
as $$
declare
  v_starts   timestamptz := date_trunc('day', p_now at time zone 'Europe/Prague') at time zone 'Europe/Prague';
  v_ends     timestamptz := (date_trunc('day', p_now at time zone 'Europe/Prague') + interval '1 day')
                            at time zone 'Europe/Prague';
  r          record;
  v_users    uuid[];
  v_user     uuid;
  v_covered  uuid[];
  v_left     int;
  v_cand     uuid[];
  v_shown    uuid[];
  v_searches jsonb;
begin
  if extract(hour from p_now at time zone 'Europe/Prague') not between 7 and 20 then
    return;
  end if;
  -- Who may get one today, before any job is matched.
  v_users := array(
    select distinct s.user_id
      from public.saved_searches s
     where s.alert = 'daily'
       and s.last_seen_at > p_now - interval '90 days'
       and private.email_address(s.user_id) is not null
       and not exists (select 1 from private.emails e
                        where e.user_id = s.user_id and e.grp = 'alerts'
                          and e.created_at >= v_starts and e.created_at < v_ends)
       and (select count(*) from private.emails e
             where e.user_id = s.user_id and e.state in ('sending', 'sent')
               and e.created_at >= v_starts and e.created_at < v_ends) < 6);
  if cardinality(v_users) = 0 then
    return;
  end if;
  for r in
    select d.user_id as who, d.search_id, d.job_ids, d.cutoff, d.total, s.name, s.filters,
           min(s.created_at) over (partition by d.user_id) as first_saved,
           (select max(e.created_at) from private.emails e
             where e.user_id = d.user_id and e.grp = 'alerts' and e.state in ('sending', 'sent')) as last_mailed
      from private.saved_search_digest(p_now, v_users) d
      join public.saved_searches s on s.id = d.search_id
     order by last_mailed asc nulls first, first_saved, d.user_id, s.created_at, s.id
  loop
    if v_user is distinct from r.who then
      if v_user is not null then
        user_id := v_user;
        searches := v_searches;
        return next;
      end if;
      v_user := r.who;
      v_covered := '{}';
      v_left := 10;
      v_searches := '[]';
    end if;
    -- A job an earlier search listed or counted is neither listed nor
    -- counted again (an earlier search counts jobs only once the 10 lines
    -- are taken, so nothing it counted could have been listed here).
    v_cand := array(select u.j from unnest(r.job_ids) with ordinality u(j, o) where u.j <> all (v_covered) order by u.o);
    v_shown := v_cand[1:v_left];
    v_covered := v_covered || v_cand;
    v_left := v_left - cardinality(v_shown);
    v_searches := v_searches || jsonb_build_array(jsonb_build_object(
      'search_id', r.search_id, 'name', r.name, 'link', private.email_search_link(r.search_id, r.filters),
      'job_ids', to_jsonb(r.job_ids), 'shown', to_jsonb(v_shown), 'total', r.total,
      'more', cardinality(v_cand) - cardinality(v_shown), 'cutoff', r.cutoff));
  end loop;
  if v_user is not null then
    user_id := v_user;
    searches := v_searches;
    return next;
  end if;
end;
$$;

revoke all on function private.email_alerts_due(timestamptz) from public, anon, authenticated;

-- One alert email to p_to, as email_compose writes the others (the same
-- wrapper and look, Czech first, then English, then the footer in both).
-- p_searches as email_alerts_due gives them. To an adult (p_adult), each
-- search's name, the titles of the jobs it lists (made safe, as now; each
-- links to the search), then "and n more". To anyone else, each search's
-- name and how many of its jobs are new and came under no earlier search of
-- the email (shown and more), with its link: no job titles. A search whose jobs all came under
-- an earlier one is left out. The button
-- opens the search when the email shows only one, else Saved searches. A
-- name that email_clean leaves out reads "One of your saved searches". The stop link
-- (g=alerts) turns off the alerts of every saved search of the account.
create or replace function private.email_compose_alerts(p_to text, p_user uuid, p_adult boolean, p_searches jsonb)
returns jsonb
language plpgsql stable
set search_path = ''
as $$
declare
  c_site    constant text := 'https://gigvanta.eu/';
  c_font    constant text := $f$'Inter', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif$f$;
  c_heading constant text := $f$'Space Grotesk', 'Inter', -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif$f$;
  v_t       jsonb := private.email_texts();
  v_w       jsonb := private.email_wrapper();
  v_shown   jsonb;
  v_count   int;
  v_subject text;
  v_link    text;
  v_stop    text;
  v_choose  text := c_site || '#/saved?tab=searches';
  v_privacy text := c_site || '#/privacy';
  v_search  jsonb;
  v_href    text;
  v_name    text;
  v_job     text;
  v_line    text;
  v_more    int;
  v_lang    text;
  v_html    text := '';
  v_text    text[] := '{}';
  v_foot    text := '';
  v_p       text;
  v_name_p  text;
  v_item_p  text;
  v_item_a  text;
  v_muted   text;
  v_faint   text;
  v_a       text;
begin
  -- The searches the email shows: not one whose jobs all came under an
  -- earlier search.
  v_shown := (select coalesce(jsonb_agg(e.value order by e.o), '[]')
                from jsonb_array_elements(coalesce(p_searches, '[]')) with ordinality e(value, o)
               where coalesce(jsonb_array_length(e.value -> 'shown'), 0) > 0
                  or coalesce((e.value ->> 'more')::int, 0) > 0);
  v_count := jsonb_array_length(v_shown);
  if v_count = 0 then
    raise exception 'email_compose_alerts: no searches';
  end if;
  v_subject := (v_t -> 'subject.alerts' ->> 'cs') || ' / ' || (v_t -> 'subject.alerts' ->> 'en');
  v_link := c_site || case when v_count = 1 then v_shown -> 0 ->> 'link' else '#/saved?tab=searches' end;
  v_stop := c_site || '#/email-off?t='
            || private.email_stop_token(coalesce(p_user, '00000000-0000-0000-0000-000000000000'::uuid))
            || '&g=alerts';

  -- The look of supabase/templates/confirmation.html, as in email_compose.
  v_p := '<p class="gv-text" style="margin:0 0 12px 0;font-family:' || c_font
         || ';font-size:16px;line-height:1.55;color:#111310;">';
  v_name_p := '<p class="gv-text" style="margin:16px 0 6px 0;font-family:' || c_font
              || ';font-size:16px;line-height:1.4;font-weight:700;color:#111310;">';
  v_item_p := '<p class="gv-text" style="margin:0 0 6px 0;font-family:' || c_font
              || ';font-size:16px;line-height:1.5;color:#111310;">';
  v_item_a := '" target="_blank" class="gv-text" style="color:#111310;text-decoration:underline;">';
  v_muted := '<p class="gv-muted" style="margin:0 0 20px 0;font-family:' || c_font
             || ';font-size:14px;line-height:1.55;color:#50564C;">';
  v_faint := '<p class="gv-faint" style="margin:0 0 8px 0;font-family:' || c_font
             || ';font-size:12px;line-height:1.55;color:#62675C;"';
  v_a := '" target="_blank" class="gv-faint" style="color:#62675C;text-decoration:underline;">';

  foreach v_lang in array array['cs', 'en'] loop
    if v_lang = 'cs' then
      v_html := v_html || '<tr><td class="gv-pad" style="padding:36px 36px 12px 36px;">' || chr(10)
        || '<h1 class="gv-text gv-h1" style="margin:0 0 16px 0;font-family:' || c_heading
        || ';font-size:28px;line-height:1.15;font-weight:700;letter-spacing:-0.5px;color:#111310;">'
        || private.email_html(v_t -> 'subject.alerts' ->> 'cs') || '</h1>' || chr(10);
    else
      v_html := v_html
        || '<tr><td class="gv-pad" style="padding:8px 36px 0 36px;"><table role="presentation" width="100%" '
        || 'cellpadding="0" cellspacing="0" border="0">' || chr(10)
        || '<tr><td class="gv-rule" style="border-top:1px solid #E2E2D9;font-size:1px;line-height:1px;height:1px;">'
        || '&nbsp;</td></tr></table>' || chr(10) || '</td></tr>' || chr(10)
        || '<tr><td class="gv-pad" lang="en" style="padding:28px 36px 24px 36px;">' || chr(10)
        || '<h2 class="gv-text" style="margin:0 0 16px 0;font-family:' || c_heading
        || ';font-size:24px;line-height:1.15;font-weight:700;letter-spacing:-0.5px;color:#111310;">'
        || private.email_html(v_t -> 'subject.alerts' ->> 'en') || '</h2>' || chr(10);
      v_text := v_text || array['', '---', ''];
    end if;
    v_text := v_text || array[v_t -> 'subject.alerts' ->> v_lang, '', v_t -> 'alerts.intro' ->> v_lang];
    v_html := v_html || v_p || private.email_html(v_t -> 'alerts.intro' ->> v_lang) || '</p>' || chr(10);

    for v_search in select e.value from jsonb_array_elements(v_shown) with ordinality e order by e.ordinality loop
      v_more := coalesce((v_search ->> 'more')::int, 0);
      v_href := c_site || (v_search ->> 'link');
      v_name := coalesce(private.email_clean(v_search ->> 'name', 60), v_t -> 'alerts.someSearch' ->> v_lang);
      v_html := v_html || v_name_p || private.email_html(v_name) || '</p>' || chr(10);
      v_text := v_text || array['', v_name];
      if p_adult then
        for v_job in
          select coalesce(private.email_clean(j.title, 80), v_t -> 'alerts.aJob' ->> v_lang)
            from jsonb_array_elements_text(v_search -> 'shown') with ordinality s(id, o)
            left join public.jobs j on j.id = s.id::uuid
           order by s.o
        loop
          v_html := v_html || v_item_p || '<a href="' || private.email_html(v_href) || v_item_a
                    || private.email_html(v_job) || '</a></p>' || chr(10);
          v_text := v_text || ('- ' || v_job || ': ' || v_href);
        end loop;
        if v_more > 0 then
          v_line := replace(v_t -> 'alerts.more' ->> v_lang, '{n}', v_more::text);
          v_html := v_html || v_item_p || '<a href="' || private.email_html(v_href) || v_item_a
                    || private.email_html(v_line) || '</a></p>' || chr(10);
          v_text := v_text || ('- ' || v_line || ': ' || v_href);
        end if;
      else
        v_line := replace(v_t -> 'alerts.count' ->> v_lang, '{n}',
                          (coalesce(jsonb_array_length(v_search -> 'shown'), 0)
                           + coalesce((v_search ->> 'more')::int, 0))::text);
        v_html := v_html || v_item_p || '<a href="' || private.email_html(v_href) || v_item_a
                  || private.email_html(v_line) || '</a></p>' || chr(10);
        v_text := v_text || (v_line || ': ' || v_href);
      end if;
    end loop;

    v_html := v_html
      || '<table role="presentation" cellpadding="0" cellspacing="0" border="0" style="margin:16px 0 12px 0;">' || chr(10)
      || case when v_lang = 'cs'
           then '<tr><td class="gv-btn" bgcolor="#C5F653" style="mso-padding-alt:13px 24px;background-color:#C5F653;'
                || 'border:1px solid #9CC52F;border-radius:8px;">'
           else '<tr><td class="gv-btn2" style="mso-padding-alt:13px 24px;border:1px solid #111310;border-radius:8px;">'
         end
      || '<a href="' || private.email_html(v_link) || '" target="_blank" style="display:inline-block;padding:13px 24px;'
      || 'font-family:' || c_font || ';font-size:16px;font-weight:600;line-height:20px;color:#111310;'
      || 'text-decoration:none;border-radius:8px;">' || private.email_html(v_t -> 'button' ->> v_lang)
      || '&nbsp;&rarr;</a></td></tr></table>' || chr(10)
      || '</td></tr>' || chr(10);
    v_text := v_text || array['', (v_t -> 'button' ->> v_lang) || ': ' || v_link];

    v_foot := v_foot || v_faint || case when v_lang = 'en' then ' lang="en"' else '' end || '>'
      || private.email_html(v_t -> 'alerts.why' ->> v_lang) || ' '
      || '<a href="' || private.email_html(v_stop) || v_a || private.email_html(v_t -> 'footer.stop' ->> v_lang)
      || '</a> &middot; <a href="' || private.email_html(v_choose) || v_a
      || private.email_html(v_t -> 'footer.choose' ->> v_lang)
      || '</a> &middot; <a href="' || private.email_html(v_privacy) || v_a
      || private.email_html(v_t -> 'footer.privacy' ->> v_lang) || '</a>. '
      || private.email_html(v_t -> 'footer.noreply' ->> v_lang) || '</p>' || chr(10);
  end loop;

  v_text := v_text || array['', '---', ''];
  foreach v_lang in array array['cs', 'en'] loop
    v_text := v_text || array[
      v_t -> 'alerts.why' ->> v_lang,
      (v_t -> 'footer.stop' ->> v_lang) || ': ' || v_stop,
      (v_t -> 'footer.choose' ->> v_lang) || ': ' || v_choose,
      (v_t -> 'footer.privacy' ->> v_lang) || ': ' || v_privacy,
      v_t -> 'footer.noreply' ->> v_lang,
      ''];
  end loop;

  return jsonb_build_object(
    'from', (select c.from_address from private.email_config c where c.id),
    'to', jsonb_build_array(p_to),
    'subject', v_subject,
    'html', replace(replace(v_w ->> 'head', '{{title}}', 'Gigvanta'), '{{preheader}}',
                    private.email_html((v_t -> 'alerts.intro' ->> 'cs') || ' / ' || (v_t -> 'alerts.intro' ->> 'en')))
            || v_html || (v_w ->> 'foot_open') || v_foot || (v_w ->> 'foot_close'),
    'text', array_to_string(v_text, chr(10)),
    'headers', jsonb_build_object('List-Unsubscribe', '<' || v_stop || '>'));
end;
$$;

revoke all on function private.email_compose_alerts(text, uuid, boolean, jsonb) from public, anon, authenticated;

-- Once Resend has taken an alert email (state sent), each search it covered
-- moves its last_alert_at to the cutoff it was planned with, never back: its
-- next email starts after that. An email that failed or was put back leaves
-- it as it was, so those jobs come again.
create or replace function private.emails_alert_sent()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  update public.saved_searches s
     set last_alert_at = greatest(coalesce(s.last_alert_at, '-infinity'), i.cutoff)
    from private.email_alert_items i
   where i.email_id = new.id and s.id = i.search_id;
  return null;
end;
$$;

revoke all on function private.emails_alert_sent() from public, anon, authenticated;

drop trigger if exists emails_alert_sent on private.emails;
create trigger emails_alert_sent
  after update of state on private.emails
  for each row
  when (new.grp = 'alerts' and new.state = 'sent' and old.state is distinct from 'sent')
  execute function private.emails_alert_sent();

-- The wording: as in 20261216000100_email_sending.sql, with the alert emails'
-- keys (subject.alerts, alerts.*).
create or replace function private.email_texts()
returns jsonb
language sql immutable
set search_path = ''
as $fn$
  select $texts${
  "subject.application": {"cs": "Nová přihláška na Gigvantě", "en": "New application"},
  "subject.accepted": {"cs": "Vaše přihláška byla přijata", "en": "Your application was accepted"},
  "subject.rejected": {"cs": "Vaše přihláška nebyla přijata", "en": "Your application wasn't accepted"},
  "subject.cancelled": {"cs": "Vaše místo bylo zrušeno", "en": "Your place was cancelled"},
  "subject.closed": {"cs": "Vaše přihláška byla uzavřena", "en": "Your application was closed"},
  "subject.message": {"cs": "Máte novou zprávu na Gigvantě", "en": "You have a new message"},
  "subject.verification": {"cs": "K vašemu ověření na Gigvantě", "en": "About your verification"},
  "subject.restricted": {"cs": "K vašemu účtu na Gigvantě", "en": "About your Gigvanta account"},
  "subject.jobHidden": {"cs": "Vaše nabídka je pozastavená po nahlášení", "en": "Your job is on hold after reports"},
  "subject.many.applications": {"cs": "Novinky k vašim přihláškám", "en": "News about your applications"},
  "subject.many.messages": {"cs": "Máte nové zprávy na Gigvantě", "en": "You have new messages"},
  "subject.many.account": {"cs": "K vašemu účtu na Gigvantě", "en": "About your Gigvanta account"},
  "preheader": {"cs": "Něco na Gigvantě na vás čeká.", "en": "Something on Gigvanta is waiting for you."},
  "line.application": {"cs": "Nová přihláška na nabídku „{job}“.", "en": "New application for “{job}”."},
  "line.application.named": {"cs": "{name}: nová přihláška na nabídku „{job}“.", "en": "{name} applied for “{job}”."},
  "line.application.nojob": {"cs": "Nová přihláška na jednu z vašich nabídek.", "en": "A new application for one of your jobs."},
  "line.accepted": {"cs": "Vaše přihláška na „{job}“ byla přijata.", "en": "Your application for “{job}” was accepted."},
  "line.accepted.nojob": {"cs": "Jedna z vašich přihlášek byla přijata.", "en": "One of your applications was accepted."},
  "line.rejected": {"cs": "Vaše přihláška na „{job}“ nebyla přijata.", "en": "Your application for “{job}” wasn't accepted."},
  "line.rejected.nojob": {"cs": "Jedna z vašich přihlášek nebyla přijata.", "en": "One of your applications wasn't accepted."},
  "line.cancelled": {"cs": "Vaše místo v nabídce „{job}“ bylo zrušeno.", "en": "Your place on “{job}” was cancelled."},
  "line.cancelled.nojob": {"cs": "Jedno z vašich míst bylo zrušeno.", "en": "One of your places was cancelled."},
  "line.closed": {"cs": "Vaše přihláška na „{job}“ byla uzavřena.", "en": "Your application for “{job}” was closed."},
  "line.closed.nojob": {"cs": "Jedna z vašich přihlášek byla uzavřena.", "en": "One of your applications was closed."},
  "line.removed": {"cs": "Nabídku, na kterou jste se přihlásili, zaměstnavatel odstranil, a tak byla vaše přihláška uzavřena.", "en": "A job you applied for was removed by the employer, so your application was closed."},
  "line.message.named": {"cs": "{name}: nová zpráva v chatu.", "en": "A new message from {name}."},
  "line.message": {"cs": "Nová zpráva v jednom z vašich chatů.", "en": "A new message in one of your chats."},
  "line.verification": {"cs": "Máme pro vás rozhodnutí o ověření.", "en": "There's news about your verification."},
  "line.restricted": {"cs": "Na vašem účtu je teď omezení.", "en": "There's a limit on your account now."},
  "line.jobHidden": {"cs": "Vaše nabídka „{job}“ je po nahlášení pozastavená, dokud ji neposoudí moderátor.", "en": "Your job “{job}” is on hold after reports until a moderator has reviewed it."},
  "line.jobHidden.nojob": {"cs": "Jedna z vašich nabídek je po nahlášení pozastavená, dokud ji neposoudí moderátor.", "en": "One of your jobs is on hold after reports until a moderator has reviewed it."},
  "more": {"cs": "a další ({n})", "en": "and {n} more"},
  "button": {"cs": "Otevřít na Gigvantě", "en": "Open on Gigvanta"},
  "orApp": {"cs": "nebo otevřete aplikaci Gigvanta", "en": "or open the Gigvanta app"},
  "safety": {"cs": "Držte se tématu práce a zůstaňte na Gigvantě: nesdílejte svou adresu, fotky ani jiné aplikace, nikdy nic neplaťte, scházejte se jen na veřejných místech a řekněte o tom rodiči nebo jinému dospělému, kterému věříte. Pokud vám něco nesedí, použijte v chatu Nahlásit nebo Zablokovat.", "en": "Keep it about the job and on Gigvanta: don't share your address, photos or other apps, never pay anything, meet only in public, and tell a parent or another adult you trust. If anything feels wrong, use Report or Block in the chat."},
  "footer.why": {"cs": "Tento e-mail dostáváte, protože máte účet na Gigvantě.", "en": "You get this email because you have a Gigvanta account."},
  "footer.stop": {"cs": "Zrušit tyto e-maily", "en": "Stop these emails"},
  "footer.choose": {"cs": "Vybrat, které e-maily dostáváte", "en": "Choose which emails you get"},
  "footer.privacy": {"cs": "Soukromí", "en": "Privacy"},
  "footer.noreply": {"cs": "Je to automatická zpráva, neodpovídejte na ni prosím.", "en": "This is an automatic message, so please don't reply to it."},
  "subject.alerts": {"cs": "Nové nabídky k vašim uloženým hledáním", "en": "New jobs for your saved searches"},
  "alerts.intro": {"cs": "Na Gigvantě přibyly nabídky, které odpovídají vašim uloženým hledáním.", "en": "There are new jobs on Gigvanta that match your saved searches."},
  "alerts.more": {"cs": "a další ({n})", "en": "and {n} more"},
  "alerts.count": {"cs": "Nové nabídky: {n}", "en": "New jobs: {n}"},
  "alerts.someSearch": {"cs": "Jedno z vašich uložených hledání", "en": "One of your saved searches"},
  "alerts.aJob": {"cs": "Jedna z nabídek", "en": "A job"},
  "alerts.why": {"cs": "Tento e-mail dostáváte, protože jste u uloženého hledání zapnuli e-maily.", "en": "You get this email because you turned on emails for a saved search."}
}$texts$::jsonb;
$fn$;

revoke all on function private.email_texts() from public, anon, authenticated;

-- True when p_mail would take a batch's request body (p_payload as JSON
-- text, ", " between emails) past 60,000 bytes; never for the first email.
create or replace function private.email_batch_full(p_payload jsonb, p_mail jsonb)
returns boolean
language sql immutable
set search_path = ''
as $$
  select jsonb_array_length(p_payload) > 0
     and octet_length(p_payload::text) + 2 + octet_length(p_mail::text) > 60000;
$$;

revoke all on function private.email_batch_full(jsonb, jsonb) from public, anon, authenticated;

-- The minute job: as in 20261216000100_email_sending.sql, then the alert
-- emails due at p_now, in the same batch, in the room the quota leaves after
-- the notification emails of the same run less alerts_keep (the share kept
-- for the notification emails still to come that day).
-- A batch's request body stays under 60,000 bytes: pg_net (0.14.x) stops
-- sending a body after its first 64 KB, so a bigger batch never reaches
-- Resend and fails after its retries. An email that would make it bigger is
-- left for the next minute's run, and so is everything after it (alerts
-- first, as they come last); one email alone always goes.
create or replace function private.email_run(p_now timestamptz default now())
returns jsonb
language plpgsql volatile
set search_path = ''
as $$
declare
  v_collect jsonb;
  v_missing text[];
  v_quota   int;
  v_limit   int;
  v_batch   uuid;
  v_payload jsonb := '[]';
  v_users   uuid[] := '{}';
  v_email   uuid;
  v_mail    jsonb;
  v_taken   int := 0;
  v_adult   boolean;
  v_full    boolean := false;
  d         record;
  a         record;
begin
  if not pg_try_advisory_xact_lock(2026121600) then
    raise notice 'Email run skipped: another run is still going.';
    return jsonb_build_object('busy', true);
  end if;

  v_collect := private.email_collect(p_now);
  if (v_collect ->> 'posted')::boolean then
    return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int, 'sent', 0,
                              'missing', to_jsonb(private.email_missing(p_now)));
  end if;

  v_missing := private.email_missing(p_now);
  if cardinality(v_missing) > 0 then
    raise notice 'Emails not sent: %', array_to_string(v_missing, '; ');
    return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int, 'sent', 0,
                              'missing', to_jsonb(v_missing));
  end if;

  v_quota := private.email_quota_left(p_now);
  v_limit := least(100, coalesce(v_quota, 100));
  if v_limit > 0 then
    insert into private.email_batches (created_at) values (p_now) returning id into v_batch;
    for d in select * from private.email_due(p_now) limit v_limit loop
      -- One email that can't be written is recorded as failed (so it is not
      -- planned again) and left out; the others still go.
      begin
        v_mail := private.email_compose(
          private.email_address(d.user_id), d.grp,
          (select p.role from public.profiles p where p.id = d.user_id),
          private.email_items_for(d.user_id, d.notification_ids),
          private.may_be_minor(d.user_id), d.user_id);
      exception when others then
        v_mail := null;
        raise notice 'Email for one group not written (%).', sqlstate;
      end;
      if v_mail is not null and private.email_batch_full(v_payload, v_mail) then
        v_full := true;
        exit;
      end if;
      insert into private.emails (user_id, grp, item_count, state, error, batch_id, batch_index, created_at,
                                  updated_at)
      values (d.user_id, d.grp, cardinality(d.notification_ids),
              case when v_mail is null then 'failed' else 'sending' end,
              case when v_mail is null then 'compose' end,
              case when v_mail is not null then v_batch end,
              case when v_mail is not null then jsonb_array_length(v_payload) end,
              p_now, now())
      returning id into v_email;
      insert into private.email_items (notification_id, email_id)
      select unnest(d.notification_ids), v_email;
      if v_mail is not null then
        v_payload := v_payload || jsonb_build_array(v_mail);
        v_users := v_users || d.user_id;
        -- Only an email that goes takes the quota's room.
        v_taken := v_taken + 1;
      end if;
    end loop;
    -- Then the alert emails, in the room that is left above alerts_keep: they
    -- are the first to wait when the quota runs low.
    for a in select * from private.email_alerts_due(p_now)
              limit greatest(0, least(v_limit - v_taken,
                                      v_quota - v_taken - (select c.alerts_keep from private.email_config c where c.id)))
    loop
      exit when v_full;
      v_adult := private.email_adult(a.user_id);
      begin
        v_mail := private.email_compose_alerts(private.email_address(a.user_id), a.user_id, v_adult, a.searches);
      exception when others then
        v_mail := null;
        raise notice 'Alert email not written (%).', sqlstate;
      end;
      if v_mail is not null and private.email_batch_full(v_payload, v_mail) then
        exit;
      end if;
      insert into private.emails (user_id, grp, item_count, state, error, batch_id, batch_index, created_at,
                                  updated_at)
      values (a.user_id, 'alerts',
              case when v_adult
                   then (select coalesce(sum(jsonb_array_length(x -> 'shown')), 0)
                           from jsonb_array_elements(a.searches) x)
                   else (select count(distinct j)
                           from jsonb_array_elements(a.searches) x
                          cross join jsonb_array_elements_text(x -> 'job_ids') j) end,
              case when v_mail is null then 'failed' else 'sending' end,
              case when v_mail is null then 'compose' end,
              case when v_mail is not null then v_batch end,
              case when v_mail is not null then jsonb_array_length(v_payload) end,
              p_now, now())
      returning id into v_email;
      insert into private.email_alert_items (email_id, search_id, job_ids, shown, cutoff)
      select v_email, (x ->> 'search_id')::uuid,
             array(select j::uuid from jsonb_array_elements_text(x -> 'job_ids') with ordinality e(j, o) order by o),
             case when v_adult
                  then array(select j::uuid from jsonb_array_elements_text(x -> 'shown') with ordinality e(j, o)
                              order by o)
                  else '{}' end,
             (x ->> 'cutoff')::timestamptz
        from jsonb_array_elements(a.searches) x;
      if v_mail is not null then
        v_payload := v_payload || jsonb_build_array(v_mail);
        v_users := v_users || a.user_id;
      end if;
    end loop;
    if jsonb_array_length(v_payload) = 0 then
      delete from private.email_batches b where b.id = v_batch;
    else
      update private.email_batches b set payload = v_payload, user_ids = v_users where b.id = v_batch;
      perform private.email_post(v_batch, p_now);
    end if;
  end if;

  return jsonb_build_object('busy', false, 'collected', (v_collect ->> 'collected')::int,
                            'sent', jsonb_array_length(v_payload), 'missing', '[]'::jsonb);
end;
$$;

revoke all on function private.email_run(timestamptz) from public, anon, authenticated;

-- The stop link: as in 20261216000000_email_settings.sql, and g=alerts turns
-- off the alerts of every saved search of the account (all does too).
create or replace function public.email_unsubscribe(p_token text, p_group text)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  if p_group is null or p_group not in ('applications', 'messages', 'account', 'alerts', 'all') then
    raise exception 'unknown email group' using errcode = '22023', hint = 'bad_group';
  end if;
  v_user := private.email_token_user(p_token);
  if v_user is null then
    raise exception 'this link is not valid' using errcode = 'PT403', hint = 'bad_link';
  end if;
  if p_group in ('alerts', 'all') then
    update public.saved_searches s set alert = 'off' where s.user_id = v_user and s.alert <> 'off';
  end if;
  if p_group = 'alerts' then
    return jsonb_build_object('group', p_group);
  end if;
  insert into public.email_settings as s (user_id, applications, messages, account)
  select p.id,
         case when p_group in ('applications', 'all') then 'off' else 'on' end,
         case when p_group in ('messages', 'all') then 'off' else 'on' end,
         case when p_group in ('account', 'all') then 'off' else 'on' end
    from public.profiles p
   where p.id = v_user
  on conflict (user_id) do update
     set applications = case when p_group in ('applications', 'all') then 'off' else s.applications end,
         messages     = case when p_group in ('messages', 'all') then 'off' else s.messages end,
         account      = case when p_group in ('account', 'all') then 'off' else s.account end;
  return jsonb_build_object('group', p_group);
end;
$$;

revoke all on function public.email_unsubscribe(text, text) from public, anon, authenticated;
grant execute on function public.email_unsubscribe(text, text) to anon, authenticated;

notify pgrst, 'reload schema';
