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
      insert into public.transactions (application_id, amount, completed_at)
      values (new.id, v_job.payment, now())
      on conflict (application_id) do nothing;
    end if;
  end if;
  return null;
end;
$$;

revoke all on function private.applications_after() from public, anon, authenticated;

notify pgrst, 'reload schema';
