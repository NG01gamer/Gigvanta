"""What a client writes can't claim more than it did
(20261228000300_integrity.sql), and the rate limits on reports and comments.

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import datetime

from test_backend import (worker, employer, get, post, patch, ok, new_job, apply, set_status, start_chat, say, hint,
                          _svc, _db_scalar)

FAST = "You're sending a lot in a short time. Wait a little and it will go through."


def refused(r, hint_, status=403):
    assert r.status_code == status, r.text
    assert hint(r) == hint_, r.text


def _ts(value):
    return datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))


def test_a_new_message_is_stored_unread():
    a, b = worker(30), worker(30)
    conv = ok(start_chat(a, b), 201)[0]
    msg = ok(post("messages", {"conversation_id": conv["id"], "body": "Ahoj", "read": True}, a), 201)[0]
    assert msg["read"] is False
    assert _db_scalar(f"select read from public.messages where id = '{msg['id']}'") == "f"
    # The one it was sent to still marks it read.
    assert ok(patch("messages", {"read": True}, b, params={"id": f"eq.{msg['id']}"}))[0]["read"] is True


def test_a_new_chat_is_not_dated_in_the_future():
    a, b = worker(30), worker(30)
    lo, hi = sorted([a.id, b.id])
    conv = ok(post("conversations", {"user_a": lo, "user_b": hi, "last_message_at": "2099-01-01T00:00:00Z"}, a),
              201)[0]
    now = datetime.datetime.now(datetime.timezone.utc)
    assert _ts(conv["last_message_at"]) <= now + datetime.timedelta(seconds=5), conv
    assert _db_scalar(f"select last_message_at <= now() from public.conversations where id = '{conv['id']}'") == "t"
    # A time in the past is kept (it only lowers the inserter's own chat).
    c = worker(30)
    lo, hi = sorted([a.id, c.id])
    past = ok(post("conversations", {"user_a": lo, "user_b": hi, "last_message_at": "2020-01-01T00:00:00Z"}, a),
              201)[0]
    assert past["last_message_at"].startswith("2020-01-01"), past
    # A client's change is ignored, as before.
    before = conv["last_message_at"]
    rows = ok(patch("conversations", {"last_message_at": "2099-01-01T00:00:00Z"}, b,
                    params={"id": f"eq.{conv['id']}"}))
    assert _ts(rows[0]["last_message_at"]) == _ts(before)


def _post_with_talk(author, viewer, other):
    """A post with a comment and a like from the viewer and from someone else."""
    p = ok(post("posts", {"body": "Prispevek"}, author), 201)[0]
    mine = ok(post("post_comments", {"post_id": p["id"], "body": "Muj komentar"}, viewer), 201)[0]
    theirs = ok(post("post_comments", {"post_id": p["id"], "body": "Cizi komentar"}, other), 201)[0]
    ok(post("post_likes", {"post_id": p["id"], "user_id": viewer.id}, viewer), 201)
    ok(post("post_likes", {"post_id": p["id"], "user_id": other.id}, other), 201)
    return p, mine, theirs


def _sees(viewer, p):
    comments = {c["author_id"] for c in ok(get("post_comments", viewer, params={"post_id": f"eq.{p['id']}"}))}
    likes = {lk["user_id"] for lk in ok(get("post_likes", viewer, params={"post_id": f"eq.{p['id']}"}))}
    return comments, likes


def test_comments_and_likes_go_with_their_post():
    author, viewer, other = worker(30), worker(30), worker(30)
    p, _, _ = _post_with_talk(author, viewer, other)
    assert _sees(viewer, p) == ({viewer.id, other.id}, {viewer.id, other.id})

    # A hidden post.
    ok(_svc("PATCH", "posts", {"hidden": True}, params={"id": f"eq.{p['id']}"}))
    assert _sees(viewer, p) == ({viewer.id}, {viewer.id})
    # Its author still reads them all (20261228000600_abuse_followups.sql).
    assert _sees(author, p) == ({viewer.id, other.id}, {viewer.id, other.id})

    # A deleted post.
    p2, _, _ = _post_with_talk(author, viewer, other)
    ok(patch("posts", {"deleted": True}, author, params={"id": f"eq.{p2['id']}"}))
    assert _sees(viewer, p2) == ({viewer.id}, {viewer.id})
    # The post is gone for its author too: only one's own comments and likes stay.
    assert _sees(author, p2) == (set(), set())

    # A post whose author blocked the viewer.
    p3, _, _ = _post_with_talk(author, viewer, other)
    ok(post("blocked_users", {"blocked_id": viewer.id}, author), 201)
    assert _sees(viewer, p3) == ({viewer.id}, {viewer.id})
    # Someone else still reads it all.
    assert _sees(other, p3) == ({viewer.id, other.id}, {viewer.id, other.id})


def test_a_published_job_does_not_go_back_to_draft():
    e = employer()
    job = new_job(e)
    r = patch("jobs", {"status": "draft"}, e, params={"id": f"eq.{job['id']}"})
    refused(r, "no_back_to_draft")
    assert r.json()["message"] == "A published job can't go back to being a draft. You can close it instead."
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    refused(patch("jobs", {"status": "draft"}, e, params={"id": f"eq.{job['id']}"}), "no_back_to_draft")
    draft = new_job(e, status="draft")
    assert ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))[0]["status"] == "open"


def test_applying_again_twice_and_no_more():
    e, w = employer(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    for _ in range(2):
        ok(set_status(w, app["id"], "withdrawn"))
        assert ok(set_status(w, app["id"], "pending"))[0]["status"] == "pending"
    ok(set_status(w, app["id"], "withdrawn"))
    r = set_status(w, app["id"], "pending")
    refused(r, "reopen_limit")
    assert r.json()["message"] == ("You've applied again to this job twice already, so this application can't be "
                                   "reopened.")
    assert _db_scalar(f"select status from public.applications where id = '{app['id']}'") == "withdrawn"
    assert _db_scalar(f"select count(*) from private.application_reopens where application_id = '{app['id']}'") == "2"


def test_a_reopening_counts_against_the_application_limit():
    e, w = employer(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    ok(set_status(w, app["id"], "withdrawn"))
    _db_scalar(f"insert into private.rate_events (user_id, kind) select '{w.id}', 'application' "
               "from generate_series(1, 40)")
    r = set_status(w, app["id"], "pending")
    assert r.status_code == 429 and r.json()["hint"] == "rate_limit" and r.json()["details"] == "application", r.text


def test_a_new_account_files_fifteen_reports_and_thirty_comments_an_hour():
    reporter = worker()
    for _ in range(15):
        ok(post("reports", {"target_kind": "user", "target_id": worker().id, "reason": "spam"}, reporter), 201)
    r = post("reports", {"target_kind": "user", "target_id": worker().id, "reason": "spam"}, reporter)
    assert r.status_code == 429, r.text
    assert r.json()["hint"] == "rate_limit" and r.json()["details"] == "report" and r.json()["message"] == FAST

    commenter, author = worker(), worker()
    p = ok(post("posts", {"body": "Diskuse"}, author), 201)[0]
    for i in range(30):
        ok(post("post_comments", {"post_id": p["id"], "body": f"Komentar {i}"}, commenter), 201)
    r = post("post_comments", {"post_id": p["id"], "body": "Jeste jeden"}, commenter)
    assert r.status_code == 429, r.text
    assert r.json()["hint"] == "rate_limit" and r.json()["details"] == "comment"
