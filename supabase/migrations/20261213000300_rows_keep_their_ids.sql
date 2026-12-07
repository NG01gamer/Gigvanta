-- Gigvanta: a row keeps its id (and a row keyed by two columns keeps its key).
--
-- Reports, automatic hiding, the moderation queue and moderation_resolve all
-- find what was reported by its id. Signed-in clients have had UPDATE on these
-- tables since 20261202000000_microwork.sql, and only profiles refused a new
-- id, so an author could PATCH a reported post, comment or message to a fresh
-- id: hiding, "uphold" and a reporter's own hiding of a message then missed it,
-- and the queue showed the text as gone. Another account could also move one
-- of its own rows onto a reported row's id once that row was deleted. The app
-- never changes an id or a key; sync sends the same id again.
--
-- One trigger refuses (42501, HTTP 403, hint id_fixed) any change by a client
-- to the columns that identify the row. It runs first ("aa_"), before the
-- table's other guards. Earlier migrations are deployed and left untouched.

create or replace function private.row_key_fixed()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  k text;
  n jsonb := to_jsonb(new);
  o jsonb := to_jsonb(old);
begin
  if current_user in ('anon', 'authenticated') then
    foreach k in array tg_argv loop
      if n -> k is distinct from o -> k then
        raise exception '% cannot change', k using errcode = '42501', hint = 'id_fixed';
      end if;
    end loop;
  end if;
  return new;
end;
$$;

revoke all on function private.row_key_fixed() from public, anon, authenticated;

do $$
declare
  t record;
begin
  for t in
    select * from (values
      ('jobs', array['id']), ('applications', array['id']), ('conversations', array['id']),
      ('messages', array['id']), ('posts', array['id']), ('post_comments', array['id']),
      ('notifications', array['id']), ('profiles', array['id']),
      ('private_details', array['user_id']),
      ('post_likes', array['post_id', 'user_id']), ('saved_jobs', array['user_id', 'job_id']),
      ('blocked_users', array['blocker_id', 'blocked_id'])
    ) as v(tbl, cols)
  loop
    execute format('drop trigger if exists aa_row_key_fixed on public.%I', t.tbl);
    execute format('create trigger aa_row_key_fixed before update on public.%I '
                   'for each row execute function private.row_key_fixed(%s)',
                   t.tbl, (select string_agg(quote_literal(c), ', ') from unnest(t.cols) c));
  end loop;
end;
$$;

notify pgrst, 'reload schema';
