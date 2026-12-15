"""A birth year made later checks the worker's applications again
(20261220000000_age_rechecks.sql).

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import pytest

from test_backend import (YEAR, employer, worker, new_job, apply, notifications, set_status,
                          get, patch, ok, _svc, _job_notes)
from test_scheduling import ONCE, backdate, bad, apply_twice, d

NIGHT = {**ONCE, "start_time": "22:00", "end_time": "02:00"}
DAY = {**ONCE, "start_time": "10:00", "end_time": "14:00"}


def my_year(w, age):
    """The worker moves their own birth year so that their age counts as `age`."""
    return patch("private_details", {"birth_year": YEAR - age - 1}, w, params={"user_id": f"eq.{w.id}"})


def operator_year(w, age):
    """An operator sets the birth year (after a report), in either direction."""
    return ok(_svc("PATCH", "private_details", {"birth_year": YEAR - age - 1}, params={"user_id": f"eq.{w.id}"}))


def status(app):
    return ok(_svc("GET", "applications", params={"id": f"eq.{app['id']}", "select": "status"}))[0]["status"]


def hire(emp, w, job, to="accepted"):
    app = ok(apply(w, job), 201)[0]
    steps = {"pending": [], "accepted": ["accepted"], "in_progress": ["accepted", "in_progress"]}[to]
    for st in steps:
        if st == "in_progress" and job.get("start_date"):
            # Work starts on the job's first day (20261224200000_review_safety.sql): that day has come.
            backdate(job["id"], start_date=d(0))
        ok(set_status(emp, app["id"], st))
    return app


def closed_body(title):
    return (f'"{title}" has age rules that you no longer meet after the change to your year of birth, '
            "so your application was closed.")


def cancelled_body(title):
    return (f'"{title}" has age rules that you no longer meet after the change to your year of birth, '
            "so your place was cancelled.")


def started_worker_body(title):
    return (f'"{title}" has age rules that you no longer meet after the change to your year of birth. '
            "You can only do work the rules allow; the employer was asked to confirm completion once that "
            "is done, or now to end the work.")


def started_employer_body(title):
    return (f'Someone working on "{title}" no longer meets the job\'s age rules. Give them no work outside what '
            "the rules allow, and press Confirm completion in My jobs when their work is done, or now to end it.")


# ----------------------------------------------------------------------------
# pending and accepted: closed and cancelled, as a raised min_age does
# ----------------------------------------------------------------------------

def test_a_later_year_closes_pending_and_cancels_accepted_under_the_min_age():
    emp = employer()
    pending, accepted = worker(18), worker(18)
    job = new_job(emp, title="Sklad", min_age=18, **DAY)
    p = hire(emp, pending, job, "pending")
    a = hire(emp, accepted, job, "accepted")
    before = len(notifications(emp))

    ok(my_year(pending, 16))
    ok(my_year(accepted, 17))

    assert status(p) == "rejected" and status(a) == "rejected"
    assert _job_notes(pending, job["id"])[-1] == ("application_status", "Application closed", closed_body("Sklad"))
    assert _job_notes(accepted, job["id"])[-1] == ("application_status", "Place cancelled", cancelled_body("Sklad"))
    # The employer hears nothing: nothing tells them the workers' ages.
    assert len(notifications(emp)) == before


def test_only_the_jobs_the_worker_no_longer_fits_are_touched():
    emp = employer()
    w = worker(18)
    adult_job = new_job(emp, title="Bar", min_age=18, **DAY)
    open_job = new_job(emp, title="Zahrada", min_age=15, **DAY)
    a18 = hire(emp, w, adult_job, "pending")
    a15 = hire(emp, w, open_job, "accepted")

    ok(my_year(w, 16))

    assert status(a18) == "rejected"
    assert status(a15) == "accepted"
    assert [n[1] for n in _job_notes(w, open_job["id"])] == ["Application accepted"]


def test_an_operator_correction_closes_them_too():
    emp = employer()
    w = worker(25)
    job = new_job(emp, title="Sklad", min_age=21, **DAY)
    a = hire(emp, w, job, "accepted")
    operator_year(w, 19)                         # an adult, but under this job's 21
    assert status(a) == "rejected"
    assert _job_notes(w, job["id"])[-1][1] == "Place cancelled"


def test_youth_hours_close_an_application_even_when_the_min_age_is_met():
    """A job open to under-18s whose times break the youth rule (a row from
    before the rule): someone who becomes under 18 can't stay on it."""
    emp = employer()
    w = worker(18)
    # Not "Noc": a job for under-18s can't name the night in its title (20261229000600_review_followups.sql).
    job = new_job(emp, title="Pozdni prace", min_age=15, **DAY)
    a = hire(emp, w, job, "accepted")
    backdate(job["id"], start_time="22:00", end_time="02:00")
    ok(my_year(w, 17))
    assert status(a) == "rejected"
    assert _job_notes(w, job["id"])[-1] == ("application_status", "Place cancelled", cancelled_body("Pozdni prace"))


# ----------------------------------------------------------------------------
# in progress: not ended, but the employer and the worker are told
# ----------------------------------------------------------------------------

def employer_notes(emp, job):
    return [(n["kind"], n["title"], n["body"], n["actor_id"]) for n in notifications(emp)
            if n["link_id"] == job["id"] and n["kind"] == "job_age_rules"]


def test_started_work_goes_on_and_both_sides_are_told():
    emp = employer()
    w = worker(18)
    job = new_job(emp, title="Noční směna", min_age=18, **NIGHT)
    a = hire(emp, w, job, "in_progress")

    ok(my_year(w, 16))

    assert status(a) == "in_progress"
    assert employer_notes(emp, job) == [
        ("job_age_rules", "Age rules not met", started_employer_body("Noční směna"), None)]
    assert _job_notes(w, job["id"])[-1] == (
        "application_status", "Age rules not met", started_worker_body("Noční směna"))
    for n in notifications(emp):
        assert "16" not in n["body"] and str(YEAR - 17) not in n["body"]


def test_started_work_on_a_day_job_over_the_min_age_is_reported_too():
    emp = employer()
    w = worker(22)
    job = new_job(emp, title="Bar", min_age=21, **DAY)
    hire(emp, w, job, "in_progress")
    operator_year(w, 20)
    assert len(employer_notes(emp, job)) == 1


def test_saving_again_tells_nobody_twice():
    emp = employer()
    w = worker(18)
    job = new_job(emp, title="Noc", min_age=18, **NIGHT)
    hire(emp, w, job, "in_progress")
    ok(my_year(w, 17))
    worker_notes = len(notifications(w))
    ok(my_year(w, 17))                           # the same year again
    ok(my_year(w, 16))                           # later still: they already didn't fit
    operator_year(w, 16)
    assert len(employer_notes(emp, job)) == 1
    assert len(notifications(w)) == worker_notes


def test_the_job_is_not_stuck_after_the_notice():
    emp = employer()
    w = worker(18)
    job = new_job(emp, title="Noc", min_age=18, **NIGHT)
    a = hire(emp, w, job, "in_progress")
    ok(my_year(w, 16))
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"description": "Jen denní práce"}, emp, params=q))           # other edits still save
    bad(patch("jobs", {"start_time": "21:00", "end_time": "23:00"}, emp, params=q), "youth_hours_started", 403)
    ok(patch("jobs", {"start_time": "12:00", "end_time": "16:00"}, emp, params=q))
    ok(set_status(emp, a["id"], "completed"))
    assert status(a) == "completed"


# ----------------------------------------------------------------------------
# when nothing happens
# ----------------------------------------------------------------------------

def test_nothing_happens_when_the_worker_still_fits_or_is_older():
    emp = employer()
    adult, young, night = worker(25), worker(16), worker(30)
    j18 = new_job(emp, title="Sklad", min_age=18, **DAY)
    j15 = new_job(emp, title="Zahrada", min_age=15, **DAY)
    jn = new_job(emp, title="Noc", min_age=18, **NIGHT)
    a1 = hire(emp, adult, j18, "accepted")
    a2 = hire(emp, young, j15, "pending")
    a3 = hire(emp, night, jn, "in_progress")
    counts = {u.id: len(notifications(u)) for u in (emp, adult, young, night)}

    ok(my_year(adult, 19))                       # still 18 or over
    operator_year(young, 40)                     # older
    ok(my_year(night, 18))                       # an adult on a night job

    assert (status(a1), status(a2), status(a3)) == ("accepted", "pending", "in_progress")
    assert {u.id: len(notifications(u)) for u in (emp, adult, young, night)} == counts


def test_finished_and_withdrawn_applications_are_left_alone():
    emp = employer()
    w = worker(18)
    done = new_job(emp, title="Hotovo", min_age=18, **DAY)
    gone = new_job(emp, title="Odhlášeno", min_age=18, **DAY)
    a1 = hire(emp, w, done, "in_progress")
    ok(set_status(emp, a1["id"], "completed"))
    a2 = hire(emp, w, gone, "pending")
    ok(set_status(w, a2["id"], "withdrawn"))
    # Only the notice that the profile is now private (20261224100000_minor_privacy.sql).
    told = lambda u: [n for n in notifications(u) if n["kind"] != "profile_private"]   # noqa: E731
    before_w, before_e = len(told(w)), len(told(emp))
    ok(my_year(w, 16))
    assert (status(a1), status(a2)) == ("completed", "withdrawn")
    assert (len(told(w)), len(told(emp))) == (before_w, before_e)


def test_the_file_applies_twice():
    apply_twice("supabase/migrations/20261220000000_age_rechecks.sql")
