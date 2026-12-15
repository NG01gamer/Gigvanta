"""When a worker is free: a weekly grid kept in private_details.availability,
which only its owner can read.

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import os
import subprocess

from test_backend import (employer, worker, new_job, apply, get, patch, ok, rpc, _db_scalar)
from test_moderators import make_moderator, report
from test_verification import company_request
from test_scheduling import apply_twice

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

FILE = "supabase/migrations/20261217000300_availability.sql"

CODES = [f"{d}-{p}" for d in ("mon", "tue", "wed", "thu", "fri", "sat", "sun") for p in ("am", "pm", "eve")]

# Every function whose source names private_details, each read and found to
# select only named columns of it (or to write it, or to return the owner's
# own row). A new function that touches the table must be read and added here.
READERS = {
    "private.blocked_users_after_change",
    "private.employer_unconfirmed",
    "private.handle_new_user",
    "private.is_minor",
    "private.jobs_visible_to",
    "private.notification_names",
    "private.private_details_availability_check",
    "private.private_details_guard",
    "private.profiles_display_name",
    "private.profiles_guard",
    "private.saved_search_digest",
    # Compares the owner's own row before and after their write while they are
    # suspended (20261227100100_suspension.sql); returns nothing from it.
    "private.suspension_guard",
    "private.worker_max_age",
    "public.confirm_birth_year",
    # Whether the year of birth is known (20261228000000_staff_checks.sql);
    # returns nothing from the row.
    "public.admin_add_moderator",
    # Likewise whether the year of birth is known
    # (20261228000700_existence_and_ratings.sql); returns only true or false.
    "private.is_moderator",
    "public.export_my_data",
    "public.mod_decide_verification",
    # The full name a new employer gave for verification, beside their first listing
    # (20261229000100_listing_review.sql); never availability (checked below).
    "public.mod_listing_queue",
    # The moderator's own full name, to keep a support request that names them from them
    # (20261229000200_support.sql); returns only true or false.
    "private.support_names_staff",
    "public.mod_verification_queue",
    "public.request_verification",
    "public.viewer_max_age",
}


def set_availability(user, value):
    return patch("private_details", {"availability": value}, user, params={"user_id": f"eq.{user.id}"})


def details(user):
    return ok(get("private_details", user, params={"user_id": f"eq.{user.id}"}))[0]


def bad(r):
    assert r.status_code == 400, r.text
    assert r.json()["hint"] == "bad_availability", r.text


def test_never_set_is_null():
    assert details(worker())["availability"] is None


def test_owner_keeps_and_reads_it():
    w = worker()
    assert ok(set_availability(w, ["mon-am", "sat-eve"]))[0]["availability"] == ["mon-am", "sat-eve"]
    assert details(w)["availability"] == ["mon-am", "sat-eve"]
    assert ok(set_availability(w, CODES))[0]["availability"] == CODES
    assert ok(set_availability(w, []))[0]["availability"] == []
    assert ok(set_availability(w, None))[0]["availability"] is None


def test_bad_values_are_refused():
    w = worker()
    ok(set_availability(w, ["sat-am"]))
    for value in (["mon-night"], ["mon-am", "mon-am"], [None], ["Mon-am"], [" mon-am"], [""],
                  [["mon-am"]], [["mon-am"], ["tue-am"]], [["mon-am", "tue-am"], ["tue-pm", "wed-am"]],
                  [[["sat-am"]]]):
        bad(set_availability(w, value))
    assert details(w)["availability"] == ["sat-am"]


def test_only_a_plain_list_is_kept():
    w = worker()
    for literal in ("{{mon-am},{tue-am}}", "[0:1]={mon-am,tue-am}", "[2:2]={mon-am}"):
        r = subprocess.run(["docker", "exec", "-i", DB_CONTAINER, "psql", "-X", "-qtA", "-U", "postgres",
                            "-d", "postgres", "-c",
                            f"update public.private_details set availability = '{literal}' where user_id = '{w.id}'"],
                           capture_output=True, text=True)
        assert r.returncode != 0 and "availability" in r.stderr, (literal, r.stderr)
    assert details(w)["availability"] is None


def test_every_writer_is_checked():
    w = worker()
    r = subprocess.run(["docker", "exec", "-i", DB_CONTAINER, "psql", "-X", "-qtA", "-U", "postgres",
                        "-d", "postgres", "-c",
                        f"update public.private_details set availability = '{{mon-night}}' where user_id = '{w.id}'"],
                       capture_output=True, text=True)
    assert r.returncode != 0 and "availability" in r.stderr, r.stderr
    assert details(w)["availability"] is None


def test_the_employer_of_an_application_cannot_read_it():
    emp, w = employer(), worker()
    ok(set_availability(w, ["mon-am", "sat-eve"]))
    ok(apply(w, new_job(emp)), 201)
    assert ok(get("private_details", emp, params={"user_id": f"eq.{w.id}"})) == []
    assert ok(get("private_details", emp, params={"select": "user_id,availability"})) == [
        {"user_id": emp.id, "availability": None}]
    assert get("private_details", None, params={"select": "availability"}).status_code in (401, 403)


def test_it_is_in_the_data_download():
    w = worker()
    ok(set_availability(w, ["mon-am", "sat-eve"]))
    assert ok(rpc("export_my_data", {}, w))["private_details"]["availability"] == ["mon-am", "sat-eve"]


def test_no_other_function_reads_it():
    # (a) The functions that touch the table are the ones read and listed.
    found = _db_scalar("select string_agg(n.nspname || '.' || p.proname, ' ' order by 1) from pg_proc p "
                       "join pg_namespace n on n.oid = p.pronamespace where p.prosrc ~* 'private_details'")
    assert set(found.split()) == READERS

    # (b) What the moderators see of a reported worker and an employer asking
    # to be verified never includes when they're free.
    w, emp = worker(name="Karel Dvorak"), employer("Firma Volna")
    ok(set_availability(w, ["mon-am"]))
    ok(set_availability(emp, ["mon-am"]))
    reporter = worker(name="Jana Novakova")
    report(reporter, "user", w.id)
    report(reporter, "user", emp.id)
    assert company_request(emp).status_code == 200
    m = make_moderator(worker(age=30, name="Moderator Test"))
    names = _db_scalar("select string_agg(p.proname, ' ' order by p.proname) from pg_proc p "
                       "join pg_namespace n on n.oid = p.pronamespace "
                       "where n.nspname = 'public' and p.proname like 'mod\\_%' "
                       "and p.pronargs - p.pronargdefaults = 0").split()
    assert {"mod_report_queue", "mod_verification_queue"} <= set(names), names
    for fn in names:
        r = rpc(fn, {}, m)
        assert r.status_code == 200, (fn, r.text)
        assert "mon-am" not in r.text, fn
    # the request and the reports are in what was read
    assert emp.id in rpc("mod_verification_queue", {}, m).text
    assert w.id in rpc("mod_report_queue", {}, m).text

    # (c) No function hands out whole rows of the table.
    assert _db_scalar("select count(*) from pg_proc where prorettype = 'public.private_details'::regtype") == "0"


def test_availability_file_applies_twice():
    apply_twice(FILE)
