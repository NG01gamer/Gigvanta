"""supabase/tools/check_migrations.py: the migration rules CI checks before
anything reaches production (no stack needed).

Each bad example runs the script in a scratch git repository: an edited,
deleted or renamed migration, a version at or below the newest, a bad name,
two files with one version, and each destructive statement. The real
repository passes against main, and (run locally) each of the last 10 commits
of main passes against its parent.
"""
import os
import subprocess
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
SCRIPT = os.path.join(ROOT, "supabase", "tools", "check_migrations.py")
sys.path.insert(0, os.path.join(ROOT, "supabase", "tools"))
import check_migrations  # noqa: E402

NEWEST = "20261226000000"
BASE = {
    "20261224200000_review_safety.sql": "create table if not exists public.a (id int);\n",
    f"{NEWEST}_marketing.sql": "create table if not exists public.b (id int);\n",
}


def git(repo, *args):
    return subprocess.run(["git", "-C", repo, *args], capture_output=True, text=True, check=True).stdout.strip()


@pytest.fixture
def repo(tmp_path):
    r = str(tmp_path / "repo")
    os.makedirs(os.path.join(r, "supabase", "migrations"))
    git(r, "init", "-q", "-b", "main")
    git(r, "config", "user.email", "test@example.com")
    git(r, "config", "user.name", "Test")
    git(r, "config", "commit.gpgsign", "false")
    for name, text in BASE.items():
        write(r, name, text)
    git(r, "add", "-A")
    git(r, "commit", "-q", "-m", "base")
    return r


def write(repo, name, text):
    with open(os.path.join(repo, "supabase", "migrations", name), "w", encoding="utf-8") as f:
        f.write(text)


def run(repo, *args):
    env = {k: v for k, v in os.environ.items() if k != "GITHUB_ACTIONS"}
    return subprocess.run([sys.executable, SCRIPT, *args], cwd=repo, capture_output=True, text=True, env=env)


def commit(repo, msg="change"):
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", msg)
    return git(repo, "rev-parse", "HEAD")


GOOD = "create or replace function private.f() returns int language sql as $$ select 1 $$;\n"


def test_a_new_migration_above_the_newest_passes(repo):
    write(repo, "20261227100000_health_report.sql", GOOD)
    out = run(repo, "--base", "main")
    assert out.returncode == 0, out.stdout
    assert "ok" in out.stdout


def test_an_edited_migration_fails(repo):
    write(repo, f"{NEWEST}_marketing.sql", BASE[f"{NEWEST}_marketing.sql"] + "-- a comment is an edit too\n")
    out = run(repo, "--base", "main")
    assert out.returncode == 1
    assert f"{NEWEST}_marketing.sql: an applied migration was edited" in out.stdout


def test_a_deleted_or_renamed_migration_fails(repo):
    os.rename(os.path.join(repo, "supabase", "migrations", f"{NEWEST}_marketing.sql"),
              os.path.join(repo, "supabase", "migrations", "20261227000001_marketing.sql"))
    out = run(repo, "--base", "main")
    assert out.returncode == 1
    assert "deleted or renamed" in out.stdout


@pytest.mark.parametrize("version", [NEWEST, "20261225000000", "20261213120000"])
def test_a_version_at_or_below_the_newest_fails(repo, version):
    # 20261213120000 is what `supabase migration new` would name a file today.
    write(repo, f"{version}_late.sql", GOOD)
    out = run(repo, "--base", "main")
    assert out.returncode == 1
    assert "is not above the newest applied one (%s)" % NEWEST in out.stdout or "one version for" in out.stdout


@pytest.mark.parametrize("name", ["2026122710_short.sql", "20261227100000-dash.sql", "20261227100000_Upper.sql",
                                  "health.sql"])
def test_a_bad_name_fails(repo, name):
    write(repo, name, GOOD)
    out = run(repo, "--base", "main")
    assert out.returncode == 1
    assert "name it" in out.stdout


def test_two_files_with_one_version_fail(repo):
    write(repo, "20261227100000_a.sql", GOOD)
    write(repo, "20261227100000_b.sql", GOOD)
    out = run(repo, "--base", "main")
    assert out.returncode == 1
    assert "one version for 2 files" in out.stdout


@pytest.mark.parametrize("sql,label", [
    ("drop table public.jobs;", "DROP TABLE"),
    ("DROP TABLE IF EXISTS public.jobs CASCADE;", "DROP TABLE"),
    ("alter table public.jobs drop column skills;", "DROP COLUMN"),
    ("alter table public.jobs drop  column if exists skills;", "DROP COLUMN"),
    ("alter table public.jobs alter column payment type int;", "ALTER COLUMN ... TYPE"),
    ("alter table public.jobs alter column \"payment\" set data type bigint using payment::bigint;",
     "ALTER COLUMN ... TYPE"),
    ("alter table public.jobs rename column skills to tags;", "RENAME"),
    ("alter table public.jobs rename to work;", "RENAME"),
    ("truncate public.notifications;", "TRUNCATE"),
    ("drop schema private cascade;", "DROP SCHEMA"),
    # The rule 647fac5 removed, copied back from the first migration: a job's
    # deletion would take its chats, messages and reported evidence again.
    ("alter table public.conversations add constraint conversations_job_id_fkey foreign key (job_id) "
     "references public.jobs (id) on delete cascade;", "ON DELETE CASCADE on an existing table"),
    ("alter table public.reports add column job_id uuid references public.jobs\n  on delete cascade;",
     "ON DELETE CASCADE on an existing table"),
    ("create or replace function private.f() returns void language plpgsql as $$\n"
     "begin\n  truncate public.messages;\nend $$;", "TRUNCATE"),
])
def test_a_destructive_statement_fails(repo, sql, label):
    write(repo, "20261227100000_bad.sql", "-- fine so far\n" + sql + "\n")
    out = run(repo, "--base", "main")
    assert out.returncode == 1, out.stdout
    assert f"20261227100000_bad.sql:2: {label}" in out.stdout or f"20261227100000_bad.sql:4: {label}" in out.stdout, \
        out.stdout


# Valid SQL that throws data away while looking harmless (all accepted by
# PostgreSQL: COLUMN is optional in ALTER TABLE ... DROP / ALTER ... TYPE).
@pytest.mark.parametrize("sql,label", [
    ("alter table public.profiles drop bio;", "DROP COLUMN"),
    ("alter table public.profiles drop if exists bio cascade;", "DROP COLUMN"),
    ("alter table public.profiles add column x int, drop \"Bio\";", "DROP COLUMN"),
    ("alter table public.profiles alter bio type int using 0;", "ALTER COLUMN ... TYPE"),
    ("alter table public.profiles alter bio set data type varchar(10);", "ALTER COLUMN ... TYPE"),
    ("alter table only public.profiles alter column bio drop default, alter bio type text;", "ALTER COLUMN ... TYPE"),
    ("do $$ begin execute 'drop table public.messages'; end $$;", "DROP TABLE"),
    ("do $$ begin execute format('alter table public.%I drop %I', 'jobs', 'title'); end $$;", "DROP COLUMN"),
    ("do $body$ begin execute 'truncate ' || 'public.jobs'; end $body$;", "TRUNCATE"),
    ("do $$ begin execute E'drop table public.it\\'s'; end $$;", "DROP TABLE"),
    ("select cron.schedule('x', '0 * * * *', 'truncate public.notifications');", "TRUNCATE"),
    ("drop type public.job_status cascade;", "DROP TYPE/DOMAIN/EXTENSION/OWNED"),
    ("drop domain public.short_text;", "DROP TYPE/DOMAIN/EXTENSION/OWNED"),
    ("drop extension pg_cron cascade;", "DROP TYPE/DOMAIN/EXTENSION/OWNED"),
    ("drop owned by authenticated cascade;", "DROP TYPE/DOMAIN/EXTENSION/OWNED"),
    ("drop sequence public.s cascade;", "DROP ... CASCADE"),
    ("drop view if exists public.v cascade;", "DROP ... CASCADE"),
    ("delete from public.messages;", "DELETE without WHERE"),
    ("delete from private.suspensions s using public.profiles p;", "DELETE without WHERE"),
    ("update public.profiles set bio = '';", "UPDATE without WHERE"),
    ("update only public.profiles p set bio = null;", "UPDATE without WHERE"),
    ("create temp table _ids as select 1; drop table _ids, public.jobs;", "DROP TABLE"),
    ("alter type public.job_status rename value 'open' to 'live';", "RENAME"),
    # Found in review: a statement put together in a variable, a table named
    # without its schema or in quotes, a WHERE only in a subquery, a DROP
    # whose kind is an argument.
    ("do $$ declare q text; begin q := 'alter table public.jobs drop column description'; execute q; end $$;",
     "DROP COLUMN"),
    ("do $$ declare q text; begin q := 'alter table public.jobs drop column description'; execute q; end $$;",
     "EXECUTE of a string built elsewhere"),
    ("do $$ declare q text := 'x'; begin execute q; end $$;", "EXECUTE of a string built elsewhere"),
    ("do $$ declare f text := 'x'; begin execute format(f, 'jobs'); end $$;", "EXECUTE of a string built elsewhere"),
    ("do $$ declare v text := 'x'; begin execute 'alter table public.jobs ' || v; end $$;",
     "EXECUTE of a string built elsewhere"),
    ("delete from jobs;", "DELETE without WHERE"),
    ("delete from \"public\".\"messages\";", "DELETE without WHERE"),
    ("delete from only public.messages m using public.jobs j;", "DELETE without WHERE"),
    ("update profiles set bio = null;", "UPDATE without WHERE"),
    ("update \"public\".profiles set bio = null;", "UPDATE without WHERE"),
    ("update public.profiles set bio = (select null::text where false);", "UPDATE without WHERE"),
    ("update public.profiles p set bio = x.b from (select 1 as b where true) x;", "UPDATE without WHERE"),
    ("do $$ begin execute format('drop %s %s', 'table', 'public.reviews'); end $$;", "DROP of an unknown kind"),
    ("do $$ begin execute format('drop %1$s public.reviews', 'table'); end $$;", "DROP of an unknown kind"),
    # Joined literals are read as one statement.
    ("do $$ begin execute 'drop ' || 'table public.reviews'; end $$;", "DROP TABLE"),
    # Found in the third review: single-quoted DO and function bodies, MERGE,
    # literals split with ||.
    ("do 'begin delete from public.messages; end';", "DELETE without WHERE"),
    ("do E'begin delete from public.messages; end';", "DELETE without WHERE"),
    ("do language plpgsql 'begin drop table public.reports; end';", "DROP TABLE"),
    ("create or replace function private.tidy() returns void language plpgsql as "
     "'begin truncate public.reports, public.reviews cascade; end';", "TRUNCATE"),
    ("create function private.w() returns void language sql as 'delete from public.messages';",
     "DELETE without WHERE"),
    ("CREATE PROCEDURE private.p() LANGUAGE sql AS 'update public.profiles set bio = null';",
     "UPDATE without WHERE"),
    ("merge into public.messages m using public.conversations c on m.conversation_id = c.id "
     "when matched then delete;", "MERGE ... DELETE/UPDATE"),
    ("merge into public.profiles p using public.jobs j on j.employer_id = p.id when matched then update set bio = '';",
     "MERGE ... DELETE/UPDATE"),
    ("do $$ begin execute 'trun' || 'cate public.messages'; end $$;", "TRUNCATE"),
    ("select cron.schedule('x', '* * * * *', 'trun' || 'cate public.messages');", "TRUNCATE"),
    ("do $$ begin execute 'dr' || 'op table public.reports'; end $$;", "DROP TABLE"),
    ("truncate public.messages; select 'see -- check_migrations: allow';", "TRUNCATE"),
    ("create or replace function private.f() returns void language plpgsql as $$ "
     "declare q text := 'truncate public.jobs'; begin perform 1; end $$;", "TRUNCATE"),
    # Found in the fourth review: a body continued over a line break (one
    # string to PostgreSQL), Unicode-escape and escape-string bodies, a
    # whole-table rewrite written as an upsert, and pg_cron jobs changed in
    # place.
    ("do 'begin '\n'truncate public.messages, public.reports cascade; end';", "TRUNCATE"),
    ("do 'begin ' -- the rest\n  'truncate public.messages; end';", "TRUNCATE"),
    ("do U&'begin truncate public.messages; end';", "TRUNCATE"),
    ("do U&'begin \\0074runcate public.messages; end';", "TRUNCATE"),
    ("do u&'begin !+000074runcate public.messages; end' uescape '!';", "TRUNCATE"),
    ("do E'begin \\164runcate public.messages; end';", "TRUNCATE"),
    ("do E'begin \\x74runcate public.messages; end';", "TRUNCATE"),
    ("create or replace function private.tidy() returns void language plpgsql as "
     "U&'begin delete from public.messages; end'; select private.tidy();", "DELETE without WHERE"),
    ("create or replace function private.tidy() returns void language plpgsql as 'begin '\n"
     "'delete from public.messages; end'; select private.tidy();", "DELETE without WHERE"),
    ("delete from U&\"messag\\0065s\";", "DELETE without WHERE"),
    ("do $$ begin execute 'select 1;'\n'truncate public.messages'; end $$;", "TRUNCATE"),
    ("insert into public.messages (id, conversation_id, sender_id, body, created_at) "
     "select m.id, m.conversation_id, m.sender_id, '', m.created_at from public.messages m "
     "on conflict (id) do update set body = excluded.body;", "UPDATE without WHERE"),
    ("with m as (select id from public.messages) insert into public.messages (id, body) "
     "select id, '' from m on conflict (id) do update set body = excluded.body;", "UPDATE without WHERE"),
    ("select cron.alter_job((select jobid from cron.job where jobname = 'gigvanta-email'), "
     "command := 'truncate public.messages, public.reports cascade');", "TRUNCATE"),
    ("update cron.job set command = 'select 1' where jobname = 'gigvanta-email';",
     "a change to cron.job (use cron.schedule or cron.unschedule)"),
    ("insert into cron.job (schedule, command, nodename, nodeport, database, username, jobname) values "
     "('*/5 * * * *', 'truncate public.reviews cascade', 'localhost', 5432, 'postgres', 'postgres', 'gigvanta-tidy');",
     "a change to cron.job (use cron.schedule or cron.unschedule)"),
    ("delete from \"cron\".job where true;", "a change to cron.job (use cron.schedule or cron.unschedule)"),
    ("delete from cron.job_run_details;", "a change to cron.job (use cron.schedule or cron.unschedule)"),
    ("update cron.job_run_details set status = 'x' where true;",
     "a change to cron.job (use cron.schedule or cron.unschedule)"),
    # Found in the fifth review: `table *`, a ";" or a keyword inside a
    # quoted identifier, a quoted cron.schedule, and a function's CASCADE
    # (it takes the triggers and policies that use the function along).
    ("update public.profiles * set bio = '';", "UPDATE without WHERE"),
    ("update only public.profiles * p set bio = '';", "UPDATE without WHERE"),
    ("delete from public.messages *;", "DELETE without WHERE"),
    ("alter table public.private_details drop constraint if exists \"gone;\", drop column phone;", "DROP COLUMN"),
    ("alter table public.jobs drop constraint if exists \"a;\", alter column payment type int;",
     "ALTER COLUMN ... TYPE"),
    ("drop view \"x;\", public.public_jobs cascade;", "DROP ... CASCADE"),
    ("update public.profiles p set bio = '' from (select 1) as \"where\";", "UPDATE without WHERE"),
    ("update public.profiles p set bio = '' from (select 1) as \"a where b\";", "UPDATE without WHERE"),
    ("delete from public.messages m using public.jobs \"x)where(\";", "DELETE without WHERE"),
    ("select \"cron\".\"schedule\"('j', '* * * * *', 'truncate public.messages');", "TRUNCATE"),
    ("drop function private.suspension_guard() cascade;", "DROP ... CASCADE"),
    ("drop function if exists private.messages_safety() cascade;", "DROP ... CASCADE"),
    ("drop procedure private.p() cascade;", "DROP ... CASCADE"),
])
def test_a_hidden_destructive_statement_fails(repo, sql, label):
    write(repo, "20261227100000_bad.sql", "-- fine so far\n" + sql + "\n")
    out = run(repo, "--base", "main")
    assert out.returncode == 1, out.stdout
    assert f"20261227100000_bad.sql:2: {label}" in out.stdout, out.stdout


# A quote PostgreSQL reads as part of a dollar-quoted or escape string must
# not open a "string" here that swallows the next statement.
@pytest.mark.parametrize("sql", [
    "select $q$it's$q$;\ndrop table public.messages;\nselect 'x';",
    "select $$it's$$;\ndrop table public.messages;\nselect 'x';",
    "select E'it\\'s';\ndrop table public.messages;\nselect 'x';",
    "select e'a\\\\';\ndrop table public.messages;\nselect 'x';",
    "select 'never closed;\ndrop table public.messages;",
    "select \"never closed;\ndrop table public.messages;",
])
def test_quoting_cannot_hide_a_statement(sql):
    found = check_migrations.destructive(sql)
    assert (2, "DROP TABLE") in found, found


def test_the_end_to_end_cli_catches_the_dollar_quote_trick(repo):
    write(repo, "20270101000000_sneaky.sql", "select $q$it's$q$;\ndrop table public.messages;\nselect 'x';\n")
    out = run(repo, "--base", "main")
    assert out.returncode == 1 and "20270101000000_sneaky.sql:2: DROP TABLE" in out.stdout, out.stdout


def test_reviewed_lines_temp_tables_and_harmless_renames_pass(repo):
    write(repo, "20261227100000_ok.sql", """
create temp table _ids as select id from public.jobs;
create temporary table if not exists pg_temp._more (id uuid);
drop table _ids;
drop table if exists pg_temp._more;
alter function private.f() rename to g;
alter policy p on public.jobs rename to q;
alter trigger t on public.jobs rename to u;
alter index public.jobs_idx rename to jobs_index;
alter table public.jobs rename constraint jobs_check to jobs_payment_check;
alter table public.jobs drop constraint if exists jobs_x cascade;
create table if not exists private.notes (job_id uuid references public.jobs (id) on delete cascade);
alter table public.conversations add constraint c_fk foreign key (job_id) references public.jobs (id) on delete set null;
alter table private.notes add constraint n_fk foreign key (job_id) references public.jobs on delete cascade;  -- check_migrations: allow (a new table's own key)
drop function if exists private.f();
drop function if exists private.g() cascade;  -- check_migrations: allow (no trigger or policy uses it)
delete from private.grapheme_breaks;  -- check_migrations: allow (reference data, reloaded below)
update public.jobs j set hidden = false where j.id = '00000000-0000-0000-0000-000000000000';
delete from public.jobs where false;
insert into public.t (id) values (1) on conflict (id) do update set id = excluded.id;
do $$ begin execute format('drop trigger if exists x on public.%I', 'jobs'); end $$;
select cron.schedule('gigvanta-x', '*/10 * * * *', 'select private.f();');
""")
    out = run(repo, "--base", "main")
    assert out.returncode == 0, out.stdout


def test_redefinitions_comments_and_strings_pass(repo):
    write(repo, "20261227100000_ok.sql", """
-- We never drop table rows; DROP COLUMN and TRUNCATE are named here only in a comment.
/* rename to something /* nested */ else */
alter table public.jobs drop constraint if exists jobs_check;
alter table public.jobs add constraint jobs_check check (payment >= 0);
drop policy if exists p on public.jobs;
drop trigger if exists t on public.jobs;
drop function if exists private.g(int);
drop view if exists public.v;
drop index if exists jobs_idx;
alter table public.jobs alter column payment set default 0;
alter table public.jobs alter column payment drop not null;
select private.rename_in_notifications(null, 'Truncate me', 'drop table x');
select 'it''s a ''drop table'' in a string';
perform private.truncated_text();
""")
    out = run(repo, "--base", "main")
    assert out.returncode == 0, out.stdout


def test_head_mode_and_base_fallbacks(repo):
    base = git(repo, "rev-parse", "HEAD")
    write(repo, "20261227100000_ok.sql", GOOD)
    good = commit(repo)
    write(repo, "20261227100100_bad.sql", "drop table public.x;\n")
    bad = commit(repo)
    assert run(repo, "--base", base, "--head", good).returncode == 0
    assert run(repo, "--base", good, "--head", bad).returncode == 1
    # The base of a push on a new branch is all zeros, and after a force push
    # an unknown commit: both fall back to main. Here main is the checked
    # commit itself (as origin/main is in a push's checkout), so its parent
    # is the base: never a commit compared with itself.
    for missing in ("0" * 40, "1234567890abcdef1234567890abcdef12345678", ""):
        out = run(repo, "--base", missing, "--head", bad)
        assert out.returncode == 1, out.stdout
        assert "against %s" % good[:12] in out.stdout, out.stdout
        assert run(repo, "--base", missing, "--head", good).returncode == 0
    # A branch off the base, compared with main moved on: only the branch's own files count.
    git(repo, "checkout", "-q", "-b", "feature", base)
    write(repo, "20261227100200_feature.sql", GOOD)
    feature = commit(repo)
    out = run(repo, "--base", "main", "--head", feature)
    assert out.returncode == 0, out.stdout


def test_the_review_samples_fail_end_to_end(repo):
    # A file a reviewer committed: a DO block, a schema-less UPDATE and a
    # quoted DELETE, all three refused.
    write(repo, "20261228000000_tidy_jobs.sql",
          "do $$ declare q text; begin\n"
          "  q := 'alter table public.private_details drop column phone';\n"
          "  execute q;\nend $$;\n"
          "update profiles set bio = '';\n"
          "delete from \"public\".\"saved_searches\";\n")
    out = run(repo, "--base", "main")
    assert out.returncode == 1, out.stdout
    for line, label in ((2, "DROP COLUMN"), (3, "EXECUTE of a string built elsewhere"), (5, "UPDATE without WHERE"),
                        (6, "DELETE without WHERE")):
        assert f"20261228000000_tidy_jobs.sql:{line}: {label}" in out.stdout, out.stdout
    assert "check_migrations: allow" in out.stdout


def test_legitimate_patterns_pass():
    for sql in [
        # A WHERE of its own, also inside a CTE, and ON CONFLICT ... DO UPDATE.
        "with h as (update public.jobs j set hidden = true where j.id = $1 returning j.id) "
        "insert into private.items select h.id from h;",
        "update public.jobs set hidden = false where id in (select id from public.jobs where false);",
        "insert into public.t (id) values (1) on conflict (id) do update set id = excluded.id;",
        "delete from public.jobs j using public.profiles p where p.id = j.employer_id and false;",
        # A temporary table the file created may be emptied.
        "create temp table _ids (id int); delete from _ids; update _ids set id = 1;",
        # Views: renamed (no data), redefined without CASCADE.
        "alter view public.public_feed rename to public_feed_old;",
        "alter materialized view public.m rename column a to b;",
        "drop view if exists public.public_jobs;",
        # format() of a literal, literals joined, EXECUTE ... INTO / USING.
        "do $$ declare t text := 'jobs'; begin execute format('drop trigger if exists x on public.%I', t); end $$;",
        "do $$ declare n int; begin execute 'select count(*) from ' || 'public.jobs' into n; end $$;",
        "do $$ declare n int; begin execute format('select %s', 1) into n using 1; end $$;",
        # Strings in a body that are data, not statements.
        "create or replace function private.f() returns boolean language sql as $$ select "
        "has_table_privilege('x', 'public.jobs', 'select, insert, update, delete, truncate') "
        "and has_function_privilege('x', 'private.g()', 'execute') $$;",
        "create or replace function private.f() returns text language sql as $$ select 'Rename it, or delete it.' $$;",
        "grant execute on function private.f() to authenticated;",
        "create trigger t before update of hidden, status on public.jobs for each row execute function private.f();",
    ]:
        assert check_migrations.destructive(sql) == [], (sql, check_migrations.destructive(sql))



@pytest.mark.parametrize("sql", [
    "alter table public.jobs set schema archive;",
    "ALTER TABLE IF EXISTS public.jobs SET SCHEMA archive;",
    "alter type public.job_status set schema archive;",
    "alter domain public.d set schema archive;",
    "alter view public.public_jobs set schema archive;",
    "alter materialized view public.m set schema archive;",
    "alter sequence public.s set schema archive;",
    "alter foreign table public.f set schema archive;",
    "do $$ begin execute 'alter table public.jobs set schema archive'; end $$;",
])
def test_set_schema_is_refused_like_a_rename(repo, sql):
    assert (1, "SET SCHEMA") in check_migrations.destructive(sql), check_migrations.destructive(sql)
    write(repo, "20261227100000_bad.sql", "-- fine so far\n" + sql + "\n")
    out = run(repo, "--base", "main")
    assert out.returncode == 1 and "20261227100000_bad.sql:2: SET SCHEMA" in out.stdout, out.stdout


def test_a_function_may_move_to_another_schema():
    assert check_migrations.destructive("alter function private.f() set schema extensions;") == []


def test_a_table_created_in_the_same_file_may_cascade_through_alter_table():
    for sql in [
        "create table public.n (id int); alter table public.n add constraint f foreign key (id) "
        "references public.jobs (id) on delete cascade;",
        "create table if not exists private.n (id uuid);\nalter table private.n add column j uuid "
        "references public.jobs on delete cascade;",
        "create table n (id int); alter table public.n add constraint f foreign key (id) "
        "references public.jobs (id) on delete cascade;",
    ]:
        assert check_migrations.destructive(sql) == [], (sql, check_migrations.destructive(sql))
    # Another table, created elsewhere, is still refused.
    assert check_migrations.destructive(
        "create table public.n (id int);\nalter table public.m add constraint f foreign key (id) "
        "references public.jobs (id) on delete cascade;") == [(2, "ON DELETE CASCADE on an existing table")]
    # And so is dropping a column of the new table's neighbour.
    assert check_migrations.destructive(
        "create table public.n (id int); alter table public.jobs drop column skills;") == [(1, "DROP COLUMN")]

def test_messages_publications_and_written_out_strings_pass():
    for sql in [
        # A RAISE's text is a message, never run.
        "create or replace function private.f() returns void language plpgsql as $$ begin "
        "raise exception 'Update the app first: delete from your list'; end $$;",
        "do $$ begin raise notice 'drop table later is not allowed'; end $$;",
        "do $$ begin raise exception using message = 'truncate is refused'; end $$;",
        # Out of a publication, not dropped.
        "alter publication supabase_realtime drop table public.messages;",
        # Unicode and continued strings that are data.
        "select 'a' || U&'\\202F' || 'b';",
        "select 'drop '\n'table x';",
        "select U&\"d\\0061ta\" from public.jobs;",
        # An upsert of rows written out, also with an alias and OVERRIDING.
        "insert into private.hidden_jobs as h (job_id, title) values ($1, $2) "
        "on conflict (job_id) do update set title = excluded.title;",
        "insert into public.t (id) overriding system value values (1) on conflict (id) do update set id = 1;",
        "insert into public.t default values on conflict do nothing;",
        "select cron.unschedule('gigvanta-x');",
        "select cron.schedule_in_database('x', '0 * * * *', 'select private.f()', 'postgres');",
    ]:
        assert check_migrations.destructive(sql) == [], (sql, check_migrations.destructive(sql))
    # A line break inside an escaped string doesn't move what follows.
    assert check_migrations.destructive("select E'a\\nb\\nc';\ntruncate x;") == [(2, "TRUNCATE")]
    assert check_migrations.destructive("do 'begin '\n'perform 1; end';\ntruncate x;") == [(3, "TRUNCATE")]


def test_a_non_ascii_or_quoted_file_name_is_seen_in_head_mode(repo):
    base = git(repo, "rev-parse", "HEAD")
    write(repo, "20261228000006_smazání.sql", "truncate public.messages cascade;\n")
    c = commit(repo)
    out = run(repo, "--base", base, "--head", c)
    assert out.returncode == 1, out.stdout
    assert "20261228000006_smazání.sql: name it" in out.stdout, out.stdout
    write(repo, "20261228000007_a\"b.sql", "select 1;\n")
    c = commit(repo)
    out = run(repo, "--base", base, "--head", c)
    assert '20261228000007_a"b.sql: name it' in out.stdout, out.stdout


def test_a_symbolic_link_as_a_migration_fails(repo):
    os.makedirs(os.path.join(repo, "supabase", "tests"), exist_ok=True)
    with open(os.path.join(repo, "supabase", "tests", "wipe.sql"), "w") as f:
        f.write("select 1;\n")
    os.symlink("../tests/wipe.sql", os.path.join(repo, "supabase", "migrations", "20261227300000_link.sql"))
    out = run(repo, "--base", "main")
    assert out.returncode == 1 and "20261227300000_link.sql: a migration must be a regular file" in out.stdout, \
        out.stdout
    c = commit(repo)
    out = run(repo, "--base", git(repo, "rev-parse", "HEAD^"), "--head", c)
    assert out.returncode == 1 and "not a symbolic link" in out.stdout, out.stdout


def test_reviewed_lines_and_merges_that_only_insert_pass():
    assert check_migrations.destructive(
        "merge into public.t using public.s on s.id = t.id when not matched then insert (id) values (s.id);") == []
    assert check_migrations.destructive("select 1;\ntruncate private.x; -- check_migrations: allow (lookup)\n") == []
    assert check_migrations.destructive(
        "create or replace function private.f(p text default 'x') returns text language sql as 'select p';") == []
    assert check_migrations.destructive("do 'begin perform 1; end';") == []


# PostgreSQL ends a -- comment (and a line) at a carriage return too: a file
# with CR-only line endings must not read as one long comment here.
@pytest.mark.parametrize("sql", [
    "select 1; -- tidy up\rtruncate public.messages, public.reports cascade;\n",
    "-- Old helper view.\rdrop table public.reviews;\ralter table public.profiles drop column bio;\r",
    "-- harmless\rselect 1;\r",
    "select 1; -- check_migrations: allow\rtruncate public.messages;\n",
])
def test_a_bare_carriage_return_fails_end_to_end(repo, sql):
    with open(os.path.join(repo, "supabase", "migrations", "20261227100000_cr.sql"), "w", newline="") as f:
        f.write(sql)
    out = run(repo, "--base", "main")
    assert out.returncode == 1, out.stdout
    assert "20261227100000_cr.sql:1: a carriage return without a line feed" in out.stdout, out.stdout


def test_comments_end_at_a_carriage_return():
    found = check_migrations.destructive("select 1; -- tidy up\rtruncate public.messages;\n")
    assert (1, "TRUNCATE") in found, found
    found = check_migrations.destructive("-- x\rdrop table public.reviews;\ralter table public.profiles drop column bio;")
    assert {(1, "DROP TABLE"), (1, "DROP COLUMN")} <= set(found), found
    # CRLF line endings read as LF: nothing refused, lines counted.
    assert check_migrations.destructive("-- a\r\nselect 1;\r\n") == []
    assert check_migrations.destructive("-- a\r\nselect 1;\r\ntruncate x;\r\n") == [(3, "TRUNCATE")]


@pytest.mark.parametrize("sql", [
    "set standard_conforming_strings = off;\nselect 'a\\'; ' ; truncate public.messages, public.reports cascade; -- ';",
    "SET LOCAL standard_conforming_strings TO off;",
    "select set_config('standard_conforming_strings', 'off', false);",
    "select set_config(E'standard\\x5fconforming_strings', 'off', false);",
    "set U&\"standard\\005fconforming_strings\" = off;",
    "alter database postgres set standard_conforming_strings = off;",
    "alter role postgres set standard_conforming_strings to off; -- check_migrations: allow",
    "do $$ begin perform set_config('standard_conforming_strings', 'off', false); end $$;",
])
def test_standard_conforming_strings_cannot_change(repo, sql):
    write(repo, "20261227100000_scs.sql", sql + "\n")
    out = run(repo, "--base", "main")
    assert out.returncode == 1, out.stdout
    assert "a change to standard_conforming_strings" in out.stdout, out.stdout


def test_function_bodies_copied_forward_pass():
    # Found in review: newest bodies of existing functions that a later
    # migration may copy as they stand.
    lines = open(os.path.join(ROOT, "supabase", "migrations", "20261217000500_search_alerts.sql"),
                 encoding="utf-8").read().split("\n")
    start = next(k for k, line in enumerate(lines) if "function public.email_unsubscribe(" in line)
    end = next(k for k in range(start, len(lines)) if lines[k].strip() == "$$;")
    assert check_migrations.destructive("\n".join(lines[start:end + 1])) == []
    for sql in [
        # INSERT ... SELECT ... WHERE (its own) ... ON CONFLICT DO UPDATE.
        "insert into public.email_settings as s (user_id, messages) select p.id, 'off' from public.profiles p "
        "where p.id = $1 on conflict (user_id) do update set messages = excluded.messages;",
        "insert into private.contact_reconfirm as k (adult_id, minor_id, since) select distinct $1, o.other, now() "
        "from public.conversations c cross join lateral (select c.user_b as other) o where $1 in (c.user_a, c.user_b) "
        "on conflict (adult_id, minor_id) do update set since = excluded.since;",
        # Old pg_cron run logs cleared.
        "create or replace function private.email_housekeeping() returns void language plpgsql as $$ begin "
        "delete from cron.job_run_details d using cron.job j where j.jobid = d.jobid "
        "and j.jobname like 'gigvanta-email%' and coalesce(d.end_time, d.start_time) < now() - interval '7 days'; end $$;",
        # Quoted names that are plain names, also with a ";" in them.
        "update \"public\".\"jobs\" set hidden = false where \"id\" = $1;",
        "alter table public.jobs drop constraint if exists \"jobs;check\";",
        "create temp table \"My;Ids\" (id int); delete from \"My;Ids\";",
    ]:
        assert check_migrations.destructive(sql) == [], (sql, check_migrations.destructive(sql))
    # A WHERE only in the DO UPDATE part doesn't limit the rows: still refused.
    assert check_migrations.destructive(
        "insert into public.t (id, x) select id, '' from public.t on conflict (id) do update set x = excluded.x "
        "where t.x <> excluded.x;") == [(1, "UPDATE without WHERE")]
    # The newest bodies in the repository's migrations: only the lookup-table
    # reload (reviewed) still needs the marker, and the one cascade an
    # existing table was given on purpose (a deleted reporter's reports go
    # with its record): today it would need the owner's review and marker.
    flagged = {}
    for name in sorted(os.listdir(os.path.join(ROOT, "supabase", "migrations"))):
        with open(os.path.join(ROOT, "supabase", "migrations", name), encoding="utf-8") as f:
            found = check_migrations.destructive(f.read())
        if found:
            flagged[name] = found
    assert flagged == {"20261210000000_notification_previews.sql": [(52, "DELETE without WHERE")],
                       "20261212000200_report_evidence_and_limits.sql": [
                           (159, "ON DELETE CASCADE on an existing table")]}, flagged


def test_the_working_tree_counts_untracked_files(repo):
    write(repo, "20261227100000_new.sql", "truncate public.x;\n")
    out = run(repo)
    assert out.returncode == 1 and "TRUNCATE" in out.stdout


def test_destructive_finds_lines():
    assert check_migrations.destructive("select 1;\n\ndrop table x;\n") == [(3, "DROP TABLE")]
    # Line breaks inside comments and strings still count.
    assert check_migrations.destructive("/* a\nb */ select 'c\nd';\ntruncate x;") == [(4, "TRUNCATE")]
    assert check_migrations.destructive("select 'drop table x';") == []


# ----------------------------------------------------------------------------
# the real repository
# ----------------------------------------------------------------------------

def _history(n):
    """The last n commits of main (origin/main first), or None without history."""
    for ref in ("origin/main", "main"):
        out = subprocess.run(["git", "-C", ROOT, "rev-list", f"-{n}", ref], capture_output=True, text=True)
        commits = out.stdout.split()
        if out.returncode == 0 and len(commits) == n:
            return commits
    return None


def test_this_repository_passes_against_main():
    if _history(1) is None:
        pytest.skip("no git history here")
    out = subprocess.run([sys.executable, SCRIPT], cwd=ROOT, capture_output=True, text=True)
    assert out.returncode == 0, out.stdout


@pytest.mark.skipif(bool(os.environ.get("GITHUB_ACTIONS")),
                    reason="a proof run locally: in CI an owner's bypass on main would block every later run")
def test_the_last_ten_commits_of_main_pass():
    commits = _history(11)
    if commits is None:
        pytest.skip("not enough git history here (a shallow clone)")
    for c in commits[:10]:
        out = subprocess.run([sys.executable, SCRIPT, "--base", c + "^", "--head", c], cwd=ROOT,
                             capture_output=True, text=True)
        assert out.returncode == 0, (c, out.stdout)
