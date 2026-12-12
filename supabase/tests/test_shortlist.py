"""Shortlist and confirmation: employers shortlist pending applicants, workers
confirm a completed job, and reviews of a confirmed job are marked.

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import datetime

import uuid

from test_backend import (employer, worker, new_job, apply, notifications, set_status, complete_application,
                          get, post, patch, ok, denied, _db_scalar)
from test_scheduling import columns, apply_twice

FILE = "supabase/migrations/20261217000200_shortlist_and_confirm.sql"


def shortlist(user, app_id, value="2000-01-01T00:00:00Z"):
    return patch("applications", {"shortlisted_at": value}, user, params={"id": f"eq.{app_id}"})


def app_row(user, app_id):
    return ok(get("applications", user, params={"id": f"eq.{app_id}"}))[0]


def refused(r, hint=None):
    assert r.status_code == 403, f"{r.status_code} {r.text}"
    if hint is not None:
        assert r.json().get("hint") == hint, r.text


def db_now():
    return datetime.datetime.fromisoformat(_db_scalar("select to_json(now())#>>'{}'"))


def ts(value):
    return datetime.datetime.fromisoformat(value)


def pending_app(emp=None, w=None, **job_fields):
    emp = emp or employer()
    w = w or worker()
    job = new_job(emp, **job_fields)
    app = ok(apply(w, job), 201)[0]
    return emp, w, job, app


def shortlist_notes(user):
    return [(n["kind"], n["title"], n["body"]) for n in notifications(user)
            if n["kind"] == "application_status" and n["title"] == "Shortlisted"]


# ----------------------------------------------------------------------------
# the shortlist
# ----------------------------------------------------------------------------

def test_employer_shortlists_and_the_server_sets_the_time():
    emp, w, job, app = pending_app()
    row = ok(shortlist(emp, app["id"]))[0]
    assert abs((ts(row["shortlisted_at"]) - db_now()).total_seconds()) < 60, row
    first = row["shortlisted_at"]
    again = ok(shortlist(emp, app["id"], "2030-05-05T10:00:00Z"))[0]
    assert again["shortlisted_at"] == first
    assert app_row(w, app["id"])["shortlisted_at"] == first


def test_only_the_employer_while_pending():
    emp, w, job, app = pending_app()
    refused(shortlist(w, app["id"]))
    assert denied(shortlist(employer("Jina Firma"), app["id"]))
    assert app_row(emp, app["id"])["shortlisted_at"] is None
    ok(set_status(emp, app["id"], "accepted"))
    refused(shortlist(emp, app["id"]))
    assert app_row(emp, app["id"])["shortlisted_at"] is None


def test_not_on_a_hidden_job():
    emp, w, job, app = pending_app()
    other = ok(apply(worker(name="Jana Novakova"), job), 201)[0]
    ok(shortlist(emp, app["id"]))
    _db_scalar(f"update public.jobs set hidden = true where id = '{job['id']}'")
    refused(shortlist(emp, other["id"]), "job_hidden")
    refused(shortlist(emp, app["id"], None), "job_hidden")
    assert app_row(emp, app["id"])["shortlisted_at"] is not None
    assert app_row(emp, other["id"])["shortlisted_at"] is None


def test_cleared_when_the_status_leaves_pending():
    emp = employer()
    job = new_job(emp)
    ws = [worker(name=n) for n in ("Petr Svoboda", "Jana Novakova", "Karel Dvorak")]
    apps = [ok(apply(w, job), 201)[0] for w in ws]
    for a in apps:
        assert ok(shortlist(emp, a["id"]))[0]["shortlisted_at"] is not None
    assert ok(set_status(emp, apps[0]["id"], "accepted"))[0]["shortlisted_at"] is None
    assert ok(set_status(emp, apps[1]["id"], "rejected"))[0]["shortlisted_at"] is None
    assert ok(set_status(ws[2], apps[2]["id"], "withdrawn"))[0]["shortlisted_at"] is None


def test_not_shortlisted_after_withdraw_and_reopen():
    emp, w, job, app = pending_app()
    ok(shortlist(emp, app["id"]))
    ok(set_status(w, app["id"], "withdrawn"))
    row = ok(set_status(w, app["id"], "pending"))[0]
    assert row["status"] == "pending" and row["shortlisted_at"] is None


def test_one_notice_ever():
    emp, w, job, app = pending_app(title="Hlidani")
    expected = [("application_status", "Shortlisted", '"Hlidani": shortlisted')]
    ok(shortlist(emp, app["id"]))
    assert shortlist_notes(w) == expected
    assert ok(shortlist(emp, app["id"], None))[0]["shortlisted_at"] is None
    ok(shortlist(emp, app["id"]))
    assert shortlist_notes(w) == expected
    ok(set_status(w, app["id"], "withdrawn"))
    ok(set_status(w, app["id"], "pending"))
    assert ok(shortlist(emp, app["id"]))[0]["shortlisted_at"] is not None
    assert shortlist_notes(w) == expected
    # The employer is told nothing about a shortlist.
    assert not [n for n in notifications(emp) if "shortlist" in n["body"].lower()]


def test_a_client_insert_cannot_preset_it():
    emp = employer()
    w = worker()
    job = new_job(emp)
    row = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu",
                                   "shortlisted_at": "2026-01-01T00:00:00Z",
                                   "worker_confirmed_at": "2026-01-01T00:00:00Z"}, w), 201)[0]
    assert row["shortlisted_at"] is None and row["worker_confirmed_at"] is None
    assert shortlist_notes(w) == []


def test_old_client_shape():
    assert columns("applications") == ("id:uuid job_id:uuid worker_id:uuid cover_message:text status:text "
                                       "created_at:timestamptz updated_at:timestamptz hours:numeric "
                                       "shortlisted_at:timestamptz worker_confirmed_at:timestamptz "
                                       # 20261224200000_review_safety.sql: cancelled work, at the end
                                       "cancel_reason:text cancelled_by:text")


# ----------------------------------------------------------------------------
# the worker confirms; reviews show it
# ----------------------------------------------------------------------------

def confirm(user, app_id):
    return post("rpc/confirm_completed", {"p_application": app_id}, user)


def review(user, job, target, rating=5, **extra):
    body = {"job_id": job["id"], "target_id": target.id, "rating": rating, **extra}
    return ok(post("reviews", body, user), 201)[0]


def review_marks(job):
    rows = ok(get("reviews", params={"job_id": f"eq.{job['id']}", "select": "reviewer_id,confirmed_job"}))
    return {r["reviewer_id"]: r["confirmed_job"] for r in rows}


def test_confirm_completed():
    emp, w = employer(), worker()
    job, app = complete_application(emp, w)
    assert ok(confirm(w, app["id"])) == "confirmed"
    first = app_row(w, app["id"])["worker_confirmed_at"]
    assert first is not None
    assert abs((ts(first) - db_now()).total_seconds()) < 60
    assert ok(confirm(w, app["id"])) == "confirmed"
    assert app_row(emp, app["id"])["worker_confirmed_at"] == first


def test_confirm_refusals():
    emp, w = employer(), worker()
    job, app = complete_application(emp, w)
    refused(confirm(emp, app["id"]), "not_yours")
    refused(confirm(w, str(uuid.uuid4())), "not_yours")
    refused(confirm(worker(name="Jana Novakova"), app["id"]), "not_yours")
    _, _, _, waiting = pending_app(w=w)
    refused(confirm(w, waiting["id"]), "not_completed")
    assert app_row(w, waiting["id"])["worker_confirmed_at"] is None
    assert app_row(w, app["id"])["worker_confirmed_at"] is None
    assert post("rpc/confirm_completed", {"p_application": app["id"]}).status_code in (401, 403)


def test_worker_confirmed_at_is_rpc_only():
    emp, w = employer(), worker()
    job, app = complete_application(emp, w)
    where = {"id": f"eq.{app['id']}"}
    refused(patch("applications", {"worker_confirmed_at": "2026-01-01T00:00:00Z"}, w, params=where))
    refused(patch("applications", {"worker_confirmed_at": "2026-01-01T00:00:00Z"}, emp, params=where))
    assert ok(patch("applications", {"worker_confirmed_at": None}, w, params=where), 200)
    ok(confirm(w, app["id"]))
    stored = app_row(w, app["id"])["worker_confirmed_at"]
    refused(patch("applications", {"worker_confirmed_at": None}, w, params=where))
    refused(patch("applications", {"worker_confirmed_at": None}, emp, params=where))
    assert ok(patch("applications", {"worker_confirmed_at": stored}, w, params=where), 200)[0][
        "worker_confirmed_at"] == stored
    assert ok(patch("applications", {"worker_confirmed_at": stored}, emp, params=where), 200)


def test_review_mark():
    emp, w = employer(), worker()
    job, app = complete_application(emp, w)
    other_job, other_app = complete_application(emp, w)
    review(w, job, emp, confirmed_job=True)
    # The employer reviews the worker only once the worker confirmed the job
    # (20261224200000_review_safety.sql).
    assert post("reviews", {"job_id": job["id"], "target_id": w.id, "rating": 5}, emp).status_code == 403
    review(w, other_job, emp, confirmed_job=True)
    assert review_marks(job) == {w.id: False}
    ok(confirm(w, app["id"]))
    assert review_marks(job) == {w.id: True}
    assert review(emp, job, w, confirmed_job=False)["confirmed_job"] is True
    assert review_marks(job) == {w.id: True, emp.id: True}
    assert review_marks(other_job) == {w.id: False}
    # a review written after the worker confirmed is marked from the start
    later_job, later_app = complete_application(emp, w)
    ok(confirm(w, later_app["id"]))
    assert review(emp, later_job, w)["confirmed_job"] is True
    assert review(w, later_job, emp, confirmed_job=False)["confirmed_job"] is True
    # another job between the same two stays as it was, and its worker isn't reviewed yet
    assert post("reviews", {"job_id": other_job["id"], "target_id": w.id, "rating": 5}, emp).status_code == 403
    assert review_marks(other_job) == {w.id: False}


def test_anon_reads_the_mark():
    emp, w = employer(), worker()
    job, app = complete_application(emp, w)
    review(w, job, emp)
    ok(confirm(w, app["id"]))
    rows = ok(get("reviews", params={"job_id": f"eq.{job['id']}", "select": "*"}))
    assert len(rows) == 1 and rows[0]["confirmed_job"] is True
    assert columns("reviews") == ("id:uuid job_id:uuid reviewer_id:uuid target_id:uuid rating:int4 comment:text "
                                  "created_at:timestamptz updated_at:timestamptz confirmed_job:bool "
                                  # 20261224200000_review_safety.sql: the moderators' flags, at the end
                                  "hidden:bool deleted:bool")


def test_shortlist_file_applies_twice():
    apply_twice(FILE)
