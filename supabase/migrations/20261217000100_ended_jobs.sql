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

-- -----------------------------------------------------------------------------
-- 3. Closing past jobs each night
-- -----------------------------------------------------------------------------
--
-- Run by the database job gigvanta-past-jobs (section 5). The flag
-- gigvanta.closing_for_end tells jobs_after_update why the jobs close.

create or replace function private.close_past_jobs()
returns int
language plpgsql security definer
set search_path = ''
as $$
declare
  v_count int;
begin
  perform set_config('gigvanta.closing_for_end', 'on', true);
  update public.jobs j set status = 'closed'
   where j.status = 'open'
     and private.job_last_day(j.schedule_kind, j.start_date, j.end_date) < private.prague_today();
  get diagnostics v_count = row_count;
  perform set_config('gigvanta.closing_for_end', '', true);
  return v_count;
end;
$$;

revoke all on function private.close_past_jobs() from public, anon, authenticated;
grant execute on function private.close_past_jobs() to service_role;

-- -----------------------------------------------------------------------------
-- 4. What a job's change tells people: the latest definition
--    (20261208000000_age_frees_pay.sql), with the nightly close's wording
-- -----------------------------------------------------------------------------

create or replace function private.jobs_after_update()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_cancelled uuid[] := '{}';   -- were accepted: their place is cancelled
  v_closed    uuid[] := '{}';   -- were pending: their application is closed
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

    perform private.notify(w, 'application_status', 'Place cancelled',
                           format('"%s" is now only open to people aged %s or over, so your place was cancelled.',
                                  new.title, new.min_age),
                           new.id)
       from unnest(v_cancelled) w;
    perform private.notify(w, 'application_status', 'Application closed',
                           format('"%s" is now only open to people aged %s or over, so your application was closed.',
                                  new.title, new.min_age),
                           new.id)
       from unnest(v_closed) w;
  end if;

  -- 2. A real change of pay tells everyone still waiting or working (not
  -- those the age just closed out).
  if new.payment_type is distinct from old.payment_type or new.payment is distinct from old.payment then
    perform private.notify(a.worker_id, 'job', 'Pay changed',
                           format('The pay for "%s" is now %s.', new.title,
                                  private.format_pay(new.payment_type, new.payment)),
                           new.id)
       from public.applications a
      where a.job_id = new.id and a.status in ('pending', 'accepted', 'in_progress')
        and a.worker_id <> all (v_cancelled || v_closed);
  end if;

  -- 3. Closing an open job tells the people waiting on it. Closed by the
  -- nightly job (close_past_jobs) because its last day has passed, it says
  -- so, and the employer is told too.
  if old.status = 'open' and new.status = 'closed' then
    if coalesce(current_setting('gigvanta.closing_for_end', true), '') = 'on' then
      perform private.notify(a.worker_id, 'job_closed', 'Job closed',
                             format('"%s" is no longer taking applications. Its last day has passed.', new.title),
                             new.id)
         from public.applications a
        where a.job_id = new.id and a.status = 'pending';
      perform private.notify(new.employer_id, 'job_ended', 'Job ended',
                             format('"%s" has passed its last day and was closed.', new.title),
                             new.id);
    else
      perform private.notify(a.worker_id, 'job_closed', 'Job closed',
                             format('"%s" is no longer taking applications. The employer can still accept yours, '
                                    'or you can withdraw it from My applications.', new.title),
                             new.id)
         from public.applications a
        where a.job_id = new.id and a.status = 'pending';
    end if;
  end if;
  return null;
end;
$$;

revoke all on function private.jobs_after_update() from public, anon, authenticated;

drop trigger if exists jobs_after_update on public.jobs;
create trigger jobs_after_update after update of min_age, payment, payment_type, status on public.jobs
  for each row execute function private.jobs_after_update();

-- -----------------------------------------------------------------------------
-- 5. The nightly job
-- -----------------------------------------------------------------------------
--
-- Pure SQL (no pg_net, no Vault). cron.schedule replaces a job of the same
-- name, so this runs twice safely; where pg_cron can't be used, the owner
-- schedules it by hand (supabase/README.md). Neither may stop this migration.

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron with schema pg_catalog;
    perform cron.schedule('gigvanta-past-jobs', '47 2 * * *', 'select private.close_past_jobs();');
  else
    raise notice 'pg_cron is not available; schedule gigvanta-past-jobs by hand (supabase/README.md)';
  end if;
exception when others then
  raise notice 'pg_cron job not scheduled: %', sqlerrm;
end $$;
