-- =============================================================================
-- Verification can only be opened when it is ready
--
-- Employer verification (the request and the ID uploads) is closed on the
-- server until the owner opens it (20261224100000_minor_privacy.sql §6). The
-- privacy text promises that ID files are deleted automatically after the
-- decision; that needs the Vault secrets gigvanta_service_key and
-- gigvanta_storage_url (private.purge_id_documents_http), and a request needs
-- someone to decide it. So:
--   1. public.set_verification_open(true) refuses (42501, hint
--      verification_not_ready) unless both Vault secrets exist and are not
--      empty and at least one moderator or admin can decide (an admin counts:
--      private.is_moderator treats admins as moderators; a suspended
--      moderator doesn't). The message names what is missing. Closing is
--      always allowed. Opening while pg_net is missing works but says (as a
--      notice) that the deletion then needs supabase/tools/purge_id_documents.py.
--   2. public.verification_is_open() tells the website (signed in or out)
--      whether verification is open, so the website follows the server and
--      the owner no longer flips a constant in website/js/config.js (it stays
--      as the fallback for a page that can't ask).
--
-- Re-runnable: create or replace only. set_verification_open is redefined
-- from its only body, in 20261224100000_minor_privacy.sql §6.
-- =============================================================================

-- What is missing before verification may open, or null when nothing is.
create or replace function private.verification_missing()
returns text
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_key   text;
  v_url   text;
  v_parts text[] := '{}';
begin
  if to_regclass('vault.decrypted_secrets') is null then
    v_parts := v_parts || 'Supabase Vault'::text;
  else
    -- Static SQL is planned only when it runs, so a missing Vault is fine here.
    select nullif(btrim(s.decrypted_secret), '') into v_key
      from vault.decrypted_secrets s where s.name = 'gigvanta_service_key' limit 1;
    select nullif(btrim(s.decrypted_secret), '') into v_url
      from vault.decrypted_secrets s where s.name = 'gigvanta_storage_url' limit 1;
    if v_key is null then v_parts := v_parts || 'the Vault secret gigvanta_service_key'::text; end if;
    if v_url is null then v_parts := v_parts || 'the Vault secret gigvanta_storage_url'::text; end if;
  end if;
  if not exists (select 1
                   from (select m.user_id from public.moderators m
                         union
                         select a.user_id from public.admins a) staff
                  where private.is_moderator(staff.user_id)) then
    v_parts := v_parts || 'a moderator (or admin) who can decide requests'::text;
  end if;
  return case when cardinality(v_parts) = 0 then null else array_to_string(v_parts, ', ') end;
end;
$$;

-- The owner's switch (SQL editor, or the service key): true opens requests
-- and ID uploads, false closes them again. Returns the new state. As in
-- 20261224100000_minor_privacy.sql, and opening is refused until it is ready.
create or replace function public.set_verification_open(p_open boolean)
returns boolean
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_missing text;
begin
  if p_open is null then
    raise exception 'say true or false' using errcode = '22023';
  end if;
  if p_open then
    v_missing := private.verification_missing();
    if v_missing is not null then
      raise exception 'verification can''t open yet: missing %. See "Opening verification" in supabase/README.md.', v_missing
        using errcode = '42501', hint = 'verification_not_ready';
    end if;
    if not exists (select 1 from pg_catalog.pg_proc f join pg_catalog.pg_namespace n on n.oid = f.pronamespace
                    where n.nspname = 'net' and f.proname = 'http_delete') then
      raise notice 'pg_net is missing: ID files are then deleted only by supabase/tools/purge_id_documents.py; run it daily.';
    end if;
  end if;
  insert into private.verification_settings as s (id, open, changed_at) values (true, p_open, now())
  on conflict (id) do update
    set open = excluded.open,
        changed_at = case when s.open is distinct from excluded.open then now() else s.changed_at end;
  return p_open;
end;
$$;

-- Whether verification is open, for the website (anyone may ask; it says
-- nothing else).
create or replace function public.verification_is_open()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.verification_open();
$$;

revoke all on function private.verification_missing() from public, anon, authenticated;
revoke all on function public.set_verification_open(boolean) from public, anon, authenticated;
grant execute on function public.set_verification_open(boolean) to service_role;
revoke all on function public.verification_is_open() from public, anon, authenticated;
grant execute on function public.verification_is_open() to anon, authenticated;

notify pgrst, 'reload schema';
