-- Gigvanta: when messages, posts and comments are dated. Earlier migrations
-- are left untouched.
--
-- 1. 20261206000000_sync_fixes.sql had the server take the time the app
--    sent, read from the computer's clock. A computer whose clock runs slow
--    put what it sent, even right now, back in time (up to a week): above
--    the other person's later replies, and without moving the conversation
--    up their list. The app now says only how long ago the item was written
--    (by its own clock, so a wrong clock cancels out), and the server counts
--    that back from its own time. A time sent without it is ignored.
-- 2. A message could also be dated before its conversation began, or before
--    things its sender had already said there, to make it look like an
--    earlier warning. It is now never earlier than either.

-- -----------------------------------------------------------------------------
-- Times of posts, comments and messages
-- -----------------------------------------------------------------------------

-- Still "zy_", just before zz_touch_updated_at. For the app (anon and
-- authenticated) the only time that counts is the X-Written-Ago request
-- header: seconds since the item was written, at most a week. Other roles
-- (the service key, seeds) may still give created_at itself.
create or replace function private.bound_created_at()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare v_floor timestamptz := now() - interval '7 days';
        v_other timestamptz;
        v_age   double precision;
begin
  if current_user in ('anon', 'authenticated') then
    begin
      v_age := (nullif(current_setting('request.headers', true), '')::json ->> 'x-written-ago')::double precision;
    exception when others then
      v_age := null;   -- unreadable: as if not given
    end;
    if v_age is null or v_age = 'NaN'::double precision or v_age <= 0 then
      new.created_at := now();
    else
      new.created_at := now() - make_interval(secs => least(v_age, 7 * 86400));
    end if;
  end if;
  if new.created_at is null then return new; end if;

  if tg_table_name = 'post_comments' then
    select created_at into v_other from public.posts where id = new.post_id;
    if v_other > v_floor then v_floor := v_other; end if;
  elsif tg_table_name = 'messages' then
    -- Not before the conversation began, nor before (or level with) what
    -- the sender already said in it.
    select created_at into v_other from public.conversations where id = new.conversation_id;
    if v_other > v_floor then v_floor := v_other; end if;
    select max(created_at) + interval '1 microsecond' into v_other
      from public.messages
     where conversation_id = new.conversation_id and sender_id = new.sender_id;
    if v_other > v_floor then v_floor := v_other; end if;
  end if;
  if new.created_at < v_floor then new.created_at := least(v_floor, now()); end if;
  return new;
end;
$$;

revoke all on function private.bound_created_at() from public, anon, authenticated;

notify pgrst, 'reload schema';
