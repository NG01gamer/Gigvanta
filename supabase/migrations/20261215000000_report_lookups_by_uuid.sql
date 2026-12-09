-- Report lookups compare ids as uuids.
--
-- Three functions found a row by turning its uuid id into text and comparing
-- that with a text (`p.id::text = ...`). No index is on the text form, so
-- each call read the whole table, and for private.reported_account it also
-- called private.retained_report_target once per profile: about 135 ms a
-- call with 27,000 profiles and 820 ms with 127,000. The moderators' queue
-- calls it for every reported message that is gone, so the queue ran past
-- the statement timeout once the profiles table was large.
--
-- Each now turns the text into a uuid once and looks the row up by its
-- primary key (or reports' index on target). Signatures, owners, rights and
-- results stay the same: private.canonical_uuid gives a uuid only for text
-- in the form uuid::text writes (lowercase, with hyphens), the only text the
-- old comparison could match, and null for anything else, so a malformed
-- value still finds nothing instead of raising an error.

-- The uuid whose text form (as uuid::text writes it) is p_text, else null.
create or replace function private.canonical_uuid(p_text text)
returns uuid
language sql immutable
set search_path = ''
as $$
  select case when p_text ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
              then p_text::uuid end;
$$;

revoke all on function private.canonical_uuid(text) from public, anon, authenticated;

-- As in 20261212000100_account_deletion_keeps_reports.sql, by uuid.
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
               where p.id = private.canonical_uuid(
                              private.retained_report_target('message', p_target) ->> 'sender_id')))
         end;
$$;

revoke all on function private.reported_account(text, uuid) from public, anon, authenticated;
grant execute on function private.reported_account(text, uuid) to service_role;

-- As in 20261213000100_own_reports_closed_and_job_chat_checks.sql, by uuid.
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
   where d.account_id = private.canonical_uuid(current_setting('gigvanta.deleting_account', true));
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

-- As in 20261213000100_own_reports_closed_and_job_chat_checks.sql, by uuid.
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
                                            and r.target_id = private.canonical_uuid(rr.record ->> 'id')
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
