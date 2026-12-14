"""Admins: people the owner names in `public.admins` count as moderators
everywhere and can also edit or delete other people's jobs, delete posts and
comments, limit an account and name moderators, through checked functions
(`admin_*`) that keep every rule a client save meets. Each action goes in the
moderation log (`action` `admin`) and the person it concerns is told.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import os
import subprocess
import uuid

import pytest

from test_backend import (YEAR, worker, employer, new_job, post, get, patch, ok, rpc, notifications, apply,
                          set_status, complete_application, start_chat, say, hint, _svc, _db_scalar, URL, ANON, S)
from test_moderators import make_moderator, report, queue_row
from test_scheduling import ONCE, backdate, d, apply_twice

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
MIGRATION = "supabase/migrations/20261222000000_admins.sql"
FOLLOWUPS = "supabase/migrations/20261223000000_admin_followups.sql"
MOD_EMAILS = "supabase/migrations/20261224000000_moderation_emails.sql"
NIGHT = {**ONCE, "start_time": "22:00", "end_time": "02:00"}
DAY = {**ONCE, "start_time": "10:00", "end_time": "14:00"}


def make_admin(user, note="test admin"):
    ok(_svc("POST", "admins", {"user_id": user.id, "note": note}), 201)
    return user


def admin(**kw):
    return make_admin(worker(age=30, **kw))


def tag():
    return uuid.uuid4().hex[:8]


def refused(r, hint_, status=403):
    assert r.status_code == status, r.text
    assert r.json()["hint"] == hint_, r.text


def edit(user, job, fields, reason=None):
    return rpc("admin_update_job", {"p_job": job["id"], "p_patch": fields, "p_reason": reason}, user)


def delete_job(user, job, reason=None):
    return rpc("admin_delete_job", {"p_job": job["id"], "p_reason": reason}, user)


def job_row(job):
    rows = ok(_svc("GET", "jobs", params={"id": f"eq.{job['id']}"}))
    return rows[0] if rows else None


def admin_log(target_id):
    """The admin rows about one target, oldest first, read with the service key."""
    return ok(_svc("GET", "moderation_log", params={"target_id": f"eq.{target_id}", "action": "eq.admin",
                                                    "order": "id.asc"}))


def full_log(target_id):
    """Every log row about one target, oldest first: (action, decision, note)."""
    rows = ok(_svc("GET", "moderation_log", params={"target_id": f"eq.{target_id}", "order": "id.asc"}))
    return [(x["action"], x["decision"], x["note"]) for x in rows]


def notes(user, kind):
    return [(n["title"], n["body"], n["link_id"]) for n in notifications(user) if n["kind"] == kind]


def status_of(app):
    return ok(_svc("GET", "applications", params={"id": f"eq.{app['id']}", "select": "status"}))[0]["status"]


# ----------------------------------------------------------------------------
# who is an admin, and what nobody else can call
# ----------------------------------------------------------------------------

ADMIN_CALLS = [
    ("admin_update_job", {"p_job": "00000000-0000-4000-8000-000000000001", "p_patch": {"title": "x"}, "p_reason": None}),
    ("admin_delete_job", {"p_job": "00000000-0000-4000-8000-000000000001", "p_reason": None}),
    ("admin_delete_post", {"p_post": "00000000-0000-4000-8000-000000000001", "p_reason": None}),
    ("admin_delete_comment", {"p_comment": "00000000-0000-4000-8000-000000000001", "p_reason": None}),
    ("admin_set_restricted", {"p_user": "00000000-0000-4000-8000-000000000001", "p_on": True, "p_reason": None}),
    ("admin_list_moderators", {}),
    ("admin_add_moderator", {"p_user": "00000000-0000-4000-8000-000000000001"}),
    ("admin_remove_moderator", {"p_user": "00000000-0000-4000-8000-000000000001"}),
    ("admin_find_users", {"p_query": "Petr"}),
]

SIGNATURES = [
    "public.am_i_admin()",
    "public.admin_update_job(uuid, jsonb, text)",
    "public.admin_delete_job(uuid, text)",
    "public.admin_delete_post(uuid, text)",
    "public.admin_delete_comment(uuid, text)",
    "public.admin_set_restricted(uuid, boolean, text)",
    "public.admin_list_moderators()",
    "public.admin_add_moderator(uuid)",
    "public.admin_remove_moderator(uuid)",
    "public.admin_find_users(text)",
]


@pytest.mark.parametrize("fn,body", ADMIN_CALLS)
def test_workers_employers_and_moderators_get_not_admin(fn, body):
    for user in (worker(), employer(), make_moderator(worker(age=30))):
        r = rpc(fn, body, user)
        assert r.status_code == 403, (fn, r.text)
        assert r.json()["hint"] == "not_admin", (fn, r.text)


@pytest.mark.parametrize("fn,body", ADMIN_CALLS + [("am_i_admin", {})])
def test_admin_functions_refuse_anon(fn, body):
    r = S.post(f"{URL}/rest/v1/rpc/{fn}", headers={"apikey": ANON, "Content-Type": "application/json"}, json=body)
    assert r.status_code in (401, 403), r.text


def test_an_admin_is_told_so_and_counts_as_a_moderator():
    a = admin()
    assert ok(rpc("am_i_admin", {}, a)) is True
    assert ok(rpc("am_i_moderator", {}, a)) is True
    for user in (worker(), employer(), make_moderator(worker(age=30))):
        assert ok(rpc("am_i_admin", {}, user)) is False
    # The moderators' own functions answer an admin who isn't in `moderators`.
    assert isinstance(ok(rpc("mod_report_queue", {}, a)), list)
    assert isinstance(ok(rpc("mod_log", {"p_limit": 5}, a)), list)
    assert "requests" in ok(rpc("mod_verification_queue", {}, a))


def test_an_admin_decides_reports_like_a_moderator():
    e = employer()
    job = new_job(e, title=f"Nahlaseno {tag()}")
    for _ in range(3):
        report(worker(), "job", job["id"])
    a = admin()
    assert queue_row(a, job["id"])["reporters"] == 3
    r = rpc("mod_resolve_report", {"p_target_kind": "job", "p_target_id": job["id"], "p_decision": "restore",
                                   "p_note": None}, a)
    assert r.status_code in (200, 204), r.text
    assert job_row(job)["hidden"] is False


def test_admins_table_is_invisible_and_unwritable_to_clients():
    a = admin()
    for user in (None, worker(), a):
        r = get("admins", user)
        assert r.status_code in (401, 403, 404) or r.json() == [], r.text
    w = worker()
    assert post("admins", {"user_id": w.id, "note": "me"}, w).status_code in (401, 403, 404)
    assert ok(rpc("am_i_admin", {}, w)) is False


def test_privileges_and_settings():
    for f in SIGNATURES:
        assert _db_scalar(f"select has_function_privilege('anon', '{f}', 'execute')") == "f", f
        assert _db_scalar(f"select has_function_privilege('authenticated', '{f}', 'execute')") == "t", f
        conf = _db_scalar(f"select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                          f"from pg_proc where oid = '{f}'::regprocedure")
        assert conf == 'true search_path=""', (f, conf)
    for f in ("private.is_admin(uuid)",):
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_function_privilege('{role}', '{f}', 'execute')") == "f", (f, role)
    assert rpc("is_admin", {"p": worker().id}, worker()).status_code == 404
    for role in ("anon", "authenticated"):
        for priv in ("select", "insert", "update", "delete"):
            assert _db_scalar(f"select has_table_privilege('{role}', 'public.admins', '{priv}')") == "f", (role, priv)
    assert _db_scalar("select relrowsecurity from pg_class where oid = 'public.admins'::regclass") == "t"


def test_the_log_takes_admin_rows_only_with_a_known_action():
    a = admin()
    _db_scalar("insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision) "
               f"values ('{a.id}', 'admin', 'user', '{a.id}', 'test')")
    r = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-qtA",
                        "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres", "-c",
                        "insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision) "
                        f"values ('{a.id}', 'bogus', 'user', '{a.id}', 'test')"], capture_output=True, text=True)
    assert r.returncode != 0 and "moderation_log_action_check" in r.stderr, r.stderr


# ----------------------------------------------------------------------------
# editing a job
# ----------------------------------------------------------------------------

def test_admin_edits_a_job_and_the_employer_is_told_with_the_reason():
    e = employer()
    job = new_job(e, title="Venceni psa", payment=150)
    w = worker()
    ok(apply(w, job), 201)
    a = admin()
    r = edit(a, job, {"title": "Venceni psa v Praze", "description": "Bez telefonnich cisel", "payment": 180},
             "Phone number removed\n  from the text.")
    saved = ok(r)
    assert saved["id"] == job["id"]
    assert (saved["title"], saved["description"], float(saved["payment"])) == (
        "Venceni psa v Praze", "Bez telefonnich cisel", 180.0)
    row = job_row(job)
    assert (row["title"], row["employer_id"], row["hidden"]) == ("Venceni psa v Praze", e.id, False)
    assert notes(e, "moderation") == [(
        "Job edited by a moderator",
        'A Gigvanta moderator edited your job "Venceni psa v Praze". Reason: Phone number removed from the text.',
        job["id"])]
    # The applicant hears about the pay as after any change of pay.
    assert [t for t, _, _ in notes(w, "job")] == ["Pay changed"]
    log = admin_log(job["id"])
    assert len(log) == 1
    assert (log[0]["moderator_id"], log[0]["target_kind"], log[0]["decision"], log[0]["note"]) == (
        a.id, "job", "edit", "Phone number removed from the text.")
    # Which job, as it was saved: the log says so even after later edits.
    assert log[0]["details"] == {"fields": ["description", "payment", "title"], "title": "Venceni psa v Praze"}


def test_the_log_keeps_the_title_each_edit_saved():
    e = employer()
    job = new_job(e, title="Prvni nazev")
    a = admin()
    ok(edit(a, job, {"title": "Druhy nazev"}))
    ok(edit(a, job, {"payment": 333}))
    ok(_svc("PATCH", "jobs", {"title": "Treti nazev"}, params={"id": f"eq.{job['id']}"}))   # the employer, later
    assert [x["details"] for x in admin_log(job["id"])] == [
        {"fields": ["title"], "title": "Druhy nazev"}, {"fields": ["payment"], "title": "Druhy nazev"}]


def test_an_edit_without_a_reason_says_only_what_happened():
    e = employer()
    job = new_job(e)
    ok(edit(admin(), job, {"skills": "psi, kocky"}, "   "))
    assert notes(e, "moderation") == [("Job edited by a moderator",
                                       f'A Gigvanta moderator edited your job "{job["title"]}".', job["id"])]
    assert admin_log(job["id"])[0]["note"] is None


def test_every_field_the_employer_edits_can_be_edited():
    e = employer()
    job = new_job(e, min_age=18)
    fields = {"title": "Novy nazev", "description": "Novy popis", "category": "Gardening", "location": "Brno",
              "payment_type": "fixed", "payment": 900, "duration": "1 den", "duration_kind": "day",
              "experience_level": "some", "remote": True, "skills": "rytec", "min_age": 21,
              "schedule_kind": "weekly", "weekdays": [6, 7], "start_time": "09:00", "end_time": "13:00",
              "start_date": d(5), "end_date": d(40), "status": "closed"}
    saved = ok(edit(admin(), job, fields))
    for k, v in fields.items():
        got = saved[k]
        if k == "payment":
            got = float(got)
        if k.endswith("_time"):
            v = v + ":00"
        assert got == v, (k, got, v)
    assert admin_log(job["id"])[0]["details"]["fields"] == sorted(fields)


@pytest.mark.parametrize("bad_patch", [
    {"employer_id": "00000000-0000-4000-8000-000000000001"},
    {"hidden": True},
    {"id": "00000000-0000-4000-8000-000000000001"},
    {"created_at": "2020-01-01T00:00:00Z"},
    {"status": "draft"},
    {"status": "deleted"},
    {"title": "ok", "nonsense": 1},
    {},
])
def test_only_the_employers_fields_and_open_or_closed(bad_patch):
    e = employer()
    job = new_job(e)
    refused(edit(admin(), job, bad_patch), "bad_patch", 400)
    row = job_row(job)
    assert (row["title"], row["status"], row["hidden"], row["employer_id"]) == (job["title"], "open", False, e.id)
    assert admin_log(job["id"]) == []
    assert notes(e, "moderation") == []


def test_a_patch_that_is_not_an_object_is_refused():
    job = new_job(employer())
    for p in ([], "title", 5, None):
        refused(edit(admin(), job, p), "bad_patch", 400)


def test_an_edit_that_changes_nothing_tells_nobody():
    e = employer()
    job = new_job(e, title="Stejne")
    saved = ok(edit(admin(), job, {"title": "Stejne", "payment": 150, "remote": False}))
    assert saved["title"] == "Stejne"
    assert notes(e, "moderation") == []
    assert admin_log(job["id"]) == []


def test_admin_cannot_edit_their_own_job_a_draft_or_a_missing_one():
    boss = make_admin(employer())
    own = new_job(boss)
    refused(edit(boss, own, {"title": "Moje"}), "own_case")
    draft = new_job(employer(), status="draft")
    refused(edit(boss, draft, {"title": "Cizi koncept"}), "draft_job")
    refused(edit(boss, draft, {"status": "open"}), "draft_job")
    assert job_row(draft)["status"] == "draft"
    refused(rpc("admin_update_job", {"p_job": str(uuid.uuid4()), "p_patch": {"title": "x"}, "p_reason": None}, boss),
            "not_found", 404)


def test_a_long_reason_is_refused():
    e = employer()
    job = new_job(e)
    refused(edit(admin(), job, {"title": "Delsi"}, "x" * 201), "reason_long", 400)
    assert job_row(job)["title"] == job["title"]
    ok(edit(admin(), job, {"title": "Delsi"}, "x" * 200))


def test_the_youth_hours_hold_for_an_admin_edit():
    e = employer()
    job = new_job(e, min_age=15, **DAY)
    a = admin()
    refused(edit(a, job, {"start_time": "22:00", "end_time": "02:00"}), "youth_hours")
    refused(edit(a, job, {"start_time": "08:00", "end_time": "17:00"}), "youth_hours")       # 9 hours
    assert job_row(job)["start_time"] == "10:00:00"
    # The same times with a minimum age of 18 are fine, as for the employer.
    ok(edit(a, job, {"min_age": 18, "start_time": "22:00", "end_time": "02:00"}))
    refused(edit(a, job, {"min_age": 16}), "youth_hours")
    assert admin_log(job["id"])[0]["details"] == {"fields": ["end_time", "min_age", "start_time"],
                                                  "title": job["title"]}


def test_a_started_minor_keeps_the_youth_hours_whatever_the_admin_sets():
    e, kid = employer(), worker(age=16)
    job = new_job(e, min_age=15, **DAY)
    app = ok(apply(kid, job), 201)[0]
    ok(set_status(e, app["id"], "accepted"))
    backdate(job["id"], start_date=d(0))                    # work starts on the job's first day
    ok(set_status(e, app["id"], "in_progress"))
    a = admin()
    r = edit(a, job, {"min_age": 18, "start_time": "22:00", "end_time": "06:00"})
    refused(r, "youth_hours_started")
    ok(edit(a, job, {"min_age": 18}))                       # the age alone: their work goes on
    assert status_of(app) == "in_progress"


def test_an_ended_job_reopens_only_with_new_dates():
    e = employer()
    job = new_job(e, schedule_kind="once", start_date=d(2))
    backdate(job["id"], start_date=d(-2), status="closed")
    a = admin()
    refused(edit(a, job, {"status": "open"}), "job_ended")
    refused(edit(a, job, {"status": "open", "title": "Jinak"}), "job_ended")
    assert (job_row(job)["status"], job_row(job)["title"]) == ("closed", job["title"])
    assert ok(edit(a, job, {"status": "open", "start_date": d(4)}))["status"] == "open"


def test_a_bad_schedule_is_refused():
    job = new_job(employer())
    refused(edit(admin(), job, {"schedule_kind": "once"}), "bad_schedule", 400)
    refused(edit(admin(), job, {"schedule_kind": "once", "start_date": d(-1)}), "bad_schedule", 400)


def test_raising_the_minimum_age_closes_applications_as_for_the_employer():
    e = employer()
    job = new_job(e, title=f"Sklad {tag()}", min_age=15)
    young, old = worker(age=16), worker(age=25)
    pa = ok(apply(young, job), 201)[0]
    pb = ok(apply(old, job), 201)[0]
    ok(edit(admin(), job, {"min_age": 18}))
    assert status_of(pa) == "rejected" and status_of(pb) == "pending"
    assert notes(young, "application_status")[-1][:2] == (
        "Application closed",
        f'"{job["title"]}" is now only open to people aged 18 or over, so your application was closed.')


def test_closing_tells_the_people_waiting_as_for_the_employer():
    e = employer()
    job = new_job(e)
    w = worker()
    ok(apply(w, job), 201)
    assert ok(edit(admin(), job, {"status": "closed"}))["status"] == "closed"
    assert [t for t, _, _ in notes(w, "job_closed")] == ["Job closed"]


def test_pay_cannot_go_down_once_someone_is_accepted():
    e, w = employer(), worker()
    job = new_job(e, payment=200)
    app = ok(apply(w, job), 201)[0]
    ok(set_status(e, app["id"], "accepted"))
    r = edit(admin(), job, {"payment": 100})
    assert r.status_code == 403 and "pay can't go down" in r.json()["message"], r.text
    r = edit(admin(), job, {"payment_type": "fixed"})
    assert r.status_code == 403, r.text
    assert float(ok(edit(admin(), job, {"payment": 250}))["payment"]) == 250.0


def test_a_hidden_job_keeps_its_words_until_its_reports_are_decided():
    e = employer()
    job = new_job(e, title=f"Skryta {tag()}")
    for _ in range(3):
        report(worker(), "job", job["id"])
    assert job_row(job)["hidden"] is True
    a = admin()
    refused(edit(a, job, {"title": "Prepsano"}), "job_hidden_locked")
    refused(edit(a, job, {"description": "Prepsano"}), "job_hidden_locked")
    refused(delete_job(a, job), "job_hidden_locked")
    # Closing it is fine, as for the employer; deciding the reports opens it again.
    assert ok(edit(a, job, {"status": "closed"}))["status"] == "closed"
    r = rpc("mod_resolve_report", {"p_target_kind": "job", "p_target_id": job["id"], "p_decision": "restore",
                                   "p_note": None}, a)
    assert r.status_code in (200, 204), r.text
    assert ok(edit(a, job, {"title": "Prepsano"}))["title"] == "Prepsano"


def test_the_words_of_a_hidden_job_cannot_come_back_through_an_admin_edit():
    e = employer()
    words = f"Podvod {tag()}"
    hidden = new_job(e, title=words, description=f"Zaloha predem {tag()}")
    for _ in range(3):
        report(worker(), "job", hidden["id"])
    other = new_job(e, title="Neco jineho", description=f"Uplne jiny popis {tag()}")
    refused(edit(admin(), other, {"title": words}), "repost")
    assert job_row(other)["title"] == "Neco jineho"


def test_online_stays_remote_and_old_names_are_kept_current():
    job = new_job(employer())
    saved = ok(edit(admin(), job, {"location": "Online", "remote": False, "category": "Social media"}))
    assert (saved["location"], saved["remote"], saved["category"]) == ("Online", True, "Social media management")


# ----------------------------------------------------------------------------
# deleting a job
# ----------------------------------------------------------------------------

def test_admin_deletes_a_job_applicants_and_employer_are_told():
    e = employer()
    title = f"Smazat {tag()}"
    job = new_job(e, title=title)
    w1, w2, w3 = worker(), worker(), worker()
    a1 = ok(apply(w1, job), 201)[0]
    ok(apply(w2, job), 201)
    a3 = ok(apply(w3, job), 201)[0]
    ok(set_status(e, a1["id"], "accepted"))
    ok(set_status(w3, a3["id"], "withdrawn"))
    a = admin()
    r = delete_job(a, job, "Scam")
    assert r.status_code in (200, 204), r.text
    assert job_row(job) is None
    for w in (w1, w2):
        assert notes(w, "job_removed") == [(
            "Job removed by a moderator",
            f'"{title}" was removed by a Gigvanta moderator, so your application was closed.', None)]
        assert ok(get("applications", w)) == []
    assert notes(w3, "job_removed") == []
    assert notes(e, "moderation") == [(
        "Job removed by a moderator", f'A Gigvanta moderator removed your job "{title}". Reason: Scam', None)]
    log = admin_log(job["id"])
    assert [(x["target_kind"], x["decision"], x["note"]) for x in log] == [("job", "delete", "Scam")]


def test_the_log_names_the_deleted_job():
    e = employer()
    title = f"Smazana {tag()}"
    job = new_job(e, title=title)
    ok(delete_job(admin(), job, None))
    assert [(x["decision"], x["details"]) for x in admin_log(job["id"])] == [("delete", {"title": title})]


def test_admin_cannot_delete_a_draft():
    # As for an edit: a draft is its employer's until it is published.
    e = employer()
    draft = new_job(e, status="draft")
    refused(delete_job(admin(), draft, "Nevhodne"), "draft_job")
    assert job_row(draft)["status"] == "draft"
    assert admin_log(draft["id"]) == []
    assert notes(e, "moderation") == []


def test_an_employers_own_delete_still_names_the_employer():
    e, w = employer(), worker()
    job = new_job(e, title="Vlastni smazani")
    ok(apply(w, job), 201)
    r = S.delete(f"{URL}/rest/v1/jobs", headers={"apikey": ANON, "Authorization": f"Bearer {e.token}",
                                                 "Prefer": "return=representation"}, params={"id": f"eq.{job['id']}"})
    assert len(ok(r)) == 1
    assert notes(w, "job_removed") == [(
        "Job removed", '"Vlastni smazani" was removed by the employer, so your application was closed.', None)]


def test_a_job_with_work_under_way_or_done_is_not_deleted():
    e, w = employer(), worker()
    job, app = complete_application(e, w)
    a = admin()
    refused(delete_job(a, job), "work_under_way")
    assert job_row(job) is not None
    e2, w2 = employer(), worker()
    started = new_job(e2)
    app2 = ok(apply(w2, started), 201)[0]
    ok(set_status(e2, app2["id"], "accepted"))
    ok(set_status(e2, app2["id"], "in_progress"))
    refused(delete_job(a, started), "work_under_way")
    assert admin_log(job["id"]) == [] and admin_log(started["id"]) == []
    assert notes(e, "moderation") == []


def test_admin_cannot_delete_their_own_job_or_a_missing_one():
    boss = make_admin(employer())
    own = new_job(boss)
    refused(delete_job(boss, own), "own_case")
    assert job_row(own) is not None
    refused(rpc("admin_delete_job", {"p_job": str(uuid.uuid4()), "p_reason": None}, boss), "not_found", 404)


# ----------------------------------------------------------------------------
# posts and comments
# ----------------------------------------------------------------------------

def test_admin_deletes_a_post_and_its_author_is_told():
    author = worker()
    p = ok(post("posts", {"body": "Prodam levne ucebnice, pisa na 777 123 456"}, author), 201)[0]
    a = admin()
    r = rpc("admin_delete_post", {"p_post": p["id"], "p_reason": "No phone numbers, please."}, a)
    assert r.status_code in (200, 204), r.text
    row = ok(_svc("GET", "posts", params={"id": f"eq.{p['id']}"}))[0]
    assert (row["deleted"], row["body"]) == (True, "[deleted]")
    assert ok(get("public_feed", params={"id": f"eq.{p['id']}"})) == []
    assert notes(author, "moderation") == [(
        "Post removed by a moderator",
        'A Gigvanta moderator removed your post "Prodam levne ucebnice, pisa na 777 123 456". '
        "Reason: No phone numbers, please.", None)]
    assert [(x["target_kind"], x["decision"], x["note"], x["details"]) for x in admin_log(p["id"])] == [
        ("post", "delete", "No phone numbers, please.",
         {"excerpt": "Prodam levne ucebnice, pisa na 777 123 456"})]
    # Gone already: nothing to delete.
    refused(rpc("admin_delete_post", {"p_post": p["id"], "p_reason": None}, a), "not_found", 404)


def test_a_long_post_is_named_by_its_start():
    author = worker()
    body = "A" * 100
    p = ok(post("posts", {"body": body}, author), 201)[0]
    ok(rpc("admin_delete_post", {"p_post": p["id"], "p_reason": None}, admin()))
    assert notes(author, "moderation") == [(
        "Post removed by a moderator", f'A Gigvanta moderator removed your post "{"A" * 79}…".', None)]
    # The log keeps the same start, never the whole text.
    assert admin_log(p["id"])[0]["details"] == {"excerpt": "A" * 79 + "…"}


def test_admin_deletes_a_comment_and_its_author_is_told():
    poster, commenter = worker(), worker()
    p = ok(post("posts", {"body": "Kdo pujde na brigadu?"}, poster), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": "Ja, napis mi na Insta"}, commenter), 201)[0]
    a = admin()
    r = rpc("admin_delete_comment", {"p_comment": c["id"], "p_reason": None}, a)
    assert r.status_code in (200, 204), r.text
    row = ok(_svc("GET", "post_comments", params={"id": f"eq.{c['id']}"}))[0]
    assert (row["deleted"], row["body"]) == (True, "[deleted]")
    assert notes(commenter, "moderation") == [(
        "Comment removed by a moderator", 'A Gigvanta moderator removed your comment "Ja, napis mi na Insta".',
        p["id"])]
    assert notes(poster, "moderation") == []
    assert [(x["target_kind"], x["decision"], x["details"]) for x in admin_log(c["id"])] == [
        ("comment", "delete", {"excerpt": "Ja, napis mi na Insta"})]
    refused(rpc("admin_delete_comment", {"p_comment": c["id"], "p_reason": None}, a), "not_found", 404)


def test_a_post_hidden_after_reports_can_be_deleted():
    author = worker()
    p = ok(post("posts", {"body": f"Spam {tag()}"}, author), 201)[0]
    for _ in range(3):
        report(worker(), "post", p["id"], "spam")
    ok(rpc("admin_delete_post", {"p_post": p["id"], "p_reason": None}, admin()))
    assert ok(_svc("GET", "posts", params={"id": f"eq.{p['id']}"}))[0]["deleted"] is True


def test_admin_cannot_delete_their_own_post_or_comment():
    a = admin()
    p = ok(post("posts", {"body": "Muj vlastni"}, a), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": "Muj komentar"}, a), 201)[0]
    refused(rpc("admin_delete_post", {"p_post": p["id"], "p_reason": None}, a), "own_case")
    refused(rpc("admin_delete_comment", {"p_comment": c["id"], "p_reason": None}, a), "own_case")
    assert ok(_svc("GET", "posts", params={"id": f"eq.{p['id']}"}))[0]["deleted"] is False


# ----------------------------------------------------------------------------
# limiting an account
# ----------------------------------------------------------------------------

def restricted(user):
    return _db_scalar(f"select private.is_restricted('{user.id}')") == "t"


def test_admin_limits_an_account_and_lifts_it():
    rogue, kid = employer(), worker(age=15)
    job = new_job(rogue)
    ok(apply(kid, job), 201)
    conv = ok(start_chat(rogue, kid, job), 201)[0]
    a = admin()
    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": True, "p_reason": "Asked for photos"}, a)) is True
    assert restricted(rogue)
    r = say(rogue, conv)
    assert r.status_code == 403 and hint(r) == "restricted", r.text
    limited = ok(_svc("GET", "moderation_restrictions", params={"user_id": f"eq.{rogue.id}"}))
    assert [x["reason"] for x in limited] == ["moderator"]
    assert notes(rogue, "account_restricted") == [(
        "Messaging limited",
        "A Gigvanta moderator limited your account, so you can't message anyone under 18 for now. "
        "Reason: Asked for photos", None)]
    # Again: nothing changes and nobody is told twice.
    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": True, "p_reason": None}, a)) is True
    assert len(notes(rogue, "account_restricted")) == 1

    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": False, "p_reason": "Talked to them"}, a)) is False
    assert not restricted(rogue)
    ok(say(rogue, conv), 201)
    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": False, "p_reason": None}, a)) is False
    assert [(x["target_kind"], x["decision"], x["note"]) for x in admin_log(rogue.id)] == [
        ("user", "restrict", "Asked for photos"), ("user", "lift", "Talked to them")]
    assert len(notes(rogue, "account_restricted")) == 1


def reports_about(user):
    """(target_kind, resolution) of every report about the account and its messages, oldest first."""
    rows = _db_scalar("select coalesce(string_agg(r.target_kind || ':' || coalesce(r.resolution, 'open'), ' ' "
                      "order by r.created_at, r.id), '') from public.reports r "
                      f"where (r.target_kind = 'user' and r.target_id = '{user.id}') or (r.target_kind = 'message' "
                      f"and exists (select 1 from public.messages m where m.id = r.target_id and m.sender_id = '{user.id}'))")
    return rows.split()


def limited_by_reports(tag_=""):
    """An employer limited by three reporters: two about the account, one about a message it sent a minor."""
    e = employer(f"Nahlaseny {tag_}{tag()}")
    kid = worker(age=15)
    job = new_job(e)
    ok(apply(kid, job), 201)
    conv = ok(start_chat(e, kid, job), 201)[0]
    msg = ok(say(e, conv, "Napis mi na WhatsApp"), 201)[0]
    reporters = [worker(), worker(), kid]
    report(reporters[0], "user", e.id, "rude")
    report(reporters[1], "user", e.id, "rude")
    report(kid, "message", msg["id"], "rude")
    assert restricted(e)
    return e, conv, reporters


def test_lifting_a_limit_closes_the_reports_as_a_restore_does():
    # A moderator's Restore in Reports, for comparison.
    m = make_moderator(worker(age=30))
    other, _, other_reporters = limited_by_reports("Obnoveny ")
    r = rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": other.id, "p_decision": "restore",
                                   "p_note": "Domluveno"}, m)
    assert r.status_code in (200, 204), r.text

    e, conv, reporters = limited_by_reports()
    a = admin()
    assert ok(rpc("admin_set_restricted", {"p_user": e.id, "p_on": False, "p_reason": "Domluveno"}, a)) is False
    assert not restricted(e)
    ok(say(e, conv), 201)
    # The reports are closed as by the restore: none open, none counting, each reporter told the same.
    assert reports_about(e) == ["user:dismissed", "user:dismissed", "message:dismissed"]
    assert reports_about(e) == reports_about(other)
    assert queue_row(a, e.id) is None
    told = lambda people: [[(t, b) for t, b, _ in notes(p, "report_reviewed")] for p in people]
    assert told(reporters) == told(other_reporters)
    assert told(reporters[:2]) == [[("Your report was reviewed",
                                     "Thanks for reporting. A Gigvanta moderator looked at it and found no rule broken.")]] * 2
    # So the next report starts again from one: it doesn't limit the account at once.
    report(worker(), "user", e.id, "rude")
    assert not restricted(e)
    ok(say(e, conv), 201)
    # The log: the restore as a moderator's, then the admin's lift.
    assert full_log(e.id) == [("report", "restore", "Domluveno"), ("admin", "lift", "Domluveno")]
    assert full_log(other.id) == [("report", "restore", "Domluveno")]
    # Nobody else's limit or reports change.
    assert restricted(other) is False


def test_lifting_a_limit_without_reports_logs_only_the_lift():
    w = worker()
    a = admin()
    assert ok(rpc("admin_set_restricted", {"p_user": w.id, "p_on": True, "p_reason": None}, a)) is True
    assert ok(rpc("admin_set_restricted", {"p_user": w.id, "p_on": False, "p_reason": None}, a)) is False
    assert full_log(w.id) == [("admin", "restrict", None), ("admin", "lift", None)]
    # Nobody to tell: no reports were reviewed.
    assert notes(w, "account_restricted") and not notes(w, "report_reviewed")


def test_lifting_what_isnt_limited_closes_nothing():
    e = employer()
    for _ in range(2):
        report(worker(), "user", e.id, "rude")
    assert not restricted(e)
    assert ok(rpc("admin_set_restricted", {"p_user": e.id, "p_on": False, "p_reason": None}, admin())) is False
    assert reports_about(e) == ["user:open", "user:open"]
    assert full_log(e.id) == []


def test_account_rows_in_the_log_keep_the_name_everyone_saw():
    t = tag()
    a = admin()
    w = worker(age=17, name=f"Jana{t} Skryta{t}")
    ok(patch("profiles", {"private_profile": True}, w, params={"id": f"eq.{w.id}"}))
    shown = f"Jana{t} S."
    ok(rpc("admin_set_restricted", {"p_user": w.id, "p_on": True, "p_reason": None}, a))
    ok(rpc("admin_set_restricted", {"p_user": w.id, "p_on": False, "p_reason": None}, a))
    grown = worker(age=30, name=f"Marek{t} Moderator{t}")
    ok(rpc("admin_add_moderator", {"p_user": grown.id}, a))
    # A later rename doesn't change what the log says.
    ok(patch("private_details", {"full_name": f"Marek{t} Jiny{t}"}, grown, params={"user_id": f"eq.{grown.id}"}))
    ok(rpc("admin_remove_moderator", {"p_user": grown.id}, a))
    assert [(x["decision"], x["details"]) for x in admin_log(w.id)] == [
        ("restrict", {"name": shown}), ("lift", {"name": shown})]
    assert [(x["decision"], x["details"]) for x in admin_log(grown.id)] == [
        ("add_moderator", {"name": f"Marek{t} Moderator{t}"}), ("remove_moderator", {"name": f"Marek{t} Jiny{t}"})]
    # Never the full name of a private profile, an email or a year of birth.
    raw = str(admin_log(w.id)) + str(admin_log(grown.id))
    assert f"Skryta{t}" not in raw and w.email not in raw and grown.email not in raw
    details = str([x["details"] for x in admin_log(w.id) + admin_log(grown.id)])
    assert str(YEAR - 18) not in details and str(YEAR - 31) not in details


def test_a_deleted_account_leaves_the_log_without_its_name():
    t = tag()
    a = admin()
    gone = worker(age=30, name=f"Petra{t} Odesla{t}")
    stays = worker(age=30, name=f"Ota{t} Zustal{t}")
    for u in (gone, stays):
        ok(rpc("admin_set_restricted", {"p_user": u.id, "p_on": True, "p_reason": None}, a))
    _db_scalar(f"delete from auth.users where id = '{gone.id}'")
    # The rows stay; only the name is gone, and only the deleted account's.
    assert [(x["decision"], x["details"]) for x in admin_log(gone.id)] == [("restrict", {})]
    assert [(x["decision"], x["details"]) for x in admin_log(stays.id)] == [
        ("restrict", {"name": f"Ota{t} Zustal{t}"})]


def test_admin_cannot_limit_themselves_or_a_missing_account():
    a = admin()
    refused(rpc("admin_set_restricted", {"p_user": a.id, "p_on": True, "p_reason": None}, a), "own_case")
    assert not restricted(a)
    refused(rpc("admin_set_restricted", {"p_user": str(uuid.uuid4()), "p_on": True, "p_reason": None}, a),
            "not_found", 404)
    r = rpc("admin_set_restricted", {"p_user": worker().id, "p_on": None, "p_reason": None}, a)
    assert r.status_code == 400, r.text


# ----------------------------------------------------------------------------
# naming moderators
# ----------------------------------------------------------------------------

def mods(user):
    return {m["user_id"]: m for m in ok(rpc("admin_list_moderators", {}, user))}


def test_admin_names_and_removes_a_moderator():
    a = admin()
    m = worker(age=30, name=f"Marta Moderatorova {tag()}")
    assert ok(rpc("am_i_moderator", {}, m)) is False
    assert ok(rpc("admin_add_moderator", {"p_user": m.id}, a)) == "added"
    assert ok(rpc("am_i_moderator", {}, m)) is True
    assert ok(rpc("admin_add_moderator", {"p_user": m.id}, a)) == "already"
    listed = mods(a)
    assert set(listed[m.id]) == {"user_id", "display_name", "role", "is_admin", "note", "created_at"}
    assert (listed[m.id]["display_name"], listed[m.id]["role"], listed[m.id]["is_admin"]) == (
        m.data["full_name"], "worker", False)
    assert listed[a.id]["is_admin"] is True

    assert ok(rpc("admin_remove_moderator", {"p_user": m.id}, a)) == "removed"
    assert ok(rpc("am_i_moderator", {}, m)) is False
    assert ok(rpc("admin_remove_moderator", {"p_user": m.id}, a)) == "not_moderator"
    assert m.id not in mods(a)
    assert [(x["target_kind"], x["decision"]) for x in admin_log(m.id)] == [
        ("user", "add_moderator"), ("user", "remove_moderator")]


def test_admins_stay_admins():
    a, other = admin(), admin()
    refused(rpc("admin_remove_moderator", {"p_user": other.id}, a), "is_admin")
    refused(rpc("admin_remove_moderator", {"p_user": a.id}, a), "is_admin")
    assert ok(rpc("am_i_admin", {}, other)) is True
    # An admin moderates already; naming them changes nothing.
    assert ok(rpc("admin_add_moderator", {"p_user": other.id}, a)) == "admin"
    assert ok(_svc("GET", "moderators", params={"user_id": f"eq.{other.id}"})) == []


def test_someone_under_18_is_not_made_a_moderator():
    a = admin()
    kid = worker(age=16)
    refused(rpc("admin_add_moderator", {"p_user": kid.id}, a), "moderator_minor")
    assert ok(rpc("am_i_moderator", {}, kid)) is False
    refused(rpc("admin_add_moderator", {"p_user": str(uuid.uuid4())}, a), "not_found", 404)


# ----------------------------------------------------------------------------
# finding people
# ----------------------------------------------------------------------------

FIND_KEYS = {"id", "display_name", "role", "created_at", "is_moderator", "is_admin", "restricted",
             "suspended", "suspended_until"}   # the last two: 20261227100100_suspension.sql


def find(user, q):
    return ok(rpc("admin_find_users", {"p_query": q}, user))


def test_find_by_part_of_the_name_without_private_details():
    t = tag()
    a = admin()
    # An adult: someone under 18 starts with a private profile, found only by
    # the name others see (below).
    w = worker(age=19, name=f"Zuzana Hledana{t}")
    e = employer(f"Kavarna Hledana{t}")
    make_moderator(e)
    found = find(a, f"hledana{t}")
    assert sorted(f["id"] for f in found) == sorted([w.id, e.id])
    for f in found:
        assert set(f) == FIND_KEYS, f
    by_id = {f["id"]: f for f in found}
    assert (by_id[w.id]["role"], by_id[w.id]["is_moderator"], by_id[w.id]["restricted"]) == ("worker", False, False)
    assert by_id[e.id]["is_moderator"] is True and by_id[e.id]["is_admin"] is False
    # Nothing private in the answer: no email, no year of birth.
    raw = str(found)
    assert w.email not in raw and e.email not in raw
    for f in found:
        assert YEAR - 20 not in f.values() and str(YEAR - 20) not in f.values()


def test_a_private_profile_is_found_only_by_the_name_others_see():
    t = tag()
    w = worker(name=f"Jana{t} Skryta{t}")
    ok(patch("profiles", {"private_profile": True}, w, params={"id": f"eq.{w.id}"}))
    a = admin()
    assert find(a, f"Skryta{t}") == []
    found = find(a, f"Jana{t}")
    assert [(f["id"], f["display_name"]) for f in found] == [(w.id, f"Jana{t} S.")]
    # Someone under 18 starts that way (20261224100000_minor_privacy.sql).
    kid = worker(age=17, name=f"Ema{t} Mlada{t}")
    assert find(a, f"Mlada{t}") == []
    assert [(f["id"], f["display_name"]) for f in find(a, f"Ema{t}")] == [(kid.id, f"Ema{t} M.")]


def test_find_by_account_id_and_the_limits_of_a_search():
    a = admin()
    w = worker(name=f"Podle Id {tag()}")
    assert [f["id"] for f in find(a, w.id)] == [w.id]
    assert [f["id"] for f in find(a, f"  {w.id.upper()} ")] == [w.id]
    for q in ("", " ", "x", " y "):
        refused(rpc("admin_find_users", {"p_query": q}, a), "query_short", 400)
    refused(rpc("admin_find_users", {"p_query": None}, a), "query_short", 400)
    # % and _ are plain characters, not patterns.
    assert find(a, "%%") == [] and find(a, "__") == []


def test_at_most_twenty_people_exact_name_first():
    t = tag()
    exact = worker(name=f"Ota{t}")
    for i in range(21):
        worker(name=f"Ota{t} Dalsi {i:02d}")
    found = find(admin(), f"ota{t}")
    assert len(found) == 20
    assert found[0]["id"] == exact.id


def test_find_marks_limited_accounts_and_admins():
    t = tag()
    a = admin(name=f"Admin Spravce{t}")
    w = worker(name=f"Omezeny Spravce{t}")
    ok(rpc("admin_set_restricted", {"p_user": w.id, "p_on": True, "p_reason": None}, a))
    by_id = {f["id"]: f for f in find(a, f"Spravce{t}")}
    assert by_id[w.id]["restricted"] is True
    assert by_id[a.id]["is_admin"] is True and by_id[a.id]["restricted"] is False


# ----------------------------------------------------------------------------
# what admins still can't do
# ----------------------------------------------------------------------------

def test_admins_read_no_private_messages_or_details():
    a = admin()
    e, w = employer(), worker()
    job = new_job(e)
    ok(apply(w, job), 201)
    conv = ok(start_chat(e, w, job), 201)[0]
    ok(say(e, conv, "Tajna zprava"), 201)
    assert ok(get("messages", a, params={"conversation_id": f"eq.{conv['id']}"})) == []
    assert ok(get("conversations", a, params={"id": f"eq.{conv['id']}"})) == []
    assert ok(get("private_details", a, params={"user_id": f"eq.{w.id}"})) == []
    assert ok(get("notifications", a, params={"user_id": f"eq.{e.id}"})) == []
    assert ok(get("applications", a, params={"job_id": f"eq.{job['id']}"})) == []
    # The moderators' operator tools stay with the service key.
    assert rpc("moderation_resolve", {"p_target_kind": "user", "p_target_id": w.id, "p_decision": "restore"},
               a).status_code in (401, 403, 404)


def test_the_log_shows_admin_actions_to_every_moderator():
    a = admin(name=f"Spravce Logu {tag()}")
    author = worker()
    p = ok(post("posts", {"body": "Nevhodne"}, author), 201)[0]
    ok(rpc("admin_delete_post", {"p_post": p["id"], "p_reason": "Rude"}, a))
    m = make_moderator(worker(age=30))
    rows = [r for r in ok(rpc("mod_log", {"p_limit": 200}, m)) if r["target_id"] == p["id"]]
    assert len(rows) == 1
    r = rows[0]
    assert (r["action"], r["target_kind"], r["decision"], r["note"], r["moderator_id"], r["moderator_name"]) == (
        "admin", "post", "delete", "Rude", a.id, a.data["full_name"])
    assert r["details"] == {"excerpt": "Nevhodne"}


# ----------------------------------------------------------------------------
# the migrations
# ----------------------------------------------------------------------------

def test_the_migration_applies_again():
    apply_twice(MIGRATION)
    assert ok(rpc("am_i_admin", {}, admin())) is True


def test_the_follow_ups_apply_again():
    apply_twice(FOLLOWUPS)
    a = admin()
    job = new_job(employer(), title=f"Znovu {tag()}")
    ok(edit(a, job, {"title": "Znovu upraveno"}))
    assert admin_log(job["id"])[0]["details"] == {"fields": ["title"], "title": "Znovu upraveno"}


def test_the_moderation_emails_apply_again():
    apply_twice(MOD_EMAILS)
    for title in ("Job edited by a moderator", "Job removed by a moderator", "Post removed by a moderator",
                  "Comment removed by a moderator"):
        assert _db_scalar(f"select private.email_group('moderation', '{title}')") == "account"
    a, e = admin(), employer()
    job = new_job(e, title=f"Znovu {tag()}")
    ok(edit(a, job, {"title": "Znovu upraveno"}))
    assert _db_scalar("select private.email_items_for(n.user_id, array[n.id]) -> 0 ->> 'job' from public.notifications n "
                      f"where n.user_id = '{e.id}' and n.kind = 'moderation'") == "Znovu upraveno"
