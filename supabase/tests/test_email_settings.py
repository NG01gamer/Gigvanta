"""Email settings and stop links (20261216000000_email_settings.sql).

Every account gets emails about applications, messages and its account until
it turns a group off, on the website or with the stop link in an email. The
stop link works without signing in: it carries a token signed by the server.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import os
import re
import subprocess
import uuid

import pytest

from test_backend import worker, employer, get, post, patch, rpc, ok, _db_scalar, PASSWORD
from email_kit import reapply_later

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")


def _upsert(user, body):
    return post("email_settings", body, user, params={"on_conflict": "user_id"},
                prefer="resolution=merge-duplicates,return=representation")


# ----------------------------------------------------------------------------
# settings
# ----------------------------------------------------------------------------

def test_no_row_until_something_changes():
    u = worker()
    assert ok(get("email_settings", u)) == []


def test_upsert_own_row_keeps_the_other_groups_on():
    u = worker()
    row = ok(_upsert(u, {"messages": "off"}))[0]
    assert (row["applications"], row["messages"], row["account"]) == ("on", "off", "on")
    row = ok(_upsert(u, {"account": "off"}))[0]
    assert (row["messages"], row["account"]) == ("off", "off")


def test_cannot_write_or_read_someone_elses_row():
    a, b = worker(), employer()
    assert _upsert(a, {"user_id": b.id, "messages": "off"}).status_code in (401, 403)
    ok(_upsert(b, {"messages": "off"}))
    assert ok(get("email_settings", a, params={"user_id": f"eq.{b.id}"})) == []


def test_anon_sees_nothing_and_bad_values_are_refused():
    assert get("email_settings").status_code in (401, 403)
    u = worker()
    assert _upsert(u, {"messages": "daily"}).status_code == 400
    assert _upsert(u, {"messages": "off", "created_at": "2000-01-01T00:00:00Z"}).status_code in (401, 403)


def test_times_are_set_by_the_server():
    u = worker()
    first = ok(_upsert(u, {"messages": "off"}))[0]
    second = ok(_upsert(u, {"messages": "on"}))[0]
    assert second["created_at"] == first["created_at"] and second["updated_at"] >= first["updated_at"]


# ----------------------------------------------------------------------------
# stop links
# ----------------------------------------------------------------------------

def token(user):
    return _db_scalar(f"select private.email_stop_token('{user.id}')")


def stop(tok, group):
    return rpc("email_unsubscribe", {"p_token": tok, "p_group": group}, None)   # anon key only


def settings_of(user):
    return _db_scalar(f"select coalesce((select applications||','||messages||','||account from public.email_settings "
                      f"where user_id = '{user.id}'), 'none')")


def test_token_shape_and_round_trip():
    u = worker()
    t = token(u)
    assert re.fullmatch(r"[A-Za-z0-9_-]{44}", t) and t == token(u)
    assert _db_scalar(f"select private.email_token_user('{t}')") == u.id


def test_good_token_turns_one_group_or_all_off_for_that_account_only():
    a, b = worker(), worker()
    assert ok(stop(token(a), "messages")) == {"group": "messages"}
    assert settings_of(a) == "on,off,on" and settings_of(b) == "none"
    assert ok(stop(token(a), "all")) == {"group": "all"}
    assert settings_of(a) == "off,off,off"


def test_damaged_or_foreign_tokens_and_bad_groups_are_refused():
    a, b = worker(), worker()
    t = token(a)
    flipped = t[:20] + ("A" if t[20] != "A" else "B") + t[21:]
    forged = _db_scalar(f"select translate(encode('\\x01'::bytea || uuid_send('{b.id}') || "
                        f"substring(decode(translate('{t}', '-_', '+/'), 'base64') from 18 for 16), 'base64'), '+/', '-_')")
    for bad in (flipped, t[:-1], forged, "", "x" * 44, None):
        r = stop(bad, "messages")
        assert r.status_code == 403 and r.json()["hint"] == "bad_link", (bad, r.text)
    for group in ("daily", None):
        r = stop(t, group)
        assert r.status_code == 400 and r.json()["hint"] == "bad_group", group
    assert settings_of(b) == "none"


def test_stop_link_of_a_deleted_account_answers_without_writing():
    u = worker()
    t = token(u)
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, u)) == "deleted"
    assert ok(stop(t, "account")) == {"group": "account"}
    nil = _db_scalar("select private.email_stop_token('00000000-0000-0000-0000-000000000000')")
    assert ok(stop(nil, "all")) == {"group": "all"}
    assert _db_scalar(f"select count(*) from public.email_settings where user_id = '{u.id}'") == "0"


@pytest.mark.parametrize("role", ["anon", "authenticated"])
def test_only_the_stop_rpc_is_open_to_clients(role):
    assert _db_scalar(f"select has_function_privilege('{role}', 'public.email_unsubscribe(text, text)', 'execute')") == "t"
    for fn in ("private.email_stop_token(uuid)", "private.email_token_user(text)"):
        assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f"
    assert _db_scalar(f"select has_table_privilege('{role}', 'private.email_config', 'select')") == "f"


# ----------------------------------------------------------------------------
# the record of each email, the export and account deletion
# ----------------------------------------------------------------------------

EXPORT_KEYS = {"format", "exported_at", "account", "profile", "private_details", "jobs", "applications",
               "conversations", "messages", "reviews_written", "reviews_received", "transactions", "saved_jobs",
               "blocked_users", "reports", "posts", "post_comments", "post_likes", "notifications", "verification"}
MIGRATIONS = os.path.join(os.path.dirname(__file__), "..", "migrations")
SETTINGS_MIGRATION = os.path.join(MIGRATIONS, "20261216000000_email_settings.sql")


def test_export_keeps_every_key_and_adds_emails():
    u = worker()
    data = ok(rpc("export_my_data", {}, u))
    assert EXPORT_KEYS | {"email_settings", "emails"} <= set(data)
    assert data["email_settings"] == {"applications": "on", "messages": "on", "account": "on", "updated_at": None}
    assert data["emails"] == []
    _db_scalar(f"insert into private.emails (user_id, grp, item_count, state, created_at) "
               f"values ('{u.id}', 'messages', 2, 'sent', now())")
    e = ok(rpc("export_my_data", {}, u))["emails"]
    assert [(x["group"], x["item_count"], x["state"]) for x in e] == [("messages", 2, "sent")]
    assert set(e[0]) == {"group", "item_count", "state", "created_at", "sent_at"}
    assert _db_scalar("select array_to_string(proconfig, ',') from pg_proc "
                      "where oid = 'public.export_my_data()'::regprocedure") == 'search_path=""'


def test_export_shows_the_own_settings():
    u = worker()
    ok(_upsert(u, {"account": "off"}))
    got = ok(rpc("export_my_data", {}, u))["email_settings"]
    assert (got["applications"], got["messages"], got["account"]) == ("on", "on", "off") and got["updated_at"]


def test_newest_export_keeps_every_key_any_earlier_one_had():
    bodies = []
    for name in sorted(os.listdir(MIGRATIONS)):
        sql = open(os.path.join(MIGRATIONS, name), encoding="utf-8").read()
        for m in re.finditer(r"create or replace function public\.export_my_data\(\)(.*?)\$\$;", sql, re.S):
            bodies.append((name, set(re.findall(r"'([a-z_]+)',", m.group(1)))))
    newest_name, newest = bodies[-1]
    for name, keys in bodies[:-1]:
        assert keys <= newest, f"{newest_name} lost {sorted(keys - newest)} from {name}"


def test_the_record_holds_no_address_subject_or_content():
    cols = _db_scalar("select string_agg(column_name, ',' order by column_name) from information_schema.columns "
                      "where table_schema = 'private' and table_name = 'emails'")
    assert cols == "batch_id,batch_index,created_at,error,grp,id,item_count,resend_id,sent_at,state,updated_at,user_id"


def test_every_foreign_key_has_an_index():
    missing = _db_scalar("""
      select coalesce(string_agg(c.conrelid::regclass || '.' || a.attname, ','), '')
        from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
       where c.contype = 'f' and c.conrelid in ('public.email_settings'::regclass, 'private.emails'::regclass,
             'private.email_items'::regclass, 'private.email_batches'::regclass)
         and not exists (select 1 from pg_index i where i.indrelid = c.conrelid and i.indkey[0] = c.conkey[1])""")
    assert missing == ""


def test_deleting_the_account_removes_its_email_rows():
    u = worker()
    ok(post("email_settings", {"messages": "off"}, u, params={"on_conflict": "user_id"},
            prefer="resolution=merge-duplicates"))
    nid = _db_scalar(f"insert into public.notifications (user_id, kind, title, body) values ('{u.id}', 'verification', "
                     f"'Verification approved', 'x') returning id")
    eid = _db_scalar(f"insert into private.emails (user_id, grp, item_count, state, created_at) "
                     f"values ('{u.id}', 'account', 1, 'sent', now()) returning id")
    _db_scalar(f"insert into private.email_items values ('{nid}', '{eid}')")
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, u)) == "deleted"
    for t in ("public.email_settings", "private.emails"):
        assert _db_scalar(f"select count(*) from {t} where user_id = '{u.id}'") == "0"
    assert _db_scalar(f"select count(*) from private.email_items where email_id = '{eid}'") == "0"


def test_unread_index_and_private_tables_closed_to_clients():
    assert "WHERE (NOT read)" in _db_scalar("select indexdef from pg_indexes where indexname = 'notifications_unread_created_idx'")
    for t in ("emails", "email_items", "email_batches"):
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_table_privilege('{role}', 'private.{t}', 'select')") == "f"


def test_settings_migration_runs_twice():
    u = worker()
    ok(_upsert(u, {"messages": "off"}))
    before = token(u)
    out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-q",
                          "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres", "-1", "-f", "-"],
                         input=open(SETTINGS_MIGRATION, encoding="utf-8").read(), capture_output=True, text=True)
    reapply_later(SETTINGS_MIGRATION)
    assert out.returncode == 0, out.stderr
    assert settings_of(u) == "on,off,on" and token(u) == before
