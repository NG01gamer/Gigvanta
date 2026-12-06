-- Gigvanta: the under-18 rules count the year in Prague too.
--
-- 20261211020000_prague_year.sql moved every age rule that existed then to
-- Prague's calendar year (private.prague_year), as the app counts it. The
-- youth safety rules (20261211000000_youth_safety.sql,
-- 20261211001000_youth_safety_fixes.sql) and account deletion
-- (20261211010001_account_self_service.sql) were written alongside it and
-- still counted the UTC year, so from midnight to 1:00 on 1 January in Prague
-- the server treated someone as under 18 whom the app already counted as an
-- adult (or the other way round). This replaces those three helpers; their
-- bodies are otherwise unchanged, and create or replace keeps their owners
-- and grants.

-- Under 18, counted conservatively from the birth year. No birth year: no.
create or replace function private.is_minor(p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce((select private.prague_year() - d.birth_year - 1 < 18
                     from public.private_details d
                    where d.user_id = p_user and d.birth_year is not null), false);
$$;

-- Under 18 for the purpose of writing to someone under 18: a worker whose
-- oldest given birth year still says so. No birth year: an adult.
create or replace function private.is_minor_sender(p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce((select p.role = 'worker' and private.prague_year() - f.birth_year - 1 < 18
                     from public.profiles p
                     join private.birth_year_floor f on f.user_id = p.id
                    where p.id = p_user), false);
$$;

-- Whether someone may be under 18 (by the conservative age, as
-- private.worker_max_age counts it).
create or replace function private.may_be_minor(p_user uuid)
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select coalesce((select private.prague_year() - d.birth_year - 1 < 18
                     from public.private_details d where d.user_id = p_user and d.birth_year is not null), false);
$$;

revoke all on function private.is_minor(uuid) from public, anon, authenticated;
revoke all on function private.is_minor_sender(uuid) from public, anon, authenticated;
revoke all on function private.may_be_minor(uuid) from public, anon, authenticated;
