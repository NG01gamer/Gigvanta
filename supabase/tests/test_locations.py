"""Job locations: Praha 1-10, thirteen other Czech cities, "Jinde v ČR"
(elsewhere in Czechia) and "Online". An Online job is always remote.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import uuid

import pytest

from test_backend import (employer, new_job, new_job_body, get, post, patch, ok, _svc, _db_scalar)

PRAGUE = [f"Praha {n}" for n in range(1, 11)]
OUTSIDE = ["Brno", "Ostrava", "Plzeň", "Liberec", "Olomouc", "České Budějovice", "Hradec Králové",
           "Ústí nad Labem", "Pardubice", "Zlín", "Jihlava", "Karlovy Vary", "Kladno", "Jinde v ČR"]
ALL = PRAGUE + OUTSIDE + ["Online"]


@pytest.fixture
def emp():
    # One employer per test: an employer posts at most 10 jobs an hour (rate limit `job`).
    return employer()


@pytest.mark.parametrize("place", ALL)
def test_every_location_is_accepted_and_stored_as_sent(emp, place):
    job = new_job(emp, location=place)
    assert job["location"] == place
    assert job["remote"] is (place == "Online")
    # Readable by everyone as it was stored.
    assert ok(get("public_jobs", params={"id": f"eq.{job['id']}", "select": "location"}))[0]["location"] == place


@pytest.mark.parametrize("place", ["Praha 11", "Praha 0", "praha 2", "Brno ", "brno", "Prague", "Praha",
                                   "Jinde v CR", "online", "Remote", "Vienna", ""])
def test_other_locations_are_refused(emp, place):
    r = post("jobs", {**new_job_body(), "location": place}, emp)
    assert r.status_code == 400, r.text
    assert "jobs_location_canonical" in r.text


def test_an_online_job_is_always_remote(emp):
    job = new_job(emp, location="Online", remote=False)
    assert job["remote"] is True
    # Unticking remote leaves it remote.
    row = ok(patch("jobs", {"remote": False}, emp, params={"id": f"eq.{job['id']}"}))[0]
    assert (row["location"], row["remote"]) == ("Online", True)
    # So does an edit that sends every field, as the desktop app does.
    row = ok(patch("jobs", {**new_job_body(), "location": "Online", "remote": False, "title": "Doucovani online"},
                   emp, params={"id": f"eq.{job['id']}"}))[0]
    assert (row["location"], row["remote"], row["title"]) == ("Online", True, "Doucovani online")
    # Moving an in-person job online makes it remote.
    other = new_job(emp, location="Brno", remote=False)
    row = ok(patch("jobs", {"location": "Online"}, emp, params={"id": f"eq.{other['id']}"}))[0]
    assert (row["location"], row["remote"]) == ("Online", True)
    # Moving it back keeps remote as it is, and it can then be unticked.
    row = ok(patch("jobs", {"location": "Ostrava"}, emp, params={"id": f"eq.{other['id']}"}))[0]
    assert (row["location"], row["remote"]) == ("Ostrava", True)
    row = ok(patch("jobs", {"remote": False}, emp, params={"id": f"eq.{other['id']}"}))[0]
    assert (row["location"], row["remote"]) == ("Ostrava", False)


def test_online_is_remote_for_the_server_roles_too():
    e = employer()
    row = ok(_svc("POST", "jobs", {**new_job_body(), "employer_id": e.id, "location": "Online", "remote": False}), 201)[0]
    assert row["remote"] is True
    # Even a row written past the triggers can't be Online and in person.
    with pytest.raises(Exception) as refused:
        _db_scalar("set session_replication_role = replica; "
                   f"update public.jobs set remote = false where id = '{row['id']}'")
    assert "jobs_online_is_remote" in str(refused.value.stderr)


def test_a_remote_job_outside_online_keeps_its_choice(emp):
    assert new_job(emp, location="Praha 2", remote=True)["remote"] is True
    assert new_job(emp, location="Jinde v ČR", remote=False)["remote"] is False


def test_released_apps_requests_still_work():
    # The 1.0 and 1.1 apps send the fields below (no new ones), with an id they
    # made themselves, as an upsert, then edit with a full PATCH.
    e = employer()
    body = {"id": str(uuid.uuid4()), "employer_id": e.id, "title": "Venceni psa",
            "description": "Prochazka se psem", "category": "Pet sitting", "location": "Praha 2",
            "payment_type": "hourly", "payment": 150, "duration": "2 h", "remote": True,
            "skills": "dogs", "status": "open", "min_age": 15}
    r = post("jobs", body, e, prefer="resolution=merge-duplicates,return=representation")
    row = ok(r, 201)[0]
    assert (row["location"], row["remote"]) == ("Praha 2", True)
    r = post("jobs", {**body, "title": "Venceni dvou psu", "remote": False}, e,
             prefer="resolution=merge-duplicates,return=representation")
    row = ok(r)[0]
    assert (row["title"], row["location"], row["remote"]) == ("Venceni dvou psu", "Praha 2", False)
    row = ok(patch("jobs", {k: v for k, v in body.items() if k not in ("id", "employer_id")},
                   e, params={"id": f"eq.{body['id']}"}))[0]
    assert (row["title"], row["location"], row["remote"]) == ("Venceni psa", "Praha 2", True)
    # A title-only edit of a job posted from the website elsewhere works for them too.
    online = new_job(e, location="Online")
    assert ok(patch("jobs", {"title": "Preklady"}, e, params={"id": f"eq.{online['id']}"}))[0]["remote"] is True


def test_older_rows_are_not_checked_again():
    # Both checks are NOT VALID, as before: rows from before them are kept as they are.
    for name in ("jobs_location_canonical", "jobs_online_is_remote"):
        assert _db_scalar(f"select convalidated from pg_constraint where conname = '{name}'") == "f"
