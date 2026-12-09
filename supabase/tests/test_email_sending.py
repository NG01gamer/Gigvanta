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
