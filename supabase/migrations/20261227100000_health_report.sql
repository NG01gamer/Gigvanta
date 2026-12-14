-- A live check of the shipped safety work, every 30 minutes from outside
-- (.github/workflows/health.yml, supabase/README.md item 44).
--
-- private.health_report() (security definer, counts only: never a name, an
-- id or any text) returns
--   {"version": 1, "checked_at": ...,
--    "safety": {                       -- each must be 0; the run fails otherwise
--      "minors_public": possible minors (private.possibly_minor) whose profile
--          signed-out visitors can read: the profiles policies for anon as
--          they are now in the database (read from pg_policies, so a policy
--          changed or added later is checked too), the anon grant and row
--          level security,
--      "employers_unconfirmed_open_jobs": employers without a confirmed adult
--          birth year (private.employer_unconfirmed) who own a visible open
--          job,
--      "reported_reviews_visible": visible reviews reported by 3 or more
--          different people whose reports aren't dismissed,
--      "youth_jobs_outside_hours": visible open jobs open to under-18s whose
--          times break the youth limits (private.outside_youth_hours: work
--          22:00-06:00, shifts over 8 hours, over 40 hours in 7 days),
--      "health_role_exposed": while gigvanta_health can log in, the number
--          of things in its reach beyond the report (see section 4; 0 while
--          it can't log in or doesn't exist)},
--    "watch": {                        -- reported, never failing (until stage 5)
--      "youth_jobs_without_times": visible open jobs open to under-18s that
--          give no start or end time, so no hour check applies},
--    "net_queue_readable": whether PUBLIC, anon or authenticated can still
--        read pg_net's request queue (it carries keys in its headers),
--    "notes": {"net_queue": what this migration's revoke did,
--              "health_role": 'ready' (it may log in) or why not}}
--
-- The role gigvanta_health is granted only USAGE on schema private and
-- EXECUTE on private.health_report(). It is created NOLOGIN, never with a
-- password, and may log in only while nothing else is in its reach through
-- PUBLIC (private.health_role_blockers(): on Supabase's image pgsodium's
-- security definer functions and pg_net's tables are; section 4). The note
-- health_role says 'ready' or what blocks it.
--
-- pg_net's tables (net.http_request_queue, net._http_response) are owned by
-- supabase_admin and grant everything to PUBLIC. The database's own jobs
-- (email, ID-document clean-up) reach them as postgres through that PUBLIC
-- grant, so PUBLIC is revoked only once postgres holds its own grant.
-- Where the platform refuses either step (postgres doesn't own the tables),
-- nothing changes and the note says so; the report then shows
-- net_queue_readable true and the workflow warns.
--
-- Statements the hosted platform may refuse (CREATE ROLE, the GRANT and
-- REVOKE on net) run in DO blocks that catch every error and record it in
-- private.health_notes: this migration never fails. Safe to run twice.

-- -----------------------------------------------------------------------------
-- 1. Notes
-- -----------------------------------------------------------------------------

create table if not exists private.health_notes (
  key       text primary key,
  value     text not null,
  noted_at  timestamptz not null default now()
);

revoke all on private.health_notes from public, anon, authenticated;
grant select on private.health_notes to service_role;

create or replace function private.health_note(p_key text, p_value text)
returns void
language sql volatile security definer
set search_path = ''
as $$
  insert into private.health_notes (key, value) values (p_key, left(p_value, 500))
  on conflict (key) do update set value = excluded.value, noted_at = now();
$$;

-- -----------------------------------------------------------------------------
-- 2. The counts
-- -----------------------------------------------------------------------------

-- Possible minors whose profile row the anon role can read now.
create or replace function private.health_minors_public()
returns int
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_rls        boolean;
  v_permissive text;
  v_restrict   text;
  v_n          int;
begin
  -- anon's grant on profiles is per column.
  if not has_any_column_privilege('anon', 'public.profiles', 'select') then
    return 0;
  end if;
  select c.relrowsecurity into v_rls from pg_class c where c.oid = 'public.profiles'::regclass;
  if v_rls then
    select string_agg('(' || p.qual || ')', ' or ') filter (where p.permissive = 'PERMISSIVE'),
           string_agg('(' || p.qual || ')', ' and ') filter (where p.permissive = 'RESTRICTIVE')
      into v_permissive, v_restrict
      from pg_policies p
     where p.schemaname = 'public' and p.tablename = 'profiles' and p.cmd in ('SELECT', 'ALL')
       and p.roles && array['anon', 'public']::name[] and p.qual is not null;
    if v_permissive is null then
      return 0;
    end if;
  else
    v_permissive := 'true';
  end if;
  execute format('select count(*)::int from public.profiles where private.possibly_minor(id) and (%s) and (%s)',
                 v_permissive, coalesce(v_restrict, 'true'))
     into v_n;
  return v_n;
end;
$$;

create or replace function private.health_net_readable()
returns boolean
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_t text;
begin
  foreach v_t in array array['net.http_request_queue', 'net._http_response'] loop
    if to_regclass(v_t) is not null
       and (has_table_privilege('public', v_t, 'select') or has_table_privilege('anon', v_t, 'select')
            or has_table_privilege('authenticated', v_t, 'select')) then
      return true;
    end if;
  end loop;
  return false;
end;
$$;

create or replace function private.health_report()
returns jsonb
language plpgsql stable security definer
set search_path = ''
as $$
begin
  return jsonb_build_object(
    'version', 1,
    'checked_at', now(),
    'safety', jsonb_build_object(
      'minors_public', private.health_minors_public(),
      'employers_unconfirmed_open_jobs', (
        select count(distinct j.employer_id)::int from public.jobs j
         where j.status = 'open' and not j.hidden and private.employer_unconfirmed(j.employer_id)),
      'reported_reviews_visible', (
        select count(*)::int from public.reviews rv
         where not rv.hidden and not rv.deleted
           and (select count(distinct private.reporter_key(r.reporter_id, r.former_reporter_id))
                  from public.reports r
                 where r.target_kind = 'review' and r.target_id = rv.id and not r.own
                   and r.resolution is distinct from 'dismissed') >= 3),
      'youth_jobs_outside_hours', (
        select count(*)::int from public.jobs j
         where j.status = 'open' and not j.hidden and j.min_age is not null and j.min_age < 18
           and private.outside_youth_hours(j.schedule_kind, j.start_date, j.end_date, j.weekdays,
                                           j.start_time, j.end_time)),
      -- 0 also when the role doesn't exist (the platform refused to create it).
      'health_role_exposed', coalesce((
        select case when r.rolcanlogin then cardinality(private.health_role_blockers()) else 0 end
          from pg_roles r where r.rolname = 'gigvanta_health'), 0)),
    'watch', jsonb_build_object(
      'youth_jobs_without_times', (
        select count(*)::int from public.jobs j
         where j.status = 'open' and not j.hidden and j.min_age is not null and j.min_age < 18
           and (j.start_time is null or j.end_time is null))),
    'net_queue_readable', private.health_net_readable(),
    'notes', coalesce((select jsonb_object_agg(n.key, n.value) from private.health_notes n), '{}'::jsonb));
end;
$$;

revoke all on function private.health_note(text, text), private.health_minors_public(),
  private.health_net_readable(), private.health_report() from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. pg_net's tables: closed to PUBLIC, anon and authenticated where allowed
-- -----------------------------------------------------------------------------

-- Security invoker: it can only do what its caller may (the migration runs
-- as postgres; on a platform where supabase_admin runs it, it works).
-- Returns what happened, in a few words.
create or replace function private.health_close_net_queue()
returns text
language plpgsql volatile
set search_path = ''
as $$
declare
  v_t      text;
  v_tables text[] := array(select t from unnest(array['net.http_request_queue', 'net._http_response']) t
                            where to_regclass(t) is not null);
begin
  if cardinality(v_tables) = 0 then
    return 'no pg_net tables';
  end if;
  -- Only the tables' owner (or a superuser) can change their grants; anyone
  -- else would get warnings and change nothing.
  foreach v_t in array v_tables loop
    if not (select pg_has_role(current_user, c.relowner, 'USAGE') from pg_class c where c.oid = v_t::regclass)
       and not (select r.rolsuper from pg_roles r where r.rolname = current_user) then
      return format('kept: %s may not change the grants on %s', current_user, v_t);
    end if;
  end loop;
  foreach v_t in array v_tables loop
    -- postgres keeps its own grant first: the database's jobs use these tables.
    execute format('grant select, insert, update, delete on %s to postgres', v_t);
    execute format('revoke all on %s from public, anon, authenticated', v_t);
  end loop;
  return case when private.health_net_readable() then 'kept: the revoke did not take effect' else 'revoked' end;
end;
$$;

revoke all on function private.health_close_net_queue() from public, anon, authenticated;

do $$
begin
  perform private.health_note('net_queue', private.health_close_net_queue());
exception when others then
  perform private.health_note('net_queue', 'kept: ' || sqlerrm);
end $$;

-- -----------------------------------------------------------------------------
-- 4. The role the workflow connects as
-- -----------------------------------------------------------------------------
--
-- A role that can log in also gets everything PUBLIC has, and on Supabase's
-- image PUBLIC has a lot: pgsodium.mask_role (security definer, owned by the
-- superuser supabase_admin) runs a GRANT built from its arguments, so any
-- role can make itself a member of postgres; and pg_net's queue, which
-- carries request headers (keys), grants everything to PUBLIC. No grant of
-- ours can take that away from one role. So gigvanta_health is created
-- NOLOGIN, and may log in only while nothing of the kind is in its reach.

-- What keeps gigvanta_health from logging in safely, one line each (empty:
-- nothing). Read from the catalogs as they are now, in every schema the
-- role can use (pg_catalog and information_schema aside):
--   * a security definer function it can run, other than
--     private.health_report() (it would run with its owner's rights);
--   * any right on a table, view or sequence (pg_net's tables among them),
--     except pg_cron's own tables, where row level security shows a role
--     only its own jobs (it has none), and pg_stat_statements' views, which
--     hide other roles' queries;
--   * membership of any role.
create or replace function private.health_role_blockers()
returns text[]
language sql stable security definer
set search_path = ''
as $$
  with role as (select r.oid from pg_roles r where r.rolname = 'gigvanta_health'),
  schemas as (
    select n.oid, n.nspname from pg_namespace n, role
     where n.nspname not in ('pg_catalog', 'information_schema') and n.nspname not like 'pg\_toast%'
       and n.nspname not like 'pg\_temp\_%' and has_schema_privilege(role.oid, n.oid, 'usage'))
  select coalesce(array_agg(b order by b), '{}') from (
    select format('runs %I.%I (security definer, owner %s)', s.nspname, p.proname, pg_get_userbyid(p.proowner)) as b
      from pg_proc p join schemas s on s.oid = p.pronamespace, role
     where p.prosecdef and p.oid <> 'private.health_report()'::regprocedure
       and has_function_privilege(role.oid, p.oid, 'execute')
    union all
    select format('may use %I.%I', s.nspname, c.relname)
      from pg_class c join schemas s on s.oid = c.relnamespace, role
     where c.relkind in ('r', 'v', 'm', 'p', 'f', 'S')
       and not (s.nspname = 'cron' and c.relname in ('job', 'job_run_details') and c.relrowsecurity)
       and c.relname not in ('pg_stat_statements', 'pg_stat_statements_info')
       and case when c.relkind = 'S' then has_sequence_privilege(role.oid, c.oid, 'select, usage, update')
                else has_table_privilege(role.oid, c.oid, 'select, insert, update, delete, truncate, references, trigger')
                     or has_any_column_privilege(role.oid, c.oid, 'select, insert, update, references') end
    union all
    select format('member of %s', pg_get_userbyid(m.roleid))
      from pg_auth_members m, role where m.member = role.oid) x;
$$;

-- Lets gigvanta_health log in when nothing blocks it, and takes the login
-- away when something does (also from a role the owner switched on by
-- hand). Records and returns the outcome: 'ready', or 'no login: ' and the
-- first blockers. Security invoker: it needs CREATEROLE, which postgres
-- has. The owner may run it again in the SQL editor once the platform's
-- grants change (supabase/README.md, "Production health check").
create or replace function private.health_role_refresh()
returns text
language plpgsql volatile
set search_path = ''
as $$
declare
  v_blockers text[];
  v_note     text;
begin
  if not exists (select 1 from pg_roles where rolname = 'gigvanta_health') then
    v_note := 'not created';
  else
    v_blockers := private.health_role_blockers();
    if cardinality(v_blockers) = 0 then
      alter role gigvanta_health login;
      v_note := 'ready';
    else
      alter role gigvanta_health nologin;
      v_note := format('no login: %s blocker(s): %s', cardinality(v_blockers), array_to_string(v_blockers[1:5], '; '));
    end if;
  end if;
  perform private.health_note('health_role', v_note);
  return v_note;
end;
$$;

revoke all on function private.health_role_blockers(), private.health_role_refresh() from public, anon, authenticated;

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'gigvanta_health') then
    -- NOLOGIN, and never a password: private.health_role_refresh() decides.
    create role gigvanta_health nologin noinherit nocreatedb nocreaterole nobypassrls connection limit 3;
  end if;
  alter role gigvanta_health set statement_timeout = '30s';
  grant usage on schema private to gigvanta_health;
  grant execute on function private.health_report() to gigvanta_health;
  perform private.health_role_refresh();
exception when others then
  perform private.health_note('health_role', 'not created: ' || sqlerrm);
  begin
    -- Whatever failed, a role that exists never keeps a login nobody checked.
    if exists (select 1 from pg_roles where rolname = 'gigvanta_health') then
      alter role gigvanta_health nologin;
    end if;
  exception when others then
    perform private.health_note('health_role', 'not created, login unknown: ' || sqlerrm);
  end;
end $$;
