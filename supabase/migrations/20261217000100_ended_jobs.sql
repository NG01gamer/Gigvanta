-- Ended jobs: a job whose last day has passed.
--
-- A job's last day comes from its schedule (20261217000000_job_schedules.sql):
--   once    its date
--   dates   the last date of the run
--   weekly  its until date, if it has one
-- Flexible jobs, weekly jobs without an until date and jobs without a
-- schedule never end.
--
-- 1. A job whose last day is before today in Prague can't be opened again
--    (403, 42501, hint job_ended) until its dates move: the same save may set
--    the new dates, and the check reads the row as it would be stored.
--
-- Days are Prague's calendar (private.prague_today).
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. The last day
-- -----------------------------------------------------------------------------

create or replace function private.job_last_day(p_kind text, p_start date, p_end date)
returns date
language sql immutable
set search_path = ''
as $$
  select case p_kind
    when 'once' then p_start
    when 'dates' then p_end
    when 'weekly' then p_end
    else null
  end;
$$;

revoke all on function private.job_last_day(text, date, date) from public, anon, authenticated;
grant execute on function private.job_last_day(text, date, date) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 2. An ended job can't be opened again (403, 42501, hint job_ended)
-- -----------------------------------------------------------------------------
--
-- For every writer, on any save that sets status to open on a job that wasn't
-- open (closed or draft). A save that leaves an open job open is never
-- refused, so the apps that send the whole row keep working until the night
-- closes it.

create or replace function private.jobs_ended_guard()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.status = 'open' and old.status is distinct from 'open'
     and private.job_last_day(new.schedule_kind, new.start_date, new.end_date) < private.prague_today() then
    raise exception using errcode = '42501', hint = 'job_ended',
      message = 'This job''s last day has passed. Change the dates before you open it again.';
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_ended_guard() from public, anon, authenticated;

drop trigger if exists jobs_ended_guard on public.jobs;
create trigger jobs_ended_guard before update of status on public.jobs
  for each row execute function private.jobs_ended_guard();
