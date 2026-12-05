-- Gigvanta: an employer's changes to a job or an application follow the same
-- rules online as in the app offline, and the workers they affect are told
-- in the same words. Online, other people's notifications come only from the
-- server (the app writes none for them), and the employer's device may not
-- know a worker's age, so the server decides. Earlier migrations are left
-- untouched.
--
-- 1. Raising a job's minimum age closes the pending and accepted
--    applications of workers now under it (work already under way is left to
--    finish); each worker is told why. Accepting or starting work with a
--    worker under the job's minimum age is refused, however the application
--    got there.
-- 2. Once someone is accepted or working, the pay can't go down or switch
--    between hourly and fixed (it can still go up). Any real change of pay
--    tells the pending, accepted and working applicants.
-- 3. Closing an open job tells its pending applicants; their applications
--    stay pending (the employer can still accept them).
-- 4. Declining a worker who was already accepted tells them their place was
--    cancelled, not that their application was not accepted.
--
-- The refusals use errcode 42501 (HTTP 403); the app recognises them by
-- their message ("minimum age", "pay can't go down") to explain them.

-- -----------------------------------------------------------------------------
-- Helpers
-- -----------------------------------------------------------------------------

-- A worker's conservative age, as public.viewer_max_age() counts the
-- caller's: (current year - birth year - 1); 999 when there is no limit to
-- apply (not a worker, or no birth year).
create or replace function private.worker_max_age(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    (select extract(year from now())::int - d.birth_year - 1
       from public.profiles p
       join public.private_details d on d.user_id = p.id
      where p.id = p_user and p.role = 'worker' and d.birth_year is not null),
    999);
$$;

revoke all on function private.worker_max_age(uuid) from public, anon, authenticated;

-- Pay as the app writes it (fmt::payment): Czech digit groups with a narrow
-- no-break space, a decimal comma and two decimals only when there are
-- cents, then " Kč", and "/h" for hourly pay. 1500.5 hourly -> "1 500,50 Kč/h".
create or replace function private.format_pay(p_type text, p_amount numeric)
returns text
language plpgsql immutable
set search_path = public, pg_temp
as $$
declare
  v_whole numeric := trunc(p_amount);
  v_cents int     := round((p_amount - trunc(p_amount)) * 100)::int;
  v_text  text;
begin
  v_text := reverse(regexp_replace(reverse(v_whole::text), '(\d{3})(?=\d)', '\1' || U&'\202F', 'g'));
  if v_cents <> 0 then v_text := v_text || ',' || lpad(v_cents::text, 2, '0'); end if;
  return v_text || ' Kč' || case when p_type = 'hourly' then '/h' else '' end;
end;
$$;

revoke all on function private.format_pay(text, numeric) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 1 + 2. Guards. They apply to what an app or website sends (anon or
-- authenticated), not to the server's own triggers: those run one trigger
-- level deeper.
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
  if (new.payment_type is distinct from old.payment_type or new.payment < old.payment)
     and exists (select 1 from public.applications a
                  where a.job_id = old.id and a.status in ('accepted', 'in_progress')) then
    raise exception 'pay can''t go down or change between hourly and fixed once someone is accepted'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_pay_guard() from public, anon, authenticated;

drop trigger if exists jobs_pay_guard on public.jobs;
create trigger jobs_pay_guard before update of payment, payment_type on public.jobs
  for each row execute function private.jobs_pay_guard();

-- Hiring someone under the job's minimum age: accepting them, starting work,
-- or a jump from pending straight to completed (steps taken offline arrive
-- as one; the accept among them would have been refused).
create or replace function private.applications_age_guard()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_min_age int;
begin
  if current_setting('role', true) not in ('anon', 'authenticated') or pg_trigger_depth() > 1 then
    return new;
  end if;
  if new.status is distinct from old.status
     and (new.status in ('accepted', 'in_progress') or (new.status = 'completed' and old.status = 'pending')) then
    select min_age into v_min_age from public.jobs where id = new.job_id;
    if private.worker_max_age(new.worker_id) < v_min_age then
      raise exception 'this worker is under the job''s minimum age of %', v_min_age using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.applications_age_guard() from public, anon, authenticated;

-- "applications_guard_age": after applications_guard (triggers fire in name
-- order), so a transition that isn't allowed at all is refused as such.
drop trigger if exists applications_guard_age on public.applications;
create trigger applications_guard_age before update of status on public.applications
  for each row execute function private.applications_age_guard();

-- -----------------------------------------------------------------------------
-- 1 + 2 + 3. What a saved job change does to its applicants
-- -----------------------------------------------------------------------------

create or replace function private.jobs_after_update()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_closed uuid[] := '{}';
begin
  -- 1. A raised age limit closes the applications of workers now under it.
  if new.min_age > old.min_age then
    perform set_config('gigvanta.closing_for_age', 'on', true);
    with closed as (
      update public.applications a set status = 'rejected'
       where a.job_id = new.id and a.status in ('pending', 'accepted')
         and private.worker_max_age(a.worker_id) < new.min_age
      returning a.worker_id)
    select coalesce(array_agg(worker_id), '{}') into v_closed from closed;
    perform set_config('gigvanta.closing_for_age', '', true);

    perform private.notify(w, 'application_status', 'Application closed',
                           format('"%s" is now only open to people aged %s or over, so your application was closed.',
                                  new.title, new.min_age),
                           new.id)
       from unnest(v_closed) w;
  end if;

  -- 2. A real change of pay tells everyone still waiting or working.
  if new.payment_type is distinct from old.payment_type or new.payment is distinct from old.payment then
    perform private.notify(a.worker_id, 'job', 'Pay changed',
                           format('The pay for "%s" is now %s.', new.title,
                                  private.format_pay(new.payment_type, new.payment)),
                           new.id)
       from public.applications a
      where a.job_id = new.id and a.status in ('pending', 'accepted', 'in_progress')
        and a.worker_id <> all (v_closed);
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

-- -----------------------------------------------------------------------------
-- 1 + 4. Application notifications (20261204000000_qa_fixes.sql section 1,
-- with two changes): an application closed by a raised age limit is told
-- about by jobs_after_update alone, and declining an accepted worker says
-- their place was cancelled.
-- -----------------------------------------------------------------------------

create or replace function private.applications_after()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_job    public.jobs%rowtype;
  v_worker text;
begin
  select * into v_job from public.jobs where id = new.job_id;
  select display_name into v_worker from public.profiles where id = new.worker_id;

  if tg_op = 'INSERT' then
    perform private.notify(v_job.employer_id, 'application', 'New application',
                           format('%s applied to "%s"', v_worker, v_job.title), new.job_id);
    return null;
  end if;

  if new.status is distinct from old.status then
    if new.status = 'withdrawn' then
      perform private.notify(v_job.employer_id, 'application_withdrawn', 'Application withdrawn',
                             format('%s withdrew from "%s"', v_worker, v_job.title), new.job_id);
    elsif new.status = 'pending' then
      -- reopened after a withdrawal -> employer
      perform private.notify(v_job.employer_id, 'application', 'New application',
                             format('%s applied again to "%s"', v_worker, v_job.title), new.job_id);
    elsif new.status = 'rejected' and current_setting('gigvanta.closing_for_age', true) = 'on' then
      null;   -- jobs_after_update says why
    elsif new.status = 'rejected' and old.status = 'accepted' then
      perform private.notify(new.worker_id, 'application_status', 'Place cancelled',
                             format('The employer cancelled your place on %s.', v_job.title), new.job_id);
    else
      perform private.notify(new.worker_id, 'application_status',
                             case new.status
                               when 'accepted'    then 'Application accepted'
                               when 'rejected'    then 'Application rejected'
                               when 'in_progress' then 'Job started'
                               when 'completed'   then 'Job completed'
                               else 'Application updated' end,
                             format('"%s": %s', v_job.title, replace(new.status, '_', ' ')), new.job_id);
    end if;

    if new.status = 'completed' then
      -- An hourly job is paid for the hours the employer confirmed.
      insert into public.transactions (application_id, amount, completed_at)
      values (new.id,
              case when v_job.payment_type = 'hourly' and new.hours is not null
                   then round(v_job.payment * new.hours, 2) else v_job.payment end,
              now())
      on conflict (application_id) do nothing;
    end if;
  end if;
  return null;
end;
$$;

revoke all on function private.applications_after() from public, anon, authenticated;

notify pgrst, 'reload schema';
