"""Shared helpers for the email tests (test_email_render.py, test_email_planner.py,
test_email_sending.py).

Every name a test module needs is in __all__, so `from email_kit import *`
gives exactly these and never collects test_backend's tests a second time.

Recipients always come from proven(): addresses under testy.gigvanta.eu that
count as confirmed. The stack's usual @example.com sign-ups are on a reserved
domain and are never emailed. Resend is the dev stack's fake
(supabase/dev/fake_resend.py); the fixture `email_env` points the email
config at it and puts everything back afterwards.
"""
import datetime
import json
import os
import queue
import subprocess
import threading
import time
import uuid
import zoneinfo

import pytest
import requests

from test_backend import (worker, employer, get, post, patch, ok, rpc, PASSWORD, new_job, apply, set_status,
                          signup_raw, notifications, User, YEAR, URL, SERVICE, S)
from test_backend import _db_scalar as db_scalar
from test_backend import _conversation as conversation
from test_backend import _service_patch as service_patch

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

__all__ = [
    # from test_backend
    "worker", "employer", "get", "post", "patch", "ok", "rpc", "PASSWORD", "new_job", "apply", "set_status",
    "db_scalar", "conversation", "service_patch",
    # constants
    "FAKE", "FAKE_IN_STACK", "LOCK_KEY", "SETTINGS_MIGRATION", "SENDING_MIGRATION", "JOB", "U", "APP_ITEM",
    # accounts and data
    "proven", "forget_birth_year", "app_id", "send_message", "notes", "set_created", "age_all", "due_account_note",
    "due_application_note", "due_message", "due_messages", "fake_sent_email",
    # clock and SQL
    "anchor", "ts", "lit", "rows", "db_with_notices", "PgTx", "migrate_again", "reapply_later",
    # email functions
    "run", "due", "cands", "items", "compose", "compose_for", "set_config", "break_piece",
    # the fake Resend
    "fake_requests", "fake_script", "wait_response",
    # fixture
    "email_env",
]

HERE = os.path.dirname(os.path.abspath(__file__))
MIGRATIONS = os.path.join(HERE, "..", "migrations")

FAKE = f"http://127.0.0.1:{os.environ.get('MICROWORK_FAKE_RESEND_PORT', '54334')}"
FAKE_IN_STACK = "http://microwork-fake-resend:8025"
LOCK_KEY = 2026121600
SETTINGS_MIGRATION = os.path.abspath(os.path.join(MIGRATIONS, "20261216000000_email_settings.sql"))
SENDING_MIGRATION = os.path.abspath(os.path.join(MIGRATIONS, "20261216000100_email_sending.sql"))
JOB = "3f2504e0-4f89-11d3-9a0c-0305e82c3301"
U = "7d444840-9dc0-11d1-b245-5ffdce74fad2"
APP_ITEM = {"kind": "application", "title": "New application", "link_id": JOB, "job": "Venčení psa", "name": None}

PRAGUE = zoneinfo.ZoneInfo("Europe/Prague")
_PSQL = ["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-h", "127.0.0.1",
         "-U", "postgres", "-d", "postgres"]

# Notifications a test moved in time (their created_at no longer says when
# they were made); the fixture marks them read afterwards.
_moved = set()


# ----------------------------------------------------------------------------
# clock and SQL
# ----------------------------------------------------------------------------

def anchor(days=1, hour=10, minute=0):
    """That wall time in Prague, `days` from today, moved on by whole days until
    it is at least 2 hours from now (so real notifications are never due)."""
    now = datetime.datetime.now(PRAGUE)
    day = now.date() + datetime.timedelta(days=days)
    while True:
        at = datetime.datetime(day.year, day.month, day.day, hour, minute, tzinfo=PRAGUE)
        if at >= now + datetime.timedelta(hours=2):
            return at
        day += datetime.timedelta(days=1)


def ts(dt):
    """A timestamptz SQL literal."""
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return f"'{dt.isoformat()}'::timestamptz"


def lit(text):
    """A dollar-quoted SQL literal that no text can end early."""
    tag = "lit_" + uuid.uuid4().hex[:12]
    return f"${tag}${text}${tag}$"


def _sql_value(v):
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, (int, float)):
        return str(v)
    if isinstance(v, datetime.datetime):
        return ts(v)
    return lit(str(v))


def rows(sql):
    """Every row as a tuple of text values (null as '')."""
    out = subprocess.run(_PSQL + ["-qtA", "-v", "ON_ERROR_STOP=1", "-F", "\x1f", "-R", "\x1e", "-c", sql],
                         capture_output=True, text=True, check=True).stdout
    out = out.rstrip("\n")
    return [tuple(r.split("\x1f")) for r in out.split("\x1e") if r.strip("\n")]


def db_with_notices(sql):
    """Runs SQL as postgres in the dev container; returns (stdout, stderr), notices included."""
    out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                          "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                          "-U", "postgres", "-d", "postgres", "-c", sql],
                         capture_output=True, text=True, check=True)
    return out.stdout.strip(), out.stderr


def _json(sql):
    out = db_scalar(sql)
    return json.loads(out) if out else None


class PgTx:
    """One open transaction as postgres in its own database session, so two
    can overlap (a run under way while a second one starts)."""

    def __init__(self):
        self._out = queue.Queue()
        self._p = subprocess.Popen(_PSQL + ["-qtA"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True)
        threading.Thread(target=self._read, daemon=True).start()
        self._send("select 'pid ' || pg_backend_pid();")
        self.pid = self._out.get(timeout=10).split()[1]
        self._send("begin;")
        self.lines = []

    def _read(self):
        for line in self._p.stdout:
            self._out.put(line.rstrip("\n"))

    def _send(self, sql):
        self._p.stdin.write(sql + "\n")
        self._p.stdin.flush()

    def _drain(self):
        while not self._out.empty():
            self.lines.append(self._out.get())

    def run(self, sql):
        """Sends one statement and returns without waiting for it."""
        self._send(sql)
        self._send("select 'done';")

    def finished(self):
        self._drain()
        return "done" in self.lines

    def output(self):
        """What the session printed so far."""
        self._drain()
        return "\n".join(self.lines)

    def _end(self, how, timeout):
        self._send(how)
        self._p.stdin.close()
        self._p.wait(timeout=timeout)
        time.sleep(0.05)
        self._drain()
        return "\n".join(self.lines)

    def commit(self, timeout=15):
        """Commits (a failed transaction rolls back) and returns what the session printed."""
        return self._end("commit;", timeout)

    def rollback(self, timeout=15):
        return self._end("rollback;", timeout)


def _pipe(path):
    return subprocess.run(_PSQL + ["-q", "-v", "ON_ERROR_STOP=1", "-1", "-f", "-"],
                          input=open(path, encoding="utf-8").read(), capture_output=True, text=True)


def reapply_later(path):
    """Applies every migration after `path` once more, in order, so the
    functions a later file redefines are as the stack has them again (running
    an older file again puts back its own bodies)."""
    name = os.path.basename(path)
    for later in sorted(f for f in os.listdir(MIGRATIONS) if f.endswith(".sql") and f > name):
        out = _pipe(os.path.join(MIGRATIONS, later))
        assert out.returncode == 0, (later, out.stderr)


def migrate_again(path):
    """Pipes a migration file through psql once more, in one transaction, then
    the files after it (reapply_later)."""
    out = _pipe(path)
    reapply_later(path)
    return out


# ----------------------------------------------------------------------------
# accounts and data
# ----------------------------------------------------------------------------

def proven(role="worker", age=20, name="Eva Testová"):
    """A new account whose address counts as proven (confirmation was sent),
    on testy.gigvanta.eu. An employer gives a birth year (40 by default), as
    sign-up asks since 20261224100000_minor_privacy.sql; forget_birth_year()
    makes one like the employers from before, who gave none."""
    if role == "employer" and age is None:
        age = 40
    birth_year = None if age is None else YEAR - age - 1
    email, data, r = signup_raw(name, role, birth_year, email=f"t-{uuid.uuid4().hex[:12]}@testy.gigvanta.eu")
    assert r.status_code == 200, r.text
    body = r.json()
    user = User(email, data, body["access_token"], body["user"]["id"])
    db_scalar(f"update auth.users set confirmation_sent_at = now() where id = '{user.id}'")
    # Every new worker starts private (20261228000100_profile_visibility.sql);
    # an adult one is made public, as the emails here expect full names.
    if role == "worker" and age is not None and age >= 18:
        db_scalar(f"update public.profiles set private_profile = false where id = '{user.id}'")
    return user


def forget_birth_year(user):
    """The account as an employer's from before sign-up asked for a birth
    year: none given, never. Such an employer publishes no new job and starts
    no chat with someone under 18, so do those first."""
    db_scalar(f"update public.private_details set birth_year = null where user_id = '{user.id}';"
              f"delete from private.birth_year_floor where user_id = '{user.id}';")
    return user


def _service_get(table, **params):
    h = {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}"}
    return ok(S.get(f"{URL}/rest/v1/{table}", headers=h, params=params))


def app_id(worker_user, job):
    found = _service_get("applications", select="id", job_id=f"eq.{job['id']}", worker_id=f"eq.{worker_user.id}")
    assert len(found) == 1, found
    return found[0]["id"]


def send_message(sender, recipient, body, job=None):
    """Sends one message in the pair's conversation (made on first use); returns its id."""
    a, b = sorted([sender.id, recipient.id])
    params = {"select": "id", "user_a": f"eq.{a}", "user_b": f"eq.{b}",
              "job_id": f"eq.{job['id']}" if job else "is.null"}
    found = _service_get("conversations", **params)
    conv = found[0]["id"] if found else conversation(sender, recipient, job)["id"]
    ok(post("messages", {"conversation_id": conv, "body": body}, sender), 201)
    return conv


def notes(user, kind=None):
    return [n for n in notifications(user) if kind is None or n["kind"] == kind]


def set_created(notification_id, dt):
    _moved.add(str(notification_id))
    db_scalar("set session_replication_role = replica; "
              f"update public.notifications set created_at = {ts(dt)} where id = '{notification_id}'")


def age_all(user, dt, only_new=False):
    """Dates the user's unread notifications at `dt` (only_new: only those not
    moved before)."""
    for n in notes(user):
        if n["read"] or (only_new and n["id"] in _moved):
            continue
        set_created(n["id"], dt)


def due_account_note(user, dt):
    nid = db_scalar("set session_replication_role = replica; "
                    "insert into public.notifications (user_id, kind, title, body, created_at) values "
                    f"('{user.id}', 'verification', 'Verification approved', "
                    "'Your account now shows the \"Verified company\" badge.', "
                    f"{ts(dt)}) returning id")
    nid = nid.splitlines()[-1].strip()
    _moved.add(nid)
    return nid


def due_application_note(employer_user, dt):
    """A fresh proven worker applies to a new job of `employer_user`; the
    employer's notification is dated `dt`."""
    job = new_job(employer_user)
    ok(apply(proven(), job), 201)
    found = [n for n in notes(employer_user, "application") if n["link_id"] == job["id"]]
    assert len(found) == 1, found
    set_created(found[0]["id"], dt)
    return found[0]["id"]


def due_message(minutes=20, **who):
    """A message to a new proven account (`who` goes to proven()), dated
    `minutes` before the returned time; returns (recipient, now)."""
    recipient = proven(**who)
    now = anchor()
    _due_message_to(recipient, now, minutes)
    return recipient, now


def _due_message_to(recipient, now, minutes):
    sender = proven(role="employer", age=None, name="Jana Malá")
    job = None
    if db_scalar(f"select private.may_be_minor('{recipient.id}')") == "t":
        job = new_job(sender)                       # an adult writes to a minor only after they applied
        ok(apply(recipient, job), 201)
    send_message(sender, recipient, "Dobrý den", job=job)
    age_all(recipient, now - datetime.timedelta(minutes=minutes))


def due_messages(n, minutes=20):
    """n recipients with one due message each, all due at the same `now`."""
    now = anchor()
    recipients = []
    for _ in range(n):
        r = proven()
        _due_message_to(r, now, minutes)
        recipients.append(r)
    return recipients, now


def fake_sent_email(user, grp, notification_ids, dt):
    """Records an email as sent at `dt` that covered these notifications."""
    eid = db_scalar("insert into private.emails (user_id, grp, item_count, state, created_at, sent_at) values "
                    f"('{user.id}', '{grp}', {len(notification_ids)}, 'sent', {ts(dt)}, {ts(dt)}) returning id")
    eid = eid.splitlines()[0].strip()
    for nid in notification_ids:
        db_scalar(f"insert into private.email_items (notification_id, email_id) values ('{nid}', '{eid}')")
    return eid


# ----------------------------------------------------------------------------
# email functions
# ----------------------------------------------------------------------------

def run(dt):
    return _json(f"select private.email_run({ts(dt)})")


def due(dt):
    return _json("select coalesce(jsonb_agg(to_jsonb(d) - 'ordinality' order by d.ordinality), '[]') "
                 f"from private.email_due({ts(dt)}) with ordinality d")


def cands(user, dt):
    return _json("select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at, c.notification_id), '[]') "
                 f"from private.email_candidates({ts(dt)}) c where c.user_id = '{user.id}'")


def items(user, kind=None):
    """email_items_for over the user's unread notifications (of one kind)."""
    kind_rule = f"and n.kind = {lit(kind)}" if kind else ""
    return _json(f"select private.email_items_for('{user.id}', array(select n.id from public.notifications n "
                 f"where n.user_id = '{user.id}' and not n.read {kind_rule} order by n.created_at))")


def compose(grp="applications", role="worker", items=None, minor=False, user=U, to="x@testy.gigvanta.eu"):
    items = [APP_ITEM] if items is None else items
    uid = getattr(user, "id", user)
    return _json(f"select private.email_compose({lit(to)}, {lit(grp)}, {lit(role)}, {lit(json.dumps(items))}::jsonb, "
                 f"{_sql_value(minor)}, {'null' if uid is None else repr(str(uid)) + '::uuid'})")


def compose_for(user, grp):
    """The email `user` would get now for their unread notifications of `grp`."""
    return _json(f"select private.email_compose({lit(user.email)}, {lit(grp)}, p.role, "
                 f"private.email_items_for(p.id, array(select n.id from public.notifications n "
                 f"where n.user_id = p.id and not n.read and private.email_group(n.kind, n.title) = {lit(grp)} "
                 f"order by n.created_at)), private.may_be_minor(p.id) or private.is_minor(p.id), p.id) "
                 f"from public.profiles p where p.id = '{user.id}'")


def set_config(**cols):
    sets = ", ".join(f"{k} = {_sql_value(v)}" for k, v in cols.items())
    db_scalar(f"update private.email_config set {sets} where id")


def break_piece(piece):
    if piece == "sending":
        set_config(sending=False)
    elif piece == "key":
        db_scalar("delete from vault.secrets where name = 'gigvanta_resend_key'")
    elif piece == "reason":
        set_config(paused_reason="key")
    elif piece == "until":
        db_scalar("update private.email_config set paused_until = now() + interval '7 days' where id")
    else:
        raise ValueError(piece)


# ----------------------------------------------------------------------------
# the fake Resend
# ----------------------------------------------------------------------------

def fake_requests():
    r = requests.get(f"{FAKE}/_fake/requests", timeout=10)
    r.raise_for_status()
    return r.json()


def fake_script(*answers):
    requests.post(f"{FAKE}/_fake/script", json=list(answers), timeout=10).raise_for_status()


def wait_response(batch_id, timeout=15):
    """Waits until pg_net has the answer to the batch's current request."""
    deadline = time.time() + timeout
    sql = ("select count(*) from net._http_response r join private.email_batches b on r.id = b.net_request_id "
           f"where b.id = '{batch_id}'")
    while db_scalar(sql) == "0":
        assert time.time() < deadline, f"no answer for batch {batch_id}"
        time.sleep(0.3)


# ----------------------------------------------------------------------------
# fixture
# ----------------------------------------------------------------------------

_JOB_ACTIVE = ("select cron.alter_job(jobid, active := {}) from cron.job where jobname = 'gigvanta-email'")


def _cron_job_exists():
    return db_scalar("select to_regclass('cron.job') is not null and "
                     "exists (select 1 from cron.job where jobname = 'gigvanta-email')") == "t"


def _wait_until_no_job_runs(timeout=60):
    """Waits until no run of the minute job is starting or under way (one
    may have been launched just before the job was switched off)."""
    sql = ("select count(*) from cron.job_run_details d join cron.job j on j.jobid = d.jobid "
           "where j.jobname = 'gigvanta-email' and d.status not in ('succeeded', 'failed') "
           "and coalesce(d.start_time, now()) > now() - interval '10 minutes'")
    deadline = time.time() + timeout
    quiet = 0
    while quiet < 2:
        assert time.time() < deadline, "the minute job is still running"
        quiet = quiet + 1 if db_scalar(sql) == "0" else 0
        time.sleep(0.3)


def _wait_until_pg_net_is_idle(timeout=30):
    """Waits until pg_net has taken every committed request off its queue and
    sent it. A request an earlier test posted that reaches the fake after this
    test's reset would take this test's first scripted answer (the script is a
    queue), leaving its own request the default 200."""
    deadline = time.time() + timeout
    while db_scalar("select count(*) from net.http_request_queue") != "0":
        assert time.time() < deadline, "pg_net still has requests to send"
        time.sleep(0.2)
    time.sleep(0.5)   # one just taken off the queue is on its way to the fake


@pytest.fixture
def email_env():
    t0 = db_scalar("select clock_timestamp()")
    _moved.clear()
    had_job = _cron_job_exists()
    if had_job:
        db_scalar(_JOB_ACTIVE.format("false"))
        _wait_until_no_job_runs()
    db_scalar(f"select pg_advisory_xact_lock({LOCK_KEY})")    # a run already under way has finished
    # What a run that was stopped half-way left behind: only tests date
    # notifications, emails and batches in the future.
    db_scalar("update public.notifications set read = true where not read and created_at > now()")
    db_scalar("delete from private.emails where created_at > now()")
    db_scalar("delete from private.email_batches where created_at > now()")
    _wait_until_pg_net_is_idle()
    requests.post(f"{FAKE}/_fake/reset", timeout=10).raise_for_status()
    db_scalar(f"update private.email_config set api_url = {lit(FAKE_IN_STACK)}, sending = true, "
              "sending_since = now() - interval '1 hour', daily_limit = null, monthly_limit = null, "
              "paused_reason = null, paused_until = null, request_timeout_ms = 3000 where id")
    db_scalar("delete from vault.secrets where name = 'gigvanta_resend_key'")
    db_scalar("select vault.create_secret('re_test_key', 'gigvanta_resend_key')")
    try:
        yield
    finally:
        moved = ", ".join(f"'{i}'" for i in _moved) or "null"
        db_scalar("update public.notifications set read = true where not read and "
                  f"(created_at >= '{t0}' or created_at > now() or updated_at >= '{t0}' or id in ({moved}))")
        db_scalar(f"delete from private.emails where updated_at >= '{t0}'")
        db_scalar(f"delete from private.email_batches where created_at >= '{t0}'")
        db_scalar("update private.email_config set sending = default, sending_since = default, "
                  "from_address = default, api_url = default, daily_limit = default, monthly_limit = default, "
                  "daily_reserve = default, monthly_reserve = default, alerts_keep = default, "
                  "request_timeout_ms = default, "
                  "paused_reason = default, paused_until = default where id")
        db_scalar("delete from vault.secrets where name = 'gigvanta_resend_key'")
        if had_job:
            db_scalar(_JOB_ACTIVE.format("true"))
        _moved.clear()
