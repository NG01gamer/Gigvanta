"""Daily emails with new jobs for saved searches (20261217000500_search_alerts.sql).

The server keeps its own copy of Find work's filters (private.job_matches),
checked here against the same cases the website's filterJobs is checked
against (supabase/tests/fixtures/job_filter_cases.json). The emails go
through the notification email pipeline; Resend is the dev stack's fake, as
in test_email_sending.py.

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import datetime
import json
import os
import re
import subprocess
import time
import uuid

import pytest

from email_kit import (email_env, proven, forget_birth_year, anchor, run, fake_requests, fake_script, wait_response,
                       set_config, rows, lit, ts, db_scalar, due_account_note)
from test_backend import worker, employer, get, post, patch, ok, rpc, PASSWORD, YEAR, _db_scalar
from test_backend import new_job as _new_job
from test_scheduling import apply_twice


def new_job(emp, **fields):
    """test_backend's job, without the employer's hourly job limit (20261229000600_review_followups.sql,
    rate limit `job`): the digest tests post a dozen jobs of one employer at once."""
    _db_scalar(f"delete from private.rate_events where user_id = '{emp.id}' and kind = 'job'")
    return _new_job(emp, **fields)

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

HERE = os.path.dirname(os.path.abspath(__file__))
FILE = "supabase/migrations/20261217000500_search_alerts.sql"
CASES = os.path.join(HERE, "fixtures", "job_filter_cases.json")
_PSQL = ["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-qtA",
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
    return _db_scalar(f"select exists (select 1 from private.jobs_visible_to('{user.id}', '-infinity', 'infinity') j "
                      f"where j.id = '{job['id']}')")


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


def test_an_open_report_holds_a_job_back_from_whoever_may_be_a_minor():
    # The birth year now says 20, but an earlier one said 16: the email treats
    # the account as under 18, and so does the digest.
    w, e = worker(age=20), employer()
    _db_scalar("insert into private.birth_year_floor (user_id, birth_year) "
               f"values ('{w.id}', private.prague_year() - 17) "
               "on conflict (user_id) do update set birth_year = excluded.birth_year")
    assert _db_scalar(f"select private.may_be_minor('{w.id}')") == "t"
    mark = marker()
    search(w, {"q": mark})
    job = new_job(e, title=f"Pomoc {mark}")
    ok(post("reports", {"target_kind": "job", "target_id": job["id"], "reason": "x"}, worker()), 201)
    assert digest(at(job["created_at"]) + datetime.timedelta(hours=4), w) == []


# ----------------------------------------------------------------------------
# the alert emails
# ----------------------------------------------------------------------------

SUBJECT = "Nové nabídky k vašim uloženým hledáním / New jobs for your saved searches"


@pytest.fixture(autouse=True)
def _alerts_off_afterwards():
    """Searches a test saved stop asking for alerts once it is over, so they are
    never due in a later test."""
    t0 = _db_scalar("select clock_timestamp()")
    yield
    _db_scalar(f"update public.saved_searches set alert = 'off' where created_at >= '{t0}' and alert <> 'off'")
    _db_scalar("delete from private.alert_checks where checked_at > now()")     # only tests check in the future


def texts():
    return json.loads(_db_scalar("select private.email_texts()"))


def text(key, lang, **values):
    out = texts()[key][lang]
    for k, v in values.items():
        out = out.replace("{" + k + "}", str(v))
    return out


def html(value):
    return _db_scalar(f"select private.email_html({lit(value)})")


def clean(value, n=80):
    return _db_scalar(f"select private.email_clean({lit(value)}, {n})")


FIND_WORK_KEYS = ("q", "cat", "loc", "remote", "dur", "oneoff", "exp", "pay", "min", "age", "when", "fit", "myskills")
SAVED_SEARCHES = "https://gigvanta.eu/#/saved?tab=searches"


def link(search_row):
    """The search's link as the email writes it (the filters Find work reads, in
    the stored order; Saved searches when that is over 600 bytes)."""
    from urllib.parse import quote_plus
    stored = json.loads(_db_scalar(f"select filters::text from public.saved_searches where id = '{search_row['id']}'"))
    query = "".join(f"{quote_plus(k, safe='*')}={quote_plus(v, safe='*')}&" for k, v in stored.items()
                    if k in FIND_WORK_KEYS)
    out = f"#/jobs?{query}saved={search_row['id']}"
    return SAVED_SEARCHES if len(out.encode()) > 600 else f"https://gigvanta.eu/{out}"


def date_job(job, dt):
    _db_scalar(f"set session_replication_role = replica; "
               f"update public.jobs set created_at = {ts(dt)} where id = '{job['id']}'")


def requests_after(before, n=1, timeout=15):
    deadline = time.time() + timeout
    while True:
        reqs = fake_requests()
        if len(reqs) >= before + n:
            return reqs
        assert time.time() < deadline, f"{len(reqs) - before} of {n} requests arrived"
        time.sleep(0.2)


def mail_to(user, before):
    """The email to `user` in the first request after `before`."""
    body = requests_after(before)[before]["body"]
    found = [m for m in body if m["to"] == [user.email]]
    assert len(found) == 1, [m["to"] for m in body]
    return found[0]


def alert_emails(user):
    return rows(f"select id, state, item_count from private.emails where user_id = '{user.id}' and grp = 'alerts' "
                "order by created_at")


def answered(user, now):
    """Waits for Resend's answer to the user's newest email and reads it with a run a minute later."""
    batch = db_scalar(f"select batch_id from private.emails where user_id = '{user.id}' "
                      "order by created_at desc limit 1")
    wait_response(batch)
    run(now + datetime.timedelta(minutes=1))


def last_alert(search_row):
    value = _db_scalar(f"select last_alert_at from public.saved_searches where id = '{search_row['id']}'")
    return at(value.replace(" ", "T")) if value else None


def summer_saturday():
    day = datetime.date.today() + datetime.timedelta(days=2)
    while not (day.isoweekday() == 6 and day.month in (7, 8)):
        day += datetime.timedelta(days=1)
    return day.isoformat()


@pytest.mark.usefixtures("email_env")
def test_one_email_a_day_after_the_others():
    w, e = proven(age=30), proven(role="employer", age=None, name="Jana Malá")
    mark = marker()
    summer = search(w, {"when": "weekend,summer"}, name="Léto")
    words = search(w, {"q": mark}, name="Slovo")
    long_title = f"Sklizeň & úklid   zahrady {mark} " + "dlouhý text " * 6
    sat = new_job(e, title=long_title.strip()[:100], schedule_kind="once", start_date=summer_saturday())
    other = new_job(e, title=f"Hlídání {mark}")
    now = anchor()
    night = now.replace(hour=22)
    early = now.replace(hour=6, minute=59)
    for quiet in (night, early):
        assert rows(f"select 1 from private.email_alerts_due({ts(quiet)}) d where d.user_id = '{w.id}'") == []

    before = len(fake_requests())
    run(now)
    assert [r[1] for r in alert_emails(w)] == ["sending"]
    mail = mail_to(w, before)
    assert mail["subject"] == SUBJECT
    assert mail["html"].index(html(text("alerts.intro", "cs"))) < mail["html"].index(html(text("alerts.intro", "en")))
    for job, search_row in ((sat, summer), (other, words)):
        title = html(clean(job["title"]))
        assert re.search(f'<a href="{re.escape(html(link(search_row)))}"[^>]*>{re.escape(title)}</a>', mail["html"])
        assert clean(job["title"]) in mail["text"] and link(search_row) in mail["text"]
    assert f"https://gigvanta.eu/#/jobs?when=weekend%2Csummer&saved={summer['id']}" in mail["text"]
    assert "&amp;g=alerts" in mail["html"]

    later = len(fake_requests())
    run(now + datetime.timedelta(hours=2))
    time.sleep(1)
    assert len(alert_emails(w)) == 1
    assert all(m["to"] != [w.email] for r in fake_requests()[later:] for m in (r["body"] or []))


@pytest.mark.usefixtures("email_env")
def test_alerts_wait_for_the_notification_emails():
    now = anchor()
    w, e = proven(), proven(role="employer", age=None)
    s = search(w, {"q": marker()})
    new_job(e, title=f"Pomoc {s['filters']['q']}")
    note_to = proven()
    due_account_note(note_to, now - datetime.timedelta(minutes=10))
    waiting = int(db_scalar(f"select count(*) from private.email_due({ts(now)})"))
    assert waiting >= 1
    set_config(daily_limit=10_000_000, monthly_limit=None)
    left = int(db_scalar(f"select private.email_quota_left({ts(now)})"))
    set_config(daily_limit=10_000_000 - left + waiting)
    assert run(now)["sent"] == waiting
    assert alert_emails(w) == []
    assert rows(f"select grp from private.emails where user_id = '{note_to.id}'") == [("account",)]
    set_config(daily_limit=None)
    run(now + datetime.timedelta(minutes=5))
    assert [r[1] for r in alert_emails(w)] == ["sending"]


@pytest.mark.usefixtures("email_env")
def test_a_job_younger_than_the_cutoff_comes_the_next_day():
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    s = search(w, {"q": mark})
    old, young = new_job(e, title=f"Stara {mark}"), new_job(e, title=f"Mlada {mark}")
    now = anchor()
    date_job(old, now - datetime.timedelta(hours=4))
    date_job(young, now - datetime.timedelta(hours=2))
    before = len(fake_requests())
    run(now)
    mail = mail_to(w, before)
    assert f"Stara {mark}" in mail["text"] and f"Mlada {mark}" not in mail["text"]
    assert last_alert(s) is None
    answered(w, now)
    assert last_alert(s) == now - datetime.timedelta(hours=3)

    before = len(fake_requests())
    run(now + datetime.timedelta(hours=24))
    mail = mail_to(w, before)
    assert f"Mlada {mark}" in mail["text"] and f"Stara {mark}" not in mail["text"]


@pytest.mark.usefixtures("email_env")
def test_alerts_start_when_sending_was_switched_on():
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    search(w, {"q": mark})
    before_on, after_on = new_job(e, title=f"Driv {mark}"), new_job(e, title=f"Pak {mark}")
    now = anchor()
    date_job(after_on, now - datetime.timedelta(hours=4))
    _db_scalar(f"update private.email_config set sending_since = {ts(now - datetime.timedelta(hours=5))} where id")
    before = len(fake_requests())
    run(now)
    mail = mail_to(w, before)
    assert f"Pak {mark}" in mail["text"] and before_on["title"] not in mail["text"]


@pytest.mark.usefixtures("email_env")
def test_one_line_per_job_and_the_rest_counted():
    w, e = proven(), proven(role="employer", age=None)
    ma, mb = marker(), marker()
    a = search(w, {"q": ma}, name="Prvni")
    b = search(w, {"q": mb}, name="Druhe")
    x = new_job(e, title=f"Spolecna {ma} {mb}")
    rest = [new_job(e, title=f"Prace {i:02d} {mb}") for i in range(11)]
    now = anchor()
    before = len(fake_requests())
    run(now)
    mail = mail_to(w, before)
    english = mail["html"].index("<h2")
    for part, lang in ((mail["html"][:english], "cs"), (mail["html"][english:], "en")):
        titles = [html(j["title"]) for j in [x, *rest]]
        assert sum(part.count(f">{t}</a>") for t in titles) == 10
        assert part.count(f">{titles[0]}</a>") == 1
        assert part.index(f">{titles[0]}</a>") < part.index(html(link(b)))
        more = html(text("alerts.more", lang, n=2))
        assert re.search(f'<a href="{re.escape(html(link(b)))}"[^>]*>{re.escape(more)}</a>', part)
    assert alert_emails(w)[0][2] == "10"
    items = rows(f"select s.name, cardinality(i.job_ids), cardinality(i.shown), i.cutoff = {ts(now)} - interval '3 hours' "
                 "from private.email_alert_items i join public.saved_searches s on s.id = i.search_id "
                 f"where s.user_id = '{w.id}' order by s.created_at")
    assert items == [("Prvni", "1", "1", "t"), ("Druhe", "12", "9", "t")]
    answered(w, now)
    assert last_alert(a) == last_alert(b) == now - datetime.timedelta(hours=3)


@pytest.mark.usefixtures("email_env")
def test_a_job_counted_under_an_earlier_search_is_not_counted_again():
    w, e = proven(), proven(role="employer", age=None)
    ma, mb = marker(), marker()
    a = search(w, {"q": ma}, name="Prvni")
    b = search(w, {"q": mb}, name="Druhe")
    jobs = [new_job(e, title=f"Prace {i:02d} {ma}" + (f" {mb}" if i < 2 else "")) for i in range(12)]
    before = len(fake_requests())
    run(anchor())
    mail = mail_to(w, before)
    for lang in ("cs", "en"):
        assert mail["text"].count(text("alerts.more", lang, n=2)) == 1
    assert "Druhe" not in mail["text"]
    assert a and b and jobs


@pytest.mark.usefixtures("email_env")
@pytest.mark.parametrize("age,role", [(16, "worker"), (None, "employer")])
def test_minors_get_counts_not_titles(age, role):
    who, e = proven(age=age, role=role), proven(role="employer", age=None)
    if age is None:
        forget_birth_year(who)   # an employer from before sign-up asked for a birth year
    mark = marker()
    s = search(who, {"q": mark}, name="Víkend")
    jobs = [new_job(e, title=f"Nabidka {i} {mark}") for i in range(3)]
    now = anchor()
    before = len(fake_requests())
    run(now)
    mail = mail_to(who, before)
    for lang in ("cs", "en"):
        assert html(text("alerts.count", lang, n=3)) in mail["html"]
        assert text("alerts.count", lang, n=3) in mail["text"]
    assert "Víkend" in mail["html"] and "Víkend" in mail["text"]
    assert html(link(s)) in mail["html"] and link(s) in mail["text"]
    assert all("Nabidka" not in mail[part] for part in ("html", "text", "subject"))
    assert alert_emails(who)[0][2] == "3"
    assert all(j["title"] not in json.dumps(mail, ensure_ascii=False) for j in jobs)


@pytest.mark.usefixtures("email_env")
def test_a_birth_year_corrected_to_under_18_gets_counts_not_titles():
    w, e = proven(age=25), proven(role="employer", age=None)
    ok(patch("private_details", {"birth_year": YEAR - 17}, w, params={"user_id": f"eq.{w.id}"}))   # now 16
    mark = marker()
    search(w, {"q": mark}, name="Víkend")
    jobs = [new_job(e, title=f"Nabidka {i} {mark}") for i in range(2)]
    before = len(fake_requests())
    run(anchor())
    mail = mail_to(w, before)
    for lang in ("cs", "en"):
        assert text("alerts.count", lang, n=2) in mail["text"]
    assert all(j["title"] not in json.dumps(mail, ensure_ascii=False) for j in jobs)
    assert alert_emails(w)[0][2] == "2"


@pytest.mark.usefixtures("email_env")
def test_minors_get_each_job_counted_once():
    w, e = proven(age=16), proven(role="employer", age=None)
    ma, mb = marker(), marker()
    search(w, {"q": ma}, name="Prvni")
    search(w, {"q": mb}, name="Druhe")
    search(w, {"q": ma}, name="Treti")
    new_job(e, title=f"Spolecna {ma} {mb}")
    for i in range(2):
        new_job(e, title=f"Prace {i} {mb}")
    before = len(fake_requests())
    run(anchor())
    mail = mail_to(w, before)
    for lang in ("cs", "en"):
        assert mail["text"].count(text("alerts.count", lang, n=1)) == 1
        assert mail["text"].count(text("alerts.count", lang, n=2)) == 1
        assert text("alerts.count", lang, n=3) not in mail["text"]
    assert "Prvni" in mail["text"] and "Druhe" in mail["text"] and "Treti" not in mail["text"]
    assert alert_emails(w)[0][2] == "3"


@pytest.mark.usefixtures("email_env")
def test_last_alert_at_moves_only_after_a_200():
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    s = search(w, {"q": mark})
    new_job(e, title=f"Pomoc {mark}")
    now = anchor()

    fake_script({"status": 500}, {"status": 429, "body": {"name": "daily_quota_exceeded"}})
    run(now)
    answered(w, now)                                     # 500: tried again later
    assert last_alert(s) is None and [r[1] for r in alert_emails(w)] == ["sending"]
    run(now + datetime.timedelta(minutes=3))             # the retry, answered 429 (quota)
    answered(w, now + datetime.timedelta(minutes=3))
    assert last_alert(s) is None and alert_emails(w) == []
    after_pause = now + datetime.timedelta(hours=1, minutes=10)
    run(after_pause)                                     # planned again
    assert [r[1] for r in alert_emails(w)] == ["sending"]
    answered(w, after_pause)
    assert [r[1] for r in alert_emails(w)] == ["sent"]
    assert last_alert(s) == after_pause - datetime.timedelta(hours=3)

    w2 = proven()
    s2 = search(w2, {"q": mark})
    new_job(e, title=f"Druha {mark}")
    fake_script({"status": 422, "body": {"name": "validation_error"}})
    later = after_pause + datetime.timedelta(hours=1)
    run(later)
    answered(w2, later)
    assert [r[1] for r in alert_emails(w2)] == ["failed"] and last_alert(s2) is None
    run(later + datetime.timedelta(hours=2))
    assert len(alert_emails(w2)) == 1


@pytest.mark.usefixtures("email_env")
def test_alerts_leave_room_for_the_notification_emails_of_the_day():
    morning = anchor(hour=7)
    a, b, other, e = proven(), proven(), proven(), proven(role="employer", age=None)
    for w in (a, b):
        mark = marker()
        search(w, {"q": mark})
        new_job(e, title=f"Pomoc {mark}")
    # Their sign-ups count against the 24 hours before 07:00 but not before 11:00,
    # as when the test runs at about 10 o'clock.
    db_scalar(f"update auth.users set confirmation_sent_at = {ts(morning - datetime.timedelta(hours=22))} "
              f"where id in ('{a.id}', '{b.id}', '{other.id}')")
    waiting = int(db_scalar(f"select count(*) from private.email_due({ts(morning)})"))
    set_config(daily_limit=10_000_000, monthly_limit=None, alerts_keep=1)
    left = int(db_scalar(f"select private.email_quota_left({ts(morning)})"))
    limit = 10_000_000 - left + waiting + 2
    set_config(daily_limit=limit)                               # room for two more today
    run(morning)
    assert len(alert_emails(a)) + len(alert_emails(b)) == 1     # one of the two is kept back
    later = morning.replace(hour=11)
    due_account_note(other, later - datetime.timedelta(minutes=10))
    # Emails of the day before leave the 24 hours by then: room again only for those due.
    due_later = int(db_scalar(f"select count(*) from private.email_due({ts(later)})"))
    set_config(daily_limit=10_000_000)
    left_later = int(db_scalar(f"select private.email_quota_left({ts(later)})"))
    set_config(daily_limit=10_000_000 - left_later + due_later)
    run(later)
    assert rows(f"select grp from private.emails where user_id = '{other.id}'") == [("account",)]
    assert len(alert_emails(a)) + len(alert_emails(b)) == 1


@pytest.mark.usefixtures("email_env")
def test_an_email_that_cannot_be_written_leaves_its_room_to_alerts():
    now = anchor()
    w, e, bad = proven(), proven(role="employer", age=None), proven()
    mark = marker()
    search(w, {"q": mark})
    new_job(e, title=f"Pomoc {mark}")
    due_account_note(bad, now - datetime.timedelta(minutes=10))
    room_for(0, now)                       # exactly what is due, so none for alerts
    out = _db_stdin(f"""begin;
alter function private.email_compose(text, text, text, jsonb, boolean, uuid) rename to email_compose_real;
create function private.email_compose(p_to text, p_grp text, p_role text, p_items jsonb, p_minor boolean, p_user uuid)
  returns jsonb language plpgsql set search_path = '' as $f$ begin
  if p_to = {lit(bad.email)} then raise exception 'boom'; end if;
  return private.email_compose_real(p_to, p_grp, p_role, p_items, p_minor, p_user); end $f$;
select private.email_run({ts(now)}) is not null;
select string_agg(grp || ':' || state, ',' order by grp) from private.emails
 where user_id in ('{bad.id}', '{w.id}');
rollback;""")
    assert out.splitlines()[-1] == "account:failed,alerts:sending", out


@pytest.mark.usefixtures("email_env")
def test_a_failed_email_s_room_waits_for_the_notification_emails_still_due():
    now = anchor()
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    search(w, {"q": mark})
    new_job(e, title=f"Pomoc {mark}")
    bad, first, second = proven(), proven(), proven()
    for minutes, who in ((30, bad), (20, first), (10, second)):
        due_account_note(who, now - datetime.timedelta(minutes=minutes))
    room_for(-1, now)                      # room for all that is due but one
    out = _db_stdin(f"""begin;
alter function private.email_compose(text, text, text, jsonb, boolean, uuid) rename to email_compose_real;
create function private.email_compose(p_to text, p_grp text, p_role text, p_items jsonb, p_minor boolean, p_user uuid)
  returns jsonb language plpgsql set search_path = '' as $f$ begin
  if p_to = {lit(bad.email)} then raise exception 'boom'; end if;
  return private.email_compose_real(p_to, p_grp, p_role, p_items, p_minor, p_user); end $f$;
select private.email_run({ts(now)}) is not null;
select string_agg(case user_id when '{bad.id}' then 'bad' when '{first.id}' then 'first'
                               when '{second.id}' then 'second' else 'alert' end || ':' || state, ','
                  order by created_at, user_id)
  from private.emails where user_id in ('{bad.id}', '{first.id}', '{second.id}', '{w.id}');
rollback;""")
    # The failed email's room is not an alert's while an email is still due:
    # the second account email goes in the next run, alerts after it.
    assert sorted(out.splitlines()[-1].split(",")) == ["bad:failed", "first:sending"], out


@pytest.mark.usefixtures("email_env")
def test_nothing_new_is_checked_once_a_day():
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    search(w, {"q": mark})
    now = anchor(hour=8)
    run(now)
    assert alert_emails(w) == []
    assert rows(f"select checked_at = {ts(now)} from private.alert_checks where user_id = '{w.id}'") == [("t",)]
    job = new_job(e, title=f"Pozdeji {mark}")
    date_job(job, now - datetime.timedelta(hours=1))
    later = now + datetime.timedelta(hours=5)
    assert [r[1] for r in digest(later, w)] == [[job["id"]]]
    assert rows(f"select 1 from private.email_alerts_due({ts(later)}) d where d.user_id = '{w.id}'") == []
    run(later)                             # checked today: the job waits for tomorrow's email
    assert alert_emails(w) == []
    before = len(fake_requests())
    run(now + datetime.timedelta(days=1))
    assert f"Pozdeji {mark}" in mail_to(w, before)["text"]


@pytest.mark.usefixtures("email_env")
def test_whoever_has_nothing_new_leaves_the_room_to_the_next_in_turn():
    empty, full, e = proven(), proven(), proven(role="employer", age=None)
    search(empty, {"q": marker()})         # saved first, so first in turn
    mark = marker()
    search(full, {"q": mark})
    new_job(e, title=f"Pomoc {mark}")
    now = anchor()
    room_for(1, now)
    run(now)
    assert alert_emails(empty) == [] and [r[1] for r in alert_emails(full)] == ["sending"]
    assert rows(f"select user_id from private.alert_checks where user_id in ('{empty.id}', '{full.id}')") \
        == [(empty.id,)]


def test_deleting_the_account_removes_its_alert_check():
    w = worker()
    _db_scalar(f"insert into private.alert_checks (user_id, checked_at) values ('{w.id}', now())")
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, w)) == "deleted"
    assert rows(f"select count(*) from private.alert_checks where user_id = '{w.id}'") == [("0",)]


@pytest.mark.usefixtures("email_env")
def test_a_run_stays_quick_with_many_searches_and_jobs():
    """Scaled down from 25 people x 10 searches over 1,300 jobs: 5 people x 10
    searches over 300 jobs, made and timed in one transaction that is rolled
    back. Before the digest was reworked, its share alone took about 7 s."""
    now = anchor()
    filters = ['{"q":"zahrada"}', '{"cat":"gardening"}', '{"loc":"prague"}', '{"when":"weekend"}', '{"remote":"1"}',
               '{"q":"pes hlidani"}', '{"pay":"hourly","min":"150"}', '{"fit":"1"}', '{"myskills":"1"}',
               '{"loc":"brno","cat":"tutoring"}']
    tag = uuid.uuid4().hex[:8]
    out = _db_stdin(f"""begin;
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, confirmation_sent_at,
                        raw_user_meta_data, created_at, updated_at)
select gen_random_uuid(), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'v{tag}-' || i || '@testy.gigvanta.eu', '', now(), now(),
       case when i <= 5 then jsonb_build_object('full_name', 'Eva ' || i, 'role', 'worker', 'birth_year', 1990)
            else jsonb_build_object('full_name', 'Firma ' || i, 'role', 'employer', 'birth_year', 1980) end, now(), now()
  from generate_series(1, 6) i;
update private.email_config set sending_since = {ts(now)} - interval '5 days' where id;
create temp table people as
  select u.id, (u.raw_user_meta_data ->> 'role') as role from auth.users u where u.email like 'v{tag}-%';
update public.profiles p set skills = 'zahrada' from people x where x.id = p.id and x.role = 'worker';
insert into public.saved_searches (user_id, name, filters, alert, last_seen_at, created_at)
select x.id, 'S' || k, (array[{", ".join(f"'{f}'" for f in filters)}])[k]::jsonb, 'daily', now(),
       {ts(now)} - interval '3 days' + k * interval '1 second'
  from people x, generate_series(1, 10) k where x.role = 'worker';
set session_replication_role = replica;
insert into public.jobs (employer_id, title, description, category, location, payment_type, payment, remote, skills,
                         created_at, schedule_kind, start_date, weekdays, start_time, end_time)
select (select id from people where role = 'employer'),
       (array['Pomoc na zahrade', 'Hlidani psa', 'Doucovani', 'Web', 'Foceni'])[1 + i % 5] || ' ' || i,
       'Popis ' || repeat('text ', 40),
       (array['Gardening', 'Pet sitting', 'Tutoring', 'Programming', 'Photography'])[1 + i % 5],
       (array['Praha 1', 'Brno', 'Praha 5', 'Online', 'Ostrava'])[1 + i % 5],
       case when i % 2 = 0 then 'hourly' else 'fixed' end, 100 + i, i % 5 = 3, 'zahrada',
       {ts(now)} - interval '2 days' + i * interval '1 minute',
       case when i % 3 = 0 then 'weekly' end, case when i % 3 = 0 then ({ts(now)} at time zone 'Europe/Prague')::date end,
       case when i % 3 = 0 then '{{6,7}}'::smallint[] end, case when i % 3 = 0 then '09:00'::time end,
       case when i % 3 = 0 then '12:00'::time end
  from generate_series(1, 300) i;
set session_replication_role = origin;
create temp table took (what text, ms float8, n int);
do $t$
declare t0 timestamptz; n int;
begin
  t0 := clock_timestamp();
  select count(*) into n from private.saved_search_digest({ts(now)}, array(select id from people));
  insert into took values ('digest', extract(epoch from clock_timestamp() - t0) * 1000, n);
  update public.saved_searches s set filters = '{{"q":"nicnenajde"}}' from people x where x.id = s.user_id;
  t0 := clock_timestamp();
  perform private.email_run({ts(now)});
  insert into took values ('run', extract(epoch from clock_timestamp() - t0) * 1000,
                           (select count(*) from private.alert_checks k join people x on x.id = k.user_id));
  t0 := clock_timestamp();
  perform private.email_run({ts(now + datetime.timedelta(minutes=1))});
  insert into took values ('next', extract(epoch from clock_timestamp() - t0) * 1000, 0);
end $t$;
select jsonb_object_agg(what, jsonb_build_array(ms, n)) from took;
rollback;""")
    took = json.loads(out.splitlines()[-1])
    assert took["digest"][1] >= 25, took           # most searches have new jobs: the digest has real work
    assert took["run"][1] == 5, took               # all five checked, nothing new
    assert took["digest"][0] < 2500 and took["run"][0] < 2500, took
    assert took["next"][0] < 500, took


def room_for(n, now):
    """Leaves the quota room for exactly n more emails at `now` (with what is due before them)."""
    waiting = int(db_scalar(f"select count(*) from private.email_due({ts(now)})"))
    set_config(daily_limit=10_000_000, monthly_limit=None, alerts_keep=0)
    left = int(db_scalar(f"select private.email_quota_left({ts(now)})"))
    set_config(daily_limit=10_000_000 - left + waiting + n)


@pytest.mark.usefixtures("email_env")
def test_short_room_takes_turns():
    first, second, e = proven(), proven(), proven(role="employer", age=None)
    marks = {w.id: marker() for w in (first, second)}
    for w in (first, second):
        search(w, {"q": marks[w.id]})
    start = anchor(hour=8)
    for day in range(2):
        now = start + datetime.timedelta(days=day)
        for w in (first, second):
            date_job(new_job(e, title=f"Den {day} {marks[w.id]}"), now - datetime.timedelta(hours=4))
        room_for(1, now)
        run(now)
        mailed = [w for w in (first, second) if len(alert_emails(w)) > (1 if w is first and day else 0)]
        assert len(mailed) == 1
        answered(mailed[0], now)
    assert [len(alert_emails(w)) for w in (first, second)] == [1, 1]


def batch_ids(now):
    return [r[0] for r in rows(f"select id from private.email_batches where created_at = {ts(now)}")]


@pytest.mark.usefixtures("email_env")
def test_a_batch_stays_under_64_kb():
    e = proven(role="employer", age=None)
    mark = marker()
    people = [proven() for _ in range(8)]
    for w in people:
        search(w, {"q": mark})
    for i in range(10):
        new_job(e, title=f"Velka zahrada a dlouhy nazev prace cislo {i:02d} {mark} " + "x" * 30)
    now = anchor()
    before = len(fake_requests())
    for minute in range(6):
        at_ = now + datetime.timedelta(minutes=minute)
        run(at_)
        for b in batch_ids(at_):
            wait_response(b)
    reqs = fake_requests()[before:]
    assert len(reqs) >= 2
    for r in reqs:
        assert r["body"] is not None and int(r["headers"]["content-length"]) < 64 * 1024
    assert [[st for _, st, _ in alert_emails(w)] for w in people] == [["sent"]] * 8


@pytest.mark.usefixtures("email_env")
@pytest.mark.parametrize("extra,short", [
    ({k: "ž" * 200 for k in "abcdefghijklmn"}, False),       # keys Find work doesn't read: not in the link
    ({k: "\U0001F600" * 200 for k in ("cat", "loc", "dur", "exp", "pay", "when")}, True),   # too long: Saved searches
])
def test_long_filters_keep_the_alert_email_small(extra, short):
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    s = search(w, {"q": mark, **extra})
    new_job(e, title=f"Pomoc {mark}")
    before = len(fake_requests())
    run(anchor())
    req = requests_after(before)[before]
    assert req["body"] is not None and int(req["headers"]["content-length"]) < 60000
    mail = [m for m in req["body"] if m["to"] == [w.email]][0]
    want = SAVED_SEARCHES if short else f"https://gigvanta.eu/#/jobs?q={mark}&saved={s['id']}"
    assert link(s) == want
    assert f"- Pomoc {mark}: {want}" in mail["text"]
    assert alert_emails(w)[0][1] == "sending"


@pytest.mark.usefixtures("email_env")
def test_the_biggest_alert_email_fits_one_request():
    # The most an alert email can hold: 10 searches with the longest names, one
    # job each with the longest title that is kept, more under each, full of
    # characters that HTML escapes, and 600-byte links with every filter Find
    # work reads. Counts (under 18) fit with those links; titles (18 and over)
    # fit once email_run has every search link to Saved searches, as it does
    # for an email too big for a request
    # (test_an_alert_email_too_big_for_a_request_links_to_saved_searches_or_fails).
    e = proven(role="employer", age=None)
    title = ('Pes & "kočka" <dům> ' * 6)[:80]
    jobs = [new_job(e, title=title)["id"] for _ in range(10)]
    keys = ["q", "cat", "loc", "remote", "dur", "oneoff", "exp", "pay", "min", "age", "when", "fit", "myskills"]
    per = (600 - len("#/jobs?saved=") - 36 - sum(len(k) + 2 for k in keys)) // len(keys)
    full = "#/jobs?" + "".join(f"{k}=" + ("%C5%BD" * 30)[:per] + "&" for k in keys) + "saved=" + str(uuid.uuid4())
    assert 590 <= len(full) <= 600
    for adult, link, most in (("false", full, 58000), ("true", SAVED_SEARCHES.replace("https://gigvanta.eu/", ""), 50000)):
        searches = [{"search_id": str(uuid.uuid4()), "name": ('Žofie & "Ola" ' * 6)[:60], "link": link,
                     "shown": [j], "more": 99} for j in jobs]
        size, big, boxes = _db_scalar(
            f"select octet_length(m::text) || ' ' || private.email_too_big(m) || ' ' "
            f"|| (length(m ->> 'html') - length(replace(m ->> 'html', 'border-left:5px solid #C5F653', ''))) / 29 "
            f"from private.email_compose_alerts('x@testy.gigvanta.eu', null, {adult}, {lit(json.dumps(searches))}::jsonb) m"
        ).split()
        assert big == "false" and int(size) < most, (adult, size)
        assert int(boxes) == 20          # a lime-bar box per search, in both languages


@pytest.mark.usefixtures("email_env")
def test_alert_searches_are_boxes_with_their_job_lines_and_no_titles_for_minors():
    e = proven(role="employer", age=None)
    mark = marker()
    jobs = [new_job(e, title=f"Zahrada {mark} {i}")["id"] for i in range(2)]
    searches = [{"search_id": str(uuid.uuid4()), "name": "Víkend", "link": "#/jobs?q=a&saved=x", "shown": jobs, "more": 1}]
    for adult in (True, False):
        mail = json.loads(_db_scalar(f"select private.email_compose_alerts('x@testy.gigvanta.eu', null, "
                                     f"{str(adult).lower()}, {lit(json.dumps(searches))}::jsonb)::text"))
        assert re.search(r'<td class="gv-label"[^>]*>Uložená hledání &middot; Saved searches</td>', mail["html"])
        for part in mail["html"].split("<h2"):
            box = re.search(r'<td class="gv-box" bgcolor="#F5F5EF" style="[^"]*border-left:5px solid #C5F653;'
                            r'[^"]*">\n(.*?)</td></tr>', part, re.S).group(1)
            assert ">Víkend</p>" in box
            assert (f"Zahrada {mark} 0" in box) == adult and (f"Zahrada {mark} 1" in box) == adult
            assert ("Nové nabídky: 3" in box or "New jobs: 3" in box) != adult
        assert (mark in mail["html"] + mail["text"]) == adult


@pytest.mark.usefixtures("email_env")
@pytest.mark.parametrize("always", [False, True])
def test_an_alert_email_too_big_for_a_request_links_to_saved_searches_or_fails(always):
    now = anchor()
    w, e, other = proven(), proven(role="employer", age=None), proven()
    mark = marker()
    search(w, {"q": mark})
    new_job(e, title=f"Pomoc {mark}")
    due_account_note(other, now - datetime.timedelta(minutes=10))
    pad_when = "true" if always else "p_searches -> 0 ->> 'link' like '#/jobs?%'"
    out = _db_stdin(f"""begin;
alter function private.email_compose_alerts(text, uuid, boolean, jsonb) rename to email_compose_alerts_real;
create function private.email_compose_alerts(p_to text, p_user uuid, p_adult boolean, p_searches jsonb)
  returns jsonb language plpgsql set search_path = '' as $f$ begin
  return private.email_compose_alerts_real(p_to, p_user, p_adult, p_searches)
         || case when {pad_when} then jsonb_build_object('pad', repeat('x', 60000)) else '{{}}' end; end $f$;
select private.email_run({ts(now)}) is not null;
select string_agg(e.grp || ':' || e.state || ':' || coalesce(e.error, ''), ',' order by e.grp) from private.emails e
 where e.user_id in ('{w.id}', '{other.id}');
select string_agg(jsonb_array_length(b.payload) || ' ' || (octet_length(b.payload::text) < 60000) || ' '
                  || coalesce((select (m ->> 'text') like {lit(f"%- Pomoc {mark}: {SAVED_SEARCHES}%")}
                                 from jsonb_array_elements(b.payload) m where m -> 'to' ->> 0 = {lit(w.email)}), false),
                  ',')
  from private.email_batches b where b.created_at = {ts(now)}
   and exists (select 1 from private.emails e where e.batch_id = b.id and e.user_id = '{other.id}');
rollback;""")
    lines = out.splitlines()
    if always:
        assert lines[-2:] == ["account:sending:,alerts:failed:compose", "1 true false"], out
    else:
        assert lines[-2:] == ["account:sending:,alerts:sending:", "2 true true"], out


@pytest.mark.usefixtures("email_env")
def test_a_job_is_mailed_once_even_when_another_search_takes_it_later():
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    search(w, {"q": mark}, name="Prvni")
    b = search(w, {"q": mark}, name="Druhe", alert="off")
    x = new_job(e, title=f"Stejna {mark}")
    now = anchor()
    before = len(fake_requests())
    run(now)
    assert f"Stejna {mark}" in mail_to(w, before)["text"]
    answered(w, now)
    # Switched on by the server, so its window still starts when it was saved.
    _db_scalar(f"update public.saved_searches set alert = 'daily' where id = '{b['id']}'")
    y = new_job(e, title=f"Nova {mark}")
    date_job(y, now + datetime.timedelta(hours=1))
    next_day = now + datetime.timedelta(days=1)
    assert [r[1] for r in digest(next_day, w)] == [[y["id"]], [y["id"]]]
    before = len(fake_requests())
    run(next_day)
    mail = mail_to(w, before)
    assert f"Nova {mark}" in mail["text"] and x["title"] not in mail["text"]


def test_switching_alerts_on_starts_from_then():
    w, e = worker(), employer()
    mark = marker()
    s = search(w, {"q": mark}, alert="off")
    old = new_job(e, title=f"Stara {mark}")
    now = at(old["created_at"]) + datetime.timedelta(hours=4)
    ok(patch("saved_searches", {"alert": "daily"}, w, params={"id": f"eq.{s['id']}"}))
    assert last_alert(s) >= at(old["created_at"])
    assert digest(now, w) == []
    # Off and on again (the stop link turns it off) never moves it back.
    _db_scalar(f"update public.saved_searches set alert = 'off', last_alert_at = '2030-01-01T00:00:00Z' "
               f"where id = '{s['id']}'")
    ok(patch("saved_searches", {"alert": "daily"}, w, params={"id": f"eq.{s['id']}"}))
    assert last_alert(s) == at("2030-01-01T00:00:00+00:00")
    # Other changes keep it, and a new search starts when it is saved.
    _db_scalar(f"update public.saved_searches set last_alert_at = null where id = '{s['id']}'")
    ok(patch("saved_searches", {"name": "Jine", "alert": "daily"}, w, params={"id": f"eq.{s['id']}"}))
    assert last_alert(s) is None
    assert last_alert(search(w, {"q": mark})) is None


def test_opening_a_paused_search_starts_its_alerts_from_then():
    w = worker()
    paused, recent = search(w, {"q": marker()}), search(w, {"q": marker()})
    for row, days in ((paused, 91), (recent, 89)):
        _db_scalar(f"update public.saved_searches set last_seen_at = now() - interval '{days} days', "
                   f"last_alert_at = now() - interval '100 days' where id = '{row['id']}'")
    started = at(_db_scalar("select to_json(now())").strip('"'))
    opened = {"last_seen_at": datetime.datetime.now(datetime.timezone.utc).isoformat()}   # as the website sends it
    for row in (paused, recent):
        ok(patch("saved_searches", opened, w, params={"id": f"eq.{row['id']}"}))
    assert last_alert(paused) >= started
    assert last_alert(recent) < started - datetime.timedelta(days=99)


def copies(job, n):
    """n more jobs like `job`, made at the same moment."""
    _db_scalar("insert into public.jobs select (jsonb_populate_record(null::public.jobs, to_jsonb(j) "
               "|| jsonb_build_object('id', gen_random_uuid(), 'title', j.title || ' ' || i))).* "
               f"from public.jobs j, generate_series(1, {n}) i where j.id = '{job['id']}'")


@pytest.mark.usefixtures("email_env")
@pytest.mark.parametrize("age", [30, 16])
def test_counts_take_every_new_job(age):
    w, e = proven(age=age), proven(role="employer", age=None)
    mark = marker()
    search(w, {"q": mark})
    copies(new_job(e, title=f"Pomoc {mark}"), 59)
    before = len(fake_requests())
    run(anchor())
    mail = mail_to(w, before)
    for lang in ("cs", "en"):
        line = text("alerts.more", lang, n=50) if age >= 18 else text("alerts.count", lang, n=60)
        assert line in mail["text"]
    assert alert_emails(w)[0][2] == ("10" if age >= 18 else "60")


@pytest.mark.usefixtures("email_env")
def test_two_searches_with_many_jobs_count_each_job_once():
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    search(w, {"q": mark}, name="Prvni")
    search(w, {"q": mark}, name="Druhe")
    later = search(w, {"q": mark}, name="Treti", alert="off")
    copies(new_job(e, title=f"Pomoc {mark}"), 58)
    now = anchor()
    before = len(fake_requests())
    run(now)
    mail = mail_to(w, before)
    for lang in ("cs", "en"):
        assert mail["text"].count(text("alerts.more", lang, n=49)) == 1
        assert text("alerts.more", lang, n=9) not in mail["text"]
    assert "Druhe" not in mail["text"]
    assert rows(f"select cardinality(i.job_ids) from private.email_alert_items i "
                f"join public.saved_searches s on s.id = i.search_id where s.user_id = '{w.id}' "
                "order by s.created_at") == [("59",), ("59",)]
    answered(w, now)
    # Every one of the 59 was in that email, also those past the newest 50.
    _db_scalar(f"update public.saved_searches set alert = 'daily' where id = '{later['id']}'")
    assert digest(now + datetime.timedelta(days=1), w) == []


@pytest.mark.usefixtures("email_env")
def test_the_button_opens_the_only_search_listed():
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    a = search(w, {"q": mark}, name="Prvni")
    search(w, {"q": mark}, name="Druhe")
    new_job(e, title=f"Jedina {mark}")
    before = len(fake_requests())
    run(anchor())
    mail = mail_to(w, before)
    assert "Druhe" not in mail["text"]
    for lang in ("cs", "en"):
        assert f"{text('button', lang)}: {link(a)}" in mail["text"]


def test_stop_link_turns_alerts_off():
    a, b, c = worker(), worker(), worker()
    mine = [search(a, {"q": "a"}), search(a, {"q": "b"})]
    other = search(b, {"q": "a"})
    every = search(c, {"q": "c"})
    token = _db_scalar(f"select private.email_stop_token('{a.id}')")
    assert ok(rpc("email_unsubscribe", {"p_token": token, "p_group": "alerts"})) == {"group": "alerts"}
    alerts = lambda u: [r["alert"] for r in ok(get("saved_searches", u))]
    assert alerts(a) == ["off", "off"] and alerts(b) == ["daily"]
    settings = lambda u: _db_scalar("select coalesce((select applications || messages || account "
                                    f"from public.email_settings where user_id = '{u.id}'), 'none')")
    assert settings(a) == "none"
    token = _db_scalar(f"select private.email_stop_token('{c.id}')")
    assert ok(rpc("email_unsubscribe", {"p_token": token, "p_group": "all"})) == {"group": "all"}
    assert alerts(c) == ["off"] and settings(c) == "offoffoff"
    assert mine and other and every


@pytest.mark.usefixtures("email_env")
def test_deleting_the_account_removes_alert_items():
    w, e = proven(), proven(role="employer", age=None)
    mark = marker()
    search(w, {"q": mark})
    new_job(e, title=f"Pomoc {mark}")
    run(anchor())
    email = alert_emails(w)[0][0]
    assert rows(f"select count(*) from private.email_alert_items where email_id = '{email}'") == [("1",)]
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, w)) == "deleted"
    assert rows(f"select count(*) from private.email_alert_items where email_id = '{email}'") == [("0",)]


def test_alerts_file_applies_twice():
    apply_twice(FILE)
    assert "'alerts'" in _db_scalar("select pg_get_constraintdef(oid) from pg_constraint where conname = 'emails_grp_check'")
