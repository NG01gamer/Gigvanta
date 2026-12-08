-- Employer verification, part two: moderators decide, the employer is told,
-- and the ID files go once they aren't needed.
--
-- Decide first, delete second. A moderator's decision is recorded before any
-- file is deleted, so a refused or failed decision never leaves a waiting
-- request without its documents. The moderator page then deletes the files
-- through the Storage API (a SQL delete on storage.objects would leave the
-- file itself behind) and records that they are gone. Whatever is left over
-- is deleted by a daily job that runs inside the database (pg_cron, with
-- pg_net calling the Storage API) using a service key kept in Supabase Vault,
-- so it doesn't depend on GitHub. supabase/tools/purge_id_documents.py does
-- the same from outside, as a backup.
--
-- Additive only:
--   * new functions for moderators (mod_verification_queue, mod_open_document,
--     mod_decide_verification, mod_documents_deleted) and for the service key
--     (verification_expire_stale, verification_documents_to_purge);
--   * private helpers for the clean-up, and a daily pg_cron job when pg_cron
--     is there (the migration never fails without it);
--   * export_my_data gains a `verification` key;
--   * a new notification kind, `verification`, without a link. The 1.0 and
--     1.1 apps store and show unknown kinds with the server's title and body.
-- delete_my_account is unchanged: storage.objects has no foreign key to
-- auth.users, so an account with files waiting can still be deleted, and the
-- clean-up removes the files within a day.

-- -----------------------------------------------------------------------------
-- 1. Which ID files must go, and when
-- -----------------------------------------------------------------------------

-- Every file in id-documents that must be deleted, with when it became due:
--   * the folder's user has a decision (verified or rejected) and the file was
--     there before it: due at the decision;
--   * the folder's user has no waiting request: due a day after the upload
--     (files go up before the request is sent, so a fresh upload stays);
--   * the folder's user no longer exists: due a day after the upload, or at
--     the account's deletion if that was later;
--   * any file: due 30 days after the upload.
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
           case when v.state in ('verified', 'rejected') and v.decided_at is not null
                     and o.created_at < v.decided_at
                then v.decided_at end,
           case when p.id is not null and v.state is distinct from 'pending'
                then o.created_at + interval '24 hours' end,
           case when p.id is null
                then greatest(o.created_at + interval '24 hours', coalesce(da.deleted_at, o.created_at)) end,
           o.created_at + interval '30 days') as due_at
    from o
    left join public.profiles p on p.id = o.uid
    left join public.employer_verifications v on v.user_id = o.uid
    left join private.deleted_accounts da on da.account_id = o.uid;
$$;

-- Whether files the decision covered (uploaded before it) are still there.
create or replace function private.decided_documents_remain(p_user uuid, p_decided_at timestamptz)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from storage.objects o
                  where o.bucket_id = 'id-documents'
                    and split_part(o.name, '/', 1) = p_user::text
                    and (p_decided_at is null or coalesce(o.created_at, o.updated_at) < p_decided_at));
$$;

-- -----------------------------------------------------------------------------
-- 2. What a moderator calls
-- -----------------------------------------------------------------------------

-- The waiting requests (not the caller's own), oldest first, and how many ID
-- files are more than a day past their deletion date. If that number isn't
-- 0, the daily clean-up isn't running.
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
          select coalesce(jsonb_agg(o.name order by o.name), '[]'::jsonb) as names
            from storage.objects o
           where o.bucket_id = 'id-documents' and split_part(o.name, '/', 1) = v.user_id::text) docs),
      '[]'::jsonb),
    'overdue_documents', (select count(*) from private.id_documents_due() due
                           where due.due_at < now() - interval '24 hours'));
end;
$$;

-- Records that the caller is about to open someone's ID files. The moderator
-- page calls it each time, before asking Storage for links: Storage makes the
-- links itself, so this is the only record of who looked.
create or replace function public.mod_open_document(p_user uuid)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me uuid := auth.uid();
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_user is null or p_user = v_me then
    raise exception 'moderators can''t look at their own verification' using errcode = '42501', hint = 'own_case';
  end if;
  if not exists (select 1 from public.employer_verifications v where v.user_id = p_user and v.state = 'pending') then
    raise exception 'this request isn''t waiting for a decision' using errcode = '42501', hint = 'not_pending';
  end if;
  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision)
  values (v_me, 'view', 'verification', p_user, 'opened');
end;
$$;

-- A moderator's decision on a waiting request: 'verify' or 'reject'. Returns
-- the new state. Refusals (42501 with a hint): not_moderator; own_case;
-- not_pending (no waiting request); reason_needed (a rejection without a
-- reason of 1 to 500 characters, or a person approved without the legal name
-- as checked and the confirmation that they're 18 or over); name_mismatch
-- (that name isn't the account's full name: the badge stands next to it);
-- documents_missing (a person's folder lacks the ID photo or the selfie).
-- The files are deleted after this, by the moderator page or the clean-up.
create or replace function public.mod_decide_verification(p_user uuid, p_decision text, p_reason text default null,
                                                          p_legal_name text default null,
                                                          p_adult_confirmed boolean default false)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_row    public.employer_verifications;
  v_reason text := nullif(btrim(p_reason), '');
  v_legal  text := nullif(regexp_replace(btrim(p_legal_name), '\s+', ' ', 'g'), '');
  v_full   text;
  v_badge  text;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_user is null or p_user = v_me then
    raise exception 'moderators can''t decide their own verification' using errcode = '42501', hint = 'own_case';
  end if;
  if p_decision is null or p_decision not in ('verify', 'reject') then
    raise exception 'decision must be verify or reject' using errcode = '22023';
  end if;

  select * into v_row from public.employer_verifications v where v.user_id = p_user for update;
  if not found or v_row.state <> 'pending' then
    raise exception 'this request isn''t waiting for a decision' using errcode = '42501', hint = 'not_pending';
  end if;

  if p_decision = 'reject' then
    if v_reason is null or char_length(v_reason) > 500 then
      raise exception 'write a reason the employer will see' using errcode = '42501', hint = 'reason_needed';
    end if;
    update public.employer_verifications v
       set state = 'rejected', rejected_by = 'moderator', reject_reason = v_reason, adult_confirmed = false,
           name_changed_from = null, decided_at = now(), decided_by = v_me, documents_deleted_at = null
     where v.user_id = p_user;
    perform private.clear_verification_badge(p_user);
    perform private.notify(p_user, 'verification', 'Verification not approved', v_reason, null::uuid, null::uuid);
  else
    if v_row.kind = 'person' then
      if not coalesce(p_adult_confirmed, false) or v_legal is null or char_length(v_legal) not between 2 and 100 then
        raise exception 'confirm the person is 18 or over and enter their legal name as checked'
          using errcode = '42501', hint = 'reason_needed';
      end if;
      select d.full_name into v_full from public.private_details d where d.user_id = p_user;
      if private.norm_name(v_legal) is distinct from private.norm_name(v_full) then
        raise exception 'the legal name must match the name on the account'
          using errcode = '42501', hint = 'name_mismatch';
      end if;
      if not (private.has_id_document(p_user, 'document') and private.has_id_document(p_user, 'selfie')) then
        raise exception 'the photo of the ID or the selfie is missing' using errcode = '42501', hint = 'documents_missing';
      end if;
    end if;
    update public.employer_verifications v
       set state = 'verified', rejected_by = null, reject_reason = null,
           legal_name = case when v.kind = 'person' then v_legal else v.legal_name end,
           adult_confirmed = (v.kind = 'person'),
           name_changed_from = null, decided_at = now(), decided_by = v_me, documents_deleted_at = null
     where v.user_id = p_user;
    perform set_config('gigvanta.verification_write', 'on', true);
    update public.profiles p
       set verification = v_row.kind,
           verified_company_name = case when v_row.kind = 'company' then v_row.company_name end
     where p.id = p_user;
    perform set_config('gigvanta.verification_write', 'off', true);
    v_badge := case v_row.kind when 'company' then 'Verified company' else 'Verified person' end;
    perform private.notify(p_user, 'verification', 'Verification approved',
                           'Your account now shows the "' || v_badge || '" badge.', null::uuid, null::uuid);
  end if;

  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note)
  values (v_me, 'verification', 'verification', p_user, p_decision,
          case when p_decision = 'reject' then v_reason end);
  return case p_decision when 'verify' then 'verified' else 'rejected' end;
end;
$$;

-- Records that the files a decision covered are gone. The moderator page
-- calls it after deleting them through Storage. Refuses with hint
-- documents_remain while any are left; does nothing for a request that
-- isn't decided.
create or replace function public.mod_documents_deleted(p_user uuid)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me  uuid := auth.uid();
  v_row public.employer_verifications;
begin
  if not private.is_moderator(v_me) then
    raise exception 'only Gigvanta moderators can do this' using errcode = '42501', hint = 'not_moderator';
  end if;
  if p_user is null or p_user = v_me then
    raise exception 'moderators can''t decide their own verification' using errcode = '42501', hint = 'own_case';
  end if;
  select * into v_row from public.employer_verifications v where v.user_id = p_user;
  if not found or v_row.state not in ('verified', 'rejected') or v_row.decided_at is null then
    return;
  end if;
  if private.decided_documents_remain(p_user, v_row.decided_at) then
    raise exception 'some ID files are still there' using errcode = '42501', hint = 'documents_remain';
  end if;
  update public.employer_verifications v
     set documents_deleted_at = now()
   where v.user_id = p_user and v.documents_deleted_at is null;
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. The daily clean-up
-- -----------------------------------------------------------------------------

-- Pure SQL: requests nobody decided within 30 days are closed (the employer
-- is told), and decided requests whose files are all gone get
-- documents_deleted_at. Returns {"expired": n, "marked": n}.
create or replace function private.verification_housekeeping()
returns jsonb
language plpgsql volatile
set search_path = ''
as $$
declare
  v_user    uuid;
  v_expired int := 0;
  v_marked  int;
begin
  for v_user in
    update public.employer_verifications v
       set state = 'rejected', rejected_by = 'expired', reject_reason = null, adult_confirmed = false,
           decided_at = now(), decided_by = null, documents_deleted_at = null
     where v.state = 'pending' and v.requested_at < now() - interval '30 days'
    returning v.user_id
  loop
    perform private.clear_verification_badge(v_user);
    perform private.notify(v_user, 'verification', 'Verification request expired',
                           'Nobody reviewed your documents within 30 days, so we deleted them. You can ask again.',
                           null::uuid, null::uuid);
    v_expired := v_expired + 1;
  end loop;

  update public.employer_verifications v
     set documents_deleted_at = now()
   where v.state in ('verified', 'rejected') and v.decided_at is not null and v.documents_deleted_at is null
     and not private.decided_documents_remain(v.user_id, v.decided_at);
  get diagnostics v_marked = row_count;

  return jsonb_build_object('expired', v_expired, 'marked', v_marked);
end;
$$;

-- A path for a URL: every byte but letters, digits, '/', '.', '_', '~' and
-- '-' percent-encoded.
create or replace function private.url_path_encode(p text)
returns text
language sql immutable
set search_path = ''
as $$
  select coalesce(string_agg(case when chr(b) ~ '^[A-Za-z0-9/._~-]$' then chr(b)
                                  else '%' || upper(lpad(to_hex(b), 2, '0')) end, '' order by i), '')
    from (select i, get_byte(convert_to(p, 'UTF8'), i) as b
            from generate_series(0, octet_length(convert_to(p, 'UTF8')) - 1) i) s;
$$;

-- Asks Storage to delete up to 500 due files, one pg_net request each, with
-- the service key and the Storage URL kept in Vault (secrets
-- gigvanta_service_key and gigvanta_storage_url, e.g.
-- https://<project>.supabase.co/storage/v1). Returns how many requests were
-- queued; pg_net sends them after the transaction commits. Without pg_net or
-- either secret it deletes nothing, says what is missing in a notice and
-- returns 0.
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
  if to_regproc('net.http_delete') is null then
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

-- For the backup script (service key): the housekeeping above; returns how
-- many requests expired.
create or replace function public.verification_expire_stale()
returns int
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  return (private.verification_housekeeping() ->> 'expired')::int;
end;
$$;

-- For the backup script (service key): the names of the files due now.
create or replace function public.verification_documents_to_purge()
returns setof text
language sql stable security definer
set search_path = ''
as $$
  select due.name from private.id_documents_due() due
   where due.due_at <= now()
   order by due.due_at, due.name;
$$;

-- -----------------------------------------------------------------------------
-- 4. The data export: the own verification row, without the moderator
-- -----------------------------------------------------------------------------

-- As in 20261211010001_account_self_service.sql, with `verification`.
create or replace function public.export_my_data()
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'sign in first' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'format', 'gigvanta-export-1',
    'exported_at', now(),
    'account', (select jsonb_build_object('id', u.id, 'email', u.email, 'new_email', nullif(u.email_change, ''),
                                          'created_at', u.created_at, 'last_sign_in_at', u.last_sign_in_at)
                  from auth.users u where u.id = v_uid),
    'profile', (select to_jsonb(p) from public.profiles p where p.id = v_uid),
    'private_details', (select to_jsonb(d) from public.private_details d where d.user_id = v_uid),
    'jobs', coalesce((select jsonb_agg(to_jsonb(j) order by j.created_at)
                        from public.jobs j where j.employer_id = v_uid), '[]'),
    'applications', coalesce((select jsonb_agg(to_jsonb(a) order by a.created_at)
                                from public.applications a where a.worker_id = v_uid), '[]'),
    'conversations', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.conversations c where v_uid in (c.user_a, c.user_b)), '[]'),
    'messages', coalesce((select jsonb_agg(to_jsonb(m) order by m.created_at)
                            from public.messages m
                            join public.conversations c on c.id = m.conversation_id
                           where v_uid in (c.user_a, c.user_b)), '[]'),
    'reviews_written', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                   from public.reviews r where r.reviewer_id = v_uid), '[]'),
    'reviews_received', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                                    from public.reviews r where r.target_id = v_uid), '[]'),
    'transactions', coalesce((select jsonb_agg(to_jsonb(t) order by t.created_at)
                                from public.transactions t
                                join public.applications a on a.id = t.application_id
                                join public.jobs j on j.id = a.job_id
                               where v_uid in (a.worker_id, j.employer_id)), '[]'),
    'saved_jobs', coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at)
                              from public.saved_jobs s where s.user_id = v_uid), '[]'),
    'blocked_users', coalesce((select jsonb_agg(to_jsonb(b) order by b.created_at)
                                 from public.blocked_users b where b.blocker_id = v_uid), '[]'),
    'reports', coalesce((select jsonb_agg(to_jsonb(r) order by r.created_at)
                           from public.reports r where r.reporter_id = v_uid), '[]'),
    'posts', coalesce((select jsonb_agg(to_jsonb(p) order by p.created_at)
                         from public.posts p where p.author_id = v_uid), '[]'),
    'post_comments', coalesce((select jsonb_agg(to_jsonb(c) order by c.created_at)
                                 from public.post_comments c where c.author_id = v_uid), '[]'),
    'post_likes', coalesce((select jsonb_agg(to_jsonb(l) order by l.created_at)
                              from public.post_likes l where l.user_id = v_uid), '[]'),
    'notifications', coalesce((select jsonb_agg(to_jsonb(n) order by n.created_at)
                                 from public.notifications n where n.user_id = v_uid), '[]'),
    -- The deciding moderator stays private, as on the row itself.
    'verification', (select to_jsonb(v) - 'decided_by'
                       from public.employer_verifications v where v.user_id = v_uid));
end;
$$;

revoke all on function public.export_my_data() from public, anon, authenticated;
grant execute on function public.export_my_data() to authenticated;

-- -----------------------------------------------------------------------------
-- 5. Grants, written out
-- -----------------------------------------------------------------------------

revoke all on function public.mod_verification_queue(), public.mod_open_document(uuid),
  public.mod_decide_verification(uuid, text, text, text, boolean), public.mod_documents_deleted(uuid)
  from public, anon, authenticated;
grant execute on function public.mod_verification_queue(), public.mod_open_document(uuid),
  public.mod_decide_verification(uuid, text, text, text, boolean), public.mod_documents_deleted(uuid)
  to authenticated;

revoke all on function public.verification_expire_stale(), public.verification_documents_to_purge()
  from public, anon, authenticated;
grant execute on function public.verification_expire_stale(), public.verification_documents_to_purge()
  to service_role;

revoke all on function private.id_documents_due(), private.verification_housekeeping(),
  private.purge_id_documents_http(), private.decided_documents_remain(uuid, timestamptz),
  private.url_path_encode(text)
  from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 6. pg_net and the daily job, only where they can work
-- -----------------------------------------------------------------------------

-- Neither may stop this migration: production applies it on every push to
-- main. Without them the backup script (supabase/tools/purge_id_documents.py)
-- does the work; supabase/README.md says how to schedule the job later.
do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_net')
     and coalesce(current_setting('shared_preload_libraries', true), '') like '%pg_net%' then
    create extension if not exists pg_net with schema extensions;
  else
    raise notice 'pg_net is not available; run supabase/tools/purge_id_documents.py instead';
  end if;
exception when others then
  raise notice 'pg_net not enabled: %', sqlerrm;
end $$;

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron')
     and coalesce(current_setting('shared_preload_libraries', true), '') like '%pg_cron%' then
    create extension if not exists pg_cron with schema pg_catalog;
    perform cron.schedule('gigvanta-id-documents', '17 3 * * *',
      'select private.verification_housekeeping(); select private.purge_id_documents_http();');
  else
    raise notice 'pg_cron is not available; run supabase/tools/purge_id_documents.py instead';
  end if;
exception when others then
  raise notice 'pg_cron job not scheduled: %', sqlerrm;
end $$;

notify pgrst, 'reload schema';
