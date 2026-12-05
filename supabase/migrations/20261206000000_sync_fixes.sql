-- Gigvanta: sync between one account's devices. Earlier migrations are left
-- untouched.
--
-- 1. Unblocking someone never brought their posts, comments and jobs back on
--    either person's devices: the app only pulls rows changed since its last
--    sync, and unblocking changes none of them. private_details gets a
--    blocks_changed_at stamp, set for both people when a block between them
--    is lifted; a device that sees it move pulls everything again. The
--    blocked person learns only that something changed, not who, and could
--    already tell from the posts that came and went.
-- 2. A worker's hidden categories were kept per computer. They now live in
--    private_details (only the owner can read them), so every device of the
--    account has the same list. NULL means "never chosen", so a device can
--    tell a list nobody has set from an emptied one.
-- 3. Posts, comments and messages written offline got the time they were
--    uploaded, so they moved after things said later. The app now sends the
--    time they were written; the server already ignored times in the future
--    and now also keeps them within a week back, and a comment no earlier
--    than its post.

-- -----------------------------------------------------------------------------
-- 1 + 2. New private_details columns
-- -----------------------------------------------------------------------------

alter table public.private_details add column if not exists blocks_changed_at timestamptz;
alter table public.private_details add column if not exists hidden_categories text[];

-- blocks_changed_at is the server's alone: a client's value is ignored. The
-- hidden categories are limited like other free text (50 of at most 100
-- characters each; the app offers about 20).
create or replace function private.private_details_sync_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      new.blocks_changed_at := null;
    else
      new.blocks_changed_at := old.blocks_changed_at;
    end if;
  end if;
  if new.hidden_categories is not null
     and (cardinality(new.hidden_categories) > 50
          or exists (select 1 from unnest(new.hidden_categories) c where c is null or char_length(c) > 100)) then
    raise exception 'hidden_categories: at most 50 categories of up to 100 characters'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

revoke all on function private.private_details_sync_guard() from public, anon, authenticated;

drop trigger if exists private_details_sync_guard on public.private_details;
create trigger private_details_sync_guard before insert or update on public.private_details
  for each row execute function private.private_details_sync_guard();

-- A block lifted (deleted flag set, or the row removed): both people's
-- devices pull again. Runs as the table owner, so the update of the other
-- person's row is not stopped by the guard above.
create or replace function private.blocked_users_after_change()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if (tg_op = 'UPDATE' and new.deleted and not old.deleted)
     or (tg_op = 'DELETE' and not old.deleted) then
    update public.private_details
       set blocks_changed_at = clock_timestamp()
     where user_id in (old.blocker_id, old.blocked_id);
  end if;
  return null;
end;
$$;

revoke all on function private.blocked_users_after_change() from public, anon, authenticated;

drop trigger if exists blocked_users_after_change on public.blocked_users;
create trigger blocked_users_after_change after update or delete on public.blocked_users
  for each row execute function private.blocked_users_after_change();

-- -----------------------------------------------------------------------------
-- 3. Times of offline-written posts, comments and messages
-- -----------------------------------------------------------------------------

-- "zy_" so it runs just before zz_touch_updated_at (which fills in a missing
-- time and pulls one in the future back to now).
create or replace function private.bound_created_at()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare v_floor timestamptz := now() - interval '7 days';
        v_post  timestamptz;
begin
  if new.created_at is null then return new; end if;
  if tg_table_name = 'post_comments' then
    select created_at into v_post from public.posts where id = new.post_id;
    if v_post is not null and v_post > v_floor then v_floor := v_post; end if;
  end if;
  if new.created_at < v_floor then new.created_at := least(v_floor, now()); end if;
  return new;
end;
$$;

revoke all on function private.bound_created_at() from public, anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['posts', 'post_comments', 'messages']
  loop
    execute format('drop trigger if exists zy_bound_created_at on public.%I', t);
    execute format('create trigger zy_bound_created_at before insert on public.%I
                    for each row execute function private.bound_created_at()', t);
  end loop;
end $$;

notify pgrst, 'reload schema';
