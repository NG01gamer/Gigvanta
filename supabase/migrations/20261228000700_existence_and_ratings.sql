-- An id with no account answers like a hidden one, moderators need a known
-- year of birth, and a profile's rating is the job card's rating.
--
--   1. A block of an id that has no account (POST blocked_users) answers
--      403 hint 'unavailable', as rpc/contact_check does, instead of the
--      foreign key's 409. A young person's new chat with an id that has no
--      account is refused quietly with 'unavailable' too (403 and the
--      X-Gigvanta-Refusal header), before the foreign key can answer.
--   2. rpc/my_blocked_people gives a blocked person's name and colour only
--      when any signed-in member may see them (private.shown_to_member) or
--      they have something to do with the caller (private.in_contact: an
--      application, their message in a chat, a review); otherwise null, as
--      for a deleted account.
--   3. A moderator whose year of birth is missing has no moderator rights
--      (403 hint not_moderator; am_i_moderator says false), as one who may
--      be under 18. The moderators row stays, so giving the year brings the
--      rights back. public.admin_add_moderator refuses a missing year with
--      its own hint, moderator_year_missing ("moderators must have given
--      their year of birth"); under 18 stays moderator_minor.
--   4. rpc/profile_review_stats(p_user) gives a profile's rating and review
--      count over every shown review (private.review_stats, as public_jobs
--      counts them), for a profile the profiles policy shows the caller
--      (signed out: a profile the website shows); otherwise no row.
--
-- Redefined from their newest bodies: private.conversations_safety
-- (20261228000200_teen_friction.sql), public.my_blocked_people
-- (20261228000600_abuse_followups.sql), private.is_moderator and
-- public.admin_add_moderator (20261228000000_staff_checks.sql). Safe to run
-- again.

-- -----------------------------------------------------------------------------
-- 1. No account answers 'unavailable'
-- -----------------------------------------------------------------------------

-- A client's block of an id with no account: the same answer as about a
-- person the caller can't see.
create or replace function private.blocked_users_target()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if not private.from_client() then return new; end if;
  if not exists (select 1 from public.profiles p where p.id = new.blocked_id) then
    raise exception using errcode = '42501', hint = 'unavailable',
      message = 'This person isn''t available.';
  end if;
  return new;
end;
$$;

revoke all on function private.blocked_users_target() from public, anon, authenticated;

drop trigger if exists blocked_users_target on public.blocked_users;
create trigger blocked_users_target before insert on public.blocked_users
  for each row execute function private.blocked_users_target();

-- As in 20261228000200_teen_friction.sql; a young sender's new chat with an
-- id that has no account is refused quietly with 'unavailable'.
create or replace function private.conversations_safety()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_me    uuid := auth.uid();
  v_other uuid;
  v_why   text;
  v_set   private.minor_contact_settings;
  v_cap   int;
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
                 or (c.user_a = new.user_a and c.user_b = new.user_b and c.job_id is not distinct from new.job_id
                     and c.former_job_id is null)) then
    return new;
  end if;
  v_other := case when v_me = new.user_a then new.user_b else new.user_a end;
  -- A young person may start a chat with anyone, unless their account is
  -- limited (then as below); new chats with other young people are capped.
  if private.is_minor_sender(v_me) and not private.is_restricted(v_me) then
    -- No account: the answer about someone hidden, not the foreign key's.
    if not exists (select 1 from public.profiles p where p.id = v_other) then
      perform private.refuse_contact_quietly('unavailable');
      return null;
    end if;
    if private.possibly_minor(v_other)
       and not exists (select 1 from public.conversations c
                        where c.user_a = new.user_a and c.user_b = new.user_b) then
      perform pg_advisory_xact_lock(hashtextextended(v_me::text || ':rate:minor_chat', 0));
      select * into v_set from private.minor_contact_settings where id;
      v_cap := case when (select p.created_at from public.profiles p where p.id = v_me)
                         > now() - make_interval(days => coalesce(v_set.new_account_days, 14))
                    then coalesce(v_set.new_chats_per_day_new, 3)
                    else coalesce(v_set.new_chats_per_day, 10) end;
      if (select count(*) from private.rate_events e
           where e.user_id = v_me and e.kind = 'minor_chat' and e.at > clock_timestamp() - interval '1 day') >= v_cap then
        raise exception using errcode = 'PT429', hint = 'rate_limit', detail = 'minor_chat',
          message = 'You''re sending a lot in a short time. Wait a little and it will go through.';
      end if;
      insert into private.rate_events (user_id, kind) values (v_me, 'minor_chat');
    end if;
    perform private.rate_limit('conversation');
    return new;
  end if;
  -- Both limits before the answer, so that over either one every new chat
  -- gets the same 429, whoever it is with.
  perform private.rate_limit_check('contact_check');
  perform private.rate_limit_check('conversation');
  if not private.contact_visible(v_me, v_other) then
    perform private.rate_limit('contact_check');
    perform private.refuse_contact_quietly('unavailable');
    return null;
  end if;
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

revoke all on function private.conversations_safety() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. A blocked person's name only where the caller may know it
-- -----------------------------------------------------------------------------

-- As in 20261228000600_abuse_followups.sql; the name and colour only for
-- someone any member may see or who has something to do with the caller
-- (the block itself ends private.related_to, so private.in_contact is
-- asked). Security definer for private.in_contact; only the caller's own
-- blocks are read.
create or replace function public.my_blocked_people()
returns table (id uuid, display_name text, avatar_color text, updated_at timestamptz)
language sql stable security definer
set search_path = ''
as $$
  select b.blocked_id,
         case when known.ok then fa.name end,
         case when known.ok then fa.avatar_color end,
         b.updated_at
    from public.blocked_users b
    left join lateral private.feed_author(b.blocked_id) fa on true
    cross join lateral (select private.shown_to_member(b.blocked_id)
                               or private.in_contact((select auth.uid()), b.blocked_id) as ok) known
   where b.blocker_id = (select auth.uid()) and not b.deleted
   order by b.updated_at desc;
$$;

revoke all on function public.my_blocked_people() from public, anon, authenticated;
grant execute on function public.my_blocked_people() to authenticated;

-- -----------------------------------------------------------------------------
-- 3. Moderators with a known year of birth
-- -----------------------------------------------------------------------------

-- As in 20261228000000_staff_checks.sql; a moderator whose year of birth is
-- missing is no moderator either.
create or replace function private.is_moderator(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null
     and (exists (select 1 from public.admins a where a.user_id = p)
          or (exists (select 1 from public.moderators m where m.user_id = p)
              and exists (select 1 from public.private_details d where d.user_id = p and d.birth_year is not null)
              and not private.is_suspended(p)
              and not private.possibly_minor(p)));
$$;

revoke all on function private.is_moderator(uuid) from public, anon, authenticated;
-- Storage policies (a signed-in moderator reading ID documents) call it.
grant execute on function private.is_moderator(uuid) to authenticated, service_role;

-- As in 20261228000000_staff_checks.sql; a missing year has its own hint.
create or replace function public.admin_add_moderator(p_user uuid)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me uuid := private.admin_caller();
begin
  if not exists (select 1 from public.profiles pr where pr.id = p_user) then
    raise exception 'there is no such account' using errcode = 'PT404', hint = 'not_found';
  end if;
  if private.is_admin(p_user) then
    return 'admin';
  end if;
  if not exists (select 1 from public.private_details d where d.user_id = p_user and d.birth_year is not null) then
    raise exception 'moderators must have given their year of birth'
      using errcode = '42501', hint = 'moderator_year_missing';
  end if;
  if private.possibly_minor(p_user) then
    raise exception 'moderators must be 18 or over by their year of birth'
      using errcode = '42501', hint = 'moderator_minor';
  end if;
  insert into public.moderators (user_id) values (p_user) on conflict (user_id) do nothing;
  if not found then
    return 'already';
  end if;
  perform private.admin_log(v_me, 'user', p_user, 'add_moderator', null, private.admin_account(p_user));
  return 'added';
end;
$$;

revoke all on function public.admin_add_moderator(uuid) from public, anon, authenticated;
grant execute on function public.admin_add_moderator(uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- 4. A profile's rating, as the job card counts it
-- -----------------------------------------------------------------------------

-- The rating and review count of a profile the caller may see (as
-- public.profile_completed_jobs decides); no row otherwise.
create or replace function public.profile_review_stats(p_user uuid)
returns table (avg_rating numeric, review_count int)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_private boolean;
  v_me      uuid := auth.uid();
begin
  select p.private_profile into v_private from public.profiles p where p.id = p_user;
  if not found then return; end if;
  if v_me is null and (v_private or not private.shown_to_anon(p_user)) then
    return;
  end if;
  if v_me is not null
     and not (p_user = v_me or private.shown_to_member(p_user) or private.related_to(v_me, p_user)
              or private.is_staff(v_me)) then
    return;
  end if;
  return query select s.avg_rating, s.review_count from private.review_stats(p_user) s;
end;
$$;

revoke all on function public.profile_review_stats(uuid) from public, anon, authenticated;
grant execute on function public.profile_review_stats(uuid) to anon, authenticated;

notify pgrst, 'reload schema';
