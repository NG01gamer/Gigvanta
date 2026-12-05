-- Gigvanta: unblocking someone no longer lets them make another person's
-- devices pull everything again at will. Earlier migrations are left
-- untouched.
--
-- 20261206000000_sync_fixes.sql moved blocks_changed_at for both people when
-- a block was lifted, and the blocker alone controls that: blocking and
-- unblocking someone in a loop made their devices pull everything over and
-- over. The blocked person now gets a separate stamp
-- (unblocked_by_others_at), which their devices act on at most every few
-- minutes; blocks_changed_at moves only for the blocker, whose devices still
-- act on it at once.

-- -----------------------------------------------------------------------------
-- The blocked person's own stamp
-- -----------------------------------------------------------------------------

alter table public.private_details add column if not exists unblocked_by_others_at timestamptz;

-- Both stamps are the server's alone: a client's value is ignored. (The
-- hidden categories check is unchanged.)
create or replace function private.private_details_sync_guard()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if current_user in ('anon', 'authenticated') then
    if tg_op = 'INSERT' then
      new.blocks_changed_at := null;
      new.unblocked_by_others_at := null;
    else
      new.blocks_changed_at := old.blocks_changed_at;
      new.unblocked_by_others_at := old.unblocked_by_others_at;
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
     where user_id = old.blocker_id;
    update public.private_details
       set unblocked_by_others_at = clock_timestamp()
     where user_id = old.blocked_id;
  end if;
  return null;
end;
$$;

revoke all on function private.blocked_users_after_change() from public, anon, authenticated;

notify pgrst, 'reload schema';
