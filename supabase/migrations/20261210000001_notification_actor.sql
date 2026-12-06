-- Gigvanta: an employer's "applied" / "withdrew" notification and a "rated
-- you" one say who they are from (notifications.actor_id), so the app can
-- hide those from someone blocked, and only those.
--
-- A notification named only the job, so the app guessed whose it was from
-- the application (or review) on that job nearest in time. Applying again
-- after withdrawing reuses the application and moves its time on, so the
-- withdrawal before it went with whoever else had applied nearest: blocking
-- the worker who withdrew left it showing their name, and blocking the other
-- applicant hid it. Earlier migrations are deployed and left untouched; this
-- replaces private.notify and the two trigger functions that write these.
--
-- actor_id is set only for these kinds, from the row that caused them (the
-- application's worker, the review's reviewer), never from who is signed in:
-- what an employer or a moderator does to an application or a job is not put
-- down to anyone. Rows written before keep actor_id null, and the app keeps
-- its guess for them. A deleted account leaves the notification with no
-- actor, as its text was already written.

alter table public.notifications
  add column if not exists actor_id uuid references public.profiles (id) on delete set null;

-- Like every other foreign key: deleting an account looks its notifications
-- up by this column instead of scanning them all.
create index if not exists notifications_actor_idx on public.notifications (actor_id);

-- The same function with the person it is from at the end (the old
-- five-argument one would make calls without it ambiguous).
drop function if exists private.notify(uuid, text, text, text, uuid);
create or replace function private.notify(p_user uuid, p_kind text, p_title text, p_body text, p_link uuid,
                                          p_actor uuid default null)
returns void
language sql volatile security definer
set search_path = public, pg_temp
as $$
  insert into public.notifications (user_id, kind, title, body, link_id, actor_id)
  values (p_user, p_kind, left(p_title, 200), left(coalesce(p_body, ''), 500), p_link, p_actor);
$$;

revoke all on function private.notify(uuid, text, text, text, uuid, uuid) from public, anon, authenticated;

-- Application notifications (as in 20261206010000_employer_rules.sql; the
-- employer's three now name the worker).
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
                           format('%s applied to "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    return null;
  end if;

  if new.status is distinct from old.status then
    if new.status = 'withdrawn' then
      perform private.notify(v_job.employer_id, 'application_withdrawn', 'Application withdrawn',
                             format('%s withdrew from "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
    elsif new.status = 'pending' then
      -- reopened after a withdrawal -> employer
      perform private.notify(v_job.employer_id, 'application', 'New application',
                             format('%s applied again to "%s"', v_worker, v_job.title), new.job_id, new.worker_id);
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

-- A review tells the person rated (as in 20261202000000_microwork.sql; it now
-- names the reviewer).
create or replace function private.reviews_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_reviewer text; v_title text;
begin
  select display_name into v_reviewer from public.profiles where id = new.reviewer_id;
  select title into v_title from public.jobs where id = new.job_id;
  perform private.notify(new.target_id, 'review', 'New review',
                         format('%s rated you %s/5 for "%s"', v_reviewer, new.rating, v_title), new.job_id,
                         new.reviewer_id);
  return null;
end;
$$;

revoke all on function private.applications_after() from public, anon, authenticated;
revoke all on function private.reviews_after_insert() from public, anon, authenticated;

-- Clients may only flip notifications.read (as in
-- 20261202000000_microwork.sql, now with actor_id).
create or replace function private.notifications_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if new.user_id is distinct from old.user_id or new.kind is distinct from old.kind
       or new.title is distinct from old.title or new.body is distinct from old.body
       or new.link_id is distinct from old.link_id or new.actor_id is distinct from old.actor_id then
      raise exception 'only notifications.read can be changed' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;

notify pgrst, 'reload schema';
