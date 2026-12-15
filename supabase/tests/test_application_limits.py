"""Applications are rate limited: 30 a day for a new account, 100 a day for
an established one (its profile is at least 24 hours old).

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
from test_backend import (worker, employer, new_job_body, get, post, patch, ok, apply, _svc, _db_scalar)

SERVER_MESSAGE = "You're sending a lot in a short time. Wait a little and it will go through."


def jobs(emp, n):
    """`n` open jobs of one employer, made with the service key: an employer posts at most 10 jobs an
    hour themselves (20261229000600_review_followups.sql, rate limit `job`). In requests of 25 at most,
    so that each stays well inside the 8 s statement timeout: every job's words are read for the
    youth-hours rule (private.jobs_youth_hours)."""
    rows = []
    for start in range(0, n, 25):
        rows += ok(_svc("POST", "jobs", [{**new_job_body(), "title": f"Venceni psa {i}", "employer_id": emp.id}
                                         for i in range(start, min(n, start + 25))]), 201)
    assert len(rows) == n
    return rows


def established(user):
    """Makes the account's profile two days old (its created_at never changes otherwise)."""
    _db_scalar("set session_replication_role = replica; "
               f"update public.profiles set created_at = now() - interval '2 days' where id = '{user.id}'")


def applied(user):
    return int(_db_scalar(f"select count(*) from public.applications where worker_id = '{user.id}'"))


def assert_limited(r):
    assert r.status_code == 429, r.text
    body = r.json()
    assert body["code"] == "PT429"
    assert body["hint"] == "rate_limit"
    assert body["details"] == "application"
    assert body["message"] == SERVER_MESSAGE


def test_a_new_account_can_send_30_applications_a_day():
    w = worker(16)
    open_jobs = jobs(employer(), 32)
    for job in open_jobs[:30]:
        ok(apply(w, job), 201)
    assert_limited(apply(w, open_jobs[30]))
    assert applied(w) == 30
    # Nothing of the refused one reached the employer either.
    assert int(_db_scalar(f"select count(*) from public.notifications where kind = 'application' "
                          f"and link_id = '{open_jobs[30]['id']}'")) == 0
    # Another worker isn't affected.
    ok(apply(worker(17), open_jobs[30]), 201)
    # The operator's reset clears this limit too.
    assert _svc("POST", "rpc/moderation_reset_rate_limits", {"p_user": w.id}).status_code in (200, 204)
    ok(apply(w, open_jobs[30]), 201)


def test_an_established_account_can_send_100_applications_a_day():
    w = worker(20)
    established(w)
    open_jobs = jobs(employer(), 101)
    for job in open_jobs[:100]:
        ok(apply(w, job), 201)
    assert_limited(apply(w, open_jobs[100]))
    assert applied(w) == 100


def test_the_limit_counts_the_last_24_hours():
    w = worker(18)
    open_jobs = jobs(employer(), 31)
    for job in open_jobs[:30]:
        ok(apply(w, job), 201)
    assert_limited(apply(w, open_jobs[30]))
    # Once the earlier ones are more than a day old, they no longer count.
    _db_scalar(f"update private.rate_events set at = at - interval '25 hours' "
               f"where user_id = '{w.id}' and kind = 'application'")
    ok(apply(w, open_jobs[30]), 201)


def test_only_new_applications_from_the_account_count():
    w = worker(19)
    open_jobs = jobs(employer(), 36)
    first = ok(apply(w, open_jobs[0]), 201)[0]
    # Sending one the server already has (a lost answer) isn't counted,
    # nor a second application to the same job (refused as a duplicate).
    r = post("applications", {"id": first["id"], "job_id": open_jobs[0]["id"], "cover_message": "Rad pomuzu"}, w,
             prefer="return=representation,resolution=merge-duplicates")
    assert r.status_code in (200, 201), r.text
    assert apply(w, open_jobs[0]).status_code == 409
    # Withdrawing and applying again reopens the same row, and counts as an
    # application (20261228000300_integrity.sql).
    ok(patch("applications", {"status": "withdrawn"}, w, params={"id": f"eq.{first['id']}"}))
    ok(patch("applications", {"status": "pending", "cover_message": "Znovu"}, w, params={"id": f"eq.{first['id']}"}))
    # Rows written by the server's own roles don't count.
    for job in open_jobs[1:6]:
        ok(_svc("POST", "applications", {"job_id": job["id"], "worker_id": w.id}), 201)
    assert int(_db_scalar(f"select count(*) from private.rate_events "
                          f"where user_id = '{w.id}' and kind = 'application'")) == 2
    for job in open_jobs[6:34]:
        ok(apply(w, job), 201)
    assert_limited(apply(w, open_jobs[34]))


def test_the_limits_are_stored_with_the_others():
    rows = _db_scalar("select per || ',' || new_account || ',' || established from private.rate_limits "
                      "where kind = 'application' order by per")
    assert rows == "1 day,30,100"
    # Clients can't read or change them.
    assert get("rate_limits").status_code in (401, 403, 404)
