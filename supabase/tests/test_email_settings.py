"""Email settings and stop links (20261216000000_email_settings.sql).

Every account gets emails about applications, messages and its account until
it turns a group off, on the website or with the stop link in an email. The
stop link works without signing in: it carries a token signed by the server.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import re
import subprocess
import uuid

import pytest

from test_backend import worker, employer, get, post, patch, rpc, ok, _db_scalar, PASSWORD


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
