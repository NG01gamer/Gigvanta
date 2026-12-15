"""Moderators: people the owner names in `public.moderators` decide reports
through checked functions (`mod_*`), and every decision goes in a log.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import pytest

import uuid

from test_backend import (worker, employer, new_job, post, get, ok, denied, rpc, notifications, start_chat, say,
                          complete_application,
                          URL, ANON, SERVICE, S, YEAR, PASSWORD, _svc, _db_scalar)


def make_moderator(user, note="test moderator"):
    ok(_svc("POST", "moderators", {"user_id": user.id, "note": note}), 201)
    return user


def report(user, kind, target_id, reason="scam"):
    return ok(post("reports", {"target_kind": kind, "target_id": target_id, "reason": reason}, user), 201)


def queue_row(moderator, target_id):
    rows = [q for q in ok(rpc("mod_report_queue", {}, moderator)) if q["target_id"] == target_id]
    assert len(rows) <= 1
    return rows[0] if rows else None


def log_rows(moderator, target_id):
    return [r for r in ok(rpc("mod_log", {"p_limit": 200}, moderator)) if r["target_id"] == target_id]


def resolve(moderator, kind, target_id, decision, note=None):
    return rpc("mod_resolve_report", {"p_target_kind": kind, "p_target_id": target_id,
                                      "p_decision": decision, "p_note": note}, moderator)


def test_non_moderator_gets_not_moderator():
    w = worker()
    for fn, body in (("mod_report_queue", {}), ("mod_log", {}),
                     ("mod_resolve_report", {"p_target_kind": "user", "p_target_id": w.id,
                                             "p_decision": "restore", "p_note": None})):
        r = rpc(fn, body, w)
        assert r.status_code == 403, (fn, r.text)
        assert r.json()["hint"] == "not_moderator", (fn, r.text)
    assert ok(rpc("am_i_moderator", {}, w)) is False


def test_moderator_is_told_so():
    m = make_moderator(worker(age=30))
    assert ok(rpc("am_i_moderator", {}, m)) is True


def test_moderators_table_is_invisible_to_clients():
    m = make_moderator(worker(age=30))
    for table in ("moderators", "moderation_log"):
        for user in (None, worker(), m):
            r = get(table, user)
            assert r.status_code in (401, 403, 404) or r.json() == [], (table, r.status_code, r.text)
        # and nobody can name themselves a moderator or write the log
        w = worker()
        body = ({"user_id": w.id, "note": "me"} if table == "moderators"
                else {"moderator_id": w.id, "action": "report", "target_kind": "job",
                      "target_id": w.id, "decision": "restore"})
        assert denied(post(table, body, w))
    assert ok(rpc("am_i_moderator", {}, worker())) is False


def test_moderator_sees_queue_and_restores_a_hidden_job():
    e = employer()
    job = new_job(e, title="Nahlasena nabidka")
    reporters = [worker() for _ in range(3)]
    for u in reporters:
        report(u, "job", job["id"])
    assert ok(get("public_jobs", params={"id": f"eq.{job['id']}"})) == []

    m = make_moderator(worker(age=30))
    row = queue_row(m, job["id"])
    assert row["target_kind"] == "job"
    assert row["reporters"] == 3
    assert row["acted_on"] is True
    assert row["own_case"] is False
    assert row["account_id"] == e.id
    assert "Nahlasena nabidka" in row["content"]

    r = resolve(m, "job", job["id"], "restore", "ok")
    assert r.status_code in (200, 204), r.text
    assert len(ok(get("public_jobs", params={"id": f"eq.{job['id']}"}))) == 1
    assert queue_row(m, job["id"]) is None

    rows = log_rows(m, job["id"])
    assert len(rows) == 1
    assert rows[0]["decision"] == "restore"
    assert rows[0]["action"] == "report"
    assert rows[0]["target_kind"] == "job"
    assert rows[0]["moderator_id"] == m.id
    assert rows[0]["note"] == "ok"
    # Reporters are told, as when the operator decides.
    for u in reporters:
        assert [n["kind"] for n in notifications(u) if n["kind"] == "report_reviewed"] == ["report_reviewed"]


def test_moderator_upholds_a_report_and_the_post_stays_hidden():
    author = worker()
    p = ok(post("posts", {"body": "Nakup levne"}, author), 201)[0]
    for _ in range(3):
        report(worker(), "post", p["id"], "spam")
    m = make_moderator(worker(age=30))
    assert queue_row(m, p["id"])["reporters"] == 3
    assert resolve(m, "post", p["id"], "uphold").status_code in (200, 204)
    assert queue_row(m, p["id"]) is None
    assert ok(_svc("GET", "posts", params={"id": f"eq.{p['id']}", "select": "hidden"}))[0]["hidden"] is True
    assert [r["decision"] for r in log_rows(m, p["id"])] == ["uphold"]


def test_a_wrong_decision_or_kind_is_refused_and_not_logged():
    e = employer()
    job = new_job(e, title="Spatne rozhodnuti")
    report(worker(), "job", job["id"])
    m = make_moderator(worker(age=30))
    assert resolve(m, "job", job["id"], "delete").status_code == 400
    assert resolve(m, "planet", job["id"], "restore").status_code == 400
    assert log_rows(m, job["id"]) == []
    assert queue_row(m, job["id"]) is not None


def test_moderator_cannot_decide_reports_about_themselves():
    m = make_moderator(worker(age=30))
    p = ok(post("posts", {"body": "Muj prispevek"}, m), 201)[0]
    for _ in range(3):
        report(worker(), "post", p["id"], "spam")
    # A moderator's queue leaves out what is about them
    # (20261228000000_staff_checks.sql); deciding it is still refused.
    assert queue_row(m, p["id"]) is None
    for decision in ("restore", "uphold"):
        r = resolve(m, "post", p["id"], decision)
        assert r.status_code == 403, r.text
        assert r.json()["hint"] == "own_case"
    assert log_rows(m, p["id"]) == []
    # Nor about their own account: reports about it restrict the account ('reports'), and a
    # restricted moderator is no moderator at all (20261229000600_review_followups.sql,
    # private.is_moderator): neither the queue nor a decision. Another moderator decides both, and
    # restoring the account lifts the restriction and gives the rights back.
    for _ in range(3):
        report(worker(), "user", m.id, "rude")
    assert _db_scalar(f"select private.is_restricted('{m.id}')") == "t"
    assert rpc("mod_report_queue", {}, m).json()["hint"] == "not_moderator"
    r = resolve(m, "user", m.id, "restore")
    assert r.status_code == 403 and r.json()["hint"] == "not_moderator", r.text
    other = make_moderator(worker(age=30))
    assert queue_row(other, p["id"])["own_case"] is False
    assert resolve(other, "post", p["id"], "restore").status_code in (200, 204)
    assert resolve(other, "user", m.id, "restore").status_code in (200, 204)
    assert _db_scalar(f"select private.is_moderator('{m.id}')") == "t"
    assert queue_row(m, m.id) is None


def test_reset_rate_limits_stays_operator_only():
    m = make_moderator(worker(age=30))
    r = rpc("moderation_reset_rate_limits", {"p_user": m.id}, m)
    assert r.status_code in (401, 403, 404), r.text
    r = rpc("moderation_resolve", {"p_target_kind": "user", "p_target_id": m.id, "p_decision": "restore"}, m)
    assert r.status_code in (401, 403, 404), r.text
    assert get("moderation_queue", m).status_code in (401, 403, 404)


@pytest.mark.parametrize("fn,body", [
    ("am_i_moderator", {}),
    ("mod_report_queue", {}),
    ("mod_log", {}),
    ("mod_resolve_report", {"p_target_kind": "job", "p_target_id": "00000000-0000-0000-0000-000000000000",
                            "p_decision": "restore", "p_note": None}),
])
def test_mod_functions_refuse_anon(fn, body):
    r = S.post(f"{URL}/rest/v1/rpc/{fn}", headers={"apikey": ANON, "Content-Type": "application/json"}, json=body)
    assert r.status_code in (401, 403), r.text


def test_private_helpers_are_not_callable():
    r = rpc("is_moderator", {"p": worker().id}, worker())
    assert r.status_code == 404, r.text
    fn = "private.is_moderator(uuid)"
    assert _db_scalar(f"select has_function_privilege('authenticated', '{fn}', 'execute')") == "t"
    assert _db_scalar(f"select has_function_privilege('anon', '{fn}', 'execute')") == "f"
    assert _db_scalar("select has_schema_privilege('authenticated', 'private', 'usage')") == "t"
    for f in ("public.am_i_moderator()", "public.mod_report_queue()",
              "public.mod_resolve_report(text, uuid, text, text)", "public.mod_log(integer)"):
        assert _db_scalar(f"select has_function_privilege('anon', '{f}', 'execute')") == "f", f
        assert _db_scalar(f"select has_function_privilege('authenticated', '{f}', 'execute')") == "t", f
        conf = _db_scalar(f"select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                          f"from pg_proc where oid = '{f}'::regprocedure")
        assert conf == 'true search_path=""', (f, conf)
    for t in ("public.moderators", "public.moderation_log"):
        for role in ("anon", "authenticated"):
            for priv in ("select", "insert", "update", "delete"):
                assert _db_scalar(f"select has_table_privilege('{role}', '{t}', '{priv}')") == "f", (t, role, priv)
        assert _db_scalar(f"select relrowsecurity from pg_class where oid = '{t}'::regclass") == "t"


def test_the_log_outlives_the_moderators_account():
    m = make_moderator(worker(age=30))
    job = new_job(employer(), title="Log zustava")
    for _ in range(3):
        report(worker(), "job", job["id"])
    assert resolve(m, "job", job["id"], "uphold").status_code in (200, 204)
    assert ok(_svc("GET", "moderators", params={"user_id": f"eq.{m.id}"})) != []
    r = S.delete(f"{URL}/auth/v1/admin/users/{m.id}",
                 headers={"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}"})
    assert r.status_code in (200, 204), r.text
    assert ok(_svc("GET", "moderators", params={"user_id": f"eq.{m.id}"})) == []
    kept = ok(_svc("GET", "moderation_log", params={"target_id": f"eq.{job['id']}"}))
    assert [(k["moderator_id"], k["decision"]) for k in kept] == [(m.id, "uphold")]


def test_mod_log_is_newest_first_and_limited():
    m = make_moderator(worker(age=30))
    jobs = []
    for i in range(3):
        job = new_job(employer(), title=f"Poradi {i}")
        report(worker(), "job", job["id"])
        assert resolve(m, "job", job["id"], "restore").status_code in (200, 204)
        jobs.append(job["id"])
    # The log is everyone's: other moderators (or other test runs on the same
    # stack) can decide something between these steps. So the test finds its
    # own three decisions by target and checks the order and the limit against
    # them rather than assuming they are the only recent rows.
    mine = [r for r in ok(rpc("mod_log", {"p_limit": 200}, m)) if r["target_id"] in jobs]
    assert [r["target_id"] for r in mine] == [jobs[2], jobs[1], jobs[0]]
    rows = ok(rpc("mod_log", {"p_limit": 2}, m))
    assert len(rows) == 2
    assert rows[0]["id"] > rows[1]["id"]
    # The two newest rows: none older than this test's last two decisions
    # (they are those two when nobody else decided anything meanwhile).
    assert rows[0]["id"] >= mine[0]["id"] and rows[1]["id"] >= mine[1]["id"]
    assert len(ok(rpc("mod_log", {}, m))) <= 50


# ----------------------------------------------------------------------------
# 20261228000000_staff_checks.sql
# ----------------------------------------------------------------------------

def make_admin(user):
    ok(_svc("POST", "admins", {"user_id": user.id, "note": "test admin"}), 201)
    return user


def year_says(user, age):
    """An operator corrects the year of birth."""
    ok(_svc("PATCH", "private_details", {"birth_year": YEAR - age - 1}, params={"user_id": f"eq.{user.id}"}))


def test_a_moderator_corrected_to_under_18_has_no_moderator_rights():
    m = make_moderator(worker(age=30))
    assert ok(rpc("am_i_moderator", {}, m)) is True
    year_says(m, 16)
    target = worker()
    for fn, body in (("mod_report_queue", {}), ("mod_log", {"p_limit": 10}),
                     ("mod_resolve_report", {"p_target_kind": "user", "p_target_id": target.id,
                                             "p_decision": "restore", "p_note": None}),
                     ("mod_verification_queue", {}),
                     ("mod_decide_verification", {"p_user": target.id, "p_decision": "reject",
                                                  "p_reason": "x"}),
                     ("mod_open_document", {"p_user": target.id})):
        r = rpc(fn, body, m)
        assert r.status_code == 403, (fn, r.text)
        assert r.json()["hint"] == "not_moderator", (fn, r.text)
    assert ok(rpc("am_i_moderator", {}, m)) is False
    # The row stays: a year that says adult again gives the rights back.
    year_says(m, 30)
    _db_scalar(f"delete from private.birth_year_floor where user_id = '{m.id}';"
               f"insert into private.birth_year_floor (user_id, birth_year) values ('{m.id}', {YEAR - 31});")
    assert ok(rpc("am_i_moderator", {}, m)) is True


def test_only_an_adult_with_a_known_year_is_made_a_moderator():
    a = make_admin(worker(age=30))
    kid = worker(age=16)
    r = rpc("admin_add_moderator", {"p_user": kid.id}, a)
    assert r.status_code == 403 and r.json()["hint"] == "moderator_minor", r.text
    assert r.json()["message"] == "moderators must be 18 or over by their year of birth"
    no_year = employer()
    _db_scalar(f"update public.private_details set birth_year = null where user_id = '{no_year.id}';"
               f"delete from private.birth_year_floor where user_id = '{no_year.id}';")
    r = rpc("admin_add_moderator", {"p_user": no_year.id}, a)
    assert r.status_code == 403 and r.json()["hint"] == "moderator_year_missing", r.text
    adult = worker(age=18)
    assert ok(rpc("admin_add_moderator", {"p_user": adult.id}, a)) == "added"
    assert ok(rpc("am_i_moderator", {}, adult)) is True
    for u in (kid, no_year):
        assert ok(rpc("am_i_moderator", {}, u)) is False


def test_reports_about_the_moderator_are_left_out_of_their_queue_but_not_an_admins():
    m = make_moderator(worker(age=30))
    p = ok(post("posts", {"body": "Prispevek moderatora"}, m), 201)[0]
    report(worker(), "post", p["id"], "spam")
    report(worker(), "user", m.id, "rude")
    assert queue_row(m, p["id"]) is None
    assert queue_row(m, m.id) is None
    a = make_admin(worker(age=30))
    assert queue_row(a, p["id"])["own_case"] is False
    assert queue_row(a, m.id)["own_case"] is False
    # An admin's own case stays in their queue, marked.
    report(worker(), "user", a.id, "rude")
    assert queue_row(a, a.id)["own_case"] is True
    other = make_moderator(worker(age=30))
    assert queue_row(other, p["id"])["own_case"] is False


def test_a_reported_message_keeps_its_text_after_the_sender_deletes_the_account():
    sender, reader = worker(age=30), worker(age=30)
    conv = ok(start_chat(sender, reader), 201)[0]
    msg = ok(say(sender, conv, "Posli mi penize predem"), 201)[0]
    report(reader, "message", msg["id"], "scam")
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, sender)) == "deleted"
    m = make_moderator(worker(age=30))
    row = queue_row(m, msg["id"])
    assert row is not None
    assert "Posli mi penize predem" in (row["content"] or "") + str(row["reported_versions"]), row


# ----------------------------------------------------------------------------
# 20261228000600_abuse_followups.sql
# ----------------------------------------------------------------------------

def test_the_log_leaves_out_decisions_about_the_moderator_but_not_an_admins():
    m1, m2 = make_moderator(employer("Mod Jedna")), make_moderator(worker(age=30, name="Mod Dva"))
    p = ok(post("posts", {"body": "Prispevek prvniho moderatora"}, m1), 201)[0]
    report(worker(), "user", m1.id, "rude")
    report(worker(), "post", p["id"], "spam")
    note = "Hlasatel Jeden: obtezoval v chatu"
    assert resolve(m2, "user", m1.id, "uphold", note).status_code in (200, 204)
    assert resolve(m2, "post", p["id"], "uphold", note).status_code in (200, 204)
    # A review about the moderator, decided by the other one.
    w = worker()
    job, _ = complete_application(m1, w)
    rv = ok(post("reviews", {"job_id": job["id"], "target_id": m1.id, "rating": 1}, w), 201)[0]
    report(worker(), "review", rv["id"], "spam")
    assert resolve(m2, "review", rv["id"], "restore", note).status_code in (200, 204)
    # The upheld report restricted m1, who reads no log at all while restricted
    # (20261229000600_review_followups.sql); lifted, m1's log still leaves these out.
    r = rpc("mod_log", {"p_limit": 200}, m1)
    assert r.status_code == 403 and r.json()["hint"] == "not_moderator", r.text
    _db_scalar(f"update private.account_restrictions set lifted_at = now() where user_id = '{m1.id}'")
    for target in (m1.id, p["id"], rv["id"]):
        assert log_rows(m1, target) == [], target
        assert len(log_rows(m2, target)) == 1, target
    a = make_admin(worker(age=30))
    make_moderator(a)
    assert [r["note"] for r in log_rows(a, m1.id)] == [note]
    # The limit counts only the rows the moderator may see.
    assert all(r["target_id"] not in (m1.id, p["id"], rv["id"]) for r in ok(rpc("mod_log", {"p_limit": 200}, m1)))


# ----------------------------------------------------------------------------
# 20261228000700_existence_and_ratings.sql
# ----------------------------------------------------------------------------

def no_year(user):
    _db_scalar(f"update public.private_details set birth_year = null where user_id = '{user.id}';"
               f"delete from private.birth_year_floor where user_id = '{user.id}';")
    return user


def test_a_moderator_with_no_year_of_birth_has_no_moderator_rights():
    m = make_moderator(worker(age=30))
    assert ok(rpc("am_i_moderator", {}, m)) is True
    no_year(m)
    r = rpc("mod_report_queue", {}, m)
    assert r.status_code == 403 and r.json()["hint"] == "not_moderator", r.text
    assert ok(rpc("am_i_moderator", {}, m)) is False
    # The row stays: giving the year brings the rights back.
    year_says(m, 30)
    assert ok(rpc("am_i_moderator", {}, m)) is True


def test_a_missing_year_is_refused_with_its_own_hint():
    a = make_admin(worker(age=30))
    r = rpc("admin_add_moderator", {"p_user": no_year(employer()).id}, a)
    assert r.status_code == 403 and r.json()["hint"] == "moderator_year_missing", r.text
    assert r.json()["message"] == "moderators must have given their year of birth"


# ----------------------------------------------------------------------------
# 20261229000600_review_followups.sql §13
# ----------------------------------------------------------------------------

def test_a_moderator_too_close_to_someone_neither_sees_nor_decides_reports_about_or_by_them():
    """A teen blocked and reported moderator M. M doesn't get the report about the teen, nor the teen's
    report about M's friend, and both decisions refuse (own_case), as the listing, verification and
    support paths do (private.mod_conflict). Another moderator and an admin get both."""
    m = make_moderator(worker(age=35, name="Petr Dvorak"))
    teen = worker(age=16, name="Tereza Mala", public=False)
    friend = worker(age=30)
    ok(post("blocked_users", {"blocker_id": teen.id, "blocked_id": m.id}, teen), 201)
    report(teen, "user", m.id, "harassment")
    report(teen, "user", friend.id, "harassment")
    report(friend, "user", teen.id, "spam")
    assert _db_scalar(f"select private.mod_conflict('{m.id}', '{teen.id}')") == "t"
    assert queue_row(m, teen.id) is None and queue_row(m, friend.id) is None
    for target in (teen.id, friend.id):
        for decision in ("uphold", "restore"):
            r = resolve(m, "user", target, decision, "x")
            assert r.status_code == 403 and r.json()["hint"] == "own_case", r.text
    assert _db_scalar(f"select private.is_restricted('{teen.id}')") == "f"
    assert _db_scalar(f"select count(*) from public.reports where target_id = '{friend.id}' "
                      f"and resolution is null") == "1"
    assert not [r for r in log_rows(make_admin(worker(age=30)), teen.id) if r["moderator_id"] == m.id]
    # Someone else decides: another moderator sees both, an admin decides.
    other = make_moderator(worker(age=30))
    assert queue_row(other, teen.id) and queue_row(other, friend.id)
    a = make_admin(worker(age=30))
    assert queue_row(a, teen.id)["own_case"] is False
    ok(resolve(a, "user", friend.id, "restore", "nic"))
    ok(resolve(other, "user", teen.id, "restore", "nic"))
    assert _db_scalar(f"select resolution from public.reports where target_id = '{friend.id}'") == "dismissed"
    # A review about someone too close (its subject) is left out too.
    w = worker(age=30)
    ok(post("blocked_users", {"blocker_id": w.id, "blocked_id": m.id}, w), 201)
    assert _db_scalar(f"select private.report_conflict('{m.id}', 'review', gen_random_uuid(), null, '{w.id}')") == "t"
