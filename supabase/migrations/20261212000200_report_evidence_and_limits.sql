-- Gigvanta: reported text is kept as it was, a deleted reporter counts once,
-- and the limits on age answers hold.
--
--   1. contact_check counted calls that tell nothing: a young person's
--      (always "go ahead": they may write to anyone) and ones about someone
--      the caller already has a chat with (who can see the chat's
--      minor_adult anyway). After ten clicks on Message the app wouldn't
--      open the person's own chats. Neither is counted now, and a young
--      person's new chats aren't checked against contact_check either.
--   2. A new chat that was accepted (the other person is an adult) counted
--      only under 'conversation', which had an hourly limit and no daily
--      one, so an account could sort about 30 profiles an hour into
--      "adult", all day. 'conversation' now has a daily limit too.
--   3. The author of a reported post, comment, job or profile could edit
--      it or soft-delete it after the report, and the moderation queue
--      then showed the new text. Each report now keeps the reported text
--      as it was when it was filed (private.report_snapshots), and the
--      queue shows the first one.
--   4. Reports a deleted account filed stayed (20261212000100) and each
--      counted as its own reporter, so one person could report, delete
--      the account, sign up again with the same email and report again
--      until three "reporters" hid anything or limited anyone. Reporters
--      are now counted by email (private.reporter_key): a deleted account's
--      reports by the email it had, a live account's by its email now.
--      Those reports go once they are reviewed and the deleted account's
--      year is over.
--   5. moderation_queue said acted_on = false for a hidden job deleted with
--      its employer's account (the kept copy was never read).

-- -----------------------------------------------------------------------------
-- 1 + 2. Limits
-- -----------------------------------------------------------------------------

insert into private.rate_limits (kind, per, new_account, established) values
  ('conversation', interval '1 day', 20, 100)
on conflict (kind, per) do nothing;

create or replace function private.conversations_safety()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_me    uuid := auth.uid();
  v_other uuid;
  v_why   text;
begin
  new.minor_adult := private.minor_adult(new.user_a, new.user_b);
  if tg_op = 'UPDATE' then return new; end if;
  if not private.from_client() or v_me is null or v_me not in (new.user_a, new.user_b) then
    return new;   -- RLS decides
  end if;
  -- Already there (sent again, or the other person opened it first): the
  -- conflict answers, as before.
  if exists (select 1 from public.conversations c
              where c.id = new.id
                 or (c.user_a = new.user_a and c.user_b = new.user_b and c.job_id is not distinct from new.job_id)) then
    return new;
  end if;
  -- A young person may start a chat with anyone: nothing is answered.
  if private.is_minor_sender(v_me) then
    perform private.rate_limit('conversation');
    return new;
  end if;
  -- Both limits before the answer, so that over either one every new chat
  -- gets the same 429, whoever it is with.
  perform private.rate_limit_check('contact_check');
  perform private.rate_limit_check('conversation');
  v_other := case when v_me = new.user_a then new.user_b else new.user_a end;
  v_why := private.contact_refusal(v_me, v_other, true);
  if v_why is not null then
    perform private.rate_limit('contact_check');
    perform private.refuse_contact_quietly(v_why);
    return null;
  end if;
  perform private.rate_limit('conversation');
  return new;
end;
$$;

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
  -- Answers that tell nothing new aren't counted: a young person's (always
  -- null), and one about a chat that already exists (what sending a
  -- message in it would answer).
  if private.is_minor_sender(v_me) then
    return jsonb_build_object('refusal', null);
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other) and c.job_id is null) then
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  perform private.rate_limit('contact_check');
  return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, true));
end;
$$;

revoke all on function private.conversations_safety() from public, anon, authenticated;
revoke all on function public.contact_check(uuid) from public, anon;
grant execute on function public.contact_check(uuid) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 3. What was reported, as it was
-- -----------------------------------------------------------------------------

create table if not exists private.report_snapshots (
  report_id uuid primary key references public.reports (id) on delete cascade,
  content   jsonb not null
);
revoke all on private.report_snapshots from public, anon, authenticated;
grant select on private.report_snapshots to service_role;

-- The reported text when the report is filed. A profile's name isn't kept
-- (the queue shows the current one while the account exists).
create or replace function private.reports_snapshot()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_content jsonb;
begin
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

drop trigger if exists reports_snapshot on public.reports;
create trigger reports_snapshot after insert on public.reports
  for each row execute function private.reports_snapshot();

-- -----------------------------------------------------------------------------
-- 4. A deleted reporter counts once
-- -----------------------------------------------------------------------------

-- The deleted account that filed a report (set by delete_my_account). The
-- report goes with that account's private.deleted_accounts row, which
-- stays while the report is open.
alter table public.reports add column if not exists former_reporter_id uuid
  references private.deleted_accounts (account_id) on delete cascade;
create index if not exists reports_former_reporter_idx on public.reports (former_reporter_id);

-- Only delete_my_account sets it.
create or replace function private.reports_no_former_reporter()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  new.former_reporter_id := null;
  return new;
end;
$$;

revoke all on function private.reports_no_former_reporter() from public, anon, authenticated;

drop trigger if exists reports_no_former_reporter on public.reports;
create trigger reports_no_former_reporter before insert on public.reports
  for each row execute function private.reports_no_former_reporter();

-- Who filed a report, for counting distinct reporters: the email's hash,
-- for a live account its email now and for a deleted one the email it had,
-- so signing up again with the same email is the same reporter. Null for a
-- report that lost its reporter before former_reporter_id existed (it
-- isn't counted).
create or replace function private.reporter_key(p_reporter uuid, p_former uuid)
returns text
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case
           when p_reporter is not null then
             coalesce((select encode(extensions.digest(lower(u.email), 'sha256'), 'hex')
                         from auth.users u where u.id = p_reporter and coalesce(u.email, '') <> ''),
                      p_reporter::text)
           when p_former is not null then
             coalesce((select d.email_sha256 from private.deleted_accounts d
                        where d.account_id = p_former
                          and d.email_sha256 <> encode(extensions.digest('', 'sha256'), 'hex')),
                      p_former::text)
         end;
$$;

revoke all on function private.reporter_key(uuid, uuid) from public, anon, authenticated;
grant execute on function private.reporter_key(uuid, uuid) to service_role;

-- As in 20261212000100_account_deletion_keeps_reports.sql, counting
-- reporters by private.reporter_key.
create or replace function private.account_reporters(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int
    from public.reports r
   where r.reporter_id is distinct from p_user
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

  select count(distinct private.reporter_key(reporter_id, former_reporter_id)) into v_count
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

revoke all on function private.account_reporters(uuid) from public, anon, authenticated;
revoke all on function private.reports_auto_hide() from public, anon, authenticated;
grant execute on function private.account_reporters(uuid) to service_role;

-- -----------------------------------------------------------------------------
-- 3 + 4 + 5. The moderation queue
-- -----------------------------------------------------------------------------

-- As in 20261212000100_account_deletion_keeps_reports.sql, with: the text
-- as it was when first reported (`snap`); reporters counted by
-- private.reporter_key; a deleted job's kept copy read for acted_on.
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
         when 'job'     then coalesce((q.snap ->> 'title') || E'\n' || (q.snap ->> 'description'),
                                      (select h.title || E'\n' || h.description from private.hidden_jobs h
                                        where h.job_id = q.target_id and h.restored_at is null),
                                      (select j.title || E'\n' || j.description from public.jobs j
                                        where j.id = q.target_id),
                                      (q.kept ->> 'title') || E'\n' || (q.kept ->> 'description'))
         when 'post'    then coalesce(q.snap ->> 'body',
                                      (select p.body from public.posts p where p.id = q.target_id),
                                      q.kept ->> 'body')
         when 'comment' then coalesce(q.snap ->> 'body',
                                      (select c.body from public.post_comments c where c.id = q.target_id),
                                      q.kept ->> 'body')
         when 'message' then coalesce((select m.body from public.messages m where m.id = q.target_id),
                                      q.kept ->> 'body')
         when 'user'    then coalesce((select pr.display_name
                                              || coalesce(E'\n' || case when q.snap is null then pr.bio
                                                                        else q.snap ->> 'bio' end, '')
                                         from public.profiles pr where pr.id = q.target_id),
                                      q.snap ->> 'bio',
                                      q.kept ->> 'bio')
       end as content
  from (select r.target_kind,
               r.target_id,
               count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int as reporters,
               min(r.created_at) as first_reported,
               max(r.created_at) as last_reported,
               array_agg(r.reason order by r.created_at) as reasons,
               (array_agg(s.content order by r.created_at) filter (where s.content is not null))[1] as snap,
               private.retained_report_target(r.target_kind, r.target_id) as kept
          from public.reports r
          left join private.report_snapshots s on s.report_id = r.id
         where r.resolution is null
         group by r.target_kind, r.target_id) q;

revoke all on public.moderation_queue from public, anon, authenticated;
grant select on public.moderation_queue to service_role;

-- -----------------------------------------------------------------------------
-- 4. Deleting an account
-- -----------------------------------------------------------------------------

-- As in 20261212000100_account_deletion_keeps_reports.sql, with: the
-- reports the person filed keep the account as former_reporter_id; a
-- deleted account's row (and with it those reports) stays while any of
-- them is open, and goes once its year is over and all are reviewed.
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

notify pgrst, 'reload schema';
