"""Job schedules: when the work is, and the rules the server keeps for it.

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import datetime
import os
import subprocess
import zoneinfo

import pytest

from email_kit import reapply_later
from test_backend import (employer, worker, new_job, new_job_body, apply, notifications, set_status,
                          get, post, patch, ok, _db_scalar)

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
PRAGUE = zoneinfo.ZoneInfo("Europe/Prague")


def today():
    """Today in Prague, read afresh each time, so a run that crosses midnight
    compares against the same day the server does."""
    return datetime.datetime.now(PRAGUE).date()


def d(n):
    """Prague today + n days, as an ISO date."""
    return (today() + datetime.timedelta(days=n)).isoformat()


def iso_wd(day):
    return datetime.date.fromisoformat(day).isoweekday()


def bad(r, hint="bad_schedule", status=400):
    assert r.status_code == status, r.text
    assert r.json()["hint"] == hint


def backdate(job_id, **cols):
    """Writes a row as old data would have it: no trigger runs."""
    sets = ", ".join(f"{k} = '{v}'" for k, v in cols.items())
    _db_scalar(f"set session_replication_role = replica; update public.jobs set {sets} where id = '{job_id}'")


def columns(table):
    return _db_scalar("select string_agg(column_name || ':' || udt_name, ' ' order by ordinal_position) "
                      f"from information_schema.columns where table_schema = 'public' and table_name = '{table}'")


def apply_twice(path):
    """The file applies again without error. The files after it are applied
    again too, so the functions they redefine keep their newest bodies."""
    with open(os.path.join(ROOT, path)) as f:
        r = subprocess.run(["docker", "exec", "-i", DB_CONTAINER, "psql", "-U", "postgres", "-d", "postgres",
                            "-v", "ON_ERROR_STOP=1", "-q"], stdin=f, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    reapply_later(path)


V1_0_FIELDS = ("title", "description", "category", "location", "payment_type", "payment",
               "duration", "remote", "skills", "status", "min_age")


def v1_0_body(job, **over):
    """What the 1.0 app sends when it saves a job."""
    return {**{k: job[k] for k in V1_0_FIELDS}, **over}


# ----------------------------------------------------------------------------
# columns and their checks
# ----------------------------------------------------------------------------

# Each case is a function, so its dates are worked out when it runs.
GOOD = [
    lambda: {"schedule_kind": "once", "start_date": d(3)},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "18:00", "end_time": "22:00"},
    lambda: {"schedule_kind": "dates", "start_date": d(3), "end_date": d(33)},          # 31 days in all
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "start_time": "09:00", "end_time": "13:00"},
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "start_date": d(1), "end_date": d(367)},  # 366 apart
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "end_date": d(366)},   # until, from today
    lambda: {"schedule_kind": "once", "start_date": d(365), "start_time": "08:00", "end_time": "08:15"},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "06:00", "end_time": "18:00"},  # 12 h, 18+
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "20:00", "end_time": "00:00"},
    lambda: {"schedule_kind": "flexible"},
]


@pytest.mark.parametrize("case", GOOD)
def test_each_kind_saves_with_its_fields(case):
    fields = case()
    job = new_job(employer(), min_age=18, **fields)
    for k, v in fields.items():
        assert job[k] == (v + ":00" if k.endswith("_time") else v)


def weekday_outside(first, last):
    return next(w for w in range(1, 8) if w not in (iso_wd(first), iso_wd(last)))


BAD = [
    lambda: {"schedule_kind": "once"},
    lambda: {"schedule_kind": "once", "start_date": d(3), "end_date": d(4)},
    lambda: {"schedule_kind": "once", "start_date": d(3), "weekdays": [1]},
    lambda: {"schedule_kind": "dates", "start_date": d(3)},
    lambda: {"schedule_kind": "dates", "start_date": d(3), "end_date": d(3)},
    lambda: {"schedule_kind": "dates", "start_date": d(3), "end_date": d(34)},          # 32 days
    lambda: {"schedule_kind": "dates", "start_date": d(3), "end_date": d(4), "weekdays": [weekday_outside(d(3), d(4))]},
    lambda: {"schedule_kind": "weekly"},
    lambda: {"schedule_kind": "weekly", "weekdays": []},
    lambda: {"schedule_kind": "weekly", "weekdays": [0]},
    lambda: {"schedule_kind": "weekly", "weekdays": [8]},
    lambda: {"schedule_kind": "weekly", "weekdays": [6, 6]},
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "start_date": d(5), "end_date": d(4)},
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "start_date": d(1), "end_date": d(368)},
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "end_date": d(367)},   # until, from today
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "end_date": "9999-12-31"},
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "end_date": "200000-01-01"},
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "end_date": "infinity"},
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "start_date": d(1), "end_date": "infinity"},
    lambda: {"schedule_kind": "weekly", "weekdays": [6], "start_date": "-infinity"},
    lambda: {"schedule_kind": "dates", "start_date": d(3), "end_date": "infinity"},
    lambda: {"schedule_kind": "dates", "start_date": "-infinity", "end_date": d(3)},
    lambda: {"schedule_kind": "once", "start_date": "infinity"},
    lambda: {"schedule_kind": "flexible", "start_time": "09:00", "end_time": "10:00"},
    lambda: {"schedule_kind": "nightly"},
    lambda: {"start_date": d(3)},
    lambda: {"weekdays": [6]},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "09:00"},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "09:00", "end_time": "09:14"},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "06:00", "end_time": "18:01"},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "06:00", "end_time": "14:00:59"},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "09:00:00.5", "end_time": "10:00"},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "20:00", "end_time": "24:00"},
    lambda: {"schedule_kind": "once", "start_date": d(3), "start_time": "24:00", "end_time": "08:00"},
    lambda: {"schedule_kind": "once", "start_date": d(-1)},
    lambda: {"schedule_kind": "once", "start_date": d(366)},
]


@pytest.mark.parametrize("case", BAD)
def test_a_bad_schedule_is_refused(case):
    bad(post("jobs", {**new_job_body(), "min_age": 18, **case()}, employer()))


def test_old_dates_are_fine_until_they_change():
    emp = employer()
    job = new_job(emp, schedule_kind="weekly", weekdays=[6], start_date=d(1))
    backdate(job["id"], start_date=d(-30))
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"title": "Venceni psa v sobotu"}, emp, params=q))
    ok(patch("jobs", {"start_date": d(-30), "start_time": None}, emp, params=q))   # same value again
    bad(patch("jobs", {"start_date": d(-29)}, emp, params=q))


def test_a_new_kind_checks_the_dates_it_keeps():
    emp = employer()
    job = new_job(emp, schedule_kind="weekly", weekdays=[6], start_date=d(1))
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"schedule_kind": "once", "weekdays": None}, emp, params=q))      # still ahead
    ok(patch("jobs", {"schedule_kind": "weekly", "weekdays": [6]}, emp, params=q))
    backdate(job["id"], start_date=d(-30))
    ok(patch("jobs", {"weekdays": [6, 7]}, emp, params=q))                             # same kind: kept
    bad(patch("jobs", {"schedule_kind": "once", "weekdays": None}, emp, params=q))     # a past day
    ok(patch("jobs", {"schedule_kind": "once", "weekdays": None, "start_date": d(2)}, emp, params=q))


def test_a_changed_until_date_is_at_most_a_year_ahead():
    emp = employer()
    job = new_job(emp, schedule_kind="weekly", weekdays=[6])
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"end_date": d(366)}, emp, params=q))
    bad(patch("jobs", {"end_date": d(367)}, emp, params=q))
    bad(patch("jobs", {"end_date": "infinity"}, emp, params=q))


JOBS_OLD = ("id:uuid employer_id:uuid title:text description:text category:text location:text payment_type:text "
            "payment:numeric duration:text remote:bool skills:text status:text min_age:int4 hidden:bool "
            "created_at:timestamptz updated_at:timestamptz duration_kind:text experience_level:text")
PUBLIC_JOBS_OLD = ("id:uuid employer_id:uuid employer_name:text employer_avatar_color:text employer_rating:numeric "
                   "employer_review_count:int4 title:text description:text category:text location:text "
                   "payment_type:text payment:numeric duration:text remote:bool skills:text min_age:int4 "
                   "created_at:timestamptz updated_at:timestamptz duration_kind:text experience_level:text "
                   "employer_verification:text employer_company_name:text")
SCHEDULE_COLS = "schedule_kind:text start_date:date end_date:date weekdays:_int2 start_time:time end_time:time"
# 20261229000100_listing_review.sql. The released apps (1.2, 1.3) read a pulled
# row by their own column list (SyncEngine's RowSpec, row.value(c.remote)), so
# unknown keys in select=* are ignored, as the schedule columns were. public_jobs
# keeps its columns.
REVIEW_COLS = "review_state:text review_reason:text listed_at:timestamptz"


def test_old_client_shape_and_anon_columns():
    assert columns("jobs") == JOBS_OLD + " " + SCHEDULE_COLS + " " + REVIEW_COLS
    assert columns("public_jobs") == PUBLIC_JOBS_OLD + " " + SCHEDULE_COLS
    job = new_job(employer(), schedule_kind="weekly", weekdays=[6], start_time="09:00", end_time="13:00")
    row = ok(get("jobs", params={"select": "*", "id": f"eq.{job['id']}"}))[0]   # anon, select=*
    assert list(row) == [c.split(":")[0] for c in (JOBS_OLD + " " + SCHEDULE_COLS + " " + REVIEW_COLS).split()]
    view = ok(get("public_jobs", params={"select": "*", "id": f"eq.{job['id']}"}))[0]
    assert view["weekdays"] == [6] and view["start_time"] == "09:00:00"


def test_the_file_applies_twice():
    apply_twice("supabase/migrations/20261217000000_job_schedules.sql")


def function_bodies():
    return _db_scalar("select md5(string_agg(pg_get_functiondef(p.oid), '' order by p.oid::regprocedure::text)) "
                      "from pg_proc p join pg_namespace n on n.oid = p.pronamespace "
                      "where n.nspname in ('public', 'private') and p.prokind = 'f'")


def test_running_a_file_again_keeps_the_later_bodies():
    before = function_bodies()
    apply_twice("supabase/migrations/20261217000400_saved_searches.sql")
    assert function_bodies() == before


# ----------------------------------------------------------------------------
# the youth-hours rule
# ----------------------------------------------------------------------------

def youth(min_age=15, **s):
    return {**new_job_body(), "min_age": min_age, **s}


ONCE = {"schedule_kind": "once", "start_date": d(3)}


@pytest.mark.parametrize("t", [("18:00", "22:30"), ("05:30", "09:00"), ("20:00", "02:00"),
                               ("18:00", "00:00"), ("08:00", "17:00")])          # night x4, 9-hour shift
def test_youth_hours_refused_under_18(t):
    bad(post("jobs", youth(**ONCE, start_time=t[0], end_time=t[1]), employer()), "youth_hours", 403)
    assert post("jobs", youth(18, **ONCE, start_time=t[0], end_time=t[1]), employer()).status_code == 201


def test_boundaries_and_midnight():
    for t in (("06:00", "14:00"), ("14:00", "22:00")):
        assert post("jobs", youth(**ONCE, start_time=t[0], end_time=t[1]), employer()).status_code == 201


def test_over_40_hours_in_a_week():   # 6 x 7 h = 42; 5 x 8 h = 40 is fine
    w = {"schedule_kind": "weekly", "start_time": "08:00"}
    bad(post("jobs", youth(**w, weekdays=[1, 2, 3, 4, 5, 6], end_time="15:00"), employer()), "youth_hours", 403)
    assert post("jobs", youth(**w, weekdays=[1, 2, 3, 4, 5], end_time="16:00"), employer()).status_code == 201
    run = {"schedule_kind": "dates", "start_date": d(3), "start_time": "09:00", "end_time": "15:00"}
    bad(post("jobs", youth(**run, end_date=d(12)), employer()), "youth_hours", 403)   # 7 x 6 = 42 in a week
    assert post("jobs", youth(**run, end_date=d(8)), employer()).status_code == 201   # 6 x 6 = 36


def test_a_run_counts_only_its_working_days():
    run = {"schedule_kind": "dates", "start_date": d(3), "end_date": d(23), "start_time": "09:00", "end_time": "15:00"}
    days = sorted({iso_wd(d(n)) for n in range(3, 10)})
    assert post("jobs", youth(**run, weekdays=days[:6]), employer()).status_code == 201     # 6 x 6 = 36
    bad(post("jobs", youth(**run, weekdays=days), employer()), "youth_hours", 403)         # 7 x 6 = 42


def test_youth_message_says_what_to_do():
    r = post("jobs", youth(**ONCE, start_time="20:00", end_time="23:00"), employer())
    assert r.status_code == 403 and "Set the minimum age to 18, or change the times." in r.json()["message"]


FLEX = {"schedule_kind": "flexible"}


@pytest.mark.parametrize("details", ["60 h tydne, nocni smeny 22-06", "41 h", "12 hodin denne", "10 hours a day",
                                     "9 h/den", "smeny po 10 h", "Nocni smeny o vikendu", "Night shifts",
                                     "patek 20:00-23:00", "Sobota 18-24", "45 hodin tydne",
                                     # Dotted clock times, midnight, spans with a unit, per shift, the keyword
                                     # first, in a row, N x M, hours added up, am/pm (20261229000600).
                                     "Večer od 18.00 do 23.30", "od 22.30 do 2.00", "každý den do půlnoci",
                                     "směny 23–4 h", "12 h/směna", "12h směny", "směny po 12h", "denně 12 hodin",
                                     "10 hodin v kuse", "5 × 10 h týdně", "35 h + 15 h přesčasy",
                                     "from 10pm to 2am", "11 PM - 3 AM", "until midnight", "nonstop provoz",
                                     "24/7", "od 22 h", "do 23 h",
                                     # Spans of clock times with minutes, the night or over 8 hours
                                     # (20261229000600, later).
                                     "22:00-06:00", "22:00–6:00", "od 22:00 do 6:00",
                                     "každý den 22:00-6:00, 12 hodin", "Sobota 8:00-20:00", "od 22:00",
                                     "do 5:30", "from 21:00 to 23", "Směna 14:00 - 22:30"])
def test_a_flexible_job_s_details_keep_the_youth_hours(details):
    """20261229000600_review_followups.sql: a flexible job's details are held to the youth limits too
    (40 hours, 8 a day or shift, no night), whatever the listing checks' switch (off here)."""
    bad(post("jobs", youth(**FLEX, duration=details), employer()), "youth_hours", 403)
    assert post("jobs", youth(18, **FLEX, duration=details), employer()).status_code == 201


@pytest.mark.parametrize("details", ["40 h", "8 h denne", "Asi 3 hodiny v sobotu dopoledne", "2-3 hodiny",
                                     "15-20 hodin tydne", "Sobota 9:00-12:00", "Po domluve, smeny po 4 h",
                                     "Pomoc s nakupem a uklidem", "pondělí 15.30–18.00", "od 14 h do 18 h",
                                     "od 1.12. do 23.12., odpoledne", "Každý den 2,5 h", "10 am - 2 pm",
                                     "Hodnocení po práci, 3 hodiny", "2.50 h", "Sobota 18-21 h, 3 hodiny",
                                     "pondělí 14:00–22:00", "od 6:00 do 10:00", "Sobota 8:00-16:00",
                                     "Pro studenty 15-18 let", "do 22:00"])
def test_a_flexible_job_within_the_youth_hours_is_fine(details):
    assert post("jobs", youth(**FLEX, duration=details), employer()).status_code == 201


NIGHT_TEXT = ("Hledáme brigádníky na noční směny ve skladu, každý den od 22:00 do 6:00, směny 12 hodin, i o víkendu. "
              "Vhodné pro studenty od 15 let.")


@pytest.mark.parametrize("fields", [{"title": "Noční směny ve skladu"}, {"description": NIGHT_TEXT},
                                    {"description": "Pomoc ve skladu, 22:00-06:00."},
                                    {"title": "Sklad 8:00-20:00"}], ids=["title", "description", "span", "long"])
def test_a_job_s_title_and_description_keep_the_youth_hours(fields):
    """20261229000600_review_followups.sql: the title and the description of a job for people under 18 are
    read as its schedule details are, on insert and whenever they or the age change."""
    bad(post("jobs", youth(**FLEX, duration="", **fields), employer()), "youth_hours", 403)
    assert post("jobs", youth(18, **FLEX, duration="", **fields), employer()).status_code == 201
    emp = employer()
    job = new_job(emp, **FLEX, duration="", title="Pomoc ve skladu", description="Rovnání zboží odpoledne.")
    q = {"id": f"eq.{job['id']}"}
    bad(patch("jobs", fields, emp, params=q), "youth_hours", 403)
    adult = new_job(emp, min_age=18, **FLEX, duration="", **fields)
    bad(patch("jobs", {"min_age": 15}, emp, params={"id": f"eq.{adult['id']}"}), "youth_hours", 403)


def test_ordinary_titles_and_descriptions_stay_fine_for_under_18s():
    for fields in [{"title": "Venčení psa v sobotu"},
                   {"description": "Pomoc s úklidem zahrady, sobota 9:00-12:00, pro studenty 15-18 let."},
                   {"description": "Doučování matematiky, dvakrát týdně 2 hodiny."}]:
        assert post("jobs", youth(**FLEX, duration="", **fields), employer()).status_code == 201, fields


@pytest.mark.parametrize("kind", ["weekly", "once", "dates"])
def test_every_kind_of_schedule_keeps_its_details_to_the_youth_hours(kind):
    """The website and the desktop app show the details of every kind of schedule, so they are held to
    the youth limits whatever the kind (20261229000600_review_followups.sql)."""
    when = {"weekly": {"schedule_kind": "weekly", "weekdays": [2, 4], "start_time": "16:00", "end_time": "20:00"},
            "once": {**ONCE, "start_time": "16:00", "end_time": "20:00"},
            "dates": {"schedule_kind": "dates", "start_date": d(3), "end_date": d(5), "start_time": "16:00",
                      "end_time": "20:00"}}[kind]
    bad(post("jobs", youth(**when, duration="noční směny 22:00-04:00, 12 hodin denně"), employer()),
        "youth_hours", 403)
    emp = employer()
    job = new_job(emp, **when, duration="Odpoledne, pomoc s úklidem")
    bad(patch("jobs", {"duration": "Večer od 18.00 do 23.30"}, emp, params={"id": f"eq.{job['id']}"}),
        "youth_hours", 403)
    assert post("jobs", youth(18, **when, duration="noční směny 22:00-04:00"), employer()).status_code == 201


def test_a_flexible_job_s_details_can_t_be_changed_past_the_youth_hours():
    emp = employer()
    job = new_job(emp, **FLEX, duration="Asi 3 hodiny")
    q = {"id": f"eq.{job['id']}"}
    bad(patch("jobs", {"duration": "12 hodin denne"}, emp, params=q), "youth_hours", 403)
    adult = new_job(emp, min_age=18, **FLEX, duration="12 hodin denne")
    bad(patch("jobs", {"min_age": 16}, emp, params={"id": f"eq.{adult['id']}"}), "youth_hours", 403)


def test_lowering_min_age_on_a_night_job_is_refused():
    emp = employer()
    job = new_job(emp, min_age=18, **ONCE, start_time="18:00", end_time="23:00")
    q = {"id": f"eq.{job['id']}"}
    bad(patch("jobs", {"min_age": 15}, emp, params=q), "youth_hours", 403)
    bad(patch("jobs", {"min_age": 17, "end_time": "22:30"}, emp, params=q), "youth_hours", 403)
    ok(patch("jobs", {"min_age": 15, "end_time": "22:00"}, emp, params=q))


def started_minor_job(age=16):
    emp, w = employer(), worker(age=age)
    job = new_job(emp, min_age=15, **ONCE, start_time="10:00", end_time="14:00")
    app = ok(apply(w, job))[0]
    ok(set_status(emp, app["id"], "accepted"))
    backdate(job["id"], start_date=d(0))   # work starts on its first day (20261224200000_review_safety.sql)
    ok(set_status(emp, app["id"], "in_progress"))
    return emp, w, job, {"id": f"eq.{job['id']}"}


def test_raising_min_age_does_not_move_a_started_minor_onto_night_work():
    emp, w, job, q = started_minor_job()
    r = patch("jobs", {"min_age": 18, "start_time": "22:00", "end_time": "06:00"}, emp, params=q)
    bad(r, "youth_hours_started", 403)
    assert "under 18" in r.json()["message"]
    bad(patch("jobs", {"min_age": 18, "end_time": "19:00"}, emp, params=q), "youth_hours_started", 403)   # 9 hours
    ok(patch("jobs", {"min_age": 18}, emp, params=q))           # the age alone: their work goes on
    bad(patch("jobs", {"start_time": "21:00", "end_time": "23:00"}, emp, params=q), "youth_hours_started", 403)
    ok(patch("jobs", {"start_time": "12:00", "end_time": "16:00"}, emp, params=q))


def test_night_work_is_fine_once_the_minor_has_finished_or_for_adults():
    emp, w, job, q = started_minor_job()
    app = ok(get("applications", emp, params={"job_id": f"eq.{job['id']}"}))[0]
    ok(set_status(emp, app["id"], "completed"))
    ok(patch("jobs", {"min_age": 18, "start_time": "22:00", "end_time": "06:00"}, emp, params=q))
    emp, w, job, q = started_minor_job(age=25)
    ok(patch("jobs", {"min_age": 18, "start_time": "22:00", "end_time": "06:00"}, emp, params=q))


def test_untouched_schedule_saves_from_old_apps():           # guard
    emp = employer()
    job = new_job(emp, min_age=18, **ONCE, start_time="18:00", end_time="23:00")
    backdate(job["id"], min_age=15)                          # a row from before the rule
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"duration": "4 h"}, emp, params=q))
    ok(patch("jobs", v1_0_body(job, min_age=15), emp, params=q))


# ----------------------------------------------------------------------------
# Prague's calendar, whatever the client's time zone
# ----------------------------------------------------------------------------

def test_prague_today_turns_at_prague_midnight():
    for at, day in (("2026-12-31 22:59:59+00", "2026-12-31"), ("2026-12-31 23:00:00+00", "2027-01-01"),
                    ("2027-06-30 21:59:59+00", "2027-06-30"), ("2027-06-30 22:00:00+00", "2027-07-01"),
                    ("2027-03-27 22:59:59+00", "2027-03-27"), ("2027-03-27 23:00:00+00", "2027-03-28"),
                    ("2027-03-28 21:59:59+00", "2027-03-28"), ("2027-03-28 22:00:00+00", "2027-03-29")):
        for tz in ("UTC", "America/Havana", "Pacific/Kiritimati"):
            got = _db_scalar(f"set timezone = '{tz}'; select private.prague_today('{at}')")
            assert got == day, (at, tz, got)


ZONES = ("UTC", "Europe/Prague", "America/Havana", "Pacific/Kiritimati", "Pacific/Pago_Pago")


@pytest.mark.parametrize("tz", ZONES)
def test_week_minutes_count_whole_days_in_any_time_zone(tz):
    def minutes(args):
        return int(_db_scalar(f"set timezone = '{tz}'; select private.schedule_week_minutes({args})"))
    # Across Prague's change to summer time (2027-03-28): 7 days x 6 h.
    assert minutes("'dates', '2027-03-25', '2027-04-02', null, '09:00', '15:00'") == 2520
    # Havana's clocks jump at midnight on 2027-03-14: still 7 days.
    assert minutes("'dates', '2027-03-14', '2027-03-20', null, '08:00', '14:00'") == 2520
    assert minutes("'dates', '2027-03-14', '2027-03-15', '{1}', '08:00', '14:00'") == 360
    # Prague's change back to winter time (2027-10-31).
    assert minutes("'dates', '2027-10-28', '2027-11-05', '{1,2,3,4,5,6,7}', '09:00', '15:00'") == 2520


def havana_jump():
    """The next day from today on which Havana's midnight doesn't exist (the
    clocks jump from 00:00 to 01:00), by the database's own time zone data,
    which is what the checks run on."""
    got = _db_scalar(
        "select min(d)::date from (select g::date::timestamp d from generate_series(current_date, current_date + 366, interval '1 day') g) s "
        "where ((d + interval '12 hours') - ((d + interval '12 hours') at time zone 'America/Havana' at time zone 'UTC')) "
        "    > ((d - interval '12 hours') - ((d - interval '12 hours') at time zone 'America/Havana' at time zone 'UTC'))")
    assert got, "no clock change in Havana within a year"
    return datetime.date.fromisoformat(got)


def test_a_client_time_zone_does_not_change_the_checks():
    tz = {"Prefer": "return=representation, timezone=America/Havana"}
    first = havana_jump()
    day = lambda n: (first + datetime.timedelta(days=n)).isoformat()
    run = {"schedule_kind": "dates", "start_date": day(0), "end_date": day(6),
           "start_time": "08:00", "end_time": "14:00"}                                  # 7 x 6 h = 42 h
    r = post("jobs", youth(**run), employer(), prefer=None, extra=tz)
    bad(r, "youth_hours", 403)
    pair = {"schedule_kind": "dates", "start_date": day(0), "end_date": day(1), "weekdays": [iso_wd(day(1))]}
    r = post("jobs", youth(**pair), employer(), prefer=None, extra=tz)
    assert r.status_code == 201, r.text


# ----------------------------------------------------------------------------
# ended jobs
# ----------------------------------------------------------------------------

def past_job(status="closed"):
    """A one-day job whose day was the day before yesterday."""
    emp = employer()
    job = new_job(emp, schedule_kind="once", start_date=d(2))
    backdate(job["id"], start_date=d(-2), status=status)
    return emp, ok(get("jobs", emp, params={"id": f"eq.{job['id']}"}))[0]


def test_a_1_0_save_cannot_reopen_an_ended_job():
    emp, job = past_job()
    r = patch("jobs", v1_0_body(job, status="open", title="Jine"), emp, params={"id": f"eq.{job['id']}"})
    bad(r, "job_ended", 403)
    assert r.json()["message"] == ("This job's last day has passed. Change the dates before you open it again.")
    row = ok(get("jobs", emp, params={"id": f"eq.{job['id']}"}))[0]
    assert (row["status"], row["title"]) == ("closed", job["title"])


def test_an_ended_run_or_weekly_job_cannot_be_reopened():
    emp = employer()
    for s in ({"schedule_kind": "dates", "start_date": d(2), "end_date": d(4)},
              {"schedule_kind": "weekly", "weekdays": [6], "start_date": d(2), "end_date": d(30)}):
        job = new_job(emp, **s)
        backdate(job["id"], start_date=d(-30), end_date=d(-1), status="closed")
        bad(patch("jobs", {"status": "open"}, emp, params={"id": f"eq.{job['id']}"}), "job_ended", 403)
    draft = new_job(emp, schedule_kind="once", start_date=d(2), status="draft")
    backdate(draft["id"], start_date=d(-1))
    bad(patch("jobs", {"status": "open"}, emp, params={"id": f"eq.{draft['id']}"}), "job_ended", 403)


def test_moving_the_dates_forward_reopens_it():
    emp, job = past_job()
    r = patch("jobs", {"status": "open", "start_date": d(5)}, emp, params={"id": f"eq.{job['id']}"})
    assert ok(r)[0]["status"] == "open"


def test_a_job_whose_last_day_is_today_reopens():
    emp, job = past_job()
    backdate(job["id"], start_date=d(0))
    assert ok(patch("jobs", {"status": "open"}, emp, params={"id": f"eq.{job['id']}"}))[0]["status"] == "open"


def test_open_past_job_still_saves_before_the_close():   # guard
    emp, job = past_job(status="open")
    ok(patch("jobs", v1_0_body(job, title="Jine"), emp, params={"id": f"eq.{job['id']}"}))
    ok(patch("jobs", {"status": "closed"}, emp, params={"id": f"eq.{job['id']}"}))


def test_jobs_without_an_end_reopen():
    emp = employer()
    plain = new_job(emp)
    weekly = new_job(emp, schedule_kind="weekly", weekdays=[6], start_date=d(2))
    backdate(weekly["id"], start_date=d(-60))
    for job in (plain, weekly):
        q = {"id": f"eq.{job['id']}"}
        ok(patch("jobs", {"status": "closed"}, emp, params=q))
        assert ok(patch("jobs", {"status": "open"}, emp, params=q))[0]["status"] == "open"



# ----------------------------------------------------------------------------
# the nightly close
# ----------------------------------------------------------------------------

def job_notes(user, job_id):
    return [(n["kind"], n["title"], n["body"]) for n in notifications(user) if n["link_id"] == job_id]


def test_the_nightly_close():
    emp = employer(); w = worker(16)
    job = new_job(emp, schedule_kind="once", start_date=d(2))
    ok(apply(w, job), 201); backdate(job["id"], start_date=d(-2))
    assert int(_db_scalar("select private.close_past_jobs()")) >= 1
    assert ok(get("jobs", emp, params={"id": f"eq.{job['id']}"}))[0]["status"] == "closed"
    note = [n for n in notifications(w) if n["link_id"] == job["id"]][-1]
    assert (note["kind"], note["title"]) == ("job_closed", "Job closed")
    assert note["body"] == f'"{job["title"]}" is no longer taking applications. Its last day has passed.'
    assert ok(get("applications", w, params={"job_id": f"eq.{job['id']}"}))[0]["status"] == "pending"
    ended = [n for n in notifications(emp) if n["kind"] == "job_ended"]
    assert [(n["title"], n["body"], n["link_id"]) for n in ended] == [
        ("Job ended", f'"{job["title"]}" has passed its last day and was closed.', job["id"])]
    _db_scalar("select private.close_past_jobs()")
    assert len([n for n in notifications(emp) if n["kind"] == "job_ended"]) == 1
    # The employer can still mark someone who did the work completed.
    app = ok(get("applications", emp, params={"job_id": f"eq.{job['id']}"}))[0]
    assert ok(set_status(emp, app["id"], "completed"))[0]["status"] == "completed"


def test_only_jobs_past_their_last_day_close():
    emp = employer()
    today_job = new_job(emp, schedule_kind="once", start_date=d(2))
    run = new_job(emp, schedule_kind="dates", start_date=d(2), end_date=d(4))
    until = new_job(emp, schedule_kind="weekly", weekdays=[6], start_date=d(2), end_date=d(9))
    plain = new_job(emp)
    flexible = new_job(emp, schedule_kind="flexible")
    backdate(today_job["id"], start_date=d(0))
    backdate(run["id"], start_date=d(-5), end_date=d(-1))
    backdate(until["id"], start_date=d(-30), end_date=d(-1))
    _db_scalar("select private.close_past_jobs()")
    status = {j["id"]: j["status"] for j in ok(get("jobs", emp, params={"employer_id": f"eq.{emp.id}"}))}
    assert [status[j["id"]] for j in (today_job, run, until, plain, flexible)] == [
        "open", "closed", "closed", "open", "open"]


def test_open_ended_weekly_jobs_stay_open():
    emp = employer()
    job = new_job(emp, schedule_kind="weekly", weekdays=[2, 4], start_date=d(2))
    backdate(job["id"], start_date=d(-90))
    _db_scalar("select private.close_past_jobs()")
    assert ok(get("jobs", emp, params={"id": f"eq.{job['id']}"}))[0]["status"] == "open"
    assert not [n for n in notifications(emp) if n["kind"] == "job_ended"]


def test_close_past_jobs_is_not_for_clients():
    r = post("rpc/close_past_jobs", {}, employer())
    assert r.status_code in (401, 403, 404), r.text
    assert _db_scalar("select has_function_privilege('authenticated', 'private.close_past_jobs()', 'execute')") == "f"


def test_closing_by_hand_keeps_the_old_wording():          # guard
    emp = employer(); w = worker()
    job = new_job(emp, title="Uklid", schedule_kind="once", start_date=d(2))
    ok(apply(w, job), 201)
    ok(patch("jobs", {"status": "closed"}, emp, params={"id": f"eq.{job['id']}"}))
    assert job_notes(w, job["id"])[-1] == (
        "job_closed", "Job closed", '"Uklid" is no longer taking applications. The employer can still accept '
        "yours, or you can withdraw it from My applications.")
    assert not [n for n in notifications(emp) if n["kind"] == "job_ended"]


def test_raising_the_age_still_closes_and_cancels():       # guard
    emp = employer(); pending, accepted = worker(16), worker(16)
    job = new_job(emp, title="Sklad", schedule_kind="once", start_date=d(2))
    ok(apply(pending, job), 201)
    a = ok(apply(accepted, job), 201)[0]
    ok(set_status(emp, a["id"], "accepted"))
    ok(patch("jobs", {"min_age": 18}, emp, params={"id": f"eq.{job['id']}"}))
    assert {x["status"] for x in ok(get("applications", emp, params={"job_id": f"eq.{job['id']}"}))} == {"rejected"}
    assert job_notes(pending, job["id"])[-1][1] == "Application closed"
    assert job_notes(accepted, job["id"])[-1][1] == "Place cancelled"


def test_the_job_is_scheduled():                           # the local stack has pg_cron
    assert _db_scalar("select count(*) from cron.job where jobname = 'gigvanta-past-jobs'") == "1"
    assert _db_scalar("select schedule from cron.job where jobname = 'gigvanta-past-jobs'") == "47 2 * * *"
    assert _db_scalar("select command from cron.job where jobname = 'gigvanta-past-jobs'") == (
        "select private.close_past_jobs();")


def test_ended_jobs_file_applies_twice():
    apply_twice("supabase/migrations/20261217000100_ended_jobs.sql")
