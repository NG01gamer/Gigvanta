"""The production health report (20261227100000_health_report.sql) and the
workflow's parser (supabase/tools/health_check.py).

Each safety count is seeded with one violation on the local stack, seen to go
up by one, and seen to come back after the clean-up (the shared test database
may hold violations other tests left, so the counts are compared with the
value just before). The role gigvanta_health is granted the report and
nothing else, and may log in only while nothing else is in its reach through
PUBLIC (on this image pgsodium's security definer functions and pg_net's
tables are, so it can't).

The database tests need the stack (`supabase/dev/stack.sh up`); the parser
tests at the end don't.
"""
import json
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "tools"))
import health_check  # noqa: E402

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")
MIGRATION = os.path.join(HERE, "..", "migrations", "20261227100000_health_report.sql")


def _stack():
    from test_backend import _db_scalar
    return _db_scalar


def report():
    return json.loads(_stack()("select private.health_report()"))


def safety(key):
    return report()["safety"][key]


def _as_superuser(sql, check=True):
    """A psql script as supabase_admin (the image's superuser); output lines."""
    out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                          "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                          "-U", "supabase_admin", "-d", "postgres"],
                         input=sql, capture_output=True, text=True)
    if check:
        assert out.returncode == 0, out.stderr
    return out


def replica(sql):
    """Writes as old data would have it: no trigger runs."""
    _stack()(f"set session_replication_role = replica; {sql}")


# ----------------------------------------------------------------------------
# the counts
# ----------------------------------------------------------------------------

def test_the_report_has_every_count_and_no_names():
    r = report()
    assert r["version"] == 1
    assert set(r["safety"]) == set(health_check.SAFETY)
    assert set(r["watch"]) == set(health_check.WATCH)
    assert isinstance(r["net_queue_readable"], bool)
    assert set(r["notes"]) >= {"net_queue", "health_role"}
    assert all(isinstance(v, int) for v in list(r["safety"].values()) + list(r["watch"].values()))


def test_a_possible_minor_readable_signed_out_is_counted():
    from test_backend import worker
    m = worker(age=16)
    lines = _as_superuser(f"""
begin;
set local session_replication_role = replica;
update public.profiles set private_profile = false where id = '{m.id}';
select private.health_report()->'safety'->>'minors_public';
-- A policy that forgets the age rule: the report reads the policies as they are.
drop policy profiles_select_anon on public.profiles;
create policy profiles_select_anon on public.profiles for select to anon using (not private_profile);
select private.health_report()->'safety'->>'minors_public';
select count(*) from public.profiles where private.possibly_minor(id) and not private_profile;
-- Row level security switched off: everyone possibly under 18 counts.
alter table public.profiles disable row level security;
select (private.health_report()->'safety'->>'minors_public')::int
       = (select count(*) from public.profiles where private.possibly_minor(id));
rollback;
""").stdout.split()
    # The real policy hides every possible minor; the broken one shows each
    # public one, the seeded minor among them (other tests may leave more).
    assert int(lines[1]) == int(lines[2]) >= int(lines[0]) + 1, lines
    assert lines[3] == "t", lines
    # Rolled back: the real policy is back.
    assert "shown_to_anon" in _stack()("select qual from pg_policies where policyname = 'profiles_select_anon'")


def test_an_employer_without_a_confirmed_adult_year_with_an_open_job_is_counted():
    from test_backend import employer, new_job
    e = employer()
    new_job(e)
    year = _stack()(f"select birth_year from public.private_details where user_id = '{e.id}'")
    before = safety("employers_unconfirmed_open_jobs")
    replica(f"update public.private_details set birth_year = null where user_id = '{e.id}'")
    try:
        assert safety("employers_unconfirmed_open_jobs") == before + 1
    finally:
        replica(f"update public.private_details set birth_year = {year} where user_id = '{e.id}'")
    assert safety("employers_unconfirmed_open_jobs") == before


def test_a_visible_review_reported_by_three_people_is_counted():
    from test_backend import employer, worker, complete_application, post, ok
    from test_moderators import report as report_it
    e, w = employer(), worker()
    job, _ = complete_application(e, w)
    rv = ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 1, "comment": "Hrozne"}, w), 201)[0]
    before = safety("reported_reviews_visible")
    for _ in range(3):
        report_it(worker(), "review", rv["id"])
    # Hidden at once by the auto-hide rule: nothing to count.
    assert safety("reported_reviews_visible") == before
    replica(f"update public.reviews set hidden = false where id = '{rv['id']}'")
    try:
        assert safety("reported_reviews_visible") == before + 1
    finally:
        replica(f"update public.reviews set hidden = true where id = '{rv['id']}'")
    assert safety("reported_reviews_visible") == before


YOUTH_OPEN = "j.status = 'open' and not j.hidden and j.min_age is not null and j.min_age < 18"
OUTSIDE = (YOUTH_OPEN + " and private.outside_youth_hours(j.schedule_kind, j.start_date, j.end_date, j.weekdays, "
           "j.start_time, j.end_time)")
NO_TIMES = YOUTH_OPEN + " and (j.start_time is null or j.end_time is null)"


def counts_job(path, predicate, job_id):
    """1 when the report counts this job under path, 0 when not: the report's
    number less every other job the same rule matches, both read in one
    snapshot, so jobs other runs on the shared stack write meanwhile don't
    move it."""
    return int(_stack()("begin isolation level repeatable read; "
                        f"select (private.health_report(){path})::int - (select count(*) from public.jobs j "
                        f"where j.id <> '{job_id}' and {predicate}); commit;"))


def test_open_youth_jobs_outside_the_hours_and_without_times():
    from test_backend import employer, new_job, patch, ok
    from test_scheduling import ONCE, backdate
    outside = "->'safety'->>'youth_jobs_outside_hours'"
    no_times_path = "->'watch'->>'youth_jobs_without_times'"
    e = employer()
    no_times = new_job(e, min_age=15)
    assert counts_job(outside, OUTSIDE, no_times["id"]) == 0
    assert counts_job(no_times_path, NO_TIMES, no_times["id"]) == 1
    night = new_job(e, min_age=15, **ONCE, start_time="10:00", end_time="14:00")
    assert counts_job(outside, OUTSIDE, night["id"]) == 0
    backdate(night["id"], start_time="22:00", end_time="02:00")
    assert counts_job(outside, OUTSIDE, night["id"]) == 1
    assert counts_job(no_times_path, NO_TIMES, night["id"]) == 0
    adult = new_job(e, min_age=18, **ONCE, start_time="22:00", end_time="02:00")
    assert counts_job(outside, OUTSIDE, adult["id"]) == 0
    for j in (no_times, night, adult):
        ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{j['id']}"}))
    assert counts_job(outside, OUTSIDE, night["id"]) == 0
    assert counts_job(no_times_path, NO_TIMES, no_times["id"]) == 0


# ----------------------------------------------------------------------------
# pg_net's queue
# ----------------------------------------------------------------------------

def test_the_net_queue_flag_says_what_the_database_allows():
    live = _stack()("select has_table_privilege('authenticated', 'net.http_request_queue', 'select') "
                    "or has_table_privilege('public', 'net.http_request_queue', 'select')") == "t"
    r = report()
    assert r["net_queue_readable"] is live
    # On the local stack (as on the hosted one) supabase_admin owns the tables,
    # so the migration, run as postgres, could only note that.
    assert r["notes"]["net_queue"].startswith("kept" if live else "revoked")


def test_the_owner_closes_the_net_queue_and_postgres_keeps_its_access():
    lines = _as_superuser("""
begin;
select private.health_close_net_queue();
select private.health_report()->>'net_queue_readable';
select has_table_privilege('authenticated', 'net.http_request_queue', 'select');
select has_table_privilege('anon', 'net._http_response', 'select');
select has_table_privilege('postgres', 'net.http_request_queue', 'insert')
   and has_table_privilege('postgres', 'net._http_response', 'select');
rollback;
""").stdout.split("\n")
    assert [x for x in lines if x] == ["revoked", "false", "f", "f", "t"], lines


# ----------------------------------------------------------------------------
# the role
# ----------------------------------------------------------------------------

def test_gigvanta_health_has_no_password_and_no_other_rights():
    row = _as_superuser("select rolpassword is null, rolsuper, rolcreaterole, rolbypassrls, rolinherit "
                        "from pg_authid where rolname = 'gigvanta_health'").stdout.strip()
    assert row == "t|f|f|f|f", row
    assert _stack()("select count(*) from pg_auth_members where member = 'gigvanta_health'::regrole") == "0"
    # Its own grants, in every schema: USAGE on private and EXECUTE on the
    # report, nothing else (PUBLIC's grants are what the blockers read).
    own = _stack()("""
select string_agg(x, ' | ' order by x) from (
  select 'schema ' || n.nspname || ' ' || a.privilege_type as x
    from pg_namespace n, aclexplode(n.nspacl) a where a.grantee = 'gigvanta_health'::regrole
  union all
  select 'function ' || p.oid::regprocedure || ' ' || a.privilege_type
    from pg_proc p, aclexplode(p.proacl) a where a.grantee = 'gigvanta_health'::regrole
  union all
  select 'relation ' || c.oid::regclass || ' ' || a.privilege_type
    from pg_class c, aclexplode(c.relacl) a where a.grantee = 'gigvanta_health'::regrole
  union all
  select 'column ' || t.attrelid::regclass || '.' || t.attname || ' ' || a.privilege_type
    from pg_attribute t, aclexplode(t.attacl) a where a.grantee = 'gigvanta_health'::regrole
  union all
  select 'default ' || d.defaclobjtype::text from pg_default_acl d, aclexplode(d.defaclacl) a
   where a.grantee = 'gigvanta_health'::regrole) g""")
    assert own == "function private.health_report() EXECUTE | schema private USAGE", own


# Everything the role can reach, in every schema it can use (pg_catalog and
# information_schema aside), worked out here independently of
# private.health_role_blockers().
REACH = """
with s as (select n.oid, n.nspname from pg_namespace n
            where n.nspname not in ('pg_catalog', 'information_schema') and n.nspname not like 'pg\\_%%'
              and has_schema_privilege('gigvanta_health', n.oid, 'usage'))
select coalesce(string_agg(x, '\n' order by x), '') from (
  select 'definer ' || s.nspname || '.' || p.proname as x
    from pg_proc p join s on s.oid = p.pronamespace
   where p.prosecdef and has_function_privilege('gigvanta_health', p.oid, 'execute')
  union all
  select 'relation ' || s.nspname || '.' || c.relname
    from pg_class c join s on s.oid = c.relnamespace
   where c.relkind in ('r', 'v', 'm', 'p', 'f', 'S')
     and case when c.relkind = 'S' then has_sequence_privilege('gigvanta_health', c.oid, 'select, usage, update')
              else has_table_privilege('gigvanta_health', c.oid, 'select, insert, update, delete, truncate, references, trigger')
                   or has_any_column_privilege('gigvanta_health', c.oid, 'select, insert, update, references') end) r
"""
# What PUBLIC may use without harm to anyone: pg_cron's tables show a role
# only its own jobs (row level security), pg_stat_statements hides other
# roles' queries.
HARMLESS = {"relation cron.job", "relation cron.job_run_details", "relation public.pg_stat_statements",
            "relation public.pg_stat_statements_info", "relation extensions.pg_stat_statements",
            "relation extensions.pg_stat_statements_info"}


def _reach(run=None):
    out = (run or _stack())(REACH % ())
    return set(filter(None, out.split("\n")))


def test_the_role_logs_in_only_when_the_report_is_all_it_can_reach():
    reach = _reach()
    extra = reach - HARMLESS - {"definer private.health_report"}
    blockers = json.loads(_stack()("select to_jsonb(private.health_role_blockers())"))
    can_login = _stack()("select rolcanlogin from pg_roles where rolname = 'gigvanta_health'") == "t"
    note = report()["notes"]["health_role"]
    # Every extra thing found here is a blocker there, and the other way round.
    assert len(blockers) == len(extra), (sorted(extra), blockers)
    for x in extra:
        name = x.split(" ", 1)[1]
        assert any(name in b.replace('"', "") for b in blockers), (x, blockers)
    assert can_login is (not extra), (can_login, sorted(extra))
    assert (note == "ready") is (not extra), note
    assert report()["safety"]["health_role_exposed"] == 0
    # On this image PUBLIC reaches pgsodium.mask_role and pg_net's queue: no login.
    if "definer pgsodium.mask_role" in reach:
        assert not can_login and note.startswith("no login: ")
        out = subprocess.run(["docker", "exec", "-e", "PGPASSWORD=x", DB_CONTAINER, "psql", "-X", "-h", "127.0.0.1",
                              "-U", "gigvanta_health", "-d", "postgres", "-c", "select 1"],
                             capture_output=True, text=True)
        assert out.returncode != 0 and ("not permitted to log in" in out.stderr or "password" in out.stderr), out.stderr


def test_the_mask_role_escalation_and_the_net_queue_are_blockers():
    """The two routes a reviewer found, as gigvanta_health: each is named."""
    blockers = " ".join(json.loads(_stack()("select to_jsonb(private.health_role_blockers())")))
    reach = _reach()
    if "definer pgsodium.mask_role" in reach:
        assert "runs pgsodium.mask_role" in blockers
    if "relation net.http_request_queue" in reach:
        assert "may use net.http_request_queue" in blockers


def test_closed_routes_let_it_log_in_and_it_can_then_run_only_the_report():
    """With PUBLIC's routes closed (as the image's superuser, rolled back), the
    refresh lets the role log in; then nothing but the report is in reach, and
    the mask_role trick is refused."""
    out = _as_superuser(r"""
begin;
do $$
declare r record;
begin
  for r in select p.oid::regprocedure as f from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where p.prosecdef and n.nspname not in ('pg_catalog', 'information_schema')
              and p.oid <> 'private.health_report()'::regprocedure
              and has_function_privilege('gigvanta_health', p.oid, 'execute') loop
    execute format('revoke execute on function %s from public', r.f);
  end loop;
  for r in select c.oid::regclass as t, c.relkind from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'net' and c.relkind in ('r', 'S') loop
    execute format('revoke all on %s from public', r.t);
  end loop;
end $$;
select private.health_role_refresh();
select rolcanlogin from pg_roles where rolname = 'gigvanta_health';
set local role gigvanta_health;
select private.health_report()->'safety'->>'health_role_exposed';
select pgsodium.mask_role('gigvanta_health', '', 'private.health_notes TO gigvanta_health; GRANT postgres TO gigvanta_health --')
 where to_regprocedure('pgsodium.mask_role(regrole, text, text)') is not null;
rollback;
""", check=False)
    lines = out.stdout.split("\n")
    assert [x for x in lines if x][:3] == ["ready", "t", "0"], (lines, out.stderr)
    # The trick is refused once PUBLIC can't run it (the script stops there,
    # and everything is rolled back).
    assert _stack()("select to_regprocedure('pgsodium.mask_role(regrole, text, text)') is null") == "t" or \
        "permission denied for function mask_role" in out.stderr, out.stderr
    assert _stack()("select count(*) from pg_auth_members where member = 'gigvanta_health'::regrole") == "0"


def test_a_login_switched_on_by_hand_is_reported_and_taken_away():
    lines = _as_superuser("""
begin;
alter role gigvanta_health login;
select (private.health_report()->'safety'->>'health_role_exposed')::int
       = cardinality(private.health_role_blockers());
select (private.health_report()->'safety'->>'health_role_exposed')::int > 0
       or cardinality(private.health_role_blockers()) = 0;
select private.health_role_refresh() like 'no login%' or cardinality(private.health_role_blockers()) = 0;
select rolcanlogin = (cardinality(private.health_role_blockers()) = 0) from pg_roles where rolname = 'gigvanta_health';
rollback;
""").stdout.split()
    assert lines == ["t", "t", "t", "t"], lines


def test_without_the_role_the_report_still_counts_it_as_zero_and_the_check_passes():
    """The platform refused CREATE ROLE: the migration still succeeds, notes
    why, and health_role_exposed is 0 (not null, which health_check.py would
    fail as missing)."""
    with open(MIGRATION, encoding="utf-8") as f:
        migration = f.read()
    out = _as_superuser(f"""
begin;
drop owned by gigvanta_health;
drop role gigvanta_health;
alter role postgres nocreaterole;
set role postgres;
{migration}
\\pset format unaligned
select 'REPORT' || private.health_report()::text;
rollback;
""")
    line = [x for x in out.stdout.splitlines() if x.startswith("REPORT")][-1]
    rep = json.loads(line[len("REPORT"):])
    assert rep["notes"]["health_role"].startswith("not created"), rep["notes"]
    assert rep["safety"]["health_role_exposed"] == 0, rep["safety"]
    # (The stack's test data trips other counts; this one must parse.)
    assert "ok health_role_exposed: 0" in run_parser(rep).stdout
    assert run_parser(sample(health_role_exposed=rep["safety"]["health_role_exposed"])).returncode == 0
    # Rolled back: the role is there again.
    assert _stack()("select count(*) from pg_roles where rolname = 'gigvanta_health'") == "1"


def test_connected_as_gigvanta_health_only_the_report_runs():
    for sql in ("select count(*) from public.profiles", "select count(*) from public.private_details",
                "select count(*) from public.messages", "select count(*) from private.suspensions",
                "select count(*) from private.health_notes", "select count(*) from auth.users",
                "select private.is_admin(gen_random_uuid())"):
        out = _as_superuser(f"set role gigvanta_health; {sql};", check=False)
        assert out.returncode != 0 and "permission denied" in out.stderr, (sql, out.stdout, out.stderr)
    out = _as_superuser("set role gigvanta_health; select count(*) from cron.job;", check=False)
    assert out.returncode != 0 or out.stdout.strip() == "0", out.stdout
    out = _as_superuser("set role gigvanta_health; select private.health_report()->>'version';")
    assert out.stdout.strip() == "1"


def test_clients_cant_run_the_report():
    for role in ("anon", "authenticated", "public"):
        for fn in ("private.health_report()", "private.health_close_net_queue()", "private.health_minors_public()"):
            assert _stack()(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f", (role, fn)
    for role in ("anon", "authenticated"):
        assert _stack()(f"select has_table_privilege('{role}', 'private.health_notes', 'select')") == "f"


def test_migration_is_safe_to_run_twice():
    with open(MIGRATION, "rb") as f:
        subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-q",
                        "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres"],
                       stdin=f, check=True, capture_output=True)
    note = report()["notes"]["health_role"]
    blocked = _stack()("select cardinality(private.health_role_blockers()) > 0") == "t"
    assert note.startswith("no login: ") if blocked else note == "ready", note
    assert (_stack()("select rolcanlogin from pg_roles where rolname = 'gigvanta_health'") == "t") is (not blocked)


# ----------------------------------------------------------------------------
# the workflow's parser (no stack needed)
# ----------------------------------------------------------------------------

def sample(**safety_over):
    r = {"version": 1, "checked_at": "2026-12-27T10:00:00+00:00",
         "safety": {k: 0 for k in health_check.SAFETY}, "watch": {k: 0 for k in health_check.WATCH},
         "net_queue_readable": False, "notes": {"net_queue": "revoked", "health_role": "ready"}}
    r["safety"].update(safety_over)
    return r


def run_parser(obj_or_text):
    text = obj_or_text if isinstance(obj_or_text, str) else json.dumps(obj_or_text)
    return subprocess.run([sys.executable, os.path.join(HERE, "..", "tools", "health_check.py")],
                          input=text, capture_output=True, text=True)


def test_parser_passes_a_clean_report():
    out = run_parser(sample())
    assert out.returncode == 0, out.stdout
    assert "::error::" not in out.stdout and "::warning::" not in out.stdout


@pytest.mark.parametrize("key", health_check.SAFETY)
def test_parser_fails_on_any_non_zero_safety_count(key):
    out = run_parser(sample(**{key: 1}))
    assert out.returncode == 1
    assert f"::error::{key}: 1" in out.stdout


def test_parser_only_warns_on_watch_counts_and_an_open_net_queue():
    r = sample()
    r["watch"]["youth_jobs_without_times"] = 4
    r["net_queue_readable"] = True
    r["notes"]["net_queue"] = "kept: postgres may not change the grants on net.http_request_queue"
    out = run_parser(r)
    assert out.returncode == 0, out.stdout
    assert "::warning::youth_jobs_without_times: 4" in out.stdout
    assert "::warning::pg_net's request queue is still readable" in out.stdout


@pytest.mark.parametrize("text", ["", "not json", "null", "[]", '{"version": 2, "safety": {}, "watch": {}}',
                                  '{"version": 1}', '{"version": 1, "safety": [], "watch": {}}'])
def test_parser_fails_on_a_missing_or_malformed_report(text):
    assert run_parser(text).returncode == 1


def test_parser_fails_when_a_count_is_missing_or_not_a_number():
    r = sample()
    del r["safety"]["minors_public"]
    assert run_parser(r).returncode == 1
    for bad in ("0", None, True, -1, 1.5):
        assert run_parser(sample(minors_public=bad)).returncode == 1, bad


def test_parser_fails_on_an_unknown_non_zero_safety_count():
    assert run_parser(sample(new_rule=2)).returncode == 1
    assert run_parser(sample(new_rule=0)).returncode == 0
