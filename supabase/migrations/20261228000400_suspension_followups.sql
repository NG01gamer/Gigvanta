-- Suspension follow-ups.
--
--   1. An email sent after a suspension doesn't name the suspended account:
--      private.email_items_for leaves out the sender's name (application,
--      message) while the sender is suspended, as it already left out the
--      suspended employer's job title. The email uses its no-name line.
--   2. A suspended employer deleting or editing a job its suspension hid is
--      told the account is suspended (403 hint suspended, the suspension
--      guard's message), not that the job was hidden after reports
--      (job_hidden_locked stays for jobs reports hid).
--   3. While the employer is suspended, the notices of a job (an admin's pay
--      edits) keep the cap of three a day per kind and title: the fourth and
--      later ones of the day are not made (the held notice is never merged
--      into an earlier one, so it is skipped instead).
--
-- A sign-up with the email of a suspended, deleted account carries the
-- suspension over (20261227100100_suspension.sql) but still gets one short
-- session from Auth; every write with it is refused (hint suspended). The
-- website and the desktop app call rpc/my_suspension right after sign-up and
-- show the suspended screen. No change here.
--
-- Redefined from their newest bodies: private.email_items_for,
-- private.jobs_hidden_lock and private.job_notice
-- (20261227100100_suspension.sql). Safe to run again.

-- As in 20261227100100_suspension.sql; the sender's name is also left out
-- while the sender is suspended.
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
                         and not private.is_suspended(private.email_sender(n.kind, n.actor_id, n.link_id, p_user))
                        then private.email_clean((select p.display_name from public.profiles p
                                                   where p.id = private.email_sender(n.kind, n.actor_id, n.link_id,
                                                                                     p_user)), 60) end)
         order by n.created_at, n.id), '[]'::jsonb)
    from n cross join adult a
   where n.rn = 1;
$$;

revoke all on function private.email_items_for(uuid, uuid[]) from public, anon, authenticated;

-- As in 20261227100100_suspension.sql; the employer itself, for a job an
-- open suspension hid, hears that the account is suspended.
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
    if auth.uid() = old.employer_id
       and exists (select 1 from private.suspension_items i
                     join private.suspensions s on s.id = i.suspension_id
                    where i.kind = 'job' and i.item_id = old.id and i.restored_at is null
                      and s.lifted_at is null) then
      raise exception using errcode = '42501', hint = 'suspended',
        message = 'Your Gigvanta account is suspended, so you can''t post, message, apply or change your profile for now.';
    end if;
    raise exception using errcode = '42501', hint = 'job_hidden_locked',
      message = 'This job was hidden after reports. It can''t be edited or deleted until a moderator has reviewed it; '
                'you can close it.';
  end if;
  return new;
end;
$$;

revoke all on function private.jobs_hidden_lock() from public, anon, authenticated;

-- As in 20261227100100_suspension.sql; a held daily notice (the employer
-- suspended) is still capped at three a day per kind and title for the
-- worker, counting the plain ones without a link too.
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
  if v_held and p_daily
     and (select count(*) from public.notifications n
           where n.user_id = p_worker and n.kind = p_kind and n.title = p_title
             and (n.link_id = p_link or n.link_id is null)
             and n.created_at > now() - interval '1 day') >= 3 then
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

notify pgrst, 'reload schema';
