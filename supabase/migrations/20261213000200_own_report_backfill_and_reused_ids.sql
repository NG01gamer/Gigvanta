-- Gigvanta: the older own reports are really marked as own, a reported
-- id can't be taken by someone else, and a report is dated by the server.
--
--   1. 20261213000100 created reports_own_fixed (which keeps `own` as it
--      was filed on every update) before it marked the reports filed
--      earlier, so they stayed own = false: closed as dismissed, but the
--      kept copies of rows only their owner reported stayed, and such a
--      row was still kept when its owner deleted the account. They are
--      marked here with that trigger off, and those copies go.
--   2. Jobs, posts and comments take an id from the client. Whether a
--      deleted account's reported text was gone was decided by whether any
--      row had that id, so a job someone else made with the id of a
--      reported, deleted job kept that text for good (and showed in the
--      queue as the new owner's). It is now decided by whether the row is
--      still there and still the same person's, and an id that others
--      reported can't be used by anyone but the person whose text the
--      reports kept (which also stops reporting an id before it exists
--      and then making one's own post with it).
--   3. reports.created_at was taken from the client, so the queue's
--      "As reported from" could say any date. The server sets it now.

-- -----------------------------------------------------------------------------
-- 1. Own reports filed before 20261213000100
-- -----------------------------------------------------------------------------

alter table public.reports disable trigger reports_own_fixed;

update public.reports r
   set own = true,
       resolution = coalesce(r.resolution, 'dismissed'),
       reviewed_at = coalesce(r.reviewed_at, now())
 where not r.own
   and private.report_is_owners(r.reporter_id, r.former_reporter_id,
                                private.report_target_owner(r.target_kind, r.target_id));

alter table public.reports enable trigger reports_own_fixed;

-- Kept copies of rows that only their owner reported.
delete from private.retained_records rr
 where rr.kind like 'reported\_%'
   and not exists (select 1 from public.reports r
                    where r.target_kind = substr(rr.kind, 10) and r.target_id::text = rr.record ->> 'id'
                      and not r.own);

-- -----------------------------------------------------------------------------
-- 2. A reported row is there only while it is still its owner's
-- -----------------------------------------------------------------------------

-- Whether the reported row is still there as p_owner's (with no owner
-- recorded, whether any row has that id).
create or replace function private.report_target_live_of(p_kind text, p_target uuid, p_owner uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case
           when p_owner is null then private.report_target_live(p_kind, p_target)
           else case p_kind
                  when 'job'     then exists (select 1 from public.jobs j
                                               where j.id = p_target and j.employer_id = p_owner)
                  when 'post'    then exists (select 1 from public.posts p
                                               where p.id = p_target and p.author_id = p_owner)
                  when 'comment' then exists (select 1 from public.post_comments c
                                               where c.id = p_target and c.author_id = p_owner)
                  when 'user'    then p_target = p_owner
                                      and exists (select 1 from public.profiles pr where pr.id = p_target)
                  when 'message' then exists (select 1 from public.messages m
                                               where m.id = p_target and m.sender_id = p_owner)
                  else true
                end
         end;
$$;

revoke all on function private.report_target_live_of(text, uuid, uuid) from public, anon, authenticated;
grant execute on function private.report_target_live_of(text, uuid, uuid) to service_role;

-- As in 20261213000100_own_reports_closed_and_job_chat_checks.sql: the
-- account's rows are all gone by now, whatever else has their ids.
create or replace function private.deleted_account_gone()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  delete from private.report_snapshots s using public.reports r
   where s.report_id = r.id and s.owner_id = old.account_id
     and r.resolution is not null
     and not private.report_target_live_of(r.target_kind, r.target_id, old.account_id);
  return null;
end;
$$;

revoke all on function private.deleted_account_gone() from public, anon, authenticated;

-- As in 20261213000000_report_versions_and_age_corrections.sql, with the
-- row's owner.
create or replace function private.retained_record_gone()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_kind text := substr(old.kind, 10);
  v_id   uuid;
begin
  if old.kind not like 'reported\_%' or v_kind = 'message' then return null; end if;
  v_id := (old.record ->> 'id')::uuid;
  delete from private.report_snapshots s using public.reports r
   where s.report_id = r.id and r.target_kind = v_kind and r.target_id = v_id
     and r.resolution is not null
     and not private.report_target_live_of(v_kind, v_id, coalesce(s.owner_id, old.account_id));
  return null;
end;
$$;

revoke all on function private.retained_record_gone() from public, anon, authenticated;

-- Copies left behind because someone else had taken the id.
delete from private.report_snapshots s using public.reports r
 where s.report_id = r.id and r.resolution is not null
   and s.owner_id is not null
   and not exists (select 1 from auth.users u where u.id = s.owner_id)
   and not exists (select 1 from private.deleted_accounts d where d.account_id = s.owner_id)
   and not private.report_target_live_of(r.target_kind, r.target_id, s.owner_id);

-- A new job, post or comment can't have an id that others reported,
-- unless the reports kept this person's text under it (their own row
-- coming back) or are this person's own.
create or replace function private.reported_id_guard()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_kind  text := case tg_table_name when 'jobs' then 'job' when 'posts' then 'post' else 'comment' end;
  v_owner uuid := case tg_table_name when 'jobs' then (to_jsonb(new) ->> 'employer_id')::uuid
                                     else (to_jsonb(new) ->> 'author_id')::uuid end;
begin
  if private.report_target_live(v_kind, new.id) then
    return new;   -- an upsert of a row that is there: its own checks apply
  end if;
  if exists (select 1 from public.reports r
              where r.target_kind = v_kind and r.target_id = new.id
                and not (r.own and r.reporter_id is not distinct from v_owner)
                and not exists (select 1 from private.report_snapshots s
                                 where s.report_id = r.id and s.owner_id = v_owner)) then
    raise exception 'this id is already in use' using errcode = '23505';
  end if;
  return new;
end;
$$;

revoke all on function private.reported_id_guard() from public, anon, authenticated;

drop trigger if exists jobs_reported_id on public.jobs;
create trigger jobs_reported_id before insert on public.jobs
  for each row execute function private.reported_id_guard();
drop trigger if exists posts_reported_id on public.posts;
create trigger posts_reported_id before insert on public.posts
  for each row execute function private.reported_id_guard();
drop trigger if exists post_comments_reported_id on public.post_comments;
create trigger post_comments_reported_id before insert on public.post_comments
  for each row execute function private.reported_id_guard();

-- -----------------------------------------------------------------------------
-- 3. A report is dated when the server gets it
-- -----------------------------------------------------------------------------

-- As in 20261211000000_youth_safety.sql, with created_at.
create or replace function private.reports_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if coalesce(current_setting('role', true), '') in ('anon', 'authenticated') then
    new.resolution := null;
    new.reviewed_at := null;
    new.created_at := now();
  end if;
  return new;
end;
$$;

revoke all on function private.reports_guard() from public, anon, authenticated;

notify pgrst, 'reload schema';
