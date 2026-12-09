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
