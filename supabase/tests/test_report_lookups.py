"""Report lookups compare ids as uuids (20261215000000_report_lookups_by_uuid.sql).

private.reported_account found the sender of a deleted message by comparing
every profile's id as text, so one call read the whole profiles table; the
moderators' queue then ran past the statement timeout on a large table.
These tests check that it answers exactly as the text comparison did, and
that it stays fast however many profiles there are.

Each test works in one transaction that is rolled back, as supabase_admin
(the rows are written with triggers and foreign keys off), so nothing it adds
stays on the stack. Start the stack first (`supabase/dev/stack.sh up`), as
for test_backend.py.
"""
import json
import subprocess
import uuid

from test_backend import _db_scalar, rpc, worker

import os
DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")


def _admin_script(sql):
    """Runs a psql script as supabase_admin; returns its output lines."""
    out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                          "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                          "-U", "supabase_admin", "-d", "postgres"],
                         input=sql, capture_output=True, text=True)
    assert out.returncode == 0, out.stderr
    return [line for line in out.stdout.splitlines() if line.strip()]


def _uuids(n):
    return [str(uuid.uuid4()) for _ in range(n)]


def test_canonical_uuid_takes_only_the_form_uuid_text_writes():
    u = str(uuid.uuid4())
    cases = {u: u, u.upper(): None, "{" + u + "}": None, u.replace("-", ""): None,
             " " + u: None, u + " ": None, "not-a-uuid": None, "": None}
    for text, expected in cases.items():
        got = _db_scalar(f"select private.canonical_uuid('{text}')")
        assert got == (expected or ""), (text, got)
    assert _db_scalar("select private.canonical_uuid(null) is null") == "t"
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_function_privilege('{role}', 'private.canonical_uuid(text)', 'execute')") == "f"
    assert rpc("canonical_uuid", {"p_text": u}, worker()).status_code == 404


def test_reported_account_answers_as_the_text_comparison_did():
    sender, gone_sender, kept_id = _uuids(3)
    live_msg, kept_msg, upper_msg, junk_msg, no_sender_msg, unknown_sender_msg, no_copy_msg = _uuids(7)
    stranger = str(uuid.uuid4())
    copies = [(kept_msg, sender), (upper_msg, sender.upper()), (junk_msg, "not-a-uuid"),
              (no_sender_msg, None), (unknown_sender_msg, gone_sender)]
    kept_rows = ",\n".join(
        f"('{kept_id}', 'reported_message', "
        f"'{json.dumps({'id': m, **({'sender_id': s} if s else {})})}'::jsonb)" for m, s in copies)
    cases = [("user", sender, sender), ("user", stranger, None),
             ("message", live_msg, sender), ("message", kept_msg, sender),
             ("message", upper_msg, None), ("message", junk_msg, None), ("message", no_sender_msg, None),
             ("message", unknown_sender_msg, None), ("message", no_copy_msg, None),
             ("job", live_msg, None), ("post", kept_msg, None)]
    selects = "\nunion all\n".join(
        f"select '{k}', '{t}', coalesce(private.reported_account('{k}', '{t}')::text, '-'), "
        # what the comparison as text gave
        f"coalesce((case '{k}' when 'user' then (select id from public.profiles where id = '{t}') "
        f"when 'message' then coalesce((select sender_id from public.messages where id = '{t}'), "
        f"(select p.id from public.profiles p where p.id::text = "
        f"private.retained_report_target('message', '{t}') ->> 'sender_id')) end)::text, '-')"
        for k, t, _ in cases)
    lines = _admin_script(f"""
begin;
set local session_replication_role = replica;
insert into public.profiles (id, role, display_name) values ('{sender}', 'worker', 'Lookup test');
insert into public.messages (id, conversation_id, sender_id, body)
values ('{live_msg}', gen_random_uuid(), '{sender}', 'Still here');
insert into private.retained_records (account_id, kind, record) values
{kept_rows};
{selects};
rollback;
""")
    got = {(k, t): (new, old) for k, t, new, old in (line.split("|") for line in lines)}
    for kind, target, expected in cases:
        new, old = got[(kind, target)]
        assert new == (expected or "-"), (kind, target, new)
        assert new == old, (kind, target, new, old)


def test_reported_account_is_fast_with_many_profiles():
    """A deleted message's sender is found by the primary key: with 100,000
    more profiles a call takes well under a millisecond here. Comparing as
    text it took about 820 ms a call."""
    lines = _admin_script("""
begin;
set local session_replication_role = replica;
insert into public.profiles (id, role, display_name)
select gen_random_uuid(), 'worker', 'Lookup size test' from generate_series(1, 100000);
create temp table lookup_messages on commit drop as
select gen_random_uuid() as id, (select id from public.profiles where display_name = 'Lookup size test'
                                  order by id offset 50000 limit 1) as sender
  from generate_series(1, 20);
insert into private.retained_records (account_id, kind, record)
select gen_random_uuid(), 'reported_message', jsonb_build_object('id', id, 'sender_id', sender)
  from lookup_messages;
select clock_timestamp() as t0 \\gset
select count(*) filter (where private.reported_account('message', id) = sender) from lookup_messages;
select extract(epoch from clock_timestamp() - :'t0'::timestamptz) * 1000 / 20;
rollback;
""")
    found, ms_per_call = int(lines[-2]), float(lines[-1])
    assert found == 20
    assert ms_per_call < 20, f"{ms_per_call:.1f} ms a call"


def test_a_malformed_deleting_account_setting_matches_no_account():
    """keep_reported_row reads the account being deleted from a setting; a
    value that isn't a uuid's text matches no account, as before, and is no
    error: the row is deleted and nothing is kept."""
    emp, job = _uuids(2)
    lines = _admin_script(f"""
begin;
set local session_replication_role = replica;
insert into public.profiles (id, role, display_name) values ('{emp}', 'employer', 'Lookup test');
set local session_replication_role = origin;
insert into public.jobs (id, employer_id, title, category, location, payment, status)
values ('{job}', '{emp}', 'Lookup test job', 'Tutoring', 'Praha 2', 200, 'draft');
select set_config('gigvanta.deleting_account', 'NOT-A-UUID', true) is not null;
delete from public.jobs where id = '{job}';
select 'left ' || count(*) from public.jobs where id = '{job}';
select 'kept ' || count(*) from private.retained_records where record ->> 'id' = '{job}';
rollback;
""")
    assert "left 0" in lines and "kept 0" in lines, lines
