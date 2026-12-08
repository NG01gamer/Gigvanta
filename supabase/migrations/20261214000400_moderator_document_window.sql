-- Moderators reach someone's ID files only right after a logged look or a
-- decision.
--
-- Until now the Storage policies let any moderator list, sign and delete any
-- folder in id-documents (except their own) at any time, and the look was
-- logged only because the moderator page calls mod_open_document first. Now
-- the database requires it: a moderator reaches a folder only when they
-- themselves have, in moderation_log,
--   * a 'view' row for it from the last 5 minutes while the request is still
--     waiting (mod_open_document writes it, and refuses for anything not
--     waiting), or
--   * a 'verification' row (their decision) from the last 15 minutes, so the
--     moderator page can list and delete the files once it has decided; this
--     covers only files uploaded before that decision.
-- Files uploaded but never sent stay out of every moderator's reach. Nothing
-- here limits how long a signed link lasts once it is made; the moderator page
-- asks for links that last a minute.
--
-- Also:
--   * the 30-day expiry notice no longer says the files are already gone: the
--     clean-up deletes them afterwards;
--   * export_my_data runs with an empty search_path, like every other
--     security-definer function added for verification (its body already
--     names every table with its schema).
--
-- Additive: no table or column changes. The 1.0 and 1.1 apps never use
-- Storage, and the service-key clean-up bypasses row-level security.

-- -----------------------------------------------------------------------------
-- 1. The check
-- -----------------------------------------------------------------------------

-- Whether the signed-in moderator may reach a file in the folder p_folder (a
-- user id) of id-documents now; p_uploaded_at is when that file went up.
create or replace function private.moderator_may_open(p_folder text, p_uploaded_at timestamptz)
returns boolean
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_me     uuid := auth.uid();
  v_folder uuid;
begin
  if v_me is null or p_folder is null
     or p_folder !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;
  v_folder := p_folder::uuid;
  if v_folder = v_me or not private.is_moderator(v_me) then
    return false;
  end if;
  return exists (
    select 1
      from public.moderation_log ml
     where ml.moderator_id = v_me
       and ml.target_kind = 'verification'
       and ml.target_id = v_folder
       and ((ml.action = 'view'
             and ml.created_at > now() - interval '5 minutes'
             and exists (select 1 from public.employer_verifications v
                          where v.user_id = v_folder and v.state = 'pending'))
            or (ml.action = 'verification'
                and ml.created_at > now() - interval '15 minutes'
                and p_uploaded_at <= ml.created_at)));
end;
$$;

revoke all on function private.moderator_may_open(text, timestamptz) from public, anon, authenticated;
-- The storage policies call it as the signed-in user.
grant execute on function private.moderator_may_open(text, timestamptz) to authenticated;

-- -----------------------------------------------------------------------------
-- 2. The policies
-- -----------------------------------------------------------------------------

drop policy if exists id_docs_select_moderator on storage.objects;
create policy id_docs_select_moderator on storage.objects
  for select to authenticated
  using (bucket_id = 'id-documents'
         and private.moderator_may_open(split_part(name, '/', 1), created_at));

drop policy if exists id_docs_delete on storage.objects;
create policy id_docs_delete on storage.objects
  for delete to authenticated
  using (bucket_id = 'id-documents'
         and ((split_part(name, '/', 1) = (select auth.uid())::text
               and private.id_folder_open((select auth.uid())))
              or private.moderator_may_open(split_part(name, '/', 1), created_at)));

-- -----------------------------------------------------------------------------
-- 3. The expiry notice
-- -----------------------------------------------------------------------------

-- As in 20261214000200_verification_decisions.sql, with the new notice text.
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
                           'Nobody reviewed your request within 30 days, so it was closed and your documents '
                           'will be deleted. You can ask again.',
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

-- -----------------------------------------------------------------------------
-- 4. The export
-- -----------------------------------------------------------------------------

alter function public.export_my_data() set search_path = '';

notify pgrst, 'reload schema';
