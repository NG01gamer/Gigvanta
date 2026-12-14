-- Who sees a profile, and what a restricted account shows.
--
--   1. Signed-in members see the profile of someone whose year of birth says
--      they may be under 18 (private.possibly_minor) only when the two are
--      related (private.related_to): an application between them either way
--      (any status), a chat (any, also one kept from a deleted job) or a
--      review either way. Posts and comments make no relationship. Everyone
--      still sees their own profile, everyone sees adults' profiles, and
--      admins and moderators (private.is_staff) see all. The profiles
--      policy calls definer helpers only (private.shown_to_member,
--      private.related_to, private.is_staff), so no private table is opened
--      to the caller. rpc/profile_completed_jobs answers null for a profile
--      the caller can't see, as for an account that doesn't exist.
--   2. public_feed names a post's author through private.feed_author (the
--      display name, which is already "First L." for a private profile, and
--      the avatar colour; nothing else), so a post a member may read keeps
--      its author line when the author's profile is hidden from them. The
--      posts policies still decide which posts are there: signed out, no
--      post of anyone who may be under 18.
--   3. Every new worker starts with a private profile ("First L."); an adult
--      may make it public in Settings. Employers are unchanged. Existing
--      adults keep the choice they made.
--   4. Nobody who may be under 18 has a public profile: a birth year that
--      makes a worker possibly under 18 always makes the profile private (the
--      "their own choice" exception is gone), and switching it to public is
--      refused for every writer (403 hint minor_private, trigger
--      profiles_minor_stays_private). The notice no longer offers switching
--      it off. Once: every such worker still public is made private, with the
--      notice.
--   5. While an account is restricted (private.account_restrictions, after
--      reports or by a moderator or admin), the free text of its profile
--      (bio, location, skills, experience) is shown to nobody: it is moved to
--      private.restricted_profile_text and the profile's columns read ''.
--      Lifting the restriction writes it back, so nothing is lost. While
--      restricted, the account's own change to those columns is refused (403
--      hint profile_text_locked). This holds for every client, old desktop
--      builds too, at no cost to reading profiles. Moderators and admins keep
--      the reported text through the report snapshots. rpc/export_my_data
--      shows the held text (profile_text_held).
--
-- Redefined from their newest bodies: public.public_feed
-- (20261203000000_content_moderation.sql), public.profile_completed_jobs,
-- private.handle_new_user,
-- private.private_details_minor_private and private.notify_profile_private
-- (20261224100000_minor_privacy.sql), public.export_my_data
-- (20261224200000_review_safety.sql). Policy profiles_select_auth from
-- 20261203000000_content_moderation.sql. Safe to run again.

-- -----------------------------------------------------------------------------
-- 1. Who sees a profile
-- -----------------------------------------------------------------------------

-- Whether the two have something to do with each other: an application
-- (either way, any status), a chat, or a review (either way).
create or replace function private.related_to(p_viewer uuid, p_target uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p_viewer is not null and p_target is not null
     and (p_viewer = p_target
          or exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                      where (a.worker_id = p_viewer and j.employer_id = p_target)
                         or (a.worker_id = p_target and j.employer_id = p_viewer))
          or exists (select 1 from public.conversations c
                      where c.user_a = least(p_viewer, p_target) and c.user_b = greatest(p_viewer, p_target))
          or exists (select 1 from public.reviews r
                      where (r.reviewer_id = p_viewer and r.target_id = p_target)
                         or (r.reviewer_id = p_target and r.target_id = p_viewer)));
$$;

-- An admin or a moderator with their rights (private.is_moderator).
create or replace function private.is_staff(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.is_admin(p) or private.is_moderator(p);
$$;

-- Whether any signed-in member may see this person (the policy adds the
-- related and staff cases).
create or replace function private.shown_to_member(p_user uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select not private.possibly_minor(p_user);
$$;

revoke all on function private.related_to(uuid, uuid), private.is_staff(uuid), private.shown_to_member(uuid)
  from public, anon, authenticated;
-- The policy below calls them as the signed-in caller. PostgREST doesn't
-- expose schema private, so this is no API.
grant execute on function private.related_to(uuid, uuid), private.is_staff(uuid), private.shown_to_member(uuid)
  to authenticated;

drop policy if exists profiles_select_auth on public.profiles;
create policy profiles_select_auth on public.profiles
  for select to authenticated
  using (id = (select auth.uid())
         or private.shown_to_member(id)
         or private.related_to((select auth.uid()), id)
         or private.is_staff((select auth.uid())));

-- As in 20261224100000_minor_privacy.sql; a signed-in caller gets a number
-- only for a profile the profiles policy shows them (for anyone else, null,
-- as for an account that doesn't exist).
create or replace function public.profile_completed_jobs(p_user uuid)
returns int
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_role    text;
  v_private boolean;
  v_me      uuid := auth.uid();
begin
  select p.role, p.private_profile into v_role, v_private from public.profiles p where p.id = p_user;
  if not found then return null; end if;
  if v_me is null and (v_private or not private.shown_to_anon(p_user)) then
    return null;
  end if;
  if v_me is not null
     and not (p_user = v_me or private.shown_to_member(p_user) or private.related_to(v_me, p_user)
              or private.is_staff(v_me)) then
    return null;
  end if;
  if v_role = 'employer' then
    return (select count(*)::int from public.applications a join public.jobs j on j.id = a.job_id
             where j.employer_id = p_user and a.status = 'completed');
  end if;
  return (select count(*)::int from public.applications a where a.worker_id = p_user and a.status = 'completed');
end;
$$;

revoke all on function public.profile_completed_jobs(uuid) from public, anon, authenticated;
grant execute on function public.profile_completed_jobs(uuid) to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. The feed's author line
-- -----------------------------------------------------------------------------

-- The name and colour a post's author line shows: display_name is already
-- "First L." for a private profile.
create or replace function private.feed_author(p_author uuid)
returns table (name text, avatar_color text)
language sql stable security definer
set search_path = ''
as $$
  select p.display_name, p.avatar_color from public.profiles p where p.id = p_author;
$$;

revoke all on function private.feed_author(uuid) from public, anon, authenticated;
grant execute on function private.feed_author(uuid) to anon, authenticated;

-- As in 20261203000000_content_moderation.sql; the author line comes from
-- private.feed_author instead of a join on profiles (whose policy may hide
-- the author from the caller). Same columns, same order and types.
create or replace view public.public_feed with (security_invoker = on) as
select po.id,
       po.author_id,
       fa.name          as author_name,
       fa.avatar_color  as author_avatar_color,
       po.body,
       po.created_at,
       po.updated_at,
       (select count(*)::int from public.post_likes l    where l.post_id = po.id and not l.deleted) as like_count,
       (select count(*)::int from public.post_comments c
         where c.post_id = po.id and not c.deleted and not c.hidden)                                as comment_count
  from public.posts po
  cross join lateral private.feed_author(po.author_id) fa
 where not po.deleted and not po.hidden;

grant select on public.public_feed to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. and 4. Private by default; never public under 18
-- -----------------------------------------------------------------------------

-- As in 20261224100000_minor_privacy.sql; the notice says the profile stays
-- private (nothing about switching it off).
create or replace function private.notify_profile_private(p_user uuid)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  perform private.notify(p_user, 'profile_private', 'Your profile is now private',
    'Because your year of birth says you may be under 18, your profile is now private: signed-in members you '
    'have no contact with don''t see it, others see only your first name and the first letter of your surname. '
    'People under 18 always have a private profile.',
    null);
end;
$$;

-- As in 20261224100000_minor_privacy.sql; every new worker starts with a
-- private profile (employers as before).
create or replace function private.handle_new_user()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  meta      jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_name    text  := btrim(coalesce(meta ->> 'full_name', ''));
  v_role    text  := lower(btrim(coalesce(meta ->> 'role', '')));
  v_by_tx   text  := btrim(coalesce(meta ->> 'birth_year', ''));
  v_by      int;
  v_year    int   := private.prague_year();
  v_private boolean;
  colors    text[] := array['#4F7CAC', '#E07A5F', '#3D9970', '#9B5DE5', '#F2A541', '#2A9D8F', '#D1495B', '#5C6BC0'];
begin
  if v_name = '' or char_length(v_name) > 100 then
    raise exception 'MW_SIGNUP: full_name is required (1..100 characters)' using errcode = '22023';
  end if;
  if v_role not in ('worker', 'employer') then
    raise exception 'MW_SIGNUP: role must be worker or employer' using errcode = '22023';
  end if;
  if v_by_tx <> '' then
    if v_by_tx !~ '^[0-9]{4}$' then
      raise exception 'MW_SIGNUP: birth_year must be a 4-digit year' using errcode = '22023';
    end if;
    v_by := v_by_tx::int;
    if v_by < 1900 or v_by > v_year then
      raise exception 'MW_SIGNUP: birth_year out of range' using errcode = '22023';
    end if;
  end if;
  if v_role = 'worker' then
    if v_by is null then
      raise exception 'MW_SIGNUP: workers must provide birth_year' using errcode = '22023';
    end if;
    if v_year - v_by - 1 < 15 then
      raise exception 'MW_SIGNUP: workers must be at least 15 years old' using errcode = '22023';
    end if;
  end if;
  if v_role = 'employer' and (v_by is null or v_year - v_by - 1 < 18) then
    raise exception 'MW_SIGNUP: employers must be 18 or over and give their birth_year'
      using errcode = '22023', hint = 'employer_under_18';
  end if;
  v_private := v_role = 'worker';

  insert into public.profiles (id, role, display_name, avatar_color, private_profile)
  values (new.id, v_role, private.format_display_name(v_name, v_private),
          colors[1 + floor(random() * array_length(colors, 1))::int], v_private);
  insert into public.private_details (user_id, full_name, birth_year)
  values (new.id, v_name, v_by);
  return new;
end;
$$;

-- As in 20261224100000_minor_privacy.sql; anyone who may be under 18 is made
-- private, also someone who was under 18 before and had made it public.
create or replace function private.private_details_minor_private()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_switched uuid;
begin
  if tg_op = 'UPDATE' and new.birth_year is not distinct from old.birth_year then return null; end if;
  if not exists (select 1 from public.profiles p where p.id = new.user_id and p.role = 'worker') then
    return null;
  end if;
  if not private.possibly_minor(new.user_id) then return null; end if;
  insert into private.minor_privacy_applied (user_id) values (new.user_id) on conflict (user_id) do nothing;
  update public.profiles p set private_profile = true
   where p.id = new.user_id and not p.private_profile
  returning p.id into v_switched;
  if v_switched is not null and tg_op = 'UPDATE' then
    perform private.notify_profile_private(new.user_id);
  end if;
  return null;
end;
$$;

-- A worker who may be under 18 can't have a public profile, whoever writes
-- it. Runs after a0_suspension_guard (triggers go by name).
create or replace function private.profiles_minor_stays_private()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.role = 'worker' and not new.private_profile
     and (tg_op = 'INSERT' or old.private_profile)
     and private.possibly_minor(new.id) then
    raise exception using errcode = '42501', hint = 'minor_private',
      message = 'People under 18 always have a private profile on Gigvanta.';
  end if;
  return new;
end;
$$;

revoke all on function private.notify_profile_private(uuid), private.private_details_minor_private(),
  private.profiles_minor_stays_private() from public, anon, authenticated;

drop trigger if exists profiles_minor_stays_private on public.profiles;
create trigger profiles_minor_stays_private before insert or update of private_profile on public.profiles
  for each row execute function private.profiles_minor_stays_private();

-- Once: every worker who may be under 18 and is still public is made private
-- and told (none are expected).
do $$
declare
  v_user uuid;
  v_n    int := 0;
begin
  for v_user in
    select p.id from public.profiles p
     where p.role = 'worker' and not p.private_profile and private.possibly_minor(p.id)
     order by p.id
  loop
    insert into private.minor_privacy_applied (user_id) values (v_user) on conflict (user_id) do nothing;
    update public.profiles p set private_profile = true where p.id = v_user and not p.private_profile;
    if found then
      perform private.notify_profile_private(v_user);
      v_n := v_n + 1;
    end if;
  end loop;
  raise notice 'profiles made private (may be under 18): %', v_n;
end $$;

-- -----------------------------------------------------------------------------
-- 5. A restricted account's profile text
-- -----------------------------------------------------------------------------

-- The free text of a restricted account's profile, held until the
-- restriction is lifted. No client access.
create table if not exists private.restricted_profile_text (
  user_id    uuid primary key references public.profiles (id) on delete cascade,
  bio        text not null,
  location   text not null,
  skills     text not null,
  experience text not null,
  held_at    timestamptz not null default now()
);
revoke all on private.restricted_profile_text from public, anon, authenticated;

-- Moves the text into the held row (once: a held row is never overwritten).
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
  end if;
end;
$$;

-- Writes the held text back and forgets the held row.
create or replace function private.release_profile_text(p_user uuid)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_held private.restricted_profile_text;
begin
  delete from private.restricted_profile_text h where h.user_id = p_user returning h.* into v_held;
  if v_held.user_id is null then
    return;
  end if;
  update public.profiles p
     set bio = v_held.bio, location = v_held.location, skills = v_held.skills, experience = v_held.experience
   where p.id = p_user;
end;
$$;

-- Covers every way a restriction starts or ends: restrict_account (reports),
-- admin_set_restricted, a moderator's uphold or restore, and the upsert of
-- 20261211000000_youth_safety.sql.
create or replace function private.account_restrictions_profile_text()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.lifted_at is null then
    perform private.hold_profile_text(new.user_id);
  elsif tg_op = 'UPDATE' then
    perform private.release_profile_text(new.user_id);
  end if;
  return null;
end;
$$;

drop trigger if exists account_restrictions_profile_text on private.account_restrictions;
create trigger account_restrictions_profile_text after insert or update of lifted_at on private.account_restrictions
  for each row execute function private.account_restrictions_profile_text();

-- While restricted, the account itself can't put text back.
create or replace function private.profiles_restricted_text_lock()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if private.from_client()
     and (new.bio is distinct from old.bio or new.location is distinct from old.location
          or new.skills is distinct from old.skills or new.experience is distinct from old.experience)
     and private.is_restricted(new.id) then
    raise exception using errcode = '42501', hint = 'profile_text_locked',
      message = 'Several people reported this account, so its profile text, location, skills and experience are '
                'hidden and can''t be changed until a Gigvanta moderator has reviewed the reports.';
  end if;
  return new;
end;
$$;

revoke all on function private.hold_profile_text(uuid), private.release_profile_text(uuid),
  private.account_restrictions_profile_text(), private.profiles_restricted_text_lock()
  from public, anon, authenticated;

drop trigger if exists profiles_restricted_text_lock on public.profiles;
create trigger profiles_restricted_text_lock before update of bio, location, skills, experience on public.profiles
  for each row execute function private.profiles_restricted_text_lock();

-- Once: the text of accounts restricted now is held.
do $$
declare
  v_user uuid;
begin
  for v_user in
    select r.user_id from private.account_restrictions r
     where r.lifted_at is null
       and not exists (select 1 from private.restricted_profile_text h where h.user_id = r.user_id)
     order by r.user_id
  loop
    perform private.hold_profile_text(v_user);
  end loop;
end $$;

-- As in 20261224200000_review_safety.sql; profile_text_held at the end (the
-- text a restriction holds, or null).
create or replace function public.export_my_data()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'format', 'gigvanta-export-1',
    'exported_at', now(),
    'account', (select jsonb_build_object('id', u.id, 'email', u.email, 'new_email', nullif(u.email_change, ''),
                                          'created_at', u.created_at, 'last_sign_in_at', u.last_sign_in_at)
                  from auth.users u where u.id = v_uid),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = v_uid),
    'private_details', (select to_jsonb(d) from public.private_details d where d.user_id = v_uid),
    'jobs', coalesce((select jsonb_agg(to_jsonb(j) order by j.created_at)
                        from public.jobs j where j.employer_id = v_uid), '[]'),
    'applications', coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at)
                                from public.applications a where a.worker_id = v_uid), '[]'),
    'conversations', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.conversations c where v_uid in (c.user_a, c.user_b)), '[]'),
    'messages', coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at)
                            from public.messages m
                            join public.conversations c on c.id = m.conversation_id
                           where v_uid in (c.user_a, c.user_b)), '[]'),
    'reviews_written', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                   from public.reviews r where r.reviewer_id = v_uid), '[]'),
    -- Not the ones hidden after reports or removed by a moderator.
    'reviews_received', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                    from public.reviews r
                                   where r.target_id = v_uid and not r.hidden and not r.deleted), '[]'),
    'transactions', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at)
                                from public.transactions t
                                join public.applications a on a.id = t.application_id
                                join public.jobs j on j.id = a.job_id
                               where v_uid in (a.worker_id, j.employer_id)), '[]'),
    'saved_jobs', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at)
                              from public.saved_jobs s where s.user_id = v_uid), '[]'),
    'blocked_users', coalesce((select jsonb_agg(to_jsonb(b) order by b.created_at)
                                 from public.blocked_users b where b.blocker_id = v_uid), '[]'),
    'reports', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                           from public.reports r where r.reporter_id = v_uid), '[]'),
    'posts', coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at)
                         from public.posts p where p.author_id = v_uid), '[]'),
    'post_comments', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.post_comments c where c.author_id = v_uid), '[]'),
    'post_likes', coalesce((select jsonb_agg(to_jsonb(l) order by l.created_at)
                              from public.post_likes l where l.user_id = v_uid), '[]'),
    'notifications', coalesce((select jsonb_agg(to_jsonb(n) order by n.created_at)
                                 from public.notifications n where n.user_id = v_uid), '[]'),
    -- The deciding moderator stays private, as on the row itself.
    'verification', (select to_jsonb(v) - 'decided_by'
                       from public.employer_verifications v where v.user_id = v_uid),
    -- No row means every group is on.
    'email_settings', coalesce((select jsonb_build_object('applications', s.applications, 'messages', s.messages,
                                                          'account', s.account, 'updated_at', s.updated_at)
                                  from public.email_settings s where s.user_id = v_uid),
                               jsonb_build_object('applications', 'on', 'messages', 'on',
                                                  'account', 'on', 'updated_at', null)),
    -- What is kept about each email: never its address, subject or content.
    'emails', coalesce((select jsonb_agg(jsonb_build_object('group', e.grp, 'item_count', e.item_count,
                                                            'state', e.state, 'created_at', e.created_at,
                                                            'sent_at', e.sent_at)
                                         order by e.created_at)
                          from private.emails e where e.user_id = v_uid), '[]'),
    'saved_searches', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at, s.id)
                                  from public.saved_searches s where s.user_id = v_uid), '[]'),
    -- The profile text a restriction holds until it is lifted.
    'profile_text_held', (select to_jsonb(h) - 'user_id' from private.restricted_profile_text h
                           where h.user_id = v_uid));
end;
$$;

revoke all on function public.export_my_data() from public, anon, authenticated;
grant execute on function public.export_my_data() to authenticated;

notify pgrst, 'reload schema';
