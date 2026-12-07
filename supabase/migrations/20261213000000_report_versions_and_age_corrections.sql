-- Gigvanta: moderators see every reported version of a text, reports on
-- one's own content count for nothing, reported text goes with a deleted
-- account's year, and an account made older must be written to again.
--
--   1. moderation_queue.content showed the text the OLDEST open report kept
--      (20261212000200). A second account (or the author) could report a
--      post while it was harmless, the author then edited it into abuse,
--      and the real reports were reviewed against the harmless text. The
--      queue now shows the text as it is now (or the kept copy when the row
--      is gone) followed by every different text an open report kept, each
--      with when it was first reported, and lists them in
--      `reported_versions` (jsonb: [{first_reported, text}], oldest first).
--      One report can no longer hide what came later.
--   2. Reports on one's own job, post, comment, profile or message are
--      accepted (as offline, and so that a sync never fails on one) but
--      count for nothing: no copy of the text is kept, they aren't in the
--      queue (nor its `reporters` or `reasons`), and they don't count
--      towards hiding content or limiting an account. "Own" is by account
--      and by email (private.reporter_key).
--   3. The copy of the text each report keeps (private.report_snapshots)
--      outlived the year after which a deleted account's kept copies go.
--      When a kept copy goes, so do the copies the reviewed reports about
--      that row kept.
--   4. contact_check didn't count a call about someone the caller has a
--      job-less chat with; now any chat with them (a job's chat too).
--   5. A client can only correct its birth year to a later one, but an
--      operator's correction can make an account older, and its chats
--      stayed as they were: someone who signed up as 15 and chatted with
--      other young people became an adult in chats that no application and
--      no message to an adult started. When a change of birth year makes an
--      account count as an adult for writing to young people
--      (private.is_minor_sender goes from true to false), each young person
--      it has a chat with must write to it again (or apply to one of its
--      jobs) before it may write to them: `hint: minor_reply_needed`, for
--      messages, new chats and contact_check (private.contact_reconfirm). A
--      birthday changes no stored year, so it changes nothing here.

-- -----------------------------------------------------------------------------
-- 2. Whose a reported item is, and whether a report is the owner's own
-- -----------------------------------------------------------------------------

-- The account a reported item belongs to: the live row's, else a hidden
-- job's kept text's, else the copy kept when the account was deleted.
create or replace function private.report_target_owner(p_kind text, p_target uuid)
returns uuid
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case p_kind
           when 'job'     then coalesce((select j.employer_id from public.jobs j where j.id = p_target),
                                        (select h.employer_id from private.hidden_jobs h where h.job_id = p_target),
                                        (private.retained_report_target('job', p_target) ->> 'employer_id')::uuid)
           when 'post'    then coalesce((select p.author_id from public.posts p where p.id = p_target),
                                        (private.retained_report_target('post', p_target) ->> 'author_id')::uuid)
           when 'comment' then coalesce((select c.author_id from public.post_comments c where c.id = p_target),
                                        (private.retained_report_target('comment', p_target) ->> 'author_id')::uuid)
           when 'message' then coalesce((select m.sender_id from public.messages m where m.id = p_target),
                                        (private.retained_report_target('message', p_target) ->> 'sender_id')::uuid)
           when 'user'    then p_target
         end;
$$;

-- A report filed by the owner of what it is about: by the same account, or
-- by an account with the same email (private.reporter_key).
create or replace function private.report_is_owners(p_reporter uuid, p_former uuid, p_owner uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce(p_owner is not null
                  and (p_reporter = p_owner
                       or (p_reporter is null and p_former = p_owner)
                       or private.reporter_key(p_reporter, p_former)
                          = case when exists (select 1 from auth.users u where u.id = p_owner)
                                 then private.reporter_key(p_owner, null)
                                 else private.reporter_key(null, p_owner) end),
                  false);
$$;

revoke all on function private.report_target_owner(text, uuid) from public, anon, authenticated;
revoke all on function private.report_is_owners(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function private.report_target_owner(text, uuid), private.report_is_owners(uuid, uuid, uuid)
  to service_role;

-- As in 20261212000200_report_evidence_and_limits.sql; nothing is kept for
-- a report on one's own content.
create or replace function private.reports_snapshot()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_content jsonb;
begin
  if private.report_is_owners(new.reporter_id, new.former_reporter_id,
                              private.report_target_owner(new.target_kind, new.target_id)) then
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
    insert into private.report_snapshots (report_id, content) values (new.id, v_content)
    on conflict (report_id) do nothing;
  end if;
  return null;
end;
$$;

revoke all on function private.reports_snapshot() from public, anon, authenticated;

-- Copies kept for an owner's own report before this migration.
delete from private.report_snapshots s using public.reports r
 where s.report_id = r.id
   and private.report_is_owners(r.reporter_id, r.former_reporter_id,
                                private.report_target_owner(r.target_kind, r.target_id));

-- As in 20261212000200_report_evidence_and_limits.sql, leaving out the
-- owner's own reports by email too.
create or replace function private.account_reporters(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int
    from public.reports r
   where not private.report_is_owners(r.reporter_id, r.former_reporter_id, p_user)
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
  if new.target_kind in ('user', 'message') then
    v_owner := private.reported_account(new.target_kind, new.target_id);
    if v_owner is not null
       and not private.report_is_owners(new.reporter_id, new.former_reporter_id, v_owner)
       and private.account_reporters(v_owner) >= 3 then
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
     and not private.report_is_owners(reporter_id, former_reporter_id, v_owner)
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

-- -----------------------------------------------------------------------------
-- 1 + 2. The moderation queue
-- -----------------------------------------------------------------------------

-- The text a report's copy holds, as the queue shows it.
create or replace function private.report_snapshot_text(p_kind text, p_content jsonb)
returns text
language sql immutable
set search_path = public, pg_temp
as $$
  select case p_kind
           when 'job'  then (p_content ->> 'title') || E'\n' || (p_content ->> 'description')
           when 'user' then p_content ->> 'bio'
           else p_content ->> 'body'
         end;
$$;

revoke all on function private.report_snapshot_text(text, jsonb) from public, anon, authenticated;
grant execute on function private.report_snapshot_text(text, jsonb) to service_role;

-- As in 20261212000200_report_evidence_and_limits.sql, with: the owner's
-- own reports left out; `content` the text now (for a person, the name
-- and the bio now) followed by every other text an open report kept, each
-- headed with when it was first reported; and those texts in
-- `reported_versions`.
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
               o.owner,
               count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int as reporters,
               min(r.created_at) as first_reported,
               max(r.created_at) as last_reported,
               array_agg(r.reason order by r.created_at) as reasons,
               private.retained_report_target(r.target_kind, r.target_id) as kept
          from public.reports r
          cross join lateral (select private.report_target_owner(r.target_kind, r.target_id) as owner) o
         where r.resolution is null
           and not private.report_is_owners(r.reporter_id, r.former_reporter_id, o.owner)
         group by r.target_kind, r.target_id, o.owner) q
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
             where r.target_kind = q.target_kind and r.target_id = q.target_id and r.resolution is null
               and not private.report_is_owners(r.reporter_id, r.former_reporter_id, q.owner)
             group by 1) t
     where t.text is not null) vs;

revoke all on public.moderation_queue from public, anon, authenticated;
grant select on public.moderation_queue to service_role;

-- -----------------------------------------------------------------------------
-- 3. A report's copy of the text goes with the kept copy of the row
-- -----------------------------------------------------------------------------

-- A deleted account's kept copies go with its private.deleted_accounts row,
-- once its year is over and no report about them is open. The copies of
-- the text that the (reviewed) reports about such a row kept go then too,
-- unless the row itself is still there.
create or replace function private.retained_record_gone()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_kind text := substr(old.kind, 10);
  v_id   uuid;
  v_live boolean;
begin
  if old.kind not like 'reported\_%' or v_kind = 'message' then return null; end if;
  v_id := (old.record ->> 'id')::uuid;
  v_live := case v_kind
              when 'job'     then exists (select 1 from public.jobs j where j.id = v_id)
              when 'post'    then exists (select 1 from public.posts p where p.id = v_id)
              when 'comment' then exists (select 1 from public.post_comments c where c.id = v_id)
              when 'user'    then exists (select 1 from public.profiles pr where pr.id = v_id)
              else true
            end;
  if v_live then return null; end if;
  delete from private.report_snapshots s using public.reports r
   where s.report_id = r.id and r.target_kind = v_kind and r.target_id = v_id
     and r.resolution is not null;
  return null;
end;
$$;

revoke all on function private.retained_record_gone() from public, anon, authenticated;

drop trigger if exists retained_record_gone on private.retained_records;
create trigger retained_record_gone after delete on private.retained_records
  for each row execute function private.retained_record_gone();

-- Copies already left behind by a kept copy that went.
delete from private.report_snapshots s using public.reports r
 where s.report_id = r.id and r.resolution is not null
   and private.retained_report_target(r.target_kind, r.target_id) is null
   and not case r.target_kind
             when 'job'     then exists (select 1 from public.jobs j where j.id = r.target_id)
             when 'post'    then exists (select 1 from public.posts p where p.id = r.target_id)
             when 'comment' then exists (select 1 from public.post_comments c where c.id = r.target_id)
             when 'user'    then exists (select 1 from public.profiles pr where pr.id = r.target_id)
             else true
           end;

-- -----------------------------------------------------------------------------
-- 5. An account made older must be written to again
-- -----------------------------------------------------------------------------

-- An account (adult_id) that a change of birth year made count as an adult
-- for writing to young people, and a young person (minor_id) it had a chat
-- with then: it may write to them again once they have written to it
-- after `since`, or have applied to one of its jobs.
create table if not exists private.contact_reconfirm (
  adult_id uuid not null references public.profiles (id) on delete cascade,
  minor_id uuid not null references public.profiles (id) on delete cascade,
  since    timestamptz not null default now(),
  primary key (adult_id, minor_id)
);
create index if not exists contact_reconfirm_minor_idx on private.contact_reconfirm (minor_id);
revoke all on private.contact_reconfirm from public, anon, authenticated;
grant select on private.contact_reconfirm to service_role;

create or replace function private.needs_reply_again(p_sender uuid, p_other uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from private.contact_reconfirm k
     where k.adult_id = p_sender and k.minor_id = p_other
       and not exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                        where a.worker_id = p_other and j.employer_id = p_sender and a.status <> 'withdrawn')
       and not exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                        where m.sender_id = p_other and m.created_at > k.since
                          and c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)));
$$;

-- As in 20261211001000_youth_safety_fixes.sql, with minor_reply_needed.
create or replace function private.contact_refusal(p_sender uuid, p_other uuid, p_new_conversation boolean)
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
begin
  if not private.is_minor(p_other) or private.is_minor_sender(p_sender) then
    return null;
  end if;
  if private.is_restricted(p_sender) then
    return 'restricted';
  end if;
  if private.needs_reply_again(p_sender, p_other) then
    return 'minor_reply_needed';
  end if;
  if p_new_conversation
     and not exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                      where a.worker_id = p_other and j.employer_id = p_sender and a.status <> 'withdrawn')
     and not exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                      where m.sender_id = p_other
                        and c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
    return 'minor_contact';
  end if;
  return null;
end;
$$;

-- As in 20261211000000_youth_safety.sql, with minor_reply_needed.
create or replace function private.refuse_contact(p_why text)
returns void
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if p_why = 'restricted' then
    raise exception using errcode = '42501', hint = 'restricted',
      message = 'After several reports this account can''t message people under 18 until a moderator has reviewed them.';
  end if;
  if p_why = 'minor_reply_needed' then
    raise exception using errcode = '42501', hint = 'minor_reply_needed',
      message = 'Your year of birth was corrected, so you now count as an adult: you can write to this person '
                'again once they write to you.';
  end if;
  raise exception using errcode = '42501', hint = 'minor_contact',
    message = 'Adults can only start a chat with someone under 18 who applied to their job or wrote to them first.';
end;
$$;

-- As in 20261211001000_youth_safety_fixes.sql; when the change makes the
-- account count as an adult for writing to young people, each young person
-- it has a chat with must write to it again first.
create or replace function private.private_details_age_changed()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_was_minor boolean;
begin
  if tg_op = 'UPDATE' and new.birth_year is not distinct from old.birth_year then return null; end if;
  v_was_minor := tg_op = 'UPDATE' and private.is_minor_sender(new.user_id);
  if new.birth_year is not null then
    insert into private.birth_year_floor as f (user_id, birth_year) values (new.user_id, new.birth_year)
    on conflict (user_id) do update
      set birth_year = case when private.from_client() then least(f.birth_year, excluded.birth_year)
                            else excluded.birth_year end;
  end if;
  if v_was_minor and not private.is_minor_sender(new.user_id) then
    insert into private.contact_reconfirm as k (adult_id, minor_id, since)
    select distinct new.user_id, o.other, now()
      from public.conversations c
     cross join lateral (select case when c.user_a = new.user_id then c.user_b else c.user_a end as other) o
     where new.user_id in (c.user_a, c.user_b) and private.is_minor(o.other)
    on conflict (adult_id, minor_id) do update set since = excluded.since;
  end if;
  update public.conversations c set minor_adult = private.minor_adult(c.user_a, c.user_b)
   where (c.user_a = new.user_id or c.user_b = new.user_id)
     and c.minor_adult is distinct from private.minor_adult(c.user_a, c.user_b);
  return null;
end;
$$;

revoke all on function private.needs_reply_again(uuid, uuid) from public, anon, authenticated;
revoke all on function private.contact_refusal(uuid, uuid, boolean) from public, anon, authenticated;
revoke all on function private.refuse_contact(text) from public, anon, authenticated;
revoke all on function private.private_details_age_changed() from public, anon, authenticated;
grant execute on function private.needs_reply_again(uuid, uuid) to service_role;

-- -----------------------------------------------------------------------------
-- 4 + 5. contact_check
-- -----------------------------------------------------------------------------

-- As in 20261212000200_report_evidence_and_limits.sql; a call about
-- someone the caller has any chat with (a job's too) isn't counted.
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
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)) then
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  perform private.rate_limit('contact_check');
  return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, true));
end;
$$;

revoke all on function public.contact_check(uuid) from public, anon;
grant execute on function public.contact_check(uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
