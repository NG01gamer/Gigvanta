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
-- comments now record who they are from too, and older ones get it filled
-- in where it can be told for certain (a message: the other person in the
-- conversation) or from the comment the text quotes. Earlier migrations are
-- deployed and left untouched; this replaces the two trigger functions that
-- write message and comment notifications.
--
-- Where the name sits in each kind of text (as the triggers write them):
--   application, application_withdrawn  body  '<name> applied (again) to "..."' / '<name> withdrew from "..."'
--   review                              body  '<name> rated you N/5 for "..."'
--   comment                             body  '<name>: <comment>'
--   message                             title 'New message from <name>'

-- The notification text with `p_name` in place of the name it has.
-- Texts that don't have the expected shape come back unchanged.
create or replace function private.notification_with_name(p_kind text, p_title text, p_body text, p_name text,
                                                           out title text, out body text)
language plpgsql immutable
set search_path = pg_catalog, pg_temp
as $$
declare
  m text[];
begin
  title := p_title;
  body := p_body;
  if p_kind = 'message' then
    m := regexp_match(p_title, '^(New message from )(.*)()$');
    if m is not null then title := left(m[1] || p_name || m[3], 200); end if;
    return;
  end if;
  m := case
         when p_kind in ('application', 'application_withdrawn')
           then regexp_match(p_body, '^()(.*?)( (?:applied to|applied again to|withdrew from) ".*)$')
         when p_kind = 'review'
           then regexp_match(p_body, '^()(.*?)( rated you [0-9]+/5 for ".*)$')
         when p_kind = 'comment'
           then regexp_match(p_body, '^()(.*?)(: .*)$')
       end;
  if m is not null then body := left(m[1] || p_name || m[3], 500); end if;
end;
$$;

revoke all on function private.notification_with_name(text, text, text, text) from public, anon, authenticated;

-- Every notification from `p_actor` to someone else, renamed to `p_name`.
-- Only rows whose text changes are written (each write is pulled again by
-- the other person's devices).
create or replace function private.rename_in_notifications(p_actor uuid, p_name text)
returns void
language sql volatile security definer
set search_path = public, pg_temp
as $$
  update public.notifications n
     set title = r.title, body = r.body
    from public.notifications o
    cross join lateral private.notification_with_name(o.kind, o.title, o.body, p_name) r
   where o.id = n.id
     and n.actor_id = p_actor
     and n.user_id <> p_actor
     and (r.title, r.body) is distinct from (n.title, n.body);
$$;

revoke all on function private.rename_in_notifications(uuid, text) from public, anon, authenticated;

create or replace function private.profiles_rename_notifications()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  perform private.rename_in_notifications(new.id, new.display_name);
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

-- Older message notifications: from the other person in the conversation.
update public.notifications n
   set actor_id = case when c.user_a = n.user_id then c.user_b else c.user_a end
  from public.conversations c
 where n.kind = 'message' and n.actor_id is null and c.id = n.link_id
   and n.user_id in (c.user_a, c.user_b);

-- Older comment notifications: from the author of the comment on that post
-- whose text the notification quotes (cut as it was then), nearest in time.
-- A comment deleted since (its text is gone) can't be told; that row keeps
-- no actor, and the masking by full name stays for it.
with found as (
  select n.id, (select pc.author_id
                     from public.post_comments pc
                    where pc.post_id = n.link_id
                      and pc.author_id <> n.user_id
                      and (right(n.body, char_length(private.elide(pc.body, 80)) + 2) = ': ' || private.elide(pc.body, 80)
                           or right(n.body, char_length(left(pc.body, 80)) + 2) = ': ' || left(pc.body, 80))
                    order by abs(extract(epoch from pc.created_at - n.created_at)), pc.id
                    limit 1) as author_id
    from public.notifications n
   where n.kind = 'comment' and n.actor_id is null
)
update public.notifications n
   set actor_id = f.author_id
  from found f
 where f.id = n.id and f.author_id is not null;

-- Every notification from someone now names them as they are now, so one
-- written before a change of name no longer shows the old (full) name.
do $$
begin
  perform private.rename_in_notifications(p.id, p.display_name)
     from public.profiles p
    where exists (select 1 from public.notifications n where n.actor_id = p.id);
end;
$$;

notify pgrst, 'reload schema';
