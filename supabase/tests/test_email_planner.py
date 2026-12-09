"""Planning notification emails (20261216000100_email_sending.sql).

Which notifications wait for an email, when a person's group of them is due
(wait, quiet hours, gaps, six a day, priority) and how many emails the quota
leaves room for. Every function takes the time to plan for, so the tests
pass a time of their own instead of waiting.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
from datetime import datetime, timedelta, timezone

import pytest

from email_kit import *

pytestmark = pytest.mark.usefixtures("email_env")


# ----------------------------------------------------------------------------
# which notifications are waiting
# ----------------------------------------------------------------------------

def test_mapped_unread_recent_and_wanted_only():
    e, w = proven(role="employer", age=None), proven()
    job = new_job(e); ok(apply(w, job)); ok(set_status(e, app_id(w, job), "accepted"))
    now = anchor()
    for n in notes(e) + notes(w): set_created(n["id"], now - timedelta(minutes=30))
    assert [c["grp"] for c in cands(e, now)] == ["applications"] and [c["grp"] for c in cands(w, now)] == ["applications"]
    service_patch("notifications", {"read": True}, user_id=w.id)
    assert cands(w, now) == []                                            # read in the meantime
    set_config(sending_since=now - timedelta(days=5))                     # so only the 3-day rule can exclude it
    for n in notes(e): set_created(n["id"], now - timedelta(days=3, minutes=-1))
    assert len(cands(e, now)) == 1                                        # 2 days 23:59 old: still waiting
    for n in notes(e): set_created(n["id"], now - timedelta(days=3, minutes=1))
    assert cands(e, now) == []                                            # older than 3 days


def test_a_notification_from_later_than_the_planned_time_does_not_wait_yet():
    e, w = proven(role="employer", age=None), proven()
    ok(apply(w, new_job(e)))
    now = anchor()
    age_all(e, now + timedelta(minutes=1))
    assert cands(e, now) == []
    assert len(cands(e, now + timedelta(minutes=1))) == 1


def test_nothing_from_before_switch_on_or_for_off_groups_or_bad_addresses():
    e, w = proven(role="employer", age=None), proven()
    job = new_job(e); ok(apply(w, job)); ok(set_status(e, app_id(w, job), "accepted"))
    now = anchor()
    age_all(e, now - timedelta(minutes=30)); age_all(w, now - timedelta(minutes=30))
    assert len(cands(e, now)) == 1 and len(cands(w, now)) == 1
    set_config(sending_since=now - timedelta(minutes=30))                 # made at switch-on, not after it
    assert cands(e, now) == [] and cands(w, now) == []
    set_config(sending_since=None)                                        # never switched on
    assert cands(e, now) == []
    set_config(sending_since=now - timedelta(days=1))
    assert len(cands(e, now)) == 1
    tok = db_scalar(f"select private.email_stop_token('{e.id}')")
    ok(rpc("email_unsubscribe", {"p_token": tok, "p_group": "applications"}, None))
    assert cands(e, now) == []                                            # group off
    due_account_note(e, now - timedelta(minutes=10))
    assert [c["grp"] for c in cands(e, now)] == ["account"]               # the other groups are still on
    db_scalar(f"update auth.users set email = 'x-{w.id[:8]}@example.com' where id = '{w.id}'")
    assert cands(w, now) == []                                            # reserved address
    u = proven()
    due_account_note(u, now - timedelta(minutes=10))
    assert len(cands(u, now)) == 1
    db_scalar(f"update auth.users set confirmation_sent_at = null where id = '{u.id}'")
    assert cands(u, now) == []                                            # address never proven


def test_unmapped_kinds_never_wait():
    e, gone, stays = proven(role="employer", age=None), proven(), proven()
    job = new_job(e, title="Doucovani", payment_type="hourly", payment=150)
    ok(apply(gone, job)); ok(apply(stays, job))
    ok(set_status(gone, app_id(gone, job), "withdrawn"))                                 # Application withdrawn
    ok(patch("jobs", {"payment": 120}, e, params={"id": f"eq.{job['id']}"}))              # Pay changed
    for r in (worker(), worker(), worker()):                                              # Job on hold / hidden
        ok(post("reports", {"target_kind": "job", "target_id": job["id"], "reason": "scam"}, r), 201)
    now = anchor()
    for u in (e, gone, stays): age_all(u, now - timedelta(minutes=30))
    seen = {n["id"]: (n["kind"], n["title"]) for u in (e, gone, stays) for n in notes(u)}
    assert {("application_withdrawn", "Application withdrawn"), ("job", "Pay changed"),
            ("job_hidden", "Job on hold")} <= set(seen.values())
    assert cands(stays, now) == [] and cands(gone, now) == []
    assert sorted(seen[c["notification_id"]] for c in cands(e, now)) == \
        [("application", "New application"), ("application", "New application"),
         ("job_hidden", "Job hidden after reports")]


def _block(blocker, blocked):
    ok(post("blocked_users", {"blocked_id": blocked.id}, blocker), 201)


def _unblock(blocker, blocked):
    ok(patch("blocked_users", {"deleted": True}, blocker, params={"blocked_id": f"eq.{blocked.id}"}))


@pytest.mark.parametrize("case", ["actor", "conversation_partner", "job_employer"])
def test_blocked_sender_left_out(case):
    e, w = proven(role="employer", age=None), proven()
    now = anchor()
    if case == "actor":                       # who applied
        ok(apply(w, new_job(e)))
        recipient, sender = e, w
    elif case == "conversation_partner":      # a message notification without an actor
        send_message(e, w, "Dobrý den")
        db_scalar("set session_replication_role = replica; update public.notifications set actor_id = null "
                  f"where user_id = '{w.id}' and kind = 'message'")
        recipient, sender = w, e
    else:                                     # the employer whose job answered
        job = new_job(e); ok(apply(w, job)); ok(set_status(e, app_id(w, job), "accepted"))
        service_patch("notifications", {"read": True}, user_id=e.id)
        recipient, sender = w, e
    age_all(recipient, now - timedelta(minutes=30))
    assert len(cands(recipient, now)) == 1
    _block(recipient, sender)
    assert cands(recipient, now) == []
    _unblock(recipient, sender)
    assert len(cands(recipient, now)) == 1
    _block(sender, recipient)
    assert cands(recipient, now) == []


def test_a_message_whose_chat_is_gone_is_not_emailed():
    a, b = proven(age=30), proven(age=25)
    send_message(a, b, "x"); now = anchor(); age_all(b, now - timedelta(minutes=20))
    assert len(cands(b, now)) == 1
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, a)) == "deleted"
    assert cands(b, now) == []


def test_one_email_per_chat_until_it_is_opened():
    a, b = proven(), proven()
    conv = send_message(a, b, "1")
    now = anchor(); age_all(b, now - timedelta(minutes=20))
    first = cands(b, now)[0]["notification_id"]
    fake_sent_email(b, "messages", [first], now)
    send_message(a, b, "2"); age_all(b, now - timedelta(minutes=5), only_new=True)
    assert cands(b, now) == []
    ok(patch("notifications", {"read": True}, b, params={"kind": "eq.message", "link_id": f"eq.{conv}"}))
    send_message(a, b, "3"); age_all(b, now - timedelta(minutes=5), only_new=True)
    assert len(cands(b, now)) == 1
