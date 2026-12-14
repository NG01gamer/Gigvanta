"""Young people with each other, the same answer for anyone the caller can't
see, and one reporter per email (20261228000200_teen_friction.sql).

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import uuid

from test_backend import (YEAR, PASSWORD, signup_raw, worker, employer, post, ok, rpc, new_job, start_chat, say,
                          hint, User, _db_scalar)

FAST = "You're sending a lot in a short time. Wait a little and it will go through."


def aged(user, days):
    """The account was made this many days ago (written past the triggers,
    which keep created_at)."""
    _db_scalar("set session_replication_role = replica; "
               f"update public.profiles set created_at = now() - interval '{days} days' where id = '{user.id}'")
    assert _db_scalar(f"select created_at < now() - interval '{days - 1} days' from public.profiles "
                      f"where id = '{user.id}'") == "t"
    return user


def minor_chats(user):
    return int(_db_scalar(f"select count(*) from private.rate_events where user_id = '{user.id}' "
                          "and kind = 'minor_chat'"))


def checks(user):
    return int(_db_scalar(f"select count(*) from private.rate_events where user_id = '{user.id}' "
                          "and kind = 'contact_check'"))


def refused_429(r, detail):
    assert r.status_code == 429, r.text
    body = r.json()
    assert body["hint"] == "rate_limit" and body["details"] == detail and body["message"] == FAST, body


def report(user, kind, target_id, reason="rude"):
    return ok(post("reports", {"target_kind": kind, "target_id": target_id, "reason": reason}, user), 201)


def restricted(user):
    return _db_scalar(f"select private.is_restricted('{user.id}')") == "t"


def with_email(email, age=30, name="Hlasici Clovek"):
    _, data, r = signup_raw(name, "worker", YEAR - age - 1, email=email)
    assert r.status_code == 200, r.text
    body = r.json()
    return User(email, data, body["access_token"], body["user"]["id"])


def reporters(user):
    return int(_db_scalar(f"select private.account_reporters('{user.id}')"))


# ----------------------------------------------------------------------------
# new chats between young people
# ----------------------------------------------------------------------------

def test_a_new_young_account_opens_three_chats_a_day_with_other_young_people():
    teen = aged(worker(16, "Novy Teen"), 2)
    for _ in range(3):
        ok(start_chat(teen, worker(15)), 201)
    refused_429(start_chat(teen, worker(16)), "minor_chat")
    # Adults aren't counted, and a chat the two already have isn't new.
    ok(start_chat(teen, worker(30)), 201)
    assert minor_chats(teen) == 3


def test_an_older_young_account_opens_ten():
    teen = aged(worker(16, "Starsi Teen"), 20)
    for _ in range(10):
        ok(start_chat(teen, worker(15)), 201)
    refused_429(start_chat(teen, worker(15)), "minor_chat")
    assert minor_chats(teen) == 10


def test_the_owner_changes_the_numbers_in_the_settings_row():
    before = _db_scalar("select new_chats_per_day_new from private.minor_contact_settings")
    assert _db_scalar("select new_account_days || '/' || new_chats_per_day_new || '/' || new_chats_per_day || '/' "
                      "|| minor_reporters from private.minor_contact_settings") == "14/3/10/2"
    _db_scalar("update private.minor_contact_settings set new_chats_per_day_new = 1")
    try:
        teen = aged(worker(16), 1)
        ok(start_chat(teen, worker(15)), 201)
        refused_429(start_chat(teen, worker(15)), "minor_chat")
    finally:
        _db_scalar(f"update private.minor_contact_settings set new_chats_per_day_new = {before}")
    # Nobody but the owner reads or writes it.
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_table_privilege('{role}', 'private.minor_contact_settings', "
                          "'select, insert, update, delete')") == "f"


def test_one_message_then_wait_for_the_reply():
    teen, kid = worker(16), worker(15)
    conv = ok(start_chat(teen, kid), 201)[0]
    ok(say(teen, conv, "Ahoj"), 201)
    r = say(teen, conv, "Jsi tam?")
    assert r.status_code == 403 and hint(r) == "teen_reply_needed", r.text
    assert r.json()["message"] == ("You can send one message to someone under 18 you haven't talked to before. "
                                   "Wait for their reply before you write again.")
    ok(say(kid, conv, "Ahoj, jsem"), 201)
    for _ in range(3):
        ok(say(teen, conv), 201)
        ok(say(kid, conv), 201)
    # Toward an adult, nothing like it.
    adult = worker(30)
    conv2 = ok(start_chat(teen, adult), 201)[0]
    for _ in range(3):
        ok(say(teen, conv2), 201)


def test_parallel_messages_still_wait_for_the_reply():
    """Sent at the same moment, the messages are checked one after another
    (20261228000600_abuse_followups.sql): exactly one goes through."""
    import threading
    import requests
    from test_backend import URL, _headers
    for _ in range(3):
        teen, kid = worker(16), worker(15)
        conv = ok(start_chat(teen, kid), 201)[0]
        n = 8
        gate = threading.Barrier(n)
        codes = []

        def send(i):
            gate.wait()
            r = requests.post(f"{URL}/rest/v1/messages", headers=_headers(teen),
                              json={"conversation_id": conv["id"], "body": f"Ahoj {i}"}, timeout=60)
            codes.append((r.status_code, hint(r) if r.status_code != 201 else None))

        threads = [threading.Thread(target=send, args=(i,)) for i in range(n)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        assert sorted(codes, key=str) == sorted([(201, None)] + [(403, "teen_reply_needed")] * (n - 1), key=str), codes
        assert int(_db_scalar(f"select count(*) from public.messages where conversation_id = '{conv['id']}'")) == 1


# ----------------------------------------------------------------------------
# young reporters
# ----------------------------------------------------------------------------

def test_two_young_reporters_in_contact_limit_a_young_sender_and_two_adults_dont():
    sender, kid = worker(16, "Otravny Teen"), worker(15)
    conv = ok(start_chat(kid, sender), 201)[0]
    ok(say(kid, conv), 201)
    msg = ok(say(sender, conv), 201)[0]
    # Two new young accounts the sender never wrote to count for nothing
    # here (20261228000500_visibility_followups.sql); toward the three
    # reporters of any age they still do.
    loner = worker(16, "Jen Prispevky")
    ok(post("posts", {"body": "Ahoj vsichni"}, loner), 201)
    for _ in range(2):
        report(worker(16), "user", loner.id)
    assert not restricted(loner)
    assert reporters(loner) == 2
    # Two who had contact: the chat partner reporting the message, and
    # someone the sender wrote to reporting the account.
    report(kid, "message", msg["id"])
    assert not restricted(sender)
    other_kid = worker(15)
    conv2 = ok(start_chat(sender, other_kid), 201)[0]
    ok(say(sender, conv2), 201)
    report(other_kid, "user", sender.id)
    assert restricted(sender)
    r = say(sender, conv)
    assert r.status_code == 403 and hint(r) == "restricted", r.text
    assert ok(post("rpc/contact_check", {"p_other": kid.id}, sender))["refusal"] == "restricted"

    other = worker(16, "Jiny Teen")
    for _ in range(2):
        report(worker(30), "user", other.id)
    assert not restricted(other)
    # An adult reported by two young people: three reporters, as before.
    adult = worker(30)
    for _ in range(2):
        report(worker(15), "user", adult.id)
    assert not restricted(adult)


# ----------------------------------------------------------------------------
# one reporter per email
# ----------------------------------------------------------------------------

def test_one_gmail_inbox_is_one_reporter_also_after_a_deletion():
    tag = uuid.uuid4().hex[:10]
    target = worker(30, "Nahlaseny Clovek")
    a = with_email(f"{tag}+1@gmail.com")
    b = with_email(f"{tag[:4]}.{tag[4:]}+2@googlemail.com")
    c = with_email(f"{tag[:2]}.{tag[2:]}@Gmail.com")
    for u in (a, b, c):
        report(u, "user", target.id)
    assert reporters(target) == 1
    assert not restricted(target)
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, b)) == "deleted"
    assert reporters(target) == 1
    assert _db_scalar(f"select reporter_sha256 = encode(extensions.digest('{tag}@gmail.com', 'sha256'), 'hex') "
                      f"from private.deleted_accounts where account_id = '{b.id}'") == "t"


def test_other_domains_keep_their_dots():
    tag = uuid.uuid4().hex[:10]
    target = worker(30)
    for email in (f"{tag[:4]}.{tag[4:]}@example.com", f"{tag}@example.com", f"{tag}+x@example.com"):
        report(with_email(email), "user", target.id)
    assert reporters(target) == 2


def test_three_new_accounts_still_hide_a_youth_job_at_once():
    job = new_job(employer(), min_age=15)
    for _ in range(3):
        report(worker(30), "job", job["id"], "scam")
    assert _db_scalar(f"select hidden from public.jobs where id = '{job['id']}'") == "t"


# ----------------------------------------------------------------------------
# the same answer for anyone the caller can't see
# ----------------------------------------------------------------------------

def test_a_hidden_young_person_and_a_missing_account_get_the_same_answer():
    adult, hidden_kid = worker(30), worker(15)
    nobody = type("U", (), {"id": str(uuid.uuid4())})()
    for other in (hidden_kid, nobody):
        before = checks(adult)
        assert ok(post("rpc/contact_check", {"p_other": other.id}, adult)) == {"refusal": "unavailable"}
        assert checks(adult) == before + 1
    for other in (hidden_kid, nobody):
        before = checks(adult)
        r = start_chat(adult, other)
        assert r.status_code == 403 and hint(r) == "unavailable", r.text
        assert r.headers.get("X-Gigvanta-Refusal") == "unavailable"
        assert checks(adult) == before + 1
    # Someone they can see is answered as before; a young caller still
    # hears nothing, uncounted.
    assert ok(post("rpc/contact_check", {"p_other": worker(30).id}, adult)) == {"refusal": None}
    teen = worker(16)
    assert ok(post("rpc/contact_check", {"p_other": nobody.id}, teen)) == {"refusal": None}
    assert checks(teen) == 0


# ----------------------------------------------------------------------------
# 20261228000700_existence_and_ratings.sql
# ----------------------------------------------------------------------------

def test_blocking_or_a_young_persons_chat_with_a_missing_account_says_unavailable():
    """The foreign key never answers: an id with no account is 'unavailable',
    as rpc/contact_check says about it."""
    adult, teen = worker(30), worker(15)
    nobody = type("U", (), {"id": str(uuid.uuid4())})()
    r = post("blocked_users", {"blocked_id": nobody.id}, adult)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    assert "blocked_users_blocked_id_fkey" not in r.text
    # Someone who exists is blocked as before.
    ok(post("blocked_users", {"blocked_id": worker(30).id}, adult), 201)
    before = minor_chats(teen)
    r = start_chat(teen, nobody)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    assert "conversations_user" not in r.text
    assert minor_chats(teen) == before
    # A young person still starts a chat with someone who exists.
    ok(start_chat(teen, worker(30)), 201)
