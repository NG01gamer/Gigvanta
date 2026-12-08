-- ID files: names that are never used twice, every upload route checked, and
-- files a decision covered never sent again.
--
-- Until now:
--   * a file's name was <user id>/<slot>.<ext>, so a new upload reused the
--     name of an earlier one. A signed download link is tied only to the name
--     and lasts as long as the moderator asked, so a link made during a look
--     read every later file in that slot, sent or not, even after the
--     moderator was removed;
--   * the checks for an upload (own folder, open folder, at most 3 files, 10
--     uploads a day, a moderator's 15-minute block) lived only in the insert
--     policy. Storage checks that policy when a signed upload URL is made,
--     not when it is used two hours later, so a URL made while the folder
--     was open added files after the request was sent;
--   * after a decision, files the moderator page hadn't deleted yet still
--     counted: a rename, or a new request after a rejection, sent them again
--     and kept them for 30 days, and a moderator could approve the re-check
--     with the old ID photo;
--   * after a rename, a lone file (the ID photo without the selfie) was kept
--     for 30 days though no moderator could reach it;
--   * a moderator's own uploads were blocked for 15 minutes after any
--     decision, a company's too, with a generic refusal.
-- Now:
--   * every file goes up as <user id>/<slot>-<32 hex digits>.<ext>; the
--     website picks a new random part for each upload, still one file per
--     slot. Once a file is deleted its links answer 404 for good;
--   * a BEFORE INSERT trigger on storage.objects runs the checks on every
--     upload route (plain, signed URL, resumable, copy), with the file's
--     owner as the uploader, and refuses with a message that starts with a
--     code: not_owner, bad_name, not_employer, folder_closed, moderator_block,
--     slot_taken, too_many_files or rate_limit;
--   * a request is decided with the files uploaded after the last decision
--     only. Older ones are due at that decision, stay out of the moderator's
--     queue and the uploader's own listing, and a new request keeps
--     decided_at (the last decision) instead of clearing it;
--   * during the re-check after a rename, files are due a day after the
--     upload until the ID photo and the selfie are both there;
--   * the moderator's upload block follows a look or a decision on a private
--     person's request only;
--   * the clean-up finds pg_net by name even if http_delete is overloaded, and
--     pg_net and the daily job are set up again where the earlier migration
--     couldn't read shared_preload_libraries.
--
-- Additive: no table or column changes; every existing function keeps its
-- signature and grants. Storage triggers are created with
-- `create or replace trigger`, never dropped: on the hosted project postgres
-- doesn't own storage.objects. The 1.0 and 1.1 apps never use Storage or
-- these functions.

set local lock_timeout = '5s';

-- -----------------------------------------------------------------------------
-- 1. Names, and which files count
-- -----------------------------------------------------------------------------

-- The slot of a stored path, <user id>/<slot>-<32 hex digits>.<jpg|png|pdf>,
-- or null for any other path.
create or replace function private.id_document_slot(p_name text)
returns text
language sql immutable
set search_path = ''
as $$
  select (regexp_match(p_name, '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/'
                               '(document|document-back|selfie)-[0-9a-f]{32}\.(jpg|png|pdf)$'))[1];
$$;

-- Whether a file uploaded into p's folder at p_uploaded_at counts for the
-- current request (or the next one): it went up after the last decision.
-- Files from before it were covered by that decision and only wait to be
-- deleted.
create or replace function private.id_document_current(p uuid, p_uploaded_at timestamptz)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null and coalesce(p_uploaded_at, now()) >= coalesce(
    (select v.decided_at from public.employer_verifications v where v.user_id = p), '-infinity'::timestamptz);
$$;

-- The files in p's folder that count, with their slots.
create or replace function private.current_id_documents(p uuid)
returns table (name text, slot text)
language sql stable security definer
set search_path = ''
as $$
  select o.name, private.id_document_slot(o.name)
    from storage.objects o
   where o.bucket_id = 'id-documents'
     and split_part(o.name, '/', 1) = p::text
     and private.id_document_slot(o.name) is not null
     and private.id_document_current(p, coalesce(o.created_at, o.updated_at));
$$;

-- As in 20261214000100_verification.sql, counting only the files that count.
create or replace function private.has_id_document(p uuid, p_slot text)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from private.current_id_documents(p) d where d.slot = p_slot);
$$;

-- -----------------------------------------------------------------------------
-- 2. One check for every upload
-- -----------------------------------------------------------------------------

-- Why p may not put the file p_name (a stored path; null: any file) into
-- their own folder now, or null when they may.
create or replace function private.id_upload_refusal(p uuid, p_name text)
returns text
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_new boolean;
  v_lim record;
begin
  if p is null then return 'not_owner'; end if;
  if p_name is not null
     and (split_part(p_name, '/', 1) <> p::text or private.id_document_slot(p_name) is null) then
    return 'bad_name';
  end if;
  if not exists (select 1 from public.profiles pr where pr.id = p and pr.role = 'employer') then
    return 'not_employer';
  end if;
  if not private.id_folder_open(p) then return 'folder_closed'; end if;
  -- A moderator who just looked at, or decided on, a private person's request
  -- may reach those files for a while; their own folder stays shut meanwhile,
  -- so a Storage copy can't move a file there.
  if exists (select 1 from public.moderation_log ml
              where ml.moderator_id = p and ml.target_kind = 'verification'
                and ml.created_at > now() - interval '15 minutes'
                and (ml.action = 'view'
                     or (ml.action = 'verification'
                         and exists (select 1 from public.employer_verifications v
                                      where v.user_id = ml.target_id and v.kind = 'person')))) then
    return 'moderator_block';
  end if;
  if p_name is not null
     and exists (select 1 from private.current_id_documents(p) d where d.slot = private.id_document_slot(p_name)) then
    return 'slot_taken';
  end if;
  if (select count(*) from private.current_id_documents(p)) >= 3 then return 'too_many_files'; end if;
  -- The id_upload limit, as private.rate_limit_reached counts it, for p.
  select coalesce(pr.created_at > now() - interval '1 day', true) into v_new from public.profiles pr where pr.id = p;
  for v_lim in select * from private.rate_limits l where l.kind = 'id_upload' loop
    if (select count(*) from private.rate_events e
         where e.user_id = p and e.kind = 'id_upload' and e.at > clock_timestamp() - v_lim.per)
       >= (case when coalesce(v_new, true) then v_lim.new_account else v_lim.established end) then
      return 'rate_limit';
    end if;
  end loop;
  return null;
end;
$$;

-- As in 20261214000500_id_documents_only_when_sent.sql, through the check
-- above (the insert policy calls it).
create or replace function private.can_upload_id(p uuid)
returns boolean
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  if p is null or p is distinct from auth.uid() then return false; end if;
  return private.id_upload_refusal(p, null) is null;
end;
$$;

-- Refuses an ID file that may not go up, on every route into the bucket:
-- Storage writes the row as its own role after checking the policy, and for
-- a signed upload URL it checked the policy only when the URL was made. The
-- uploader is the row's owner (the signed-in user, or whoever made the URL).
create or replace function private.id_documents_check_upload()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_row    jsonb := to_jsonb(new);
  v_owner  text := coalesce(v_row ->> 'owner_id', v_row ->> 'owner');
  v_folder text := split_part(new.name, '/', 1);
  v_why    text;
begin
  -- Delete markers (buckets with versioning only) are not uploads.
  if coalesce((v_row ->> 'is_delete_marker')::boolean, false) then
    return new;
  end if;
  if v_owner is null or v_owner <> v_folder
     or v_folder !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_why := 'not_owner';
  else
    -- One upload at a time per folder, so two can't both take the last place.
    perform pg_advisory_xact_lock(hashtextextended(v_folder || ':id-upload', 0));
    v_why := private.id_upload_refusal(v_folder::uuid, new.name);
  end if;
  if v_why is not null then
    raise exception '%', v_why || ': ' || case v_why
        when 'not_owner' then 'ID files go into their uploader''s own folder only'
        when 'bad_name' then 'name the file <user id>/<document|document-back|selfie>-<32 hex digits>.<jpg|png|pdf>'
        when 'not_employer' then 'only employers upload ID files'
        when 'folder_closed' then 'the files are waiting for a moderator and can''t change now'
        when 'moderator_block' then 'moderators can''t upload their own ID files for 15 minutes after opening '
                                    'or deciding on a private person''s request'
        when 'slot_taken' then 'that slot already holds a file; remove it first'
        when 'too_many_files' then 'there are 3 files already'
        else 'that''s 10 uploads today; try again tomorrow' end
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create or replace trigger id_documents_check_upload before insert on storage.objects
  for each row when (new.bucket_id = 'id-documents')
  execute function private.id_documents_check_upload();

-- -----------------------------------------------------------------------------
-- 3. The policies
-- -----------------------------------------------------------------------------

drop policy if exists id_docs_insert_own on storage.objects;
create policy id_docs_insert_own on storage.objects
  for insert to authenticated
  with check (bucket_id = 'id-documents'
              and split_part(name, '/', 1) = (select auth.uid())::text
              and private.id_document_slot(name) is not null
              and private.can_upload_id((select auth.uid())));

-- The uploader reads back (and so can remove) their own files that count,
-- while the folder is open.
drop policy if exists id_docs_select_own on storage.objects;
create policy id_docs_select_own on storage.objects
  for select to authenticated
  using (bucket_id = 'id-documents'
         and split_part(name, '/', 1) = (select auth.uid())::text
         and private.id_folder_open((select auth.uid()))
         and private.id_document_current((select auth.uid()), created_at));

drop policy if exists id_docs_delete on storage.objects;
create policy id_docs_delete on storage.objects
  for delete to authenticated
  using (bucket_id = 'id-documents'
         and ((split_part(name, '/', 1) = (select auth.uid())::text
               and private.id_folder_open((select auth.uid()))
               and private.id_document_current((select auth.uid()), created_at))
              or private.moderator_may_open(split_part(name, '/', 1), created_at)));

-- -----------------------------------------------------------------------------
-- 4. What a moderator reaches
-- -----------------------------------------------------------------------------

-- As in 20261214000500_id_documents_only_when_sent.sql; a look reaches only
-- the files that count for the waiting request.
create or replace function private.moderator_may_open(p_folder text, p_uploaded_at timestamptz)
returns boolean
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_folder uuid;
  v_req    public.employer_verifications;
  v_sent   boolean;
begin
  if v_me is null or p_folder is null
     or p_folder !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;
  v_folder := p_folder::uuid;
  if v_folder = v_me or not private.is_moderator(v_me) then
    return false;
  end if;
  select * into v_req from public.employer_verifications v where v.user_id = v_folder;
  if not found or v_req.kind <> 'person' then
    return false;
  end if;
  v_sent := private.id_documents_sent(v_folder);
  return exists (
    select 1
      from public.moderation_log ml
     where ml.moderator_id = v_me
       and ml.target_kind = 'verification'
       and ml.target_id = v_folder
       and ((ml.action = 'view'
             and v_sent
             and private.id_document_current(v_folder, p_uploaded_at)
             and ml.created_at > now() - interval '5 minutes'
             and ml.created_at >= v_req.requested_at)
            or (ml.action = 'verification'
                and ml.created_at > now() - interval '15 minutes'
                and p_uploaded_at <= ml.created_at)));
end;
$$;

-- As in 20261214000500_id_documents_only_when_sent.sql; `documents` lists the
-- files that count.
create or replace function public.mod_verification_queue()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  return jsonb_build_object(
    'requests', coalesce((
      select jsonb_agg(jsonb_build_object(
               'user_id', v.user_id, 'kind', v.kind, 'company_name', v.company_name, 'ico', v.ico,
               'business_email', v.business_email, 'website', v.website, 'legal_name', v.legal_name,
               'name_changed_from', v.name_changed_from, 'requested_at', v.requested_at,
               'display_name', p.display_name, 'full_name', d.full_name, 'birth_year', d.birth_year,
               'created_at', coalesce(u.created_at, p.created_at),
               'documents', docs.names,
               'waiting_for_documents', v.kind = 'person'
                 and not (private.has_id_document(v.user_id, 'document')
                          and private.has_id_document(v.user_id, 'selfie')))
             order by v.requested_at, v.user_id)
        from (select * from public.employer_verifications ev
               where ev.state = 'pending' and ev.user_id <> v_me
               order by ev.requested_at, ev.user_id
               limit 200) v
        join public.profiles p on p.id = v.user_id
        left join public.private_details d on d.user_id = v.user_id
        left join auth.users u on u.id = v.user_id
        cross join lateral (
          select coalesce(jsonb_agg(c.name order by c.name), '[]'::jsonb) as names
            from private.current_id_documents(v.user_id) c
           where private.id_documents_sent(v.user_id)) docs),
      '[]'::jsonb),
    'overdue_documents', (select count(*) from private.id_documents_due() due
                           where due.due_at < now() - interval '24 hours'));
end;
$$;

-- -----------------------------------------------------------------------------
-- 5. When files are due
-- -----------------------------------------------------------------------------

-- As in 20261214000500_id_documents_only_when_sent.sql, except that
--   * a file from before the last decision is due at that decision whatever
--     the state now (a rename or a new request doesn't keep it);
--   * during the re-check after a rename, a file is due a day after the upload
--     until the ID photo and the selfie are both there.
create or replace function private.id_documents_due()
returns table (name text, due_at timestamptz)
language sql stable security definer
set search_path = ''
as $$
  with o as (
    select o.name,
           coalesce(o.created_at, o.updated_at, now()) as created_at,
           case when split_part(o.name, '/', 1) ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                then split_part(o.name, '/', 1)::uuid end as uid
      from storage.objects o
     where o.bucket_id = 'id-documents'
  )
  select o.name,
         least(
           case when v.decided_at is not null and o.created_at < v.decided_at
                then v.decided_at end,
           case when p.id is not null
                     and (v.state is distinct from 'pending' or v.kind = 'company'
                          or (v.name_changed_from is not null and not private.id_documents_sent(o.uid)))
                then o.created_at + interval '24 hours' end,
           case when p.id is null
                then greatest(o.created_at + interval '24 hours', coalesce(da.deleted_at, o.created_at)) end,
           o.created_at + interval '30 days') as due_at
    from o
    left join public.profiles p on p.id = o.uid
    left join public.employer_verifications v on v.user_id = o.uid
    left join private.deleted_accounts da on da.account_id = o.uid;
$$;

-- -----------------------------------------------------------------------------
-- 6. A new request keeps the last decision's time
-- -----------------------------------------------------------------------------

-- As in 20261214000100_verification.sql, except that decided_at and
-- decided_by stay (they now mean the last decision), so the files that
-- decision covered don't count for the new request.
create or replace function public.request_verification(p_kind text, p_company_name text default null,
                                                       p_ico text default null, p_business_email text default null,
                                                       p_website text default null, p_legal_name text default null)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_role   text;
  v_full   text;
  v_birth  int;
  v_cur    public.employer_verifications;
  v_name   text := nullif(btrim(p_company_name), '');
  v_ico    text := nullif(regexp_replace(coalesce(p_ico, ''), '\s+', '', 'g'), '');
  v_email  text := nullif(btrim(p_business_email), '');
  v_web    text := nullif(btrim(p_website), '');
  v_legal  text := nullif(regexp_replace(btrim(p_legal_name), '\s+', ' ', 'g'), '');
  v_had    boolean;
  v_renamed text;
begin
  if v_me is null then
    raise exception 'sign in first' using errcode = '42501', hint = 'not_employer';
  end if;
  select p.role into v_role from public.profiles p where p.id = v_me;
  if v_role is distinct from 'employer' then
    raise exception 'only employer accounts can be verified' using errcode = '42501', hint = 'not_employer';
  end if;
  if p_kind is null or p_kind not in ('company', 'person') then
    raise exception 'kind must be company or person' using errcode = '22023';
  end if;

  if p_kind = 'company' then
    if v_name is null or not private.ico_valid(v_ico) then
      raise exception 'that IČO isn''t valid' using errcode = '42501', hint = 'bad_ico';
    end if;
    v_legal := null;
  else
    v_name := null; v_ico := null; v_email := null; v_web := null;
    select d.full_name, d.birth_year into v_full, v_birth from public.private_details d where d.user_id = v_me;
    v_legal := coalesce(v_legal, regexp_replace(btrim(v_full), '\s+', ' ', 'g'));
    if v_birth is not null and private.prague_year() - v_birth - 1 < 18 then
      raise exception 'you need to be 18 or over to be verified as a private person'
        using errcode = '42501', hint = 'under_18';
    end if;
    if not (private.has_id_document(v_me, 'document') and private.has_id_document(v_me, 'selfie')) then
      raise exception 'upload a photo of your ID and a selfie holding it first'
        using errcode = '42501', hint = 'documents_missing';
    end if;
  end if;

  -- One request at a time per employer.
  perform pg_advisory_xact_lock(hashtextextended(v_me::text || ':verification', 0));
  select * into v_cur from public.employer_verifications v where v.user_id = v_me;
  v_had := found;

  if v_had and v_cur.state in ('pending', 'verified') and v_cur.kind = p_kind
     and v_cur.company_name is not distinct from v_name and v_cur.ico is not distinct from v_ico
     and v_cur.business_email is not distinct from v_email and v_cur.website is not distinct from v_web
     and v_cur.legal_name is not distinct from v_legal then
    return v_cur.state;
  end if;

  perform private.rate_limit('verification');

  -- A renamed person's new check keeps the note of the old name (and with it
  -- the open folder) while it waits.
  if v_had and v_cur.state = 'pending' and v_cur.kind = 'person' and p_kind = 'person' then
    v_renamed := v_cur.name_changed_from;
  end if;

  insert into public.employer_verifications as v
    (user_id, kind, state, company_name, ico, business_email, website, legal_name, requested_at)
  values (v_me, p_kind, 'pending', v_name, v_ico, v_email, v_web, v_legal, now())
  on conflict (user_id) do update
    set kind = excluded.kind, state = 'pending', company_name = excluded.company_name, ico = excluded.ico,
        business_email = excluded.business_email, website = excluded.website,
        legal_name = excluded.legal_name, adult_confirmed = false, reject_reason = null, rejected_by = null,
        name_changed_from = v_renamed, requested_at = now(), documents_deleted_at = null;

  if v_had and v_cur.state = 'verified' then
    perform private.clear_verification_badge(v_me);
  end if;
  return 'pending';
end;
$$;

-- -----------------------------------------------------------------------------
-- 7. The clean-up job
-- -----------------------------------------------------------------------------

-- As in 20261214000200_verification_decisions.sql, except that pg_net is found
-- by name: to_regproc gives null for an overloaded name as well.
create or replace function private.purge_id_documents_http()
returns int
language plpgsql volatile
set search_path = ''
as $$
declare
  v_key  text;
  v_url  text;
  v_name text;
  v_n    int := 0;
begin
  if not exists (select 1 from pg_catalog.pg_proc f join pg_catalog.pg_namespace n on n.oid = f.pronamespace
                  where n.nspname = 'net' and f.proname = 'http_delete') then
    raise notice 'ID documents not deleted: pg_net (net.http_delete) is missing. Enable pg_net, or run supabase/tools/purge_id_documents.py.';
    return 0;
  end if;
  if to_regclass('vault.decrypted_secrets') is null then
    raise notice 'ID documents not deleted: Supabase Vault is missing. Run supabase/tools/purge_id_documents.py instead.';
    return 0;
  end if;
  select s.decrypted_secret into v_key from vault.decrypted_secrets s where s.name = 'gigvanta_service_key';
  select s.decrypted_secret into v_url from vault.decrypted_secrets s where s.name = 'gigvanta_storage_url';
  v_key := nullif(btrim(v_key), '');
  v_url := nullif(rtrim(btrim(v_url), '/'), '');
  if v_key is null or v_url is null then
    raise notice 'ID documents not deleted: a Vault secret is missing (%). See supabase/README.md.',
      concat_ws(', ', case when v_key is null then 'gigvanta_service_key' end,
                      case when v_url is null then 'gigvanta_storage_url' end);
    return 0;
  end if;

  for v_name in
    select due.name from private.id_documents_due() due
     where due.due_at <= now()
     order by due.due_at, due.name
     limit 500
  loop
    perform net.http_delete(
      url := v_url || '/object/id-documents/' || private.url_path_encode(v_name),
      headers := jsonb_build_object('apikey', v_key, 'Authorization', 'Bearer ' || v_key));
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- pg_net and the daily job, again without reading shared_preload_libraries
-- (only a superuser or pg_read_all_settings may): where 20261214000200 could
-- set them up this changes nothing (cron.schedule replaces a job of the same
-- name), and where it couldn't it does now. Neither may stop this migration.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_net') then
    create extension if not exists pg_net with schema extensions;
  else
    raise notice 'pg_net is not available; run supabase/tools/purge_id_documents.py instead';
  end if;
exception when others then
  raise notice 'pg_net not enabled: %', sqlerrm;
end $$;

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron with schema pg_catalog;
    perform cron.schedule('gigvanta-id-documents', '17 3 * * *',
      'select private.verification_housekeeping(); select private.purge_id_documents_http();');
  else
    raise notice 'pg_cron is not available; run supabase/tools/purge_id_documents.py instead';
  end if;
exception when others then
  raise notice 'pg_cron job not scheduled: %', sqlerrm;
end $$;

-- -----------------------------------------------------------------------------
-- 8. Grants, written out
-- -----------------------------------------------------------------------------

revoke all on function private.id_document_slot(text), private.id_document_current(uuid, timestamptz),
  private.current_id_documents(uuid), private.id_upload_refusal(uuid, text),
  private.id_documents_check_upload()
  from public, anon, authenticated;
-- The storage policies call these as the signed-in user.
grant execute on function private.id_document_slot(text), private.id_document_current(uuid, timestamptz)
  to authenticated;

notify pgrst, 'reload schema';
