-- Who counts as related to a young person, reviews of hidden people, young
-- reporters, and profiles that become visible.
--
--   1. A chat relates two people only once the person whose profile is
--      asked for (p_target) has written in it: a chat only the viewer opened,
--      or only the viewer wrote in, doesn't (private.in_contact). An
--      application either way and a review either way relate them as before.
--      A block either way ends the relationship (private.blocked_between):
--      the blocked person no longer sees the profile, and rpc/contact_check
--      answers 'unavailable' about them, also in a chat they already have.
--      Admins and moderators keep seeing everyone (private.is_staff).
--      private.contact_visible and the profiles policy use the new rule
--      through private.related_to.
--   2. Reviews: a signed-in member reads a review only when both its
--      reviewer and the one reviewed are shown to them (an adult, someone
--      related to them, or themselves). The reviewer still reads their own
--      (also hidden), the one reviewed the shown ones about them, and admins
--      and moderators every shown one.
--   3. Toward the young reporters' limit (minor_contact_settings
--      .minor_reporters) only reporters who had contact with the young
--      sender count: a 'message' report from the other person in the chat,
--      or a 'user' report from someone the sender is in contact with
--      (private.in_contact, blocks aside: a reporter often blocks too).
--      Every report still counts toward the 3 reporters of any age.
--   4. When someone who may be under 18 applies to a job, or writes their
--      first message in a chat, their profile's updated_at moves, so a
--      device that pulls profiles by updated_at gets the profile that has
--      just become visible to the other person.
--
-- Redefined from their newest bodies: private.related_to
-- (20261228000100_profile_visibility.sql), public.contact_check and
-- private.account_minor_reporters (20261228000200_teen_friction.sql). Policy
-- reviews_select_auth from 20261224200000_review_safety.sql. Safe to run
-- again.

-- -----------------------------------------------------------------------------
-- 1. Related only after the other person wrote; a block ends it
-- -----------------------------------------------------------------------------

-- Whether p_target has something to do with p_viewer: an application
-- between them (either way, any status), a chat in which p_target has
-- written, or a review (either way). Blocks are not looked at here.
create or replace function private.in_contact(p_viewer uuid, p_target uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p_viewer is not null and p_target is not null
     and (exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                   where (a.worker_id = p_viewer and j.employer_id = p_target)
                      or (a.worker_id = p_target and j.employer_id = p_viewer))
          or exists (select 1 from public.conversations c join public.messages m on m.conversation_id = c.id
                      where c.user_a = least(p_viewer, p_target) and c.user_b = greatest(p_viewer, p_target)
                        and m.sender_id = p_target)
          or exists (select 1 from public.reviews r
                      where (r.reviewer_id = p_viewer and r.target_id = p_target)
                         or (r.reviewer_id = p_target and r.target_id = p_viewer)));
$$;

-- A block between the two, either way (public.is_blocked answers only
-- about the caller).
create or replace function private.blocked_between(p_a uuid, p_b uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.blocked_users b
                  where not b.deleted
                    and ((b.blocker_id = p_a and b.blocked_id = p_b) or (b.blocker_id = p_b and b.blocked_id = p_a)));
$$;

-- As in 20261228000100_profile_visibility.sql; a chat counts only once
-- p_target has written in it, and a block either way ends it.
create or replace function private.related_to(p_viewer uuid, p_target uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p_viewer is not null and p_target is not null
     and (p_viewer = p_target
          or (private.in_contact(p_viewer, p_target) and not private.blocked_between(p_viewer, p_target)));
$$;

revoke all on function private.in_contact(uuid, uuid), private.blocked_between(uuid, uuid),
  private.related_to(uuid, uuid) from public, anon, authenticated;
-- Policies call related_to as the signed-in caller (schema private is no API).
grant execute on function private.related_to(uuid, uuid) to authenticated;

-- As in 20261228000200_teen_friction.sql; in a chat they already have, a
-- person who may be under 18 and has blocked the caller (or been blocked by
-- them) is 'unavailable' too.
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
  if private.is_minor_sender(v_me) and not private.is_restricted(v_me) then
    return jsonb_build_object('refusal', null);
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other))
     and private.blocked_between(v_me, p_other) and not private.contact_visible(v_me, p_other) then
    return jsonb_build_object('refusal', 'unavailable');
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)
                and c.job_id is null and c.former_job_id is null) then
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  if exists (select 1 from public.conversations c
              where c.user_a = least(v_me, p_other) and c.user_b = greatest(v_me, p_other)) then
    perform private.rate_limit_check('contact_check');
    perform private.rate_limit_check('conversation');
    return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, false));
  end if;
  perform private.rate_limit('contact_check');
  if not private.contact_visible(v_me, p_other) then
    return jsonb_build_object('refusal', 'unavailable');
  end if;
  return jsonb_build_object('refusal', private.contact_refusal(v_me, p_other, true));
end;
$$;

revoke all on function public.contact_check(uuid) from public, anon;
grant execute on function public.contact_check(uuid) to authenticated, service_role;

-- -----------------------------------------------------------------------------
-- 2. Reviews of and by people the caller can't see
-- -----------------------------------------------------------------------------

drop policy if exists reviews_select_auth on public.reviews;
create policy reviews_select_auth on public.reviews
  for select to authenticated
  using (reviewer_id = (select auth.uid())
         or (not hidden and not deleted
             and (target_id = (select auth.uid())
                  or private.is_staff((select auth.uid()))
                  or ((private.shown_to_member(reviewer_id) or private.related_to((select auth.uid()), reviewer_id))
                      and (private.shown_to_member(target_id) or private.related_to((select auth.uid()), target_id))))));

-- -----------------------------------------------------------------------------
-- 3. Young reporters who had contact with the sender
-- -----------------------------------------------------------------------------

-- As in 20261228000200_teen_friction.sql; a reporter counts only after
-- contact with p_user: a 'message' report from the other person in that
-- chat (a deleted reporter's message report as before: only someone in the
-- chat could report the message), or a 'user' report from someone p_user is
-- in contact with (private.in_contact).
create or replace function private.account_minor_reporters(p_user uuid)
returns int
language sql stable security definer
set search_path = public, pg_temp
as $$
  select count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))::int
    from public.reports r
   where not r.own
     and r.resolution is distinct from 'dismissed'
     and ((r.reporter_id is not null and private.possibly_minor(r.reporter_id))
          or (r.reporter_id is null
              and exists (select 1 from private.deleted_accounts d
                           where d.account_id = r.former_reporter_id and d.was_minor)))
     and ((r.target_kind = 'user' and r.target_id = p_user
           and r.reporter_id is not null and private.in_contact(r.reporter_id, p_user))
       or (r.target_kind = 'message'
           and (exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                         where m.id = r.target_id and m.sender_id = p_user
                           and (r.reporter_id is null or r.reporter_id in (c.user_a, c.user_b)))
                or (private.retained_report_target('message', r.target_id) ->> 'sender_id' = p_user::text
                    and (r.reporter_id is null
                         or exists (select 1 from public.conversations c
                                     where c.id::text = private.retained_report_target('message', r.target_id)
                                                        ->> 'conversation_id'
                                       and r.reporter_id in (c.user_a, c.user_b)))))));
$$;

revoke all on function private.account_minor_reporters(uuid) from public, anon, authenticated;
grant execute on function private.account_minor_reporters(uuid) to service_role;

-- -----------------------------------------------------------------------------
-- 4. A profile that becomes visible is pulled again
-- -----------------------------------------------------------------------------

-- Moves the profile's updated_at (private.touch_updated_at sets it) when
-- someone who may be under 18 applies, or writes their first message in a
-- chat.
create or replace function private.touch_minor_profile()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  if tg_table_name = 'applications' then
    v_user := new.worker_id;
  else
    v_user := new.sender_id;
    if v_user is null
       or exists (select 1 from public.messages m
                   where m.conversation_id = new.conversation_id and m.sender_id = v_user and m.id <> new.id) then
      return null;
    end if;
  end if;
  if v_user is not null and private.possibly_minor(v_user) then
    update public.profiles p set updated_at = now() where p.id = v_user;
  end if;
  return null;
end;
$$;

revoke all on function private.touch_minor_profile() from public, anon, authenticated;

drop trigger if exists touch_minor_profile on public.applications;
create trigger touch_minor_profile after insert on public.applications
  for each row execute function private.touch_minor_profile();

drop trigger if exists touch_minor_profile on public.messages;
create trigger touch_minor_profile after insert on public.messages
  for each row execute function private.touch_minor_profile();

notify pgrst, 'reload schema';
