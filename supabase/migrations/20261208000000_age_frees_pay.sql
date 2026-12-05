-- Gigvanta: raising a job's minimum age past its only accepted worker frees
-- the pay in the same save, as the app does offline (JobsService editEffects
-- and updateJob), and an accepted worker closed out by the age hears that
-- their place was cancelled. 20261206010000_employer_rules.sql is already
-- deployed and is left untouched; this replaces two of its functions.
--
-- 1. The pay lock (pay can't go down or switch between hourly and fixed once
--    someone is accepted or working) no longer counts an accepted worker
--    whose place the same update's raised minimum age cancels. Work under
--    way always keeps the lock (it is left to finish), and so does an
--    accepted worker old enough for the new limit. The lock used to be
--    checked as the applications stood before the age closed them, so one
--    save raising the age and cutting the pay was refused.
-- 2. A raised age limit tells a worker who had been accepted "Place
--    cancelled" ('"<title>" is now only open to people aged N or over, so
--    your place was cancelled.'), and a pending applicant "Application
--    closed", as before. Neither hears "Pay changed" from the same save, and
--    each is told once (applications_after stays quiet for these, as before).
-- 3. A job edit and an application step saved at the same moment (accepting,
--    starting work) take turns: a pay cut or a raised age waits for an
--    application step already under way and then decides on its outcome, and
--    an application step waits for a job edit already under way. Both used to
--    read the applications as they stood when they started, so a pay cut went
--    through alongside an accept or a start, and a worker accepted while the
--    age was raised kept their place. Locks are always taken job first, then
--    its applications (an update of the job holds the job's row; the edit
--    then locks the job's applications in id order), and an application step
--    never locks the job. The app changes applications one row at a time, so
--    it never deadlocks here. A single request that changes several of a
--    job's applications at once, sent while the same job is being edited, can
--    lock them in another order: Postgres then aborts one of the two with
--    40P01 and rolls it back whole, so nothing is half-saved and the caller
--    can retry. That is the price of never letting a pay cut or an age raise
--    slip past an accept or start saved at the same moment.

-- -----------------------------------------------------------------------------
-- Helper for 3: a job edit locks the job's applications
-- -----------------------------------------------------------------------------

-- Locks every application of a job against changes until the caller's
-- transaction ends, waiting for any change to one of them that is still
-- being saved. Called while the job's own row is held (by the update being
-- checked), so the order is always job, then applications. A statement run
-- after this sees the applications as they are now (a new snapshot per
-- statement), not as they were when the update began.
create or replace function private.lock_job_applications(p_job uuid)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
begin
  perform 1 from public.applications a where a.job_id = p_job
    order by a.id
    for no key update;
end;
$$;

revoke all on function private.lock_job_applications(uuid) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 1. The pay lock
-- -----------------------------------------------------------------------------

create or replace function private.jobs_pay_guard()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if current_setting('role', true) not in ('anon', 'authenticated') or pg_trigger_depth() > 1 then
    return new;
  end if;
  if not (new.payment_type is distinct from old.payment_type or new.payment < old.payment) then
    return new;
  end if;
  -- Wait for any application step of this job still being saved, and hold
  -- the applications until this edit is saved (section 3). The check below
  -- then reads them as that step left them.
  perform private.lock_job_applications(old.id);
  if exists (select 1 from public.applications a
                  where a.job_id = old.id
                    and (a.status = 'in_progress'
                         or (a.status = 'accepted'
                             -- a place this update's raised age cancels
                             -- (jobs_after_update) doesn't hold the pay
                             and not (new.min_age > old.min_age
                                      and private.worker_max_age(a.worker_id) < new.min_age)))) then
    raise exception 'pay can''t go down or change between hourly and fixed once someone is accepted'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_pay_guard() from public, anon, authenticated;

-- The same trigger as before (before update of payment, payment_type); made
-- again so this file stands on its own.
drop trigger if exists jobs_pay_guard on public.jobs;
create trigger jobs_pay_guard before update of payment, payment_type on public.jobs
  for each row execute function private.jobs_pay_guard();

-- -----------------------------------------------------------------------------
-- 2. What a saved job change does to its applicants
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

  -- 3. Closing an open job tells the people waiting on it.
  if old.status = 'open' and new.status = 'closed' then
    perform private.notify(a.worker_id, 'job_closed', 'Job closed',
                           format('"%s" is no longer taking applications. The employer can still accept yours, '
                                  'or you can withdraw it from My applications.', new.title),
                           new.id)
       from public.applications a
      where a.job_id = new.id and a.status = 'pending';
  end if;
  return null;
end;
$$;

revoke all on function private.jobs_after_update() from public, anon, authenticated;

drop trigger if exists jobs_after_update on public.jobs;
create trigger jobs_after_update after update of min_age, payment, payment_type, status on public.jobs
  for each row execute function private.jobs_after_update();

notify pgrst, 'reload schema';
