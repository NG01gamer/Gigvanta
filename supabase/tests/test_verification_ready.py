"""Verification opens only when it is ready (20261229000300_verification_ready.sql).

public.set_verification_open(true) refuses (hint verification_not_ready) until
the Vault secrets gigvanta_service_key and gigvanta_storage_url exist and a
moderator or admin can decide requests; closing is always allowed. The
website asks public.verification_is_open().

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import subprocess

import pytest

from test_backend import (S, URL, SERVICE, worker, employer, rpc, hint, ok, _db_scalar, _db_lock,
                          open_verification_on_the_test_stack)
from test_moderators import make_moderator

SECRETS = ("gigvanta_service_key", "gigvanta_storage_url")
# The same lock as test_verification.py's clean-up tests: the Vault secrets are
# one pair for the whole database.
LOCK = "gigvanta tests: id-document clean-up"


@pytest.fixture
def no_secrets():
    """No Vault secrets for one test; verification open again afterwards."""
    with _db_lock(LOCK, shared=False):
        _drop_secrets()
        try:
            yield
        finally:
            _drop_secrets()
            open_verification_on_the_test_stack()


def _drop_secrets():
    names = ", ".join(f"'{n}'" for n in SECRETS)
    _db_scalar(f"delete from vault.secrets where name in ({names})")


def _service_rpc(name, body):
    h = {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}", "Content-Type": "application/json"}
    return S.post(f"{URL}/rest/v1/rpc/{name}", headers=h, json=body)


def _psql_error(sql):
    """The error psql prints for `sql` (which must fail)."""
    with pytest.raises(subprocess.CalledProcessError) as e:
        _db_scalar(sql)
    return e.value.stderr


def _with_no_staff(sql):
    """`sql` run with no moderators and no admins, then rolled back."""
    return f"begin; delete from public.moderators; delete from public.admins; {sql}; rollback;"


def test_opening_without_the_secrets_is_refused_and_names_them(no_secrets):
    make_moderator(worker(age=30))
    r = _service_rpc("set_verification_open", {"p_open": True})
    assert r.status_code == 403 and hint(r) == "verification_not_ready", r.text
    msg = r.json()["message"]
    assert "gigvanta_service_key" in msg and "gigvanta_storage_url" in msg and "moderator" not in msg, msg
    # Nothing changed: the tests' own opening stands.
    assert _db_scalar("select private.verification_open()") == "t"


def test_one_secret_missing_is_named(no_secrets):
    make_moderator(worker(age=30))
    _db_scalar("select vault.create_secret('http://storage.invalid/storage/v1', 'gigvanta_storage_url')")
    r = _service_rpc("set_verification_open", {"p_open": True})
    assert hint(r) == "verification_not_ready", r.text
    assert "gigvanta_service_key" in r.json()["message"] and "gigvanta_storage_url" not in r.json()["message"]
    # An empty secret counts as missing.
    _db_scalar("select vault.create_secret('   ', 'gigvanta_service_key')")
    assert "gigvanta_service_key" in _service_rpc("set_verification_open", {"p_open": True}).json()["message"]


def test_opening_without_a_moderator_is_refused(no_secrets):
    _db_scalar("select vault.create_secret('k', 'gigvanta_service_key');"
               "select vault.create_secret('http://storage.invalid/storage/v1', 'gigvanta_storage_url')")
    assert _db_scalar(_with_no_staff("select private.verification_missing()")) == \
        "a moderator (or admin) who can decide requests"
    err = _psql_error(_with_no_staff("select public.set_verification_open(true)"))
    assert "verification_not_ready" in err and "moderator" in err, err


def test_a_suspended_moderator_does_not_count_but_an_admin_does(no_secrets):
    _db_scalar("select vault.create_secret('k', 'gigvanta_service_key');"
               "select vault.create_secret('http://storage.invalid/storage/v1', 'gigvanta_storage_url')")
    m = worker(age=30)
    a = worker(age=40)
    suspended = (f"insert into public.moderators (user_id) values ('{m.id}'); "
                 f"insert into private.suspensions (user_id, reason, suspended_by) values ('{m.id}', 'test', '{a.id}')")
    assert _db_scalar(_with_no_staff(f"{suspended}; select private.verification_missing()")) == \
        "a moderator (or admin) who can decide requests"
    admin = f"insert into public.admins (user_id) values ('{a.id}')"
    assert _db_scalar(_with_no_staff(f"{admin}; select coalesce(private.verification_missing(), 'ready')")) == "ready"


def test_ready_opens_and_closing_is_always_allowed(no_secrets):
    make_moderator(worker(age=30))
    # Closing needs nothing.
    r = _service_rpc("set_verification_open", {"p_open": False})
    assert r.status_code == 200 and r.json() is False, r.text
    assert ok(rpc("verification_is_open", {})) is False
    assert hint(rpc("request_verification", {"p_kind": "company", "p_company_name": "Firma s.r.o.",
                                             "p_ico": "25596641"}, employer())) == "verification_closed"
    _db_scalar("select vault.create_secret('k', 'gigvanta_service_key');"
               "select vault.create_secret('http://storage.invalid/storage/v1', 'gigvanta_storage_url')")
    r = _service_rpc("set_verification_open", {"p_open": True})
    assert r.status_code == 200 and r.json() is True, r.text
    assert _db_scalar("select private.verification_open()") == "t"
    # Anyone may ask whether it is open, signed in or out.
    assert ok(rpc("verification_is_open", {})) is True
    assert ok(rpc("verification_is_open", {}, worker())) is True


def test_the_switch_and_the_check_stay_closed_to_clients():
    for user in (None, worker(), employer()):
        assert rpc("set_verification_open", {"p_open": False}, user).status_code in (401, 403, 404)
        assert rpc("verification_missing", {}, user).status_code in (401, 403, 404)
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_function_privilege('{role}', 'private.verification_missing()', 'execute')") == "f"
        assert _db_scalar(f"select has_function_privilege('{role}', 'public.verification_is_open()', 'execute')") == "t"
