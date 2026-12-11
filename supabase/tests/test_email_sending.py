"""Sending notification emails (20261216000100_email_sending.sql).

The database's minute job posts due emails to Resend in one batch and reads
the answer on its next run. Here Resend is the dev stack's fake
(supabase/dev/fake_resend.py), which records each request and answers as a
test tells it.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import json
import re
import subprocess
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone

import pytest

from email_kit import *
from email_kit import PRAGUE, _due_message_to
from test_backend import YEAR
from test_admins import make_admin

import os
DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

pytestmark = pytest.mark.usefixtures("email_env")


def test_pg_cron_and_pg_net_are_installed():
    assert db_scalar("select count(*) from pg_extension where extname in ('pg_cron', 'pg_net')") == "2"


def _post_raw(body):
    rid = db_scalar(f"select net.http_post(url := '{FAKE_IN_STACK}/emails/batch', body := {lit(body)}::jsonb, "
                    "headers := '{\"Content-Type\": \"application/json\"}')")
    deadline = time.time() + 15
    while db_scalar(f"select count(*) from net._http_response where id = {rid}") == "0":
        assert time.time() < deadline
        time.sleep(0.3)
    return rid


def test_fake_resend_records_and_answers_as_told():
    fake_script({"status": 429, "body": {"name": "daily_quota_exceeded"}},
                {"status": 502, "raw": "<html>Bad gateway</html>", "content_type": "text/html"})
    rid = _post_raw('[{"to": ["a@b.cz"]}]')
    assert db_scalar(f"select status_code || ' ' || (content::jsonb->>'name') from net._http_response where id = {rid}") \
        == "429 daily_quota_exceeded"
    assert fake_requests()[-1]["body"] == [{"to": ["a@b.cz"]}]
    rid = _post_raw('[]')
    assert db_scalar(f"select status_code || ' ' || content from net._http_response where id = {rid}") \
        == "502 <html>Bad gateway</html>"


# ----------------------------------------------------------------------------
# the minute run sends one batch
# ----------------------------------------------------------------------------

def _requests_after(before, n=1, timeout=15):
    """The fake's requests once n more than `before` have arrived (pg_net
    posts a moment after the run commits)."""
    deadline = time.time() + timeout
    while True:
        reqs = fake_requests()
        if len(reqs) >= before + n:
            return reqs
        assert time.time() < deadline, f"{len(reqs) - before} of {n} requests arrived"
        time.sleep(0.2)


def test_request_is_json_with_every_header():
    b, now = due_message()
    before = len(fake_requests())
    res = run(now)
    assert res["sent"] == 1 and res["busy"] is False and res["missing"] == []
    req = _requests_after(before)[-1]
    batch = db_scalar(f"select batch_id from private.emails where user_id = '{b.id}'")
    assert req["headers"]["content-type"].startswith("application/json")
    assert req["headers"]["authorization"] == "Bearer re_test_key"
    assert req["headers"]["idempotency-key"] == batch
    assert req["headers"]["x-batch-validation"] == "permissive"
    assert isinstance(req["body"], list) and req["body"][0]["from"] == "Gigvanta <upozorneni@gigvanta.eu>"
    assert req["body"][0]["to"] == [b.email]
    assert "re_test_key" not in db_scalar("select coalesce(string_agg(payload::text, ''), '') from private.email_batches")


def test_the_record_says_what_went_and_covers_every_item():
    b, now = due_message()
    run(now)
    got = rows(f"select e.grp, e.item_count, e.state, e.batch_index, e.created_at = {ts(now)}, "
               f"(select count(*) from private.email_items i where i.email_id = e.id) "
               f"from private.emails e where e.user_id = '{b.id}'")
    assert got == [("messages", "1", "sending", "0", "t", "1")]
    assert db_scalar(f"select b.state || ' ' || b.attempts || ' ' || (b.user_ids = array['{b.id}'::uuid]) "
                     f"from private.email_batches b join private.emails e on e.batch_id = b.id "
                     f"where e.user_id = '{b.id}'") == "waiting 1 true"
    assert all(d["user_id"] != b.id for d in due(now + timedelta(minutes=1)))      # not planned again


def test_one_request_per_run_and_no_message_text_anywhere():
    marker = "marker-" + uuid.uuid4().hex
    a, b = proven(), proven(); send_message(a, b, marker)
    now = anchor(); age_all(b, now - timedelta(minutes=20))
    before = len(fake_requests()); run(now); run(now)
    _requests_after(before); time.sleep(1)
    assert len(fake_requests()) == before + 1
    assert marker not in json.dumps(fake_requests())


def test_nothing_due_sends_no_request():
    before = len(fake_requests())
    assert run(anchor())["sent"] == 0
    assert len(fake_requests()) == before


def test_subjects_hold_no_name_or_title():
    mark = uuid.uuid4().hex[:10]
    e = proven(role="employer", age=None, name=f"Jana Unikat-{mark}")
    w = proven(age=30, name=f"Petr Unikat-{mark}")
    job = new_job(e, title=f"Titul-{mark}")
    ok(apply(w, job)); ok(set_status(e, app_id(w, job), "accepted"))
    send_message(e, w, "Dobrý den")
    now = anchor()
    age_all(e, now - timedelta(minutes=20)); age_all(w, now - timedelta(minutes=20))
    before = len(fake_requests())
    assert run(now)["sent"] == 3
    body = _requests_after(before)[-1]["body"]
    mine = [m for m in body if m["to"][0] in (e.email, w.email)]
    assert len(mine) == 3
    assert all(mark not in m["subject"] and "Unikat" not in m["subject"] and "Titul" not in m["subject"]
               for m in mine)
    assert any(f"Titul-{mark}" in m["html"] for m in mine)                # the markers do reach the body
    assert any(f"Jana Unikat-{mark}" in m["html"] for m in mine)


def test_a_birth_year_corrected_to_under_18_gets_no_name_and_the_safety_line():
    mark = uuid.uuid4().hex[:10]
    w = proven(age=25)
    ok(patch("private_details", {"birth_year": YEAR - 17}, w, params={"user_id": f"eq.{w.id}"}))   # now 16
    e = proven(role="employer", age=None, name=f"Jana Unikat-{mark}")
    job = new_job(e)
    ok(apply(w, job))
    send_message(e, w, "Dobrý den", job=job)
    now = anchor()
    age_all(w, now - timedelta(minutes=20))
    before = len(fake_requests())
    run(now)
    mine = [m for m in _requests_after(before)[-1]["body"] if m["to"] == [w.email]]
    assert len(mine) == 1
    assert mark not in json.dumps(mine[0], ensure_ascii=False)
    texts = json.loads(db_scalar("select private.email_texts()"))
    for lang in ("cs", "en"):
        assert texts["safety"][lang] in mine[0]["text"]


def test_a_job_an_admin_deleted_is_emailed_to_its_applicants_by_day_only():
    # As the employer's own delete: the applications group, no job title, no
    # names, no reason, and nothing at night.
    mark = uuid.uuid4().hex[:10]
    e = proven(role="employer", age=None, name=f"Jana Unikat-{mark}")
    adult, teen = proven(age=30), proven(age=16)
    job = new_job(e, title=f"Titul-{mark}")
    ok(apply(adult, job)); ok(apply(teen, job))
    boss = make_admin(proven(age=40, name=f"Ota Unikat-{mark}"))
    r = rpc("admin_delete_job", {"p_job": job["id"], "p_reason": f"Duvod-{mark}"}, boss)
    assert r.status_code in (200, 204), r.text
    night = anchor(hour=22)
    for w in (adult, teen):
        age_all(w, night - timedelta(minutes=20))
    before = len(fake_requests())
    assert run(night)["sent"] == 0
    day = night + timedelta(hours=12)
    assert 7 <= day.astimezone(PRAGUE).hour <= 20
    run(day)
    mine = {m["to"][0]: m for m in _requests_after(before)[-1]["body"] if m["to"][0] in (adult.email, teen.email)}
    assert set(mine) == {adult.email, teen.email}
    for m in mine.values():
        assert m["subject"] == "Vaše přihláška byla uzavřena / Your application was closed"
        assert "A job you applied for was removed by Gigvanta's moderators, so your application was closed." in m["text"]
        assert ("Nabídku, na kterou jste se přihlásili, odstranila moderace Gigvanty, a tak byla vaše přihláška "
                "uzavřena.") in m["text"]
        assert mark not in json.dumps(m, ensure_ascii=False)


def test_a_moderator_s_removals_reach_an_under_18_by_day_only_and_never_their_text():
    # The account group, as "Job hidden after reports" and a limit: nothing
    # at night, then one email by day with both lines and no post or comment
    # text, no reason and nobody's name.
    mark = uuid.uuid4().hex[:10]
    teen = proven(age=16, name=f"Tereza Unikat-{mark}")
    poster = proven(age=30, name=f"Petr Unikat-{mark}")
    boss = make_admin(proven(age=40, name=f"Ota Unikat-{mark}"))
    own = ok(post("posts", {"body": f"Prispevek-{mark}"}, teen), 201)[0]
    theirs = ok(post("posts", {"body": "Kdo pujde na brigadu?"}, poster), 201)[0]
    c = ok(post("post_comments", {"post_id": theirs["id"], "body": f"Komentar-{mark}"}, teen), 201)[0]
    for fn, arg, target in (("admin_delete_post", "p_post", own), ("admin_delete_comment", "p_comment", c)):
        r = rpc(fn, {arg: target["id"], "p_reason": f"Duvod-{mark}"}, boss)
        assert r.status_code in (200, 204), r.text
    night = anchor(hour=22)
    age_all(teen, night - timedelta(minutes=20))
    assert [x["grp"] for x in cands(teen, night)] == ["account", "account"]
    before = len(fake_requests())
    assert run(night)["sent"] == 0
    assert run(night + timedelta(hours=8, minutes=50))["sent"] == 0           # 06:50: still quiet hours
    assert db_scalar(f"select count(*) from private.emails where user_id = '{teen.id}'") == "0"
    day = night + timedelta(hours=12)
    assert 7 <= day.astimezone(PRAGUE).hour <= 20
    run(day)
    mine = [m for m in _requests_after(before)[-1]["body"] if m["to"] == [teen.email]]
    assert len(mine) == 1
    m = mine[0]
    assert m["subject"] == "K vašemu účtu na Gigvantě / About your Gigvanta account"
    assert "- A Gigvanta moderator removed one of your posts." in m["text"]
    assert "- Moderace Gigvanty odstranila jeden z vašich komentářů." in m["text"]
    assert "&g=account" in m["headers"]["List-Unsubscribe"]
    raw = json.dumps(m, ensure_ascii=False)
    for secret in (mark, "brigadu", "Tereza", "Petr", "Ota", "Duvod", "Reason"):
        assert secret not in raw, secret


def test_a_moderator_s_notice_follows_the_your_account_setting():
    mark = uuid.uuid4().hex[:10]
    e = proven(role="employer", age=None, name=f"Jana Unikat-{mark}")
    boss = make_admin(proven(age=40, name=f"Ota Unikat-{mark}"))
    job = new_job(e, title=f"Titul-{mark}")
    ok(post("email_settings", {"account": "off"}, e, params={"on_conflict": "user_id"},
            prefer="resolution=merge-duplicates"))
    r = rpc("admin_delete_job", {"p_job": job["id"], "p_reason": f"Duvod-{mark}"}, boss)
    assert r.status_code in (200, 204), r.text
    now = anchor()
    age_all(e, now - timedelta(minutes=20))
    assert cands(e, now) == []
    assert run(now)["sent"] == 0
    assert db_scalar(f"select count(*) from private.emails where user_id = '{e.id}'") == "0"
    # Back on: the same notice goes, as its own email.
    ok(post("email_settings", {"account": "on"}, e, params={"on_conflict": "user_id"},
            prefer="resolution=merge-duplicates"))
    assert [x["grp"] for x in cands(e, now)] == ["account"]
    before = len(fake_requests())
    run(now + timedelta(minutes=1))
    mine = [m for m in _requests_after(before)[-1]["body"] if m["to"] == [e.email]]
    assert len(mine) == 1
    m = mine[0]
    assert m["subject"] == "Moderace Gigvanty odstranila vaši nabídku / A Gigvanta moderator removed your job"
    assert "A Gigvanta moderator removed one of your jobs." in m["text"]
    assert 'href="https://gigvanta.eu/#/my-jobs"' in m["html"]
    assert mark not in json.dumps(m, ensure_ascii=False)
    # And the stop link turns the same group off.
    tok = db_scalar(f"select private.email_stop_token('{e.id}')")
    assert f"#/email-off?t={tok}&g=account" in m["text"]


def test_priority_and_quota_limit_the_batch():
    now = anchor()
    worker_user = proven()
    due_account_note(worker_user, now - timedelta(minutes=10))
    e = proven(role="employer", age=None)
    due_application_note(e, now - timedelta(minutes=40))
    m = proven()
    send_message(proven(), m, "Dobrý den"); age_all(m, now - timedelta(minutes=30))
    set_config(daily_limit=10_000_000, monthly_limit=None)
    left = int(db_scalar(f"select private.email_quota_left({ts(now)})"))
    set_config(daily_limit=10_000_000 - left + 2)
    before = len(fake_requests())
    assert run(now)["sent"] == 2
    body = _requests_after(before)[-1]["body"]
    assert [x["to"][0] for x in body] == [worker_user.email, m.email]


def test_quota_used_up_sends_no_request():
    b, now = due_message()
    set_config(daily_limit=0)
    before = len(fake_requests())
    assert run(now)["sent"] == 0 and len(fake_requests()) == before
    assert any(d["user_id"] == b.id for d in due(now))                   # still waiting


@pytest.mark.parametrize("piece,expect", [("sending", "sending is off"), ("key", "Vault secret gigvanta_resend_key is missing"),
                                          ("reason", "paused (key)"), ("until", "paused until")])
def test_missing_pieces_send_nothing_and_say_why(piece, expect):
    b, now = due_message()
    break_piece(piece)
    before = len(fake_requests())
    out, err = db_with_notices(f"select private.email_run({ts(now)})")
    assert expect in " ".join(json.loads(out)["missing"]) and expect in err and len(fake_requests()) == before


def _wait_for(tx, timeout=20):
    deadline = time.time() + timeout
    while not tx.finished():
        if time.time() > deadline:
            raise AssertionError(tx.rollback())
        time.sleep(0.05)


def test_two_runs_at_once_send_one_request():
    b, now = due_message()
    first = PgTx(); first.run(f"select private.email_run({ts(now)});")
    _wait_for(first)                                  # holds the lock, not yet committed
    second_out, err = db_with_notices(f"select private.email_run({ts(now)})")
    assert json.loads(second_out) == {"busy": True} and "another run is still going" in err
    before = len(fake_requests())
    first.commit(); _requests_after(before); time.sleep(1)
    assert sum(1 for r in fake_requests() if any(e["to"] == [b.email] for e in r["body"] or [])) == 1


# ----------------------------------------------------------------------------
# collecting Resend's answers
# ----------------------------------------------------------------------------

def _sent_batch(n=3, script=None):
    """n due recipients, one run that posts their batch, and the answer in;
    returns (recipients, batch id, the run's time)."""
    if script: fake_script(script)
    users, now = due_messages(n)
    run(now)
    batch = db_scalar(f"select batch_id from private.emails where user_id = '{users[0].id}'")
    wait_response(batch)
    return users, batch, now


def _states(batch):
    return db_scalar(f"select string_agg(state || ':' || coalesce(error, ''), ',' order by batch_index) "
                     f"from private.emails where batch_id = '{batch}'")


def _batch(batch):
    return db_scalar(f"select state || ' ' || (payload is null) from private.email_batches where id = '{batch}'")


def test_200_mix_maps_ids_and_errors_by_index():
    users, batch, now = _sent_batch(3, {"status": 200, "fail_indexes": [1]})
    assert run(now + timedelta(minutes=1))["collected"] == 1
    got = rows(f"select batch_index, state, resend_id, error, sent_at = {ts(now)} from private.emails "
               f"where batch_id = '{batch}' order by batch_index")
    assert [r[1:] for r in got] == [("sent", "fake-0", "", "t"), ("failed", "", "refused", ""),
                                    ("sent", "fake-2", "", "t")]
    assert _batch(batch) == "answered true"


def test_200_without_errors_or_without_data():
    users, batch, now = _sent_batch(2, {"status": 200, "body": {"data": [{"id": "r-0"}, {"id": "r-1"}]}})
    run(now + timedelta(minutes=1))
    assert db_scalar(f"select string_agg(state || ':' || resend_id, ',' order by batch_index) from private.emails "
                     f"where batch_id = '{batch}'") == "sent:r-0,sent:r-1"
    users, batch, now = _sent_batch(1, {"status": 200, "body": {"ok": True}})
    run(now + timedelta(minutes=1))
    assert db_scalar(f"select state || ' ' || error from private.emails where batch_id = '{batch}'") == "sent bad_answer"
    assert _batch(batch) == "answered true"


def test_200_with_fewer_ids_than_emails_leaves_the_rest_without_one():
    users, batch, now = _sent_batch(2, {"status": 200, "body": {"data": [{"id": "r-0"}], "errors": None}})
    run(now + timedelta(minutes=1))
    assert db_scalar(f"select string_agg(state || ':' || coalesce(resend_id, '-'), ',' order by batch_index) "
                     f"from private.emails where batch_id = '{batch}'") == "sent:r-0,sent:-"


def test_422_fails_all():
    users, batch, now = _sent_batch(3, {"status": 422, "body": {"name": "validation_error"}})
    run(now + timedelta(minutes=1))
    assert _states(batch) == "failed:http_422,failed:http_422,failed:http_422"
    assert _batch(batch) == "answered true"
    assert all(d["user_id"] not in [u.id for u in users] for d in due(now + timedelta(minutes=1)))   # not again


def test_409_is_retried():
    users, batch, now = _sent_batch(1, {"status": 409, "body": {"name": "concurrent_idempotent_requests"}})
    t = now + timedelta(minutes=1)
    run(t)
    assert db_scalar(f"select state || ' ' || (next_try_at = {ts(t + timedelta(minutes=1))}) || ' ' || "
                     f"(payload is not null) from private.email_batches where id = '{batch}'") == "retry true true"
    assert _states(batch) == "sending:"


@pytest.mark.parametrize("name,hours", [("daily_quota_exceeded", 1), ("monthly_quota_exceeded", 24)])
def test_quota_429_puts_the_notifications_back_and_pauses(name, hours):
    users, batch, now = _sent_batch(1, {"status": 429, "body": {"name": name}})
    t = now + timedelta(minutes=1)
    run(t)
    assert db_scalar(f"select count(*) from private.emails where batch_id = '{batch}'") == "0"
    assert db_scalar(f"select paused_until = {ts(t + timedelta(hours=hours))} from private.email_config") == "t"
    assert _batch(batch) == "answered true"
    assert any(d["user_id"] == users[0].id for d in due(t))              # planned again once unpaused


def test_retries_with_the_same_key_and_payload_then_fails():
    fake_script(*[{"status": 500, "body": {}}] * 5)
    users, batch, now = _sent_batch(1)
    t = now
    for delay in (1, 5, 15, 60):
        t += timedelta(minutes=1); run(t)
        assert db_scalar(f"select next_try_at = {ts(t + timedelta(minutes=delay))} from private.email_batches "
                         f"where id = '{batch}'") == "t"
        run(t + timedelta(minutes=delay) - timedelta(seconds=1))         # not yet
        t += timedelta(minutes=delay); run(t); wait_response(batch)
    run(t + timedelta(minutes=1))
    reqs = [r for r in fake_requests() if r["headers"]["idempotency-key"] == batch]
    assert len(reqs) == 5 and all(r["raw"] == reqs[0]["raw"] for r in reqs)
    assert _batch(batch) == "failed true"
    assert db_scalar(f"select error from private.emails where batch_id = '{batch}'") == "http_500"


def test_other_429_is_retried():
    users, batch, now = _sent_batch(1, {"status": 429, "body": {"name": "rate_limit_exceeded"}})
    run(now + timedelta(minutes=1))
    assert db_scalar(f"select state from private.email_batches where id = '{batch}'") == "retry"


def test_time_out_and_no_answer_are_retried():
    users, batch, now = _sent_batch(1, {"status": 200, "delay": 5})        # request_timeout_ms is 3000
    run(now + timedelta(minutes=1))
    assert db_scalar(f"select state from private.email_batches where id = '{batch}'") == "retry"
    users, batch, now = _sent_batch(1)
    db_scalar(f"update private.email_batches set net_request_id = -1 where id = '{batch}'")
    run(now + timedelta(minutes=9, seconds=59))
    assert db_scalar(f"select state from private.email_batches where id = '{batch}'") == "waiting"
    run(now + timedelta(minutes=10))
    assert db_scalar(f"select state from private.email_batches where id = '{batch}'") == "retry"


@pytest.mark.parametrize("status", [401, 403])
def test_401_pauses_with_reason_key(status):
    users, batch, now = _sent_batch(1, {"status": status, "body": {"name": "restricted_api_key"}})
    out, err = db_with_notices(f"select private.email_run({ts(now + timedelta(minutes=1))})")
    assert f"Emails paused: Resend refused the key (HTTP {status})." in err
    assert db_scalar(f"select count(*) from private.emails where batch_id = '{batch}'") == "0"
    assert db_scalar("select paused_reason from private.email_config") == "key"
    assert "paused (key)" in " ".join(run(now + timedelta(minutes=2))["missing"])


def test_deleted_account_in_an_unanswered_batch_clears_the_payload():
    users, batch, now = _sent_batch(2)
    db_scalar(f"update private.email_batches set net_request_id = -1 where id = '{batch}'")     # no answer yet
    ok(rpc("delete_my_account", {"p_password": PASSWORD}, users[0]))
    run(now + timedelta(minutes=1))
    assert _batch(batch) == "failed true"
    assert db_scalar(f"select state || ' ' || error from private.emails where batch_id = '{batch}'") == "failed account_deleted"


def _counted(now):
    return int(db_scalar(f"select sent from private.email_counts({ts(now)}, interval '24 hours')"))


def test_an_answer_already_in_keeps_its_emails_when_an_account_goes():
    users, batch, now = _sent_batch(2)                                 # Resend's 200 is already in
    first = db_scalar(f"select user_id from private.emails where batch_id = '{batch}' and batch_index = 0")
    gone = next(u for u in users if u.id == first)
    t = now + timedelta(minutes=1)
    before = _counted(t)
    ok(rpc("delete_my_account", {"p_password": PASSWORD}, gone))       # its email row goes with it
    run(t)
    assert db_scalar(f"select batch_index || ' ' || state || ' ' || resend_id || ' ' || coalesce(error, '-') "
                     f"from private.emails where batch_id = '{batch}'") == "1 sent fake-1 -"
    assert _batch(batch) == "answered true"
    assert _counted(t) == before - 1


def test_any_2xx_answer_reads_as_200():
    users, batch, now = _sent_batch(2, {"status": 202, "body": {"data": [{"id": "r-0"}, {"id": "r-1"}]}})
    run(now + timedelta(minutes=1))
    assert db_scalar(f"select string_agg(state || ':' || resend_id, ',' order by batch_index) from private.emails "
                     f"where batch_id = '{batch}'") == "sent:r-0,sent:r-1"
    assert _batch(batch) == "answered true"


def test_a_retry_never_goes_to_a_deleted_account():
    fake_script({"status": 500, "body": {}})
    users, batch, now = _sent_batch(2)
    run(now + timedelta(minutes=1))                                  # sees the 500: retry after 1 minute
    ok(rpc("delete_my_account", {"p_password": PASSWORD}, users[0]))
    before = len(fake_requests())
    run(now + timedelta(minutes=3))
    assert len(fake_requests()) == before
    assert _batch(batch) == "failed true"


# ----------------------------------------------------------------------------
# one bad answer or email never stops the run; retries obey the switch
# ----------------------------------------------------------------------------

def test_an_answer_that_is_not_json_does_not_stop_the_run():
    fake_script({"status": 502, "raw": "<html>Bad gateway</html>", "content_type": "text/html"},
                {"status": 200, "raw": "<html>OK</html>", "content_type": "text/html"})
    users, batch, now = _sent_batch(1)
    later, t2 = due_message()                                  # due when the 502 is read
    before = len(fake_requests())
    out = run(now + timedelta(minutes=1))
    assert db_scalar(f"select state from private.email_batches where id = '{batch}'") == "retry"
    assert out["sent"] == 1 and any(e["to"] == [later.email] for e in _requests_after(before)[-1]["body"])
    b2 = db_scalar(f"select batch_id from private.emails where user_id = '{later.id}'")
    wait_response(b2); run(now + timedelta(minutes=2))
    assert db_scalar(f"select state || ' ' || error from private.emails where batch_id = '{b2}'") == "sent bad_answer"


def test_text_that_is_not_json_reads_as_nothing():
    assert db_scalar("select private.email_json('<html>') is null and private.email_json(null) is null "
                     "and private.email_json('{\"a\": 1}') = '{\"a\": 1}'::jsonb") == "t"


def test_one_email_that_cannot_be_written_does_not_stop_the_others():
    (bad, good), now = due_messages(2)
    tx = PgTx()
    tx.run("alter function private.email_compose(text, text, text, jsonb, boolean, uuid) rename to email_compose_real;")
    tx.run(f"""create function private.email_compose(p_to text, p_grp text, p_role text, p_items jsonb, p_minor boolean,
               p_user uuid) returns jsonb language plpgsql set search_path = '' as $f$ begin
               if p_to = {lit(bad.email)} then raise exception 'boom'; end if;
               return private.email_compose_real(p_to, p_grp, p_role, p_items, p_minor, p_user); end $f$;""")
    tx.run(f"select private.email_run({ts(now)});")
    tx.run(f"select string_agg(user_id || ':' || state || ':' || coalesce(error, ''), ',') from private.emails "
           f"where user_id in ('{bad.id}', '{good.id}');")
    tx.run(f"select jsonb_array_length(b.payload) || ' ' || (b.user_ids = array['{good.id}'::uuid]) "
           f"from private.email_batches b join private.emails e on e.batch_id = b.id where e.user_id = '{good.id}';")
    tx.run(f"select count(*) from private.email_due({ts(now + timedelta(minutes=1))}) d where d.user_id = '{bad.id}';")
    _wait_for(tx)
    out = tx.rollback()
    assert f"{bad.id}:failed:compose" in out and f"{good.id}:sending:" in out, out
    assert "Email for one group not written (P0001)." in out and "boom" not in out
    assert "\n1 true\n" in f"\n{out}\n" and "\n0\n" in f"\n{out}\n", out


def test_an_email_too_big_for_a_request_is_never_posted():
    (big, good), now = due_messages(2)
    tx = PgTx()
    tx.run("alter function private.email_compose(text, text, text, jsonb, boolean, uuid) rename to email_compose_real;")
    tx.run(f"""create function private.email_compose(p_to text, p_grp text, p_role text, p_items jsonb, p_minor boolean,
               p_user uuid) returns jsonb language plpgsql set search_path = '' as $f$ begin
               return private.email_compose_real(p_to, p_grp, p_role, p_items, p_minor, p_user)
                      || case when p_to = {lit(big.email)} then jsonb_build_object('pad', repeat('x', 60000))
                              else '{{}}' end; end $f$;""")
    tx.run(f"select private.email_run({ts(now)});")
    tx.run(f"select string_agg(user_id || ':' || state || ':' || coalesce(error, ''), ',') from private.emails "
           f"where user_id in ('{big.id}', '{good.id}');")
    tx.run(f"select jsonb_array_length(b.payload) || ' ' || (b.user_ids = array['{good.id}'::uuid]) "
           f"from private.email_batches b join private.emails e on e.batch_id = b.id where e.user_id = '{good.id}';")
    _wait_for(tx)
    out = tx.rollback()
    assert f"{big.id}:failed:compose" in out and f"{good.id}:sending:" in out, out
    assert "\n1 true\n" in f"\n{out}\n", out


def test_one_batch_that_cannot_be_read_does_not_stop_the_run():
    users, batch, now = _sent_batch(1)
    db_scalar(f"update private.email_batches set net_request_id = -2 where id = '{batch}'")   # no answer
    db_scalar("create or replace function private.email_test_fail() returns trigger language plpgsql as "
              "$f$ begin raise exception 'boom'; end $f$")
    db_scalar("create trigger email_test_fail before update on private.email_batches for each row "
              f"when (old.id = '{batch}' and new.state is distinct from 'failed') execute function private.email_test_fail()")
    try:
        later, _ = due_message()
        out, err = db_with_notices(f"select private.email_run({ts(now + timedelta(minutes=11))})")
    finally:
        db_scalar("drop trigger email_test_fail on private.email_batches; drop function private.email_test_fail()")
    assert json.loads(out)["sent"] == 1
    assert f"Email batch {batch} not read" in err and "boom" not in err
    assert _batch(batch) == "failed true" and _states(batch) == "failed:internal"


def test_switching_off_stops_retries():
    fake_script({"status": 500, "body": {}})
    users, batch, now = _sent_batch(1)
    run(now + timedelta(minutes=1))                            # 500: retry in 1 minute
    db_scalar("select private.email_switch(false)")
    before = len(fake_requests())
    run(now + timedelta(minutes=3))
    time.sleep(1)
    assert len(fake_requests()) == before
    db_scalar("update private.email_config set sending = true, paused_reason = 'key'")
    run(now + timedelta(minutes=4))
    time.sleep(1)
    assert len(fake_requests()) == before                      # paused for the key
    db_scalar("select private.email_switch(true)")
    run(now + timedelta(minutes=5))
    _requests_after(before)
    assert db_scalar(f"select state || ' ' || attempts from private.email_batches where id = '{batch}'") == "waiting 2"


def test_a_retry_not_sent_within_6_hours_is_given_up():
    fake_script({"status": 500, "body": {}})
    users, batch, now = _sent_batch(1)
    run(now + timedelta(minutes=1))                            # 500: retry in 1 minute
    set_config(sending=False)
    run(now + timedelta(hours=6))
    assert db_scalar(f"select state from private.email_batches where id = '{batch}'") == "retry"
    set_config(sending=True)
    before = len(fake_requests())
    run(now + timedelta(hours=6, minutes=1))
    time.sleep(1)
    assert len(fake_requests()) == before
    assert _batch(batch) == "failed true" and _states(batch) == "failed:stale"


def test_a_test_email_is_retried_while_sending_is_off():
    fake_script({"status": 500, "body": {}})
    users, batch, now = _sent_batch(1)
    db_scalar(f"update private.email_batches set is_test = true where id = '{batch}'")
    set_config(sending=False)
    run(now + timedelta(minutes=1))                            # 500: retry in 1 minute
    before = len(fake_requests())
    out = run(now + timedelta(minutes=2))
    _requests_after(before)
    assert out["missing"] == ["sending is off"]                # the retry went, but sending is still off
    break_piece("key")
    wait_response(batch); run(now + timedelta(minutes=3))
    assert db_scalar(f"select state from private.email_batches where id = '{batch}'") == "answered"


def _next_prague(month, day, hour, minute):
    """That wall time in Prague on the next such date at least 2 hours from now."""
    now = datetime.now(PRAGUE)
    year = now.year
    while True:
        at = datetime(year, month, day, hour, minute, tzinfo=PRAGUE)
        if at >= now + timedelta(hours=2):
            return at
        year += 1


@pytest.mark.parametrize("month", [1, 7])                    # winter and summer time
def test_a_retry_never_goes_at_night(month):
    fake_script({"status": 500, "body": {}}, {"status": 500, "body": {}})
    now = _next_prague(month, 15, 20, 57)
    r = proven()
    _due_message_to(r, now, 20)
    run(now)
    batch = db_scalar(f"select batch_id from private.emails where user_id = '{r.id}'")
    wait_response(batch)
    run(now + timedelta(minutes=1))                            # 20:58 reads the 500: retry at 20:59
    before = len(fake_requests())
    run(now + timedelta(minutes=2))                            # 20:59: still day, the retry goes
    _requests_after(before)
    wait_response(batch)
    night = now + timedelta(minutes=3)                         # 21:00 Prague, 20:00 or 19:00 UTC
    assert night.astimezone(timezone.utc).hour == (20 if month == 1 else 19)
    before = len(fake_requests())
    run(night)                                                 # reads the second 500
    time.sleep(1)
    assert len(fake_requests()) == before
    assert _batch(batch) == "failed true" and _states(batch) == "failed:night"


def test_a_test_email_is_retried_at_night():
    fake_script({"status": 500, "body": {}})
    night = _next_prague(1, 15, 23, 0)
    res = json.loads(db_scalar("select private.email_send_test('nobody-here@testy.gigvanta.eu')"))
    batch = res["batch"]
    db_scalar(f"update private.email_batches set created_at = {ts(night - timedelta(minutes=5))} where id = '{batch}'")
    wait_response(batch)
    run(night)                                                 # 500: retry in 1 minute
    before = len(fake_requests())
    run(night + timedelta(minutes=1))
    _requests_after(before)
    assert db_scalar(f"select state || ' ' || attempts from private.email_batches where id = '{batch}'") == "waiting 2"


# ----------------------------------------------------------------------------
# owner tools and the jobs
# ----------------------------------------------------------------------------

def test_switch_sets_since_once_and_clears_pauses():
    db_scalar("update private.email_config set sending = false, sending_since = null, paused_reason = 'key', "
              "paused_until = now() + interval '1 hour'")
    assert db_scalar("select private.email_switch(true)") == "Emails are on."
    since = db_scalar("select sending_since from private.email_config")
    assert since and db_scalar("select paused_reason is null and paused_until is null and sending "
                               "from private.email_config") == "t"
    assert db_scalar("select private.email_switch(false)") == "Emails are off."
    assert db_scalar("select sending from private.email_config") == "f"
    db_scalar("select private.email_switch(true)")
    assert db_scalar("select sending_since from private.email_config") == since


def test_test_email_works_with_sending_off_and_is_collected():
    set_config(sending=False)
    u = proven()
    res = json.loads(db_scalar(f"select private.email_send_test('{u.email}')"))
    wait_response(res["batch"])
    body = fake_requests()[-1]["body"]
    assert [e["to"] for e in body] == [[u.email]] * 3 and "v chatu Nahlásit" in body[1]["html"]
    assert [e["subject"] for e in body] == ["Nová přihláška na Gigvantě / New application",
                                            "Máte novou zprávu na Gigvantě / You have a new message",
                                            "K vašemu ověření na Gigvantě / About your verification"]
    tok = db_scalar(f"select private.email_stop_token('{u.id}')")
    assert f"t={tok}" in body[0]["headers"]["List-Unsubscribe"]
    assert db_scalar(f"select is_test from private.email_batches where id = '{res['batch']}'") == "t"
    run(anchor())
    assert db_scalar(f"select string_agg(grp || ':' || state, ',' order by batch_index) from private.emails "
                     f"where batch_id = '{res['batch']}'") == "applications:sent,messages:sent,account:sent"


def test_a_test_email_never_holds_back_real_ones():
    u = proven()
    t = anchor()
    c0 = _counted(t)
    res = json.loads(db_scalar(f"select private.email_send_test('{u.email}')"))
    db_scalar(f"update private.emails set created_at = {ts(t - timedelta(minutes=10))} "
              f"where batch_id = '{res['batch']}'")
    assert db_scalar(f"select count(*) from private.emails where batch_id = '{res['batch']}' "
                     "and user_id is null") == "3"
    for i in range(4):                                         # 4 real emails earlier this Prague day
        fake_sent_email(u, "messages", [], t - timedelta(hours=5, minutes=i))
    due_account_note(u, t - timedelta(minutes=30))
    assert any(d["user_id"] == u.id and d["grp"] == "account" for d in due(t))   # no gap, not over 6
    assert _counted(t) - c0 == 7                               # the test emails still use up quota


def test_test_email_to_an_address_without_an_account_signs_for_nobody():
    res = json.loads(db_scalar("select private.email_send_test('nobody-here@testy.gigvanta.eu')"))
    wait_response(res["batch"])
    nil = db_scalar("select private.email_stop_token('00000000-0000-0000-0000-000000000000')")
    assert f"t={nil}" in fake_requests()[-1]["body"][2]["headers"]["List-Unsubscribe"]
    assert db_scalar(f"select count(*) from private.emails where batch_id = '{res['batch']}' "
                     "and user_id is null") == "3"


@pytest.mark.parametrize("piece,expect", [("key", "Vault secret gigvanta_resend_key is missing"),
                                          ("quota", "room for 3 emails")])
def test_test_email_refuses_without_the_key_or_room(piece, expect):
    if piece == "key":
        break_piece("key")
    else:
        set_config(daily_limit=0)
    before = len(fake_requests())
    out, err = db_with_notices("select private.email_send_test('x@testy.gigvanta.eu')")
    assert out == "" and expect in err
    time.sleep(1)
    assert len(fake_requests()) == before


def test_test_email_waits_for_a_run_instead_of_giving_up():
    u = proven()
    first = PgTx(); first.run(f"select private.email_run({ts(anchor())});")
    _wait_for(first)
    threading.Timer(1.0, first.commit).start()
    res = json.loads(db_scalar(f"select private.email_send_test('{u.email}')"))
    assert res["batch"]


def test_health_reports_every_piece():
    worker()                                       # confirmed while confirmation was off: never proven
    h = json.loads(db_scalar("select private.email_health()"))
    assert set(h) == {"sent_24h", "sent_31d", "account_24h", "account_31d", "daily_limit", "monthly_limit", "daily_reserve",
                      "monthly_reserve", "quota_left", "waiting_over_1h", "failed_24h", "paused_reason", "paused_until",
                      "missing", "unproven_accounts"}
    assert int(h["unproven_accounts"]) >= 1
    assert h["missing"] == [JOB_OFF] and h["daily_limit"] is None and h["quota_left"] is None   # the fixture's pause


JOB_OFF = "the gigvanta-email job is missing or inactive"
_JOB_ON = "select cron.alter_job(jobid, active := true) from cron.job where jobname = 'gigvanta-email';"


def _health_missing_in_tx(change):
    tx = PgTx()
    tx.run(change)
    tx.run("select private.email_health()->'missing';")
    _wait_for(tx)
    return tx.rollback()


def test_health_names_a_missing_or_inactive_job():
    assert JOB_OFF in json.loads(db_scalar("select private.email_health()"))["missing"]      # paused by the fixture
    out = _health_missing_in_tx(_JOB_ON)
    assert "[]" in out and JOB_OFF not in out, out
    out = _health_missing_in_tx("select cron.unschedule('gigvanta-email');")
    assert JOB_OFF in out, out
    assert db_scalar("select private.email_missing()") == "{}"                                # not a run's business


def test_health_without_pg_cron_names_the_job_instead_of_failing():
    # The same function with the cron schema named as one that isn't there,
    # as in a database where pg_cron was never enabled.
    tx = PgTx()
    tx.run("do $$ begin execute replace(replace(pg_get_functiondef('private.email_health()'::regprocedure), "
           "'private.email_health()', 'pg_temp.email_health_nocron()'), 'cron.job', 'nocron.job'); end $$;")
    tx.run("select pg_temp.email_health_nocron()->'missing';")
    _wait_for(tx)
    out = tx.rollback()
    assert "ERROR" not in out and JOB_OFF in out, out


def test_a_pause_is_judged_at_the_runs_time():
    now = datetime.now(timezone.utc)
    set_config(paused_until=now + timedelta(minutes=30))
    assert not any(m.startswith("paused until") for m in run(now + timedelta(hours=1))["missing"])
    assert any(m.startswith("paused until") for m in run(now + timedelta(minutes=20))["missing"])


def test_health_counts_what_waits_and_what_failed():
    set_config(sending_since=datetime.now(timezone.utc) - timedelta(hours=2))
    h0 = json.loads(db_scalar("select private.email_health()"))
    u = proven()
    due_account_note(u, datetime.now(timezone.utc) - timedelta(hours=1, minutes=6))    # 1 h past its 5 minutes
    db_scalar("insert into private.emails (user_id, grp, item_count, state, error, created_at) "
              f"values ('{u.id}', 'account', 1, 'failed', 'http_422', now() - interval '1 hour')")
    set_config(sending=False, daily_limit=100)
    h = json.loads(db_scalar("select private.email_health()"))
    assert h["waiting_over_1h"] == h0["waiting_over_1h"] + 1 and h["failed_24h"] == h0["failed_24h"] + 1
    assert h["missing"] == ["sending is off", JOB_OFF] and h["daily_limit"] == 100 and h["account_24h"] >= 1


def test_housekeeping_deletes_old_rows():
    u = proven()
    now = datetime.now(timezone.utc)
    old = fake_sent_email(u, "messages", [], now - timedelta(days=91))
    kept = fake_sent_email(u, "messages", [], now - timedelta(days=89))
    gone_b = db_scalar("insert into private.email_batches (state, created_at) "
                       "values ('answered', now() - interval '25 hours') returning id").splitlines()[0]
    kept_b = db_scalar("insert into private.email_batches (state, created_at) "
                       "values ('answered', now() - interval '23 hours') returning id").splitlines()[0]
    ours = db_scalar("select jobid from cron.job where jobname = 'gigvanta-email'")
    other = db_scalar("select jobid from cron.job where jobname = 'gigvanta-id-documents'") or "0"
    base = 9_000_000_000 + uuid.uuid4().int % 1_000_000_000      # runid_seq is not ours to use
    runs = [db_scalar(f"insert into cron.job_run_details (jobid, runid, username, command, status, start_time, "
                      f"end_time) values ({j}, {base + k}, current_user, 'x', 'succeeded', "
                      f"now() - interval '{d} days', now() - interval '{d} days') returning runid").splitlines()[0]
            for k, (j, d) in enumerate(((ours, 8), (ours, 6), (other, 8)))]
    try:
        res = json.loads(db_scalar("select private.email_housekeeping()"))
        assert res["emails"] >= 1 and res["batches"] >= 1 and res["runs"] >= 1
        left = lambda t, k, ids: db_scalar(f"select string_agg({k}::text, ',' order by {k}::text) from {t} "
                                           f"where {k}::text in ({', '.join(repr(str(i)) for i in ids)})") or ""
        assert left("private.emails", "id", [old, kept]) == kept
        assert left("private.email_batches", "id", [gone_b, kept_b]) == kept_b
        assert left("cron.job_run_details", "runid", runs) == ",".join(sorted(runs[1:]))
    finally:
        db_scalar(f"delete from private.email_batches where id = '{kept_b}'")
        db_scalar(f"delete from cron.job_run_details where runid in ({', '.join(runs)})")


def test_housekeeping_closes_a_batch_still_open_before_deleting_it():
    u = proven()
    for state in ("waiting", "retry"):
        b = db_scalar("insert into private.email_batches (state, payload, created_at) "
                      f"values ('{state}', '[]'::jsonb, now() - interval '25 hours') returning id").splitlines()[0]
        e = db_scalar("insert into private.emails (user_id, grp, item_count, state, batch_id, batch_index, created_at) "
                      f"values ('{u.id}', 'messages', 1, 'sending', '{b}', 0, now() - interval '25 hours') "
                      "returning id").splitlines()[0]
        db_scalar("select private.email_housekeeping()")
        assert db_scalar(f"select count(*) from private.email_batches where id = '{b}'") == "0"
        assert db_scalar(f"select state || ' ' || error from private.emails where id = '{e}'") == "failed stale"


def test_jobs_exist_with_their_schedules():
    assert db_scalar("select string_agg(jobname || '=' || schedule, ',' order by jobname) from cron.job "
                     "where jobname like 'gigvanta-email%'") == "gigvanta-email=* * * * *,gigvanta-email-daily=47 3 * * *"
    assert db_scalar("select string_agg(command, ' | ' order by jobname) from cron.job "
                     "where jobname like 'gigvanta-email%'") == \
        "select private.email_run() | select private.email_housekeeping()"


def test_the_jobs_blocks_never_fail_a_database_without_pg_cron():
    block = re.search(r"-- jobs: begin\n(.*?)-- jobs: end", open(SENDING_MIGRATION, encoding="utf-8").read(), re.S).group(1)
    db_scalar("drop database if exists email_nocron"); db_scalar("create database email_nocron")
    try:
        out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-v",
                              "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-U", "postgres", "-d", "email_nocron"],
                             input=block, capture_output=True, text=True)
        assert out.returncode == 0 and "email jobs not scheduled" in out.stderr, out.stderr
    finally:
        db_scalar("drop database if exists email_nocron")


def test_no_sql_function_names_an_optional_extension():
    assert db_scalar("select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace "
                     "where n.nspname = 'private' and p.proname like 'email%' "
                     "and p.prolang = (select oid from pg_language where lanname = 'sql') "
                     r"and p.prosrc ~ '\m(cron|net|vault)\.'") == "0"


def test_sending_migration_runs_twice():
    u = proven(); before = db_scalar(f"select private.email_stop_token('{u.id}')")
    out = migrate_again(SENDING_MIGRATION)
    assert out.returncode == 0, out.stderr
    assert db_scalar("select count(*) from cron.job where jobname like 'gigvanta-email%'") == "2"
    assert db_scalar(f"select private.email_stop_token('{u.id}')") == before


@pytest.mark.parametrize("role", ["anon", "authenticated"])
def test_no_email_function_is_open_to_clients_but_the_stop_link(role):
    names = db_scalar("select string_agg(p.oid::regprocedure::text, '|') from pg_proc p join pg_namespace n "
                      "on n.oid = p.pronamespace where n.nspname = 'private' and p.proname like 'email%'").split("|")
    assert len(names) >= 20
    for fn in names:
        assert db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f", fn
