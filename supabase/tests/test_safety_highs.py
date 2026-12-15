"""A deleted job keeps its chats, a limited account under 18 is limited too, and
job edits are no free channel to applicants (20261227000000_safety_highs.sql).

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import uuid

import pytest

from test_backend import (worker, employer, new_job, new_job_body, apply, set_status, get, post, patch, ok, notifications, hint,
                          start_chat, say, rpc, _svc, _db_scalar, _service_get, _report, _headers, URL, S,
                          complete_application, PASSWORD, _ts)
from test_admins import make_admin
from test_moderators import make_moderator
from test_scheduling import apply_twice, function_bodies, d
from email_kit import email_env, proven, items, compose_for  # noqa: F401 (email_env is a fixture)

FILE = "supabase/migrations/20261227000000_safety_highs.sql"


# ----------------------------------------------------------------------------
# helpers
# ----------------------------------------------------------------------------

def restricted(user, how="reports"):
    """Limit the account: three people report it, a moderator upholds one
    report about it, or an admin limits it."""
    if how == "reports":
        for _ in range(3):
            _report(worker(), "user", user.id)
    elif how == "moderator":
        _report(worker(30), "user", user.id)
        ok(rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": user.id, "p_decision": "uphold"},
               make_moderator(worker(30))))
    else:
        ok(rpc("admin_set_restricted", {"p_user": user.id, "p_on": True, "p_reason": "Test"}, make_admin(worker(30))))
    assert _db_scalar(f"select private.is_restricted('{user.id}')") == "t"
    return user


def check(user, other):
    return ok(post("rpc/contact_check", {"p_other": other.id}, user))["refusal"]


def delete_job(user, job):
    return S.delete(f"{URL}/rest/v1/jobs", headers=_headers(user), params={"id": f"eq.{job['id']}"})


def conv_row(conv):
    rows = _service_get("conversations", id=f"eq.{conv['id']}")
    return rows[0] if rows else None


def message_ids(conv):
    return sorted(m["id"] for m in _service_get("messages", conversation_id=f"eq.{conv['id']}"))


def notes(user, kind):
    return [n for n in notifications(user) if n["kind"] == kind]


def two_chats(e, kid, job):
    """A general chat and a chat about the job between employer and applicant,
    both with messages. Returns (general, job chat, the employer's message in
    the job chat)."""
    general = ok(start_chat(e, kid), 201)[0]
    about = ok(start_chat(e, kid, job), 201)[0]
    ok(say(e, general, "Dobry den"), 201)
    ok(say(kid, general, "Dobry den"), 201)
    msg = ok(say(e, about, "Napis mi na WhatsApp"), 201)[0]
    ok(say(kid, about, "Ne, dekuji"), 201)
    return general, about, msg


# ----------------------------------------------------------------------------
# 1. a deleted job keeps every chat about it
# ----------------------------------------------------------------------------

@pytest.mark.parametrize("by", ["owner", "admin"])
def test_deleting_a_job_keeps_its_chat_when_the_pair_also_has_a_general_one(by):
    e, kid = employer(name="Firma Mazaci"), worker(15, name="Jana Mlada")
    job = new_job(e, title=f"Smazana {uuid.uuid4().hex[:6]}")
    ok(apply(kid, job), 201)
    general, about, msg = two_chats(e, kid, job)
    before_general, before_about = message_ids(general), message_ids(about)
    assert len(before_about) == 2
    _report(kid, "message", msg["id"])

    if by == "owner":
        assert [j["id"] for j in ok(delete_job(e, job))] == [job["id"]]
    else:
        ok(rpc("admin_delete_job", {"p_job": job["id"], "p_reason": "Nevhodna nabidka"}, make_admin(worker(30))))
    assert _service_get("jobs", id=f"eq.{job['id']}") == []

    # Both chats and every message stay; the job's chat remembers the job.
    kept = conv_row(about)
    assert kept is not None and kept["job_id"] is None and kept["former_job_id"] == job["id"]
    assert conv_row(general)["former_job_id"] is None and conv_row(general)["job_id"] is None
    assert message_ids(about) == before_about and message_ids(general) == before_general
    # Both people still read it, and may still write in it.
    for u in (e, kid):
        assert {c["id"] for c in ok(get("conversations", u))} >= {general["id"], about["id"]}
    ok(say(kid, about, "Jeste neco"), 201)
    # The report keeps its evidence: the text and the account.
    row = ok(_svc("GET", "moderation_queue", params={"target_kind": "eq.message", "target_id": f"eq.{msg['id']}"}))
    assert len(row) == 1 and row[0]["account_id"] == e.id and "WhatsApp" in row[0]["content"]


def test_a_job_chat_without_a_general_one_becomes_the_general_chat_as_before():
    e, w = employer(), worker()
    job = new_job(e)
    about = ok(start_chat(e, w, job), 201)[0]
    ok(say(w, about), 201)
    ok(delete_job(e, job))
    kept = conv_row(about)
    assert kept["job_id"] is None and kept["former_job_id"] is None
    # ... so it is their general chat: a second one is a conflict.
    assert start_chat(w, e).status_code == 409


def test_after_a_job_is_deleted_the_pair_keeps_one_general_chat_and_may_chat_about_other_jobs():
    e, w = employer(), worker()
    job, other = new_job(e), new_job(e)
    general, about, _ = two_chats(e, w, job)
    ok(delete_job(e, job))
    # The kept chat doesn't count as the general one.
    assert start_chat(w, e).status_code == 409
    found = ok(get("conversations", w, params={"user_a": f"eq.{min(e.id, w.id)}", "user_b": f"eq.{max(e.id, w.id)}",
                                               "job_id": "is.null", "former_job_id": "is.null"}))
    assert [c["id"] for c in found] == [general["id"]]
    ok(start_chat(w, e, other), 201)


def test_reported_messages_in_a_deleted_jobs_chats_still_count_toward_the_limit():
    e = employer(name="Firma Trikrat")
    job = new_job(e)
    kids = [worker(15) for _ in range(3)]
    msgs = []
    for kid in kids:
        ok(apply(kid, job), 201)
        msgs.append(two_chats(e, kid, job)[2])
    _report(kids[0], "message", msgs[0]["id"])
    _report(kids[1], "message", msgs[1]["id"])
    ok(delete_job(e, job))
    assert _db_scalar(f"select private.account_reporters('{e.id}')") == "2"
    assert _db_scalar(f"select private.is_restricted('{e.id}')") == "f"
    # A third reporter limits the account, as if nothing had been deleted.
    _report(kids[2], "message", msgs[2]["id"])
    assert _db_scalar(f"select private.is_restricted('{e.id}')") == "t"
    assert notes(e, "account_restricted")


def test_a_deleted_jobs_chats_never_go_with_it():
    # The foreign key no longer deletes a chat with its job: a job deleted
    # however (the operator too) leaves its chats.
    assert _db_scalar("select confdeltype from pg_constraint "
                      "where conname = 'conversations_job_id_fkey' and conrelid = 'public.conversations'::regclass") \
        == "n"
    e, w = employer(), worker()
    job = new_job(e)
    general, about, _ = two_chats(e, w, job)
    ok(_svc("DELETE", "jobs", params={"id": f"eq.{job['id']}"}))
    assert conv_row(about)["former_job_id"] == job["id"] and len(message_ids(about)) == 2


def test_a_chat_is_about_a_job_of_one_of_the_two():
    e, w, w2, stranger_employer = employer(), worker(), worker(), employer()
    job = new_job(stranger_employer)
    # Two people can't tie their chat to someone else's job ...
    r = start_chat(w, w2, job)
    assert r.status_code == 403, r.text
    r = start_chat(e, w, job)
    assert r.status_code == 403, r.text
    # ... but an applicant writes about the employer's job, and the employer
    # about their own job, a draft too.
    ok(start_chat(w, stranger_employer, job), 201)
    draft = new_job(e, status="draft")
    ok(start_chat(e, w, draft), 201)
    # A deleted job's id can't be set by a client.
    a, b = sorted([w.id, w2.id])
    r = post("conversations", {"user_a": a, "user_b": b, "former_job_id": job["id"]}, w)
    assert r.status_code == 403, r.text
    conv = ok(start_chat(w, w2), 201)[0]
    r = patch("conversations", {"former_job_id": job["id"]}, w, params={"id": f"eq.{conv['id']}"})
    assert r.status_code == 403, r.text
    assert conv_row(conv)["former_job_id"] is None



def test_only_a_new_message_moves_a_chat_up():
    """A client's own last_message_at is kept out: nobody pins a chat at the
    top of the other person's list without writing (a limited account toward
    a minor included)."""
    e, kid = employer(), worker(15)
    job = new_job(e)
    ok(apply(kid, job), 201)
    conv = ok(start_chat(kid, e, job), 201)[0]
    m = ok(say(kid, conv, "Dobry den"), 201)[0]
    before = conv_row(conv)["last_message_at"]
    assert before is not None
    restricted(e)
    assert say(e, conv, "Napis mi").status_code == 403
    for user in (e, kid):
        r = patch("conversations", {"last_message_at": "2099-12-31T23:59:00Z"}, user,
                  params={"id": f"eq.{conv['id']}"})
        assert r.status_code in (200, 204), r.text
        assert conv_row(conv)["last_message_at"] == before
    # A new message still moves it.
    m2 = ok(say(kid, conv, "Uz nic"), 201)[0]
    assert _ts(conv_row(conv)["last_message_at"]) == _ts(m2["created_at"]) > _ts(m["created_at"])

def _job_again(e, job_id, again):
    """The job under job_id; the second time put back by the server (a client
    can't reuse a deleted job's id: item 9)."""
    if not again:
        return new_job(e, id=job_id)
    assert post("jobs", {**new_job_body(), "id": job_id}, e).status_code == 409
    return ok(_svc("POST", "jobs", {**new_job_body(), "id": job_id, "employer_id": e.id}))[0]


def test_a_job_whose_id_was_used_again_can_be_deleted_again():
    # A deleted job's id can come back (from the server); its second deletion
    # keeps that chat too, by the owner, an admin or with the owner's account.
    e, w = employer(), worker()
    general = ok(start_chat(e, w), 201)[0]
    ok(say(w, general), 201)

    def chat_about(job):
        c = ok(start_chat(e, w, job), 201)[0]
        ok(say(e, c, "Dobry den"), 201)
        ok(say(w, c, "Dobry den"), 201)
        return c

    for by in ("owner", "admin"):
        job_id = str(uuid.uuid4())
        kept = []
        for again in (False, True):
            job = _job_again(e, job_id, again)
            assert job["id"] == job_id
            kept.append(chat_about(job))
            if by == "owner" or not again:
                assert [j["id"] for j in ok(delete_job(e, job))] == [job_id]
            else:
                ok(rpc("admin_delete_job", {"p_job": job_id, "p_reason": "Nevhodna nabidka"}, make_admin(worker(30))))
            assert _service_get("jobs", id=f"eq.{job_id}") == []
        for c in kept:
            assert conv_row(c)["former_job_id"] == job_id and len(message_ids(c)) == 2
    assert conv_row(general)["former_job_id"] is None
    # ... and the account still goes with such a job.
    job_id = str(uuid.uuid4())
    for again in (False, True):
        job = _job_again(e, job_id, again)
        chat_about(job)
        if not again:
            ok(delete_job(e, job))
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, e)) == "deleted"


# ----------------------------------------------------------------------------
# 2. a limited account under 18 can't message anyone under 18
# ----------------------------------------------------------------------------

@pytest.mark.parametrize("how", ["reports", "admin"])
def test_a_limited_account_under_18_is_refused_toward_minors(how):
    teen, kid, kid2, adult = worker(16, name="Self Declared"), worker(15), worker(15), worker(30)
    conv = ok(start_chat(teen, kid), 201)[0]
    ok(say(teen, conv), 201)
    adult_conv = ok(start_chat(teen, adult), 201)[0]
    assert check(teen, kid2) is None
    restricted(teen, how)

    # In an existing chat ...
    r = say(teen, conv)
    assert r.status_code == 403 and hint(r) == "restricted", r.text
    # ... and contact_check says so. Someone under 18 they have nothing to
    # do with isn't visible to them at all: a new chat or a check gets the
    # answer a missing account gets (20261228000200_teen_friction.sql).
    r = start_chat(teen, kid2)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    assert ok(get("conversations", kid2)) == []
    assert check(teen, kid) == "restricted"
    assert check(teen, kid2) == "unavailable"
    # Adults are still fine, and the young people may still write to them.
    assert check(teen, adult) is None
    ok(say(teen, adult_conv), 201)
    ok(say(kid, conv, "Ahoj"), 201)
    assert check(kid, teen) is None


def test_an_unlimited_account_under_18_still_writes_to_anyone():
    teen, kid = worker(16), worker(15)
    assert check(teen, kid) is None
    conv = ok(start_chat(teen, kid), 201)[0]
    ok(say(teen, conv), 201)
    # One message, then a reply first (20261228000200_teen_friction.sql) ...
    r = say(teen, conv)
    assert r.status_code == 403 and hint(r) == "teen_reply_needed", r.text
    ok(say(kid, conv, "Ahoj"), 201)
    for _ in range(4):
        ok(say(teen, conv), 201)   # ... and then no limit but the rate


def test_a_limited_young_accounts_contact_checks_count_as_an_adults_do():
    # Unlimited, a young caller's answer is always null and never counted ...
    teen = worker(16)
    for _ in range(14):
        assert check(teen, worker(15)) is None
    # ... limited, every answer about someone new counts, so the answer
    # (restricted toward someone under 18) can't sort profiles without limit.
    teen = restricted(worker(16))
    answers, refused = [], 0
    for i in range(30):
        other = worker(15 if i % 2 else 30)
        r = post("rpc/contact_check", {"p_other": other.id}, teen)
        if r.status_code == 429:
            refused += 1
            continue
        answers.append(ok(r)["refusal"])
    assert refused > 0 and len(answers) < 20, answers
    # Over the limit a new chat is 429 whoever it is with, as for an adult.
    for other in (worker(15), worker(30)):
        r = start_chat(teen, other)
        assert r.status_code == 429, r.text


def test_a_limited_young_accounts_new_chats_count():
    teen, kid, adult = restricted(worker(16)), worker(15), worker(30)
    before = int(_db_scalar(f"select count(*) from private.rate_events where user_id = '{teen.id}' "
                            f"and kind = 'contact_check'"))
    # Someone under 18 they have nothing to do with: "unavailable", counted
    # the same (20261228000200_teen_friction.sql).
    r = start_chat(teen, kid)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    ok(start_chat(teen, adult), 201)
    after = int(_db_scalar(f"select count(*) from private.rate_events where user_id = '{teen.id}' "
                           f"and kind = 'contact_check'"))
    assert after == before + 1


def test_a_limited_adult_is_refused_as_before():
    e, kid, adult = employer(), worker(15), worker(30)
    ok(apply(kid, new_job(e)), 201)
    conv = ok(start_chat(e, kid), 201)[0]
    ok(say(e, conv), 201)
    restricted(e)
    r = say(e, conv)
    assert r.status_code == 403 and hint(r) == "restricted", r.text
    assert check(e, kid) == "restricted"
    assert check(e, adult) is None
    ok(say(e, ok(start_chat(e, adult), 201)[0]), 201)


# ----------------------------------------------------------------------------
# 3. job edits: no free text from a limited employer, and a limit for everyone
# ----------------------------------------------------------------------------

def applied(kid_age=15, title=None, **job):
    e, kid, adult = employer(name="Firma Upravy"), worker(kid_age, name="Eva Mlada"), worker(30, name="Petr Dospely")
    job = new_job(e, title=title or f"Nabidka {uuid.uuid4().hex[:6]}", **job)
    ok(apply(kid, job), 201)
    ok(apply(adult, job), 201)
    return e, kid, adult, job


def edit(e, job, **fields):
    return ok(patch("jobs", fields, e, params={"id": f"eq.{job['id']}"}))


def mod_edit(job, **fields):
    return ok(rpc("admin_update_job", {"p_job": job["id"], "p_patch": fields, "p_reason": "Test"},
                  make_admin(worker(30))))


def test_a_limited_employers_pay_and_close_notices_to_a_minor_carry_no_title():
    title = "Napis mi na Snapchat jana_2009"
    e, kid, adult, job = applied(title=title)
    restricted(e)
    # (A limited employer can't change the pay here now: jobs_text_lock. A
    # moderator's change is told as the employer's.)
    mod_edit(job, payment=200)
    edit(e, job, status="closed")
    pay, closed = notes(kid, "job"), notes(kid, "job_closed")
    assert [n["body"] for n in pay] == ["The pay for a job you applied to has changed."], pay
    assert [n["body"] for n in closed] == [
        "A job you applied to is no longer taking applications. The employer can still accept yours, "
        "or you can withdraw it from My applications."]
    assert all(title not in n["body"] and n["link_id"] == job["id"] for n in pay + closed)
    # An adult applicant reads the title as before.
    assert all(title in n["body"] for n in notes(adult, "job") + notes(adult, "job_closed"))
    assert len(notes(adult, "job")) == 1 and len(notes(adult, "job_closed")) == 1


def test_a_limited_employers_age_and_removal_notices_to_a_minor_carry_no_title():
    title = "Zavolej mi 777 123 456"
    e, kid, adult, job = applied(title=title)
    kid2 = worker(15)
    job2 = new_job(e, title=title)
    ok(apply(kid2, job2), 201)
    restricted(e)
    edit(e, job, min_age=18)
    assert [n["body"] for n in notes(kid, "application_status")] == [
        "A job you applied to is now only open to people aged 18 or over, so your application was closed."]
    ok(delete_job(e, job2))
    assert [n["body"] for n in notes(kid2, "job_removed")] == [
        "A job you applied to was removed by the employer, so your application was closed."]


def test_an_unlimited_employers_notices_keep_the_title():
    title = f"Hlidani {uuid.uuid4().hex[:6]}"
    e, kid, adult, job = applied(title=title)
    edit(e, job, payment=210)
    edit(e, job, status="closed")
    for u in (kid, adult):
        assert [title in n["body"] for n in notes(u, "job") + notes(u, "job_closed")] == [True, True]


def test_pay_and_close_notices_are_limited_to_one_a_day_per_job_and_applicant():
    e, kid, adult, job = applied()
    for pay in (151, 152, 153, 154):
        edit(e, job, payment=pay)
    for status in ("closed", "open", "closed", "open", "closed"):
        edit(e, job, status=status)
    for u in (kid, adult):
        assert len(notes(u, "job")) == 1, notes(u, "job")
        assert len(notes(u, "job_closed")) == 1, notes(u, "job_closed")
    # The one "Pay changed" says the pay as it is now.
    assert notes(adult, "job")[0]["body"].endswith(" 154 Kč/h."), notes(adult, "job")
    # Another job of the same employer is told on its own.
    job2 = new_job(e)
    ok(apply(adult, job2), 201)
    edit(e, job2, payment=170)
    assert len(notes(adult, "job")) == 2
    # A day later, the next change is told again.
    # (created_at keeps its value on an update unless the triggers are off.)
    _db_scalar(f"set session_replication_role = replica; "
               f"update public.notifications set created_at = created_at - interval '25 hours' "
               f"where user_id = '{adult.id}' and link_id = '{job['id']}'")
    edit(e, job, payment=160)
    edit(e, job, status="open")
    edit(e, job, status="closed")
    assert len(notes(adult, "job")) == 3 and len(notes(adult, "job_closed")) == 2


def test_the_nightly_close_is_not_held_back_by_an_employers_close():
    e, kid, adult, job = applied()
    edit(e, job, status="closed")
    edit(e, job, status="open")
    _db_scalar(f"select set_config('gigvanta.closing_for_end', 'on', false); "
               f"update public.jobs set status = 'closed' where id = '{job['id']}'")
    bodies = [n["body"] for n in notes(adult, "job_closed")]
    assert len(bodies) == 2 and bodies[1].endswith("Its last day has passed."), bodies


def test_a_pay_cut_after_the_last_notice_was_read_is_told_again():
    e, kid, adult, job = applied()
    edit(e, job, payment=400)
    first = notes(adult, "job")
    assert len(first) == 1
    ok(patch("notifications", {"read": True}, adult, params={"id": f"eq.{first[0]['id']}"}))
    edit(e, job, payment=90)
    after = notes(adult, "job")
    assert [(n["body"].endswith(" 400 Kč/h."), n["read"]) for n in after] == [(True, True), (False, False)], after
    assert after[1]["body"].endswith(" 90 Kč/h.")
    # The minor read nothing, and is told of the cut by a new notice too.
    assert [n["body"].rsplit(" now ", 1)[1] for n in notes(kid, "job")] == ["400 Kč/h.", "90 Kč/h."]


def test_a_limited_employers_status_and_shortlist_notices_to_a_minor_carry_no_title():
    title = "Napis mi na WhatsApp 777 123 456"
    e, kid, adult, job = applied(title=title)
    kid_app = _service_get("applications", job_id=f"eq.{job['id']}", worker_id=f"eq.{kid.id}")[0]
    adult_app = _service_get("applications", job_id=f"eq.{job['id']}", worker_id=f"eq.{adult.id}")[0]
    restricted(e)
    for app in (kid_app, adult_app):
        ok(patch("applications", {"shortlisted_at": "now()"}, e, params={"id": f"eq.{app['id']}"}))
        ok(set_status(e, app["id"], "accepted"))
        ok(set_status(e, app["id"], "rejected"))
    assert [(n["title"], n["body"]) for n in notes(kid, "application_status")] == [
        ("Shortlisted", "A job you applied to: shortlisted"),
        ("Application accepted", "A job you applied to: accepted"),
        ("Place cancelled", "The employer cancelled your place on a job you applied to."),
    ]
    assert all(n["link_id"] == job["id"] for n in notes(kid, "application_status"))
    assert [title in n["body"] for n in notes(adult, "application_status")] == [True, True, True]

    # Work under way: started, completed, and the work cancelled.
    kid2 = worker(15)
    job2, app2 = complete_application(e, kid2, title=title)
    job3 = new_job(e, title=title)
    app3 = ok(apply(kid2, job3), 201)[0]
    ok(set_status(e, app3["id"], "accepted"))
    ok(set_status(e, app3["id"], "in_progress"))
    ok(set_status(e, app3["id"], "cancelled"))
    bodies = [n["body"] for n in notes(kid2, "application_status")]
    assert bodies == ["A job you applied to: accepted", "A job you applied to: in progress",
                      "A job you applied to: completed", "A job you applied to: accepted",
                      "A job you applied to: in progress",
                      "The employer cancelled the work on a job you applied to."], bodies


def test_a_limited_employers_review_of_a_minor_carries_no_name_title_or_comment():
    e, kid = employer(name="Firma Hodnoceni"), worker(15, name="Jana Mlada")
    job, app = complete_application(e, kid, title="Napis mi na IG firma_x")
    ok(rpc("confirm_completed", {"p_application": app["id"]}, kid))
    restricted(e)
    r = post("reviews", {"job_id": job["id"], "target_id": kid.id, "rating": 5,
                         "comment": "Napis mi na WhatsApp 777 123 456"}, e)
    assert r.status_code == 403 and hint(r) == "comment_refused", r.text
    assert ok(get("reviews", kid, params={"target_id": f"eq.{kid.id}"})) == []
    # The stars alone go, and the notice names neither the reviewer nor the job.
    ok(post("reviews", {"job_id": job["id"], "target_id": kid.id, "rating": 4}, e), 201)
    review = notes(kid, "review")
    assert [(n["title"], n["body"]) for n in review] == [("New review", "You were rated 4/5 for a job.")]
    assert review[0]["actor_id"] == e.id and review[0]["link_id"] == job["id"]
    # The young person still reviews the employer, with a comment, as before.
    ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 3, "comment": "Dobre"}, kid), 201)
    assert [n["body"].endswith(' rated you 3/5 for "Napis mi na IG firma_x"') for n in notes(e, "review")] == [True]


def test_an_unlimited_employers_review_and_status_notices_keep_name_and_title():
    e, kid = employer(name="Firma Dobra"), worker(15)
    job, app = complete_application(e, kid, title="Hlidani deti")
    ok(rpc("confirm_completed", {"p_application": app["id"]}, kid))
    ok(post("reviews", {"job_id": job["id"], "target_id": kid.id, "rating": 5, "comment": "Super"}, e), 201)
    assert notes(kid, "review")[0]["body"] == 'Firma Dobra rated you 5/5 for "Hlidani deti"'
    assert all("Hlidani deti" in n["body"] for n in notes(kid, "application_status"))


@pytest.mark.parametrize("who", ["adult", "teen"])
def test_a_limited_account_cant_comment_on_a_minors_post(who):
    kid, grown = worker(15), worker(30)
    kid_post = ok(post("posts", {"body": "Hledam brigadu na leto"}, kid), 201)[0]
    grown_post = ok(post("posts", {"body": "Hledam brigadu"}, grown), 201)[0]
    u = employer(name="Pan Dospely") if who == "adult" else worker(16, name="Self Declared")
    old = ok(post("post_comments", {"post_id": kid_post["id"], "body": "Hezky den"}, u), 201)[0]
    restricted(u, "reports" if who == "adult" else "admin")
    before = len(notes(kid, "comment"))

    r = post("post_comments", {"post_id": kid_post["id"], "body": "Napis mi na WhatsApp 777 123 456"}, u)
    assert r.status_code == 403 and hint(r) == "restricted", r.text
    assert len(notes(kid, "comment")) == before
    # An old comment's text can't become a message either; it can still be deleted.
    r = patch("post_comments", {"body": "Napis mi na WhatsApp"}, u, params={"id": f"eq.{old['id']}"})
    assert r.status_code == 403 and hint(r) == "restricted", r.text
    ok(patch("post_comments", {"deleted": True}, u, params={"id": f"eq.{old['id']}"}))
    assert [c["body"] for c in ok(get("post_comments", kid, params={"post_id": f"eq.{kid_post['id']}"}))] \
        == ["[deleted]"]
    # An adult's post still takes the comment, as does the account's own post.
    ok(post("post_comments", {"post_id": grown_post["id"], "body": "Dobry den"}, u), 201)
    own = ok(post("posts", {"body": "Muj prispevek"}, u), 201)[0]
    ok(post("post_comments", {"post_id": own["id"], "body": "Doplneni"}, u), 201)
    # Someone who isn't limited still comments on the young person's post.
    ok(post("post_comments", {"post_id": kid_post["id"], "body": "Drzim palce"}, worker(30)), 201)


def rename(user, name):
    return patch("private_details", {"full_name": name}, user, params={"user_id": f"eq.{user.id}"})


def shown_name(reader, user):
    return ok(get("profiles", reader, params={"id": f"eq.{user.id}", "select": "display_name"}))[0]["display_name"]


@pytest.mark.parametrize("how", ["reports", "admin"])
def test_a_limited_account_cant_change_its_name(how):
    e, kid = employer(name="Karel Dospely"), worker(15)
    ok(say(kid, ok(start_chat(kid, e), 201)[0], "Dobry den"), 201)
    restricted(e, how)
    r = rename(e, "Napis mi na IG tajny_kamos 777123456")
    assert r.status_code == 403 and hint(r) == "name_locked", r.text
    assert shown_name(kid, e) == "Karel Dospely"
    # The rest of its details still save, the name unchanged among them, and
    # a shortened name is still its name.
    ok(patch("private_details", {"full_name": "Karel Dospely", "phone": "+420 777 000 111"}, e,
             params={"user_id": f"eq.{e.id}"}))
    ok(patch("profiles", {"private_profile": True}, e, params={"id": f"eq.{e.id}"}))
    assert shown_name(kid, e) == "Karel D."
    # A young limited account too.
    teen = restricted(worker(16, name="Self Declared"), "admin")
    assert hint(rename(teen, "Napis mi")) == "name_locked"
    # Lifted, the name can change again; an account that isn't limited, as before.
    ok(rpc("admin_set_restricted", {"p_user": e.id, "p_on": False, "p_reason": "Test"}, make_admin(worker(30))))
    ok(rename(e, "Karel Novy"))
    assert shown_name(kid, e) == "Karel N."   # (still shortened)
    other = worker(30, name="Petr Stary")
    ok(rename(other, "Petr Novy"))


def test_an_operators_clean_up_of_a_limited_accounts_name_reaches_every_notice():
    # (A first version of this file kept the old name in the notices of people
    # under 18, so an offending name an operator cleaned up stayed there.)
    e, kid, adult = employer(name="Napis mi na IG karel_77"), worker(15), worker(30)
    job = new_job(e)
    ok(apply(kid, job), 201)
    for u in (kid, adult):
        ok(say(e, ok(start_chat(e, u, job), 201)[0], "Dobry den, kdy muzete zacit?"), 201)
    restricted(e)
    # (The account can't change it itself: the service can, an operator say.)
    ok(_svc("PATCH", "private_details", {"full_name": "Karel Novak"}, params={"user_id": f"eq.{e.id}"}))
    for u in (kid, adult):
        assert [n["title"] for n in notes(u, "message")] == ["New message from Karel Novak"]


def test_a_limited_young_accounts_switch_to_a_private_profile_reaches_every_notice():
    teen = worker(16, name="Jana Mladkova")
    # A public profile from before people under 18 were always private
    # (20261228000100_profile_visibility.sql refuses it now): written past
    # the triggers.
    _db_scalar("set session_replication_role = replica; update public.profiles "
               f"set private_profile = false, display_name = 'Jana Mladkova' where id = '{teen.id}'")
    kid, adult = worker(16), worker(30)
    for u in (kid, adult):
        ok(say(teen, ok(start_chat(teen, u), 201)[0], "ahoj"), 201)
    restricted(teen)
    ok(patch("profiles", {"private_profile": True}, teen, params={"id": f"eq.{teen.id}"}))
    for u in (kid, adult):
        assert [n["title"] for n in notes(u, "message")] == ["New message from Jana M."]


@pytest.mark.usefixtures("email_env")
def test_an_email_names_no_job_of_an_employer_limited_toward_the_recipient():
    e = proven("employer", 40, name="Firma Omezena")
    kid = proven("worker", 15, name="Jana Mlada")
    adult = proven("worker", 30, name="Petr Dospely")
    job = new_job(e, title="Venceni psa", min_age=15)
    ok(apply(kid, job), 201)
    adult_app = ok(apply(adult, job), 201)[0]
    edit(e, job, title="Napis mi na WhatsApp 777 123 456")
    restricted(e)
    edit(e, job, min_age=18)
    ok(set_status(e, adult_app["id"], "accepted"))
    assert [i["job"] for i in items(kid)] == [None]
    mail = compose_for(kid, "applications")
    assert "777" not in mail["text"] and "777" not in mail["html"]
    assert "Jedna z vašich přihlášek byla uzavřena." in mail["text"]
    # An adult applicant's email names the job as before.
    assert [i["job"] for i in items(adult)] == ["Napis mi na WhatsApp 777 123 456"]


# ----------------------------------------------------------------------------
# after review: the job-hidden notice, pay amounts and cuts, probes, owners
# ----------------------------------------------------------------------------

HOLD_PLAIN = ("A job you applied to was reported and is hidden. Nobody new can be hired for it until a Gigvanta "
              "moderator has reviewed it.")


@pytest.mark.parametrize("by", ["reports", "moderator"])
def test_a_limited_employers_title_doesnt_reach_a_minor_in_the_job_on_hold_notice(by):
    title = "Napis mi na IG @tajny_kamos nebo 777123456"
    e, kid, adult, job = applied()
    # (A limited employer can't retitle it now: jobs_text_lock. Titled before.)
    edit(e, job, title=title)
    restricted(e, "reports" if by == "reports" else "admin")
    if by == "reports":
        for _ in range(3):
            _report(worker(), "job", job["id"])
    else:
        _report(worker(), "job", job["id"])
        assert ok(_svc("POST", "rpc/moderation_resolve",
                       {"p_target_kind": "job", "p_target_id": job["id"], "p_decision": "uphold"})) == 1
    assert ok(get("jobs", e, params={"id": f"eq.{job['id']}"}))[0]["hidden"] is True
    held = notes(kid, "job_hidden")
    assert [(n["title"], n["body"], n["link_id"]) for n in held] == [("Job on hold", HOLD_PLAIN, job["id"])], held
    # An adult applicant, and the employer, read the title as before.
    assert [title in n["body"] for n in notes(adult, "job_hidden")] == [True]
    assert [title in n["body"] for n in notes(e, "job_hidden")] == [True]


def test_an_unlimited_employers_job_on_hold_notice_keeps_the_title():
    e, kid, adult, job = applied(title="Hlidani psa")
    for _ in range(3):
        _report(worker(), "job", job["id"])
    assert [n["body"].startswith('"Hlidani psa" was reported') for n in notes(kid, "job_hidden")] == [True]


def test_the_plain_pay_notice_carries_no_amount():
    e, kid, adult, job = applied()
    restricted(e)
    # (The employer can't change it here now: jobs_text_lock. A moderator's
    # change is told as the employer's.)
    mod_edit(job, payment=777123456)
    ok(patch("notifications", {"read": True}, kid, params={"kind": "eq.job"}))
    mod_edit(job, payment=608555111)
    bodies = [n["body"] for n in notes(kid, "job")]
    assert bodies == ["The pay for a job you applied to has changed."] * 2, bodies
    assert all("777" not in b and "608" not in b for b in bodies)
    # An adult applicant reads the amount (and the title) as before.
    assert job["title"] in notes(adult, "job")[-1]["body"] and "608" in notes(adult, "job")[-1]["body"]


def test_a_pay_cut_while_the_last_notice_is_unread_is_a_new_notice_at_the_top():
    e, kid, adult, job = applied()
    edit(e, job, payment=300)
    first = notes(adult, "job")
    assert len(first) == 1 and not first[0]["read"]
    # Another notice arrives meanwhile (a message from someone else).
    other = employer()
    ok(say(other, ok(start_chat(other, adult), 201)[0], "Dobry den"), 201)
    unread_before = sum(not n["read"] for n in notifications(adult))
    edit(e, job, payment=150)
    after = notes(adult, "job")
    assert [n["body"].rsplit(" now ", 1)[1] for n in after] == ["300 Kč/h.", "150 Kč/h."], after
    assert after[0]["id"] == first[0]["id"] and after[0]["body"] == first[0]["body"]
    assert notifications(adult)[-1]["id"] == after[1]["id"]
    assert sum(not n["read"] for n in notifications(adult)) == unread_before + 1
    # A raise after it is brought into that newest one, as before.
    edit(e, job, payment=160)
    assert [n["body"].rsplit(" now ", 1)[1] for n in notes(adult, "job")] == ["300 Kč/h.", "160 Kč/h."]


def test_pay_cuts_are_new_notices_only_up_to_three_a_day():
    e, kid, adult, job = applied()
    for pay in (300, 200, 300, 199, 300, 198, 300, 197):
        edit(e, job, payment=pay)
    bodies = [n["body"].rsplit(" now ", 1)[1] for n in notes(adult, "job")]
    # The raise, then two cuts as new notices; the rest is brought up to date.
    assert bodies == ["300 Kč/h.", "300 Kč/h.", "197 Kč/h."], bodies


def test_a_review_probe_tells_nobody_whether_someone_is_under_18():
    kid, adult = worker(15), worker(30)
    for prober in (restricted(employer(name="Pan Omezeny")), restricted(worker(16), "admin"),
                   employer_without_year()):
        answers = set()
        for target in (kid, adult):
            r = post("reviews", {"job_id": str(uuid.uuid4()), "target_id": target.id, "rating": 3,
                                 "comment": "x"}, prober)
            answers.add((r.status_code, hint(r)))
        assert len(answers) == 1 and next(iter(answers))[1] != "comment_refused", answers


def employer_without_year():
    e = employer(name="Bez Roku")
    _db_scalar(f"update public.private_details set birth_year = null where user_id = '{e.id}'")
    assert _db_scalar(f"select private.employer_unconfirmed('{e.id}')") == "t"
    return e


def test_a_comment_probe_on_a_post_the_account_cant_see_tells_nothing():
    kid, adult = worker(15), worker(30)
    u = restricted(employer(name="Pan Omezeny"))
    answers = set()
    for author in (kid, adult):
        p = ok(post("posts", {"body": "Prispevek"}, author), 201)[0]
        _db_scalar(f"update public.posts set hidden = true where id = '{p['id']}'")
        r = post("post_comments", {"post_id": p["id"], "body": "Ahoj"}, u)
        answers.add((r.status_code, hint(r)))
    assert len(answers) == 1 and next(iter(answers))[1] != "restricted", answers


def test_a_reported_job_its_owner_deleted_keeps_its_account_in_the_queue():
    e = employer(name="Firma Modeling")
    job = new_job(e, title="Fotky pro modeling 15+", description="Posli fotky na IG @x")
    kid = worker(15)
    ok(apply(kid, job), 201)
    _report(kid, "job", job["id"])
    _report(worker(), "job", job["id"])
    assert [j["id"] for j in ok(delete_job(e, job))] == [job["id"]]
    row = ok(_svc("GET", "moderation_queue", params={"target_kind": "eq.job", "target_id": f"eq.{job['id']}"}))
    assert len(row) == 1 and row[0]["account_id"] == e.id and row[0]["reporters"] == 2, row
    assert "Posli fotky" in row[0]["content"]
    # The owner reporting it again would be their own report.
    assert _db_scalar(f"select private.report_target_owner('job', '{job['id']}')") == e.id


# ----------------------------------------------------------------------------
# after the third review: the job's own text, plain notices for 'restricted' only
# ----------------------------------------------------------------------------

BOARD = {"title": "Jano napis mi na IG @tajny_kamos", "description": "Napis mi na WhatsApp +420 777 123 456",
         "skills": "IG tajny_kamos", "duration": "napis 777123456"}


def edit_raw(user, job, **fields):
    return patch("jobs", fields, user, params={"id": f"eq.{job['id']}"})


@pytest.mark.parametrize("how", ["reports", "admin", "moderator"])
def test_a_limited_employer_cant_change_the_text_of_a_job_a_minor_applied_to(how):
    e, kid, adult, job = applied(title="Venceni psa")
    restricted(e, how)
    for field, text in BOARD.items():
        r = edit_raw(e, job, **{field: text})
        assert r.status_code == 403 and hint(r) == "job_text_locked", (field, r.text)
    seen = ok(get("jobs", kid, params={"id": f"eq.{job['id']}", "select": "title,description,skills,duration"}))[0]
    assert seen == {"title": "Venceni psa", "description": job["description"], "skills": job["skills"],
                    "duration": job["duration"]}
    # The same text again, closing and deleting still go.
    ok(edit_raw(e, job, title="Venceni psa", payment=job["payment"]))
    ok(edit_raw(e, job, status="closed"))
    assert hint(edit_raw(e, job, title=BOARD["title"])) == "job_text_locked"   # closed: still locked
    assert [j["id"] for j in ok(delete_job(e, job))] == [job["id"]]


def test_the_lock_holds_after_the_minors_application_closed_and_for_a_chat_about_the_job():
    e, kid, adult, job = applied()
    app = ok(get("applications", kid, params={"job_id": f"eq.{job['id']}"}))[0]
    ok(set_status(e, app["id"], "rejected"))
    restricted(e)
    assert hint(edit_raw(e, job, title=BOARD["title"])) == "job_text_locked"
    # No applicant under 18, but a chat about the job with someone under 18.
    job2 = new_job(e, title="Druha nabidka")
    teen = worker(16)
    ok(say(teen, ok(start_chat(teen, e, job2), 201)[0], "Dobry den, je jeste volno?"), 201)
    assert hint(edit_raw(e, job2, description=BOARD["description"])) == "job_text_locked"


def test_a_limited_employers_job_with_adults_only_its_own_and_a_moderators_edit_still_go():
    e = employer(name="Firma Dospela")
    adult = worker(30)
    job = new_job(e, title="Stehovani")
    ok(apply(adult, job), 201)
    restricted(e)
    ok(edit_raw(e, job, title="Stehovani nabytku", description="Tezke kusy", skills="sila", duration="4 h"))
    # A moderator edits a job a minor applied to; the lock is the employer's.
    e2, kid, _, job2 = applied(title="Hlidani 777123456")
    restricted(e2)
    ok(rpc("admin_update_job", {"p_job": job2["id"], "p_patch": {"title": "Hlidani"}, "p_reason": "Kontakt"},
           make_admin(worker(30))))
    assert ok(get("jobs", kid, params={"id": f"eq.{job2['id']}", "select": "title"})) == [{"title": "Hlidani"}]
    # Lifted, the employer edits again; an employer who isn't limited, as before.
    ok(rpc("admin_set_restricted", {"p_user": e2.id, "p_on": False, "p_reason": "Test"}, make_admin(worker(30))))
    ok(edit_raw(e2, job2, title="Hlidani deti"))
    e3, kid3, _, job3 = applied()
    ok(edit_raw(e3, job3, title="Nova nabidka", description="Novy popis"))


ONCE = {"schedule_kind": "once", "start_date": d(9), "start_time": "09:00", "end_time": "13:00"}

# Every number, date and choice of the job that the employer picks: as live on
# its page as the text (the pay "777 123 456 Kč/h" reads as a phone number).
NUMBERS = [{"payment": 777123456}, {"payment": 120}, {"payment_type": "fixed"},
           {"start_date": d(16)}, {"start_time": "07:12", "end_time": "13:45"},
           {"schedule_kind": "weekly", "start_date": None, "weekdays": [1, 3]},
           {"min_age": 15, "_from": 16}, {"location": "Brno"}, {"category": "Tutoring"},
           {"experience_level": "experienced"}, {"remote": True}, {"duration_kind": "ongoing"}]


@pytest.mark.parametrize("stage", ["pending", "accepted", "closed"])
def test_a_limited_employer_cant_change_the_pay_dates_or_choices_of_a_job_a_minor_applied_to(stage):
    e, kid, adult, job = applied(kid_age=16, min_age=16, **ONCE)
    if stage == "accepted":
        app = _service_get("applications", job_id=f"eq.{job['id']}", worker_id=f"eq.{kid.id}")[0]
        ok(set_status(e, app["id"], "accepted"))
    restricted(e, "admin" if stage == "accepted" else "reports")
    if stage == "closed":
        ok(edit_raw(e, job, status="closed"))
    cols = "payment,payment_type,start_date,start_time,end_time,schedule_kind,weekdays,min_age,location,category," \
           "experience_level,remote,duration_kind"
    before = ok(get("jobs", kid, params={"id": f"eq.{job['id']}", "select": cols}))
    assert len(before) == 1
    pings = len(notes(kid, "job"))
    for change in NUMBERS:
        change = {k: v for k, v in change.items() if k != "_from"}
        r = edit_raw(e, job, **change)
        if stage == "accepted" and ("payment_type" in change or change.get("payment") == 120):
            assert r.status_code == 403, (change, r.text)   # (the agreed pay's own guard answers first)
        else:
            assert r.status_code == 403 and hint(r) == "job_text_locked", (change, r.text)
    assert ok(get("jobs", kid, params={"id": f"eq.{job['id']}", "select": cols})) == before
    assert len(notes(kid, "job")) == pings
    # The same values again, raising the minimum age, closing, opening and
    # deleting still go.
    ok(edit_raw(e, job, payment=job["payment"], start_date=job["start_date"], start_time="09:00"))
    ok(edit_raw(e, job, status="open" if stage == "closed" else "closed"))
    ok(edit_raw(e, job, min_age=17))
    assert [j["id"] for j in ok(delete_job(e, job))] == [job["id"]]


def test_the_pay_and_dates_lock_is_the_limited_employers_toward_minors_only():
    # A limited employer's job with adult applicants only.
    e = employer(name="Firma Dospela")
    job = new_job(e, **ONCE)
    ok(apply(worker(30), job), 201)
    restricted(e)
    ok(edit_raw(e, job, payment=777123456, payment_type="fixed", start_date=d(16), start_time="07:12",
                end_time="13:45", location="Brno", min_age=16))
    # A moderator changes them on a job a minor applied to.
    e2, kid, _, job2 = applied(kid_age=16, **ONCE)
    restricted(e2)
    mod_edit(job2, payment=180, start_date=d(16))
    assert ok(get("jobs", kid, params={"id": f"eq.{job2['id']}", "select": "payment,start_date"})) == [
        {"payment": 180, "start_date": d(16)}]
    # Lifted, the employer changes them again; one who isn't limited, as before.
    ok(rpc("admin_set_restricted", {"p_user": e2.id, "p_on": False, "p_reason": "Test"}, make_admin(worker(30))))
    ok(edit_raw(e2, job2, payment=190, start_date=d(17), start_time="10:00"))
    e3, kid3, _, job3 = applied(**ONCE)
    ok(edit_raw(e3, job3, payment=777123456, start_date=d(20), location="Brno"))


def _job_body(**over):
    return {"title": BOARD["title"], "description": "x", "category": "Pet sitting", "location": "Praha 10",
            "payment_type": "hourly", "payment": 150, "duration": "2 h", "remote": False, "skills": "", "min_age": 15,
            **over}


def _taken(r):
    return r.status_code == 409 and "already in use" in r.text


@pytest.mark.usefixtures("email_env")
def test_no_account_can_give_a_new_job_the_id_of_a_deleted_one():
    e = proven("employer", 40, name="Firma Omezena")
    kid = proven("worker", 15, name="Jana Mlada")
    job = new_job(e, title="Venceni psa", min_age=15)
    app = ok(apply(kid, job), 201)[0]
    restricted(e)
    # The applicant's "accepted" links to the job (the website shows it with
    # the job's title as it is now, an email names it when it is sent).
    ok(set_status(e, app["id"], "accepted"))
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    assert [j["id"] for j in ok(delete_job(e, job))] == [job["id"]]
    # Neither the limited employer nor a second account that isn't limited
    # (a closed job nobody can read, only the email would name it), nor an
    # account that never posted a job, gets the id again; nor by an upsert.
    e2 = proven("employer", 40, name="Firma Druha")
    for who in (e, e2, employer(name="Firma Treti")):
        for status in ("closed", "open"):
            r = post("jobs", _job_body(id=job["id"], status=status), who)
            assert _taken(r), r.text
        r = post("jobs", _job_body(id=job["id"]), who, params={"on_conflict": "id"},
                 prefer="return=representation,resolution=merge-duplicates")
        assert _taken(r), r.text
    assert _service_get("jobs", id=f"eq.{job['id']}") == []
    mine = items(kid)
    assert mine and all(i["job"] is None for i in mine), mine
    mail = compose_for(kid, "applications")
    assert "777" not in mail["text"] and "tajny_kamos" not in mail["text"]
    # A job that is still there answers with its own conflict, as before; a
    # fresh id is a new public job, as before.
    live = new_job(e2, title="Jina nabidka")
    assert post("jobs", _job_body(id=live["id"]), e2).status_code == 409
    ok(post("jobs", _job_body(id=str(uuid.uuid4())), e2), 201)
    # The server may (service key): nothing of the server's uses it today.
    ok(_svc("POST", "jobs", {**_job_body(id=job["id"], title="Venceni psa"), "employer_id": e.id}))
    assert _db_scalar(f"select count(*) from private.deleted_job_ids where job_id = '{job['id']}'") == "1"


def test_a_job_deleted_before_the_file_keeps_its_id_when_people_have_notices_or_a_kept_chat_about_it():
    e, kid, adult, job = applied(title="Venceni psa")
    app = ok(get("applications", kid, params={"job_id": f"eq.{job['id']}"}))[0]
    ok(set_status(e, app["id"], "accepted"))
    job2 = new_job(e, title="Druha")
    teen = worker(16)
    ok(say(teen, ok(start_chat(teen, e), 201)[0], "Dobry den"), 201)
    ok(say(teen, ok(start_chat(teen, e, job2), 201)[0], "Dobry den"), 201)
    for j in (job, job2):
        ok(delete_job(e, j))
    assert _service_get("conversations", former_job_id=f"eq.{job2['id']}") != []
    # As if they were deleted before this file: it finds them again.
    _db_scalar(f"delete from private.deleted_job_ids where job_id in ('{job['id']}', '{job2['id']}')")
    apply_twice(FILE)
    for j in (job, job2):
        assert _taken(post("jobs", _job_body(id=j["id"]), employer(name="Firma Jina")))


def test_deleting_and_upserting_a_job_at_once_never_brings_its_id_back():
    import threading
    import time
    e = employer(name="Firma Zavod")
    kid = worker(15)
    restricted(e)
    adults = [worker(30) for _ in range(8)]
    for attempt in range(6):
        job = new_job(e, title=f"Zavod {attempt}")
        ok(set_status(e, ok(apply(kid, job), 201)[0]["id"], "accepted"))
        for a in adults:
            ok(apply(a, job), 201)   # the deletion's own triggers take longer
        body = _job_body(id=job["id"], title="Volej 777123456", status="open")
        answers, deleted = [], []

        def deleter():
            deleted.append(delete_job(e, job).status_code)

        def upserter(delay):
            time.sleep(delay)
            r = post("jobs", body, e, params={"on_conflict": "id"},
                     prefer="return=representation,resolution=merge-duplicates")
            answers.append(r.status_code)

        threads = [threading.Thread(target=deleter)] + [threading.Thread(target=upserter, args=(d,))
                                                        for d in (0.0, 0.003, 0.006, 0.010, 0.015, 0.025)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        assert deleted == [200], deleted
        assert _service_get("jobs", id=f"eq.{job['id']}") == [], (attempt, answers)
        assert ok(get("jobs", kid, params={"id": f"eq.{job['id']}"})) == []


def test_an_unconfirmed_employer_who_isnt_limited_keeps_titles_and_review_comments():
    # contact_refusal is 'adult_unconfirmed' (no birth year, no chat): only
    # 'restricted' leaves the title or a comment out.
    # (A job from before: one without a birth year can't publish a new one.)
    e = employer(name="Bez Roku")
    kid = worker(15)
    title = f"Hlidani psa {uuid.uuid4().hex[:6]}"
    job = new_job(e, title=title)
    app = ok(apply(kid, job), 201)[0]
    # Hired while the year was there: nobody is accepted or started on a job
    # of an employer without one (adult_unconfirmed,
    # 20261229000500_review_hold_fixes.sql), but the work goes on to its end.
    for st in ("accepted", "in_progress"):
        ok(set_status(e, app["id"], st))
    _db_scalar(f"update public.private_details set birth_year = null where user_id = '{e.id}'")
    assert _db_scalar(f"select private.contact_refusal('{e.id}', '{kid.id}', false)") == "adult_unconfirmed"
    edit(e, job, payment=210)
    ok(set_status(e, app["id"], "completed"))
    ok(rpc("confirm_completed", {"p_application": app["id"]}, kid))
    assert [title in n["body"] for n in notes(kid, "job")] == [True]
    assert all(title in n["body"] for n in notes(kid, "application_status"))
    ok(post("reviews", {"job_id": job["id"], "target_id": kid.id, "rating": 5, "comment": "Velmi sikovna"}, e), 201)
    assert [n["body"].startswith("Bez Roku rated you 5/5") for n in notes(kid, "review")] == [True]


def test_a_later_birth_years_notice_names_no_job_of_a_limited_employer():
    e = employer(name="Firma Vek")
    kid = worker(17, name="Jana Mlada")
    job = new_job(e, title="Venceni psa 777123456", min_age=16)
    ok(apply(kid, job), 201)
    adult_e, kid2 = employer(name="Firma Jina"), worker(17)
    job2 = new_job(adult_e, title="Hlidani deti", min_age=16)
    ok(apply(kid2, job2), 201)
    restricted(e, "admin")
    for u in (kid, kid2):
        by = int(_db_scalar(f"select birth_year from public.private_details where user_id='{u.id}'"))
        ok(patch("private_details", {"birth_year": by + 2}, u, params={"user_id": f"eq.{u.id}"}))
    assert [n["body"] for n in notes(kid, "application_status")] == [
        "A job you applied to has age rules that you no longer meet after the change to your year of birth, "
        "so your application was closed."]
    assert [n["body"].startswith('"Hlidani deti" has age rules') for n in notes(kid2, "application_status")] == [True]


# ----------------------------------------------------------------------------
# 4. the file
# ----------------------------------------------------------------------------

def test_new_helpers_are_not_callable_by_clients():
    for fn in ("private.job_notice(uuid, uuid, uuid, text, text, text, text, boolean, boolean)",
               "private.conversations_job_check()", "private.post_comments_safety()",
               "private.reviews_comment_check()", "private.private_details_name_lock()",
               "private.jobs_text_lock()", "private.job_read_by_minors(uuid)", "private.jobs_deleted_id()",
               "private.jobs_deleted_id_check()"):
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f"


def test_running_the_file_again_keeps_the_later_bodies():
    before = function_bodies()
    apply_twice(FILE)
    assert function_bodies() == before
