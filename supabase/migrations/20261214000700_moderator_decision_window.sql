-- A decision opens a folder only until the next request or rename.
--
-- Until now a moderator's decision opened the files uploaded before it for 15
-- minutes, whatever came next. A decision on a company's request never sends
-- any file, yet when the employer sent a person's request within those 15
-- minutes (the row keeps decided_at and switches kind to 'person'), the old
-- decision let that moderator list and sign the employer's ID files that were
-- uploaded before it and never sent.
-- Now a decision opens the folder only while the request it decided is still
-- the current one: the request must be no newer than the decision. The
-- moderator page deletes the files right after it decides, so that still
-- works; a new request or a rename (both set requested_at) closes it.
--
-- create or replace keeps the function's rights from
-- 20261214000400_moderator_document_window.sql.
--
-- A correction to 20261214000600_id_documents_never_reused.sql, whose notes
-- say the clean-up finds pg_net "even if http_delete is overloaded": its check
-- finds net.http_delete by name whatever other functions share that name, but
-- the call itself (by parameter name, or with 4 arguments in order) fails as
-- "not unique" next to an http_delete that shares pg_net's defaulted
-- parameters. No pg_net release ships such a pair; nothing changes here.

-- As in 20261214000600_id_documents_never_reused.sql, with the decision held
-- to the request it decided.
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
                and p_uploaded_at <= ml.created_at
                and v_req.requested_at <= ml.created_at)));
end;
$$;
