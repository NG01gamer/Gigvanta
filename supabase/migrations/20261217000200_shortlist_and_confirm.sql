-- Shortlist and confirmation.
--
-- 1. applications.shortlisted_at: the job's employer may shortlist a pending
--    applicant, or take them off the shortlist, but not on a job hidden after
--    reports (403, hint job_hidden). The server sets the time: any timestamp
--    the client sends becomes now() (or stays as it was, if already set),
--    null clears it. The server clears it whenever the status leaves
--    pending, so an application withdrawn and sent again is not on the
--    shortlist until the employer chooses it again. A client insert can't
--    preset it.
-- 2. The worker is told once per application, ever: the first time it is
--    shortlisted (private.shortlist_notices remembers it). Never on removal,
--    a repeat or after a reopen.
--
-- The columns are appended at the end of applications, so `select=*` keeps
-- every key the released apps and the website read.
--
-- Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Columns
-- -----------------------------------------------------------------------------

alter table public.applications add column if not exists shortlisted_at timestamptz;
alter table public.applications add column if not exists worker_confirmed_at timestamptz;

-- -----------------------------------------------------------------------------
-- 2. Who may shortlist, and when (BEFORE INSERT OR UPDATE)
-- -----------------------------------------------------------------------------
--
-- A trigger of its own rather than more of applications_guard. By name it
-- runs after applications_guard, applications_guard_age and
-- applications_guard_safety, so the status change it reads has passed them.

create or replace function private.applications_guard_schedule()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if private.from_client() then
      new.shortlisted_at := null;
      new.worker_confirmed_at := null;
    end if;
    return new;
  end if;

  if private.from_client() and new.shortlisted_at is distinct from old.shortlisted_at then
    if not private.is_job_employer(old.job_id) or old.status <> 'pending' then
      raise exception 'only the employer can shortlist, while the application is pending' using errcode = '42501';
    end if;
    if (select j.hidden from public.jobs j where j.id = old.job_id) then
      raise exception using errcode = '42501', hint = 'job_hidden',
        message = 'This job was hidden after reports. Nobody can be hired for it until a moderator has reviewed it.';
    end if;
    new.shortlisted_at := case when new.shortlisted_at is null then null else coalesce(old.shortlisted_at, now()) end;
  end if;

  if new.status <> 'pending' then
    new.shortlisted_at := null;
  end if;
  return new;
end;
$$;

revoke all on function private.applications_guard_schedule() from public, anon, authenticated;

drop trigger if exists applications_guard_schedule on public.applications;
create trigger applications_guard_schedule before insert or update on public.applications
  for each row execute function private.applications_guard_schedule();

-- -----------------------------------------------------------------------------
-- 3. The worker is told once
-- -----------------------------------------------------------------------------

create table if not exists private.shortlist_notices (
  application_id uuid primary key references public.applications (id) on delete cascade,
  created_at timestamptz not null default now()
);

revoke all on table private.shortlist_notices from public, anon, authenticated;

create or replace function private.applications_shortlist_notice()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_new int;
begin
  insert into private.shortlist_notices (application_id) values (new.id)
  on conflict (application_id) do nothing;
  get diagnostics v_new = row_count;
  if v_new > 0 then
    perform private.notify(new.worker_id, 'application_status', 'Shortlisted',
                           format('"%s": shortlisted', (select j.title from public.jobs j where j.id = new.job_id)),
                           new.job_id);
  end if;
  return null;
end;
$$;

revoke all on function private.applications_shortlist_notice() from public, anon, authenticated;

drop trigger if exists applications_shortlist_notice on public.applications;
create trigger applications_shortlist_notice after update of shortlisted_at on public.applications
  for each row when (old.shortlisted_at is null and new.shortlisted_at is not null)
  execute function private.applications_shortlist_notice();

notify pgrst, 'reload schema';
