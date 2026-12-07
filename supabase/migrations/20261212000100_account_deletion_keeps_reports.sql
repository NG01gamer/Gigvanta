-- Gigvanta: deleting an account keeps everything reported that goes with
-- it, whoever wrote it, and the reports the person filed.
--
-- public.delete_my_account (20261211010001_account_self_service.sql) kept a
-- copy of reported content only when the deleting person had written it.
-- The delete also takes other people's rows with it: the messages in the
-- person's conversations, the comments on their posts, and the reports the
-- person filed. A minor who reported an adult's message and then deleted
-- the account erased the message, the report and the moderators' queue
-- entry; an abuser could erase a reported comment by deleting the second
-- account that owned the post under it.
--
-- Now:
--   * reports outlive the reporter's account: reporter_id becomes empty
--     (on delete set null) and the report stays in the moderation queue,
--     still counted as one reporter;
--   * every reported job, post, comment, message or profile that the
--     deletion removes, whoever wrote it, is copied into
--     private.retained_records first (by a trigger on those tables, so no
--     cascade path is missed), kept as long as a report about it is open
--     and at least a year;
--   * moderation_queue shows the kept copy when the row is gone, and the
--     account that wrote it; moderation_resolve acts on it (upholding a
--     report about a deleted message limits its sender);
--   * an account can't be deleted for a day after its password changed.
--     GoTrue lets a session less than a day old change the password
--     without the old one (even with secure password change on), so a
--     stolen session could otherwise set a new password and use it to
--     "confirm" the deletion. The day gives the owner time to get the
--     account back with a password reset, which ends the other sessions.
--     delete_my_account answers 'password_changed_recently' then.

-- -----------------------------------------------------------------------------
-- 1. Reports outlive the reporter's account
-- -----------------------------------------------------------------------------

alter table public.reports alter column reporter_id drop not null;
alter table public.reports drop constraint if exists reports_reporter_id_fkey;
alter table public.reports add constraint reports_reporter_id_fkey
  foreign key (reporter_id) references public.profiles (id) on delete set null;

-- -----------------------------------------------------------------------------
-- 2. Reported rows the deletion removes are kept
-- -----------------------------------------------------------------------------

create index if not exists retained_records_target_idx on private.retained_records (kind, (record ->> 'id'));

-- During delete_my_account (which sets gigvanta.deleting_account to the
-- account's id, after recording it in private.deleted_accounts), a reported
-- row about to be deleted is copied first, whoever wrote it. A profile is
-- kept without its name.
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
     or not exists (select 1 from public.reports r where r.target_kind = v_kind and r.target_id = old.id) then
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

drop trigger if exists keep_reported_row on public.messages;
create trigger keep_reported_row before delete on public.messages
  for each row execute function private.keep_reported_row();
drop trigger if exists keep_reported_row on public.post_comments;
create trigger keep_reported_row before delete on public.post_comments
  for each row execute function private.keep_reported_row();
drop trigger if exists keep_reported_row on public.posts;
create trigger keep_reported_row before delete on public.posts
  for each row execute function private.keep_reported_row();
drop trigger if exists keep_reported_row on public.jobs;
create trigger keep_reported_row before delete on public.jobs
  for each row execute function private.keep_reported_row();
drop trigger if exists keep_reported_row on public.profiles;
create trigger keep_reported_row before delete on public.profiles
  for each row execute function private.keep_reported_row();

-- The kept copy of a reported row that is gone (null if none).
create or replace function private.retained_report_target(p_kind text, p_target uuid)
returns jsonb
language sql stable security definer
set search_path = public, pg_temp
as $$
  select rr.record from private.retained_records rr
   where rr.kind = 'reported_' || p_kind and rr.record ->> 'id' = p_target::text
   limit 1;
$$;

revoke all on function private.retained_report_target(text, uuid) from public, anon, authenticated;
grant execute on function private.retained_report_target(text, uuid) to service_role;

-- -----------------------------------------------------------------------------
-- 3. Moderation reads the kept copies and counts detached reports
-- -----------------------------------------------------------------------------

-- The account a 'user' or 'message' report is about, while it exists; for
-- a deleted message, its sender (from the kept copy).
create or replace function private.reported_account(p_kind text, p_target uuid)
returns uuid
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case p_kind
           when 'user' then (select id from public.profiles where id = p_target)
           when 'message' then coalesce(
             (select sender_id from public.messages where id = p_target),
             (select p.id from public.profiles p
               where p.id::text = private.retained_report_target('message', p_target) ->> 'sender_id'))
         end;
$$;

-- As in 20261211000000_youth_safety.sql; a report whose reporter deleted
-- their account counts as one more reporter, and a reported message that
-- went with someone's account still counts against its sender.
create or replace function private.account_reporters(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select count(distinct coalesce(r.reporter_id, r.id))::int
    from public.reports r
   where r.reporter_id is distinct from p_user
     and r.resolution is distinct from 'dismissed'
     and ((r.target_kind = 'user' and r.target_id = p_user)
       or (r.target_kind = 'message'
           and (exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = p_user)
                or private.retained_report_target('message', r.target_id) ->> 'sender_id' = p_user::text)));
$$;

-- As in 20261211001000_youth_safety_fixes.sql, counting a report whose
-- reporter deleted their account.
create or replace function private.reports_auto_hide()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_owner uuid; v_count int;
begin
  if new.target_kind in ('user', 'message') then
    v_owner := private.reported_account(new.target_kind, new.target_id);
    if v_owner is not null and v_owner <> new.reporter_id and private.account_reporters(v_owner) >= 3 then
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

  select count(distinct coalesce(reporter_id, id)) into v_count
    from public.reports
   where target_kind = new.target_kind and target_id = new.target_id and reporter_id is distinct from v_owner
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

-- As in 20261211001000_youth_safety_fixes.sql; a reported row that went
-- with an account shows its kept copy (content, who wrote it, whether it
-- was hidden), and a report whose reporter deleted their account counts.
create or replace view public.moderation_queue with (security_invoker = on) as
select q.target_kind,
       q.target_id,
       q.reporters,
       q.first_reported,
       q.last_reported,
       q.reasons,
       case q.target_kind
         when 'job'     then coalesce((select j.hidden from public.jobs j where j.id = q.target_id),
                                      exists (select 1 from private.hidden_jobs h
                                               where h.job_id = q.target_id and h.restored_at is null),
                                      (q.kept ->> 'hidden')::boolean)
         when 'post'    then coalesce((select p.hidden from public.posts p where p.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean)
         when 'comment' then coalesce((select c.hidden from public.post_comments c where c.id = q.target_id),
                                      (q.kept ->> 'hidden')::boolean)
         else private.is_restricted(private.reported_account(q.target_kind, q.target_id))
       end as acted_on,
       case q.target_kind
         when 'job'     then coalesce((select j.employer_id from public.jobs j where j.id = q.target_id),
                                      (select h.employer_id from private.hidden_jobs h where h.job_id = q.target_id),
                                      (q.kept ->> 'employer_id')::uuid)
         when 'post'    then coalesce((select p.author_id from public.posts p where p.id = q.target_id),
                                      (q.kept ->> 'author_id')::uuid)
         when 'comment' then coalesce((select c.author_id from public.post_comments c where c.id = q.target_id),
                                      (q.kept ->> 'author_id')::uuid)
         when 'message' then coalesce((select m.sender_id from public.messages m where m.id = q.target_id),
                                      (q.kept ->> 'sender_id')::uuid)
         else coalesce(private.reported_account(q.target_kind, q.target_id), (q.kept ->> 'id')::uuid)
       end as account_id,
       case q.target_kind
         -- A hidden job: the text as it was when it was hidden.
         when 'job'     then coalesce((select h.title || E'\n' || h.description from private.hidden_jobs h
                                        where h.job_id = q.target_id and h.restored_at is null),
                                      (select j.title || E'\n' || j.description from public.jobs j
                                        where j.id = q.target_id),
                                      (q.kept ->> 'title') || E'\n' || (q.kept ->> 'description'))
         when 'post'    then coalesce((select p.body from public.posts p where p.id = q.target_id),
                                      q.kept ->> 'body')
         when 'comment' then coalesce((select c.body from public.post_comments c where c.id = q.target_id),
                                      q.kept ->> 'body')
         when 'message' then coalesce((select m.body from public.messages m where m.id = q.target_id),
                                      q.kept ->> 'body')
         when 'user'    then coalesce((select pr.display_name || coalesce(E'\n' || pr.bio, '')
                                         from public.profiles pr where pr.id = q.target_id),
                                      q.kept ->> 'bio')
       end as content
  from (select r.target_kind,
               r.target_id,
               count(distinct coalesce(r.reporter_id, r.id))::int as reporters,
               min(r.created_at) as first_reported,
               max(r.created_at) as last_reported,
               array_agg(r.reason order by r.created_at) as reasons,
               private.retained_report_target(r.target_kind, r.target_id) as kept
          from public.reports r
         where r.resolution is null
         group by r.target_kind, r.target_id) q;

revoke all on public.moderation_queue from public, anon, authenticated;
grant select on public.moderation_queue to service_role;

-- As in 20261211001000_youth_safety_fixes.sql; reporters who deleted their
-- account aren't told (there is no one to tell), and lifting an account's
-- limit also clears reports about its messages that went with an account.
create or replace function public.moderation_resolve(p_target_kind text, p_target_id uuid, p_decision text,
                                                     p_note text default null)
returns int
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_account   uuid;
  v_n         int;
  v_reporters uuid[];
  v_reporter  uuid;
begin
  if p_decision not in ('restore', 'uphold') then
    raise exception 'decision must be restore or uphold' using errcode = '22023';
  end if;
  if p_target_kind not in ('job', 'post', 'comment', 'user', 'message') then
    raise exception 'unknown target kind %', p_target_kind using errcode = '22023';
  end if;
  v_account := private.reported_account(p_target_kind, p_target_id);

  if p_target_kind = 'job' then
    update public.jobs set hidden = (p_decision = 'uphold')
     where id = p_target_id and hidden is distinct from (p_decision = 'uphold');
    if p_decision = 'restore' then
      update private.hidden_jobs set restored_at = now() where job_id = p_target_id and restored_at is null;
    end if;
  elsif p_target_kind = 'post' then
    update public.posts set hidden = (p_decision = 'uphold') where id = p_target_id;
  elsif p_target_kind = 'comment' then
    update public.post_comments set hidden = (p_decision = 'uphold') where id = p_target_id;
  elsif v_account is not null then
    if p_decision = 'uphold' then
      perform private.restrict_account(v_account, 'moderator');
    else
      update private.account_restrictions set lifted_at = now(), note = p_note
       where user_id = v_account and lifted_at is null;
    end if;
  end if;

  -- The open reports about this item: reviewed now, their reporters told.
  with done as (
    update public.reports set resolution = case when p_decision = 'uphold' then 'upheld' else 'dismissed' end,
                              reviewed_at = now()
     where target_kind = p_target_kind and target_id = p_target_id and resolution is null
    returning reporter_id)
  select count(*), coalesce(array_agg(distinct reporter_id) filter (where reporter_id is not null), '{}')
    into v_n, v_reporters from done;

  if p_decision = 'restore' then
    -- Upheld earlier (an appeal): those no longer count either.
    update public.reports set resolution = 'dismissed', reviewed_at = now()
     where target_kind = p_target_kind and target_id = p_target_id and resolution = 'upheld';
    -- Lifting an account's limit clears every report that counted towards it.
    if v_account is not null and p_target_kind in ('user', 'message') then
      update public.reports r set resolution = 'dismissed', reviewed_at = now()
       where r.resolution is distinct from 'dismissed'
         and ((r.target_kind = 'user' and r.target_id = v_account)
           or (r.target_kind = 'message'
               and (exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = v_account)
                    or private.retained_report_target('message', r.target_id) ->> 'sender_id' = v_account::text)));
    end if;
  end if;

  foreach v_reporter in array v_reporters loop
    perform private.notify(v_reporter, 'report_reviewed', 'Your report was reviewed',
      case when p_decision = 'uphold'
           then 'Thanks for reporting. A Gigvanta moderator agreed and took action.'
           else 'Thanks for reporting. A Gigvanta moderator looked at it and found no rule broken.' end, null);
  end loop;
  return v_n;
end;
$$;

revoke all on function private.reported_account(text, uuid) from public, anon, authenticated;
revoke all on function private.account_reporters(uuid) from public, anon, authenticated;
revoke all on function private.reports_auto_hide() from public, anon, authenticated;
grant execute on function private.reported_account(text, uuid), private.account_reporters(uuid) to service_role;
revoke all on function public.moderation_resolve(text, uuid, text, text) from public, anon, authenticated;
grant execute on function public.moderation_resolve(text, uuid, text, text) to service_role;

-- -----------------------------------------------------------------------------
-- 4. Password changes, and deleting an account
-- -----------------------------------------------------------------------------

-- When each account's password last changed (by the person, or by a reset).
create table if not exists private.password_changes (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  changed_at timestamptz not null default now()
);
revoke all on private.password_changes from public, anon, authenticated;

create or replace function private.note_password_change()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if new.encrypted_password is distinct from old.encrypted_password then
    insert into private.password_changes (user_id, changed_at) values (new.id, now())
    on conflict (user_id) do update set changed_at = excluded.changed_at;
  end if;
  return null;
end;
$$;

revoke all on function private.note_password_change() from public, anon, authenticated;

drop trigger if exists note_password_change on auth.users;
create trigger note_password_change after update of encrypted_password on auth.users
  for each row execute function private.note_password_change();

-- As in 20261211010001_account_self_service.sql, with:
--   'password_changed_recently' for a day after the password changed;
--   every reported row the deletion removes is kept (keep_reported_row),
--   and reports the person filed stay, without their id;
--   what is kept goes only once its year is over and no report about it is
--   still open.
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

  -- Kept for moderators, without names (docs/ONLINE_DESIGN.md).
  delete from private.deleted_accounts d
   where d.keep_until < now()
     and not exists (select 1 from private.retained_records rr
                       join public.reports r on r.target_kind = substr(rr.kind, 10)
                                            and r.target_id::text = rr.record ->> 'id'
                      where rr.account_id = d.account_id and rr.kind like 'reported\_%'
                        and r.resolution is null);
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

notify pgrst, 'reload schema';
