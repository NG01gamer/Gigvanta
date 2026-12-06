-- Gigvanta: a notification that names someone shows the name they have now.
--
-- Notification texts are written once, with the person's name of the time
-- ("Petra Mladikova applied to ..."). Turning on Private profile masked
-- them by looking for the *current* full name in the text
-- (private.profiles_mask_notifications, 20261204000000_qa_fixes.sql), so
-- after a change of name the earlier spelling was never found: other
-- people kept seeing the full name of someone whose profile is private.
--
-- Now the name in a notification follows the person it is from
-- (notifications.actor_id): whenever their display name changes (a new
-- name, Private profile on or off) every notification from them is
-- rewritten with the new one, wherever the old text had it. Messages and
-- comments now record who they are from too, and older notifications of
-- every kind that names someone get it filled in where it can be told
-- (private.notification_actor_guess): all of them here, and those of one
-- person again whenever their name changes. Turning on Private profile no
-- longer looks for the name in other notifications at all. Earlier
-- migrations are deployed and left untouched; this replaces the two trigger
-- functions that write message and comment notifications.
--
-- Where the name sits in each kind of text (as the triggers write them):
--   application, application_withdrawn  body  '<name> applied (again) to "..."' / '<name> withdrew from "..."'
--   review                              body  '<name> rated you N/5 for "..."'
--   comment                             body  '<name>: <comment>'
--   message                             title 'New message from <name>'
--
-- A name may be anything (also "Dr: Who Smith"), so the name in a text is
-- never guessed by cutting at the first ": " or " applied": it is replaced
-- only where the text has, exactly, a name the person goes or went by (the
-- display name before the change, the full name, the private form), or
-- where the rest of the text is known for certain (a message's title, a
-- comment's own text). Nothing else in the text is touched.

-- Older versions of these helpers (never deployed).
drop function if exists private.notification_with_name(text, text, text, text);
drop function if exists private.rename_in_notifications(uuid, text);

-- Whether the text names `p_name` where that kind of notification names
-- the person it is from.
create or replace function private.notification_names_as(p_kind text, p_title text, p_body text, p_name text)
returns boolean
language sql immutable
set search_path = pg_catalog, pg_temp
as $$
  select coalesce(p_name, '') <> '' and coalesce(case p_kind
    when 'message' then p_title = left('New message from ' || p_name, 200)
    when 'application' then starts_with(p_body, p_name || ' applied to "')
                         or starts_with(p_body, p_name || ' applied again to "')
    when 'application_withdrawn' then starts_with(p_body, p_name || ' withdrew from "')
    when 'review' then starts_with(p_body, p_name || ' rated you ')
    when 'comment' then starts_with(p_body, p_name || ': ')
  end, false);
$$;

-- The names `p_actor` can appear under in a text written by the triggers:
-- their display name, full name and private form, longest first.
create or replace function private.notification_names(p_actor uuid)
returns text[]
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce(array_agg(v order by char_length(v) desc, v), '{}')
    from (select distinct v
            from public.profiles p
            left join public.private_details d on d.user_id = p.id
            cross join lateral unnest(array[p.display_name, private.format_display_name(d.full_name, false),
                                            private.format_display_name(d.full_name, true)]) as v
           where p.id = p_actor and coalesce(v, '') <> '') x;
$$;

-- The name a notification from `p_actor` has in it: the first of `p_names`
-- found where the name goes; else what is there when the rest of the text
-- is known (a message's title; a comment's text, from one of the actor's
-- comments on that post); else, for an application or review, what comes
-- before the template's words. Null when it can't be told.
create or replace function private.notification_name_slot(p_kind text, p_title text, p_body text, p_link uuid,
                                                          p_actor uuid, p_names text[])
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v text;
  m text[];
begin
  foreach v in array coalesce((select array_agg(x order by o) from unnest(p_names) with ordinality u(x, o)
                                where x is not null), '{}') loop
    if private.notification_names_as(p_kind, p_title, p_body, v) then
      return v;
    end if;
  end loop;
  if p_kind = 'message' then
    if starts_with(p_title, 'New message from ') then
      return substr(p_title, char_length('New message from ') + 1);
    end if;
    return null;
  end if;
  if p_kind = 'comment' then
    select left(p_body, char_length(p_body) - char_length(x.s)) into v
      from public.post_comments pc
      cross join lateral (values (': ' || private.elide(pc.body, 80)), (': ' || left(pc.body, 80))) x(s)
     where pc.post_id = p_link and pc.author_id = p_actor
       and char_length(p_body) > char_length(x.s) and right(p_body, char_length(x.s)) = x.s
     order by char_length(x.s) desc
     limit 1;
    return v;
  end if;
  m := case
         when p_kind in ('application', 'application_withdrawn')
           then regexp_match(p_body, '^(.+?) (?:applied to|applied again to|withdrew from) "')
         when p_kind = 'review'
           then regexp_match(p_body, '^(.+?) rated you [0-9]+/5 for "')
       end;
  return m[1];
end;
$$;

-- The notification text with `p_name` in place of `p_slot`, the name it
-- has (from notification_name_slot). Unchanged when `p_slot` is null.
create or replace function private.notification_with_name(p_kind text, p_title text, p_body text, p_slot text,
                                                           p_name text, out title text, out body text)
language plpgsql immutable
set search_path = pg_catalog, pg_temp
as $$
begin
  title := p_title;
  body := p_body;
  if p_slot is null or p_name is null then
    return;
  end if;
  if p_kind = 'message' then
    if p_title = left('New message from ' || p_slot, 200) then
      title := left('New message from ' || p_name, 200);
    end if;
  elsif starts_with(p_body, p_slot) then
    body := left(p_name || substr(p_body, char_length(p_slot) + 1), 500);
  end if;
end;
$$;

-- Every notification from `p_actor` to someone else, with `p_name` as their
-- name. `p_old` is the name they went by until now (null: not known).
-- Only rows whose text changes are written (each write is pulled again by
-- the other person's devices).
create or replace function private.rename_in_notifications(p_actor uuid, p_old text, p_name text)
returns void
language sql volatile security definer
set search_path = public, pg_temp
as $$
  update public.notifications n
     set title = r.title, body = r.body
    from public.notifications o
    cross join lateral private.notification_name_slot(o.kind, o.title, o.body, o.link_id, p_actor,
                                                      array[p_old] || private.notification_names(p_actor)) s(slot)
    cross join lateral private.notification_with_name(o.kind, o.title, o.body, s.slot, p_name) r
   where o.id = n.id
     and n.actor_id = p_actor
     and n.user_id <> p_actor
     and (r.title, r.body) is distinct from (n.title, n.body);
$$;

-- Who a notification without actor_id (written before
-- 20261210000001_notification_actor.sql, or a message or comment before
-- this migration) is from, where that can be told:
--   message      the other person in the conversation (link_id);
--   comment      the author of a comment on that post (link_id) whose text
--                the notification ends with, else one whose name it starts
--                with;
--   review       the reviewer of the review on that job (link_id) of the
--                person told, with the rating the text says;
--   application  an applicant to that job (link_id) whose name the text
--                starts with, else one whose application was made or
--                changed in the same transaction, else the only applicant;
--                always one who had applied by then.
-- Null when none fits, and for a text that says "Former member" (from an
-- account deleted since: delete_my_account): the actor is gone, and the
-- row must not be put down to someone else.
create or replace function private.notification_actor_guess(p_kind text, p_title text, p_body text, p_user uuid,
                                                            p_link uuid, p_at timestamptz)
returns uuid
language sql stable security definer
set search_path = public, pg_temp
as $$
  select case
    when private.notification_names_as(p_kind, p_title, p_body, 'Former member') then null
    when p_kind = 'message' then
      (select case when c.user_a = p_user then c.user_b else c.user_a end
         from public.conversations c
        where c.id = p_link and p_user in (c.user_a, c.user_b))
    when p_kind = 'comment' then
      (select pc.author_id
         from public.post_comments pc
         cross join lateral (select private.notification_name_slot(p_kind, p_title, p_body, p_link, pc.author_id,
                                                                   '{}') is not null as quoted,
                                    exists (select 1 from unnest(private.notification_names(pc.author_id)) v
                                             where private.notification_names_as(p_kind, p_title, p_body, v)) as named) f
        where pc.post_id = p_link and pc.author_id <> p_user and pc.created_at <= p_at
          and (f.quoted or f.named)
        order by f.quoted desc, f.named desc, abs(extract(epoch from pc.created_at - p_at)), pc.id
        limit 1)
    when p_kind = 'review' then
      (select r.reviewer_id
         from public.reviews r
        where r.job_id = p_link and r.target_id = p_user and r.reviewer_id <> p_user and r.created_at <= p_at
          and strpos(p_body, ' rated you ' || r.rating || '/5 for "') > 0
        order by exists (select 1 from unnest(private.notification_names(r.reviewer_id)) v
                          where private.notification_names_as(p_kind, p_title, p_body, v)) desc,
                 abs(extract(epoch from r.created_at - p_at)), r.id
        limit 1)
    when p_kind in ('application', 'application_withdrawn') then
      (select a.worker_id
         from public.applications a
         cross join lateral (select exists (select 1 from unnest(private.notification_names(a.worker_id)) v
                                             where private.notification_names_as(p_kind, p_title, p_body, v)) as named,
                                    (a.created_at = p_at or a.updated_at = p_at) as same_time) f
        where a.job_id = p_link and a.worker_id <> p_user and a.created_at <= p_at
          and (f.named or f.same_time
               or not exists (select 1 from public.applications a2
                               where a2.job_id = p_link and a2.worker_id not in (a.worker_id, p_user)))
        order by f.named desc, f.same_time desc,
                 least(abs(extract(epoch from a.created_at - p_at)), abs(extract(epoch from a.updated_at - p_at))),
                 a.id
        limit 1)
  end;
$$;

-- Fills in actor_id where it is missing and can be told: for the
-- notifications `p_actor` may have caused (to people they wrote to,
-- commented for, applied to or rated), or for all when `p_actor` is null.
create or replace function private.attribute_notifications(p_actor uuid)
returns void
language sql volatile security definer
set search_path = public, pg_temp
as $$
  with found as (
    select n.id, private.notification_actor_guess(n.kind, n.title, n.body, n.user_id, n.link_id, n.created_at) as actor
      from public.notifications n
     where n.actor_id is null
       and n.kind in ('message', 'comment', 'application', 'application_withdrawn', 'review')
       and (p_actor is null or n.user_id in (
              select case when c.user_a = p_actor then c.user_b else c.user_a end
                from public.conversations c where p_actor in (c.user_a, c.user_b)
              union
              select p.author_id from public.post_comments pc join public.posts p on p.id = pc.post_id
               where pc.author_id = p_actor
              union
              select j.employer_id from public.applications a join public.jobs j on j.id = a.job_id
               where a.worker_id = p_actor
              union
              select r.target_id from public.reviews r where r.reviewer_id = p_actor))
  )
  update public.notifications n
     set actor_id = f.actor
    from found f
   where f.id = n.id and f.actor is not null and (p_actor is null or f.actor = p_actor);
$$;

revoke all on function private.notification_names_as(text, text, text, text) from public, anon, authenticated;
revoke all on function private.notification_names(uuid) from public, anon, authenticated;
revoke all on function private.notification_name_slot(text, text, text, uuid, uuid, text[]) from public, anon, authenticated;
revoke all on function private.notification_with_name(text, text, text, text, text) from public, anon, authenticated;
revoke all on function private.rename_in_notifications(uuid, text, text) from public, anon, authenticated;
revoke all on function private.notification_actor_guess(text, text, text, uuid, uuid, timestamptz)
  from public, anon, authenticated;
revoke all on function private.attribute_notifications(uuid) from public, anon, authenticated;

create or replace function private.profiles_rename_notifications()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  perform private.attribute_notifications(new.id);
  perform private.rename_in_notifications(new.id, old.display_name, new.display_name);
  return null;
end;
$$;

revoke all on function private.profiles_rename_notifications() from public, anon, authenticated;

-- display_name is set by a BEFORE trigger (also when only private_profile
-- or the full name in private_details changed), so this watches the value,
-- not the columns an UPDATE names.
drop trigger if exists profiles_rename_notifications on public.profiles;
create trigger profiles_rename_notifications after update on public.profiles
  for each row when (old.display_name is distinct from new.display_name)
  execute function private.profiles_rename_notifications();

-- A message tells the other participant (as in
-- 20261210000000_notification_previews.sql), now saying who it is from.
create or replace function private.messages_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_conv   public.conversations%rowtype;
  v_other  uuid;
  v_sender text;
begin
  update public.conversations
     set last_message_at = greatest(coalesce(last_message_at, new.created_at), new.created_at)
   where id = new.conversation_id
  returning * into v_conv;
  v_other := case when v_conv.user_a = new.sender_id then v_conv.user_b else v_conv.user_a end;
  select display_name into v_sender from public.profiles where id = new.sender_id;
  perform private.notify(v_other, 'message', format('New message from %s', v_sender),
                         private.elide(regexp_replace(new.body, '^\s+|\s+$', '', 'g'), 120),
                         new.conversation_id, new.sender_id);
  return null;
end;
$$;

-- A comment tells the post's author (as in
-- 20261210000000_notification_previews.sql), now saying who it is from.
create or replace function private.post_comments_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_author    uuid;
  v_commenter text;
begin
  select author_id into v_author from public.posts where id = new.post_id and not deleted;
  if v_author is null or v_author = new.author_id or new.deleted
     or public.is_blocked(v_author, new.author_id) then
    return null;
  end if;
  select display_name into v_commenter from public.profiles where id = new.author_id;
  perform private.notify(v_author, 'comment', 'New comment on your post',
                         format('%s: %s', v_commenter, private.elide(new.body, 80)), new.post_id,
                         new.author_id);
  return null;
end;
$$;

revoke all on function private.messages_after_insert() from public, anon, authenticated;
revoke all on function private.post_comments_after_insert() from public, anon, authenticated;

-- Turning on Private profile masked the full name wherever any notification
-- without a sender had it (20261204000000_qa_fixes.sql): a short name
-- rewrote other people's texts, and someone else of the same name was
-- masked too. The trigger above does it now, only in what the person sent.
drop trigger if exists profiles_mask_notifications on public.profiles;
drop function if exists private.profiles_mask_notifications();

-- Older notifications: who they are from, where it can be told. Then every
-- notification from someone names them as they are now, so one written
-- before a change of name no longer shows the old (full) name.
do $$
begin
  perform private.attribute_notifications(null);
  perform private.rename_in_notifications(p.id, null, p.display_name)
     from public.profiles p
    where exists (select 1 from public.notifications n where n.actor_id = p.id);
end;
$$;

notify pgrst, 'reload schema';
