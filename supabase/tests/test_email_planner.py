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


# ----------------------------------------------------------------------------
# when a group is due
# ----------------------------------------------------------------------------

def _note(grp, dt):
    """A new proven account with one waiting notification of `grp` dated `dt`;
    returns (account, notification id)."""
    if grp == "applications":
        e = proven(role="employer", age=None)
        return e, due_application_note(e, dt)
    if grp == "messages":
        a, b = proven(), proven()
        send_message(a, b, "Dobrý den")
        nid = notes(b, "message")[0]["id"]
        set_created(nid, dt)
        return b, nid
    u = proven()
    return u, due_account_note(u, dt)


def _due_groups(user, now):
    return [d["grp"] for d in due(now) if d["user_id"] == user.id]


@pytest.mark.parametrize("grp,wait", [("applications", 10), ("messages", 15), ("account", 5)])
def test_wait_times_per_group(grp, wait):
    now = anchor()
    u, nid = _note(grp, now - timedelta(minutes=wait) + timedelta(seconds=1))
    assert _due_groups(u, now) == []
    set_created(nid, now - timedelta(minutes=wait))
    assert _due_groups(u, now) == [grp]


@pytest.mark.parametrize("grp,gap", [("applications", 3), ("messages", 3), ("account", 1)])
def test_gaps_three_hours_and_one_hour_for_account(grp, gap):
    now = anchor(hour=15)
    u, _ = _note(grp, now - timedelta(minutes=30))
    eid = fake_sent_email(u, grp, [], now - timedelta(hours=gap) + timedelta(minutes=1))
    assert _due_groups(u, now) == []
    db_scalar(f"update private.emails set created_at = {ts(now - timedelta(hours=gap))}, updated_at = now() "
              f"where id = '{eid}'")
    assert _due_groups(u, now) == [grp]
    db_scalar(f"update private.emails set created_at = {ts(now - timedelta(minutes=10))}, state = 'failed', "
              f"updated_at = now() where id = '{eid}'")
    assert _due_groups(u, now) == [grp]                       # an email that failed leaves no gap


def test_the_group_holds_every_waiting_item_and_dates_it_by_the_oldest():
    now = anchor()
    e = proven(role="employer", age=None)
    old = due_application_note(e, now - timedelta(minutes=11))
    young = due_application_note(e, now - timedelta(minutes=1))
    got = [d for d in due(now) if d["user_id"] == e.id]
    assert len(got) == 1 and sorted(got[0]["notification_ids"]) == sorted([old, young])
    assert datetime.fromisoformat(got[0]["oldest"]) == now - timedelta(minutes=11)
    assert got[0]["priority"] == 3


def test_daily_cap_counts_groups_due_in_the_same_run():
    u = proven(role="employer", age=None)
    now = anchor(hour=15)
    for h in range(5): fake_sent_email(u, "messages", [], now - timedelta(hours=5 - h, minutes=1))  # another group: no gap
    due_account_note(u, now - timedelta(minutes=6)); due_application_note(u, now - timedelta(minutes=11))
    assert [d["grp"] for d in due(now) if d["user_id"] == u.id] == ["account"]
    db_scalar(f"update private.emails set created_at = {ts(now - timedelta(days=1))}, updated_at = now() "
              f"where user_id = '{u.id}'")
    assert [d["grp"] for d in due(now) if d["user_id"] == u.id] == ["account", "applications"]


def test_a_group_not_yet_due_does_not_take_the_last_slot():
    u = proven(role="employer", age=None)
    now = anchor(hour=15)
    for h in range(5): fake_sent_email(u, "messages", [], now - timedelta(hours=5 - h, minutes=1))
    due_account_note(u, now - timedelta(minutes=2))          # account waits 5 minutes: not eligible yet
    due_application_note(u, now - timedelta(minutes=11))
    assert [d["grp"] for d in due(now) if d["user_id"] == u.id] == ["applications"]


def test_six_a_day_is_counted_on_the_prague_date():
    u = proven(role="employer", age=None)
    now = anchor(hour=7, minute=30)
    for h in range(6): fake_sent_email(u, "messages", [], now - timedelta(hours=8 + h))   # yesterday in Prague
    due_application_note(u, now - timedelta(minutes=11))
    assert _due_groups(u, now) == ["applications"]
    db_scalar(f"update private.emails set created_at = created_at + interval '7 hours', updated_at = now() "
              f"where user_id = '{u.id}'")                                                  # 00:30 to 05:30 today
    assert _due_groups(u, now) == []


@pytest.mark.parametrize("utc,quiet", [("2030-03-30 05:30Z", True), ("2030-03-31 05:30Z", False),
                                       ("2030-01-15 20:30Z", True), ("2030-01-15 19:59Z", False),
                                       ("2030-07-15 18:59Z", False), ("2030-07-15 19:00Z", True)])
def test_quiet_hours_follow_prague_time_across_dst(utc, quiet):
    u = proven()
    now = datetime.fromisoformat(utc.replace("Z", "+00:00"))
    set_config(sending_since=now - timedelta(days=1))
    due_account_note(u, now - timedelta(minutes=30))
    assert any(d["user_id"] == u.id for d in due(now)) is (not quiet)


def test_priority_order():
    now = anchor()
    ua, _ = _note("applications", now - timedelta(minutes=40))
    um, _ = _note("messages", now - timedelta(minutes=30))
    uc, _ = _note("account", now - timedelta(minutes=20))
    mine = [(d["user_id"], d["grp"], d["priority"]) for d in due(now) if d["user_id"] in (ua.id, um.id, uc.id)]
    assert mine == [(uc.id, "account", 1), (um.id, "messages", 2), (ua.id, "applications", 3)]


# ----------------------------------------------------------------------------
# quota
# ----------------------------------------------------------------------------

def _left(now):
    v = db_scalar(f"select private.email_quota_left({ts(now)})")
    return None if v == "" else int(v)


def _email_now(state, dt):
    db_scalar("insert into private.emails (user_id, grp, item_count, state, created_at) "
              f"values (null, 'account', 1, '{state}', {ts(dt)})")


def test_unlimited_when_both_limits_are_null():
    assert _left(anchor()) is None


def test_daily_window_counts_account_emails_and_keeps_the_reserve():
    now = datetime.now(timezone.utc) + timedelta(minutes=1)   # so accounts made below fall inside the window
    set_config(daily_limit=10_000_000, monthly_limit=None, daily_reserve=25)
    used = 10_000_000 - 25 - _left(now)
    set_config(daily_limit=used + 25 + 3)
    assert _left(now) == 3
    _email_now("failed", now - timedelta(minutes=5))
    assert _left(now) == 3                         # an email that failed was not sent
    _email_now("sending", now - timedelta(hours=23, minutes=59))
    assert _left(now) == 2                         # a test email (no account) counts too
    u = proven()                                   # confirmation_sent_at = now(): one account email
    assert _left(now) == 1
    db_scalar(f"update auth.users set email_change_sent_at = now() where id = '{u.id}'")
    assert _left(now) == 0                         # a secure change sends two; never below 0
    assert _left(now + timedelta(hours=25)) == used + 3   # nothing (auth or ours) lies in that later window


def test_monthly_window_is_31_days_and_the_smaller_side_wins():
    now = datetime.now(timezone.utc) + timedelta(minutes=1)
    set_config(daily_limit=None, monthly_limit=10_000_000, monthly_reserve=400)
    used = 10_000_000 - 400 - _left(now)
    set_config(monthly_limit=used + 400 + 1)
    assert _left(now) == 1
    set_config(daily_limit=10_000_000)
    assert _left(now) == 1                         # the smaller side wins
    set_config(daily_limit=None)
    _email_now("sent", now - timedelta(days=30))
    assert _left(now) == 0
    db_scalar("update private.emails set created_at = created_at - interval '1 day 1 minute', updated_at = now() "
              f"where user_id is null and created_at = {ts(now - timedelta(days=30))}")
    assert _left(now) == 1                         # 31 days and a minute ago: outside the window
    assert _left(now + timedelta(days=32)) == used + 1
