-- MicroWork: fixes from the December QA round. Each section names the
-- problem it fixes; earlier migrations are left untouched.

-- -----------------------------------------------------------------------------
-- 1. Withdrawing an application is no longer final: the worker may apply to
--    the same job again (while it is still open to them), which reopens the
--    one application row per job and worker as pending with a new cover
--    message. The employer is told about it as a new application.
--
--   worker:   pending | accepted -> withdrawn; withdrawn -> pending (job open);
--             may edit cover_message while pending or when reopening
--   employer: unchanged (see 20261203010000_spec_fields.sql)
-- -----------------------------------------------------------------------------

-- Section 5's column (hours worked on an hourly job), used by the functions below.
alter table public.applications add column if not exists hours numeric(6, 2)
  check (hours is null or (hours > 0 and hours <= 1000));

create or replace function private.applications_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_is_employer boolean;
  v_reopening boolean := false;
begin
  if current_user not in ('anon', 'authenticated') then return new; end if;

  if tg_op = 'INSERT' then
    if new.status <> 'pending' then
      raise exception 'new applications must be pending' using errcode = '42501';
    end if;
    if new.hours is not null then
      raise exception 'hours are set when the job is completed' using errcode = '42501';
    end if;
    return new;
  end if;

  if new.job_id is distinct from old.job_id or new.worker_id is distinct from old.worker_id then
    raise exception 'applications.job_id/worker_id cannot change' using errcode = '42501';
  end if;
  v_is_employer := private.is_job_employer(old.job_id);

  if new.status is distinct from old.status then
    if v_uid = old.worker_id then
      v_reopening := old.status = 'withdrawn' and new.status = 'pending';
      if v_reopening and not private.job_open_for_viewer(old.job_id) then
        raise exception 'this job is no longer accepting applications' using errcode = '42501';
      end if;
      if not (v_reopening or (new.status = 'withdrawn' and old.status in ('pending', 'accepted'))) then
        raise exception 'workers can only withdraw a pending or accepted application, or apply again after withdrawing'
          using errcode = '42501';
      end if;
    elsif v_is_employer then
      if not ((old.status = 'pending'     and new.status in ('accepted', 'in_progress', 'completed', 'rejected'))
           or (old.status = 'accepted'    and new.status in ('in_progress', 'completed', 'rejected'))
           or (old.status = 'in_progress' and new.status = 'completed')) then
        raise exception 'employer cannot change status from % to %', old.status, new.status using errcode = '42501';
      end if;
    else
      raise exception 'not allowed' using errcode = '42501';
    end if;
  end if;

  -- Hours worked (hourly jobs) are set by the employer when confirming
  -- completion, and never changed afterwards (see section 5).
  if new.hours is distinct from old.hours
     and not (v_is_employer and new.status = 'completed' and old.status <> 'completed') then
    raise exception 'hours can only be set by the employer when confirming completion' using errcode = '42501';
  end if;

  if new.cover_message is distinct from old.cover_message
     and not (v_uid = old.worker_id and (old.status = 'pending' or v_reopening)) then
    raise exception 'cover_message can only be edited by the worker while pending' using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function private.applications_guard() from public, anon, authenticated;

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
      -- An hourly job is paid for the hours the employer confirmed (section 5).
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

-- -----------------------------------------------------------------------------
-- 2. An employer can delete their own job. Deleting used to happen only on
--    the employer's device: clients had no DELETE right on jobs, so the job
--    stayed open on the server for every worker and came back on the next
--    sync. Deleting is allowed while no work on the job is under way or done
--    and it has no reviews (as the app checks; otherwise close it). Workers
--    with a pending or accepted application are told the job was removed,
--    and conversations about the job are kept (detached from it) where that
--    doesn't collide with the pair's general conversation.
-- -----------------------------------------------------------------------------

create or replace function private.job_deletable(p_job uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from public.jobs j where j.id = p_job and j.employer_id = auth.uid())
     and not exists (select 1 from public.applications a
                      where a.job_id = p_job and a.status in ('in_progress', 'completed'))
     and not exists (select 1 from public.reviews r where r.job_id = p_job);
$$;

revoke all on function private.job_deletable(uuid) from public, anon;
grant execute on function private.job_deletable(uuid) to authenticated;

drop policy if exists jobs_delete_own on public.jobs;
create policy jobs_delete_own on public.jobs
  for delete to authenticated
  using (employer_id = (select auth.uid()) and private.job_deletable(id));

grant delete on public.jobs to authenticated;

create or replace function private.jobs_before_delete()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  perform private.notify(a.worker_id, 'job_removed', 'Job removed',
                         format('"%s" was removed by the employer, so your application was closed.', old.title),
                         null)
     from public.applications a
    where a.job_id = old.id and a.status in ('pending', 'accepted');

  update public.conversations c set job_id = null
   where c.job_id = old.id
     and not exists (select 1 from public.conversations o
                      where o.user_a = c.user_a and o.user_b = c.user_b and o.job_id is null);
  return old;
end;
$$;

revoke all on function private.jobs_before_delete() from public, anon, authenticated;

drop trigger if exists jobs_before_delete on public.jobs;
create trigger jobs_before_delete before delete on public.jobs
  for each row execute function private.jobs_before_delete();

-- -----------------------------------------------------------------------------
-- 3. Turning on Private profile masks the name everywhere, but notification
--    texts were written with the full name at the time ("Eva Novak applied
--    to ..."). Mask it in the notifications other people already have.
-- -----------------------------------------------------------------------------

create or replace function private.profiles_mask_notifications()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_full   text;
  v_masked text;
begin
  if new.private_profile and not old.private_profile then
    select btrim(full_name) into v_full from public.private_details where user_id = new.id;
    v_masked := private.format_display_name(v_full, true);
    if coalesce(v_full, '') <> '' and v_masked <> private.format_display_name(v_full, false) then
      v_full := private.format_display_name(v_full, false);   -- as the triggers wrote it
      update public.notifications
         set title = replace(title, v_full, v_masked), body = replace(body, v_full, v_masked)
       where user_id <> new.id
         and (strpos(title, v_full) > 0 or strpos(body, v_full) > 0);
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.profiles_mask_notifications() from public, anon, authenticated;

drop trigger if exists profiles_mask_notifications on public.profiles;
create trigger profiles_mask_notifications after update of private_profile on public.profiles
  for each row execute function private.profiles_mask_notifications();

-- -----------------------------------------------------------------------------
-- 4. No reviews across a block (either way), like messages and applications.
--    (When someone blocks, the app also closes the open applications
--    between the two: the worker withdraws, the employer declines.)
-- -----------------------------------------------------------------------------

drop policy if exists reviews_insert_party on public.reviews;
create policy reviews_insert_party on public.reviews
  for insert to authenticated
  with check (reviewer_id = (select auth.uid())
              and reviewer_id <> target_id
              and rating between 1 and 5
              and private.can_review(job_id, target_id)
              and not public.is_blocked(reviewer_id, target_id));

notify pgrst, 'reload schema';

-- -----------------------------------------------------------------------------
-- 5. An hourly job was paid one hour's rate: completing "280 Kč/h, ongoing"
--    recorded 280 Kč in payments and earnings. The employer now enters the
--    hours worked when confirming completion (applications.hours, added at
--    the top of this file), and the transaction is rate x hours. Fixed-price
--    jobs are unchanged. Older completed rows keep their amounts.
-- -----------------------------------------------------------------------------

-- -----------------------------------------------------------------------------
-- 6. A draft published later kept the time it was created as its created_at,
--    so the job said "Posted 3 days ago" and sorted below newer jobs on the
--    marketplace from the moment it was published. Publishing a draft now
--    counts as posting it (the app does the same locally).
-- -----------------------------------------------------------------------------

-- created_at never changes on update (private.touch_updated_at, which runs
-- last), so the exception for a published draft is made there.
create or replace function private.touch_updated_at()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'INSERT' then
    new.created_at := coalesce(new.created_at, now());
    if new.created_at > now() + interval '5 minutes' then new.created_at := now(); end if;
  else
    new.created_at := old.created_at;
    -- Only jobs have a status (a record field must exist to be read).
    if tg_table_name = 'jobs' then
      if old.status = 'draft' and new.status = 'open' then new.created_at := now(); end if;
    end if;
  end if;
  new.updated_at := clock_timestamp();
  return new;
end;
$$;
