-- Gigvanta: a comment on someone's post tells the post's author, as it does
-- offline. The app leaves other people's notifications to the server for
-- online accounts, and nothing wrote this one, so online authors never heard
-- about comments. Earlier migrations are left untouched.
--
-- kind 'comment', link_id = the post. No notification for a comment on one's
-- own post, on a deleted post, or across a block (either way).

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
                         format('%s: %s', v_commenter, left(new.body, 80)), new.post_id);
  return null;
end;
$$;

revoke all on function private.post_comments_after_insert() from public, anon, authenticated;

drop trigger if exists post_comments_after_insert on public.post_comments;
create trigger post_comments_after_insert after insert on public.post_comments
  for each row execute function private.post_comments_after_insert();

notify pgrst, 'reload schema';
