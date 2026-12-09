"""Job schedules: when the work is, and the rules the server keeps for it.

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import datetime
import os
import subprocess
import zoneinfo

import pytest

from test_backend import (employer, worker, new_job, new_job_body, apply, notifications,
                          get, post, patch, ok, _db_scalar)

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
PRAGUE = zoneinfo.ZoneInfo("Europe/Prague")
TODAY = datetime.datetime.now(PRAGUE).date()


def d(n):
    """Prague today + n days, as an ISO date."""
    return (TODAY + datetime.timedelta(days=n)).isoformat()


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
    """The file applies again without error."""
    with open(os.path.join(ROOT, path)) as f:
        r = subprocess.run(["docker", "exec", "-i", "microwork-db", "psql", "-U", "postgres", "-d", "postgres",
                            "-v", "ON_ERROR_STOP=1", "-q"], stdin=f, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr


V1_0_FIELDS = ("title", "description", "category", "location", "payment_type", "payment",
               "duration", "remote", "skills", "status", "min_age")


def v1_0_body(job, **over):
    """What the 1.0 app sends when it saves a job."""
    return {**{k: job[k] for k in V1_0_FIELDS}, **over}


# ----------------------------------------------------------------------------
# columns and their checks
# ----------------------------------------------------------------------------

GOOD = [
    {"schedule_kind": "once", "start_date": d(3)},
    {"schedule_kind": "once", "start_date": d(3), "start_time": "18:00", "end_time": "22:00"},
    {"schedule_kind": "dates", "start_date": d(3), "end_date": d(33)},          # 31 days in all
    {"schedule_kind": "weekly", "weekdays": [6], "start_time": "09:00", "end_time": "13:00"},
    {"schedule_kind": "weekly", "weekdays": [6], "start_date": d(1), "end_date": d(367)},  # 366 apart
    {"schedule_kind": "once", "start_date": d(365), "start_time": "08:00", "end_time": "08:15"},
    {"schedule_kind": "once", "start_date": d(3), "start_time": "06:00", "end_time": "18:00"},  # 12 h, 18+
    {"schedule_kind": "flexible"},
]


@pytest.mark.parametrize("fields", GOOD)
def test_each_kind_saves_with_its_fields(fields):
    job = new_job(employer(), min_age=18, **fields)
    for k, v in fields.items():
        assert job[k] == (v + ":00" if k.endswith("_time") else v)


BAD = [
    {"schedule_kind": "once"},
    {"schedule_kind": "once", "start_date": d(3), "end_date": d(4)},
    {"schedule_kind": "once", "start_date": d(3), "weekdays": [1]},
    {"schedule_kind": "dates", "start_date": d(3)},
    {"schedule_kind": "dates", "start_date": d(3), "end_date": d(3)},
    {"schedule_kind": "dates", "start_date": d(3), "end_date": d(34)},          # 32 days
    {"schedule_kind": "dates", "start_date": d(3), "end_date": d(4),
     "weekdays": [next(w for w in range(1, 8) if w not in (iso_wd(d(3)), iso_wd(d(4))))]},
    {"schedule_kind": "weekly"},
    {"schedule_kind": "weekly", "weekdays": []},
    {"schedule_kind": "weekly", "weekdays": [0]},
    {"schedule_kind": "weekly", "weekdays": [8]},
    {"schedule_kind": "weekly", "weekdays": [6, 6]},
    {"schedule_kind": "weekly", "weekdays": [6], "start_date": d(5), "end_date": d(4)},
    {"schedule_kind": "weekly", "weekdays": [6], "start_date": d(1), "end_date": d(368)},
    {"schedule_kind": "flexible", "start_time": "09:00", "end_time": "10:00"},
    {"schedule_kind": "nightly"},
    {"start_date": d(3)},
    {"weekdays": [6]},
    {"schedule_kind": "once", "start_date": d(3), "start_time": "09:00"},
    {"schedule_kind": "once", "start_date": d(3), "start_time": "09:00", "end_time": "09:14"},
    {"schedule_kind": "once", "start_date": d(3), "start_time": "06:00", "end_time": "18:01"},
    {"schedule_kind": "once", "start_date": d(-1)},
    {"schedule_kind": "once", "start_date": d(366)},
]


@pytest.mark.parametrize("fields", BAD)
def test_a_bad_schedule_is_refused(fields):
    bad(post("jobs", {**new_job_body(), "min_age": 18, **fields}, employer()))


def test_old_dates_are_fine_until_they_change():
    emp = employer()
    job = new_job(emp, schedule_kind="weekly", weekdays=[6], start_date=d(1))
    backdate(job["id"], start_date=d(-30))
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"title": "Venceni psa v sobotu"}, emp, params=q))
    ok(patch("jobs", {"start_date": d(-30), "start_time": None}, emp, params=q))   # same value again
    bad(patch("jobs", {"start_date": d(-29)}, emp, params=q))


JOBS_OLD = ("id:uuid employer_id:uuid title:text description:text category:text location:text payment_type:text "
            "payment:numeric duration:text remote:bool skills:text status:text min_age:int4 hidden:bool "
            "created_at:timestamptz updated_at:timestamptz duration_kind:text experience_level:text")
PUBLIC_JOBS_OLD = ("id:uuid employer_id:uuid employer_name:text employer_avatar_color:text employer_rating:numeric "
                   "employer_review_count:int4 title:text description:text category:text location:text "
                   "payment_type:text payment:numeric duration:text remote:bool skills:text min_age:int4 "
                   "created_at:timestamptz updated_at:timestamptz duration_kind:text experience_level:text "
                   "employer_verification:text employer_company_name:text")
SCHEDULE_COLS = "schedule_kind:text start_date:date end_date:date weekdays:_int2 start_time:time end_time:time"


def test_old_client_shape_and_anon_columns():
    assert columns("jobs") == JOBS_OLD + " " + SCHEDULE_COLS
    assert columns("public_jobs") == PUBLIC_JOBS_OLD + " " + SCHEDULE_COLS
    job = new_job(employer(), schedule_kind="weekly", weekdays=[6], start_time="09:00", end_time="13:00")
    row = ok(get("jobs", params={"select": "*", "id": f"eq.{job['id']}"}))[0]   # anon, select=*
    assert list(row) == [c.split(":")[0] for c in (JOBS_OLD + " " + SCHEDULE_COLS).split()]
    view = ok(get("public_jobs", params={"select": "*", "id": f"eq.{job['id']}"}))[0]
    assert view["weekdays"] == [6] and view["start_time"] == "09:00:00"


def test_the_file_applies_twice():
    apply_twice("supabase/migrations/20261217000000_job_schedules.sql")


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


def test_lowering_min_age_on_a_night_job_is_refused():
    emp = employer()
    job = new_job(emp, min_age=18, **ONCE, start_time="18:00", end_time="23:00")
    q = {"id": f"eq.{job['id']}"}
    bad(patch("jobs", {"min_age": 15}, emp, params=q), "youth_hours", 403)
    bad(patch("jobs", {"min_age": 17, "end_time": "22:30"}, emp, params=q), "youth_hours", 403)
    ok(patch("jobs", {"min_age": 15, "end_time": "22:00"}, emp, params=q))


def test_untouched_schedule_saves_from_old_apps():           # guard
    emp = employer()
    job = new_job(emp, min_age=18, **ONCE, start_time="18:00", end_time="23:00")
    backdate(job["id"], min_age=15)                          # a row from before the rule
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"duration": "4 h"}, emp, params=q))
    ok(patch("jobs", v1_0_body(job, min_age=15), emp, params=q))
