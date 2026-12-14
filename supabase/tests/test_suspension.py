"""Suspension (20261227100100_suspension.sql): an admin suspends an account
with a reason and an optional end date. The account is signed out and can't
sign in, can't put any new text or content in front of other people (403 hint
`suspended`), and its open jobs, posts and comments are hidden and recorded.
Nothing is deleted. Lifting (or the end date) restores exactly what the
suspension hid; what reports hid stays hidden.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import datetime
import subprocess
import time

import pytest

from test_backend import (new_job_body, YEAR, PASSWORD, URL, S, worker, employer, new_job, apply, set_status, post, get, patch,
                          ok, rpc, hint, notifications, start_chat, say, _headers, _svc, _db_scalar, DB_CONTAINER,
                          SERVICE, _db_lock)
from test_admins import admin, make_admin
from test_moderators import make_moderator, report

MIGRATION = "supabase/migrations/20261227100100_suspension.sql"

# The address suspended accounts are told about on a test stack: the website's
# browser tests set the same one (tests/web/e2e/fixtures.mjs SUSPENSION_CONTACT),
# so a server run and a browser run on one stack at once agree on it.
CONTACT = "pomoc@example.org"


def settings_window():
    """Keeps two server runs on one stack from changing private.suspension_settings
    (one row for the whole database) under each other's tests."""
    return _db_lock("gigvanta tests: suspension settings", shared=False)


def suspend(by, user, reason="Podvodne nabidky", until=None):
    return rpc("admin_suspend_account", {"p_user": user.id, "p_reason": reason, "p_until": until}, by)


def lift(by, user, reason=None):
    return rpc("admin_lift_suspension", {"p_user": user.id, "p_reason": reason}, by)


def refused(r, hint_, status=403):
    assert r.status_code == status, r.text
    assert hint(r) == hint_, r.text


def sign_in(user):
    return S.post(f"{URL}/auth/v1/token", params={"grant_type": "password"}, headers=_headers(prefer=None),
                  json={"email": user.email, "password": PASSWORD})


def refresh(token):
    return S.post(f"{URL}/auth/v1/token", params={"grant_type": "refresh_token"}, headers=_headers(prefer=None),
                  json={"refresh_token": token})


def svc_row(table, row_id):
    rows = ok(_svc("GET", table, params={"id": f"eq.{row_id}"}))
    return rows[0] if rows else None


def job_visible(user, job_id):
    """Whether the job is in public_jobs for the user (looked up by id: a list
    of every id stops at PostgREST's 1000 rows)."""
    return bool(ok(get("public_jobs", user, params={"select": "id", "id": f"eq.{job_id}"})))


def in_feed(user, post_id):
    return bool(ok(get("public_feed", user, params={"select": "id", "id": f"eq.{post_id}"})))


def admin_rows(target_id):
    return [(r["decision"], r["note"], r["details"])
            for r in ok(_svc("GET", "moderation_log", params={"target_id": f"eq.{target_id}", "action": "eq.admin",
                                                              "order": "id.asc"}))]


def counts_about(user):
    """How many rows every content table holds that belong to the account."""
    q = {
        "jobs": f"employer_id = '{user.id}'",
        "posts": f"author_id = '{user.id}'",
        "post_comments": f"author_id = '{user.id}'",
        "post_likes": f"user_id = '{user.id}'",
        "messages": f"sender_id = '{user.id}'",
        "conversations": f"'{user.id}' in (user_a, user_b)",
        "applications": f"worker_id = '{user.id}' or job_id in (select id from public.jobs where employer_id = '{user.id}')",
        "reviews": f"'{user.id}' in (reviewer_id, target_id)",
        "reports": f"reporter_id = '{user.id}'",
        "profiles": f"id = '{user.id}'",
        "private_details": f"user_id = '{user.id}'",
        "blocked_users": f"blocker_id = '{user.id}'",
    }
    sql = " union all ".join(f"select '{t}', count(*) from public.{t} where {w}" for t, w in q.items())
    return dict(line.split("|") for line in _db_scalar(sql).splitlines())


def busy_employer():
    """An employer with an open job (one applicant), a closed job, a job
    moderators hid after reports, a post, a comment and a chat."""
    e, w = employer("Pochybna Firma"), worker(name="Karel Hodny")
    open_job = new_job(e, title="Uklid skladu")
    app = ok(apply(w, open_job), 201)[0]
    closed_job = new_job(e, title="Stary inzerat")
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{closed_job['id']}"}))
    reported_job = new_job(e, title="Nahlaseny inzerat")
    for _ in range(3):
        report(worker(), "job", reported_job["id"])
    assert svc_row("jobs", reported_job["id"])["hidden"] is True
    p = ok(post("posts", {"body": "Hledame lidi na vikend"}, e), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": "Piste do zprav"}, e), 201)[0]
    conv = ok(start_chat(w, e, open_job), 201)[0]
    ok(say(w, conv, "Dobry den"), 201)
    return dict(e=e, w=w, open_job=open_job, closed_job=closed_job, reported_job=reported_job, post=p, comment=c,
                conv=conv, app=app)


# ----------------------------------------------------------------------------
# signing in
# ----------------------------------------------------------------------------

def test_a_suspended_account_cant_sign_in_or_refresh_until_lifted():
    a, w = admin(), worker()
    tok = ok(sign_in(w))
    res = ok(suspend(a, w, "Obtezovani"))
    assert res["suspended"] is True and res["signed_out"] is True and res["reason"] == "Obtezovani"
    r = sign_in(w)
    assert r.status_code == 400 and "banned" in r.text, r.text
    assert refresh(tok["refresh_token"]).status_code >= 400
    assert _db_scalar(f"select count(*) from auth.sessions where user_id = '{w.id}'") == "0"
    assert _db_scalar(f"select count(*) from auth.refresh_tokens where user_id = '{w.id}'") == "0"

    res = ok(lift(a, w, "Omyl"))
    assert res["lifted"] is True and res["signed_in"] is True
    assert ok(sign_in(w))["user"]["id"] == w.id
    assert _db_scalar(f"select banned_until is null from auth.users where id = '{w.id}'") == "t"


def test_an_end_date_bans_until_then_and_the_job_lifts_it():
    a, e = admin(), employer()
    job = new_job(e)
    until = (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=4)).isoformat()
    res = ok(suspend(a, e, until=until))
    assert res["until"] is not None and res["hidden"] == {"jobs": 1, "posts": 0, "comments": 0}
    assert _db_scalar(f"select banned_until between now() and now() + interval '1 minute' "
                      f"from auth.users where id = '{e.id}'") == "t"
    refused(post("posts", {"body": "x"}, e), "suspended")
    time.sleep(5)
    # Past the end: the guard and GoTrue stop by themselves ...
    assert ok(sign_in(e))["user"]["id"] == e.id
    ok(post("posts", {"body": "Zase tu"}, e), 201)
    assert not job_visible(e, job["id"])
    # The Users tab says it has ended already, not "still in force".
    st = ok(rpc("admin_suspension", {"p_user": e.id}, a))
    assert st["suspended"] is False and st["current"] is None
    assert [h["ended"] for h in st["history"]] == ["ended"] and st["history"][0]["lifted_at"] is None
    # ... and the job lifts it and shows the job again.
    assert int(_db_scalar("select private.end_expired_suspensions()")) >= 1
    assert job_visible(e, job["id"])
    assert [d for d, _, _ in admin_rows(e.id)] == ["suspend", "suspension_ended"]
    st = ok(rpc("admin_suspension", {"p_user": e.id}, a))
    assert st["suspended"] is False and st["current"] is None
    assert [h["ended"] for h in st["history"]] == ["ended"]


def test_the_job_skips_an_account_an_admin_is_changing_instead_of_waiting():
    """The job takes the account's lock before its row, as the admin
    functions do: while an admin holds the account (re-suspending it, say),
    the job leaves it for the next run instead of waiting for the admin
    (who would then wait for the job's row lock: a deadlock)."""
    a, e = admin(), employer()
    job = new_job(e)
    until = (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=3)).isoformat()
    ok(suspend(a, e, until=until))
    time.sleep(4)
    holder = subprocess.Popen(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                               "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                               "-U", "postgres", "-d", "postgres"],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        holder.stdin.write("select pg_advisory_lock(hashtext('gigvanta.suspension'), "
                           f"hashtext('{e.id}')); select 'held';\n")
        holder.stdin.flush()
        for line in holder.stdout:
            if line.strip() == "held":
                break
        # Without waiting (a lock wait would hit the timeout and fail here).
        _db_scalar("set lock_timeout = '3s'; select private.end_expired_suspensions();")
        assert _db_scalar(f"select count(*) from private.suspensions where user_id = '{e.id}' "
                          "and lifted_at is null") == "1"
        assert not job_visible(e, job["id"])
    finally:
        holder.stdin.close()
        holder.wait(timeout=60)
    # The next run lifts it.
    assert int(_db_scalar("select private.end_expired_suspensions()")) >= 1
    assert _db_scalar(f"select count(*) from private.suspensions where user_id = '{e.id}' "
                      "and lifted_at is null") == "0"
    assert job_visible(e, job["id"])


# ----------------------------------------------------------------------------
# what a still-valid access token can do
# ----------------------------------------------------------------------------

def test_a_suspended_worker_can_put_nothing_new_in_front_of_others():
    a = admin()
    e, w, other = employer(), worker(name="Pavla Ostra"), worker(name="Jan Dobry")
    job, done = new_job(e), new_job(e)
    app = ok(apply(w, done), 201)[0]
    for st in ("accepted", "in_progress", "completed"):
        ok(set_status(e, app["id"], st))
    pending = ok(apply(w, new_job(e)), 201)[0]
    conv = ok(start_chat(w, e, done), 201)[0]
    msg = ok(say(w, conv), 201)[0]
    p = ok(post("posts", {"body": "Muj prispevek"}, other), 201)[0]
    mine = ok(post("posts", {"body": "Moje"}, w), 201)[0]
    ok(suspend(a, w))

    refused(say(w, conv, "Jeste neco"), "suspended")
    refused(start_chat(w, other), "suspended")
    refused(apply(w, job), "suspended")
    refused(post("posts", {"body": "Novy"}, w), "suspended")
    refused(post("post_comments", {"post_id": p["id"], "body": "Komentar"}, w), "suspended")
    refused(post("post_likes", {"post_id": p["id"]}, w), "suspended")
    refused(post("reviews", {"job_id": done["id"], "target_id": e.id, "rating": 1, "comment": "Hrozne"}, w),
            "suspended")
    # Editing what is there is refused too.
    refused(patch("messages", {"body": "zmeneno"}, w, params={"id": f"eq.{msg['id']}"}), "suspended")
    refused(patch("posts", {"body": "zmeneno"}, w, params={"id": f"eq.{mine['id']}"}), "suspended")
    refused(patch("applications", {"cover_message": "jiny text"}, w, params={"id": f"eq.{pending['id']}"}),
            "suspended")
    for fields in ({"display_name": "Nove jmeno"}, {"bio": "Napiste mi na ..."}, {"skills": "vse"},
                   {"location": "Brno"}, {"experience": "hodne"}, {"avatar_color": "#000000"}):
        refused(patch("profiles", fields, w, params={"id": f"eq.{w.id}"}), "suspended")
    refused(patch("private_details", {"full_name": "Jina Osoba"}, w, params={"user_id": f"eq.{w.id}"}), "suspended")
    # A private profile can't be made public, but a public one can be made private.
    ok(patch("profiles", {"private_profile": True}, w, params={"id": f"eq.{w.id}"}))
    refused(patch("profiles", {"private_profile": False}, w, params={"id": f"eq.{w.id}"}), "suspended")

    # Reading, reporting, blocking, withdrawing, deleting a post, private
    # settings and the data download stay allowed.
    assert ok(get("messages", w, params={"conversation_id": f"eq.{conv['id']}"}))
    report(w, "post", p["id"])
    ok(post("blocked_users", {"blocked_id": other.id}, w), 201)
    assert ok(set_status(w, pending["id"], "withdrawn"))[0]["status"] == "withdrawn"
    ok(patch("posts", {"deleted": True}, w, params={"id": f"eq.{mine['id']}"}))
    ok(patch("private_details", {"phone": "+420 600 000 000"}, w, params={"user_id": f"eq.{w.id}"}))
    note = [n for n in notifications(w) if n["kind"] == "account_suspended"][0]
    ok(patch("notifications", {"read": True}, w, params={"id": f"eq.{note['id']}"}))
    data = ok(rpc("export_my_data", {}, w))
    assert data and "profile" in str(data)

    # After the lift everything works again.
    ok(lift(a, w))
    ok(say(w, conv, "Uz zase muzu"), 201)
    ok(patch("profiles", {"bio": "Ahoj"}, w, params={"id": f"eq.{w.id}"}))


def test_a_suspended_employer_can_post_no_job_but_can_close_one():
    a, e, w = admin(), employer(), worker()
    job = new_job(e)
    conv = ok(start_chat(w, e, job), 201)[0]
    ok(say(w, conv), 201)
    ok(suspend(a, e))
    refused(post("jobs", {**new_job_fields(), "title": "Novy inzerat"}, e), "suspended")
    refused(patch("jobs", {"description": "Jiny popis"}, e, params={"id": f"eq.{job['id']}"}), "suspended")
    refused(say(e, conv, "Odpoved"), "suspended")
    assert ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))[0]["status"] == "closed"
    refused(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{job['id']}"}), "suspended")
    # The worker can still write to the suspended employer; only the suspended side is held.
    ok(say(w, conv, "Haló?"), 201)
    # A verification request goes to moderators: refused too.
    from test_verification import company_request
    refused(company_request(e), "suspended")


def new_job_fields():
    from test_backend import new_job_body
    return new_job_body()


def test_a_suspended_account_can_still_delete_itself():
    a, w = admin(), worker()
    ok(post("posts", {"body": "Neco"}, w), 201)
    ok(suspend(a, w))
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, w)) == "deleted"
    # The suspension record stays (no foreign key), and lifting it is harmless.
    assert _db_scalar(f"select count(*) from private.suspensions where user_id = '{w.id}'") == "1"
    assert ok(lift(a, w))["lifted"] is True


# ----------------------------------------------------------------------------
# hiding and restoring
# ----------------------------------------------------------------------------

def test_suspending_hides_and_lifting_restores_exactly_what_was_hidden():
    a = admin()
    x = busy_employer()
    e, w = x["e"], x["w"]
    before = counts_about(e)
    assert job_visible(w, x["open_job"]["id"]) and in_feed(w, x["post"]["id"])

    res = ok(suspend(a, e, "Falesne inzeraty"))
    assert res["hidden"] == {"jobs": 1, "posts": 1, "comments": 1}
    assert not job_visible(w, x["open_job"]["id"])
    assert not in_feed(w, x["post"]["id"])
    assert svc_row("post_comments", x["comment"]["id"])["hidden"] is True
    assert svc_row("jobs", x["closed_job"]["id"])["hidden"] is False
    assert [(d, n) for d, n, _ in admin_rows(e.id)] == [("suspend", "Falesne inzeraty")]
    details = admin_rows(e.id)[0][2]
    assert details["hidden"] == {"jobs": 1, "posts": 1, "comments": 1} and details["signed_out"] is True
    assert details["name"] == ok(get("profiles", w, params={"id": f"eq.{e.id}"}))[0]["display_name"]

    # The applicant hears the job is on hold, never that it was reported.
    held = [n for n in notifications(w) if n["kind"] == "job_hidden"]
    assert [n["title"] for n in held] == ["Job on hold"] and "reported" not in held[0]["body"]
    # Nor the job's title: the employer's words reach nobody while suspended.
    assert x["open_job"]["title"] not in held[0]["body"] and held[0]["link_id"] == x["open_job"]["id"]
    # The employer gets the notice with the reason, and no "hidden after reports".
    mine = notifications(e)
    assert [n["link_id"] for n in mine if n["title"] == "Job hidden after reports"] == [x["reported_job"]["id"]]
    notice = [n for n in mine if n["kind"] == "account_suspended"]
    assert len(notice) == 1 and notice[0]["title"] == "Account suspended"
    assert "Reason: Falesne inzeraty" in notice[0]["body"] and "To ask about it" in notice[0]["body"]

    res = ok(lift(a, e, "Vyreseno"))
    assert res["restored"] == {"jobs": 1, "posts": 1, "comments": 1} and res["kept_hidden"] == 0
    assert job_visible(w, x["open_job"]["id"]) and in_feed(w, x["post"]["id"])
    assert svc_row("post_comments", x["comment"]["id"])["hidden"] is False
    # The job moderators hid before stays hidden; the closed one stays closed.
    assert svc_row("jobs", x["reported_job"]["id"])["hidden"] is True
    assert svc_row("jobs", x["closed_job"]["id"])["status"] == "closed"
    assert [(d, n) for d, n, _ in admin_rows(e.id)] == [("suspend", "Falesne inzeraty"), ("lift_suspension", "Vyreseno")]
    assert [n["title"] for n in notifications(e) if n["kind"] == "account_suspended"] == \
        ["Account suspended", "Suspension lifted"]
    # Nothing was deleted.
    assert counts_about(e) == before


def test_what_reports_hid_during_the_suspension_stays_hidden():
    a, e = admin(), employer()
    p1 = ok(post("posts", {"body": "Prvni"}, e), 201)[0]
    p2 = ok(post("posts", {"body": "Druhy"}, e), 201)[0]
    job = new_job(e)
    ok(suspend(a, e))
    for _ in range(3):
        report(worker(), "post", p1["id"])
    m = make_moderator(worker(age=30))
    report(worker(), "job", job["id"])
    ok(rpc("mod_resolve_report", {"p_target_kind": "job", "p_target_id": job["id"], "p_decision": "uphold",
                                  "p_note": None}, m))
    res = ok(lift(a, e))
    assert res["restored"] == {"jobs": 0, "posts": 1, "comments": 0} and res["kept_hidden"] == 2
    assert svc_row("posts", p1["id"])["hidden"] is True
    assert svc_row("posts", p2["id"])["hidden"] is False
    assert svc_row("jobs", job["id"])["hidden"] is True


# ----------------------------------------------------------------------------
# who may do it
# ----------------------------------------------------------------------------

def test_only_admins_suspend_and_lift():
    a, w = admin(), worker()
    m = make_moderator(worker(age=30))
    for caller in (worker(), employer(), m):
        refused(suspend(caller, w), "not_admin")
        refused(lift(caller, w), "not_admin")
        refused(rpc("admin_suspension", {"p_user": w.id}, caller), "not_admin")
        refused(rpc("admin_list_suspensions", {}, caller), "not_admin")
    assert rpc("admin_suspend_account", {"p_user": w.id, "p_reason": "x"}).status_code in (401, 403)
    assert not _db_scalar(f"select count(*) from private.suspensions where user_id = '{w.id}'") != "0"


def test_the_refusals():
    a, a2, w = admin(), admin(), worker()
    refused(suspend(a, a), "own_case")
    refused(suspend(a, a2), "is_admin")
    refused(lift(a, a), "own_case")
    refused(rpc("admin_suspend_account", {"p_user": "00000000-0000-4000-8000-000000000001", "p_reason": "x"}, a),
            "not_found", 404)
    refused(suspend(a, w, "   "), "reason_required", 400)
    refused(suspend(a, w, "x" * 201), "reason_long", 400)
    refused(suspend(a, w, until="2020-01-01T00:00:00Z"), "bad_until", 400)
    # Not a finite time within 10 years: GoTrue would answer 500 for the
    # account's sign-in ('infinity') or for every admin user lookup and list
    # (a year past 9999).
    now = datetime.datetime.now(datetime.timezone.utc)
    for until in ("infinity", "-infinity", "10000-01-01T00:00:00Z", "30000-01-01T00:00:00+00:00",
                  (now + datetime.timedelta(days=3660)).isoformat()):
        refused(suspend(a, w, until=until), "bad_until", 400)
    assert _db_scalar(f"select count(*) from private.suspensions where user_id = '{w.id}'") == "0"
    assert _db_scalar(f"select banned_until is null from auth.users where id = '{w.id}'") == "t"
    # Nor can such an end get into the table any other way.
    for until in ("'infinity'", "now() + interval '11 years'"):
        r = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-qtA",
                            "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres", "-c",
                            "insert into private.suspensions (user_id, reason, until, suspended_by) "
                            f"values ('{w.id}', 'x', {until}, '{a.id}')"], capture_output=True, text=True)
        assert r.returncode != 0 and "check constraint" in r.stderr, r.stderr
    # Up to 10 years is fine.
    res = ok(suspend(a, w, until=(now + datetime.timedelta(days=3640)).isoformat()))
    assert res["until"] is not None
    r = sign_in(w)
    assert r.status_code == 400 and "banned" in r.text, r.text
    svc = {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}"}
    assert S.get(f"{URL}/auth/v1/admin/users/{w.id}", headers=svc).status_code == 200
    assert S.get(f"{URL}/auth/v1/admin/users", headers=svc, params={"per_page": 1}).status_code == 200
    assert ok(lift(a, w))["lifted"] is True
    ok(suspend(a, w))
    refused(suspend(a, w), "already_suspended", 409)
    # An admin named later can't be suspended either, but can be lifted.
    make_admin(w)
    assert ok(lift(a, w))["lifted"] is True
    assert ok(lift(a, w))["lifted"] is False


def test_moderators_suspend_only_when_the_owner_allows_it():
    a, w = admin(), worker()
    m, m2 = make_moderator(worker(age=30)), make_moderator(worker(age=31))
    with settings_window():
        _moderators_suspend_only_when_the_owner_allows_it(a, w, m, m2)


def _moderators_suspend_only_when_the_owner_allows_it(a, w, m, m2):
    _db_scalar("update private.suspension_settings set moderators_may_suspend = true")
    try:
        refused(suspend(m, m2), "is_moderator")
        assert ok(suspend(m, w))["suspended"] is True
        assert ok(lift(m, w))["lifted"] is True
        # An admin can suspend a moderator, and only an admin lifts that.
        assert ok(suspend(a, m2))["suspended"] is True
        refused(lift(m, m2), "is_moderator")
        assert _db_scalar(f"select private.is_suspended('{m2.id}')") == "t"
        assert _db_scalar(f"select private.is_moderator('{m2.id}')") == "f"
        ok(lift(a, m2))
        # A suspension an admin imposed is the admin's to lift.
        w2 = worker()
        ok(suspend(a, w2))
        refused(lift(m, w2), "admin_suspension")
        assert _db_scalar(f"select private.is_suspended('{w2.id}')") == "t"
        assert ok(lift(a, w2))["lifted"] is True
    finally:
        _db_scalar("update private.suspension_settings set moderators_may_suspend = false")
    refused(suspend(m, w), "not_admin")


def resolve(m, kind, target_id, decision, note=None):
    return rpc("mod_resolve_report", {"p_target_kind": kind, "p_target_id": target_id, "p_decision": decision,
                                      "p_note": note}, m)


def test_a_suspended_moderator_has_no_moderator_rights_until_lifted():
    a = admin()
    m = make_moderator(worker(age=30, name="Zla Moderatorka"))
    victim, applicant = worker(name="Nevinny Clovek"), worker()
    ok(post("reports", {"target_kind": "user", "target_id": victim.id, "reason": "harassment"}, worker()), 201)
    assert ok(rpc("mod_report_queue", {}, m)) is not None
    assert ok(suspend(a, m))["suspended"] is True
    assert _db_scalar(f"select exists (select 1 from public.moderators where user_id = '{m.id}')") == "t"
    assert _db_scalar(f"select private.is_moderator('{m.id}')") == "f"

    refused(rpc("mod_report_queue", {}, m), "not_moderator")
    refused(rpc("mod_log", {"p_limit": 5}, m), "not_moderator")
    refused(resolve(m, "user", victim.id, "uphold", "x"), "not_moderator")
    assert _db_scalar(f"select private.is_restricted('{victim.id}')") == "f"
    refused(rpc("mod_open_document", {"p_user": applicant.id}, m), "not_moderator")
    refused(rpc("mod_decide_verification", {"p_user": applicant.id, "p_decision": "approve", "p_reason": None,
                                            "p_legal_name": None, "p_adult_confirmed": False}, m), "not_moderator")
    refused(rpc("mod_verification_queue", {}, m), "not_moderator")
    with settings_window():
        _db_scalar("update private.suspension_settings set moderators_may_suspend = true")
        try:
            refused(suspend(m, victim, "Pomsta"), "not_admin")
            refused(lift(m, worker()), "not_admin")
            refused(rpc("admin_list_suspensions", {}, m), "not_admin")
        finally:
            _db_scalar("update private.suspension_settings set moderators_may_suspend = false")
    assert _db_scalar(f"select private.is_suspended('{victim.id}')") == "f"

    # Lifting gives the rights back as they were.
    ok(lift(a, m))
    assert _db_scalar(f"select private.is_moderator('{m.id}')") == "t"
    assert isinstance(ok(rpc("mod_report_queue", {}, m)), list)
    # Admins are never suspended, so they keep theirs.
    refused(suspend(a, admin()), "is_admin")


@pytest.mark.parametrize("kind", ["job", "post"])
def test_a_moderator_restoring_a_report_leaves_what_a_suspension_hid_hidden(kind):
    a, m = admin(), make_moderator(worker(age=30))
    e, w = employer("Firma Podezrela"), worker()
    if kind == "job":
        item = new_job(e, title="Brigada sklad X")
        visible = lambda: job_visible(w, item["id"])  # noqa: E731
    else:
        item = ok(post("posts", {"body": "Hledame lidi na vikend"}, e), 201)[0]
        visible = lambda: in_feed(w, item["id"])  # noqa: E731
    table = "jobs" if kind == "job" else "posts"
    report(worker(), kind, item["id"])           # one report: still visible
    assert visible()
    ok(suspend(a, e))
    assert not visible()

    ok(resolve(m, kind, item["id"], "restore"))
    assert _db_scalar(f"select private.is_suspended('{e.id}')") == "t"
    assert not visible() and svc_row(table, item["id"])["hidden"] is True
    # The report is resolved all the same.
    assert _db_scalar(f"select count(*) from public.reports where target_id = '{item['id']}' "
                      "and resolution is null") == "0"
    assert _db_scalar(f"select restored_at is null and not kept_hidden from private.suspension_items "
                      f"where item_id = '{item['id']}'") == "t"
    # Lifting shows it again, as recorded.
    res = ok(lift(a, e))
    assert res["restored"][kind + "s"] == 1 and res["kept_hidden"] == 0, res
    assert visible()
    assert _db_scalar(f"select restored_at is not null and not kept_hidden from private.suspension_items "
                      f"where item_id = '{item['id']}'") == "t"
    # Outside a suspension a moderator's decisions work as before.
    report(worker(), kind, item["id"])
    ok(resolve(m, kind, item["id"], "uphold"))
    assert not visible()
    ok(resolve(m, kind, item["id"], "restore"))
    assert visible()


# ----------------------------------------------------------------------------
# what the screens read
# ----------------------------------------------------------------------------

def test_status_lists_and_the_contact():
    a, w = admin(), worker(name="Zuzana Hledana")
    found = [u for u in ok(rpc("admin_find_users", {"p_query": w.id}, a))]
    assert found[0]["suspended"] is False and found[0]["suspended_until"] is None
    assert ok(rpc("my_suspension", {}, w)) is None

    until = (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=7)).isoformat()
    ok(suspend(a, w, "Spam", until=until))
    found = ok(rpc("admin_find_users", {"p_query": w.id}, a))[0]
    assert found["suspended"] is True and found["suspended_until"] is not None
    assert w.id in [s["user_id"] for s in ok(rpc("admin_list_suspensions", {}, a))]
    st = ok(rpc("admin_suspension", {"p_user": w.id}, a))
    assert st["suspended"] is True and st["current"]["reason"] == "Spam" and st["current"]["suspended_by"] == a.id
    assert st["current"]["hidden"] == {"jobs": 0, "posts": 0, "comments": 0}
    assert [h["ended"] for h in st["history"]] == ["open"]
    mine = ok(rpc("my_suspension", {}, w))
    assert mine["reason"] == "Spam" and mine["until"] is not None and "contact" in mine

    with settings_window():
        old = _db_scalar("select coalesce(contact, '') from private.suspension_settings")
        try:
            _db_scalar(f"update private.suspension_settings set contact = '{CONTACT}'")
            assert ok(rpc("suspension_contact", {})) == CONTACT           # signed out
            assert ok(rpc("my_suspension", {}, w))["contact"] == CONTACT
            w2 = worker()
            ok(suspend(a, w2))
            body = [n for n in notifications(w2) if n["kind"] == "account_suspended"][0]["body"]
            assert f"write to {CONTACT}." in body and len(body) <= 500
            # Signed out, so it doesn't promise reading or reporting; data and deletion go through the address.
            assert "You're signed out until then. To get your data or delete your account, use the contact below." in body
            assert "still read" not in body
        finally:
            # An address someone set by hand comes back; none stays the shared test one
            # (a browser run may be reading it right now).
            if old and old != CONTACT:
                _db_scalar("update private.suspension_settings set contact = '%s'" % old.replace("'", "''"))

    ok(lift(a, w))
    st = ok(rpc("admin_suspension", {"p_user": w.id}, a))
    assert st["suspended"] is False and [h["ended"] for h in st["history"]] == ["lifted"]
    assert w.id not in [s["user_id"] for s in ok(rpc("admin_list_suspensions", {}, a))]


@pytest.mark.parametrize("fn", ["private.is_suspended(uuid)", "private.suspension_guard()",
                                "private.suspension_keeps_hidden()",
                                "private.suspension_hide(bigint, uuid)", "private.suspension_restore(bigint)",
                                "private.suspension_auth(uuid, boolean, timestamptz)",
                                "private.suspension_end(bigint, uuid, text)", "private.end_expired_suspensions()",
                                "private.suspension_plain_notice()", "private.suspension_no_badge()",
                                "private.suspension_remember_email()", "private.jobs_hidden_lock()",
                                "private.id_upload_refusal(uuid, text)", "private.id_documents_check_upload()",
                                "private.job_notice(uuid, uuid, uuid, text, text, text, text, boolean, boolean)",
                                "private.email_items_for(uuid, uuid[])",
                                "public.moderation_resolve(text, uuid, text, text)"])
def test_internal_functions_are_not_callable_by_clients(fn):
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f"


def test_grants_on_the_public_functions():
    for fn in ("public.admin_suspend_account(uuid, text, timestamptz)", "public.admin_lift_suspension(uuid, text)",
               "public.admin_suspension(uuid)", "public.admin_list_suspensions()", "public.my_suspension()"):
        assert _db_scalar(f"select has_function_privilege('anon', '{fn}', 'execute')") == "f", fn
        assert _db_scalar(f"select has_function_privilege('authenticated', '{fn}', 'execute')") == "t", fn
    assert _db_scalar("select has_function_privilege('anon', 'public.suspension_contact()', 'execute')") == "t"
    for t in ("suspensions", "suspension_items", "suspension_settings"):
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_table_privilege('{role}', 'private.{t}', 'select')") == "f"


def test_the_guard_runs_first_on_every_guarded_table():
    tables = _db_scalar("select string_agg(c.relname, ',' order by c.relname) from pg_trigger t "
                        "join pg_class c on c.oid = t.tgrelid where t.tgname = 'a0_suspension_guard'").split(",")
    assert set(tables) >= {"messages", "conversations", "applications", "jobs", "posts", "post_comments", "reviews",
                           "post_likes", "profiles", "private_details", "employer_verifications"}
    first = _db_scalar("select bool_and(t.tgname = (select min(t2.tgname collate \"C\") from pg_trigger t2 "
                       "where t2.tgrelid = t.tgrelid and not t2.tgisinternal and t2.tgtype & 2 = 2)) "
                       "from pg_trigger t where t.tgname = 'a0_suspension_guard'")
    assert first == "t"


def test_migration_is_safe_to_run_twice():
    import os
    import subprocess
    from test_backend import DB_CONTAINER
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
    with open(os.path.join(root, MIGRATION), "rb") as f:
        subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-q",
                        "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres"],
                       stdin=f, check=True, capture_output=True)
    # The files after it again, so the functions they redefine
    # (20261228000000_staff_checks.sql, 20261228000400_suspension_followups.sql)
    # keep their newest bodies for the tests that follow.
    from email_kit import reapply_later
    reapply_later(MIGRATION)


# ----------------------------------------------------------------------------
# found in review
# ----------------------------------------------------------------------------

def test_the_suspension_leaves_tell_job_hidden_to_its_newest_body():
    """Other changes redefine private.tell_job_hidden (an applicant the
    employer may not contact hears of a hidden job without its title); a
    later migration replacing it would undo that. This one stays quiet from
    the caller (jobs_hidden_changed) instead."""
    import os
    import re
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
    with open(os.path.join(root, MIGRATION), encoding="utf-8") as f:
        text = f.read()
    assert not re.search(r"function\s+private\.tell_job_hidden\b", text)
    assert "gigvanta.suspending" not in _db_scalar(
        "select prosrc from pg_proc where oid = 'private.tell_job_hidden(uuid)'::regprocedure")
    assert "gigvanta.suspending" in _db_scalar(
        "select prosrc from pg_proc where oid = 'private.jobs_hidden_changed()'::regprocedure")


def test_reports_still_tell_the_applicants_through_tell_job_hidden():
    e, w = employer(), worker()
    job = new_job(e, title="Brigada v kavarne")
    ok(apply(w, job), 201)
    for _ in range(3):
        report(worker(), "job", job["id"])
    held = [n for n in notifications(w) if n["kind"] == "job_hidden"]
    assert len(held) == 1 and "reported" in held[0]["body"], held
    assert [n["title"] for n in notifications(e) if n["kind"] == "job_hidden"] == ["Job hidden after reports"]


def test_a_title_less_notice_reaches_an_applicant_the_employer_may_not_contact():
    """With 20261227000000's private.job_notice in the tree, the employer
    limited after reports, a 16-year-old applicant: the "hidden after reports"
    notice has no title, and neither has the suspension's own."""
    if _db_scalar("select to_regprocedure('private.job_notice(uuid, uuid, uuid, text, text, text, text, boolean, "
                  "boolean)') is not null") != "t":
        pytest.skip("private.job_notice isn't in this tree yet (20261227000000_safety_highs.sql)")
    a = admin()
    e, minor = employer(), worker(age=16)
    jobs = [new_job(e, title=f"Roznaseni letaku {i}", min_age=15) for i in range(2)]
    for job in jobs:
        ok(apply(minor, job), 201)
    _db_scalar(f"select private.restrict_account('{e.id}', 'reports')")
    assert _db_scalar(f"select private.contact_refusal('{e.id}', '{minor.id}', false) is not null") == "t"
    for _ in range(3):
        report(worker(), "job", jobs[0]["id"])
    ok(suspend(a, e))
    bodies = [n["body"] for n in notifications(minor) if n["kind"] == "job_hidden"]
    assert len(bodies) == 2, bodies
    for b in bodies:
        assert "Roznaseni letaku" not in b, b


@pytest.mark.parametrize("kind", ["job", "post"])
def test_what_reports_hid_before_the_suspension_stays_hidden_when_a_moderator_restores_it(kind):
    a, m = admin(), make_moderator(worker(age=30))
    e, viewer = employer("Firma Podvodna"), worker()
    if kind == "job":
        item = new_job(e, title="Prace z domova")
        visible = lambda: job_visible(viewer, item["id"])  # noqa: E731
    else:
        item = ok(post("posts", {"body": "Rychly vydelek"}, e), 201)[0]
        visible = lambda: in_feed(viewer, item["id"])  # noqa: E731
    for _ in range(3):
        report(worker(), kind, item["id"])
    assert not visible()
    assert ok(suspend(a, e))["hidden"] == {"jobs": 0, "posts": 0, "comments": 0}

    ok(resolve(m, kind, item["id"], "restore"))
    assert not visible(), "shown while the account is suspended"
    assert svc_row("jobs" if kind == "job" else "posts", item["id"])["hidden"] is True
    assert _db_scalar(f"select count(*) from private.suspension_items where item_id = '{item['id']}' "
                      "and restored_at is null and not kept_hidden") == "1"
    # The moderator dismissed the reports, so lifting shows it.
    res = ok(lift(a, e))
    assert res["restored"][kind + "s"] == 1, res
    assert visible()


def test_a_job_an_admin_reopens_during_the_suspension_stays_hidden_until_the_lift():
    a, e, viewer = admin(), employer(), worker()
    job = new_job(e, title="Uzavrena nabidka")
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    ok(suspend(a, e))
    ok(rpc("admin_update_job", {"p_job": job["id"], "p_patch": {"status": "open"}, "p_reason": None}, a))
    row = svc_row("jobs", job["id"])
    assert row["status"] == "open" and row["hidden"] is True
    assert not job_visible(viewer, job["id"])
    # Nobody is told it was reported.
    assert not [n for n in notifications(e) if n["title"] == "Job hidden after reports"]
    ok(lift(a, e))
    assert job_visible(viewer, job["id"])


def test_a_suspended_account_deleted_and_signed_up_again_is_suspended_again():
    from test_backend import signup_raw, User, new_job_body
    a, e = admin(), employer("Firma Podvodna")
    until = (datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=30)).isoformat()
    ok(suspend(a, e, "Podvodne nabidky", until=until))
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, e)) == "deleted"
    email, data, r = signup_raw("Firma Podvodna", "employer", YEAR - 31, email=e.email.upper())
    assert r.status_code == 200, r.text
    new_id = r.json()["user"]["id"]
    assert new_id != e.id
    assert _db_scalar(f"select private.is_suspended('{new_id}')") == "t"
    assert _db_scalar(f"select reason || '|' || (until = (select until from private.suspensions "
                      f"where user_id = '{e.id}')) || '|' || (suspended_by = '{a.id}') "
                      f"from private.suspensions where user_id = '{new_id}'") == "Podvodne nabidky|true|true"
    assert _db_scalar(f"select banned_until > now() from auth.users where id = '{new_id}'") == "t"
    token = r.json().get("access_token")
    if token:
        u = User(email, data, token, new_id)
        refused(post("posts", {"body": "Jsem zpet"}, u), "suspended")
        refused(post("jobs", new_job_body() | {"title": "Prace z domova znovu"}, u), "suspended")
    rows = admin_rows(new_id)
    assert [d for d, _, _ in rows] == ["suspend"] and rows[0][2]["carried_over_from"] is not None
    # Another email starts clean.
    assert _db_scalar(f"select private.is_suspended('{worker().id}')") == "f"


def test_a_suspended_account_can_change_no_conversation_and_no_profile_column_but_privacy():
    a, e, w = admin(), employer(), worker()
    job = new_job(e)
    conv = ok(start_chat(w, e, job), 201)[0]
    ok(say(w, conv), 201)
    ok(suspend(a, w))
    refused(patch("conversations", {"last_message_at": "2030-01-01T00:00:00Z"}, w,
                  params={"id": f"eq.{conv['id']}"}), "suspended")
    # A profile column added later is refused too (an allowlist): tried in a
    # transaction that is rolled back.
    import subprocess
    sql = ("begin; alter table public.profiles add column zz_headline text; "
           "set local role authenticated; "
           f"select set_config('request.jwt.claims', '{{\"sub\": \"{w.id}\", \"role\": \"authenticated\"}}', true); "
           f"update public.profiles set zz_headline = 'Volejte mi' where id = '{w.id}'; rollback;")
    with pytest.raises(subprocess.CalledProcessError) as err:
        _db_scalar(sql)
    assert "suspended" in (err.value.stderr or "") or "42501" in (err.value.stderr or ""), err.value.stderr
    assert _db_scalar("select count(*) from information_schema.columns where table_name = 'profiles' "
                      "and column_name = 'zz_headline'") == "0"


# ----------------------------------------------------------------------------
# writes racing a suspension (the guard's shared lock)
# ----------------------------------------------------------------------------

class _Session:
    """A psql session of its own (a second connection), driven line by line:
    run() sends SQL and waits until it has finished."""

    def __init__(self):
        import subprocess
        from test_backend import DB_CONTAINER
        self.p = subprocess.Popen(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                                   "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                                   "-U", "postgres", "-d", "postgres"],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        self.n = 0

    def run(self, sql):
        self.n += 1
        mark = f"done-{self.n}"
        self.p.stdin.write(f"{sql}\nselect '{mark}';\n")
        self.p.stdin.flush()
        out = []
        for line in self.p.stdout:
            if line.strip() == mark:
                return "\n".join(out)
            out.append(line.rstrip("\n"))
        raise RuntimeError(f"psql ended: {out}")

    def close(self):
        try:
            self.p.stdin.close()
            self.p.wait(timeout=60)
        except Exception:
            self.p.kill()


def _as_client(user):
    """SQL that makes the session's transaction look like the user's PostgREST request."""
    claims = '{"sub": "%s", "role": "authenticated"}' % user.id
    return (f"set local role authenticated; select set_config('request.jwt.claims', '{claims}', true); "
            f"select set_config('request.jwt.claim.sub', '{user.id}', true);")


def _in_thread(fn):
    import threading
    box = {}
    th = threading.Thread(target=lambda: box.setdefault("r", fn()), daemon=True)
    th.start()
    return th, box


def test_a_job_and_a_post_saved_while_the_suspension_runs_are_hidden_and_recorded_too():
    """The employer's request has written a post and a job but not committed
    when the admin suspends: the admin waits for it, and both end up hidden
    and recorded (before the guard's lock they stayed public)."""
    a, e, viewer = admin(), employer("Rychla Firma"), worker()
    ok(post("posts", {"body": "Starsi prispevek"}, e), 201)
    s = _Session()
    try:
        s.run("begin;")
        s.run(_as_client(e))
        racing_post = s.run("insert into public.posts (author_id, body) values (auth.uid(), 'Zavolejte hned') "
                            "returning id;").strip()
        body = new_job_body()
        racing_job = s.run(
            "insert into public.jobs (employer_id, title, description, category, location, payment_type, payment, "
            "duration, remote, skills, min_age) values (auth.uid(), 'Rychly vydelek', 'Piste na WhatsApp', "
            f"'{body['category']}', '{body['location']}', 'hourly', 150, '2 h', false, 'x', 15) returning id;").strip()
        th, box = _in_thread(lambda: suspend(a, e))
        th.join(2)
        assert th.is_alive(), "the suspension didn't wait for the write in flight"
        s.run("commit;")
        th.join(60)
        res = ok(box["r"])
    finally:
        s.close()
    assert res["hidden"] == {"jobs": 1, "posts": 2, "comments": 0}, res
    assert svc_row("posts", racing_post)["hidden"] is True
    assert svc_row("jobs", racing_job)["hidden"] is True
    assert not in_feed(viewer, racing_post) and not job_visible(viewer, racing_job)
    recorded = _db_scalar("select string_agg(i.kind || ':' || i.item_id, ',' order by i.kind) "
                          "from private.suspension_items i join private.suspensions s on s.id = i.suspension_id "
                          f"where s.user_id = '{e.id}'")
    assert f"job:{racing_job}" in recorded and f"post:{racing_post}" in recorded, recorded
    # Lifting shows them again.
    ok(lift(a, e))
    assert in_feed(viewer, racing_post) and job_visible(viewer, racing_job)


def test_a_moderators_restore_still_open_when_the_suspension_starts_is_hidden_and_recorded_too():
    """A moderator has restored the employer's post and job (both hidden by
    reports) but not committed when the admin suspends: the admin waits for
    it, and both end up hidden and recorded, so lifting shows them again
    (before, they came back into public view for the whole suspension)."""
    a, m = admin(), make_moderator(worker(age=30))
    e, viewer = employer("Firma Zavod"), worker()
    p = ok(post("posts", {"body": "Volejte 777 000 111"}, e), 201)[0]
    j = new_job(e, title="Volejte 777 000 111")
    for kind, item in (("post", p), ("job", j)):
        report(worker(), kind, item["id"])
        ok(resolve(m, kind, item["id"], "uphold"))
    assert svc_row("posts", p["id"])["hidden"] is True and svc_row("jobs", j["id"])["hidden"] is True
    s = _Session()
    try:
        s.run("begin;")
        s.run(_as_client(m))
        s.run(f"select public.mod_resolve_report('post', '{p['id']}', 'restore', 'appeal ok');")
        s.run(f"select public.mod_resolve_report('job', '{j['id']}', 'restore', 'appeal ok');")
        th, box = _in_thread(lambda: suspend(a, e))
        th.join(2)
        assert th.is_alive(), "the suspension didn't wait for the restore in flight"
        s.run("commit;")
        th.join(60)
        res = ok(box["r"])
    finally:
        s.close()
    assert res["hidden"] == {"jobs": 1, "posts": 1, "comments": 0}, res
    assert svc_row("posts", p["id"])["hidden"] is True and svc_row("jobs", j["id"])["hidden"] is True
    assert not in_feed(viewer, p["id"]) and not job_visible(viewer, j["id"])
    recorded = _db_scalar("select string_agg(i.kind || ':' || i.item_id, ',' order by i.kind) "
                          "from private.suspension_items i join private.suspensions s on s.id = i.suspension_id "
                          f"where s.user_id = '{e.id}'")
    assert f"job:{j['id']}" in recorded and f"post:{p['id']}" in recorded, recorded
    ok(lift(a, e))
    assert in_feed(viewer, p["id"]) and job_visible(viewer, j["id"])


def test_a_restore_that_arrives_while_the_suspension_is_being_saved_waits_and_stays_hidden():
    a, m = admin(), make_moderator(worker(age=30))
    e, viewer = employer(), worker()
    p = ok(post("posts", {"body": "Volejte hned"}, e), 201)[0]
    report(worker(), "post", p["id"])
    ok(resolve(m, "post", p["id"], "uphold"))
    s = _Session()
    try:
        s.run("begin;")
        s.run(_as_client(a))
        s.run(f"select public.admin_suspend_account('{e.id}', 'Spam', null);")
        th, box = _in_thread(lambda: resolve(m, "post", p["id"], "restore"))
        th.join(2)
        assert th.is_alive(), "the restore didn't wait for the suspension being saved"
        s.run("commit;")
        th.join(60)
    finally:
        s.close()
    ok(box["r"])
    assert svc_row("posts", p["id"])["hidden"] is True and not in_feed(viewer, p["id"])
    assert _db_scalar("select count(*) from private.suspension_items i join private.suspensions s "
                      f"on s.id = i.suspension_id where s.user_id = '{e.id}' and i.item_id = '{p['id']}'") == "1"
    ok(lift(a, e))
    assert in_feed(viewer, p["id"])


def test_a_write_that_arrives_while_the_suspension_is_being_saved_waits_and_is_refused():
    a, e = admin(), employer()
    s = _Session()
    try:
        s.run("begin;")
        s.run(_as_client(a))
        s.run(f"select public.admin_suspend_account('{e.id}', 'Spam', null);")
        th, box = _in_thread(lambda: post("jobs", new_job_body(), e))
        th.join(2)
        assert th.is_alive(), "the write didn't wait for the suspension being saved"
        s.run("commit;")
        th.join(60)
    finally:
        s.close()
    refused(box["r"], "suspended")
    assert counts_about(e)["jobs"] == "0"


# ----------------------------------------------------------------------------
# notices a suspended employer's actions send to applicants
# ----------------------------------------------------------------------------

def _email_items(user, title):
    ids = [n["id"] for n in notifications(user) if n["title"] == title]
    assert ids, title
    import json
    arr = ",".join(f"'{i}'" for i in ids)
    return json.loads(_db_scalar(f"select private.email_items_for('{user.id}', array[{arr}]::uuid[])"))


def test_a_suspended_employer_closing_a_job_tells_a_minor_nothing_of_its_title():
    a, e, minor = admin(), employer(), worker(age=16)
    job = new_job(e, title="Volejte 777 123 456 ihned", min_age=15)
    ok(apply(minor, job), 201)
    ok(suspend(a, e))
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    closed = [n for n in notifications(minor) if n["kind"] == "job_closed"]
    assert len(closed) == 1, closed
    assert closed[0]["body"] == ("A job you applied to is no longer taking applications. You can withdraw your "
                                 "application from My applications.")
    assert closed[0]["link_id"] is None
    for n in notifications(minor):
        assert "777" not in n["title"] + n["body"], n


def test_a_suspended_employer_rejecting_a_minor_sends_a_plain_notice_and_email_line():
    a, e, minor = admin(), employer(), worker(age=15)
    job = new_job(e, title="Piste na WhatsApp 777 999 888", min_age=15)
    app = ok(apply(minor, job), 201)[0]
    ok(suspend(a, e))
    ok(set_status(e, app["id"], "rejected"))
    got = [n for n in notifications(minor) if n["kind"] == "application_status"]
    assert [(n["title"], n["body"], n["link_id"]) for n in got] == [
        ("Application rejected", "One of your applications wasn't accepted.", None)], got
    items = _email_items(minor, "Application rejected")
    assert items and all(i.get("job") is None for i in items), items
    assert "777" not in str(items)
    assert _db_scalar("select private.email_group('application_status', 'Application rejected')") == "applications"


def test_a_suspended_employer_deleting_a_job_or_cancelling_a_place_names_nothing():
    a, e, w1, w2 = admin(), employer(), worker(), worker(age=17)
    job = new_job(e, title="Tajny inzerat 777")
    app1 = ok(apply(w1, job), 201)[0]
    ok(set_status(e, app1["id"], "accepted"))
    job2 = new_job(e, title="Druhy inzerat 777")
    ok(apply(w2, job2), 201)
    # Closed before the suspension, so not hidden by it (a hidden job can't be deleted).
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job2['id']}"}))
    ok(suspend(a, e))
    ok(set_status(e, app1["id"], "rejected"))
    r = S.delete(f"{URL}/rest/v1/jobs", headers=_headers(e), params={"id": f"eq.{job2['id']}"})
    assert r.status_code in (200, 204), r.text
    # (What was sent before the suspension named the jobs; nothing since does.)
    for u in (w1, w2):
        for n in notifications(u)[-1:]:
            assert "777" not in n["title"] + n["body"], n
    assert ("Place cancelled", "One of your places was cancelled.") in [(n["title"], n["body"]) for n in notifications(w1)]
    assert "A job you applied to was removed, so your application was closed." in [n["body"] for n in notifications(w2)]


def test_notices_about_an_employer_who_isnt_suspended_keep_the_title():
    e, w = employer(), worker()
    job = new_job(e, title="Normalni brigada")
    app = ok(apply(w, job), 201)[0]
    ok(set_status(e, app["id"], "rejected"))
    got = [n for n in notifications(w) if n["kind"] == "application_status"]
    assert got[0]["body"] == '"Normalni brigada": rejected' and got[0]["link_id"] == job["id"]


# ----------------------------------------------------------------------------
# where a suspension meets older rules (section 9 of the migration)
# ----------------------------------------------------------------------------

def test_a_suspended_employer_uploads_no_id_files_and_its_verification_isnt_approved():
    """A verified person renames themselves (the request is pending again and
    its folder open) and is suspended: no upload goes into the folder, not
    even through an upload link made before the suspension, and no moderator
    approves the request (the badge would show on its profile) until the
    suspension ends."""
    import uuid
    from test_backend import _db_lock
    from test_verification import (pending_person, moderator, decide, documents_deleted, objects, remove_as_service,
                                   set_full_name, my_row, upload, badge, PNG)
    from test_id_documents import upload_token, put_with_token, message
    # The bucket-wide clean-up of another run on this stack stays away meanwhile (test_verification.py).
    with _db_lock("gigvanta tests: id-document clean-up", shared=True):
        a, m, p = admin(), moderator(), pending_person()
        assert ok(decide(m, p, "verify", legal_name="Jana Testová", adult=True)) == "verified"
        for path in objects(f"{p.id}/"):
            remove_as_service(path)
        ok(documents_deleted(m, p))
        set_full_name(p, "Jiné Jméno")
        row = my_row(p)
        assert row["state"] == "pending" and row["name_changed_from"] == "Jana Testová"
        assert upload(p, "document.jpg").status_code == 200
        assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
        link = upload_token(p, f"{p.id}/document-back-{uuid.uuid4().hex}.jpg")

        ok(suspend(a, p))
        r = upload(p, "document-back.jpg")
        assert r.status_code in (400, 403) and message(r).startswith("suspended"), r.text
        r = put_with_token(link)
        assert r.status_code in (400, 403) and message(r).startswith("suspended"), r.text
        assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]
        assert _db_scalar(f"select private.can_upload_id('{p.id}')") == "f"

        refused(decide(m, p, "verify", legal_name="Jiné Jméno", adult=True), "account_suspended")
        assert my_row(p)["state"] == "pending" and badge(p)["verification"] is None

        ok(lift(a, p))
        assert upload(p, "document-back.jpg").status_code == 200
        assert ok(decide(m, p, "verify", legal_name="Jiné Jméno", adult=True)) == "verified"
        assert badge(p)["verification"] == "person"


def _admin_update_job(a, job, fields):
    return rpc("admin_update_job", {"p_job": job["id"], "p_patch": fields, "p_reason": "Telefon v textu"}, a)


def _admin_delete_job(a, job):
    return rpc("admin_delete_job", {"p_job": job["id"], "p_reason": "Telefon v textu"}, a)


def test_admins_edit_and_delete_a_job_only_a_suspension_hides():
    """A suspended employer's open job is hidden, but its applicants (a minor
    here) still read its text: an admin can rewrite or delete it without
    lifting the suspension. A job reports hid stays locked for admins too."""
    a, m = admin(), make_moderator(worker(age=30))
    e, minor = employer(), worker(age=16)
    job = new_job(e, title="Volejte 777 123 456", description="Piste na WhatsApp 777 123 456", min_age=15)
    ok(apply(minor, job), 201)
    other = new_job(e, title="Druha 777 nabidka")
    reported = new_job(e, title="Nahlasena nabidka")
    for _ in range(3):
        report(worker(), "job", reported["id"])
    assert svc_row("jobs", reported["id"])["hidden"] is True
    ok(suspend(a, e))
    assert svc_row("jobs", job["id"])["hidden"] is True

    ok(_admin_update_job(a, job, {"title": "Upraveno moderatorem", "description": "Text odstranen moderatorem"}))
    row = svc_row("jobs", job["id"])
    assert (row["title"], row["description"], row["hidden"]) == ("Upraveno moderatorem", "Text odstranen moderatorem",
                                                                 True)
    assert "777" not in str(ok(get("jobs", minor, params={"id": f"eq.{job['id']}", "select": "title,description"})))
    # Moderators have no such call; the employer may not (the guard refuses it first, and the lock would).
    refused(_admin_update_job(m, other, {"title": "Upraveno"}), "not_admin")
    refused(patch("jobs", {"title": "Zase 777"}, e, params={"id": f"eq.{job['id']}"}), "suspended")
    # What reports hid waits for a moderator's review of the reports, as before.
    refused(_admin_update_job(a, reported, {"title": "Jinak"}), "job_hidden_locked")
    refused(_admin_delete_job(a, reported), "job_hidden_locked")

    r = _admin_delete_job(a, job)
    assert r.status_code in (200, 204), r.text
    assert svc_row("jobs", job["id"]) is None
    removed = [n for n in notifications(minor) if n["kind"] == "job_removed"]
    assert [(n["title"], n["body"]) for n in removed] == [
        ("Job removed by a moderator",
         "A job you applied to was removed by a Gigvanta moderator, so your application was closed.")], removed
    # Lifting restores what is left, as recorded.
    res = ok(lift(a, e))
    assert res["restored"]["jobs"] == 1 and res["kept_hidden"] == 1, res
    assert svc_row("jobs", reported["id"])["hidden"] is True


def test_an_admin_removing_or_reports_hiding_a_suspended_employers_closed_job_name_nothing():
    a = admin()
    e, minor, minor2 = employer(), worker(age=16), worker(age=15)
    removed = new_job(e, title="Volejte 777 123 456", min_age=15)
    reported = new_job(e, title="Pište 777 999 888", min_age=15)
    ok(apply(minor, removed), 201)
    ok(apply(minor2, reported), 201)
    for job in (removed, reported):
        ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    ok(suspend(a, e))
    assert svc_row("jobs", removed["id"])["hidden"] is False      # closed: not hidden by the suspension

    r = _admin_delete_job(a, removed)
    assert r.status_code in (200, 204), r.text
    for _ in range(3):
        report(worker(), "job", reported["id"])
    assert svc_row("jobs", reported["id"])["hidden"] is True
    since = [n for n in notifications(minor) if n["kind"] == "job_removed"]
    assert [n["body"] for n in since] == [
        "A job you applied to was removed by a Gigvanta moderator, so your application was closed."], since
    held = [n for n in notifications(minor2) if n["kind"] == "job_hidden"]
    assert [n["body"] for n in held] == [
        "A job you applied to was reported and is hidden. Nobody new can be hired for it until a Gigvanta "
        "moderator has reviewed it."], held
    for u in (minor, minor2):
        for n in notifications(u)[-1:]:
            assert "777" not in n["title"] + n["body"], n
    ok(lift(a, e))


def test_an_unread_notice_from_before_the_suspension_is_never_rewritten_with_the_jobs_new_title():
    """The minor's unread "Job closed" from before the suspension isn't
    brought up to date in place (it would take the job's current title); the
    suspended employer's close is a new, title-less notice."""
    a, e, minor = admin(), employer(), worker(age=16)
    job = new_job(e, title="Uklid zahrady", min_age=15)
    ok(apply(minor, job), 201)
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    ok(patch("jobs", {"status": "open", "title": "Volejte 777 123 456"}, e, params={"id": f"eq.{job['id']}"}))
    ok(suspend(a, e))
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    closed = [n for n in notifications(minor) if n["kind"] == "job_closed"]
    assert len(closed) == 2, closed
    assert closed[0]["body"].startswith('"Uklid zahrady" is no longer taking applications.'), closed[0]
    assert closed[1]["body"].startswith("A job you applied to is no longer taking applications."), closed[1]
    assert closed[1]["link_id"] is None
    for n in notifications(minor):
        assert "777" not in n["title"] + n["body"], n
    ok(lift(a, e))


def test_an_email_sent_after_the_suspension_names_none_of_the_employers_jobs():
    """A notice from just before the suspension, emailed after it (quiet
    hours, spacing), reads the job's title when the email is made: none then."""
    import json
    a, e, minor = admin(), employer(), worker(age=16)
    job = new_job(e, title="Volejte 777 123 456", min_age=15)
    app = ok(apply(minor, job), 201)[0]
    ok(set_status(e, app["id"], "accepted"))
    items = _email_items(minor, "Application accepted")
    assert items and items[0]["job"] == "Volejte 777 123 456", items
    ok(suspend(a, e))
    items = _email_items(minor, "Application accepted")
    assert items and all(i.get("job") is None for i in items), items
    # The email itself, as the sender would make it now (email_kit.compose_for): the .nojob line.
    mail = _db_scalar(
        "select private.email_compose(p.email_to, 'applications', pr.role, private.email_items_for(pr.id, "
        "array(select n.id from public.notifications n where n.user_id = pr.id and n.title = 'Application accepted')), "
        "true, pr.id)::text from public.profiles pr, (select 'x@testy.gigvanta.eu'::text as email_to) p "
        f"where pr.id = '{minor.id}'")
    assert mail and "777" not in mail, mail
    assert "One of your applications was accepted." in json.loads(mail)["text"], mail
    ok(lift(a, e))
    assert _email_items(minor, "Application accepted")[0]["job"] == "Volejte 777 123 456"



def test_an_email_sent_after_the_suspension_names_no_suspended_sender():
    """Application and message notices from just before the sender's
    suspension, emailed after it, use the no-name line
    (20261228000400_suspension_followups.sql)."""
    a, e, w = admin(), employer(), worker(age=30, name="Sus Pended Harasser")
    job = new_job(e, title="Uklid kancelare")
    ok(apply(w, job), 201)
    conv = ok(start_chat(w, e), 201)[0]
    ok(say(w, conv, "Dobry den"), 201)
    ids = [n["id"] for n in notifications(e) if n["kind"] in ("application", "message")]
    assert len(ids) == 2, notifications(e)
    import json
    arr = ",".join(f"'{i}'" for i in ids)

    def names():
        items = json.loads(_db_scalar(f"select private.email_items_for('{e.id}', array[{arr}]::uuid[])"))
        return sorted((i["kind"], i.get("name")) for i in items)

    assert names() == [("application", "Sus Pended Harasser"), ("message", "Sus Pended Harasser")]
    ok(suspend(a, w))
    assert names() == [("application", None), ("message", None)]
    ok(lift(a, w))
    assert names() == [("application", "Sus Pended Harasser"), ("message", "Sus Pended Harasser")]


def test_a_suspended_employer_deleting_a_job_the_suspension_hid_is_told_it_is_suspended():
    a, e = admin(), employer()
    job = new_job(e, title="Skryto suspendaci")
    ok(suspend(a, e))
    r = S.delete(f"{URL}/rest/v1/jobs", headers=_headers(e), params={"id": f"eq.{job['id']}"})
    refused(r, "suspended")
    assert r.json()["message"] == ("Your Gigvanta account is suspended, so you can't post, message, apply or change "
                                   "your profile for now.")
    assert _db_scalar(f"select count(*) from public.jobs where id = '{job['id']}'") == "1"
    # A job reports hid still answers as before, once the suspension is lifted.
    ok(lift(a, e))
    reported = new_job(e, title="Nahlaseno")
    for _ in range(3):
        report(worker(), "job", reported["id"])
    r = S.delete(f"{URL}/rest/v1/jobs", headers=_headers(e), params={"id": f"eq.{reported['id']}"})
    refused(r, "job_hidden_locked")


def test_pay_notices_keep_their_daily_cap_while_the_employer_is_suspended():
    a, e, minor = admin(), employer(), worker(age=15)
    job = new_job(e, title="Venceni psa", payment=200, min_age=15)
    ok(apply(minor, job), 201)
    ok(suspend(a, e))
    for pay in (201, 202, 203, 150, 140, 130, 120, 110, 100):
        ok(_admin_update_job(a, job, {"payment": pay}))
    pay_notes = [n for n in notifications(minor) if n["title"] == "Pay changed"]
    assert 1 <= len(pay_notes) <= 3, pay_notes
    # And none names the job while the employer is suspended.
    assert all("Venceni psa" not in (n["body"] or "") for n in pay_notes), pay_notes

def test_the_held_pay_notice_cap_is_per_job():
    """Three held notices for one job don't use up another job's
    (20261228000600_abuse_followups.sql)."""
    a, e, e2, w = admin(), employer(), employer(), worker(age=30)
    job = new_job(e, title="Prvni prace", payment=200)
    job2 = new_job(e, title="Druha prace", payment=200)
    job3 = new_job(e2, title="Treti prace", payment=200)
    for j in (job, job2, job3):
        ok(apply(w, j), 201)
    ok(suspend(a, e))
    ok(suspend(a, e2))
    for pay in (201, 202, 203, 204, 205):
        ok(_admin_update_job(a, job, {"payment": pay}))
    pay_notes = lambda: [n for n in notifications(w) if n["title"] == "Pay changed"]
    assert len(pay_notes()) == 3, pay_notes()
    ok(_admin_update_job(a, job2, {"payment": 250}))
    ok(_admin_update_job(a, job3, {"payment": 250}))
    assert len(pay_notes()) == 5, pay_notes()
    assert all(n["link_id"] is None for n in pay_notes())


def test_a_lift_and_a_moderators_restore_at_the_same_moment_dont_deadlock():
    """The lift holds the account's suspension key while it shows the job
    again; a moderator's restore of the same job takes that key before the
    job's row (moderation_resolve), so neither waits for the other in a
    circle. (A third session holds the suspension row to put the two in
    that order.)"""
    a, m = admin(), make_moderator(worker(age=30))
    e, viewer = employer(), worker()
    job = new_job(e, title="Brigada na lift")
    report(worker(), "job", job["id"])
    ok(suspend(a, e))
    sid = _db_scalar(f"select id from private.suspensions where user_id = '{e.id}' and lifted_at is null")
    b, lifter, mod = _Session(), _Session(), _Session()
    try:
        b.run("begin;")
        b.run(f"select 1 from private.suspensions where id = {sid} for update;")
        th_l, box_l = _in_thread(lambda: lifter.run(
            f"begin; {_as_client(a)} select (public.admin_lift_suspension('{e.id}', 'Omyl') ->> 'lifted'); commit;"))
        time.sleep(1.5)
        th_m, box_m = _in_thread(lambda: mod.run(
            f"begin; {_as_client(m)} select public.mod_resolve_report('job', '{job['id']}', 'restore', 'ok'); commit;"))
        time.sleep(1.5)
        assert th_l.is_alive() and th_m.is_alive()
        b.run("commit;")
        th_l.join(60)
        th_m.join(60)
    finally:
        for s in (b, lifter, mod):
            s.close()
    assert "r" in box_l and "true" in box_l["r"], box_l
    assert "r" in box_m and "deadlock" not in box_m["r"], box_m
    assert _db_scalar(f"select private.is_suspended('{e.id}')") == "f"
    assert job_visible(viewer, job["id"])
    assert _db_scalar(f"select count(*) from public.reports where target_id = '{job['id']}' "
                      "and resolution is null") == "0"


def test_an_account_deleted_while_suspended_stays_suspended_after_its_deletion_record_goes():
    from test_backend import signup_raw, User
    a, w = admin(), worker(name="Vojta Zakazany")
    ok(suspend(a, w))                                   # until lifted
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, w)) == "deleted"
    assert _db_scalar(f"select email_sha256 = (select d.email_sha256 from private.deleted_accounts d "
                      f"where d.account_id = '{w.id}') from private.suspensions "
                      f"where user_id = '{w.id}' and lifted_at is null") == "t"
    # A year later its record is purged (any later deletion does it); the suspension still runs.
    _db_scalar(f"update private.deleted_accounts set keep_until = now() - interval '1 day' where account_id = '{w.id}'")
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, worker())) == "deleted"
    assert _db_scalar(f"select count(*) from private.deleted_accounts where account_id = '{w.id}'") == "0"
    email, data, r = signup_raw("Vojta Zakazany", "worker", YEAR - 21, email=w.email)
    assert r.status_code == 200, r.text
    new_id = r.json()["user"]["id"]
    assert _db_scalar(f"select private.is_suspended('{new_id}')") == "t"
    token = r.json().get("access_token")
    if token:
        refused(post("posts", {"body": "Jsem zpet"}, User(email, data, token, new_id)), "suspended")
    # Ending the first suspension drops its copy of the hash.
    old_sid = _db_scalar(f"select id from private.suspensions where user_id = '{w.id}' and lifted_at is null")
    _db_scalar(f"select private.suspension_end({old_sid}, '{a.id}', 'test')")
    assert _db_scalar(f"select email_sha256 is null from private.suspensions where id = {old_sid}") == "t"
    ok(rpc("admin_lift_suspension", {"p_user": new_id, "p_reason": None}, a))
