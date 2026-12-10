-- A job's youth hours also hold while someone under 18 is working it
--
-- The rule of 20261217000000_job_schedules.sql (section 4) is per job: a job
-- open to under-18s (min_age below 18) can't ask for work between 22:00 and
-- 06:00, a shift over 8 hours or over 40 hours in any 7 days. Raising min_age
-- to 18 cancels accepted places and closes pending applications
-- (20261217000100_ended_jobs.sql), but work that has started goes on. So a
-- single update that raised min_age and moved the times to the night left a
-- worker under 18 who had already started on a night job.
--
-- Now the same limits also apply to a job someone under 18 is working on
-- (an in_progress application whose worker may be under 18, by
-- private.worker_max_age), whatever its min_age. The refusal has its own hint,
-- youth_hours_started: setting the age to 18 doesn't help there.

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
  if new.start_time is null or new.end_time is null then
    return new;
  end if;
  -- Times within the limits are fine for anyone: nothing more to check.
  if not (new.start_time < time '06:00'
          or new.end_time > time '22:00'
          or new.end_time <= new.start_time
          or private.shift_minutes(new.start_time, new.end_time) > 480
          or coalesce(private.schedule_week_minutes(new.schedule_kind, new.start_date, new.end_date, new.weekdays,
                                                    new.start_time, new.end_time), 0) > 2400) then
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
