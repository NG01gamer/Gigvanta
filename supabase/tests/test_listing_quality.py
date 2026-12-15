"""Listing quality (20261229000000_listing_quality.sql): a job that opens, and
an edit of an open or closed job's text, schedule or pay, needs a real title
and description, a complete and plausible schedule, and pay of at least the
Czech minimum wage. Drafts save freely; existing jobs keep working until
these change; admins, the service role and SQL are not checked.

The cases in fixtures/listing_quality_cases.json are shared with the website
(tests/web/unit/listingQuality.test.mjs) and the desktop app
(tests/tst_listing_quality.cpp).

The other test files run with the rules off (conftest.py); this one turns
them on for its tests and off again after.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import datetime
import json
import os
import uuid

import pytest

from test_backend import (employer, worker, post, patch, get, ok, rpc, notifications, _svc, _db_scalar)
from test_scheduling import d, today, backdate, v1_0_body, apply_twice
from test_admins import make_admin, edit as admin_edit

HERE = os.path.dirname(os.path.abspath(__file__))
MIGRATION = "supabase/migrations/20261229000000_listing_quality.sql"

with open(os.path.join(HERE, "fixtures", "listing_quality_cases.json"), encoding="utf-8") as f:
    CASES = json.load(f)

GOOD_TITLE = "Garden help in Letná"
GOOD_DESC = next(c["description"] for c in CASES["text_cases"] if c["name"] == "a good English job")


@pytest.fixture(scope="module", autouse=True)
def rules_on():
    _db_scalar("select public.set_listing_rules(true, null)")
    yield
    _db_scalar("select public.set_listing_rules(false, null)")


def lit(v):
    """A SQL literal for the pure functions' arguments."""
    if v is None:
        return "null"
    if isinstance(v, list):
        return "array[" + ",".join(str(int(x)) for x in v) + "]::smallint[]"
    if isinstance(v, (int, float)):
        return repr(v)
    return "'" + str(v).replace("'", "''") + "'"


def sql_hint(expr):
    out = _db_scalar(f"select coalesce({expr}, '-')")
    return None if out == "-" else out


def good_body(**over):
    body = {"title": GOOD_TITLE, "description": GOOD_DESC, "category": "Gardening", "location": "Praha 7",
            "payment_type": "hourly", "payment": 200, "duration": "Saturday morning", "remote": False,
            "skills": "", "min_age": 15, "status": "open",
            "schedule_kind": "once", "start_date": d(5), "start_time": "09:00", "end_time": "12:00"}
    body.update(over)
    return body


STRICT = "return=representation, listing=strict"


def post_strict(body, emp):
    """A new job as the website sends it: refused when it breaks the rules
    (20261229000400_listing_support_checks.sql), instead of saved as a draft."""
    return post("jobs", body, emp, prefer=STRICT)


def refused(r, hint_):
    assert r.status_code == 400, r.text
    assert r.json()["hint"] == hint_, r.text
    return r.json()["message"]


def short_job(emp, **cols):
    """An open job as it was saved before these rules: short text, no schedule."""
    _db_scalar("select public.set_listing_rules(false, null)")
    try:
        body = {"title": "Pes", "description": "Venceni", "category": "Pet sitting", "location": "Praha 10",
                "payment_type": "hourly", "payment": 90, "duration": "2 h", "min_age": 15}
        body.update(cols)
        return ok(post("jobs", body, emp), 201)[0]
    finally:
        _db_scalar("select public.set_listing_rules(true, null)")


# ----------------------------------------------------------------------------
# the shared cases, against the server's own functions
# ----------------------------------------------------------------------------

@pytest.mark.parametrize("case", CASES["text_cases"], ids=lambda c: c["name"])
def test_text_cases(case):
    assert sql_hint(f"private.listing_text_problem({lit(case['title'])}, {lit(case['description'])})") \
        == case["expect"]


@pytest.mark.parametrize("case", CASES["schedule_cases"] + CASES["flexible_schedule_cases"], ids=lambda c: c["name"])
def test_schedule_cases(case):
    j = case["job"]
    args = ", ".join([lit(j.get("schedule_kind")), f"{lit(j.get('start_date'))}::date", f"{lit(j.get('end_date'))}::date",
                      lit(j.get("weekdays")), f"{lit(j.get('start_time'))}::time", f"{lit(j.get('end_time'))}::time",
                      f"{lit(j.get('duration', ''))}::text", str(j.get("min_age", 15)),
                      str(CASES["rules"]["adult_week_hours"])])
    assert sql_hint(f"private.listing_schedule_problem({args})") == case["expect"]


@pytest.mark.parametrize("case", CASES["youth_text_cases"], ids=lambda c: c["text"])
def test_youth_text_cases(case):
    """Night work, shifts over 8 hours and over 40 hours a week written in words or clock times
    ("22:00-06:00", "od 22:00 do 6:00", "22-6"), as the website and the desktop app read them
    (20261229000600_review_followups.sql, private.listing_flexible_youth_problem)."""
    got = _db_scalar(f"select private.listing_flexible_youth_problem({lit(case['text'])})")
    assert got == ("t" if case["expect"] else "f")


def test_reading_a_job_s_words_for_the_youth_hours_is_cheap():
    """private.listing_flexible_youth_problem uses a fixed set of patterns that Postgres compiles once
    per session, and skips the checks whose words aren't there: a job's four texts (title,
    description, skills, schedule details) take under 3 ms together. 400 different descriptions, each
    with numbers, clock times, a span, pay and hours a day (every check runs), average under 1.5 ms
    (13 ms before the patterns were fixed)."""
    ms = float(_db_scalar(
        "do $$ declare t0 timestamptz; n int; begin "
        "perform private.listing_flexible_youth_problem('warm up 2 h'); t0 := clock_timestamp(); "
        "select count(*) filter (where private.listing_flexible_youth_problem(t)) into n from ("
        "  select 'Hledáme brigádníka na výpomoc v kavárně č. ' || g || ', směny po-pá 8:00-14:00, mzda 150 Kč/h, "
        "nástup ihned. Práce s lidmi, příjemný kolektiv, 4 hodiny denně, 2-3 lidi.' as t "
        "  from generate_series(1, 400) g) x; "
        "perform set_config('gigvanta.bench_ms', (extract(epoch from clock_timestamp() - t0) * 1000 / 400)::text, false); "
        "end $$; select current_setting('gigvanta.bench_ms')").splitlines()[-1])
    assert ms < 1.5, f"{ms:.2f} ms a text"


def test_a_hundred_and_one_jobs_for_teens_go_in_with_one_request():
    """101 jobs open to people under 18 in one request (each one's title, description, skills and
    schedule details read for the youth hours, private.jobs_youth_hours) stay far inside the 8 s
    statement timeout of every API request; test_application_limits.py posts its jobs this way."""
    emp = employer()
    body = [good_body(title=f"Garden help in Letná {i}", employer_id=emp.id, skills="rake, 2 h a day",
                      duration=f"About {2 + i % 3} hours, 9:00-12:00") for i in range(101)]
    started = datetime.datetime.now()
    rows = ok(_svc("POST", "jobs", body), 201)
    took = (datetime.datetime.now() - started).total_seconds()
    assert len(rows) == 101
    assert took < 3, f"{took:.1f} s"


@pytest.mark.parametrize("case", CASES["pay_cases"], ids=lambda c: c["name"])
def test_pay_cases(case):
    j = case["job"]
    r = CASES["rules"]
    expr = (f"private.listing_pay_problem({lit(j['payment_type'])}, {j['payment']}, {lit(j.get('schedule_kind'))}, "
            f"{lit(j.get('start_date'))}::date, {lit(j.get('end_date'))}::date, {lit(case['today'])}::date, "
            f"{r['hourly_max']}, {r['fixed_max']}, {lit(j.get('start_time'))}::time, {lit(j.get('end_time'))}::time, "
            f"null::text, {lit(j.get('weekdays'))}::smallint[])")
    assert sql_hint(expr) == case["expect"]


@pytest.mark.parametrize("case", CASES["flexible_pay_cases"], ids=lambda c: c["name"])
def test_flexible_pay_cases(case):
    """20261229000500_review_hold_fixes.sql: a flexible job's fixed pay covers its hours."""
    j = case["job"]
    r = CASES["rules"]
    expr = (f"private.listing_pay_problem({lit(j['payment_type'])}, {j['payment']}, {lit(j.get('schedule_kind'))}, "
            f"null::date, null::date, {lit(case['today'])}::date, {r['hourly_max']}, {r['fixed_max']}, "
            f"null::time, null::time, {lit(j.get('duration'))}::text)")
    assert sql_hint(expr) == case["expect"]


def test_the_rules_are_the_ones_the_apps_know():
    r = CASES["rules"]
    wages = json.loads(_db_scalar("select json_agg(json_build_object('from', valid_from, 'czk', czk) "
                                  "order by valid_from) from private.min_hourly_wage"))
    assert [{"from": w["from"], "czk": float(w["czk"])} for w in wages] == r["min_hourly_wage"]
    row = _db_scalar("select hourly_max::int || ' ' || fixed_max::int || ' ' || adult_week_hours "
                     "from private.listing_rules")
    assert row == f"{r['hourly_max']} {r['fixed_max']} {r['adult_week_hours']}"


# ----------------------------------------------------------------------------
# through the API
# ----------------------------------------------------------------------------

def test_a_good_job_is_published():
    emp = employer()
    job = ok(post("jobs", good_body(), emp), 201)[0]
    assert job["status"] == "open"


@pytest.mark.parametrize("over,hint_,words", [
    ({"title": "Pes"}, "job_title_short", "8 characters"),
    ({"title": "Babysitting"}, "job_title_short", "2 words"),
    ({"description": "Venceni psa ve Strasnicich."}, "job_description_short", "120 letters and digits"),
    ({"description": " ".join(["garden work help leaves"] * 10)}, "job_description_repetitive", "repeats"),
    ({"schedule_kind": None, "start_date": None, "start_time": None, "end_time": None},
     "job_schedule_incomplete", "update the app"),
    ({"start_time": None, "end_time": None}, "job_schedule_incomplete", "start and end times"),
    ({"schedule_kind": "flexible", "start_date": None, "start_time": None, "end_time": None, "duration": "  "},
     "job_schedule_incomplete", "flexible"),
    ({"schedule_kind": "weekly", "weekdays": [1, 2, 3, 4, 5, 6], "start_time": "08:00", "end_time": "17:00",
      "min_age": 18}, "job_schedule_unrealistic", "48 hours"),
    ({"payment": 100}, "job_pay_unrealistic", "minimum wage"),
    ({"payment": 2001}, "job_pay_unrealistic", "2000 Kč"),
    ({"payment_type": "fixed", "payment": 200001}, "job_pay_unrealistic", "200000 Kč"),
])
def test_each_rule_refuses_a_new_job(over, hint_, words):
    emp = employer()
    message = refused(post_strict(good_body(**over), emp), hint_)
    assert words.lower() in message.lower()


def test_what_a_1_0_app_sends_is_refused_with_a_sentence_when_asked():
    emp = employer()
    body = {k: v for k, v in good_body().items()
            if k not in ("schedule_kind", "start_date", "start_time", "end_time")}
    message = refused(post_strict(body, emp), "job_schedule_incomplete")
    assert "gigvanta.eu" in message


@pytest.mark.parametrize("over,words", [
    ({"schedule_kind": None, "start_date": None, "start_time": None, "end_time": None}, "gigvanta.eu"),
    ({"description": "Venceni psa ve Strasnicich."}, "120 letters and digits"),
    ({"payment": 100}, "minimum wage"),
])
def test_an_app_insert_that_breaks_the_rules_is_kept_as_a_draft(over, words):
    """The released apps (1.2, 1.3) delete their copy of a refused new job, so
    the server keeps it as a draft and says in a notice what to fix."""
    emp = employer()
    body = good_body(**over)
    job = ok(post("jobs", body, emp), 201)[0]
    assert job["status"] == "draft"
    assert job["title"] == body["title"] and job["description"] == body["description"]
    notes = [n for n in notifications(emp) if n["kind"] == "listing_quality"]
    assert len(notes) == 1
    n = notes[0]
    assert n["title"] == "Job saved as a draft" and n["link_id"] == job["id"]
    assert words.lower() in n["body"].lower()
    assert body["title"] not in n["body"]
    # Nobody else sees it; fixed and published, it opens.
    assert ok(get("jobs", worker(), params={"id": f"eq.{job['id']}", "select": "id"})) == []
    q = {"id": f"eq.{job['id']}"}
    refused(patch("jobs", {"status": "open"}, emp, params=q), refused_hint(over))
    fixed = ok(patch("jobs", {**good_body(), "status": "open"}, emp, params=q))[0]
    assert fixed["status"] == "open"


def refused_hint(over):
    return ("job_schedule_incomplete" if "schedule_kind" in over
            else "job_description_short" if "description" in over else "job_pay_unrealistic")


def test_a_good_app_insert_gets_no_notice_and_an_edit_is_still_refused():
    emp = employer()
    job = ok(post("jobs", good_body(), emp), 201)[0]
    assert job["status"] == "open"
    assert [n for n in notifications(emp) if n["kind"] == "listing_quality"] == []
    refused(patch("jobs", {"title": "Pes"}, emp, params={"id": f"eq.{job['id']}"}), "job_title_short")


def test_spaces_and_invisible_characters_dont_count():
    emp = employer()
    spaced = "".join(ch + " " * 6 for ch in "abcdefghijklmnopqrst")
    refused(post_strict(good_body(description=spaced), emp), "job_description_short")
    hidden = "".join(w + "\u200b" * 5 for w in ["ab", "cd", "ef", "gh", "ij", "kl", "mn", "op", "qr", "st",
                                                 "uv", "wx", "yz", "ba", "dc", "fe", "hg", "ji", "lk", "nm"])
    refused(post_strict(good_body(description=hidden), emp), "job_description_short")
    refused(post_strict(good_body(title="a" + "\u200b" * 6 + " b"), emp), "job_title_short")


def test_hangul_fillers_and_other_blank_letters_dont_count():
    """20261229000500_review_hold_fixes.sql: 83 visible characters in 12 words, padded with 'words'
    made of Hangul fillers (U+115F, U+1160, and U+3164 / U+FFA0, which fold to U+1160)."""
    emp = employer()
    real = "Raking leaves and sweeping paths in a family garden in Letna on Saturday morning soon."
    for filler in ("\u115f\u1160", "\u3164\u3164", "\uffa0\u115f\u1160", "\u2800\u2800", "\u034f\u180e\u17b4\u2061\u2064"):
        padded = real + " " + " ".join([filler * 3] * 14)
        refused(post_strict(good_body(description=padded), emp), "job_description_short")
    refused(post_strict(good_body(title="Úklid \u3164\u3164\u3164"), emp), "job_title_short")


def test_a_flexible_job_s_fixed_pay_covers_its_hours():
    """20261229000500_review_hold_fixes.sql: 40 hours of work aren't listed for 1 Kč."""
    emp = employer()
    newest = float(_db_scalar("select czk from private.min_hourly_wage order by valid_from desc limit 1"))
    flexible = dict(schedule_kind="flexible", start_date=None, start_time=None, end_time=None,
                    payment_type="fixed", min_age=18)
    message = refused(post_strict(good_body(duration="40 h", payment=1, **flexible), emp), "job_pay_unrealistic")
    least = -(-round(newest * 100) * 40 // 100)
    assert f"{least} Kč" in message and "40 hours of work" in message
    refused(post_strict(good_body(duration="podle domluvy", payment=1, **flexible), emp), "job_pay_unrealistic")
    job = ok(post_strict(good_body(duration="40 h", payment=least, **flexible), emp), 201)[0]
    # An edit to more hours needs the pay to match.
    refused(patch("jobs", {"duration": "45 h"}, emp, params={"id": f"eq.{job['id']}"}), "job_pay_unrealistic")
    # A new job from an app that doesn't know the rule is saved as a draft.
    draft = ok(post("jobs", good_body(duration="40 h", payment=1, **flexible), emp), 201)[0]
    assert draft["status"] == "draft"


def test_jobs_without_an_end_pay_the_newest_rate():
    emp = employer()
    newest = _db_scalar("select czk from private.min_hourly_wage order by valid_from desc limit 1")
    under = float(newest) - 1
    message = refused(post_strict(good_body(schedule_kind="weekly", weekdays=[6], payment=under, min_age=18), emp),
                      "job_pay_unrealistic")
    assert f"{float(newest):.2f} Kč" in message
    refused(post_strict(good_body(schedule_kind="flexible", start_date=None, start_time=None, end_time=None,
                                  duration="About three hours", payment=under), emp), "job_pay_unrealistic")
    ok(post_strict(good_body(schedule_kind="weekly", weekdays=[6], payment=float(newest), min_age=18), emp), 201)


def test_a_fixed_pay_covers_one_shift_at_the_minimum_wage():
    emp = employer()
    body = good_body(payment_type="fixed", payment=1, start_time="08:00", end_time="20:00", min_age=18)
    least = int(_db_scalar(f"select private.listing_fixed_min('once', '{body['start_date']}', null, '08:00', "
                           f"'20:00', private.prague_today())"))
    message = refused(post_strict(body, emp), "job_pay_unrealistic")
    assert f"{least} Kč" in message and "12 hours" in message
    refused(post_strict({**body, "payment": least - 1}, emp), "job_pay_unrealistic")
    ok(post_strict({**body, "payment": least}, emp), 201)
    # A flexible job has no shift: its schedule details name no hours, so one hour
    # (20261229000500_review_hold_fixes.sql).
    flexible = dict(payment_type="fixed", schedule_kind="flexible", start_date=None, start_time=None, end_time=None,
                    duration="About an hour")
    assert "for 1 hour of work" in refused(post_strict(good_body(payment=50, **flexible), emp), "job_pay_unrealistic")
    ok(post_strict(good_body(payment=149, **flexible), emp), 201)


def test_the_minimum_wage_of_the_jobs_day():
    """The rate in force on the job's last known day, named in the refusal."""
    emp = employer()
    day = today() + datetime.timedelta(days=40)
    start = (today() + datetime.timedelta(days=38)).isoformat()
    exists = _db_scalar(f"select count(*) from private.min_hourly_wage where valid_from = '{start}'")
    assert exists == "0"
    _db_scalar(f"insert into private.min_hourly_wage values ('{start}', 400.50)")
    try:
        message = refused(post_strict(good_body(start_date=day.isoformat(), payment=400), emp), "job_pay_unrealistic")
        assert "400.50 Kč" in message
        first = datetime.date.fromisoformat(start)
        assert f"{first.day} {first.strftime('%B')} {first.year}" in message
        ok(post("jobs", good_body(start_date=day.isoformat(), payment=401), emp), 201)
        # A job before that day pays the rate before it.
        ok(post("jobs", good_body(start_date=d(5), payment=200), emp), 201)
        # Every week from before it until after it: the later rate.
        refused(post_strict(good_body(schedule_kind="weekly", weekdays=[6], start_date=d(5),
                                      end_date=day.isoformat(), payment=300), emp), "job_pay_unrealistic")
    finally:
        _db_scalar(f"delete from private.min_hourly_wage where valid_from = '{start}'")


def test_a_draft_saves_freely_and_is_checked_when_published():
    emp = employer()
    draft = ok(post("jobs", good_body(status="draft", description="Kratky popis", schedule_kind=None,
                                      start_date=None, start_time=None, end_time=None, payment=50), emp), 201)[0]
    q = {"id": f"eq.{draft['id']}"}
    ok(patch("jobs", {"title": "Jiny kratky"}, emp, params=q))
    refused(patch("jobs", {"status": "open"}, emp, params=q), "job_description_short")
    ok(patch("jobs", {"description": GOOD_DESC, "title": GOOD_TITLE}, emp, params=q))
    refused(patch("jobs", {"status": "open"}, emp, params=q), "job_schedule_incomplete")
    ok(patch("jobs", {"schedule_kind": "flexible", "duration": "About three hours"}, emp, params=q))
    refused(patch("jobs", {"status": "open"}, emp, params=q), "job_pay_unrealistic")
    assert ok(patch("jobs", {"status": "open", "payment": 180}, emp, params=q))[0]["status"] == "open"


def test_existing_jobs_keep_working_until_their_text_or_schedule_changes():
    emp = employer()
    job = short_job(emp)
    q = {"id": f"eq.{job['id']}"}
    # Other fields, closing and opening again, and the whole row as an app saves it.
    ok(patch("jobs", {"skills": "psi", "min_age": 16}, emp, params=q))
    assert ok(patch("jobs", {"status": "closed"}, emp, params=q))[0]["status"] == "closed"
    assert ok(patch("jobs", {"status": "open"}, emp, params=q))[0]["status"] == "open"
    saved = ok(get("jobs", emp, params=q))[0]
    ok(patch("jobs", v1_0_body(saved), emp, params=q))
    # A changed title, description, schedule or pay meets the rules.
    # The title and the description are checked together.
    refused(patch("jobs", {"description": GOOD_DESC}, emp, params=q), "job_title_short")
    refused(patch("jobs", {"title": GOOD_TITLE, "description": "Venceni psa"}, emp, params=q),
            "job_description_short")
    refused(patch("jobs", {"schedule_kind": "once", "start_date": d(3)}, emp, params=q), "job_schedule_incomplete")
    refused(patch("jobs", {"payment": 95}, emp, params=q), "job_pay_unrealistic")
    # Changing the text alone doesn't ask for a schedule: that is checked when it changes.
    ok(patch("jobs", {"title": GOOD_TITLE, "description": GOOD_DESC}, emp, params=q))
    # A closed job's edit is checked as well.
    ok(patch("jobs", {"status": "closed"}, emp, params=q))
    refused(patch("jobs", {"title": "Pes"}, emp, params=q), "job_title_short")


def test_a_closed_job_from_before_opens_again_as_it_was():
    emp = employer()
    job = short_job(emp, status="closed")
    assert ok(patch("jobs", {"status": "open"}, emp, params={"id": f"eq.{job['id']}"}))[0]["status"] == "open"


def test_admins_the_service_role_and_sql_are_not_checked():
    emp = employer()
    job = ok(post("jobs", good_body(), emp), 201)[0]
    boss = make_admin(worker(age=30))
    ok(admin_edit(boss, job, {"description": "Kratsi text od admina"}))
    assert ok(get("jobs", emp, params={"id": f"eq.{job['id']}"}))[0]["description"] == "Kratsi text od admina"
    body = good_body(description="Kratky", employer_id=emp.id)
    ok(_svc("POST", "jobs", body), 201)


def test_minors_rules_are_unchanged():
    emp = employer()
    r = post("jobs", good_body(start_time="20:00", end_time="23:00"), emp)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text
    r = post("jobs", good_body(start_time="08:00", end_time="17:00"), emp)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text
    # 6 x 7 h = 42 h under 18: still youth_hours (40 h), not the adults' 48.
    r = post("jobs", good_body(schedule_kind="weekly", weekdays=[1, 2, 3, 4, 5, 6], start_time="09:00",
                               end_time="16:00"), emp)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text
    # The schedule's own checks come first.
    r = post("jobs", good_body(start_date=d(-1)), emp)
    assert r.status_code == 400 and r.json()["hint"] == "bad_schedule", r.text


@pytest.mark.parametrize("skills", ["noční směny 22:00-06:00, 12 hodin denně, nonstop", "směny od 22 do 6",
                                    "8-20 každý den"])
def test_a_job_for_people_under_18_can_t_ask_for_night_work_or_long_shifts_in_its_skills(skills):
    """The skills are free text the job page shows (jobDetail.js, under "Skills"): read as the title
    and the description are (private.jobs_youth_hours), on insert and on an edit of the skills."""
    emp = employer()
    r = post("jobs", good_body(skills=skills), emp)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text
    job = ok(post("jobs", good_body(skills="psi, procházky"), emp), 201)[0]
    q = {"id": f"eq.{job['id']}"}
    r = patch("jobs", {"skills": skills}, emp, params=q)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text
    # For adults the skills say what they like.
    ok(post("jobs", good_body(skills=skills, min_age=18), emp), 201)


@pytest.mark.parametrize("words", ["Směny od 22 do 6 hodin.", "Pracuje se 22 až 6.", "Směna 8-20 každý den.",
                                   "Směny 6-18, i o víkendu.", "Začátek ve 23 hodin.", "Práce od 21 do 24."])
def test_spans_of_whole_hours_in_a_description_are_read_for_people_under_18(words):
    emp = employer()
    r = post("jobs", good_body(description=f"{GOOD_DESC} {words}"), emp)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text


WEEK_FROM_DAYS = ["každý den 8 hodin", "7 dní v týdnu po 6 hodinách", "po-ne 7 hodin denně", "6x týdně 8 hodin",
                  "every day 8 hours", "8 hours a day, 7 days a week", "Mon-Sun, 7 hours a day",
                  "6 dní v týdnu, 8 h denně", "8 hodin denně, i o víkendech", "pondělí až neděle 7 hodin"]


@pytest.mark.parametrize("words", WEEK_FROM_DAYS)
def test_a_day_s_hours_times_the_days_over_40_is_refused_for_people_under_18(words):
    """20261229000600_review_followups.sql (private.listing_flexible_youth_problem): a day's length
    times the days in a week, over 40 hours, in a flexible job's schedule details or in its
    description, is refused for people under 18 (youth_hours), whether or not the review is on."""
    emp = employer()
    flexible = dict(schedule_kind="flexible", start_date=None, start_time=None, end_time=None)
    r = post("jobs", good_body(**flexible, duration=words), emp)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text
    r = post("jobs", good_body(description=f"{GOOD_DESC} {words}."), emp)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text
    # The youth rule only: a job for adults may say so in its description.
    ok(post("jobs", good_body(description=f"{GOOD_DESC} {words}.", min_age=18), emp), 201)


def test_clients_cannot_reach_the_rules():
    emp = employer()
    r = rpc("set_listing_rules", {"p_checks_on": False}, emp)
    assert r.status_code in (401, 403, 404), r.text
    assert _db_scalar("select checks_on from private.listing_rules") == "t"
    # Signed-out visitors keep only private.shown_to_anon (test_minor_privacy.py).
    assert _db_scalar("select has_function_privilege('anon', 'private.listing_check(public.jobs, public.jobs)', "
                      "'execute')") == "f"
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_table_privilege('{role}', 'private.listing_rules', 'select') "
                          f"or has_table_privilege('{role}', 'private.min_hourly_wage', 'select')") == "f"


def test_the_file_applies_twice():
    apply_twice(MIGRATION)
    assert _db_scalar("select checks_on from private.listing_rules") == "t"


# ----------------------------------------------------------------------------
# 20261229000600_review_followups.sql
# ----------------------------------------------------------------------------

PADDING_WORDS = "ab cd ef gh ij kl mn op qr st uv wx yz ba dc fe hg ji lk nm"


@pytest.mark.parametrize("pad", ["." * 70, "!" * 70, "\U0001F600" * 70, "a" + "́" * 70],
                         ids=["dots", "exclamation marks", "emoji", "combining marks"])
def test_punctuation_emoji_and_combining_marks_dont_make_up_the_120_characters(pad):
    emp = employer()
    message = refused(post_strict(good_body(description=PADDING_WORDS + " " + pad), emp), "job_description_short")
    assert "120 letters and digits" in message


def test_a_fixed_pay_for_a_run_of_dates_covers_every_shift():
    """Monday to Thursday, 08:00-20:00, for 31 days: about 18 shifts of 12 hours, not one."""
    emp = employer()
    run = {"payment_type": "fixed", "schedule_kind": "dates", "start_date": d(5), "end_date": d(35),
           "weekdays": [1, 2, 3, 4], "start_time": "08:00", "end_time": "20:00", "min_age": 18}
    message = refused(post_strict(good_body(**run, payment=2000), emp), "job_pay_unrealistic")
    days = int(_db_scalar(f"select private.listing_run_days('{d(5)}', '{d(35)}', array[1,2,3,4]::smallint[])"))
    assert 17 <= days <= 18
    assert f"all {days} shifts of 12 hours" in message
    least = int(_db_scalar(f"select private.listing_fixed_min('dates', '{d(5)}', '{d(35)}', '08:00', '20:00', "
                           f"private.prague_today(), null, array[1,2,3,4]::smallint[])"))
    assert least >= days * 12 * 134
    refused(post_strict(good_body(**run, payment=least - 1), emp), "job_pay_unrealistic")
    job = ok(post_strict(good_body(**run, payment=least), emp), 201)[0]
    assert job["status"] == "open"
    # One shift of a day keeps its one-shift minimum.
    once = {"payment_type": "fixed", "schedule_kind": "once", "start_date": d(5), "start_time": "08:00",
            "end_time": "20:00", "min_age": 18}
    assert "one shift of 12 hours" in refused(post_strict(good_body(**once, payment=1000), emp),
                                              "job_pay_unrealistic")


def test_a_flexible_job_for_adults_over_the_week_s_hours_is_unrealistic():
    """20261229000600_review_followups.sql: the hours a flexible job's details start with, over
    adult_week_hours (48), are job_schedule_unrealistic for adults, as times would be."""
    emp = employer()
    flex = {"schedule_kind": "flexible", "start_date": None, "start_time": None, "end_time": None, "min_age": 18}
    assert "48 hours" in refused(post_strict(good_body(**flex, duration="60 h tydne"), emp), "job_schedule_unrealistic")
    assert ok(post_strict(good_body(**flex, duration="48 h tydne"), emp), 201)[0]["status"] == "open"
    # Under 18 it is the youth rule's refusal (jobs_youth_hours), not this one.
    r = post_strict(good_body(**{**flex, "min_age": 15}, duration="60 h tydne"), emp)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text


def test_a_no_break_space_counts_as_a_space_on_the_server():
    """Czech text from Word or Docs puts a no-break space after one-letter words; the website and the
    desktop app count it as a space, and so does the server (private.listing_text_chars)."""
    emp = employer()
    nb = "\u00a0"
    desc = (f"Chceme pomoc na zahradě u{nb}domu v{nb}Krči. Budete hrabat listí a{nb}stříhat keře s{nb}námi. "
            f"Hodí se i{nb}pro studenty bez praxe, nářadí dáme.")
    job = ok(post_strict(good_body(title="Pomoc se zahradou v Krči", description=desc), emp), 201)[0]
    assert job["status"] == "open"
