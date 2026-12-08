-- ID files reach a moderator only once a private person's request has them.
--
-- Until now a look (mod_open_document) needed only a waiting request, of any
-- kind, with whatever was in the folder:
--   * someone who uploaded an ID photo and a selfie and then asked to be
--     verified as a company left those files where the moderator page listed
--     them, a moderator could open them, and they were kept for 30 days (the
--     one-day rule for unsent files needed no waiting request at all);
--   * after a verified person renamed themselves, each new file could be
--     opened as soon as it went up, though the screen says a moderator sees
--     them once the ID photo and the selfie are both there;
--   * a look stayed good for 5 minutes even if the request it was made for
--     was decided and a new one sent in the meantime.
-- Now:
--   * mod_open_document refuses (hint no_documents) unless the waiting request
--     is a private person's and the folder holds both the ID photo and the
--     selfie, and the queue lists files only then;
--   * private.moderator_may_open lets a look count only under the same
--     conditions and only for the request that was waiting when it was made;
--     a decision opens the folder (to delete what it covered) only for a
--     person's request;
--   * files in the folder of someone whose waiting request is a company's are
--     due a day after the upload, like any file never sent;
--   * a moderator can't put a file into their own folder for 15 minutes after
--     a look or a decision, so a Storage copy can't move someone's file there.
--     That doesn't stop a moderator saving what they were shown; it only closes
--     the route through Storage itself.
--
-- Additive: no table or column changes, and every function keeps its
-- signature and grants. The 1.0 and 1.1 apps never use Storage or these
-- functions.

-- -----------------------------------------------------------------------------
-- 1. When a request's ID files may be looked at
-- -----------------------------------------------------------------------------

-- Whether p's waiting request is a private person's and the folder holds both
-- the ID photo and the selfie.
create or replace function private.id_documents_sent(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.employer_verifications v
                  where v.user_id = p and v.state = 'pending' and v.kind = 'person')
         and private.has_id_document(p, 'document')
         and private.has_id_document(p, 'selfie');
$$;

revoke all on function private.id_documents_sent(uuid) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. The Storage check
-- -----------------------------------------------------------------------------

-- As in 20261214000400_moderator_document_window.sql, with these conditions:
-- a look counts only while id_documents_sent holds and only if it was made
-- after the waiting request was sent (or, after a rename, after the rename);
-- a decision counts only for a private person's request.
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
             and ml.created_at > now() - interval '5 minutes'
             and ml.created_at >= v_req.requested_at)
            or (ml.action = 'verification'
                and ml.created_at > now() - interval '15 minutes'
                and p_uploaded_at <= ml.created_at)));
end;
$$;

-- -----------------------------------------------------------------------------
-- 3. What a moderator calls
-- -----------------------------------------------------------------------------

-- As in 20261214000200_verification_decisions.sql; `documents` is empty unless
-- id_documents_sent holds.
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
           where o.bucket_id = 'id-documents' and split_part(o.name, '/', 1) = v.user_id::text
             and private.id_documents_sent(v.user_id)) docs),
      '[]'::jsonb),
    'overdue_documents', (select count(*) from private.id_documents_due() due
                           where due.due_at < now() - interval '24 hours'));
end;
$$;

-- As in 20261214000200_verification_decisions.sql, and refused with hint
-- no_documents unless id_documents_sent holds.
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
  if not private.id_documents_sent(p_user) then
    raise exception 'this request has no ID photo and selfie to look at' using errcode = '42501', hint = 'no_documents';
  end if;
  insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision)
  values (v_me, 'view', 'verification', p_user, 'opened');
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. Files left behind by a company's request
-- -----------------------------------------------------------------------------

-- As in 20261214000200_verification_decisions.sql, except that a waiting
-- company request no longer keeps files: they are due a day after the upload.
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
           case when p.id is not null and (v.state is distinct from 'pending' or v.kind = 'company')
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
-- 5. No uploads by a moderator right after a look
-- -----------------------------------------------------------------------------

create index if not exists moderation_log_moderator_idx on public.moderation_log (moderator_id, created_at);

-- As in 20261214000100_verification.sql, and refused for 15 minutes after the
-- caller, as a moderator, looked at or decided on someone's request.
create or replace function private.can_upload_id(p uuid)
returns boolean
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  if p is null or p is distinct from auth.uid() then return false; end if;
  if not exists (select 1 from public.profiles pr where pr.id = p and pr.role = 'employer') then
    return false;
  end if;
  if not private.id_folder_open(p) then return false; end if;
  if exists (select 1 from public.moderation_log ml
              where ml.moderator_id = p and ml.target_kind = 'verification'
                and ml.action in ('view', 'verification')
                and ml.created_at > now() - interval '15 minutes') then
    return false;
  end if;
  if (select count(*) from storage.objects o
       where o.bucket_id = 'id-documents' and split_part(o.name, '/', 1) = p::text) >= 3 then
    return false;
  end if;
  return not private.rate_limit_reached('id_upload');
end;
$$;

notify pgrst, 'reload schema';
