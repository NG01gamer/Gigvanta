-- Parallel messages to a young person, profile text held only by a
-- moderator's or admin's decision, a moderator's log without what is about
-- them, employer ratings from every shown review, a post's author under their
-- own hidden post, and held job notices capped per job.
--
--   1. Messages to someone who may be under 18 are checked one at a time per
--      pair (an advisory lock on the two ids before private.contact_refusal):
--      a second message sent at the same moment waits for the first to
--      commit and then sees it, so "one message, then wait for a reply"
--      (teen_reply_needed) and minor_reply_needed hold for parallel sends
--      too.
--   2. A restriction by reports alone (reason 'reports': three reporters of
--      any age, or the young reporters' limit) still stops messages to
--      anyone under 18, but no longer hides and locks the profile text: any
--      three new accounts could do that to anyone. The text is held once a
--      moderator or admin limits the account (a moderator's uphold or an
--      admin's limit turns a 'reports' restriction into 'moderator'), and
--      the account is told ('Profile text hidden'). Accounts restricted by
--      reports alone get their text back when this runs.
--   3. rpc/mod_log leaves out, for a moderator, rows about the moderator
--      (their post, job, comment, message, review, account, a review about
--      them, their verification); an admin still sees every row.
--   4. public_jobs counts an employer's rating over every shown review
--      (private.review_stats), whoever wrote it; the reviews themselves stay
--      as the reviews policies show them.
--   5. A post's author reads the comments and likes under their own hidden
--      post (private.own_post); blocks and hidden comments as before.
--   6. While an employer is suspended, a job's held daily notices are
--      capped at three a day per worker, kind, title and job
--      (private.held_job_notices), not across all jobs.
--   7. Names where the profile itself may be hidden: rpc/comment_authors
--      (the authors of the comments the caller reads under a post),
--      rpc/notification_actors (the people named in the caller's own
--      notifications) and rpc/my_blocked_people (the people the caller
--      blocked) give only the display name (already "First L." for a private
--      profile) and colour, through private.feed_author, as public_feed does
--      for a post's author.
--
-- Redefined from their newest bodies: private.messages_safety
-- (20261211000000_youth_safety.sql), private.restrict_account
-- (20261211000000_youth_safety.sql), public.admin_set_restricted
-- (20261223000000_admin_followups.sql), private.hold_profile_text,
-- private.account_restrictions_profile_text and
-- private.profiles_restricted_text_lock
-- (20261228000100_profile_visibility.sql), public.mod_log
-- (20261214000000_moderators.sql), public.public_jobs
-- (20261224200000_review_safety.sql), the policies post_comments_select_auth
-- and post_likes_select_auth (20261228000300_integrity.sql), and
-- private.job_notice (20261228000400_suspension_followups.sql). Safe to run
-- again.

-- -----------------------------------------------------------------------------
-- 1. One message at a time per pair, toward someone who may be under 18
-- -----------------------------------------------------------------------------

-- As in 20261211000000_youth_safety.sql; with someone who may be under 18 on
-- the other side, the pair's lock is taken first, so private.contact_refusal
-- (a statement after the lock, with a fresh snapshot) sees a message another
-- transaction has just committed.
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
  if private.is_minor(v_other) then
    perform pg_advisory_xact_lock(hashtextextended(least(v_me, v_other)::text || ':'
                                                   || greatest(v_me, v_other)::text || ':reply', 0));
  end if;
  v_why := private.contact_refusal(v_me, v_other, false);
  if v_why is not null then perform private.refuse_contact(v_why); end if;
  perform private.rate_limit('message');
  return new;
end;
$$;

revoke all on function private.messages_safety() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. Profile text held only by a moderator's or admin's decision
-- -----------------------------------------------------------------------------

-- As in 20261211000000_youth_safety.sql; a moderator's decision on an
-- account restricted by reports makes the restriction theirs (reason
-- 'moderator'), which holds its profile text.
create or replace function private.restrict_account(p_user uuid, p_reason text)
returns void
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
begin
  if private.is_restricted(p_user) then
    if p_reason <> 'reports' then
      update private.account_restrictions r set reason = p_reason
       where r.user_id = p_user and r.lifted_at is null and r.reason = 'reports';
    end if;
    return;
  end if;
  insert into private.account_restrictions (user_id, reason) values (p_user, p_reason)
  on conflict (user_id) do update set reason = excluded.reason, created_at = now(), lifted_at = null, note = null;
  perform private.notify(p_user, 'account_restricted', 'Messaging limited',
    'Several people reported your account, so you can''t message anyone under 18 for now. '
    || 'A Gigvanta moderator will review the reports.', null);
end;
$$;

revoke all on function private.restrict_account(uuid, text) from public, anon, authenticated;

-- As in 20261223000000_admin_followups.sql; limiting an account that reports
-- already limited makes the limit the admin's (reason 'moderator', which
-- holds the profile text), logged as the admin's 'restrict'.
create or replace function public.admin_set_restricted(p_user uuid, p_on boolean, p_reason text default null)
returns boolean
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := private.admin_caller();
  v_reason text := private.admin_reason(p_reason);
  v_counted boolean;
begin
  if p_on is null then
    raise exception 'p_on must be true (limit) or false (lift the limit)' using errcode = '22023';
  end if;
  if p_user = v_me then
    raise exception 'admins can''t limit or lift their own account' using errcode = '42501', hint = 'own_case';
  end if;
  if not exists (select 1 from public.profiles pr where pr.id = p_user) then
    raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
  end if;
  -- One change at a time per account, so nobody is told twice.
  perform pg_advisory_xact_lock(hashtext('gigvanta.restriction'), hashtext(p_user::text));

  if p_on then
    if private.is_restricted(p_user) then
      update private.account_restrictions r set reason = 'moderator'
       where r.user_id = p_user and r.lifted_at is null and r.reason = 'reports';
      if found then
        perform private.admin_log(v_me, 'user', p_user, 'restrict', v_reason, private.admin_account(p_user));
      end if;
      return true;
    end if;
    insert into private.account_restrictions (user_id, reason) values (p_user, 'moderator')
    on conflict (user_id) do update set reason = excluded.reason, created_at = now(), lifted_at = null, note = null;
    perform private.notify(p_user, 'account_restricted', 'Messaging limited',
                           'A Gigvanta moderator limited your account, so you can''t message anyone under 18 for now.'
                             || private.admin_reason_text(v_reason),
                           null);
    perform private.admin_log(v_me, 'user', p_user, 'restrict', v_reason, private.admin_account(p_user));
    return true;
  end if;

  if not private.is_restricted(p_user) then
    return false;
  end if;
  -- What a moderator's Restore of the account in Reports does
  -- (mod_resolve_report): the limit lifted, every report that counted
  -- towards it closed (so the next one doesn't limit the account again at
  -- once), the reporters told, and the restore in the log.
  v_counted := private.account_reporters(p_user) > 0;
  perform public.moderation_resolve('user', p_user, 'restore', v_reason);
  if v_counted then
    insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note)
    values (v_me, 'report', 'user', p_user, 'restore', v_reason);
  end if;
  perform private.admin_log(v_me, 'user', p_user, 'lift', v_reason, private.admin_account(p_user));
  return false;
end;
$$;

revoke all on function public.admin_set_restricted(uuid, boolean, text) from public, anon, authenticated;
grant execute on function public.admin_set_restricted(uuid, boolean, text) to authenticated;

-- As in 20261228000100_profile_visibility.sql; when there was text to hold,
-- the account is told.
create or replace function private.hold_profile_text(p_user uuid)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  if exists (select 1 from private.restricted_profile_text h where h.user_id = p_user) then
    return;
  end if;
  insert into private.restricted_profile_text (user_id, bio, location, skills, experience)
  select p.id, p.bio, p.location, p.skills, p.experience from public.profiles p where p.id = p_user
  on conflict (user_id) do nothing;
  if found then
    update public.profiles p set bio = '', location = '', skills = '', experience = ''
     where p.id = p_user
       and (p.bio <> '' or p.location <> '' or p.skills <> '' or p.experience <> '');
    if found then
      perform private.notify(p_user, 'account_restricted', 'Profile text hidden',
        'While your account is limited, your profile text, location, skills and experience are hidden and '
        || 'can''t be changed. They come back when the limit is lifted.', null);
    end if;
  end if;
end;
$$;

-- As in 20261228000100_profile_visibility.sql; the text is held only while
-- a moderator's or admin's restriction lasts (reason other than 'reports').
create or replace function private.account_restrictions_profile_text()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.lifted_at is null and new.reason <> 'reports' then
    perform private.hold_profile_text(new.user_id);
  elsif tg_op = 'UPDATE' then
    perform private.release_profile_text(new.user_id);
  end if;
  return null;
end;
$$;

drop trigger if exists account_restrictions_profile_text on private.account_restrictions;
create trigger account_restrictions_profile_text after insert or update of lifted_at, reason
  on private.account_restrictions
  for each row execute function private.account_restrictions_profile_text();

-- As in 20261228000100_profile_visibility.sql; locked while the text is held.
create or replace function private.profiles_restricted_text_lock()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if private.from_client()
     and (new.bio is distinct from old.bio or new.location is distinct from old.location
          or new.skills is distinct from old.skills or new.experience is distinct from old.experience)
     and exists (select 1 from private.restricted_profile_text h where h.user_id = new.id) then
    raise exception using errcode = '42501', hint = 'profile_text_locked',
      message = 'A Gigvanta moderator limited this account, so its profile text, location, skills and experience '
                'are hidden and can''t be changed until the limit is lifted.';
  end if;
  return new;
end;
$$;

revoke all on function private.hold_profile_text(uuid), private.account_restrictions_profile_text(),
  private.profiles_restricted_text_lock() from public, anon, authenticated;

-- Once: accounts restricted by reports alone get their text back.
do $$
declare
  v_user uuid;
  v_n    int := 0;
begin
  for v_user in
    select r.user_id from private.account_restrictions r
     where r.lifted_at is null and r.reason = 'reports'
       and exists (select 1 from private.restricted_profile_text h where h.user_id = r.user_id)
     order by r.user_id
  loop
    perform private.release_profile_text(v_user);
    v_n := v_n + 1;
  end loop;
  raise notice 'profile text given back (restricted by reports alone): %', v_n;
end $$;

-- -----------------------------------------------------------------------------
-- 3. A moderator's log without what is about them
-- -----------------------------------------------------------------------------

-- Whether a moderation_log row is about p_user: their account, an item of
-- theirs, a review about them, or their verification.
create or replace function private.log_row_about(p_kind text, p_target uuid, p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case
    when p_kind = 'verification' then p_target = p_user
    when p_kind in ('job', 'post', 'comment', 'message', 'review', 'user') then
      coalesce(private.report_target_owner(p_kind, p_target) = p_user, false)
      or coalesce(private.reported_account(p_kind, p_target) = p_user, false)
      or (p_kind = 'review' and coalesce(private.review_subject(p_target) = p_user, false))
    else false
  end;
$$;

revoke all on function private.log_row_about(text, uuid, uuid) from public, anon, authenticated;

-- As in 20261214000000_moderators.sql; a moderator's log leaves out the rows
-- about them (before the limit, as mod_report_queue does); an admin's keeps
-- every row.
create or replace function public.mod_log(p_limit int default 50)
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me    uuid := auth.uid();
  v_admin boolean;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  v_admin := private.is_admin(v_me);
  return coalesce((
    select jsonb_agg(to_jsonb(l) || jsonb_build_object('moderator_name', p.display_name) order by l.id desc)
      from (select * from public.moderation_log ml
             where v_admin or not private.log_row_about(ml.target_kind, ml.target_id, v_me)
             order by ml.id desc
             limit greatest(1, least(coalesce(p_limit, 50), 200))) l
      left join public.profiles p on p.id = l.moderator_id), '[]'::jsonb);
end;
$$;

revoke all on function public.mod_log(int) from public, anon, authenticated;
grant execute on function public.mod_log(int) to authenticated;

-- -----------------------------------------------------------------------------
-- 4. An employer's rating from every shown review
-- -----------------------------------------------------------------------------

-- The rating and count of the shown reviews about p_target, whoever wrote
-- them (only the numbers; the reviews stay as their policies show them).
create or replace function private.review_stats(p_target uuid)
returns table (avg_rating numeric, review_count int)
language sql stable security definer
set search_path = ''
as $$
  select round(avg(rv.rating)::numeric, 2), count(*)::int
    from public.reviews rv
   where rv.target_id = p_target and not rv.hidden and not rv.deleted;
$$;

revoke all on function private.review_stats(uuid) from public, anon, authenticated;
-- public_jobs (security_invoker) calls it as the reader.
grant execute on function private.review_stats(uuid) to anon, authenticated;

-- As in 20261224200000_review_safety.sql; the rating from private.review_stats.
create or replace view public.public_jobs with (security_invoker = on) as
select j.id,
       j.employer_id,
       p.display_name                  as employer_name,
       p.avatar_color                  as employer_avatar_color,
       r.avg_rating                    as employer_rating,
       coalesce(r.review_count, 0)     as employer_review_count,
       j.title, j.description, j.category, j.location,
       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.min_age,
       j.created_at, j.updated_at,
       j.duration_kind, j.experience_level,
       p.verification                  as employer_verification,
       p.verified_company_name         as employer_company_name,
       j.schedule_kind, j.start_date, j.end_date, j.weekdays, j.start_time, j.end_time
  from public.jobs j
  join public.profiles p on p.id = j.employer_id
  left join lateral private.review_stats(j.employer_id) r on true
 where j.status = 'open' and not j.hidden;

grant select on public.public_jobs to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 5. A post's author under their own hidden post
-- -----------------------------------------------------------------------------

-- Whether the caller wrote the post (not deleted; hidden or not).
create or replace function private.own_post(p_post uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.posts p
                  where p.id = p_post and p.author_id = (select auth.uid()) and not p.deleted);
$$;

revoke all on function private.own_post(uuid) from public, anon, authenticated;
-- Policies call it as the signed-in caller (schema private is no API).
grant execute on function private.own_post(uuid) to authenticated;

-- As in 20261228000300_integrity.sql; the post's author reads them under
-- their own post also while it is hidden.
drop policy if exists post_comments_select_auth on public.post_comments;
create policy post_comments_select_auth on public.post_comments
  for select to authenticated
  using (author_id = (select auth.uid())
         or (not hidden and not public.is_blocked((select auth.uid()), author_id)
             and (private.post_visible(post_id) or private.own_post(post_id))));

drop policy if exists post_likes_select_auth on public.post_likes;
create policy post_likes_select_auth on public.post_likes
  for select to authenticated
  using (user_id = (select auth.uid()) or private.post_visible(post_id) or private.own_post(post_id));

-- -----------------------------------------------------------------------------
-- 6. Held job notices capped per job
-- -----------------------------------------------------------------------------

-- The daily notices held while the job's employer was suspended (their link
-- is taken off by a0_suspension_plain_notice), by job, for the cap. Rows
-- older than two days are cleared as new ones come. No client access.
create table if not exists private.held_job_notices (
  id         bigint generated always as identity primary key,
  user_id    uuid not null references public.profiles (id) on delete cascade,
  job_id     uuid,
  kind       text not null,
  title      text not null,
  created_at timestamptz not null default now()
);
create index if not exists held_job_notices_user_idx on private.held_job_notices (user_id, job_id, created_at);
revoke all on private.held_job_notices from public, anon, authenticated;

-- As in 20261228000400_suspension_followups.sql; a held daily notice is
-- capped at three a day per worker, kind, title and job.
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
  if v_held and p_daily then
    if (select count(*) from private.held_job_notices h
         where h.user_id = p_worker and h.kind = p_kind and h.title = p_title
           and h.job_id is not distinct from p_link
           and h.created_at > now() - interval '1 day') >= 3 then
      return;
    end if;
    delete from private.held_job_notices h
     where h.user_id = p_worker and h.created_at < now() - interval '2 days';
    perform private.notify(p_worker, p_kind, p_title, v_body, p_link);
    insert into private.held_job_notices (user_id, job_id, kind, title) values (p_worker, p_link, p_kind, p_title);
    return;
  end if;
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

revoke all on function private.job_notice(uuid, uuid, uuid, text, text, text, text, boolean, boolean)
  from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 7. Names of comment authors, notification actors and blocked people
-- -----------------------------------------------------------------------------

-- Run as the caller: the comments policy decides which comments count.
create or replace function public.comment_authors(p_post uuid)
returns table (id uuid, display_name text, avatar_color text)
language sql stable security invoker
set search_path = ''
as $$
  select distinct c.author_id, fa.name, fa.avatar_color
    from public.post_comments c
    cross join lateral private.feed_author(c.author_id) fa
   where c.post_id = p_post and not c.deleted;
$$;

-- Run as the caller: only their own notifications are read.
create or replace function public.notification_actors(p_ids uuid[])
returns table (id uuid, display_name text, avatar_color text)
language sql stable security invoker
set search_path = ''
as $$
  select distinct n.actor_id, fa.name, fa.avatar_color
    from public.notifications n
    cross join lateral private.feed_author(n.actor_id) fa
   where n.user_id = (select auth.uid()) and n.actor_id = any (p_ids);
$$;

-- Run as the caller: only their own blocks are read. A deleted account
-- comes with no name.
create or replace function public.my_blocked_people()
returns table (id uuid, display_name text, avatar_color text, updated_at timestamptz)
language sql stable security invoker
set search_path = ''
as $$
  select b.blocked_id, fa.name, fa.avatar_color, b.updated_at
    from public.blocked_users b
    left join lateral private.feed_author(b.blocked_id) fa on true
   where b.blocker_id = (select auth.uid()) and not b.deleted
   order by b.updated_at desc;
$$;

revoke all on function public.comment_authors(uuid), public.notification_actors(uuid[]),
  public.my_blocked_people() from public, anon, authenticated;
grant execute on function public.comment_authors(uuid), public.notification_actors(uuid[]),
  public.my_blocked_people() to authenticated;

notify pgrst, 'reload schema';
