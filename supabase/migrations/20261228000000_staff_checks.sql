-- Moderators are adults, and nobody sees reports about themselves.
--
--   1. A moderator whose year of birth says they may be under 18
--      (private.possibly_minor: the oldest or the current year) has no
--      moderator rights, like a suspended one: every mod_* function and
--      every moderator-gated path (report queue, decisions, log, ID
--      documents, verification) answers 403 hint not_moderator, and
--      am_i_moderator says false. The moderators row stays, so a corrected
--      year gives the rights back. Admins are unchanged.
--   2. public.admin_add_moderator names only someone whose year of birth is
--      known and says 18 or over: a missing year is refused like a young one
--      (403 hint moderator_minor).
--   3. public.mod_report_queue leaves out reports about the caller (their own
--      post, job, comment, message, review or account) for a moderator; an
--      admin still sees them, marked own_case.
--
-- Redefined from their newest bodies: private.is_moderator
-- (20261227100100_suspension.sql), public.admin_add_moderator
-- (20261223000000_admin_followups.sql), public.mod_report_queue
-- (20261224200000_review_safety.sql). Safe to run again.

-- As in 20261227100100_suspension.sql; a moderator who may be under 18 by
-- their year of birth is no moderator either.
create or replace function private.is_moderator(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null
     and (exists (select 1 from public.admins a where a.user_id = p)
          or (exists (select 1 from public.moderators m where m.user_id = p)
              and not private.is_suspended(p)
              and not private.possibly_minor(p)));
$$;

revoke all on function private.is_moderator(uuid) from public, anon, authenticated;
-- Storage policies (a signed-in moderator reading ID documents) call it.
grant execute on function private.is_moderator(uuid) to authenticated, service_role;

-- As in 20261223000000_admin_followups.sql; the year of birth must be known
-- and say 18 or over (the oldest year given counts too).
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
  if not exists (select 1 from public.private_details d where d.user_id = p_user and d.birth_year is not null)
     or private.possibly_minor(p_user) then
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

-- As in 20261224200000_review_safety.sql; a moderator's queue leaves out
-- what is about them (an admin's keeps it, marked own_case).
create or replace function public.mod_report_queue()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(q) || jsonb_build_object('own_case', coalesce(q.account_id = v_me, false)
                                                                   or coalesce(q.about_id = v_me, false))
                     order by q.last_reported desc, q.target_kind, q.target_id)
      from (select * from public.moderation_queue mq
             where private.is_admin(v_me)
                or not (coalesce(mq.account_id = v_me, false) or coalesce(mq.about_id = v_me, false))
             order by mq.last_reported desc, mq.target_kind, mq.target_id
             limit 500) q), '[]'::jsonb);
end;
$$;

revoke all on function public.mod_report_queue() from public, anon, authenticated;
grant execute on function public.mod_report_queue() to authenticated;

notify pgrst, 'reload schema';
