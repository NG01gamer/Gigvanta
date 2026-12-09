"""Sending notification emails (20261216000100_email_sending.sql).

The database's minute job posts due emails to Resend in one batch and reads
the answer on its next run. Here Resend is the dev stack's fake
(supabase/dev/fake_resend.py), which records each request and answers as a
test tells it.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import json
import time
import uuid
from datetime import timedelta

import pytest

from email_kit import *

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
    ok(rpc("delete_my_account", {"p_password": PASSWORD}, users[0]))
    run(now + timedelta(minutes=1))
    assert _batch(batch) == "failed true"
    assert db_scalar(f"select state || ' ' || error from private.emails where batch_id = '{batch}'") == "failed account_deleted"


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
    set_config(sending=False)
    before = len(fake_requests())
    run(now + timedelta(minutes=3))
    time.sleep(1)
    assert len(fake_requests()) == before
    set_config(sending=True, paused_reason="key")
    run(now + timedelta(minutes=4))
    time.sleep(1)
    assert len(fake_requests()) == before                      # paused for the key
    set_config(paused_reason=None)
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
    run(now + timedelta(minutes=2))
    _requests_after(before)
    break_piece("key")
    wait_response(batch); run(now + timedelta(minutes=3))
    assert db_scalar(f"select state from private.email_batches where id = '{batch}'") == "answered"
