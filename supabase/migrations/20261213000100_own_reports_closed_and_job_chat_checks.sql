-- Gigvanta: a report on one's own content is closed when it is filed,
-- whose report it is is fixed then, a deleted job's reported text goes
-- with its employer's year, and contact_check answers 429 when the new
-- chat it leads to would.
--
--   1. A report on one's own job, post, comment, profile or message was
--      accepted but left out of the queue (20261213000000), so no
--      moderator ever closed it, and while it was open the reporter's
--      private.deleted_accounts row and kept copies stayed after their
--      year, with no end. It is now closed at once (resolution
--      'dismissed', reviewed_at set), and a row that only its owner
--      reported isn't kept when the account is deleted.
--   2. Whether a report is the owner's own was worked out from the emails
--      at the time of reading, so an owner who took the email of a
--      deleted reporter turned that person's report into their own. It is
--      now worked out once, when the report is filed (reports.own).
--   3. A reported job its employer deleted before deleting the account
--      left no kept copy, so the copy of its text that the report kept
--      (private.report_snapshots) outlived the account's year. Each copy
--      now records whose text it is (owner_id); while a report about
--      such a text is open, the account's row stays, and when the row
--      goes, so do the copies of its texts whose rows are gone.
--   4. With only a job's chat with someone, contact_check said "go ahead"
--      without looking at the limits, and the app then opened a new chat
--      without a job, which the server refused with 429 over the
--      contact_check limit. It now answers 429 when that new chat would
--      (still without counting the call).

-- -----------------------------------------------------------------------------
-- 1 + 2. Own reports: decided when filed, and closed
-- -----------------------------------------------------------------------------

alter table public.reports add column if not exists own boolean not null default false;

-- After reports_guard (which clears what a client sent): a report on what
-- its reporter owns is the owner's own and is closed at once.
create or replace function private.reports_own()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  new.own := private.report_is_owners(new.reporter_id, new.former_reporter_id,
                                      private.report_target_owner(new.target_kind, new.target_id));
  if new.own then
    new.resolution := 'dismissed';
    new.reviewed_at := now();
  end if;
  return new;
end;
$$;

revoke all on function private.reports_own() from public, anon, authenticated;

drop trigger if exists reports_own on public.reports;
create trigger reports_own before insert on public.reports
  for each row execute function private.reports_own();

-- Clients can't change a report (no update policy); for an operator's
-- update, `own` stays as it was filed.
create or replace function private.reports_own_fixed()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  new.own := old.own;
  return new;
end;
$$;

revoke all on function private.reports_own_fixed() from public, anon, authenticated;

drop trigger if exists reports_own_fixed on public.reports;
create trigger reports_own_fixed before update on public.reports
  for each row execute function private.reports_own_fixed();

-- The reports filed before this migration, as the emails say now.
update public.reports r
   set own = true,
       resolution = coalesce(r.resolution, 'dismissed'),
       reviewed_at = coalesce(r.reviewed_at, now())
 where not r.own
   and private.report_is_owners(r.reporter_id, r.former_reporter_id,
                                private.report_target_owner(r.target_kind, r.target_id));

-- Kept copies of rows that only their owner reported.
delete from private.retained_records rr
 where rr.kind like 'reported\_%'
   and not exists (select 1 from public.reports r
                    where r.target_kind = substr(rr.kind, 10) and r.target_id::text = rr.record ->> 'id'
                      and not r.own);

-- As in 20261212000100_account_deletion_keeps_reports.sql; a row only its
-- owner reported isn't kept.
create or replace function private.keep_reported_row()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_account uuid;
  v_kind    text := case tg_table_name when 'messages' then 'message' when 'post_comments' then 'comment'
                                       when 'posts' then 'post' when 'jobs' then 'job' else 'user' end;
  v_record  jsonb := to_jsonb(old);
begin
  select d.account_id into v_account from private.deleted_accounts d
   where d.account_id::text = current_setting('gigvanta.deleting_account', true);
  if v_account is null
     or not exists (select 1 from public.reports r
                     where r.target_kind = v_kind and r.target_id = old.id and not r.own) then
    return old;
  end if;
  if v_kind = 'user' then
    v_record := v_record - 'display_name';
  end if;
  insert into private.retained_records (account_id, kind, record)
  values (v_account, 'reported_' || v_kind, v_record);
  return old;
end;
$$;

revoke all on function private.keep_reported_row() from public, anon, authenticated;

-- As in 20261213000000_report_versions_and_age_corrections.sql, by `own`.
create or replace function private.account_reporters(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int
    from public.reports r
   where not r.own
     and r.resolution is distinct from 'dismissed'
     and ((r.target_kind = 'user' and r.target_id = p_user)
       or (r.target_kind = 'message'
           and (exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = p_user)
                or private.retained_report_target('message', r.target_id) ->> 'sender_id' = p_user::text)));
$$;

create or replace function private.reports_auto_hide()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid; v_count int;
begin
  if new.own then return null; end if;
  if new.target_kind in ('user', 'message') then
    v_owner := private.reported_account(new.target_kind, new.target_id);
    if v_owner is not null and private.account_reporters(v_owner) >= 3 then
      perform private.restrict_account(v_owner, 'reports');
    end if;
    return null;
  end if;

  if new.target_kind = 'job' then
    select employer_id into v_owner from public.jobs where id = new.target_id;
  elsif new.target_kind = 'post' then
    select author_id into v_owner from public.posts where id = new.target_id;
  elsif new.target_kind = 'comment' then
    select author_id into v_owner from public.post_comments where id = new.target_id;
  else
    return null;
  end if;
  if v_owner is null then return null; end if;

  select count(distinct private.reporter_key(reporter_id, former_reporter_id)) into v_count
    from public.reports
   where target_kind = new.target_kind and target_id = new.target_id
     and not own
     and resolution is distinct from 'dismissed';
  if v_count < 3 then return null; end if;

  if new.target_kind = 'job' then
    update public.jobs set hidden = true where id = new.target_id and not hidden;
  elsif new.target_kind = 'post' then
    update public.posts set hidden = true where id = new.target_id and not hidden;
  else
    update public.post_comments set hidden = true where id = new.target_id and not hidden;
  end if;
  return null;
end;
$$;

revoke all on function private.account_reporters(uuid) from public, anon, authenticated;
revoke all on function private.reports_auto_hide() from public, anon, authenticated;
grant execute on function private.account_reporters(uuid) to service_role;

-- As in 20261213000000_report_versions_and_age_corrections.sql, by `own`.
create or replace view public.moderation_queue with (security_invoker = on) as
select q.target_kind,
       q.target_id,
       q.reporters,
       q.first_reported,
       q.last_reported,
       q.reasons,
       case q.target_kind
         when 'job'     then coalesce((select j.hidden from public.jobs j where j.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean,
                                      exists (select 1 from private.hidden_jobs h
                                               where h.job_id = q.target_id and h.restored_at is null))
         when 'post'    then coalesce((select p.hidden from public.posts p where p.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean)
         when 'comment' then coalesce((select c.hidden from public.post_comments c where c.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean)
         else private.is_restricted(private.reported_account(q.target_kind, q.target_id))
       end as acted_on,
       q.owner as account_id,
       nullif(concat_ws(E'\n\n',
                        case when q.target_kind = 'user'
                             then coalesce((select pr.display_name || coalesce(E'\n' || pr.bio, '')
                                              from public.profiles pr where pr.id = q.target_id),
                                           l.now_text)
                             else l.now_text end,
                        (select string_agg('--- As reported from '
                                             || to_char((v ->> 'first_reported')::timestamptz at time zone 'UTC',
                                                        'YYYY-MM-DD HH24:MI') || E' UTC:\n' || (v ->> 'text'),
                                           E'\n\n' order by (v ->> 'first_reported')::timestamptz)
                           from jsonb_array_elements(vs.versions) v
                          where (v ->> 'text') is distinct from l.now_text)),
              '') as content,
       coalesce(vs.versions, '[]'::jsonb) as reported_versions
  from (select r.target_kind,
               r.target_id,
               private.report_target_owner(r.target_kind, r.target_id) as owner,
               count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int as reporters,
               min(r.created_at) as first_reported,
               max(r.created_at) as last_reported,
               array_agg(r.reason order by r.created_at) as reasons,
               private.retained_report_target(r.target_kind, r.target_id) as kept
          from public.reports r
         where r.resolution is null and not r.own
         group by r.target_kind, r.target_id) q
  -- The text now: the row's, else a hidden job's kept text, else the copy
  -- kept when the account was deleted.
  cross join lateral (
    select case q.target_kind
             when 'job'     then coalesce((select j.title || E'\n' || j.description from public.jobs j
                                            where j.id = q.target_id),
                                          (select h.title || E'\n' || h.description from private.hidden_jobs h
                                            where h.job_id = q.target_id and h.restored_at is null),
                                          (q.kept ->> 'title') || E'\n' || (q.kept ->> 'description'))
             when 'post'    then coalesce((select p.body from public.posts p where p.id = q.target_id),
                                          q.kept ->> 'body')
             when 'comment' then coalesce((select c.body from public.post_comments c where c.id = q.target_id),
                                          q.kept ->> 'body')
             when 'message' then coalesce((select m.body from public.messages m where m.id = q.target_id),
                                          q.kept ->> 'body')
             when 'user'    then case when exists (select 1 from public.profiles pr where pr.id = q.target_id)
                                      then (select pr.bio from public.profiles pr where pr.id = q.target_id)
                                      else q.kept ->> 'bio' end
           end as now_text) l
  -- Every different text the open reports kept, oldest first.
  cross join lateral (
    select jsonb_agg(jsonb_build_object('first_reported', t.first_reported, 'text', t.text)
                     order by t.first_reported) as versions
      from (select private.report_snapshot_text(r.target_kind, s.content) as text,
                   min(r.created_at) as first_reported
              from public.reports r
              join private.report_snapshots s on s.report_id = r.id
             where r.target_kind = q.target_kind and r.target_id = q.target_id
               and r.resolution is null and not r.own
             group by 1) t
     where t.text is not null) vs;

revoke all on public.moderation_queue from public, anon, authenticated;
grant select on public.moderation_queue to service_role;

-- -----------------------------------------------------------------------------
-- 3. Whose text a report's copy is, and when it goes
-- -----------------------------------------------------------------------------

alter table private.report_snapshots add column if not exists owner_id uuid;
create index if not exists report_snapshots_owner_idx on private.report_snapshots (owner_id);

update private.report_snapshots s
   set owner_id = private.report_target_owner(r.target_kind, r.target_id)
  from public.reports r
 where s.report_id = r.id and s.owner_id is null;

-- As in 20261213000000_report_versions_and_age_corrections.sql, by `own`,
-- recording whose text it is.
create or replace function private.reports_snapshot()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_content jsonb;
begin
  if new.own then
    return null;
  end if;
  v_content := case new.target_kind
    when 'post'    then (select jsonb_build_object('body', p.body) from public.posts p where p.id = new.target_id)
    when 'comment' then (select jsonb_build_object('body', c.body) from public.post_comments c where c.id = new.target_id)
    when 'job'     then (select jsonb_build_object('title', j.title, 'description', j.description)
                           from public.jobs j where j.id = new.target_id)
    when 'user'    then (select jsonb_build_object('bio', pr.bio) from public.profiles pr where pr.id = new.target_id)
  end;   -- messages can't be changed
  if v_content is not null then
    insert into private.report_snapshots (report_id, content, owner_id)
    values (new.id, v_content, private.report_target_owner(new.target_kind, new.target_id))
    on conflict (report_id) do nothing;
  end if;
  return null;
end;
$$;

revoke all on function private.reports_snapshot() from public, anon, authenticated;

-- Whether a reported row is still there.
create or replace function private.report_target_live(p_kind text, p_target uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case p_kind
           when 'job'     then exists (select 1 from public.jobs j where j.id = p_target)
           when 'post'    then exists (select 1 from public.posts p where p.id = p_target)
           when 'comment' then exists (select 1 from public.post_comments c where c.id = p_target)
           when 'user'    then exists (select 1 from public.profiles pr where pr.id = p_target)
           when 'message' then exists (select 1 from public.messages m where m.id = p_target)
           else true
         end;
$$;

revoke all on function private.report_target_live(text, uuid) from public, anon, authenticated;
grant execute on function private.report_target_live(text, uuid) to service_role;

-- When a deleted account's row goes, so do the copies of its texts that
-- reviewed reports kept, once the rows they were about are gone.
create or replace function private.deleted_account_gone()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  delete from private.report_snapshots s using public.reports r
   where s.report_id = r.id and s.owner_id = old.account_id
     and r.resolution is not null
     and not private.report_target_live(r.target_kind, r.target_id);
  return null;
end;
$$;

revoke all on function private.deleted_account_gone() from public, anon, authenticated;

drop trigger if exists deleted_account_gone on private.deleted_accounts;
create trigger deleted_account_gone after delete on private.deleted_accounts
  for each row execute function private.deleted_account_gone();

-- Copies of the texts of deleted accounts whose rows already went.
delete from private.report_snapshots s using public.reports r
 where s.report_id = r.id and r.resolution is not null
   and s.owner_id is not null
   and not exists (select 1 from auth.users u where u.id = s.owner_id)
   and not exists (select 1 from private.deleted_accounts d where d.account_id = s.owner_id)
   and not private.report_target_live(r.target_kind, r.target_id);

-- As in 20261212000200_report_evidence_and_limits.sql, with: a deleted
-- account's row also stays while a report about a text of theirs (whose
-- copy the report kept) is open.
create or replace function public.delete_my_account(p_password text)
returns text
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_uid   uuid := auth.uid();
  v_check text;
  v_name  text;
  v_minor boolean;
begin
  v_check := private.check_my_password(p_password);
  if v_check <> 'ok' then
    return v_check;
  end if;
  if exists (select 1 from private.password_changes c
              where c.user_id = v_uid and c.changed_at > now() - interval '1 day') then
    return 'password_changed_recently';
  end if;

  -- Other people's notifications from this person no longer name them:
  -- only the name in the ones they sent (found first where the sender
  -- wasn't recorded), nothing else.
  select display_name into v_name from public.profiles where id = v_uid;
  perform private.attribute_notifications(v_uid);
  perform private.rename_in_notifications(v_uid, v_name, 'Former member');

  -- Kept for moderators, without names (docs/ONLINE_DESIGN.md); the
  -- reports a deleted account filed go with its row.
  delete from private.deleted_accounts d
   where d.keep_until < now()
     and not exists (select 1 from private.retained_records rr
                       join public.reports r on r.target_kind = substr(rr.kind, 10)
                                            and r.target_id::text = rr.record ->> 'id'
                      where rr.account_id = d.account_id and rr.kind like 'reported\_%'
                        and r.resolution is null)
     and not exists (select 1 from private.report_snapshots s
                       join public.reports r on r.id = s.report_id
                      where s.owner_id = d.account_id and r.resolution is null)
     and not exists (select 1 from public.reports r
                      where r.former_reporter_id = d.account_id and r.resolution is null);
  v_minor := private.may_be_minor(v_uid);
  insert into private.deleted_accounts (account_id, email_sha256, was_minor)
  select v_uid, encode(extensions.digest(lower(coalesce(u.email, '')), 'sha256'), 'hex'), v_minor
    from auth.users u where u.id = v_uid
  on conflict (account_id) do nothing;
  insert into private.retained_records (account_id, kind, record)
  select v_uid, 'report_filed', to_jsonb(r) from public.reports r where r.reporter_id = v_uid
  union all
  -- An adult's conversations with a minor: the minor's copy goes with the
  -- account, so it is kept here.
  select v_uid, 'conversation_with_minor',
         jsonb_build_object('conversation', to_jsonb(c),
                            'messages', coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at)
                                                    from public.messages m where m.conversation_id = c.id), '[]'))
    from public.conversations c
   where not v_minor and v_uid in (c.user_a, c.user_b)
     and private.may_be_minor(case when c.user_a = v_uid then c.user_b else c.user_a end)
     and exists (select 1 from public.messages m where m.conversation_id = c.id);
  update public.reports set former_reporter_id = v_uid where reporter_id = v_uid;

  delete from private.password_checks where user_id = v_uid;
  -- Everything else follows by the foreign keys (profiles -> auth.users,
  -- every table -> profiles, all on delete cascade). Every reported row
  -- that goes is copied first (keep_reported_row); reports have no foreign
  -- key to what they are about, and the ones the person filed lose only
  -- their reporter_id.
  perform set_config('gigvanta.deleting_account', v_uid::text, true);
  delete from auth.users where id = v_uid;
  perform set_config('gigvanta.deleting_account', '', true);
  return 'deleted';
end;
$$;

revoke all on function public.delete_my_account(text) from public, anon, authenticated;
grant execute on function public.delete_my_account(text) to authenticated;

-- -----------------------------------------------------------------------------
-- 4. contact_check with only a job's chat
-- -----------------------------------------------------------------------------

-- As in 20261213000000_report_versions_and_age_corrections.sql; with only
-- a job's chat with them, the app opens a new chat without a job, so the
-- limits a new chat checks are checked here too (without counting).
create or replace function public.contact_check(p_other uuid)
returns jsonb
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare v_me uuid := auth.uid();
begin
  if v_me is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  if private.is_minor_sender(v_me) then
    return jsonb_build_object('refusal', null);
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)
                and c.job_id is null) then
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)) then
    perform private.rate_limit_check('contact_check');
    perform private.rate_limit_check('conversation');
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  perform private.rate_limit('contact_check');
  return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, true));
end;
$$;

revoke all on function public.contact_check(uuid) from public, anon;
grant execute on function public.contact_check(uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
