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

-- The new jobs of each saved search with a daily alert at p_now: (user_id,
-- search_id, job_ids, cutoff). A search counts while it was opened in the
-- last 90 days. Its new jobs were created after its last alert (or after it
-- was saved) and at least 3 hours before p_now (cutoff = p_now - 3 hours, so a
-- job hidden after early reports is rarely mailed), are visible to its owner
-- (job_visible_to) and match its filters as Find work would show them to the
-- owner now: their availability and skills, Prague's today. For someone
-- under 18, a job with a report still waiting for a moderator is left out.
-- At most 50 jobs per search, newest first; a search without one is left out.
create or replace function private.saved_search_digest(p_now timestamptz default now())
returns table (user_id uuid, search_id uuid, job_ids uuid[], cutoff timestamptz)
language sql stable
set search_path = ''
as $$
  with s as (
    select s.id, s.user_id, s.filters,
           coalesce(s.last_alert_at, s.created_at) as since,
           p_now - interval '3 hours' as cutoff,
           jsonb_build_object('availability', to_jsonb(d.availability), 'skills', coalesce(pr.skills, '')) as me,
           private.worker_max_age(s.user_id) < 18 as minor
      from public.saved_searches s
      join public.profiles pr on pr.id = s.user_id
      left join public.private_details d on d.user_id = s.user_id
     where s.alert = 'daily'
       and s.last_seen_at > p_now - interval '90 days'
  )
  select s.user_id, s.id, m.ids, s.cutoff
    from s
   cross join lateral (
     select array_agg(x.id order by x.created_at desc, x.id desc) as ids
       from (select j.id, j.created_at
               from public.jobs j
               join public.profiles p on p.id = j.employer_id
              where j.created_at > s.since
                and j.created_at <= s.cutoff
                and private.job_visible_to(j, s.user_id)
                and not (s.minor and exists (select 1 from public.reports r
                                              where r.target_kind = 'job' and r.target_id = j.id
                                                and r.resolution is null))
                and private.job_matches(s.filters, to_jsonb(j) || jsonb_build_object('employer_name', p.display_name),
                                        s.me, private.prague_today(p_now))
              order by j.created_at desc, j.id desc
              limit 50) x
   ) m
   where m.ids is not null;
$$;

revoke all on function private.saved_search_digest(timestamptz) from public, anon, authenticated;

notify pgrst, 'reload schema';
