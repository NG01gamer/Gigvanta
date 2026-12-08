"""Moderators: people the owner names in `public.moderators` decide reports
through checked functions (`mod_*`), and every decision goes in a log.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import pytest

from test_backend import (worker, employer, new_job, post, get, ok, denied, rpc, notifications, URL, ANON,
                          SERVICE, S, _svc, _db_scalar)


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
    row = queue_row(m, p["id"])
    assert row["own_case"] is True
    for decision in ("restore", "uphold"):
        r = resolve(m, "post", p["id"], decision)
        assert r.status_code == 403, r.text
        assert r.json()["hint"] == "own_case"
    assert log_rows(m, p["id"]) == []
    # Nor about their own account; another moderator can decide both.
    for _ in range(3):
        report(worker(), "user", m.id, "rude")
    assert queue_row(m, m.id)["own_case"] is True
    assert resolve(m, "user", m.id, "restore").json()["hint"] == "own_case"
    other = make_moderator(worker(age=30))
    assert queue_row(other, p["id"])["own_case"] is False
    assert resolve(other, "post", p["id"], "restore").status_code in (200, 204)
    assert resolve(other, "user", m.id, "restore").status_code in (200, 204)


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
