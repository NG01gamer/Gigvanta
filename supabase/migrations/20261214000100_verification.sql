-- Employer verification: companies are checked by their IČO, private persons
-- by a photo of their ID and a selfie. An employer asks for a check, reads
-- back where it stands, and once a moderator approves it the account shows a
-- badge. Unverified employers keep reaching everyone, as before; the badge
-- only tells people more.
--
-- Additive only:
--   * a new table, employer_verifications, which the employer reads by naming
--     its columns (the deciding moderator's id stays private);
--   * two nullable columns on profiles, verification and
--     verified_company_name, that only the server writes (a trigger keeps the
--     values when a client sends them, so the 1.0 and 1.1 apps' profile saves
--     go through unchanged);
--   * public_jobs gains employer_verification and employer_company_name at
--     the end, so existing columns keep their positions;
--   * request_verification(), new rate-limit kinds and a private Storage
--     bucket, id-documents, with policies: the uploader manages their own
--     folder until they send it, then only moderators can open it.
-- Moderators decide in a later migration.

-- -----------------------------------------------------------------------------
-- 1. Helpers
-- -----------------------------------------------------------------------------

-- A name as people compare it: lower case, accents kept, runs of spaces
-- folded, ends trimmed.
create or replace function private.norm_name(x text)
returns text
language sql immutable
set search_path = ''
as $$
  select lower(regexp_replace(btrim(x), '\s+', ' ', 'g'));
$$;

-- Whether an IČO (8 digits) passes its check digit: weights 8..2 on the first
-- seven digits, r = sum mod 11, check = 1 when r = 0, 0 when r = 1, else 11 - r.
-- The website checks it the same way.
create or replace function private.ico_valid(p text)
returns boolean
language plpgsql immutable
set search_path = ''
as $$
declare
  v_sum int := 0;
  v_r   int;
begin
  if p is null or p !~ '^\d{8}$' then return false; end if;
  for i in 1..7 loop
    v_sum := v_sum + substr(p, i, 1)::int * (9 - i);
  end loop;
  v_r := v_sum % 11;
  return substr(p, 8, 1)::int = case v_r when 0 then 1 when 1 then 0 else 11 - v_r end;
end;
$$;

-- -----------------------------------------------------------------------------
-- 2. The verification row
-- -----------------------------------------------------------------------------

create table if not exists public.employer_verifications (
  user_id              uuid primary key references public.profiles(id) on delete cascade,
  kind                 text not null check (kind in ('company', 'person')),
  state                text not null default 'unverified'
                         check (state in ('unverified', 'pending', 'verified', 'rejected')),
  company_name         text check (char_length(company_name) between 1 and 200),
  ico                  text check (ico ~ '^\d{8}$'),
  business_email       text check (char_length(business_email) <= 254),
  website              text check (char_length(website) <= 200 and website ~* '^https?://[^\s]+$'),
  legal_name           text check (char_length(legal_name) between 2 and 100),
  adult_confirmed      boolean not null default false,
  reject_reason        text check (char_length(reject_reason) <= 500),
  rejected_by          text check (rejected_by in ('moderator', 'expired')),
  name_changed_from    text,
  requested_at         timestamptz,
  decided_at           timestamptz,
  decided_by           uuid,
  documents_deleted_at timestamptz,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default clock_timestamp()
);

create index if not exists employer_verifications_state_idx
  on public.employer_verifications (state, requested_at);

alter table public.employer_verifications enable row level security;

-- An employer reads their own row; nobody else's. Writes go through the
-- functions in this file and the moderators' functions only.
drop policy if exists employer_verifications_select_own on public.employer_verifications;
create policy employer_verifications_select_own on public.employer_verifications
  for select to authenticated using (user_id = (select auth.uid()));

drop trigger if exists zz_touch_updated_at on public.employer_verifications;
create trigger zz_touch_updated_at before insert or update on public.employer_verifications
  for each row execute function private.touch_updated_at();

-- Every column but decided_by, so an employer can't tell which moderator
-- decided. A client must name its columns: select=* is refused (42501).
revoke all on public.employer_verifications from public, anon, authenticated;
grant select (user_id, kind, state, company_name, ico, business_email, website, legal_name, adult_confirmed,
              reject_reason, rejected_by, name_changed_from, requested_at, decided_at, documents_deleted_at,
              created_at, updated_at)
  on public.employer_verifications to authenticated;
grant all on public.employer_verifications to service_role;

-- -----------------------------------------------------------------------------
-- 3. The public badge on profiles
-- -----------------------------------------------------------------------------

alter table public.profiles add column if not exists verification text
  check (verification in ('company', 'person'));
alter table public.profiles add column if not exists verified_company_name text
  check (char_length(verified_company_name) <= 200);

grant select (verification, verified_company_name) on public.profiles to anon;

-- Only the server sets the badge. A client's value is replaced by the stored
-- one (null on insert), without an error, so an app that saves the whole row
-- keeps working. The server's own functions write it with
-- set_config('gigvanta.verification_write', 'on', true).
create or replace function private.profiles_keep_verification()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if coalesce(current_setting('gigvanta.verification_write', true), '') = 'on'
     and current_user not in ('anon', 'authenticated') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.verification := null;
    new.verified_company_name := null;
  else
    new.verification := old.verification;
    new.verified_company_name := old.verified_company_name;
  end if;
  return new;
end;
$$;

drop trigger if exists profiles_keep_verification on public.profiles;
create trigger profiles_keep_verification before insert or update on public.profiles
  for each row execute function private.profiles_keep_verification();

-- Takes the badge away (the employer is checked again).
create or replace function private.clear_verification_badge(p_user uuid)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  perform set_config('gigvanta.verification_write', 'on', true);
  update public.profiles set verification = null, verified_company_name = null
   where id = p_user and (verification is not null or verified_company_name is not null);
  perform set_config('gigvanta.verification_write', 'off', true);
end;
$$;

-- -----------------------------------------------------------------------------
-- 4. public_jobs: the latest definition, with the badge at the end
-- -----------------------------------------------------------------------------

create or replace view public.public_jobs with (security_invoker = on) as
select j.id,
       j.employer_id,
       p.display_name                  as employer_name,
       p.avatar_color                  as employer_avatar_color,
       r.avg_rating                    as employer_rating,
       coalesce(r.review_count, 0)     as employer_review_count,
       j.title, j.description, j.category, j.location,
       j.payment_type, j.payment, j.duration, j.remote, j.skills, j.min_age,
       j.created_at, j.updated_at,
       j.duration_kind, j.experience_level,
       p.verification                  as employer_verification,
       p.verified_company_name         as employer_company_name
  from public.jobs j
  join public.profiles p on p.id = j.employer_id
  left join lateral (
    select round(avg(rv.rating)::numeric, 2) as avg_rating, count(*)::int as review_count
      from public.reviews rv where rv.target_id = j.employer_id
  ) r on true
 where j.status = 'open' and not j.hidden;

grant select on public.public_jobs to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 5. Rate limits
-- -----------------------------------------------------------------------------

insert into private.rate_limits (kind, per, new_account, established) values
  ('verification', interval '1 day',  3,  3),
  ('id_upload',    interval '1 day', 10, 10)
on conflict (kind, per) do nothing;

-- -----------------------------------------------------------------------------
-- 6. The ID-document folder
-- -----------------------------------------------------------------------------

-- Whether a person may manage (upload, read back, remove) the files in their
-- own folder: before any request, after a decision, and during the new check
-- after a verified person renamed themselves. Not while an ordinary request
-- waits, so what a moderator looks at can't change under them.
create or replace function private.id_folder_open(p uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select p is not null and coalesce((
    select v.state in ('unverified', 'rejected', 'verified')
           or (v.state = 'pending' and v.kind = 'person' and v.name_changed_from is not null)
      from public.employer_verifications v
     where v.user_id = p), true);
$$;

-- Whether the caller may upload one more ID file: an employer, their folder
-- open, fewer than 3 files in it, and room under the id_upload limit.
-- Storage checks the insert policy in a transaction it rolls back and then
-- writes the row as its own role, so the upload is counted by the trigger
-- below, not here.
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
  if (select count(*) from storage.objects o
       where o.bucket_id = 'id-documents' and split_part(o.name, '/', 1) = p::text) >= 3 then
    return false;
  end if;
  return not private.rate_limit_reached('id_upload');
end;
$$;

-- Counts each stored ID file under id_upload for the folder's user.
create or replace function private.id_documents_count_upload()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_folder text := split_part(new.name, '/', 1);
begin
  if v_folder ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    insert into private.rate_events (user_id, kind) values (v_folder::uuid, 'id_upload');
    delete from private.rate_events
     where user_id = v_folder::uuid and at < clock_timestamp() - interval '1 day';
  end if;
  return null;
end;
$$;

drop trigger if exists id_documents_count_upload on storage.objects;
create trigger id_documents_count_upload after insert on storage.objects
  for each row when (new.bucket_id = 'id-documents')
  execute function private.id_documents_count_upload();

-- Whether the folder holds a file for the slot (any of the allowed types).
create or replace function private.has_id_document(p uuid, p_slot text)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from storage.objects o
                  where o.bucket_id = 'id-documents'
                    and o.name ~ ('^' || p::text || '/' || p_slot || '\.(jpg|png|pdf)$'));
$$;

-- -----------------------------------------------------------------------------
-- 7. Asking for a check
-- -----------------------------------------------------------------------------

-- Sends the employer's details for a check and returns the new state.
-- Refusals (42501 with a hint): not_employer, bad_ico (a company without a
-- name or with an IČO that fails the check digit), under_18 (a person whose
-- birth year says under 18), documents_missing (a person without both an ID
-- photo and a selfie in their folder); PT429 rate_limit after 3 requests a
-- day. Sending the same details as the current pending or verified request
-- changes nothing and isn't counted. A verified employer who sends new
-- details loses the badge until a moderator approves them.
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
        name_changed_from = v_renamed, requested_at = now(), decided_at = null, decided_by = null,
        documents_deleted_at = null;

  if v_had and v_cur.state = 'verified' then
    perform private.clear_verification_badge(v_me);
  end if;
  return 'pending';
end;
$$;

-- -----------------------------------------------------------------------------
-- 8. A verified person who changes their name is checked again
-- -----------------------------------------------------------------------------

-- The "Verified person" badge stands next to the account's name, so a new
-- name needs a new look at the ID. Only a real change counts: a full-row save
-- that resends the same name, or a change of case or spacing, doesn't.
create or replace function private.private_details_name_recheck()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.full_name is not distinct from old.full_name then
    return null;
  end if;
  update public.employer_verifications v
     set state = 'pending', name_changed_from = v.legal_name, requested_at = now(),
         documents_deleted_at = null
   where v.user_id = new.user_id and v.state = 'verified' and v.kind = 'person'
     and private.norm_name(new.full_name) is distinct from private.norm_name(v.legal_name);
  if found then
    perform private.clear_verification_badge(new.user_id);
  end if;
  return null;
end;
$$;

drop trigger if exists private_details_name_recheck on public.private_details;
create trigger private_details_name_recheck after update of full_name on public.private_details
  for each row execute function private.private_details_name_recheck();

-- -----------------------------------------------------------------------------
-- 9. The private bucket and who may do what in it
-- -----------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('id-documents', 'id-documents', false, 8388608, '{image/jpeg,image/png,application/pdf}')
on conflict (id) do nothing;

-- Files live in <user id>/<slot>.<jpg|png|pdf>, with the slots document,
-- document-back and selfie. There is no update policy, so no overwriting
-- (x-upsert): a wrong file is removed and uploaded again.
drop policy if exists id_docs_insert_own on storage.objects;
create policy id_docs_insert_own on storage.objects
  for insert to authenticated
  with check (bucket_id = 'id-documents'
              and name ~ ('^' || (select auth.uid())::text || '/(document|document-back|selfie)\.(jpg|png|pdf)$')
              and private.can_upload_id((select auth.uid())));

-- The uploader reads back (and so can remove) their own files while the
-- folder is open. Storage needs a select policy to delete.
drop policy if exists id_docs_select_own on storage.objects;
create policy id_docs_select_own on storage.objects
  for select to authenticated
  using (bucket_id = 'id-documents'
         and split_part(name, '/', 1) = (select auth.uid())::text
         and private.id_folder_open((select auth.uid())));

-- Moderators open anyone's files but their own.
drop policy if exists id_docs_select_moderator on storage.objects;
create policy id_docs_select_moderator on storage.objects
  for select to authenticated
  using (bucket_id = 'id-documents'
         and private.is_moderator((select auth.uid()))
         and split_part(name, '/', 1) <> (select auth.uid())::text);

drop policy if exists id_docs_delete on storage.objects;
create policy id_docs_delete on storage.objects
  for delete to authenticated
  using (bucket_id = 'id-documents'
         and ((split_part(name, '/', 1) = (select auth.uid())::text
               and private.id_folder_open((select auth.uid())))
              or (private.is_moderator((select auth.uid()))
                  and split_part(name, '/', 1) <> (select auth.uid())::text)));

-- -----------------------------------------------------------------------------
-- 10. Grants, written out
-- -----------------------------------------------------------------------------

revoke all on function public.request_verification(text, text, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.request_verification(text, text, text, text, text, text) to authenticated;

revoke all on function private.can_upload_id(uuid), private.id_folder_open(uuid), private.norm_name(text)
  from public, anon, authenticated;
-- The storage policies call these as the signed-in user.
grant execute on function private.can_upload_id(uuid), private.id_folder_open(uuid) to authenticated;

revoke all on function private.ico_valid(text), private.has_id_document(uuid, text),
  private.clear_verification_badge(uuid) from public, anon, authenticated;

-- Trigger functions: nobody calls them directly.
revoke all on function private.profiles_keep_verification(), private.private_details_name_recheck(),
  private.id_documents_count_upload() from public, anon, authenticated;

notify pgrst, 'reload schema';
