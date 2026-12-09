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
