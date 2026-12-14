-- Admins can suspend an account: logged, reversible, nothing deleted.
--
-- public.admin_suspend_account(p_user, p_reason, p_until default null), for
-- admins only (private.admin_caller(); private.suspension_settings can
-- extend it to moderators later), does all of this at once:
--   * records the suspension in private.suspensions (who, why, until when,
--     by whom). One open suspension per account; p_until null means until an
--     admin lifts it;
--   * signs the account out everywhere: auth.users.banned_until (GoTrue then
--     answers a password sign-in with user_banned and refuses a refresh) and
--     its auth sessions and refresh tokens go. If the platform ever refuses
--     these writes, the suspension still holds through the guard below, and
--     the result says signed_out false;
--   * hides what the account shows to others, and records each item in
--     private.suspension_items: its open jobs, its visible posts and its
--     visible comments get hidden = true. Applicants of a hidden job are told
--     it is on hold, without its title and not that it was reported
--     (jobs_hidden_changed doesn't call tell_job_hidden while
--     gigvanta.suspending is on). Nothing is deleted;
--   * writes a moderation_log row (action admin, decision suspend; lifting
--     writes lift_suspension, an end date suspension_ended; the reason as
--     note; details: the account's name as everyone sees it, as for the
--     other admin rows, and the counts) and an in-app notice to the
--     account (kind account_suspended) with the reason and the contact
--     address (private.suspension_settings.contact, set by the owner).
--
-- While suspended (until lifted, or until p_until passes), the account can't
-- put any new text or content in front of other people. A BEFORE INSERT OR
-- UPDATE trigger, a0_suspension_guard (named to run before every other
-- trigger, so its refusal comes first), refuses with 403 hint `suspended`:
--   messages (new; a changed text), conversations (new; any change), applications (new;
--   any change but withdrawing or rejecting), jobs (new; any change but
--   closing), posts and post_comments (new; any change but deleting),
--   post_likes (new; liking again), reviews (new; any change but deleting),
--   profiles (any change but making a public profile private: an
--   allowlist, so a column added later is refused too),
--   private_details (the full name, which becomes the shown name) and
--   employer_verifications (a request moderators would read).
-- Reports, blocking, reading, notifications, saved jobs and searches, email
-- settings, the data download and account deletion stay allowed here (the
-- GoTrue ban signs the account out, so in practice only until its last
-- access token expires; the notice points to the contact address for a copy
-- of the data or deletion). The guard takes a shared advisory lock on the
-- account that suspending takes exclusively, so a write in flight is hidden
-- with the rest and one sent meanwhile waits and is refused. The guard
-- looks at what the caller (auth.uid()) writes from the API, also through an
-- RPC; what the server does as a consequence (a trigger's own writes, an
-- account deletion's cascades) and what admins, moderators, the operator and
-- the jobs do are never refused.
--
-- public.admin_lift_suspension(p_user, p_reason default null) clears the ban
-- and restores exactly what the suspension hid: an item that is still hidden
-- and that reports haven't hidden meanwhile (an upheld report, or three
-- reporters whose reports aren't dismissed) is shown again; the others stay
-- hidden and are marked kept. A job a moderator had already hidden before
-- the suspension was never recorded, so it stays hidden (unless a moderator
-- restored it during the suspension: see below). A suspension whose
-- end date passes is lifted the same way by the pg_cron job
-- gigvanta-suspensions (every 10 minutes; the guard and GoTrue stop at the
-- end date by themselves).
--
-- Refusals: 403 not_admin (caller), own_case (the caller's own account),
-- is_admin (an admin is never suspended), is_moderator (a moderator
-- suspending or lifting a moderator, only once moderators may suspend),
-- admin_suspension (a moderator lifting an admin's suspension), 404 not_found,
-- 400 reason_required / reason_long / bad_until (an end that isn't a finite
-- time in the future, at most 10 years away; null means until lifted), 409
-- already_suspended.
--
-- Also: public.admin_suspension(p_user) (status and history),
-- public.admin_list_suspensions() (the accounts suspended now),
-- public.admin_find_users gains `suspended` and `suspended_until`,
-- public.my_suspension() (the caller's own suspension, or null) and
-- public.suspension_contact() (the contact address for the sign-in screen,
-- also signed out).
--
-- A suspended moderator has no moderator rights until the suspension ends
-- (private.is_moderator says no; the moderators row stays). While a
-- suspension is open, nothing of the account comes back into view, even when
-- a moderator restores it after a report, also what reports had hidden
-- before, or an admin reopens a closed job (a1_suspension_keeps_hidden); the
-- reports are resolved, the item is recorded, and lifting shows it again.
--
-- Notices that reach applicants because of a suspended employer (a closed
-- job, a rejected application, a cancelled place, a removed job, the nightly
-- close) are written without the job's title, the employer's words or a
-- link (a0_suspension_plain_notice on notifications), in the app and so in
-- any email of them.
--
-- An account deleted while suspended and signed up again with the same email
-- (private.deleted_accounts keeps its hash, and the open suspension keeps a
-- copy after that record goes) is suspended again at once
-- (suspension_carry_over).
--
-- While suspended, the account also uploads no ID files and its verification
-- isn't approved; admins and moderators may edit or delete a job only the
-- suspension hides; notices and emails about its jobs name none of them
-- (section 9).
--
-- Additive: three private tables, new functions and triggers; redefined from
-- their newest bodies: public.admin_find_users and private.is_moderator
-- (20261222000000_admins.sql), private.jobs_hidden_changed and
-- private.jobs_hidden_lock (20261211001000_youth_safety_fixes.sql),
-- private.id_upload_refusal and private.id_documents_check_upload
-- (20261224100000_minor_privacy.sql), public.moderation_resolve
-- (20261224200000_review_safety.sql), private.job_notice and
-- private.email_items_for (20261227000000_safety_highs.sql). private.tell_job_hidden is left
-- alone: other changes redefine it (no job title for an applicant the
-- employer may not contact), and that must keep applying. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------

-- No foreign key on user_id: like moderation_log, the record outlives the
-- account.
create table if not exists private.suspensions (
  id           bigint generated always as identity primary key,
  user_id      uuid not null,
  reason       text not null check (char_length(reason) between 1 and 200),
  until        timestamptz,
  suspended_by uuid not null,
  created_at   timestamptz not null default now(),
  signed_out   boolean not null default false,
  lifted_at    timestamptz,
  lifted_by    uuid,
  lift_reason  text check (char_length(lift_reason) <= 200),
  -- The deleted account's email hash (as private.deleted_accounts keeps it)
  -- while the suspension is open: see suspension_remember_email.
  email_sha256 text,
  -- A finite end within 10 years (GoTrue can't answer for an account
  -- banned until 'infinity' or past the year 9999, nor list any user then).
  check (until is null or (isfinite(until) and until > created_at and until <= created_at + interval '10 years'))
);

-- (Also for a database that ran an earlier draft of this file.)
alter table private.suspensions add column if not exists email_sha256 text;

create unique index if not exists suspensions_one_open on private.suspensions (user_id) where lifted_at is null;
create index if not exists suspensions_user_idx on private.suspensions (user_id, created_at);

-- What a suspension hid. restored_at: shown again when it was lifted;
-- kept_hidden: left hidden then (reports hid it meanwhile, or it is gone).
create table if not exists private.suspension_items (
  suspension_id bigint not null references private.suspensions (id),
  kind          text not null check (kind in ('job', 'post', 'comment')),
  item_id       uuid not null,
  restored_at   timestamptz,
  kept_hidden   boolean not null default false,
  primary key (suspension_id, kind, item_id)
);

create index if not exists suspension_items_item_idx on private.suspension_items (kind, item_id);

-- One row. moderators_may_suspend: lets moderators (not only admins) suspend
-- and lift; contact: the address a suspended person writes to, shown in the
-- notice and on the sign-in screen. The owner sets both in the SQL editor
-- (supabase/README.md, item 44).
create table if not exists private.suspension_settings (
  id                     boolean primary key default true check (id),
  moderators_may_suspend boolean not null default false,
  contact                text check (char_length(contact) <= 100)
);

insert into private.suspension_settings (id) values (true) on conflict (id) do nothing;

revoke all on private.suspensions, private.suspension_items, private.suspension_settings
  from public, anon, authenticated;
grant select on private.suspensions, private.suspension_items, private.suspension_settings to service_role;

-- -----------------------------------------------------------------------------
-- 2. Checks
-- -----------------------------------------------------------------------------

create or replace function private.is_suspended(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null
     and exists (select 1 from private.suspensions s
                  where s.user_id = p and s.lifted_at is null and (s.until is null or s.until > now()));
$$;

-- As in 20261222000000_admins.sql, and a suspended moderator is no moderator
-- until the suspension ends: no report queue, no decisions, no ID documents,
-- no suspending (every moderator right asks this function). The moderators
-- row stays, so lifting gives the rights back as they were. An admin is
-- never suspended.
create or replace function private.is_moderator(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null
     and (exists (select 1 from public.admins a where a.user_id = p)
          or (exists (select 1 from public.moderators m where m.user_id = p) and not private.is_suspended(p)));
$$;

-- Admins; moderators too once private.suspension_settings says so. Anyone
-- else gets 403 not_admin.
create or replace function private.suspension_caller()
returns uuid
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if private.is_admin(v_me) then
    return v_me;
  end if;
  if private.is_moderator(v_me)
     and coalesce((select s.moderators_may_suspend from private.suspension_settings s where s.id), false) then
    return v_me;
  end if;
  return private.admin_caller();
end;
$$;

create or replace function private.suspension_contact_text()
returns text
language sql stable security definer
set search_path = ''
as $$
  select coalesce(' To ask about it, write to '
                    || (select nullif(btrim(s.contact), '') from private.suspension_settings s where s.id) || '.',
                  ' To ask about it, use the contact details on Gigvanta''s website.');
$$;

-- "31 Dec 2026, 18:00 (Prague time)"
create or replace function private.suspension_until_text(p_until timestamptz)
returns text
language sql stable
set search_path = ''
as $$
  select case when p_until is null then 'until a Gigvanta admin lifts it'
              else 'until ' || to_char(p_until at time zone 'Europe/Prague', 'FMDD Mon YYYY, HH24:MI')
                   || ' (Prague time)' end;
$$;

-- Whether reports hid an item meanwhile: an upheld report, or three
-- reporters whose reports aren't dismissed (the auto-hide rule of
-- private.reports_auto_hide).
create or replace function private.suspension_item_held(p_kind text, p_item uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.reports r
                  where r.target_kind = p_kind and r.target_id = p_item and r.resolution = 'upheld')
      or (select count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))
            from public.reports r
           where r.target_kind = p_kind and r.target_id = p_item and not r.own
             and r.resolution is distinct from 'dismissed') >= 3;
$$;

-- -----------------------------------------------------------------------------
-- 3. The guard
-- -----------------------------------------------------------------------------

-- Refuses what a suspended caller writes from the API (see the top). For an
-- UPDATE, only the listed changes pass: everything else in the row must stay
-- as it was.
create or replace function private.suspension_guard()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_me      uuid := auth.uid();
  v_old     jsonb;
  v_new     jsonb;
  v_free    text[];
  v_ok      boolean;
begin
  if v_me is null or not private.from_client()
     or coalesce(current_setting('gigvanta.deleting_account', true), '') <> '' then
    return new;
  end if;
  -- Serialised with admin_suspend_account / admin_lift_suspension, which take
  -- this key exclusively: a write already in flight commits before the
  -- suspension's hiding runs (so it is hidden and recorded with the rest),
  -- and a write that arrives while a suspension is being saved waits for it
  -- and is then refused. Shared, so the account's own writes never wait on
  -- each other.
  perform pg_advisory_xact_lock_shared(hashtext('gigvanta.suspension'), hashtext(v_me::text));
  if not private.is_suspended(v_me) then
    return new;
  end if;

  if tg_op = 'UPDATE' then
    v_old := to_jsonb(old);
    v_new := to_jsonb(new);
    case tg_table_name
      when 'messages' then
        v_free := array['read', 'updated_at'];
        v_ok := true;
      when 'conversations' then
        -- No text of its own; its messages are guarded. Nothing else may
        -- change either (last_message_at would bring old chats to the top
        -- of other people's lists; the server sets it for a new message).
        v_free := array['updated_at'];
        v_ok := true;
      when 'applications' then
        v_free := array['status', 'updated_at'];
        v_ok := new.status is not distinct from old.status or new.status in ('withdrawn', 'rejected');
      when 'jobs' then
        v_free := array['status', 'updated_at'];
        v_ok := new.status is not distinct from old.status or new.status = 'closed';
      when 'posts', 'post_comments', 'reviews', 'post_likes' then
        v_free := array['deleted', 'updated_at'];
        v_ok := new.deleted or not old.deleted;
      when 'profiles' then
        -- An allowlist, as for the other tables: a column added later is
        -- refused until it is named here.
        v_free := array['private_profile', 'updated_at'];
        -- private_profile may change, but only towards private.
        v_ok := new.private_profile or not old.private_profile;
      when 'private_details' then
        v_free := array(select k from jsonb_object_keys(v_new) k where k <> 'full_name');
        v_ok := true;
      else
        v_free := '{}';
        v_ok := false;
    end case;
    if v_ok and v_new - v_free = v_old - v_free then
      return new;
    end if;
  end if;

  raise exception using errcode = '42501', hint = 'suspended',
    message = 'Your Gigvanta account is suspended, so you can''t post, message, apply or change your profile for now.';
end;
$$;

do $$
declare
  t text;
begin
  foreach t in array array['messages', 'conversations', 'applications', 'jobs', 'posts', 'post_comments', 'reviews',
                           'post_likes', 'profiles', 'private_details', 'employer_verifications'] loop
    execute format('drop trigger if exists a0_suspension_guard on public.%I', t);
    execute format('create trigger a0_suspension_guard before insert or update on public.%I '
                   'for each row execute function private.suspension_guard()', t);
  end loop;
end $$;

-- Nothing of a suspended account comes back into view until the suspension
-- ends: a moderator's "restore" of a report (moderation_resolve) or anything
-- else that would show a job, post or comment again leaves hidden = true
--   * while the item is recorded in an open suspension and not yet restored;
--   * while its owner is suspended now, also when the suspension didn't hide
--     it (reports or a moderator had hidden it before). The item is then
--     recorded in the open suspension, so lifting shows it, unless reports
--     hold it by then (private.suspension_item_held);
--   * and a job an admin reopens (status back to open) while its employer is
--     suspended is hidden and recorded the same way.
-- The reports are still resolved. private.suspension_restore runs after the
-- suspension is closed, so this lets it through then.
create or replace function private.suspension_keeps_hidden()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_kind  text := case tg_table_name when 'jobs' then 'job' when 'posts' then 'post' else 'comment' end;
  v_owner uuid := coalesce(to_jsonb(new) ->> 'employer_id', to_jsonb(new) ->> 'author_id')::uuid;
  v_open  bigint;
begin
  if not ((old.hidden and not new.hidden)
          or (tg_table_name = 'jobs' and not new.hidden and (to_jsonb(new) ->> 'status') = 'open'
              and (to_jsonb(old) ->> 'status') is distinct from 'open')) then
    return new;
  end if;
  -- Serialised with admin_suspend_account / admin_lift_suspension (they take
  -- this key exclusively): a restore or reopen still open when a suspension
  -- starts makes it wait, and private.suspension_hide then hides and records
  -- the item; one that arrives while a suspension is being saved waits for
  -- it and then sees it below. No self-wait: suspension_hide only hides
  -- (it returned above), and the lift's own restore already holds the key.
  -- No deadlock with suspension_hide either: it only touches jobs that are
  -- open and shown and posts and comments that are shown, and the rows that
  -- reach this point are hidden or not open as committed.
  perform pg_advisory_xact_lock_shared(hashtext('gigvanta.suspension'), hashtext(v_owner::text));
  if exists (select 1 from private.suspension_items i
               join private.suspensions s on s.id = i.suspension_id
              where i.kind = v_kind and i.item_id = new.id and i.restored_at is null and not i.kept_hidden
                and s.lifted_at is null) then
    new.hidden := true;
    return new;
  end if;
  select s.id into v_open from private.suspensions s
   where s.user_id = v_owner and s.lifted_at is null and (s.until is null or s.until > now());
  if v_open is not null then
    insert into private.suspension_items (suspension_id, kind, item_id)
    values (v_open, v_kind, new.id) on conflict do nothing;
    new.hidden := true;
  end if;
  return new;
end;
$$;

do $$
declare
  t text;
begin
  foreach t in array array['jobs', 'posts', 'post_comments'] loop
    execute format('drop trigger if exists a1_suspension_keeps_hidden on public.%I', t);
    execute format('create trigger a1_suspension_keeps_hidden before update of %s on public.%I '
                   'for each row execute function private.suspension_keeps_hidden()',
                   case t when 'jobs' then 'hidden, status' else 'hidden' end, t);
  end loop;
end $$;

-- As in 20261211001000_youth_safety_fixes.sql; "hidden after reports" isn't
-- told (private.tell_job_hidden isn't called) when a suspension hides the
-- job: while gigvanta.suspending is on (private.suspension_hide), or when the
-- job is recorded in an open suspension (a1_suspension_keeps_hidden hiding a
-- job an admin reopened). Nobody reported it, and the suspension tells the
-- applicants itself. private.tell_job_hidden itself is left as it is, so its
-- newest body (and whatever later migrations make of it) keeps applying to
-- jobs that reports hide.
create or replace function private.jobs_hidden_changed()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if new.hidden and (tg_op = 'INSERT' or not old.hidden) then
    insert into private.hidden_jobs as h (job_id, employer_id, title, description, title_key, description_key)
    values (new.id, new.employer_id, new.title, new.description,
            private.job_text_key(new.title), private.job_text_key(new.description))
    on conflict (job_id) do update
      set title = excluded.title, description = excluded.description, title_key = excluded.title_key,
          description_key = excluded.description_key, hidden_at = now(), restored_at = null;
    if tg_op = 'UPDATE'
       and coalesce(current_setting('gigvanta.suspending', true), '') <> 'on'
       and not exists (select 1 from private.suspension_items i
                         join private.suspensions s on s.id = i.suspension_id
                        where i.kind = 'job' and i.item_id = new.id and i.restored_at is null
                          and not i.kept_hidden and s.lifted_at is null) then
      perform private.tell_job_hidden(new.id);
    end if;
  elsif tg_op = 'UPDATE' and old.hidden and not new.hidden then
    update private.hidden_jobs set restored_at = now() where job_id = new.id and restored_at is null;
  end if;
  return null;
end;
$$;

-- A suspended employer reaches nobody, also through the notices its own
-- actions (or the server's, on its jobs) send to applicants: closing a job,
-- rejecting or cancelling an application, removing a job, shortlisting, or
-- the nightly close. Some applicants (under 18, or after reports) are people
-- the employer may not contact at all. So while the job's employer is
-- suspended, or the caller who caused the notice is, a notice to anyone else
-- of these kinds is written without the job's title, without the employer's
-- words (a cancel reason) and without a link to the job (which is also what
-- an email of it would name): the plain lines below. Nothing else changes.
-- A BEFORE INSERT trigger on notifications, so it applies whichever function
-- (and whichever later redefinition of it) sends the notice.
create or replace function private.suspension_plain_notice()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_employer uuid;
begin
  if new.kind not in ('application_status', 'job', 'job_closed', 'job_removed') then
    return new;
  end if;
  if new.link_id is not null then
    select j.employer_id into v_employer from public.jobs j where j.id = new.link_id;
  end if;
  if not ((v_employer is not null and v_employer <> new.user_id and private.is_suspended(v_employer))
          or (auth.uid() is not null and auth.uid() <> new.user_id and private.is_suspended(auth.uid()))) then
    return new;
  end if;
  new.body := case new.kind
    when 'job_closed' then 'A job you applied to is no longer taking applications. You can withdraw your application '
                           || 'from My applications.'
    when 'job' then 'The pay for a job you applied to has changed.'
    when 'job_removed' then 'A job you applied to was removed, so your application was closed.'
    else case new.title
      when 'Application accepted' then 'One of your applications was accepted.'
      when 'Application rejected' then 'One of your applications wasn''t accepted.'
      when 'Place cancelled' then 'One of your places was cancelled.'
      when 'Application closed' then 'One of your applications was closed.'
      when 'Shortlisted' then 'One of your applications was shortlisted.'
      else 'One of your applications was updated.' end
  end;
  new.link_id := null;
  return new;
end;
$$;

drop trigger if exists a0_suspension_plain_notice on public.notifications;
create trigger a0_suspension_plain_notice before insert on public.notifications
  for each row execute function private.suspension_plain_notice();

-- -----------------------------------------------------------------------------
-- 4. Hiding and restoring
-- -----------------------------------------------------------------------------

-- Hides what the account shows to others and records it. {jobs, posts, comments}.
create or replace function private.suspension_hide(p_suspension bigint, p_user uuid)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_jobs     int;
  v_posts    int;
  v_comments int;
  v_job      record;
  v_worker   uuid;
begin
  perform set_config('gigvanta.suspending', 'on', true);

  with h as (update public.jobs j set hidden = true
              where j.employer_id = p_user and j.status = 'open' and not j.hidden
             returning j.id)
  insert into private.suspension_items (suspension_id, kind, item_id)
  select p_suspension, 'job', h.id from h on conflict do nothing;
  get diagnostics v_jobs = row_count;

  with h as (update public.posts p set hidden = true
              where p.author_id = p_user and not p.hidden and not p.deleted
             returning p.id)
  insert into private.suspension_items (suspension_id, kind, item_id)
  select p_suspension, 'post', h.id from h on conflict do nothing;
  get diagnostics v_posts = row_count;

  with h as (update public.post_comments c set hidden = true
              where c.author_id = p_user and not c.hidden and not c.deleted
             returning c.id)
  insert into private.suspension_items (suspension_id, kind, item_id)
  select p_suspension, 'comment', h.id from h on conflict do nothing;
  get diagnostics v_comments = row_count;

  perform set_config('gigvanta.suspending', '', true);

  -- The applicants waiting on a hidden job: on hold, nothing about why, and
  -- never the employer's own words (its title): a suspended employer may
  -- reach nobody, and some applicants (under 18, or after reports) are
  -- people the employer may not contact at all. The link opens the job.
  for v_job in select j.id from public.jobs j
                 join private.suspension_items i on i.kind = 'job' and i.item_id = j.id
                where i.suspension_id = p_suspension loop
    for v_worker in select a.worker_id from public.applications a
                     where a.job_id = v_job.id and a.status in ('pending', 'accepted') loop
      perform private.notify(v_worker, 'job_hidden', 'Job on hold',
        'A job you applied to is on hold for now. Nobody new can be hired for it until it is back.',
        v_job.id);
    end loop;
  end loop;

  return jsonb_build_object('jobs', v_jobs, 'posts', v_posts, 'comments', v_comments);
end;
$$;

-- Shows again what a suspension hid, unless reports hid it meanwhile or it
-- is gone. {restored: {jobs, posts, comments}, kept_hidden: n}.
create or replace function private.suspension_restore(p_suspension bigint)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_item  record;
  v_shown boolean;
  v_jobs  int := 0;
  v_posts int := 0;
  v_comm  int := 0;
  v_kept  int := 0;
begin
  for v_item in select i.kind, i.item_id from private.suspension_items i
                 where i.suspension_id = p_suspension and i.restored_at is null and not i.kept_hidden
                 order by i.kind, i.item_id loop
    v_shown := false;
    if not private.suspension_item_held(v_item.kind, v_item.item_id) then
      if v_item.kind = 'job' then
        update public.jobs j set hidden = false where j.id = v_item.item_id and j.hidden;
      elsif v_item.kind = 'post' then
        update public.posts p set hidden = false where p.id = v_item.item_id and p.hidden and not p.deleted;
      else
        update public.post_comments c set hidden = false where c.id = v_item.item_id and c.hidden and not c.deleted;
      end if;
      v_shown := found;
    end if;
    if v_shown then
      update private.suspension_items i set restored_at = now()
       where i.suspension_id = p_suspension and i.kind = v_item.kind and i.item_id = v_item.item_id;
      if v_item.kind = 'job' then v_jobs := v_jobs + 1;
      elsif v_item.kind = 'post' then v_posts := v_posts + 1;
      else v_comm := v_comm + 1; end if;
    else
      update private.suspension_items i set kept_hidden = true
       where i.suspension_id = p_suspension and i.kind = v_item.kind and i.item_id = v_item.item_id;
      v_kept := v_kept + 1;
    end if;
  end loop;
  return jsonb_build_object('restored', jsonb_build_object('jobs', v_jobs, 'posts', v_posts, 'comments', v_comm),
                            'kept_hidden', v_kept);
end;
$$;

-- The ban at GoTrue: on (p_until, or 100 years as GoTrue's own "ban
-- forever"), signing the account out everywhere, or off. Whether the
-- platform allowed it; a refusal never stops the suspension.
create or replace function private.suspension_auth(p_user uuid, p_on boolean, p_until timestamptz)
returns boolean
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  if p_on then
    update auth.users u set banned_until = coalesce(p_until, now() + interval '100 years') where u.id = p_user;
    delete from auth.refresh_tokens t where t.user_id = p_user::text;
    delete from auth.sessions s where s.user_id = p_user;
  else
    update auth.users u set banned_until = null where u.id = p_user and u.banned_until is not null;
  end if;
  return true;
exception when insufficient_privilege or undefined_table or undefined_column then
  raise warning 'suspension: the auth write was refused (%); the database guard still holds', sqlerrm;
  return false;
end;
$$;

-- Ends one open suspension (lifted by an admin, or expired: p_by null) and
-- restores what it hid. The result of suspension_restore, plus signed_in
-- (whether the ban was cleared at GoTrue).
create or replace function private.suspension_end(p_suspension bigint, p_by uuid, p_reason text)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_s      private.suspensions;
  v_result jsonb;
  v_auth   boolean;
begin
  update private.suspensions s set lifted_at = now(), lifted_by = p_by,
                                   lift_reason = coalesce(p_reason, case when p_by is null then 'ended' end),
                                   email_sha256 = null
   where s.id = p_suspension and s.lifted_at is null
  returning * into v_s;
  if not found then
    return null;
  end if;
  v_auth := private.suspension_auth(v_s.user_id, false, null);
  v_result := private.suspension_restore(v_s.id);
  perform private.admin_log(coalesce(p_by, v_s.suspended_by), 'user', v_s.user_id,
                            case when p_by is null then 'suspension_ended' else 'lift_suspension' end,
                            p_reason, coalesce(private.admin_account(v_s.user_id), '{}'::jsonb) || v_result
                                        || jsonb_build_object('suspension', v_s.id));
  -- (Nobody to tell when the account was deleted meanwhile.)
  perform private.notify(v_s.user_id, 'account_suspended', 'Suspension lifted',
                         case when p_by is null then 'The suspension of your Gigvanta account has ended.'
                              else 'A Gigvanta admin lifted the suspension of your account.' end
                           || ' What it hid is visible again.',
                         null)
   where exists (select 1 from public.profiles pr where pr.id = v_s.user_id);
  return v_result || jsonb_build_object('signed_in', v_auth);
end;
$$;

-- The pg_cron job: lifts every suspension whose end date has passed. It
-- takes the account's advisory lock first and its row second, as the admin
-- functions do (so an admin re-suspending the account meanwhile and this job
-- never wait for each other); an account an admin is changing right now is
-- left to that admin (admin_suspend_account ends an expired one itself) or
-- to the next run.
create or replace function private.end_expired_suspensions()
returns int
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_id   bigint;
  v_user uuid;
  v_n    int := 0;
begin
  for v_id, v_user in select s.id, s.user_id from private.suspensions s
                       where s.lifted_at is null and s.until is not null and s.until <= now()
                       order by s.until loop
    if not pg_try_advisory_xact_lock(hashtext('gigvanta.suspension'), hashtext(v_user::text)) then
      continue;
    end if;
    perform 1 from private.suspensions s where s.id = v_id and s.lifted_at is null for update;
    if found then
      perform private.suspension_end(v_id, null, null);
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. What admins call
-- -----------------------------------------------------------------------------

-- {user_id, suspended: true, reason, until, created_at, signed_out,
--  hidden: {jobs, posts, comments}}. See the top for the refusals.
create or replace function public.admin_suspend_account(p_user uuid, p_reason text, p_until timestamptz default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.suspension_caller();
  v_reason text := private.admin_reason(p_reason);
  v_old    bigint;
  v_s      private.suspensions;
  v_hidden jsonb;
  v_auth   boolean;
begin
  if p_user = v_me then
    raise exception 'you can''t suspend your own account' using errcode = '42501', hint = 'own_case';
  end if;
  if not exists (select 1 from public.profiles pr where pr.id = p_user) then
    raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
  end if;
  if private.is_admin(p_user) then
    raise exception 'an admin can''t be suspended' using errcode = '42501', hint = 'is_admin';
  end if;
  if not private.is_admin(v_me) and private.is_moderator(p_user) then
    raise exception 'only an admin can suspend a moderator' using errcode = '42501', hint = 'is_moderator';
  end if;
  if v_reason is null then
    raise exception 'say why the account is suspended' using errcode = '22023', hint = 'reason_required';
  end if;
  -- A finite end, in the future and at most 10 years away: GoTrue answers
  -- 500 for an account banned until 'infinity' (sign-in included) and for
  -- every admin user lookup and list once a ban runs past the year 9999.
  if p_until is not null and (not isfinite(p_until) or p_until <= now() or p_until > now() + interval '10 years') then
    raise exception 'the end of a suspension must be in the future, at most 10 years away'
      using errcode = '22023', hint = 'bad_until';
  end if;

  -- One change at a time per account.
  perform pg_advisory_xact_lock(hashtext('gigvanta.suspension'), hashtext(p_user::text));
  -- A suspension whose end has passed but that the job hasn't lifted yet ends now.
  select s.id into v_old from private.suspensions s
   where s.user_id = p_user and s.lifted_at is null and s.until is not null and s.until <= now();
  if found then
    perform private.suspension_end(v_old, null, null);
  end if;
  if private.is_suspended(p_user) then
    raise exception 'this account is suspended already' using errcode = '23505', hint = 'already_suspended';
  end if;

  insert into private.suspensions (user_id, reason, until, suspended_by)
  values (p_user, v_reason, p_until, v_me)
  returning * into v_s;
  v_auth := private.suspension_auth(p_user, true, p_until);
  update private.suspensions s set signed_out = v_auth where s.id = v_s.id;
  v_hidden := private.suspension_hide(v_s.id, p_user);

  perform private.admin_log(v_me, 'user', p_user, 'suspend', v_reason,
                            coalesce(private.admin_account(p_user), '{}'::jsonb)
                              || jsonb_build_object('suspension', v_s.id, 'until', p_until, 'hidden', v_hidden,
                                                    'signed_out', v_auth));
  perform private.notify(p_user, 'account_suspended', 'Account suspended',
                         'A Gigvanta admin suspended your account ' || private.suspension_until_text(p_until)
                           || '. You can''t post, message, apply or change your profile, and what you posted is '
                           || 'hidden. You''re signed out until then. To get your data or delete your account, use the contact below.'
                           || private.suspension_contact_text() || private.admin_reason_text(v_reason),
                         null);
  return jsonb_build_object('user_id', p_user, 'suspended', true, 'reason', v_reason, 'until', p_until,
                            'created_at', v_s.created_at, 'signed_out', v_auth, 'hidden', v_hidden);
end;
$$;

-- {user_id, lifted, restored: {jobs, posts, comments}, kept_hidden,
--  signed_in}; lifted false (and nothing else) when the account wasn't
-- suspended. 404 not_found for an unknown account.
create or replace function public.admin_lift_suspension(p_user uuid, p_reason text default null)
returns jsonb
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.suspension_caller();
  v_reason text := private.admin_reason(p_reason);
  v_id     bigint;
  v_result jsonb;
begin
  if p_user = v_me then
    raise exception 'you can''t lift your own suspension' using errcode = '42501', hint = 'own_case';
  end if;
  perform pg_advisory_xact_lock(hashtext('gigvanta.suspension'), hashtext(p_user::text));
  -- A moderator (once moderators may suspend) lifts only what a moderator
  -- may impose: never a moderator's suspension, never an admin's.
  if not private.is_admin(v_me) then
    if exists (select 1 from public.moderators m where m.user_id = p_user) then
      raise exception 'only an admin can lift a moderator''s suspension' using errcode = '42501', hint = 'is_moderator';
    end if;
    if exists (select 1 from private.suspensions s
                where s.user_id = p_user and s.lifted_at is null and private.is_admin(s.suspended_by)) then
      raise exception 'only an admin can lift a suspension an admin imposed' using errcode = '42501',
        hint = 'admin_suspension';
    end if;
  end if;
  select s.id into v_id from private.suspensions s where s.user_id = p_user and s.lifted_at is null;
  if not found then
    if not exists (select 1 from public.profiles pr where pr.id = p_user)
       and not exists (select 1 from private.suspensions s where s.user_id = p_user) then
      raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
    end if;
    return jsonb_build_object('user_id', p_user, 'lifted', false);
  end if;
  v_result := private.suspension_end(v_id, v_me, v_reason);
  return jsonb_build_object('user_id', p_user, 'lifted', true) || v_result;
end;
$$;

-- An account's standing for the Users tab: {user_id, display_name, role,
-- is_admin, is_moderator, suspended, current: {id, reason, until,
-- created_at, suspended_by, suspended_by_name, signed_out, hidden: {jobs,
-- posts, comments}} or null, history: [{id, reason, until, created_at,
-- lifted_at, lift_reason, ended: lifted | ended | open}] newest first}.
-- 404 not_found when there is neither an account nor a record.
create or replace function public.admin_suspension(p_user uuid)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_profile public.profiles;
  v_current jsonb;
begin
  perform private.suspension_caller();
  select * into v_profile from public.profiles pr where pr.id = p_user;
  if not found and not exists (select 1 from private.suspensions s where s.user_id = p_user) then
    raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
  end if;
  select jsonb_build_object(
           'id', s.id, 'reason', s.reason, 'until', s.until, 'created_at', s.created_at,
           'suspended_by', s.suspended_by,
           'suspended_by_name', (select pr.display_name from public.profiles pr where pr.id = s.suspended_by),
           'signed_out', s.signed_out,
           'hidden', jsonb_build_object(
             'jobs', (select count(*) from private.suspension_items i where i.suspension_id = s.id and i.kind = 'job'),
             'posts', (select count(*) from private.suspension_items i where i.suspension_id = s.id and i.kind = 'post'),
             'comments', (select count(*) from private.suspension_items i
                           where i.suspension_id = s.id and i.kind = 'comment')))
    into v_current
    from private.suspensions s
   where s.user_id = p_user and s.lifted_at is null and (s.until is null or s.until > now());
  return jsonb_build_object(
    'user_id', p_user,
    'display_name', v_profile.display_name,
    'role', v_profile.role,
    'is_admin', private.is_admin(p_user),
    'is_moderator', exists (select 1 from public.moderators m where m.user_id = p_user),
    'suspended', v_current is not null,
    'current', v_current,
    'history', coalesce((
      select jsonb_agg(jsonb_build_object('id', s.id, 'reason', s.reason, 'until', s.until,
                                          'created_at', s.created_at, 'lifted_at', s.lifted_at,
                                          'lift_reason', s.lift_reason,
                                          -- An end date passed before the job swept it: ended.
                                          'ended', case when s.lifted_at is null and s.until <= now() then 'ended'
                                                        when s.lifted_at is null then 'open'
                                                        when s.lifted_by is null then 'ended'
                                                        else 'lifted' end)
                       order by s.created_at desc, s.id desc)
        from private.suspensions s where s.user_id = p_user), '[]'::jsonb));
end;
$$;

-- The accounts suspended now, newest first: [{user_id, display_name, role,
-- reason, until, created_at}].
create or replace function public.admin_list_suspensions()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
begin
  perform private.suspension_caller();
  return coalesce((
    select jsonb_agg(jsonb_build_object('user_id', s.user_id, 'display_name', pr.display_name, 'role', pr.role,
                                        'reason', s.reason, 'until', s.until, 'created_at', s.created_at)
                     order by s.created_at desc, s.id desc)
      from private.suspensions s
      left join public.profiles pr on pr.id = s.user_id
     where s.lifted_at is null and (s.until is null or s.until > now())), '[]'::jsonb);
end;
$$;

-- As in 20261222000000_admins.sql, with each account's suspension:
-- suspended (now) and suspended_until (null: until lifted, or not suspended).
create or replace function public.admin_find_users(p_query text)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_q    text := btrim(coalesce(p_query, ''));
  v_id   uuid;
  v_fold text;
  v_like text;
begin
  perform private.admin_caller();
  if v_q ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_id := v_q::uuid;
  elsif char_length(v_q) < 2 then
    raise exception 'type at least 2 characters' using errcode = '22023', hint = 'query_short';
  end if;
  v_fold := private.fold(v_q);
  v_like := replace(replace(replace(v_fold, '\', '\\'), '%', '\%'), '_', '\_');
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'id', s.id, 'display_name', s.display_name, 'role', s.role, 'created_at', s.created_at,
             'is_moderator', exists (select 1 from public.moderators m where m.user_id = s.id),
             'is_admin', exists (select 1 from public.admins a where a.user_id = s.id),
             'restricted', private.is_restricted(s.id),
             'suspended', private.is_suspended(s.id),
             'suspended_until', (select su.until from private.suspensions su
                                  where su.user_id = s.id and su.lifted_at is null
                                    and (su.until is null or su.until > now())))
           order by s.rank, s.name, s.id)
      from (select pr.id, pr.display_name, pr.role, pr.created_at, private.fold(pr.display_name) as name,
                   case when v_id is not null or private.fold(pr.display_name) = v_fold then 0
                        when private.fold(pr.display_name) like v_like || '%' escape '\' then 1
                        else 2 end as rank
              from public.profiles pr
             where case when v_id is not null then pr.id = v_id
                        else private.fold(pr.display_name) like '%' || v_like || '%' escape '\' end
             order by rank, name, pr.id
             limit 20) s), '[]'::jsonb);
end;
$$;

-- -----------------------------------------------------------------------------
-- 6. A suspended account deleted and signed up again
-- -----------------------------------------------------------------------------

-- Deleting the account is allowed while suspended, and private.deleted_accounts
-- keeps the hash of its email (account_self_service) for a year; the open
-- suspension keeps a copy for as long as it runs (suspension_remember_email,
-- section 9). A new account whose email hashes the same while that account's
-- suspension is open (and its end hasn't passed) is suspended too, from the
-- start: the same reason and end,
-- in the name of the admin who suspended the first one, signed out at
-- GoTrue, logged (details.carried_over_from: the first suspension's id) and
-- told. Lifting one doesn't lift the other. Runs after a profile is created
-- (private.handle_new_user, in the sign-up's own transaction).
create or replace function private.suspension_carry_over()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_email text;
  v_old   private.suspensions;
  v_s     private.suspensions;
  v_auth  boolean;
begin
  select lower(btrim(u.email)) into v_email from auth.users u where u.id = new.id;
  if coalesce(v_email, '') = '' or private.is_suspended(new.id) then
    return null;
  end if;
  select s.* into v_old
    from private.suspensions s
   where (s.email_sha256 = encode(extensions.digest(v_email, 'sha256'), 'hex')
          or exists (select 1 from private.deleted_accounts d
                      where d.account_id = s.user_id
                        and d.email_sha256 = encode(extensions.digest(v_email, 'sha256'), 'hex')))
     and s.user_id <> new.id and s.lifted_at is null and (s.until is null or s.until > now())
   order by s.created_at desc, s.id desc
   limit 1;
  if v_old.id is null then
    return null;
  end if;
  insert into private.suspensions (user_id, reason, until, suspended_by)
  values (new.id, v_old.reason, v_old.until, v_old.suspended_by)
  returning * into v_s;
  v_auth := private.suspension_auth(new.id, true, v_old.until);
  update private.suspensions s set signed_out = v_auth where s.id = v_s.id;
  perform private.admin_log(v_old.suspended_by, 'user', new.id, 'suspend', v_old.reason,
                            coalesce(private.admin_account(new.id), '{}'::jsonb)
                              || jsonb_build_object('suspension', v_s.id, 'until', v_old.until,
                                                    'hidden', jsonb_build_object('jobs', 0, 'posts', 0, 'comments', 0),
                                                    'signed_out', v_auth, 'carried_over_from', v_old.id));
  perform private.notify(new.id, 'account_suspended', 'Account suspended',
                         'A Gigvanta admin suspended your account ' || private.suspension_until_text(v_old.until)
                           || '. You can''t post, message, apply or change your profile, and what you posted is '
                           || 'hidden. You''re signed out until then. To get your data or delete your account, use the contact below.'
                           || private.suspension_contact_text() || private.admin_reason_text(v_old.reason),
                         null);
  return null;
end;
$$;

drop trigger if exists suspension_carry_over on public.profiles;
create trigger suspension_carry_over after insert on public.profiles
  for each row execute function private.suspension_carry_over();

-- -----------------------------------------------------------------------------
-- 7. What the account and the sign-in screen read
-- -----------------------------------------------------------------------------

-- The caller's own suspension: {until, reason, contact} or null.
create or replace function public.my_suspension()
returns jsonb
language sql stable security definer
set search_path = ''
as $$
  select jsonb_build_object('until', s.until, 'reason', s.reason,
                            'contact', (select nullif(btrim(c.contact), '') from private.suspension_settings c where c.id))
    from private.suspensions s
   where s.user_id = auth.uid() and s.lifted_at is null and (s.until is null or s.until > now());
$$;

-- The address a suspended person writes to (null until the owner sets it).
-- Also signed out: the sign-in screen shows it after user_banned.
create or replace function public.suspension_contact()
returns text
language sql stable security definer
set search_path = ''
as $$
  select nullif(btrim(s.contact), '') from private.suspension_settings s where s.id;
$$;

-- -----------------------------------------------------------------------------
-- 8. The job that ends suspensions on their date
-- -----------------------------------------------------------------------------
--
-- cron.schedule replaces a job of the same name, so this runs twice safely;
-- where pg_cron can't be used, the owner schedules it by hand. Neither may
-- stop this migration.

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron with schema pg_catalog;
    perform cron.schedule('gigvanta-suspensions', '*/10 * * * *', 'select private.end_expired_suspensions();');
  else
    raise notice 'pg_cron is not available; schedule gigvanta-suspensions by hand (supabase/README.md)';
  end if;
exception when others then
  raise notice 'pg_cron job not scheduled: %', sqlerrm;
end $$;

-- -----------------------------------------------------------------------------
-- 9. Where a suspension meets older rules
-- -----------------------------------------------------------------------------

-- ID files. Moderators open what an employer uploads, so a suspended account
-- uploads none: private.id_upload_refusal (the upload policy, through
-- private.can_upload_id) and the upload trigger say `suspended`, also for an
-- upload link made before the suspension (Storage checks the policy only
-- when the link is made; the trigger runs on every upload). As in
-- 20261224100000_minor_privacy.sql otherwise.

create or replace function private.id_upload_refusal(p uuid, p_name text)
returns text
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_new boolean;
  v_lim record;
begin
  if p is null then return 'not_owner'; end if;
  if p_name is not null
     and (split_part(p_name, '/', 1) <> p::text or private.id_document_slot(p_name) is null) then
    return 'bad_name';
  end if;
  if not exists (select 1 from public.profiles pr where pr.id = p and pr.role = 'employer') then
    return 'not_employer';
  end if;
  if not private.verification_open() then return 'uploads_closed'; end if;
  -- A suspended account puts nothing new in front of moderators either.
  if private.is_suspended(p) then return 'suspended'; end if;
  if not private.id_folder_open(p) then return 'folder_closed'; end if;
  -- A moderator who just looked at, or decided on, a private person's request
  -- may reach those files for a while; their own folder stays shut meanwhile,
  -- so a Storage copy can't move a file there.
  if exists (select 1 from public.moderation_log ml
              where ml.moderator_id = p and ml.target_kind = 'verification'
                and ml.created_at > now() - interval '15 minutes'
                and (ml.action = 'view'
                     or (ml.action = 'verification'
                         and exists (select 1 from public.employer_verifications v
                                      where v.user_id = ml.target_id and v.kind = 'person')))) then
    return 'moderator_block';
  end if;
  if p_name is not null
     and exists (select 1 from private.current_id_documents(p) d where d.slot = private.id_document_slot(p_name)) then
    return 'slot_taken';
  end if;
  if (select count(*) from private.current_id_documents(p)) >= 3 then return 'too_many_files'; end if;
  -- The id_upload limit, as private.rate_limit_reached counts it, for p.
  select coalesce(pr.created_at > now() - interval '1 day', true) into v_new from public.profiles pr where pr.id = p;
  for v_lim in select * from private.rate_limits l where l.kind = 'id_upload' loop
    if (select count(*) from private.rate_events e
         where e.user_id = p and e.kind = 'id_upload' and e.at > clock_timestamp() - v_lim.per)
       >= (case when coalesce(v_new, true) then v_lim.new_account else v_lim.established end) then
      return 'rate_limit';
    end if;
  end loop;
  return null;
end;
$$;

create or replace function private.id_documents_check_upload()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_row    jsonb := to_jsonb(new);
  v_owner  text := coalesce(v_row ->> 'owner_id', v_row ->> 'owner');
  v_folder text := split_part(new.name, '/', 1);
  v_why    text;
begin
  -- Delete markers (buckets with versioning only) are not uploads.
  if coalesce((v_row ->> 'is_delete_marker')::boolean, false) then
    return new;
  end if;
  if v_owner is null or v_owner <> v_folder
     or v_folder !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_why := 'not_owner';
  else
    -- One upload at a time per folder, so two can't both take the last place.
    perform pg_advisory_xact_lock(hashtextextended(v_folder || ':id-upload', 0));
    v_why := private.id_upload_refusal(v_folder::uuid, new.name);
  end if;
  if v_why is not null then
    raise exception '%', v_why || ': ' || case v_why
        when 'not_owner' then 'ID files go into their uploader''s own folder only'
        when 'bad_name' then 'name the file <user id>/<document|document-back|selfie>-<32 hex digits>.<jpg|png|pdf>'
        when 'not_employer' then 'only employers upload ID files'
        when 'uploads_closed' then 'employer verification isn''t open yet, so ID files can''t be uploaded'
        when 'suspended' then 'this account is suspended, so it can''t upload ID files for now'
        when 'folder_closed' then 'the files are waiting for a moderator and can''t change now'
        when 'moderator_block' then 'moderators can''t upload their own ID files for 15 minutes after opening '
                                    'or deciding on a private person''s request'
        when 'slot_taken' then 'that slot already holds a file; remove it first'
        when 'too_many_files' then 'there are 3 files already'
        else 'that''s 10 uploads today; try again tomorrow' end
      using errcode = '42501';
  end if;
  return new;
end;
$$;

-- No badge while suspended: a verification can't be approved (a moderator's
-- mod_decide_verification, or anything else that sets the state) until the
-- suspension ends. The badge would go up on the account's public profile.
-- 403 hint `account_suspended`. Rejecting stays possible.
create or replace function private.suspension_no_badge()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.state = 'verified' and old.state is distinct from 'verified' and private.is_suspended(new.user_id) then
    raise exception using errcode = '42501', hint = 'account_suspended',
      message = 'This account is suspended, so its verification can''t be approved until the suspension ends.';
  end if;
  return new;
end;
$$;

drop trigger if exists a2_suspension_no_badge on public.employer_verifications;
create trigger a2_suspension_no_badge before update of state on public.employer_verifications
  for each row execute function private.suspension_no_badge();

-- As in 20261211001000_youth_safety_fixes.sql, and an admin or moderator
-- (not the job's own employer) may edit or delete a job that only an open
-- suspension hides: it is recorded in the open suspension, not restored or
-- kept, and reports don't hold it (private.suspension_item_held). Nobody's
-- reports wait for review then, and this is how its text stops reaching the
-- applicants who still read it (minors among them) without lifting the
-- suspension. The employer itself is still refused, and so is everyone for
-- a job that reports hid.
create or replace function private.jobs_hidden_lock()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if not private.from_client() or not old.hidden then
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if tg_op = 'DELETE'
     or new.title is distinct from old.title or new.description is distinct from old.description then
    if auth.uid() is distinct from old.employer_id and private.is_moderator(auth.uid())
       and exists (select 1 from private.suspension_items i
                     join private.suspensions s on s.id = i.suspension_id
                    where i.kind = 'job' and i.item_id = old.id and i.restored_at is null and not i.kept_hidden
                      and s.lifted_at is null)
       and not private.suspension_item_held('job', old.id) then
      return case when tg_op = 'DELETE' then old else new end;
    end if;
    raise exception using errcode = '42501', hint = 'job_hidden_locked',
      message = 'This job was hidden after reports. It can''t be edited or deleted until a moderator has reviewed it; '
                'you can close it.';
  end if;
  return new;
end;
$$;

-- As in 20261227000000_safety_highs.sql, and while the employer is suspended
-- (toward anyone but the employer) the title-less p_plain is used and the
-- notice is always a new one: a moderator removing its job or reports hiding
-- its closed job name nothing (a0_suspension_plain_notice finds the employer
-- only through the link or a suspended caller), and an unread titled notice
-- from before the suspension is never rewritten in place with the job's
-- current title (that trigger sees only new notices; a new one gets its
-- plain line and loses its link there).
create or replace function private.job_notice(p_worker uuid, p_employer uuid, p_link uuid, p_kind text,
                                              p_title text, p_body text, p_plain text, p_daily boolean,
                                              p_cut boolean default false)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_held  boolean := p_worker is distinct from p_employer and private.is_suspended(p_employer);
  v_body  text := case when v_held or private.contact_refusal(p_employer, p_worker, false) = 'restricted'
                       then p_plain else p_body end;
  v_daily boolean := p_daily and not v_held;
  v_id    uuid;
begin
  if current_setting('gigvanta.closing_for_block', true) = 'on' then return; end if;
  if v_daily and p_cut
     and (select count(*) from public.notifications n
           where n.user_id = p_worker and n.kind = p_kind and n.title = p_title
             and n.link_id is not distinct from p_link
             and n.created_at > now() - interval '1 day') < 3 then
    perform private.notify(p_worker, p_kind, p_title, v_body, p_link);
    return;
  end if;
  if v_daily then
    select n.id into v_id
      from public.notifications n
     where n.user_id = p_worker and n.kind = p_kind and n.title = p_title
       and n.link_id is not distinct from p_link
       and not n.read
       and n.created_at > now() - interval '1 day'
     order by n.created_at desc
     limit 1;
    if v_id is not null then
      update public.notifications n set body = left(coalesce(v_body, ''), 500)
       where n.id = v_id and n.body is distinct from left(coalesce(v_body, ''), 500);
      return;
    end if;
  end if;
  perform private.notify(p_worker, p_kind, p_title, v_body, p_link);
end;
$$;

-- As in 20261227000000_safety_highs.sql; the job's title (read when the email
-- is sent) is also left out while the job's employer is suspended, so a
-- notice made shortly before the suspension and emailed after it (quiet
-- hours, spacing) uses its .nojob line too.
create or replace function private.email_items_for(p_user uuid, p_ids uuid[])
returns jsonb
language sql stable
set search_path = ''
as $$
  with n as (
    select n.id, n.kind, n.title, n.link_id, n.actor_id, n.created_at,
           row_number() over (partition by n.kind = 'message' and n.link_id is not null,
                                           case when n.kind = 'message' then coalesce(n.link_id, n.id) else n.id end
                              order by n.created_at, n.id) as rn
      from public.notifications n
     where n.user_id = p_user
       and n.id = any (p_ids)
  ), adult as (
    select private.email_adult(p_user) as yes
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', n.kind,
           'title', case when n.kind <> 'message' then n.title end,
           'link_id', case when n.kind = 'moderation' and n.title = 'Comment removed by a moderator'
                            and not exists (select 1 from public.posts po
                                             where po.id = n.link_id and not po.deleted
                                               and (po.author_id = p_user
                                                    or (not po.hidden and not public.is_blocked(p_user, po.author_id))))
                           then null else n.link_id end,
           'job', case when (n.kind in ('application', 'application_status', 'job_hidden')
                             or (n.kind = 'moderation' and n.title = 'Job edited by a moderator'))
                        and not exists (select 1 from public.jobs j
                                         where j.id = n.link_id and j.employer_id <> p_user
                                           and (private.contact_refusal(j.employer_id, p_user, false) = 'restricted'
                                                or private.is_suspended(j.employer_id)))
                       then private.email_clean((select j.title from public.jobs j where j.id = n.link_id), 80) end,
           'name', case when a.yes and n.kind in ('application', 'message')
                        then private.email_clean((select p.display_name from public.profiles p
                                                   where p.id = private.email_sender(n.kind, n.actor_id, n.link_id,
                                                                                     p_user)), 60) end)
         order by n.created_at, n.id), '[]'::jsonb)
    from n cross join adult a
   where n.rn = 1;
$$;

-- As in 20261224200000_review_safety.sql, and the owner's suspension key is
-- taken (shared) before the item's row: a lift (or the expiry job) holds the
-- key exclusively while it restores the account's items, and a restore that
-- locked the row first and then waited for the key in
-- a1_suspension_keeps_hidden deadlocked with it.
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
  if p_target_kind not in ('job', 'post', 'comment', 'user', 'message', 'review') then
    raise exception 'unknown target kind %', p_target_kind using errcode = '22023';
  end if;
  v_account := private.reported_account(p_target_kind, p_target_id);
  -- Before any row lock: the owner's suspension key, shared (see above).
  -- a1_suspension_keeps_hidden takes it too, but only once this UPDATE holds
  -- the item's row, and a lift holds the key while it restores that row.
  if p_target_kind in ('job', 'post', 'comment') then
    perform pg_advisory_xact_lock_shared(hashtext('gigvanta.suspension'), hashtext(o.owner::text))
       from (select case p_target_kind
                      when 'job' then (select j.employer_id from public.jobs j where j.id = p_target_id)
                      when 'post' then (select p.author_id from public.posts p where p.id = p_target_id)
                      else (select c.author_id from public.post_comments c where c.id = p_target_id)
                    end as owner) o
      where o.owner is not null;
  end if;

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
  elsif p_target_kind = 'review' then
    update public.reviews set hidden = (p_decision = 'uphold')
     where id = p_target_id and hidden is distinct from (p_decision = 'uphold');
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

-- A suspension outlives the deleted account's record: when an account with
-- an open suspension is deleted, the hash of its email (as
-- private.deleted_accounts keeps it) is copied onto the suspension, and
-- suspension_carry_over matches it there too. The record in
-- private.deleted_accounts goes after a year; the suspension may run for
-- ten, or until lifted. The hash is cleared when the suspension ends
-- (private.suspension_end).
create or replace function private.suspension_remember_email()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  update private.suspensions s set email_sha256 = new.email_sha256
   where s.user_id = new.account_id and s.lifted_at is null;
  return null;
end;
$$;

drop trigger if exists suspension_remember_email on private.deleted_accounts;
create trigger suspension_remember_email after insert or update of email_sha256 on private.deleted_accounts
  for each row execute function private.suspension_remember_email();

-- Accounts deleted while suspended before this ran.
update private.suspensions s set email_sha256 = d.email_sha256
  from private.deleted_accounts d
 where d.account_id = s.user_id and s.lifted_at is null and s.email_sha256 is null;

-- -----------------------------------------------------------------------------
-- 10. Grants, written out
-- -----------------------------------------------------------------------------

revoke all on function private.is_suspended(uuid), private.suspension_caller(), private.suspension_contact_text(),
  private.suspension_keeps_hidden(),
  private.suspension_until_text(timestamptz), private.suspension_item_held(text, uuid), private.suspension_guard(),
  private.suspension_hide(bigint, uuid), private.suspension_restore(bigint),
  private.suspension_auth(uuid, boolean, timestamptz), private.suspension_end(bigint, uuid, text),
  private.end_expired_suspensions(), private.jobs_hidden_changed(), private.suspension_carry_over(),
  private.suspension_plain_notice(), private.id_upload_refusal(uuid, text), private.id_documents_check_upload(),
  private.suspension_no_badge(), private.jobs_hidden_lock(),
  private.job_notice(uuid, uuid, uuid, text, text, text, text, boolean, boolean),
  private.email_items_for(uuid, uuid[]), private.suspension_remember_email()
  from public, anon, authenticated;
revoke all on function public.moderation_resolve(text, uuid, text, text) from public, anon, authenticated;
grant execute on function public.moderation_resolve(text, uuid, text, text) to service_role;

revoke all on function public.admin_suspend_account(uuid, text, timestamptz), public.admin_lift_suspension(uuid, text),
  public.admin_suspension(uuid), public.admin_list_suspensions(), public.admin_find_users(text),
  public.my_suspension(), public.suspension_contact()
  from public, anon, authenticated;
grant execute on function public.admin_suspend_account(uuid, text, timestamptz), public.admin_lift_suspension(uuid, text),
  public.admin_suspension(uuid), public.admin_list_suspensions(), public.admin_find_users(text),
  public.my_suspension()
  to authenticated;
grant execute on function public.suspension_contact() to anon, authenticated;

notify pgrst, 'reload schema';
