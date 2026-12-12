-- People under 18 stay off the public website; employers are adults; the
-- completed jobs on a profile come from the server; ID verification is closed
-- on the server until the owner opens it.
--
--   1. Signed-out visitors (anon: the website without an account) never see
--      the profile of anyone whose birth year says they may be under 18
--      (private.possibly_minor: the oldest or the current birth year), whatever
--      their Private profile setting, and so nothing that hangs on it: their
--      posts and comments (also in public_feed), the reviews by or about them,
--      the jobs of an employer whose year says under 18. The anon policies of
--      those tables find the author's profile with a subquery on profiles, so
--      the one profiles policy covers them all, as for a private profile
--      (20261203000000_content_moderation.sql). Who liked a post
--      (post_likes.user_id) is no longer readable signed out at all; the
--      counts in public_feed stay as they were.
--   2. New workers who may be under 18 start with a private profile
--      (handle_new_user), and so does a worker a birth year change makes
--      possibly under 18 (their own later year, or an operator's correction).
--      A profile switched that way gets a notice saying so and how to change
--      it (kind profile_private, no link, not emailed). Someone already under
--      18 who made their profile public keeps that choice when the year moves
--      again. Workers only: Private profile is their switch (an employer has
--      none to switch back with); an employer whose year says under 18 is off
--      the public website by 1 and publishes nothing by 4.
--   3. Once: every worker who may be under 18 and has a public profile is
--      switched to private, with the same notice. private.minor_privacy_applied
--      records whom the rule has looked at, so running this again switches
--      nobody back who has since chosen a public profile.
--   4. Employers are 18 or over (Czech law): sign-up as an employer needs a
--      birth year that says 18 or over. An employer without a birth year (from
--      before) or whose year says under 18 publishes no job (a new open job, a
--      draft published, a closed job opened again: 403 hint adult_unconfirmed)
--      and starts no chat with anyone under 18 (the same hint), until they
--      confirm a year of 18 or over with rpc/confirm_birth_year (once; an
--      account that has a year can't use it; writing the missing year into
--      private_details directly is refused). Their jobs and chats stay as
--      they are.
--   5. rpc/profile_completed_jobs: the completed jobs on anyone's profile, a
--      number the server counts (row-level security let a stranger count none).
--      Signed out only for a profile the website shows.
--   6. Employer verification is closed on the server until the owner opens it
--      (private.verification_settings, default closed, as the website shows
--      it): request_verification refuses (hint verification_closed) and no ID
--      file goes up (private.id_upload_refusal, which the upload policy and the
--      upload trigger both use, gives uploads_closed). The owner opens it with
--      `select public.set_verification_open(true);` in the SQL editor.
--
-- Redefined from their newest bodies: private.handle_new_user
-- (20261211020000_prague_year.sql), private.contact_refusal and
-- private.refuse_contact (20261213000000_report_versions_and_age_corrections.sql),
-- public.request_verification, private.id_upload_refusal and
-- private.id_documents_check_upload (20261214000600_id_documents_never_reused.sql).
-- Safe to run again.

-- -----------------------------------------------------------------------------
-- 1. Who may be under 18, and what signed-out visitors see
-- -----------------------------------------------------------------------------

-- The oldest birth year given (private.may_be_minor) or the current one
-- (private.is_minor) says under 18.
create or replace function private.possibly_minor(p_user uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select private.may_be_minor(p_user) or private.is_minor(p_user);
$$;

-- Whether a signed-out visitor may see this person at all (the profiles
-- policy for anon also checks Private profile).
create or replace function private.shown_to_anon(p_user uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select not private.possibly_minor(p_user);
$$;

revoke all on function private.possibly_minor(uuid) from public, anon, authenticated;
revoke all on function private.shown_to_anon(uuid) from public, anon, authenticated;
-- The anon policy below calls it as anon. PostgREST doesn't expose schema
-- private, so this is no API: rpc/shown_to_anon is a 404, and GraphQL
-- (pg_graphql) reflects only the schemas on the API's search path.
grant usage on schema private to anon;
grant execute on function private.shown_to_anon(uuid) to anon;

drop policy if exists profiles_select_anon on public.profiles;
create policy profiles_select_anon on public.profiles
  for select to anon using (not private_profile and private.shown_to_anon(id));

revoke select (user_id) on public.post_likes from anon;

-- -----------------------------------------------------------------------------
-- 2. Private by default for anyone who may be under 18
-- -----------------------------------------------------------------------------

create table if not exists private.minor_privacy_applied (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  at      timestamptz not null default now()
);
revoke all on private.minor_privacy_applied from public, anon, authenticated;

create or replace function private.notify_profile_private(p_user uuid)
returns void
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  perform private.notify(p_user, 'profile_private', 'Your profile is now private',
    'Because your year of birth says you may be under 18, your profile is now private: signed-in members see '
    'only your first name and the first letter of your surname. People who aren''t signed in never see the '
    'profile of anyone under 18. You can turn Private profile off in Settings; your full name and profile are '
    'then shown to signed-in members only.',
    null);
end;
$$;

-- As in 20261211020000_prague_year.sql; employers too must give a birth year,
-- one that says 18 or over, and a worker under 18 starts with a private profile.
create or replace function private.handle_new_user()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  meta    jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_name  text  := btrim(coalesce(meta ->> 'full_name', ''));
  v_role  text  := lower(btrim(coalesce(meta ->> 'role', '')));
  v_by_tx text  := btrim(coalesce(meta ->> 'birth_year', ''));
  v_by    int;
  v_year  int   := private.prague_year();
  v_young boolean;
  colors  text[] := array['#4F7CAC', '#E07A5F', '#3D9970', '#9B5DE5', '#F2A541', '#2A9D8F', '#D1495B', '#5C6BC0'];
begin
  if v_name = '' or char_length(v_name) > 100 then
    raise exception 'MW_SIGNUP: full_name is required (1..100 characters)' using errcode = '22023';
  end if;
  if v_role not in ('worker', 'employer') then
    raise exception 'MW_SIGNUP: role must be worker or employer' using errcode = '22023';
  end if;
  if v_by_tx <> '' then
    if v_by_tx !~ '^[0-9]{4}$' then
      raise exception 'MW_SIGNUP: birth_year must be a 4-digit year' using errcode = '22023';
    end if;
    v_by := v_by_tx::int;
    if v_by < 1900 or v_by > v_year then
      raise exception 'MW_SIGNUP: birth_year out of range' using errcode = '22023';
    end if;
  end if;
  if v_role = 'worker' then
    if v_by is null then
      raise exception 'MW_SIGNUP: workers must provide birth_year' using errcode = '22023';
    end if;
    if v_year - v_by - 1 < 15 then
      raise exception 'MW_SIGNUP: workers must be at least 15 years old' using errcode = '22023';
    end if;
  end if;
  if v_role = 'employer' and (v_by is null or v_year - v_by - 1 < 18) then
    raise exception 'MW_SIGNUP: employers must be 18 or over and give their birth_year'
      using errcode = '22023', hint = 'employer_under_18';
  end if;
  v_young := v_year - v_by - 1 < 18;

  insert into public.profiles (id, role, display_name, avatar_color, private_profile)
  values (new.id, v_role, private.format_display_name(v_name, v_young),
          colors[1 + floor(random() * array_length(colors, 1))::int], v_young);
  insert into public.private_details (user_id, full_name, birth_year)
  values (new.id, v_name, v_by);
  return new;
end;
$$;

-- A birth year that makes a worker possibly under 18 who wasn't makes their
-- profile private and tells them. Runs after private_details_age_changed
-- (triggers go by name), so the oldest year is already up to date.
create or replace function private.private_details_minor_private()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
declare
  v_switched uuid;
begin
  if tg_op = 'UPDATE' and new.birth_year is not distinct from old.birth_year then return null; end if;
  if not exists (select 1 from public.profiles p where p.id = new.user_id and p.role = 'worker') then
    return null;
  end if;
  if not private.possibly_minor(new.user_id) then return null; end if;
  insert into private.minor_privacy_applied (user_id) values (new.user_id) on conflict (user_id) do nothing;
  -- Already under 18 before: a public profile was their own choice.
  if tg_op = 'UPDATE' and old.birth_year is not null and private.prague_year() - old.birth_year - 1 < 18 then
    return null;
  end if;
  update public.profiles p set private_profile = true
   where p.id = new.user_id and not p.private_profile
  returning p.id into v_switched;
  if v_switched is not null and tg_op = 'UPDATE' then
    perform private.notify_profile_private(new.user_id);
  end if;
  return null;
end;
$$;

drop trigger if exists private_details_minor_private on public.private_details;
create trigger private_details_minor_private after insert or update of birth_year on public.private_details
  for each row execute function private.private_details_minor_private();

-- -----------------------------------------------------------------------------
-- 3. Once: public profiles of people who may be under 18 become private
-- -----------------------------------------------------------------------------

-- Every worker the rule hasn't looked at yet: recorded, and a public profile
-- switched with the notice. Returns how many were switched.
create or replace function private.minor_privacy_catch_up()
returns int
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_user uuid;
  v_n    int := 0;
begin
  for v_user in
    select p.id from public.profiles p
     where p.role = 'worker' and private.possibly_minor(p.id)
       and not exists (select 1 from private.minor_privacy_applied a where a.user_id = p.id)
     order by p.id
  loop
    insert into private.minor_privacy_applied (user_id) values (v_user) on conflict (user_id) do nothing;
    update public.profiles p set private_profile = true where p.id = v_user and not p.private_profile;
    if found then
      perform private.notify_profile_private(v_user);
      v_n := v_n + 1;
    end if;
  end loop;
  return v_n;
end;
$$;

revoke all on function private.notify_profile_private(uuid), private.private_details_minor_private(),
  private.minor_privacy_catch_up() from public, anon, authenticated;

select private.minor_privacy_catch_up();

-- -----------------------------------------------------------------------------
-- 4. Employers are 18 or over
-- -----------------------------------------------------------------------------

-- An employer with no birth year, or one that says they may be under 18.
create or replace function private.employer_unconfirmed(p_user uuid)
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select exists (select 1 from public.profiles pr
                   left join public.private_details d on d.user_id = pr.id
                  where pr.id = p_user and pr.role = 'employer'
                    and (d.birth_year is null or private.possibly_minor(pr.id)));
$$;

-- A job opens (posted open, a draft published, a closed job opened again)
-- only for an employer who is 18 or over by their birth year. For every
-- writer; jobs already open stay open.
create or replace function private.jobs_adult_employer()
returns trigger
language plpgsql security definer
set search_path = ''
as $$
begin
  if new.status = 'open' and (tg_op = 'INSERT' or old.status is distinct from 'open')
     and private.employer_unconfirmed(new.employer_id) then
    raise exception using errcode = '42501', hint = 'adult_unconfirmed',
      message = 'Employers on Gigvanta must be 18 or over. Confirm your year of birth first, then publish the job.';
  end if;
  return new;
end;
$$;

drop trigger if exists jobs_adult_employer on public.jobs;
create trigger jobs_adult_employer before insert or update of status on public.jobs
  for each row execute function private.jobs_adult_employer();

-- As in 20261213000000_report_versions_and_age_corrections.sql; at the end,
-- an employer who hasn't confirmed being 18 or over starts no contact with
-- someone under 18: nothing when the two have no chat yet (a young person
-- may still write first, and a chat that exists goes on).
create or replace function private.contact_refusal(p_sender uuid, p_other uuid, p_new_conversation boolean)
returns text
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
begin
  if not private.is_minor(p_other) or private.is_minor_sender(p_sender) then
    return null;
  end if;
  if private.is_restricted(p_sender) then
    return 'restricted';
  end if;
  if private.needs_reply_again(p_sender, p_other) then
    return 'minor_reply_needed';
  end if;
  if p_new_conversation
     and not exists (select 1 from public.applications a join public.jobs j on j.id = a.job_id
                      where a.worker_id = p_other and j.employer_id = p_sender and a.status <> 'withdrawn')
     and not exists (select 1 from public.messages m join public.conversations c on c.id = m.conversation_id
                      where m.sender_id = p_other
                        and c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
    return 'minor_contact';
  end if;
  if private.employer_unconfirmed(p_sender)
     and not exists (select 1 from public.conversations c
                      where c.user_a = least(p_sender, p_other) and c.user_b = greatest(p_sender, p_other)) then
    return 'adult_unconfirmed';
  end if;
  return null;
end;
$$;

-- As in 20261213000000_report_versions_and_age_corrections.sql, with adult_unconfirmed.
create or replace function private.refuse_contact(p_why text)
returns void
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if p_why = 'restricted' then
    raise exception using errcode = '42501', hint = 'restricted',
      message = 'After several reports this account can''t message people under 18 until a moderator has reviewed them.';
  end if;
  if p_why = 'minor_reply_needed' then
    raise exception using errcode = '42501', hint = 'minor_reply_needed',
      message = 'Your year of birth was corrected, so you now count as an adult: you can write to this person '
                'again once they write to you.';
  end if;
  if p_why = 'adult_unconfirmed' then
    raise exception using errcode = '42501', hint = 'adult_unconfirmed',
      message = 'Employers on Gigvanta must be 18 or over. Confirm your year of birth first, then write to '
                'people under 18.';
  end if;
  raise exception using errcode = '42501', hint = 'minor_contact',
    message = 'Adults can only start a chat with someone under 18 who applied to their job or wrote to them first.';
end;
$$;

-- An employer without a birth year gives one, once: 18 or over.
create or replace function public.confirm_birth_year(p_birth_year int)
returns text
language plpgsql volatile security definer
set search_path = ''
as $$
declare
  v_me   uuid := auth.uid();
  v_role text;
  v_cur  int;
  v_year int := private.prague_year();
begin
  if v_me is null then
    raise exception 'sign in first' using errcode = '42501', hint = 'not_employer';
  end if;
  select p.role into v_role from public.profiles p where p.id = v_me;
  if v_role is distinct from 'employer' then
    raise exception 'only an employer account confirms its year of birth here' using errcode = '42501',
      hint = 'not_employer';
  end if;
  select d.birth_year into v_cur from public.private_details d where d.user_id = v_me for update;
  if not found or v_cur is not null then
    raise exception 'your year of birth is already set' using errcode = '42501', hint = 'birth_year_set';
  end if;
  if p_birth_year is null or p_birth_year < 1900 or p_birth_year > v_year then
    raise exception 'that isn''t a year of birth' using errcode = '22023', hint = 'bad_year';
  end if;
  -- An earlier year given (an operator's, kept in birth_year_floor) that
  -- says under 18 still counts: a new year can't make the account an adult.
  if v_year - p_birth_year - 1 < 18 or private.may_be_minor(v_me) then
    raise exception 'employers on Gigvanta must be 18 or over' using errcode = '42501', hint = 'employer_under_18';
  end if;
  update public.private_details d set birth_year = p_birth_year where d.user_id = v_me;
  return 'confirmed';
end;
$$;

-- An employer's missing year of birth is given only with
-- rpc/confirm_birth_year (its checks: once, 18 or over, and an earlier year
-- under 18 still counts), not by writing private_details directly. Not
-- security definer: current_user is the caller's role here, and the
-- definer's (not a client's) inside confirm_birth_year. Later changes follow
-- private.private_details_guard (only to a later year).
create or replace function private.private_details_employer_year()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('anon', 'authenticated') and old.birth_year is null and new.birth_year is not null
     and exists (select 1 from public.profiles p where p.id = new.user_id and p.role = 'employer') then
    raise exception using errcode = '42501', hint = 'adult_unconfirmed',
      message = 'An employer gives their year of birth with confirm_birth_year (once, 18 or over).';
  end if;
  return new;
end;
$$;

drop trigger if exists private_details_employer_year on public.private_details;
create trigger private_details_employer_year before update of birth_year on public.private_details
  for each row execute function private.private_details_employer_year();

revoke all on function private.employer_unconfirmed(uuid), private.jobs_adult_employer(),
  private.private_details_employer_year() from public, anon, authenticated;
revoke all on function private.contact_refusal(uuid, uuid, boolean) from public, anon, authenticated;
revoke all on function private.refuse_contact(text) from public, anon, authenticated;
revoke all on function public.confirm_birth_year(int) from public, anon, authenticated;
grant execute on function public.confirm_birth_year(int) to authenticated;

-- -----------------------------------------------------------------------------
-- 5. The completed jobs on a profile
-- -----------------------------------------------------------------------------

-- A worker's completed applications, or the completed applications on an
-- employer's jobs: only the number. Signed out, only for a profile the
-- website shows (public, and nobody who may be under 18); null otherwise,
-- and for an account that doesn't exist.
create or replace function public.profile_completed_jobs(p_user uuid)
returns int
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_role    text;
  v_private boolean;
begin
  select p.role, p.private_profile into v_role, v_private from public.profiles p where p.id = p_user;
  if not found then return null; end if;
  if auth.uid() is null and (v_private or not private.shown_to_anon(p_user)) then
    return null;
  end if;
  if v_role = 'employer' then
    return (select count(*)::int from public.applications a join public.jobs j on j.id = a.job_id
             where j.employer_id = p_user and a.status = 'completed');
  end if;
  return (select count(*)::int from public.applications a where a.worker_id = p_user and a.status = 'completed');
end;
$$;

revoke all on function public.profile_completed_jobs(uuid) from public, anon, authenticated;
grant execute on function public.profile_completed_jobs(uuid) to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 6. Verification closed on the server until the owner opens it
-- -----------------------------------------------------------------------------

create table if not exists private.verification_settings (
  id         boolean primary key default true constraint verification_settings_id_check check (id),
  open       boolean not null default false,
  changed_at timestamptz not null default now()
);
revoke all on table private.verification_settings from public, anon, authenticated;
insert into private.verification_settings (id) values (true) on conflict (id) do nothing;

create or replace function private.verification_open()
returns boolean
language sql stable security definer
set search_path = ''
as $$
  select coalesce((select s.open from private.verification_settings s where s.id), false);
$$;

-- The owner's switch (SQL editor, or the service key): true opens requests
-- and ID uploads, false closes them again. Returns the new state.
create or replace function public.set_verification_open(p_open boolean)
returns boolean
language plpgsql volatile security definer
set search_path = ''
as $$
begin
  if p_open is null then
    raise exception 'say true or false' using errcode = '22023';
  end if;
  insert into private.verification_settings as s (id, open, changed_at) values (true, p_open, now())
  on conflict (id) do update
    set open = excluded.open,
        changed_at = case when s.open is distinct from excluded.open then now() else s.changed_at end;
  return p_open;
end;
$$;

revoke all on function private.verification_open() from public, anon, authenticated;
revoke all on function public.set_verification_open(boolean) from public, anon, authenticated;
grant execute on function public.set_verification_open(boolean) to service_role;

-- As in 20261214000600_id_documents_never_reused.sql; refused while
-- verification is closed.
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
  if not private.verification_open() then
    raise exception 'employer verification isn''t open yet' using errcode = '42501', hint = 'verification_closed';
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

-- As in 20261214000600_id_documents_never_reused.sql; no upload while
-- verification is closed (the upload policy calls this through
-- private.can_upload_id, the upload trigger directly).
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
  if not private.verification_open() then return 'uploads_closed'; end if;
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

-- As in 20261214000600_id_documents_never_reused.sql, with uploads_closed.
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
        when 'uploads_closed' then 'employer verification isn''t open yet, so ID files can''t be uploaded'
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

revoke all on function public.request_verification(text, text, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.request_verification(text, text, text, text, text, text) to authenticated;
revoke all on function private.id_upload_refusal(uuid, text), private.id_documents_check_upload()
  from public, anon, authenticated;

notify pgrst, 'reload schema';
