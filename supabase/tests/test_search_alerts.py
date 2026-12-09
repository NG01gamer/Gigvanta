"""Daily emails with new jobs for saved searches (20261217000500_search_alerts.sql).

The server keeps its own copy of Find work's filters (private.job_matches),
checked here against the same cases the website's filterJobs is checked
against (supabase/tests/fixtures/job_filter_cases.json).

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import datetime
import json
import os
import subprocess
import uuid

from test_backend import worker, employer, post, patch, ok, new_job, _db_scalar

HERE = os.path.dirname(os.path.abspath(__file__))
FILE = "supabase/migrations/20261217000500_search_alerts.sql"
CASES = os.path.join(HERE, "fixtures", "job_filter_cases.json")
_PSQL = ["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", "microwork-db", "psql", "-X", "-qtA",
         "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres"]


def _db_stdin(sql):
    """One value from the dev database; the SQL goes in on stdin (it may be long)."""
    return subprocess.run(_PSQL, input=sql, capture_output=True, text=True, check=True).stdout.strip()


# ----------------------------------------------------------------------------
# the filters in SQL
# ----------------------------------------------------------------------------

def test_sql_and_browser_agree():
    with open(CASES, encoding="utf-8") as f:
        cases = json.load(f)
    tag = "$cases$"
    assert tag not in json.dumps(cases, ensure_ascii=False)
    got = json.loads(_db_stdin(
        "select jsonb_agg(private.job_matches(c -> 'filters', c -> 'job', c -> 'me', (c ->> 'today')::date) "
        "order by o) "
        f"from jsonb_array_elements({tag}{json.dumps(cases, ensure_ascii=False)}{tag}::jsonb) with ordinality x(c, o);"))
    wrong = [c["name"] for c, g in zip(cases, got) if g is not c["match"]]
    assert len(got) == len(cases) and wrong == []


# ----------------------------------------------------------------------------
# who may see a job
# ----------------------------------------------------------------------------

def visible(job, user):
    return _db_scalar(f"select private.job_visible_to(j, '{user.id}') from public.jobs j where j.id = '{job['id']}'")


def test_visible_to_a_signed_in_worker_also_from_a_private_employer():
    e, w = employer(), worker()
    ok(patch("profiles", {"private_profile": True}, e, params={"id": f"eq.{e.id}"}))
    assert visible(new_job(e), w) == "t"


def test_not_visible_when_closed_hidden_or_own():
    e, w = employer(), worker()
    closed, hidden, own = (new_job(e, title=f"Prace {marker()}") for _ in range(3))
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{closed['id']}"}))
    _db_scalar(f"update public.jobs set hidden = true where id = '{hidden['id']}'")
    assert visible(closed, w) == "f"
    assert visible(hidden, w) == "f"
    assert visible(own, e) == "f"
    assert visible(own, w) == "t"


def test_not_visible_over_the_worker_s_age():
    e = employer()
    job = new_job(e, min_age=18)
    assert visible(job, worker(age=16)) == "f"
    assert visible(job, worker(age=20)) == "t"


def test_not_visible_across_a_block_either_way():
    e, w1, w2 = employer(), worker(), worker()
    job = new_job(e)
    ok(post("blocked_users", {"blocked_id": e.id}, w1), 201)
    ok(post("blocked_users", {"blocked_id": w2.id}, e), 201)
    assert visible(job, w1) == "f"
    assert visible(job, w2) == "f"
    ok(patch("blocked_users", {"deleted": True}, w1, params={"blocked_id": f"eq.{e.id}"}))
    assert visible(job, w1) == "t"


def test_not_visible_in_a_hidden_category_or_once_reported():
    e, w = employer(), worker()
    job = new_job(e)
    assert visible(job, w) == "t"
    ok(patch("private_details", {"hidden_categories": ["Pet sitting"]}, w, params={"user_id": f"eq.{w.id}"}))
    assert visible(job, w) == "f"
    w2 = worker()
    ok(post("reports", {"target_kind": "job", "target_id": job["id"], "reason": "x"}, w2), 201)
    assert visible(job, w2) == "f"


# ----------------------------------------------------------------------------
# the daily digest
# ----------------------------------------------------------------------------

def marker():
    return "znacka" + uuid.uuid4().hex[:10]


def search(user, filters, alert="daily", name="Hledani"):
    return ok(post("saved_searches", {"name": name, "filters": filters, "alert": alert}, user), 201)[0]


def at(value):
    return datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))


def digest(now, user):
    """The digest's rows for one person at `now`: [(search_id, job_ids, cutoff)]."""
    out = _db_scalar("select coalesce(jsonb_agg(jsonb_build_object('search_id', d.search_id, 'job_ids', d.job_ids, "
                     "'cutoff', d.cutoff) order by d.search_id), '[]') "
                     f"from private.saved_search_digest('{now.isoformat()}'::timestamptz) d "
                     f"where d.user_id = '{user.id}'")
    return [(r["search_id"], r["job_ids"], at(r["cutoff"])) for r in json.loads(out)]


def test_digest_takes_daily_searches_and_jobs_over_3_hours_old():
    w, e = worker(), employer()
    mark = marker()
    daily = search(w, {"q": mark})
    search(w, {"q": mark}, alert="off")
    job = new_job(e, title=f"Pomoc {mark}")
    made = at(job["created_at"])
    assert digest(made + datetime.timedelta(hours=2), w) == []
    now = made + datetime.timedelta(hours=4)
    assert digest(now, w) == [(daily["id"], [job["id"]], now - datetime.timedelta(hours=3))]


def test_digest_matches_the_employer_s_name():
    mark = marker()
    w, e = worker(), employer(name=f"Firma {mark}")
    s = search(w, {"q": mark})
    job = new_job(e)
    now = at(job["created_at"]) + datetime.timedelta(hours=4)
    assert digest(now, w) == [(s["id"], [job["id"]], now - datetime.timedelta(hours=3))]


def test_digest_lists_every_new_job_newest_first():
    w, e = worker(), employer()
    mark = marker()
    s = search(w, {"q": mark})
    jobs = [new_job(e, title=f"Prace {i} {mark}") for i in range(12)]
    now = at(jobs[-1]["created_at"]) + datetime.timedelta(hours=4)
    [(sid, ids, _)] = digest(now, w)
    assert sid == s["id"] and ids == [j["id"] for j in reversed(jobs)]


def test_digest_starts_after_the_last_alert():
    w, e = worker(), employer()
    mark = marker()
    s = search(w, {"q": mark})
    first = new_job(e, title=f"Prvni {mark}")
    second = new_job(e, title=f"Druha {mark}")
    _db_scalar(f"update public.saved_searches set last_alert_at = '{first['created_at']}' where id = '{s['id']}'")
    now = at(second["created_at"]) + datetime.timedelta(hours=4)
    assert digest(now, w) == [(s["id"], [second["id"]], now - datetime.timedelta(hours=3))]


def test_digest_skips_a_search_unopened_for_90_days():
    w, e = worker(), employer()
    mark = marker()
    s = search(w, {"q": mark})
    job = new_job(e, title=f"Pomoc {mark}")
    now = at(job["created_at"]) + datetime.timedelta(hours=4)
    _db_scalar("update public.saved_searches set last_seen_at = "
               f"'{(now - datetime.timedelta(days=91)).isoformat()}' where id = '{s['id']}'")
    assert digest(now, w) == []
    _db_scalar("update public.saved_searches set last_seen_at = "
               f"'{(now - datetime.timedelta(days=89)).isoformat()}' where id = '{s['id']}'")
    assert [r[0] for r in digest(now, w)] == [s["id"]]


def test_digest_leaves_out_jobs_the_person_may_not_see():
    w, e = worker(age=16), employer()
    mark = marker()
    search(w, {"q": mark})
    new_job(e, title=f"Pomoc {mark}", min_age=18)
    blocked = employer()
    ok(post("blocked_users", {"blocked_id": w.id}, blocked), 201)
    last = new_job(blocked, title=f"Pomoc {mark}")
    assert digest(at(last["created_at"]) + datetime.timedelta(hours=4), w) == []


def test_digest_uses_the_owner_s_skills_and_week():
    w, e = worker(), employer()
    mark = marker()
    ok(patch("profiles", {"skills": f"{mark}, hlidani"}, w, params={"id": f"eq.{w.id}"}))
    ok(patch("private_details", {"availability": ["sat-am"]}, w, params={"user_id": f"eq.{w.id}"}))
    s = search(w, {"myskills": "1", "fit": "1"})
    fits = new_job(e, title=f"Pomoc {mark}", schedule_kind="weekly", weekdays=[6],
                   start_time="09:00", end_time="12:00")
    new_job(e, title=f"Pomoc {mark}", schedule_kind="weekly", weekdays=[7], start_time="09:00", end_time="12:00")
    new_job(e, title="Pomoc jinak", schedule_kind="weekly", weekdays=[6], start_time="09:00", end_time="12:00")
    now = at(fits["created_at"]) + datetime.timedelta(hours=4)
    assert digest(now, w) == [(s["id"], [fits["id"]], now - datetime.timedelta(hours=3))]


def test_an_open_report_holds_a_job_back_from_minors_only():
    minor, adult, e = worker(age=16), worker(age=20), employer()
    mark = marker()
    s_minor, s_adult = search(minor, {"q": mark}), search(adult, {"q": mark})
    job = new_job(e, title=f"Pomoc {mark}")
    ok(post("reports", {"target_kind": "job", "target_id": job["id"], "reason": "x"}, worker()), 201)
    now = at(job["created_at"]) + datetime.timedelta(hours=4)
    assert digest(now, minor) == []
    assert digest(now, adult) == [(s_adult["id"], [job["id"]], now - datetime.timedelta(hours=3))]
    _db_scalar(f"update public.reports set resolution = 'dismissed' where target_id = '{job['id']}'")
    assert digest(now, minor) == [(s_minor["id"], [job["id"]], now - datetime.timedelta(hours=3))]
