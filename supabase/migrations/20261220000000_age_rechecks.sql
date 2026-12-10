-- A birth year made later checks the worker's applications again
--
-- A worker can move their birth year to a later year in Settings
-- (private.private_details_guard allows that direction), and an operator can
-- set it either way after a report. Then private.worker_max_age drops, but
-- nothing looked at the applications they already had. Raising a job's
-- min_age does (private.jobs_after_update, 20261217000100_ended_jobs.sql);
-- now a later birth year does the same from the worker's side. A worker no
-- longer fits a job when
--   (a) their age is under the job's min_age, or
--   (b) they may be under 18 and the job's times break the youth hours
--       (20261217000000_job_schedules.sql, section 4: work between 22:00 and
--       06:00, a shift over 8 hours, over 40 hours in any 7 days).
--
-- For each job they no longer fit:
--   * a pending application is closed and an accepted place cancelled (both
--     'rejected'), under gigvanta.closing_for_age as for a raised min_age, with
--     the job's applications locked first; the worker is told why in words
--     that say nothing they don't know (no other person's year, no number);
--   * work in progress is not ended. The employer is told that someone working
--     on the job no longer meets its age rules (not who, nor any age), and
--     what to do; the worker is told too. Only when this change made them stop
--     fitting, so saving again tells nobody twice.
-- Nothing happens when the year moves earlier, is cleared, or the worker
-- still fits. The job is not stuck: jobs_youth_hours keeps refusing times
-- over the limits while the work goes on (hint youth_hours_started), and the
-- employer can still change other fields, move the times within the limits,
-- or confirm completion.
--
-- The moderators' queue (public.mod_report_queue) lists reports only, one row
-- per reported item with the moderators' decisions on it; this is not a
-- report, so it is not put there.

-- -----------------------------------------------------------------------------
-- 1. The youth hours, as one test
-- -----------------------------------------------------------------------------

-- True when times ask for more than someone under 18 may work: between 22:00
-- and 06:00 (also any shift over midnight), a shift over 8 hours, or over 40
-- hours in any 7 days. False without times.
create or replace function private.outside_youth_hours(p_kind text, p_start date, p_end date,
                                                       p_weekdays smallint[], p_start_time time,
                                                       p_end_time time)
returns boolean
language sql immutable security definer
set search_path = ''
as $$
  select p_start_time is not null and p_end_time is not null
     and (p_start_time < time '06:00'
          or p_end_time > time '22:00'
          or p_end_time <= p_start_time
          or private.shift_minutes(p_start_time, p_end_time) > 480
          or coalesce(private.schedule_week_minutes(p_kind, p_start, p_end, p_weekdays,
                                                    p_start_time, p_end_time), 0) > 2400);
$$;

revoke all on function private.outside_youth_hours(text, date, date, smallint[], time, time)
  from public, anon, authenticated;

-- As in 20261218000000_youth_hours_started.sql, with the test above.
create or replace function private.jobs_youth_hours()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_started boolean;
begin
  if tg_op = 'UPDATE'
     and (new.min_age, new.schedule_kind, new.start_date, new.end_date, new.weekdays, new.start_time, new.end_time)
         is not distinct from
         (old.min_age, old.schedule_kind, old.start_date, old.end_date, old.weekdays, old.start_time, old.end_time) then
    return new;
  end if;
  -- Times within the limits (or none) are fine for anyone: nothing more to check.
  if not private.outside_youth_hours(new.schedule_kind, new.start_date, new.end_date, new.weekdays,
                                     new.start_time, new.end_time) then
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

revoke all on function private.jobs_youth_hours() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Whether a worker of a given age fits a job
-- -----------------------------------------------------------------------------

-- p_age as private.worker_max_age counts it (999: no limit).
create or replace function private.age_fits_job(p_age int, p_job public.jobs)
returns boolean
language sql immutable security definer
set search_path = ''
as $$
  select not (p_age < p_job.min_age
              or (p_age < 18
                  and private.outside_youth_hours(p_job.schedule_kind, p_job.start_date, p_job.end_date,
                                                  p_job.weekdays, p_job.start_time, p_job.end_time)));
$$;

revoke all on function private.age_fits_job(int, public.jobs) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. The check when a birth year changes
-- -----------------------------------------------------------------------------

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
                               format('"%s" has age rules that you no longer meet after the change to your '
                                      'year of birth, so your place was cancelled.', v_job.title),
                               v_job.id);
      else
        perform private.notify(new.user_id, 'application_status', 'Application closed',
                               format('"%s" has age rules that you no longer meet after the change to your '
                                      'year of birth, so your application was closed.', v_job.title),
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
                             format('"%s" has age rules that you no longer meet after the change to your year '
                                    'of birth. You can only do work the rules allow; the employer was asked to '
                                    'confirm completion once that is done, or now to end the work.', v_job.title),
                             v_job.id);
    end if;
  end loop;
  return null;
end;
$$;

revoke all on function private.private_details_age_rules() from public, anon, authenticated;

drop trigger if exists private_details_age_rules on public.private_details;
create trigger private_details_age_rules after insert or update of birth_year on public.private_details
  for each row execute function private.private_details_age_rules();
