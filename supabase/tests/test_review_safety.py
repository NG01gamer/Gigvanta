"""Reviews are moderated like posts, an employer reviews only work the worker
confirmed, work can't start or finish before the job's first day, and work
under way can be cancelled (20261224200000_review_safety.sql).

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import uuid

import pytest

from test_backend import (PASSWORD, worker, employer, new_job, apply, set_status, complete_application, get, post,
                          patch, ok, denied, rpc, notifications, hint, _svc, _db_scalar, _service_get, URL, ANON, S)
from test_moderators import make_moderator, report, queue_row, log_rows, resolve
from test_admins import make_admin, admin, admin_log, refused
from test_scheduling import d, backdate, apply_twice, function_bodies

FILE = "supabase/migrations/20261224200000_review_safety.sql"


# ----------------------------------------------------------------------------
# helpers
# ----------------------------------------------------------------------------

def confirm(user, app):
    return ok(rpc("confirm_completed", {"p_application": app["id"]}, user))


def write_review(user, job, target, rating=4, comment=""):
    return post("reviews", {"job_id": job["id"], "target_id": target.id, "rating": rating, "comment": comment}, user)


def reviewed(comment="Nespolehlivy, nedoporucuji", rating=1, age=16):
    """A worker (16 by default) the employer reviewed after the worker confirmed the job."""
    e, w = employer(name="Firma Hodnotici"), worker(age=age, name="Lucie Mlada")
    job, app = complete_application(e, w)
    confirm(w, app)
    rv = ok(write_review(e, job, w, rating, comment), 201)[0]
    return e, w, job, app, rv


def review_row(rv):
    """The stored row, read with the service key."""
    rows = _service_get("reviews", id=f"eq.{rv['id']}")
    return rows[0] if rows else None


def visible_to(user, rv):
    return [r["id"] for r in ok(get("reviews", user, params={"id": f"eq.{rv['id']}"}))]


def three_reports(rv):
    for _ in range(3):
        report(worker(), "review", rv["id"])


def app_row(app):
    return _service_get("applications", id=f"eq.{app['id']}")[0]


def started(start=None, age=20, **job_fields):
    e, w = employer(name="Firma Prace"), worker(age=age, name="Tomas Pracant")
    fields = dict(job_fields)
    if start is not None:
        fields.update(schedule_kind="once", start_date=start)
    job = new_job(e, title=f"Prace {uuid.uuid4().hex[:6]}", **fields)
    app = ok(apply(w, job), 201)[0]
    ok(set_status(e, app["id"], "accepted"))
    if start is None or start <= d(0):
        ok(set_status(e, app["id"], "in_progress"))
    return e, w, job, app


def cancel(user, app, reason=None):
    body = {"status": "cancelled"}
    if reason is not None:
        body["cancel_reason"] = reason
    return patch("applications", body, user, params={"id": f"eq.{app['id']}"})


def notes(user, kind=None):
    return [n for n in notifications(user) if kind is None or n["kind"] == kind]


# ----------------------------------------------------------------------------
# 1. reports, hiding and moderators
# ----------------------------------------------------------------------------

def test_a_review_can_be_reported_by_anyone_signed_in_and_its_reviewer_can_not_count():
    e, w, job, app, rv = reviewed()
    # the reviewed person, a stranger
    report(w, "review", rv["id"])
    report(worker(), "review", rv["id"])
    # the reviewer's own report is closed at once and counts for nothing
    report(e, "review", rv["id"])
    own = _service_get("reports", target_id=f"eq.{rv['id']}", reporter_id=f"eq.{e.id}")[0]
    assert own["own"] is True and own["resolution"] == "dismissed"
    assert review_row(rv)["hidden"] is False
    # anon can't report
    r = S.post(f"{URL}/rest/v1/reports", headers={"apikey": ANON, "Content-Type": "application/json"},
               json={"target_kind": "review", "target_id": rv["id"], "reason": "x"})
    assert r.status_code in (401, 403), r.text
    # an unknown kind is still refused
    assert post("reports", {"target_kind": "rating", "target_id": rv["id"], "reason": "x"}, worker()).status_code == 400


def test_three_reporters_hide_a_review_from_everyone_but_its_reviewer():
    # An adult: signed-out visitors never see a review about anyone under 18
    # (20261224100000_minor_privacy.sql), hidden or not.
    e, w, job, app, rv = reviewed(age=19)
    assert visible_to(None, rv) == [rv["id"]]
    other_job = new_job(e)
    w2 = worker()
    job2, app2 = complete_application(e, w2)
    confirm(w2, app2)
    ok(write_review(e, job2, w2, rating=5), 201)
    # the worker's review of the employer shows on the employer's jobs
    ok(write_review(w, job, e, rating=2, comment="Neplatil vcas"), 201)
    mine = ok(get("reviews", w, params={"reviewer_id": f"eq.{w.id}"}))[0]

    report(worker(), "review", rv["id"])
    report(w, "review", rv["id"])
    assert review_row(rv)["hidden"] is False
    report(worker(), "review", rv["id"])
    assert review_row(rv)["hidden"] is True

    assert visible_to(None, rv) == []
    assert visible_to(w, rv) == []          # the person it is about
    assert visible_to(worker(), rv) == []
    assert visible_to(e, rv) == [rv["id"]]  # its reviewer, flagged
    assert ok(get("reviews", e, params={"id": f"eq.{rv['id']}"}))[0]["hidden"] is True
    assert ok(get("reviews", params={"target_id": f"eq.{w.id}"})) == []

    # the employer's rating on the job list leaves a hidden review out
    three_reports(mine)
    pj = ok(get("public_jobs", params={"id": f"eq.{other_job['id']}"}))[0]
    assert pj["employer_review_count"] == 0 and pj["employer_rating"] is None
    # ... also for the reviewer, who still reads the review itself
    pj = ok(get("public_jobs", w, params={"id": f"eq.{other_job['id']}"}))[0]
    assert pj["employer_review_count"] == 0


def test_dismissed_reports_do_not_count_again():
    e, w, job, app, rv = reviewed()
    m = make_moderator(worker(age=30))
    three_reports(rv)
    ok(resolve(m, "review", rv["id"], "restore"))
    assert review_row(rv)["hidden"] is False
    report(worker(), "review", rv["id"])
    report(worker(), "review", rv["id"])
    assert review_row(rv)["hidden"] is False


def test_clients_can_not_set_or_clear_the_flags():
    e, w = employer(), worker()
    job, app = complete_application(e, w)
    rv = ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 5, "hidden": True, "deleted": True}, w),
            201)[0]
    assert rv["hidden"] is False and rv["deleted"] is False
    three_reports(rv)
    for user in (w, e):
        r = patch("reviews", {"hidden": False}, user, params={"id": f"eq.{rv['id']}"})
        assert r.status_code in (401, 403), r.text
    assert review_row(rv)["hidden"] is True


def test_the_flags_are_readable_by_anon_and_select_star_still_works():
    e, w, job, app, rv = reviewed(comment="Super prace", age=19)   # signed out: an adult's
    rows = ok(get("reviews", params={"id": f"eq.{rv['id']}", "select": "*"}))
    assert len(rows) == 1 and rows[0]["hidden"] is False and rows[0]["deleted"] is False
    assert ok(get("reviews", params={"id": f"eq.{rv['id']}", "hidden": "is.false", "deleted": "is.false"}))


def test_moderator_sees_a_reported_review_and_restores_it():
    e, w, job, app, rv = reviewed(comment="Hrozny clovek", rating=1, age=19)   # signed out: an adult's
    reporters = [worker() for _ in range(3)]
    for u in reporters:
        report(u, "review", rv["id"], reason="Inappropriate or offensive")
    m = make_moderator(worker(age=30))
    row = queue_row(m, rv["id"])
    assert row["target_kind"] == "review"
    assert row["reporters"] == 3 and row["acted_on"] is True
    assert row["account_id"] == e.id          # whose review it is
    assert row["about_id"] == w.id            # whom it is about
    assert row["content"] == "1/5\nHrozny clovek"
    assert row["own_case"] is False

    ok(resolve(m, "review", rv["id"], "restore", "nic zavadneho"))
    assert review_row(rv)["hidden"] is False
    assert visible_to(None, rv) == [rv["id"]]
    assert queue_row(m, rv["id"]) is None
    for u in reporters:
        assert [n["body"] for n in notes(u, "report_reviewed")] == [
            "Thanks for reporting. A Gigvanta moderator looked at it and found no rule broken."]
    assert [(x["action"], x["target_kind"], x["decision"]) for x in log_rows(m, rv["id"])] == [
        ("report", "review", "restore")]


def test_moderator_upholds_reports_on_a_review_still_shown():
    e, w, job, app, rv = reviewed(comment="Lhar")
    report(worker(), "review", rv["id"])
    m = make_moderator(worker(age=30))
    row = queue_row(m, rv["id"])
    assert row["acted_on"] is False and row["reporters"] == 1
    ok(resolve(m, "review", rv["id"], "uphold"))
    assert review_row(rv)["hidden"] is True
    assert visible_to(worker(), rv) == []
    # The worker it was about isn't told anything about the reviewer's words.
    assert not [n for n in notes(w) if n["kind"] in ("moderation", "report_reviewed")]


def test_nobody_decides_a_review_they_wrote_or_one_about_them():
    e, w = employer(), worker(age=30)
    make_moderator(e)
    make_moderator(w)
    job, app = complete_application(e, w)
    confirm(w, app)
    rv = ok(write_review(e, job, w, 1, "Spatne"), 201)[0]
    report(worker(), "review", rv["id"])
    # Left out of their own queues (20261228000000_staff_checks.sql) ...
    assert queue_row(e, rv["id"]) is None
    assert queue_row(w, rv["id"]) is None
    for m in (e, w):
        refused(resolve(m, "review", rv["id"], "uphold"), "own_case")
    other = make_moderator(worker(age=30))
    assert queue_row(other, rv["id"])["own_case"] is False


def test_a_reported_review_is_kept_for_moderators_when_its_reviewer_deletes_the_account():
    e, w, job, app, rv = reviewed(comment="Zly zamestnavatel? Ne, zly pracovnik")
    report(w, "review", rv["id"])
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, e)) == "deleted"
    assert review_row(rv) is None
    m = make_moderator(worker(age=30))
    row = queue_row(m, rv["id"])
    assert row["content"].startswith("1/5\nZly zamestnavatel"), row
    assert row["account_id"] == e.id and row["about_id"] == w.id
    ok(resolve(m, "review", rv["id"], "uphold"))
    # Nobody can take the reported review's id for a new review.
    e2, w2 = employer(), worker()
    job2, app2 = complete_application(e2, w2)
    r = post("reviews", {"id": rv["id"], "job_id": job2["id"], "target_id": e2.id, "rating": 5}, w2)
    assert r.status_code == 409, r.text


# ----------------------------------------------------------------------------
# 1b. an admin deletes a review
# ----------------------------------------------------------------------------

def delete_review(user, rv, reason=None):
    return rpc("admin_delete_review", {"p_review": rv["id"], "p_reason": reason}, user)


def test_only_admins_delete_reviews():
    e, w, job, app, rv = reviewed()
    for user in (worker(), e, w, make_moderator(worker(age=30))):
        refused(delete_review(user, rv), "not_admin")
    r = S.post(f"{URL}/rest/v1/rpc/admin_delete_review", headers={"apikey": ANON, "Content-Type": "application/json"},
               json={"p_review": rv["id"], "p_reason": None})
    assert r.status_code in (401, 403), r.text
    assert review_row(rv)["deleted"] is False


def test_an_admin_deletes_a_review_and_its_reviewer_is_told():
    e, w, job, app, rv = reviewed(comment="Tahle holka   nic neumi,\nnedoporucuji")
    a = admin()
    assert ok(delete_review(a, rv, "  Uraz\n mladistve  ")) is None
    row = review_row(rv)
    assert row["deleted"] is True
    assert row["comment"] == "Tahle holka   nic neumi,\nnedoporucuji"   # kept for moderators, shown to nobody
    assert visible_to(None, rv) == [] and visible_to(w, rv) == [] and visible_to(a, rv) == []
    assert ok(get("reviews", e, params={"id": f"eq.{rv['id']}"}))[0]["deleted"] is True
    told = notes(e, "moderation")
    assert [(n["title"], n["body"], n["link_id"]) for n in told] == [
        ("Review removed by a moderator",
         'A Gigvanta moderator removed your review "Tahle holka nic neumi, nedoporucuji". Reason: Uraz mladistve',
         None)]
    assert not [n for n in notes(w) if n["kind"] == "moderation"]
    log = admin_log(rv["id"])
    assert [(x["target_kind"], x["decision"], x["note"], x["details"]) for x in log] == [
        ("review", "delete", "Uraz mladistve", {"excerpt": "Tahle holka nic neumi, nedoporucuji"})]
    # gone means gone: a second delete, and a moderator's restore, change nothing
    refused(delete_review(a, rv), "not_found", 404)
    report(worker(), "review", rv["id"])
    ok(resolve(make_moderator(worker(age=30)), "review", rv["id"], "restore"))
    assert review_row(rv)["deleted"] is True and visible_to(None, rv) == []


def test_a_review_without_words_is_named_by_its_stars():
    e, w, job, app, rv = reviewed(comment="", rating=2)
    ok(delete_review(admin(), rv))
    assert [n["body"] for n in notes(e, "moderation")] == ['A Gigvanta moderator removed your review "2/5".']


def test_admin_delete_review_refusals():
    a = admin()
    refused(rpc("admin_delete_review", {"p_review": str(uuid.uuid4()), "p_reason": None}, a), "not_found", 404)
    # their own review, and one about them
    w = worker()
    make_admin(w)
    e = employer()
    job, app = complete_application(e, w)
    confirm(w, app)
    mine = ok(write_review(w, job, e, 3), 201)[0]
    about_me = ok(write_review(e, job, w, 1, "Spatne"), 201)[0]
    refused(delete_review(w, mine), "own_case")
    refused(delete_review(w, about_me), "own_case")
    refused(delete_review(a, about_me, "x" * 201), "reason_long", 400)
    assert review_row(about_me)["deleted"] is False


def test_a_hidden_review_can_be_deleted_and_the_reports_keep_its_text():
    e, w, job, app, rv = reviewed(comment="Necitelne")
    three_reports(rv)
    ok(delete_review(admin(), rv))
    m = make_moderator(worker(age=30))
    row = queue_row(m, rv["id"])
    assert row["acted_on"] is True
    assert "1/5\nNecitelne" in row["content"]


def test_the_data_download_leaves_out_hidden_and_removed_reviews_about_the_person():
    e, w, job, app, rv = reviewed(comment="Skryte hodnoceni")
    w2 = worker()
    job2, app2 = complete_application(e, w2)
    confirm(w2, app2)
    shown = ok(write_review(e, job2, w2, 5, "Vyborne"), 201)[0]
    removed = ok(write_review(w, job, e, 1, "Smazane hodnoceni"), 201)[0]

    def export(user):
        return ok(rpc("export_my_data", {}, user))

    assert [r["id"] for r in export(w)["reviews_received"]] == [rv["id"]]
    three_reports(rv)
    ok(delete_review(admin(), removed))
    assert export(w)["reviews_received"] == []            # hidden: not in her download
    assert export(e)["reviews_received"] == []            # removed: not in the employer's
    assert [r["id"] for r in export(w2)["reviews_received"]] == [shown["id"]]
    # what each wrote is still theirs, flagged
    assert [(r["id"], r["hidden"]) for r in export(e)["reviews_written"] if r["id"] == rv["id"]] == [(rv["id"], True)]
    assert [(r["id"], r["deleted"]) for r in export(w)["reviews_written"]] == [(removed["id"], True)]


# ----------------------------------------------------------------------------
# 2. who may review, and when work may start
# ----------------------------------------------------------------------------

def test_an_employer_reviews_only_work_the_worker_confirmed():
    e, w = employer(), worker()
    job, app = complete_application(e, w)
    r = write_review(e, job, w, 1, "Nikdy neprisel")
    assert r.status_code == 403 and hint(r) == "not_confirmed", r.text
    # the worker's review of the employer is as before
    assert ok(write_review(w, job, e, 5), 201)[0]["confirmed_job"] is False
    confirm(w, app)
    rv = ok(write_review(e, job, w, 4), 201)[0]
    assert rv["confirmed_job"] is True


def test_a_jump_to_completed_still_needs_the_workers_confirmation():
    e, w = employer(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    ok(set_status(e, app["id"], "completed"))
    assert hint(write_review(e, job, w, 1)) == "not_confirmed"
    stranger = employer()
    assert write_review(stranger, job, w, 1).status_code == 403


def test_work_can_not_start_or_be_completed_before_the_first_day():
    e, w = employer(), worker()
    job = new_job(e, schedule_kind="once", start_date=d(3))
    app = ok(apply(w, job), 201)[0]
    for status in ("in_progress", "completed"):
        r = set_status(e, app["id"], status)
        assert r.status_code == 403 and hint(r) == "before_start", r.text
    ok(set_status(e, app["id"], "accepted"))
    for status in ("in_progress", "completed"):
        r = set_status(e, app["id"], status)
        assert r.status_code == 403 and hint(r) == "before_start", r.text
    assert app_row(app)["status"] == "accepted"
    # from the first day on, it goes ahead
    backdate(job["id"], start_date=d(0))
    ok(set_status(e, app["id"], "in_progress"))
    ok(set_status(e, app["id"], "completed"))


def test_a_run_of_dates_and_a_weekly_job_start_on_their_first_day():
    e = employer()
    for fields in ({"schedule_kind": "dates", "start_date": d(1), "end_date": d(4)},
                   {"schedule_kind": "weekly", "start_date": d(2), "weekdays": [1, 2, 3, 4, 5, 6, 7]}):
        job = new_job(e, **fields)
        w = worker()
        app = ok(apply(w, job), 201)[0]
        ok(set_status(e, app["id"], "accepted"))
        assert hint(set_status(e, app["id"], "in_progress")) == "before_start"
    # no first day: as before
    for fields in ({}, {"schedule_kind": "flexible"}, {"schedule_kind": "weekly", "weekdays": [1]},
                   {"schedule_kind": "once", "start_date": d(0)}):
        e2, w2 = employer(), worker()
        job = new_job(e2, **fields)
        app = ok(apply(w2, job), 201)[0]
        for st in ("accepted", "in_progress", "completed"):
            ok(set_status(e2, app["id"], st))


def test_the_operator_is_not_held_to_the_first_day():
    e, w = employer(), worker()
    job = new_job(e, schedule_kind="once", start_date=d(5))
    app = ok(apply(w, job), 201)[0]
    ok(_svc("PATCH", f"applications?id=eq.{app['id']}", {"status": "in_progress"}))
    assert app_row(app)["status"] == "in_progress"


# ----------------------------------------------------------------------------
# 3. cancelling work under way
# ----------------------------------------------------------------------------

def test_the_worker_cancels_work_under_way_and_the_employer_is_told():
    e, w, job, app = started()
    r = ok(cancel(w, app, "  Onemocnel\n jsem  "))[0]
    assert r["status"] == "cancelled" and r["cancelled_by"] == "worker" and r["cancel_reason"] == "Onemocnel jsem"
    told = notes(e, "application_withdrawn")
    assert [(n["title"], n["body"], n["link_id"], n["actor_id"]) for n in told] == [
        ("Work cancelled", f'Tomas Pracant cancelled the work on "{job["title"]}". Reason: Onemocnel jsem',
         job["id"], w.id)]
    assert "Place cancelled" not in [n["title"] for n in notes(w)]
    # no payment, no reviews, no confirmation
    assert ok(get("transactions", e)) == [] and ok(get("transactions", w)) == []
    assert write_review(w, job, e, 1).status_code == 403
    assert write_review(e, job, w, 1).status_code == 403
    r = rpc("confirm_completed", {"p_application": app["id"]}, w)
    assert r.status_code == 403 and hint(r) == "not_completed"


def test_the_employer_cancels_work_under_way_and_the_worker_is_told():
    e, w, job, app = started()
    r = ok(cancel(e, app))[0]
    assert r["status"] == "cancelled" and r["cancelled_by"] == "employer" and r["cancel_reason"] is None
    last = notes(w, "application_status")[-1]
    assert (last["title"], last["body"], last["link_id"]) == (
        "Place cancelled", f'The employer cancelled the work on "{job["title"]}".', job["id"])
    # the email of "Place cancelled" (it names no reason)
    assert _db_scalar("select private.email_group('application_status', 'Place cancelled')") == "applications"
    assert ok(get("transactions", e)) == []


def test_only_work_under_way_can_be_cancelled_and_cancelled_is_final():
    e, w = employer(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    for who in (w, e):
        assert cancel(who, app).status_code == 403                     # pending
    ok(set_status(e, app["id"], "accepted"))
    for who in (w, e):
        assert cancel(who, app).status_code == 403                     # accepted: reject or withdraw
    ok(set_status(e, app["id"], "in_progress"))
    assert denied(cancel(worker(), app)) and denied(cancel(employer(), app))
    assert app_row(app)["status"] == "in_progress"
    ok(cancel(e, app))
    for status in ("in_progress", "completed", "accepted", "pending", "withdrawn", "rejected"):
        for who in (w, e):
            assert set_status(who, app["id"], status).status_code == 403, (status, who.role)
    assert ok(cancel(e, app))[0]["status"] == "cancelled"              # the same again changes nothing
    assert len([n for n in notes(w) if n["title"] == "Place cancelled"]) == 1
    # completed work stays completed
    e2, w2 = employer(), worker()
    job2, app2 = complete_application(e2, w2)
    for who in (w2, e2):
        assert cancel(who, app2).status_code == 403


def test_the_reason_is_written_only_when_cancelling():
    e, w, job, app = started()
    where = {"id": f"eq.{app['id']}"}
    assert patch("applications", {"cancel_reason": "x"}, e, params=where).status_code == 403
    ok(patch("applications", {"cancelled_by": "worker"}, e, params=where))     # kept as it is, silently
    assert app_row(app)["cancelled_by"] is None
    r = cancel(w, app, "x" * 151)
    assert r.status_code == 400 and hint(r) == "reason_long", r.text
    ok(cancel(w, app, "Nemuzu"))
    assert patch("applications", {"cancel_reason": "jinak"}, w, params=where).status_code == 403
    assert patch("applications", {"cancel_reason": "jinak"}, e, params=where).status_code == 403
    assert ok(patch("applications", {"cancel_reason": "Nemuzu"}, w, params=where))[0]["cancel_reason"] == "Nemuzu"
    assert app_row(app)["cancelled_by"] == "worker"
    # a new application can't start out cancelled or with a reason
    e2, w2 = employer(), worker()
    job2 = new_job(e2)
    r = post("applications", {"job_id": job2["id"], "cancel_reason": "x", "cancelled_by": "employer"}, w2)
    row = ok(r, 201)[0]
    assert row["cancel_reason"] is None and row["cancelled_by"] is None
    assert post("applications", {"job_id": new_job(e2)["id"], "status": "cancelled"}, w2).status_code == 403


def test_a_reason_does_not_get_past_a_block():
    e, w, job, app = started()
    ok(post("blocked_users", {"blocked_id": e.id}, w), 201)
    for who in (e, w):
        r = cancel(who, app, "Zavolej mi na 777 123 456")
        assert r.status_code == 403 and hint(r) == "reason_refused", r.text
    assert app_row(app)["status"] == "in_progress"
    # without a reason the work is cancelled all the same
    row = ok(cancel(e, app))[0]
    assert row["status"] == "cancelled" and row["cancel_reason"] is None


def test_a_limited_account_can_not_send_a_reason_to_someone_under_18():
    e, w, job, app = started(age=16)
    for _ in range(3):
        report(worker(), "user", e.id)
    assert _db_scalar(f"select private.is_restricted('{e.id}')") == "t"
    r = cancel(e, app, "Napis mi na Insta")
    assert r.status_code == 403 and hint(r) == "reason_refused", r.text
    assert app_row(app)["status"] == "in_progress" and app_row(app)["cancel_reason"] is None
    assert not [n for n in notes(w) if "Insta" in n["body"]]
    # the young worker's own reason goes to the employer as before
    row = ok(cancel(w, app, "Nemam cas"))[0]
    assert row["cancel_reason"] == "Nemam cas" and row["cancelled_by"] == "worker"
    # and an employer who isn't limited gives a reason to a 16-year-old (who applied to their job)
    e2, w2, job2, app2 = started(age=16)
    assert ok(cancel(e2, app2, "Prsi, rusime to"))[0]["cancel_reason"] == "Prsi, rusime to"
    assert notes(w2, "application_status")[-1]["body"].endswith("Reason: Prsi, rusime to")


def test_cancelling_frees_the_young_worker_from_the_hours_check():
    # A job someone under 18 works on keeps its times within the limits;
    # once the work is cancelled the employer may change them again.
    e, w = employer(), worker(age=16)
    job = new_job(e, schedule_kind="once", start_date=d(0), start_time="10:00", end_time="14:00")
    app = ok(apply(w, job), 201)[0]
    ok(set_status(e, app["id"], "accepted"))
    ok(set_status(e, app["id"], "in_progress"))
    night = {"min_age": 18, "start_time": "21:00", "end_time": "23:30"}
    r = patch("jobs", night, e, params={"id": f"eq.{job['id']}"})
    assert r.status_code == 403 and hint(r) == "youth_hours_started", r.text
    ok(cancel(e, app))
    ok(patch("jobs", night, e, params={"id": f"eq.{job['id']}"}))


# ----------------------------------------------------------------------------
# the file
# ----------------------------------------------------------------------------

NEW_FUNCTIONS = ["public.admin_delete_review(uuid, text)"]
PRIVATE = ["private.reviews_guard()", "private.applications_guard_work()", "private.review_text(integer, text)",
           "private.review_subject(uuid)", "private.work_cancel_reason(text)"]


def test_new_functions_are_pinned_and_only_admin_delete_is_callable():
    for fn in NEW_FUNCTIONS + PRIVATE:
        cfg = _db_scalar(f"select array_to_string(proconfig, ',') from pg_proc where oid = '{fn}'::regprocedure")
        assert cfg == 'search_path=""', (fn, cfg)
    for fn in PRIVATE:
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f", (fn, role)
    assert _db_scalar("select has_function_privilege('anon', 'public.admin_delete_review(uuid, text)', 'execute')") == "f"
    assert _db_scalar(
        "select has_function_privilege('authenticated', 'public.admin_delete_review(uuid, text)', 'execute')") == "t"


def test_the_file_applies_twice_and_keeps_the_later_bodies():
    before = function_bodies()
    apply_twice(FILE)
    assert function_bodies() == before
