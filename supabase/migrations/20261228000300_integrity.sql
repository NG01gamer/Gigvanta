-- What a client writes can't claim more than it did.
--
--   1. A new message from a client is unread (messages.read := false,
--      trigger messages_client_insert): the sender can't mark their own new
--      message as already read for the other person.
--   2. A new chat from a client can't be dated in the future:
--      conversations.last_message_at is kept at or below now() (or null) on
--      INSERT, as a client's UPDATE of it was already ignored. Not set to
--      null, because the desktop's local column is NOT NULL and it pulls this
--      value; a past value only lowers the inserter's own chat. The trigger
--      conversations_guard is BEFORE INSERT OR UPDATE now.
--   3. Comments and likes are read only where their post can be: not under a
--      hidden or deleted post, nor under a post whose author blocked the
--      reader or whom the reader blocked (private.post_visible). Everyone
--      still reads their own.
--   4. A published job (open or closed) can't go back to being a draft (403
--      hint no_back_to_draft); a draft is still published as before.
--   5. A worker may apply again to the same job (withdrawn -> pending) twice
--      per application; the third time is refused (403 hint reopen_limit).
--      Each reopening counts against the application rate limit (429 hint
--      rate_limit, detail application).
--
-- Redefined from their newest bodies: private.conversations_guard
-- (20261227000000_safety_highs.sql), private.applications_guard
-- (20261224200000_review_safety.sql). Policies post_comments_select_auth
-- (20261203000000_content_moderation.sql) and post_likes_select_auth
-- (20261202000000_microwork.sql). Safe to run again.

-- -----------------------------------------------------------------------------
-- 1. A new message is unread
-- -----------------------------------------------------------------------------

create or replace function private.messages_client_insert()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if private.from_client() then
    new.read := false;
  end if;
  return new;
end;
$$;

revoke all on function private.messages_client_insert() from public, anon, authenticated;

drop trigger if exists messages_client_insert on public.messages;
create trigger messages_client_insert before insert on public.messages
  for each row execute function private.messages_client_insert();

-- -----------------------------------------------------------------------------
-- 2. A new chat isn't dated in the future
-- -----------------------------------------------------------------------------

-- As in 20261227000000_safety_highs.sql; on INSERT a client's
-- last_message_at is kept at or below now() (null stays null).
create or replace function private.conversations_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') and tg_op = 'INSERT' then
    -- Not null: the desktop's local column is NOT NULL and it pulls this
    -- value. A past value only lowers the inserter's own chat.
    new.last_message_at := case when new.last_message_at is null then null
                                else least(new.last_message_at, now()) end;
  end if;
  if current_user in ('anon', 'authenticated') and tg_op = 'UPDATE' then
    if new.user_a is distinct from old.user_a or new.user_b is distinct from old.user_b
       or new.job_id is distinct from old.job_id or new.former_job_id is distinct from old.former_job_id then
      raise exception 'conversation participants/job cannot change' using errcode = '42501';
    end if;
    -- Only a new message moves a chat up (private.messages_after_insert, a
    -- server trigger): a client's own time is kept out, so nobody can pin a
    -- chat at the top of the other person's list, or bump it, without writing.
    new.last_message_at := old.last_message_at;
  end if;
  return new;
end;
$$;

revoke all on function private.conversations_guard() from public, anon, authenticated;

drop trigger if exists conversations_guard on public.conversations;
create trigger conversations_guard before insert or update on public.conversations
  for each row execute function private.conversations_guard();

-- -----------------------------------------------------------------------------
-- 3. Comments and likes go with their post
-- -----------------------------------------------------------------------------

-- As in 20261203000000_content_moderation.sql, and the post must be
-- readable too (private.post_visible).
drop policy if exists post_comments_select_auth on public.post_comments;
create policy post_comments_select_auth on public.post_comments
  for select to authenticated
  using (author_id = (select auth.uid())
         or (not hidden and not public.is_blocked((select auth.uid()), author_id)
             and private.post_visible(post_id)));

-- As in 20261202000000_microwork.sql: was using (true).
drop policy if exists post_likes_select_auth on public.post_likes;
create policy post_likes_select_auth on public.post_likes
  for select to authenticated
  using (user_id = (select auth.uid()) or private.post_visible(post_id));

-- -----------------------------------------------------------------------------
-- 4. No way back to a draft
-- -----------------------------------------------------------------------------

create or replace function private.jobs_no_back_to_draft()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if private.from_client() and old.status in ('open', 'closed') and new.status = 'draft' then
    raise exception using errcode = '42501', hint = 'no_back_to_draft',
      message = 'A published job can''t go back to being a draft. You can close it instead.';
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_no_back_to_draft() from public, anon, authenticated;

drop trigger if exists jobs_no_back_to_draft on public.jobs;
create trigger jobs_no_back_to_draft before update of status on public.jobs
  for each row execute function private.jobs_no_back_to_draft();

-- -----------------------------------------------------------------------------
-- 5. Applying again, at most twice
-- -----------------------------------------------------------------------------

-- Each time a worker applied again (withdrawn -> pending).
create table if not exists private.application_reopens (
  application_id uuid not null references public.applications (id) on delete cascade,
  at             timestamptz not null default now()
);
create index if not exists application_reopens_application_idx on private.application_reopens (application_id);
revoke all on private.application_reopens from public, anon, authenticated;

-- Counts one reopening of the application, or refuses the third.
create or replace function private.application_reopen(p_app uuid)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended(p_app::text || ':reopen', 0));
  if (select count(*) from private.application_reopens r where r.application_id = p_app) >= 2 then
    raise exception using errcode = '42501', hint = 'reopen_limit',
      message = 'You''ve applied again to this job twice already, so this application can''t be reopened.';
  end if;
  perform private.rate_limit('application');
  insert into private.application_reopens (application_id) values (p_app);
end;
$$;

revoke all on function private.application_reopen(uuid) from public, anon, authenticated;
-- private.applications_guard (security invoker) calls it as the worker.
-- PostgREST doesn't expose schema private, so this is no API.
grant execute on function private.application_reopen(uuid) to authenticated;

-- As in 20261224200000_review_safety.sql; applying again is counted
-- (private.application_reopen).
--   worker:   pending | accepted -> withdrawn; withdrawn -> pending (job open,
--             twice per application);
--             in_progress -> cancelled
--   employer: pending -> accepted | in_progress | completed | rejected,
--             accepted -> in_progress | completed | rejected,
--             in_progress -> completed | cancelled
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
      if v_reopening then
        perform private.application_reopen(old.id);
      end if;
      if not (v_reopening
              or (new.status = 'withdrawn' and old.status in ('pending', 'accepted'))
              or (new.status = 'cancelled' and old.status = 'in_progress')) then
        raise exception 'workers can only withdraw a pending or accepted application, apply again after withdrawing, '
                        'or cancel work under way'
          using errcode = '42501';
      end if;
    elsif v_is_employer then
      if not ((old.status = 'pending'     and new.status in ('accepted', 'in_progress', 'completed', 'rejected'))
           or (old.status = 'accepted'    and new.status in ('in_progress', 'completed', 'rejected'))
           or (old.status = 'in_progress' and new.status in ('completed', 'cancelled'))) then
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

notify pgrst, 'reload schema';
