-- =============================================================================
-- Gigvanta: safety rules for young users
--
--   1. Contact rules (MOD-1). An adult may not START a conversation with
--      someone under 18 unless that person applied to one of the adult's jobs
--      (an application that wasn't withdrawn) or has already written to the
--      adult. Conversations that exist keep working. Each conversation
--      carries `minor_adult` (one side under 18, the other not), set by the
--      server, so the app can show its safety note in it.
--      "Under 18" counts as the server counts age everywhere (birth year
--      only, conservatively: current year - birth_year - 1 < 18). Accounts
--      without a birth year (employers may omit it) count as adults.
--   2. Rate limits per account (MOD-2): new conversations, messages, posts,
--      comments and reports, stricter during an account's first day. A
--      refused insert answers HTTP 429 (hint `rate_limit`) and counts for
--      nothing; the app keeps the item and sends it later. Only rows the
--      server doesn't have yet count, so sending an item again is free.
--   3. Reports that do something (MOD-3). Three different people reporting
--      an account, or messages it sent, stop it from messaging anyone under
--      18 (new or existing conversations) until a moderator lifts that. The
--      account is told. Operators review reports with the service-role-only
--      `moderation_queue` view and `moderation_resolve()` function
--      (supabase/README.md, "Moderation").
--   4. Hidden jobs (MOD-6). A job hidden by reports takes no hires: accepting,
--      starting (or jumping from pending to completed) is refused. Its
--      employer and its pending/accepted applicants are told. The employer
--      can't publish the same title or description again (in a new job, or by
--      editing another one) while it is hidden.
--   5. Blocks and applications (MOD-7). A block closes the applications
--      between the two people that haven't started (the blocker's own
--      withdrawn, the other person's declined, as the app does), without
--      notifications, and an application can't be accepted or started
--      across a block.
--
-- Refusals carry a `hint` the app turns into its own message:
-- minor_contact, restricted, rate_limit, job_hidden, repost, blocked.
--
-- Idempotent: safe to run again.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 0. Helpers
-- -----------------------------------------------------------------------------

-- Under 18, counted conservatively from the birth year. No birth year: no.
create or replace function private.is_minor(p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce((select extract(year from now())::int - d.birth_year - 1 < 18
                     from public.private_details d
                    where d.user_id = p_user and d.birth_year is not null), false);
$$;

-- True when the change comes from a client (PostgREST's anon/authenticated
-- role) and not from another trigger or the service role.
create or replace function private.from_client()
returns boolean
language sql stable
set search_path = public, pg_temp
as $$
  select coalesce(current_setting('role', true), '') in ('anon', 'authenticated') and pg_trigger_depth() <= 1;
$$;

-- -----------------------------------------------------------------------------
-- 1. Account restrictions (set by reports, lifted by moderators)
-- -----------------------------------------------------------------------------

create table if not exists private.account_restrictions (
  user_id    uuid primary key references public.profiles(id) on delete cascade,
  reason     text not null,
  created_at timestamptz not null default now(),
  lifted_at  timestamptz,
  note       text
);
revoke all on private.account_restrictions from public, anon, authenticated;

create or replace function private.is_restricted(p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (select 1 from private.account_restrictions r where r.user_id = p_user and r.lifted_at is null);
$$;

-- Why p_sender may not write to p_other (null: they may). A new
-- conversation from an adult to someone under 18 needs a reason to exist;
-- a restricted account can't write to anyone under 18 at all.
create or replace function private.contact_refusal(p_sender uuid, p_other uuid, p_new_conversation boolean)
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
begin
  if not private.is_minor(p_other) or private.is_minor(p_sender) then
    return null;
  end if;
  if private.is_restricted(p_sender) then
    return 'restricted';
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
  raise exception using errcode = '42501', hint = 'minor_contact',
    message = 'Adults can only start a chat with someone under 18 who applied to their job or wrote to them first.';
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. Rate limits
-- -----------------------------------------------------------------------------

create table if not exists private.rate_limits (
  kind        text not null,
  per         interval not null,
  new_account int not null,   -- during the account's first day
  established int not null,
  primary key (kind, per)
);
revoke all on private.rate_limits from public, anon, authenticated;

insert into private.rate_limits (kind, per, new_account, established) values
  ('conversation', interval '1 hour',   10,  30),
  ('message',      interval '1 minute', 15,  30),
  ('message',      interval '1 hour',  150, 400),
  ('post',         interval '1 hour',   10,  20),
  ('comment',      interval '1 hour',   30,  60),
  ('report',       interval '1 hour',   15,  30)
on conflict (kind, per) do nothing;

create table if not exists private.rate_events (
  user_id uuid not null,
  kind    text not null,
  at      timestamptz not null default clock_timestamp()
);
create index if not exists rate_events_user_kind_at_idx on private.rate_events (user_id, kind, at);
revoke all on private.rate_events from public, anon, authenticated;

-- Counts one `p_kind` for the signed-in caller, or refuses it (HTTP 429)
-- when one of that kind's limits is reached.
create or replace function private.rate_limit(p_kind text)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_me  uuid := auth.uid();
  v_new boolean;
  v_lim record;
  v_n   int;
begin
  if v_me is null then return; end if;
  select coalesce(p.created_at > now() - interval '1 day', true) into v_new from public.profiles p where p.id = v_me;
  v_new := coalesce(v_new, true);
  for v_lim in select * from private.rate_limits where kind = p_kind loop
    select count(*) into v_n from private.rate_events e
     where e.user_id = v_me and e.kind = p_kind and e.at > clock_timestamp() - v_lim.per;
    if v_n >= (case when v_new then v_lim.new_account else v_lim.established end) then
      raise exception using errcode = 'PT429', hint = 'rate_limit', detail = p_kind,
        message = 'You''re sending a lot in a short time. Wait a little and it will go through.';
    end if;
  end loop;
  insert into private.rate_events (user_id, kind) values (v_me, p_kind);
  delete from private.rate_events where user_id = v_me and at < clock_timestamp() - interval '1 day';
end;
$$;

-- One trigger function for the rate-limited tables. A row the server already
-- has (an upsert, or a copy sent again after a lost answer) isn't counted:
-- the insert turns into an update or a conflict.
create or replace function private.rate_limit_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_exists boolean;
begin
  if not private.from_client() then return new; end if;
  execute format('select exists (select 1 from public.%I where id = $1)', tg_table_name) into v_exists using new.id;
  if v_exists then return new; end if;
  perform private.rate_limit(tg_argv[0]);
  return new;
end;
$$;

drop trigger if exists rate_limit on public.posts;
create trigger rate_limit before insert on public.posts
  for each row execute function private.rate_limit_insert('post');
drop trigger if exists rate_limit on public.post_comments;
create trigger rate_limit before insert on public.post_comments
  for each row execute function private.rate_limit_insert('comment');
drop trigger if exists rate_limit on public.reports;
create trigger rate_limit before insert on public.reports
  for each row execute function private.rate_limit_insert('report');

-- -----------------------------------------------------------------------------
-- 3. Conversations and messages
-- -----------------------------------------------------------------------------

alter table public.conversations add column if not exists minor_adult boolean not null default false;

update public.conversations c set minor_adult = true
 where not c.minor_adult and private.is_minor(c.user_a) <> private.is_minor(c.user_b);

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
  if tg_op = 'UPDATE' then
    if coalesce(current_setting('role', true), '') in ('anon', 'authenticated') then
      new.minor_adult := old.minor_adult;   -- set by the server only
    end if;
    return new;
  end if;

  new.minor_adult := private.is_minor(new.user_a) <> private.is_minor(new.user_b);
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
  v_other := case when v_me = new.user_a then new.user_b else new.user_a end;
  v_why := private.contact_refusal(v_me, v_other, true);
  if v_why is not null then perform private.refuse_contact(v_why); end if;
  perform private.rate_limit('conversation');
  return new;
end;
$$;

drop trigger if exists conversations_safety on public.conversations;
create trigger conversations_safety before insert or update on public.conversations
  for each row execute function private.conversations_safety();

create or replace function private.messages_safety()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_me    uuid := auth.uid();
  v_other uuid;
  v_why   text;
begin
  if not private.from_client() or v_me is null then return new; end if;
  if exists (select 1 from public.messages m where m.id = new.id) then return new; end if;
  select case when c.user_a = v_me then c.user_b else c.user_a end into v_other
    from public.conversations c
   where c.id = new.conversation_id and v_me in (c.user_a, c.user_b);
  if v_other is null then return new; end if;   -- RLS refuses
  v_why := private.contact_refusal(v_me, v_other, false);
  if v_why is not null then perform private.refuse_contact(v_why); end if;
  perform private.rate_limit('message');
  return new;
end;
$$;

drop trigger if exists messages_safety on public.messages;
create trigger messages_safety before insert on public.messages
  for each row execute function private.messages_safety();

-- -----------------------------------------------------------------------------
-- 4. Reports: review state, effects on accounts and messages, notifications
-- -----------------------------------------------------------------------------

alter table public.reports add column if not exists resolution text
  check (resolution is null or resolution in ('upheld', 'dismissed'));
alter table public.reports add column if not exists reviewed_at timestamptz;

-- Clients file reports; only moderators (moderation_resolve) review them.
create or replace function private.reports_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if coalesce(current_setting('role', true), '') in ('anon', 'authenticated') then
    new.resolution := null;
    new.reviewed_at := null;
  end if;
  return new;
end;
$$;

drop trigger if exists reports_guard on public.reports;
create trigger reports_guard before insert on public.reports
  for each row execute function private.reports_guard();

-- The account a 'user' or 'message' report is about.
create or replace function private.reported_account(p_kind text, p_target uuid)
returns uuid
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case p_kind
           when 'user' then (select id from public.profiles where id = p_target)
           when 'message' then (select sender_id from public.messages where id = p_target)
         end;
$$;

-- Different people (not the account itself) with open or upheld reports
-- about an account or the messages it sent.
create or replace function private.account_reporters(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select count(distinct r.reporter_id)::int
    from public.reports r
   where r.reporter_id <> p_user
     and r.resolution is distinct from 'dismissed'
     and ((r.target_kind = 'user' and r.target_id = p_user)
       or (r.target_kind = 'message'
           and exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = p_user)));
$$;

create or replace function private.restrict_account(p_user uuid, p_reason text)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
begin
  if private.is_restricted(p_user) then return; end if;
  insert into private.account_restrictions (user_id, reason) values (p_user, p_reason)
  on conflict (user_id) do update set reason = excluded.reason, created_at = now(), lifted_at = null, note = null;
  perform private.notify(p_user, 'account_restricted', 'Messaging limited',
    'Several people reported your account, so you can''t message anyone under 18 for now. '
    || 'A Gigvanta moderator will review the reports.', null);
end;
$$;

-- A job hidden by moderation: its employer and the people waiting on it are told.
create or replace function private.tell_job_hidden(p_job uuid)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare v_job public.jobs%rowtype; v_worker uuid;
begin
  select * into v_job from public.jobs where id = p_job;
  if not found then return; end if;
  perform private.notify(v_job.employer_id, 'job_hidden', 'Job hidden after reports',
    format('"%s" was reported by several people. It is hidden and can''t take applications or hires '
           'until a Gigvanta moderator has reviewed it.', v_job.title), p_job);
  for v_worker in select a.worker_id from public.applications a
                   where a.job_id = p_job and a.status in ('pending', 'accepted') loop
    perform private.notify(v_worker, 'job_hidden', 'Job on hold',
      format('"%s" was reported by several people. Nobody can be hired for it until a Gigvanta '
             'moderator has reviewed it.', v_job.title), p_job);
  end loop;
end;
$$;

-- 3 distinct reporters (other than the owner) hide a job, post or comment
-- (as in 20261203000000_content_moderation.sql), now leaving out reports a
-- moderator dismissed. Reports about an account or its messages limit the
-- account (section 1).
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

  select count(distinct reporter_id) into v_count
    from public.reports
   where target_kind = new.target_kind and target_id = new.target_id and reporter_id <> v_owner
     and resolution is distinct from 'dismissed';
  if v_count < 3 then return null; end if;

  if new.target_kind = 'job' then
    update public.jobs set hidden = true where id = new.target_id and not hidden;
    if found then perform private.tell_job_hidden(new.target_id); end if;
  elsif new.target_kind = 'post' then
    update public.posts set hidden = true where id = new.target_id and not hidden;
  else
    update public.post_comments set hidden = true where id = new.target_id and not hidden;
  end if;
  return null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. Hidden jobs and blocks: no hires
-- -----------------------------------------------------------------------------

create or replace function private.applications_safety_guard()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_job public.jobs%rowtype;
begin
  if not private.from_client() then return new; end if;
  if new.status is distinct from old.status
     and (new.status in ('accepted', 'in_progress') or (new.status = 'completed' and old.status = 'pending')) then
    select * into v_job from public.jobs where id = new.job_id;
    if exists (select 1 from public.blocked_users b
                where not b.deleted
                  and ((b.blocker_id = new.worker_id and b.blocked_id = v_job.employer_id)
                    or (b.blocker_id = v_job.employer_id and b.blocked_id = new.worker_id))) then
      raise exception using errcode = '42501', hint = 'blocked',
        message = 'One of you has blocked the other, so this application can''t go ahead.';
    end if;
    if v_job.hidden then
      raise exception using errcode = '42501', hint = 'job_hidden',
        message = 'This job was hidden after reports. Nobody can be hired for it until a moderator has reviewed it.';
    end if;
  end if;
  return new;
end;
$$;

-- After applications_guard and applications_guard_age (name order).
drop trigger if exists applications_guard_safety on public.applications;
create trigger applications_guard_safety before update of status on public.applications
  for each row execute function private.applications_safety_guard();

-- Text compared for "the same job again": letters and digits only, any case.
create or replace function private.job_text_key(p_text text)
returns text
language sql immutable
set search_path = public, pg_temp
as $$ select lower(regexp_replace(coalesce(p_text, ''), '[^[:alnum:]]+', '', 'g')); $$;

create or replace function private.jobs_repost_guard()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if not private.from_client() then return new; end if;
  if tg_op = 'UPDATE' and new.title is not distinct from old.title
     and new.description is not distinct from old.description then
    return new;
  end if;
  if exists (select 1 from public.jobs h
              where h.employer_id = new.employer_id and h.hidden and h.id <> new.id
                and (private.job_text_key(h.title) = private.job_text_key(new.title)
                  or private.job_text_key(h.description) = private.job_text_key(new.description))) then
    raise exception using errcode = '42501', hint = 'repost',
      message = 'A job with this title or description was hidden after reports. It can''t be posted again '
                'until a moderator has reviewed it.';
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_repost_guard on public.jobs;
create trigger jobs_repost_guard before insert or update of title, description on public.jobs
  for each row execute function private.jobs_repost_guard();

-- Notifications are not sent while a block closes applications.
create or replace function private.notify(p_user uuid, p_kind text, p_title text, p_body text, p_link uuid,
                                          p_actor uuid default null)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
begin
  if current_setting('gigvanta.closing_for_block', true) = 'on' then return; end if;
  insert into public.notifications (user_id, kind, title, body, link_id, actor_id)
  values (p_user, p_kind, left(p_title, 200), left(coalesce(p_body, ''), 500), p_link, p_actor);
end;
$$;

-- A new block (or one made again after an unblock) closes the applications
-- between the two people that haven't started, as SafetyService::block()
-- does in the app: the blocker's own are withdrawn, the other person's
-- declined. Work under way is left alone.
create or replace function private.blocked_users_close_applications()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if new.deleted or (tg_op = 'UPDATE' and not old.deleted) then return null; end if;
  perform set_config('gigvanta.closing_for_block', 'on', true);
  update public.applications a set status = 'withdrawn'
    from public.jobs j
   where j.id = a.job_id and a.worker_id = new.blocker_id and j.employer_id = new.blocked_id
     and a.status in ('pending', 'accepted');
  update public.applications a set status = 'rejected'
    from public.jobs j
   where j.id = a.job_id and a.worker_id = new.blocked_id and j.employer_id = new.blocker_id
     and a.status in ('pending', 'accepted');
  perform set_config('gigvanta.closing_for_block', 'off', true);
  return null;
end;
$$;

drop trigger if exists blocked_users_close_applications on public.blocked_users;
create trigger blocked_users_close_applications after insert or update of deleted on public.blocked_users
  for each row execute function private.blocked_users_close_applications();

-- -----------------------------------------------------------------------------
-- 6. Moderation (service role only)
-- -----------------------------------------------------------------------------

-- Everything reported that no moderator has reviewed yet, one row per item.
create or replace view public.moderation_queue as
select r.target_kind,
       r.target_id,
       count(distinct r.reporter_id)::int as reporters,
       min(r.created_at) as first_reported,
       max(r.created_at) as last_reported,
       array_agg(r.reason order by r.created_at) as reasons,
       case r.target_kind
         when 'job'     then (select j.hidden from public.jobs j where j.id = r.target_id)
         when 'post'    then (select p.hidden from public.posts p where p.id = r.target_id)
         when 'comment' then (select c.hidden from public.post_comments c where c.id = r.target_id)
         else private.is_restricted(private.reported_account(r.target_kind, r.target_id))
       end as acted_on,
       case r.target_kind
         when 'job'     then (select j.employer_id from public.jobs j where j.id = r.target_id)
         when 'post'    then (select p.author_id from public.posts p where p.id = r.target_id)
         when 'comment' then (select c.author_id from public.post_comments c where c.id = r.target_id)
         else private.reported_account(r.target_kind, r.target_id)
       end as account_id,
       case r.target_kind
         when 'job'     then (select j.title || E'\n' || j.description from public.jobs j where j.id = r.target_id)
         when 'post'    then (select p.body from public.posts p where p.id = r.target_id)
         when 'comment' then (select c.body from public.post_comments c where c.id = r.target_id)
         when 'message' then (select m.body from public.messages m where m.id = r.target_id)
         when 'user'    then (select pr.display_name || coalesce(E'\n' || pr.bio, '')
                                from public.profiles pr where pr.id = r.target_id)
       end as content
  from public.reports r
 where r.resolution is null
 group by r.target_kind, r.target_id;

revoke all on public.moderation_queue from public, anon, authenticated;
grant select on public.moderation_queue to service_role;

-- A moderator's decision on everything reported about one item:
--   'restore': nothing wrong. A hidden job, post or comment is shown again,
--              an account's messaging limit is lifted, and these reports no
--              longer count.
--   'uphold':  the reports were right. A job, post or comment stays (or is)
--              hidden; the account (or the sender of a message) can't message
--              anyone under 18.
-- Reporters are told the outcome. Returns how many reports were reviewed.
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
    update public.jobs set hidden = (p_decision = 'uphold') where id = p_target_id;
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

  with done as (
    update public.reports set resolution = case when p_decision = 'uphold' then 'upheld' else 'dismissed' end,
                              reviewed_at = now()
     where target_kind = p_target_kind and target_id = p_target_id and resolution is null
    returning reporter_id)
  select count(*), coalesce(array_agg(distinct reporter_id), '{}') into v_n, v_reporters from done;

  -- Lifting an account's limit also clears the other open reports that
  -- counted towards it, so the next report doesn't limit it again at once.
  if p_decision = 'restore' and v_account is not null and p_target_kind in ('user', 'message') then
    update public.reports r set resolution = 'dismissed', reviewed_at = now()
     where r.resolution is null
       and ((r.target_kind = 'user' and r.target_id = v_account)
         or (r.target_kind = 'message'
             and exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = v_account)));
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

-- Every account currently limited by reports or a moderator.
create or replace view public.moderation_restrictions as
select r.user_id, p.display_name, r.reason, r.created_at, private.account_reporters(r.user_id) as reporters
  from private.account_restrictions r
  join public.profiles p on p.id = r.user_id
 where r.lifted_at is null;

revoke all on public.moderation_restrictions from public, anon, authenticated;
grant select on public.moderation_restrictions to service_role;

-- Rate limits a moderator resets for an account (e.g. after a mistake).
create or replace function public.moderation_reset_rate_limits(p_user uuid)
returns void
language sql volatile security definer
set search_path = public, pg_temp
as $$ delete from private.rate_events where user_id = p_user; $$;

-- -----------------------------------------------------------------------------
-- 7. Privileges
-- -----------------------------------------------------------------------------

revoke all on function private.is_minor(uuid) from public, anon, authenticated;
revoke all on function private.from_client() from public, anon, authenticated;
revoke all on function private.is_restricted(uuid) from public, anon, authenticated;
revoke all on function private.contact_refusal(uuid, uuid, boolean) from public, anon, authenticated;
revoke all on function private.refuse_contact(text) from public, anon, authenticated;
revoke all on function private.rate_limit(text) from public, anon, authenticated;
revoke all on function private.rate_limit_insert() from public, anon, authenticated;
revoke all on function private.conversations_safety() from public, anon, authenticated;
revoke all on function private.messages_safety() from public, anon, authenticated;
revoke all on function private.reports_guard() from public, anon, authenticated;
revoke all on function private.reported_account(text, uuid) from public, anon, authenticated;
revoke all on function private.account_reporters(uuid) from public, anon, authenticated;
revoke all on function private.restrict_account(uuid, text) from public, anon, authenticated;
revoke all on function private.tell_job_hidden(uuid) from public, anon, authenticated;
revoke all on function private.reports_auto_hide() from public, anon, authenticated;
revoke all on function private.applications_safety_guard() from public, anon, authenticated;
revoke all on function private.job_text_key(text) from public, anon, authenticated;
revoke all on function private.jobs_repost_guard() from public, anon, authenticated;
revoke all on function private.notify(uuid, text, text, text, uuid, uuid) from public, anon, authenticated;
revoke all on function private.blocked_users_close_applications() from public, anon, authenticated;
revoke all on function public.moderation_resolve(text, uuid, text, text) from public, anon, authenticated;
revoke all on function public.moderation_reset_rate_limits(uuid) from public, anon, authenticated;
grant execute on function public.moderation_resolve(text, uuid, text, text) to service_role;
-- Used by the moderation views (a view checks function privileges as its reader).
grant execute on function private.is_restricted(uuid), private.reported_account(text, uuid),
  private.account_reporters(uuid) to service_role;
grant execute on function public.moderation_reset_rate_limits(uuid) to service_role;

notify pgrst, 'reload schema';
