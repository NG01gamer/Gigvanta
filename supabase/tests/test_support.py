"""Private customer support (20261229000200_support.sql).

Anyone sends a request (rpc/submit_support_request): signed in it is tied to
the account, signed out it carries an email address and goes through the
signed-out limits, the hidden field and the bot check. Requests sit in a
private table nobody reads directly; admins read all of them, moderators the
safety ones (rpc/mod_support_queue), reply (a notice to a signed-in sender,
whose email says only that a reply arrived) and mark them done. Every reply
and done is in the moderators' log, without the text.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import json
import uuid

import pytest

from test_backend import worker, employer, rpc, ok, notifications, _db_scalar, URL, ANON, S
from test_moderators import make_moderator
from test_admins import make_admin

MIGRATION = "supabase/migrations/20261229000200_support.sql"
MESSAGE = "Dobrý den, potřebuji pomoc se svým účtem na Gigvantě, děkuji."


@pytest.fixture(scope="module", autouse=True)
def roomy_limits():
    """Other runs on the same stack count towards the signed-out hourly cap: a wide one here,
    the defaults back after. Tests that check a cap set it for themselves."""
    _db_scalar("update private.support_settings set anon_per_hour = 100000, anon_per_ip_hour = 3, per_email_day = 3, "
               "new_safety_per_hour = 100000 where id")
    start = _db_scalar("select now()")
    yield
    # The staff queue lists the 200 oldest open requests and the stack is never reset: close this run's.
    _db_scalar(f"update private.support_requests set state = 'done', done_at = now() "
               f"where state = 'new' and created_at >= '{start}'")
    _db_scalar("update private.support_settings set anon_per_hour = 30, anon_per_ip_hour = 3, per_email_day = 3, "
               "new_safety_per_hour = 20, siteverify_url = 'https://challenges.cloudflare.com/turnstile/v0/siteverify' where id")
    _db_scalar("delete from vault.secrets where name = 'gigvanta_turnstile_secret'")


def ip():
    """A network address of its own for each test. Without cf-connecting-ip the last X-Forwarded-For
    address counts (20261229000400_listing_support_checks.sql); here it is the only one."""
    return f"10.{uuid.uuid4().int % 250}.{uuid.uuid4().int % 250}.{uuid.uuid4().int % 250}"


def mail():
    return f"s-{uuid.uuid4().hex[:10]}@example.com"


def anon_send(body, addr=None):
    h = {"apikey": ANON, "Authorization": f"Bearer {ANON}", "Content-Type": "application/json",
         "X-Forwarded-For": addr or ip()}
    return S.post(f"{URL}/rest/v1/rpc/submit_support_request", headers=h, json=body)


def form(topic="account", message=MESSAGE, email=None, **kw):
    return {"p_topic": topic, "p_message": message, "p_email": email, **kw}


def refused(r, code, hint):
    assert r.status_code == code, r.text
    assert r.json().get("hint") == hint, r.text


def row(where):
    out = _db_scalar(f"select to_jsonb(r) from private.support_requests r where {where}")
    return json.loads(out) if out else None


def admin():
    return make_admin(worker(age=30, name="Alena Spravcova"))


def moderator():
    return make_moderator(worker(age=30, name="Mira Moderatorova"))


def queue(user, state="new"):
    return ok(rpc("mod_support_queue", {"p_state": state}, user))


def in_queue(user, rid, state="new"):
    return next((r for r in queue(user, state) if r["id"] == rid), None)


def send_signed_in(user, topic="account", message=MESSAGE):
    return ok(rpc("submit_support_request", form(topic, message), user))["id"]


def send_signed_out(topic="account", email=None):
    email = email or mail()
    ok(anon_send(form(topic, email=email)))
    return row(f"email = '{email}'")["id"], email


# ----------------------------------------------------------------------------
# sending
# ----------------------------------------------------------------------------

def test_a_signed_out_request_needs_an_email_a_topic_and_a_real_message():
    refused(anon_send(form()), 400, "support_email")
    refused(anon_send(form(email="not an address")), 400, "support_email")
    refused(anon_send(form(topic="billing", email=mail())), 400, "support_topic")
    refused(anon_send(form(message="Pomoc prosim", email=mail())), 400, "support_message_short")
    refused(anon_send(form(message="x" * 4001, email=mail())), 400, "support_message_long")
    email = mail()
    r = ok(anon_send(form(topic="privacy", email=email.upper(), p_lang="cs")))
    assert r == {"ok": True}, "a signed-out sender gets no handle on the request"
    kept = row(f"email = '{email}'")
    assert (kept["topic"], kept["lang"], kept["state"], kept["user_id"]) == ("privacy", "cs", "new", None)
    assert kept["bot_state"] == "unchecked" and kept["bot_token"] is None
    assert kept["ip_hash"] and len(kept["ip_hash"]) == 64, "the address is kept only as a keyed hash"


def test_the_hidden_field_answers_a_bot_as_if_sent_and_keeps_nothing():
    email = mail()
    assert ok(anon_send(form(email=email, p_website="http://spam.example"))) == {"ok": True}
    assert row(f"email = '{email}'") is None


def test_one_network_address_sends_three_an_hour():
    addr = ip()
    for _ in range(3):
        ok(anon_send(form(email=mail()), addr))
    r = anon_send(form(email=mail()), addr)
    refused(r, 429, "rate_limit")
    assert r.json().get("details") == "support"
    ok(anon_send(form(email=mail())))  # another address still can


def test_one_email_address_sends_three_a_day():
    email = mail()
    for _ in range(3):
        ok(anon_send(form(email=email)))
    refused(anon_send(form(email=email)), 429, "rate_limit")


def shown_last_hour():
    """The signed-out requests of the last hour that staff can see (passed or not checked)."""
    return int(_db_scalar("select count(*) from private.support_anon_events e "
                          "left join private.support_requests r on r.id = e.request_id "
                          "where e.at > clock_timestamp() - interval '1 hour' "
                          "and ((r.id is null and e.request_id is null) or r.bot_state in ('passed', 'unchecked'))"))


def test_everyone_signed_out_together_has_a_cap():
    _db_scalar(f"update private.support_settings set anon_per_hour = {shown_last_hour() + 1} where id")
    try:
        ok(anon_send(form(email=mail())))
        r = anon_send(form(email=mail()))
        refused(r, 429, "support_busy")
        assert r.json().get("details") == "support"
        w = worker()
        send_signed_in(w)  # signed in, the account's own limit counts instead
    finally:
        _db_scalar("update private.support_settings set anon_per_hour = 100000 where id")


def test_requests_with_unchecked_tokens_dont_use_up_the_shared_cap():
    """Bots with made-up tokens fill only the waiting requests' own cap; a real request still goes."""
    _secret(True)
    _db_scalar("update private.support_settings set siteverify_url = 'http://127.0.0.1:9/siteverify' where id")
    _db_scalar(f"update private.support_settings set anon_per_hour = {shown_last_hour() + 1} where id")
    try:
        for i in range(29):
            ok(anon_send(form(email=f"bot{i}-{uuid.uuid4().hex[:6]}@example.com", p_captcha="garbage-token")))
        parent = mail()
        ok(anon_send(form(topic="privacy", email=parent, p_captcha="real-token")))
        assert row(f"email = '{parent}'")["bot_state"] == "pending"
        # Their tokens fail: they still don't count, and the cap is free for the next real one.
        bots = _db_scalar("select string_agg(id::text, ',') from private.support_requests "
                          "where bot_state = 'pending' and bot_token = 'garbage-token'").split(",")
        for rid in bots:
            _answer(rid, 200, '{"success": false}')
        _db_scalar("select private.support_bot_run(now())")
        ok(anon_send(form(topic="safety", email=mail(), p_captcha="real-token")))
        # The waiting ones have a cap of their own.
        waiting = int(_db_scalar("select count(*) from private.support_anon_events e join private.support_requests r "
                                 "on r.id = e.request_id where r.bot_state = 'pending' "
                                 "and e.at > clock_timestamp() - interval '1 hour'"))
        _db_scalar(f"update private.support_settings set anon_pending_per_hour = {waiting} where id")
        refused(anon_send(form(email=mail(), p_captcha="tok")), 429, "support_busy")
    finally:
        _secret(False)
        _db_scalar("update private.support_settings set anon_per_hour = 100000, anon_pending_per_hour = 300, "
                   "siteverify_url = 'https://challenges.cloudflare.com/turnstile/v0/siteverify' where id")
        _db_scalar("update private.support_requests set bot_state = 'unchecked', bot_token = null "
                   "where bot_state = 'pending'")


def test_the_first_x_forwarded_for_address_is_not_the_sender_s():
    """The first address is whatever the sender wrote; the last is the hop the gateway added."""
    hop = ip()
    for _ in range(3):
        ok(anon_send(form(email=mail()), f"{ip()}, {hop}"))
    refused(anon_send(form(email=mail()), f"{ip()}, {hop}"), 429, "rate_limit")
    # Cloudflare's own header comes first when it is there.
    h = {"apikey": ANON, "Authorization": f"Bearer {ANON}", "Content-Type": "application/json",
         "X-Forwarded-For": hop, "CF-Connecting-IP": ip()}
    ok(S.post(f"{URL}/rest/v1/rpc/submit_support_request", headers=h, json=form(email=mail())))


def test_a_signed_in_request_is_tied_to_the_account_and_rate_limited():
    w = worker()
    rid = send_signed_in(w, "safety")
    kept = row(f"id = '{rid}'")
    assert (kept["user_id"], kept["email"], kept["bot_state"], kept["ip_hash"]) == (w.id, None, "signed_in", None)
    # The address given is ignored: replies go to the account.
    rid2 = ok(rpc("submit_support_request", form(email="jinam@example.com"), w))["id"]
    assert row(f"id = '{rid2}'")["email"] is None
    send_signed_in(w)
    r = rpc("submit_support_request", form(), w)  # a new account: 3 an hour
    refused(r, 429, "rate_limit")
    assert r.json().get("details") == "support"
    mine = ok(rpc("my_support_requests", {}, w))
    assert [m["id"] for m in mine][-1] == rid and len(mine) == 3
    assert set(mine[0]) == {"id", "created_at", "topic", "message", "state", "replies"}


# ----------------------------------------------------------------------------
# the bot check
# ----------------------------------------------------------------------------

def _secret(on):
    _db_scalar("delete from vault.secrets where name = 'gigvanta_turnstile_secret'")
    if on:
        _db_scalar("select vault.create_secret('test-turnstile-secret', 'gigvanta_turnstile_secret')")


def _answer(rid, status, content):
    """Cloudflare's answer to the request's check, as pg_net would keep it."""
    fake = int(_db_scalar("select coalesce(max(id), 0) + 1000000 from net._http_response"))
    _db_scalar(f"update private.support_requests set bot_request_id = {fake}, bot_posted_at = now(), bot_token = null "
               f"where id = '{rid}'")
    _db_scalar(f"insert into net._http_response (id, status_code, content) values ({fake}, {status}, "
               f"$c${content}$c$)")


def test_with_the_secret_a_signed_out_request_waits_for_cloudflare():
    a = admin()
    _secret(True)
    try:
        # Nowhere to send to: the check goes nowhere, the answers come from _answer.
        _db_scalar("update private.support_settings set siteverify_url = 'http://127.0.0.1:9/siteverify' where id")
        refused(anon_send(form(email=mail())), 400, "support_bot_check")
        good, bad, lost = mail(), mail(), mail()
        for e in (good, bad, lost):
            ok(anon_send(form(email=e, p_captcha="token-" + e)))
        ids = {e: row(f"email = '{e}'")["id"] for e in (good, bad, lost)}
        assert row(f"email = '{good}'")["bot_state"] == "pending" and row(f"email = '{good}'")["bot_token"]
        assert in_queue(a, ids[good]) is None, "waiting requests are out of sight"
        _answer(ids[good], 200, '{"success": true}')
        _answer(ids[bad], 200, '{"success": false, "error-codes": ["invalid-input-response"]}')
        _answer(ids[lost], 502, "<html>bad gateway</html>")
        _db_scalar("select private.support_bot_run(now())")
        assert [row(f"id = '{ids[e]}'")["bot_state"] for e in (good, bad, lost)] == ["passed", "failed", "unchecked"]
        assert in_queue(a, ids[good])["bot_state"] == "passed"
        assert in_queue(a, ids[lost])["bot_state"] == "unchecked"
        assert in_queue(a, ids[bad]) is None
        # A failed one goes a day later; the others stay.
        _db_scalar(f"update private.support_requests set created_at = now() - interval '25 hours' "
                   f"where id in ('{ids[bad]}', '{ids[lost]}')")
        _db_scalar("select private.support_bot_run(now())")
        assert row(f"id = '{ids[bad]}'") is None and row(f"id = '{ids[lost]}'") is not None
        assert row(f"id = '{ids[lost]}'")["ip_hash"] is not None
        _db_scalar(f"update private.support_requests set created_at = now() - interval '49 hours' where id = '{ids[lost]}'")
        _db_scalar("select private.support_bot_run(now())")
        assert row(f"id = '{ids[lost]}'")["ip_hash"] is None, "the hashed address goes after two days"
        # A token still waiting is sent and cleared.
        e = mail()
        ok(anon_send(form(email=e, p_captcha="tok")))
        out = json.loads(_db_scalar("select private.support_bot_run(now())"))
        assert out["sent"] >= 1
        sent = row(f"email = '{e}'")
        assert sent["bot_token"] is None and sent["bot_request_id"] is not None
    finally:
        _secret(False)
        _db_scalar("update private.support_settings set siteverify_url = "
                   "'https://challenges.cloudflare.com/turnstile/v0/siteverify' where id")
    # Without the secret, one still waiting is shown as not checked.
    e = mail()
    ok(anon_send(form(email=e)))
    assert row(f"email = '{e}'")["bot_state"] == "unchecked"


# ----------------------------------------------------------------------------
# nobody else reads it
# ----------------------------------------------------------------------------

def test_the_tables_are_private():
    for t in ("support_requests", "support_replies", "support_actions", "support_anon_events", "support_settings"):
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_table_privilege('{role}', 'private.{t}', 'select')") == "f", (t, role)
    w = worker()
    send_signed_in(w)
    other = worker()
    assert ok(rpc("my_support_requests", {}, other)) == []
    for fn, body in (("mod_support_queue", {}), ("mod_support_reply", {"p_request": str(uuid.uuid4()), "p_body": "x"}),
                     ("mod_support_done", {"p_request": str(uuid.uuid4())})):
        refused(rpc(fn, body, w), 403, "not_moderator")
    r = S.post(f"{URL}/rest/v1/rpc/my_support_requests", headers={"apikey": ANON, "Authorization": f"Bearer {ANON}",
                                                                   "Content-Type": "application/json"}, json={})
    assert r.status_code in (401, 403), r.text


def test_moderators_see_the_safety_requests_and_admins_all():
    w, a, m = worker(), admin(), moderator()
    safety = send_signed_in(w, "safety")
    privacy = send_signed_in(w, "privacy")
    out_id, out_mail = send_signed_out("verification")
    assert in_queue(m, safety) and in_queue(m, privacy) is None and in_queue(m, out_id) is None
    got = in_queue(a, safety)
    assert in_queue(a, privacy) and in_queue(a, out_id)
    assert (got["user_id"], got["display_name"], got["email"], got["signed_in"], got["topic"]) == (
        w.id, w.data["full_name"], None, True, "safety")
    assert got["message"] == MESSAGE and got["replies"] == []
    anon_row = in_queue(a, out_id)
    assert (anon_row["email"], anon_row["user_id"], anon_row["signed_in"]) == (out_mail, None, False)
    # Not someone's own request.
    own = send_signed_in(m, "safety")
    assert in_queue(m, own) is None
    refused(rpc("mod_support_reply", {"p_request": own, "p_body": "Ahoj"}, m), 403, "own_case")
    # A moderator can't open what they don't see.
    refused(rpc("mod_support_done", {"p_request": privacy}, m), 400, "not_found")


def test_a_pile_of_other_requests_doesn_t_push_safety_ones_off_the_list():
    """20261229000500_review_hold_fixes.sql: new requests list safety first, then privacy, then the
    rest, oldest first within each, so 200+ older junk requests don't hide a safety one."""
    w, a = worker(), admin()
    tag = uuid.uuid4().hex
    _db_scalar(f"insert into private.support_requests (topic, message, email, bot_state, created_at) "
               f"select 'other', 'Junk request number ' || g || ' {tag}', 'junk' || g || '@example.com', "
               f"'unchecked', now() - interval '1 day' + g * interval '1 second' from generate_series(1, 210) g")
    try:
        privacy = send_signed_in(w, "privacy")
        safety = send_signed_in(w, "safety")
        rows = queue(a)
        ids = [r["id"] for r in rows]
        assert len(rows) == 200 and safety in ids and privacy in ids
        topics = [r["topic"] for r in rows]
        assert topics.index("other") > ids.index(privacy) > ids.index(safety)
        assert topics == sorted(topics, key=lambda t: {"safety": 0, "privacy": 1}.get(t, 2))
        olds = [r["created_at"] for r in rows if r["topic"] == "other"]
        assert olds == sorted(olds)
    finally:
        _db_scalar(f"update private.support_requests set state = 'done', done_at = now() "
                   f"where message like '%{tag}'")


def _age_account(user, days):
    _db_scalar("set session_replication_role = replica; "
               f"update public.profiles set created_at = now() - interval '{days} days' where id = '{user.id}'")


def test_brand_new_accounts_come_after_the_others_within_a_topic():
    """20261229000600_review_followups.sql: 200 older safety requests from accounts a few minutes old
    don't hide a later one from an older account, nor the newest one from a new account."""
    a = admin()
    tag = uuid.uuid4().hex
    junk = worker()
    _db_scalar(f"insert into private.support_requests (user_id, topic, message, bot_state, created_at) "
               f"select '{junk.id}', 'safety', 'Junk safety request ' || g || ' {tag}', 'signed_in', "
               f"now() - interval '2 hours' + g * interval '1 second' from generate_series(1, 210) g")
    try:
        older = worker()
        _age_account(older, 30)
        real = send_signed_in(older, "safety")
        fresh = send_signed_in(worker(), "safety")
        rows = queue(a)
        ids = [r["id"] for r in rows]
        assert len(rows) == 200
        assert ids.index(real) < ids.index(fresh)
        # Requests from new accounts: newest first, so a fresh one isn't pushed past the 200.
        junk_rows = [r for r in rows if tag in r["message"]]
        assert junk_rows and ids.index(fresh) < ids.index(junk_rows[0]["id"])
        assert [r["created_at"] for r in junk_rows] == sorted((r["created_at"] for r in junk_rows), reverse=True)
    finally:
        _db_scalar(f"update private.support_requests set state = 'done', done_at = now() "
                   f"where message like '%{tag}' or state = 'new' and topic = 'safety' "
                   f"and created_at > now() - interval '1 minute'")


def test_brand_new_accounts_together_send_a_few_safety_requests_an_hour():
    _db_scalar("update private.support_settings set new_safety_per_hour = 0 where id")
    try:
        refused(rpc("submit_support_request", form("safety"), worker()), 429, "support_busy")
        # Other topics, and older accounts, aren't held by it.
        assert send_signed_in(worker(), "account")
        older = worker()
        _age_account(older, 30)
        assert send_signed_in(older, "safety")
        # The cap counts every brand-new account's safety request of the last hour.
        recent = int(_db_scalar("select count(*) from private.support_requests q where q.topic = 'safety' "
                                "and q.user_id is not null and q.created_at > clock_timestamp() - interval '1 hour' "
                                "and private.support_from_new_account(q.user_id, q.created_at)"))
        _db_scalar(f"update private.support_settings set new_safety_per_hour = {recent + 1} where id")
        assert send_signed_in(worker(), "safety")
        refused(rpc("submit_support_request", form("safety"), worker()), 429, "support_busy")
    finally:
        _db_scalar("update private.support_settings set new_safety_per_hour = 100000 where id")


# ----------------------------------------------------------------------------
# replies, done, the log
# ----------------------------------------------------------------------------

def test_a_reply_arrives_as_a_notice_whose_email_says_only_that_one_came():
    w, a = worker(age=16, name="Tomas Mlady"), admin()
    rid = send_signed_in(w, "safety")
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "   "}, a), 400, "support_reply_empty")
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "x" * 4001}, a), 400, "support_message_long")
    reply = "Dobrý den, váš účet je v pořádku. Ozvěte se, kdyby něco."
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": reply}, a))
    note = [n for n in notifications(w) if n["kind"] == "support"]
    assert len(note) == 1
    assert (note[0]["title"], note[0]["body"], note[0]["link_id"]) == ("Reply from Gigvanta support", reply, rid)
    assert _db_scalar("select private.email_group('support', 'Reply from Gigvanta support')") == "account"
    assert _db_scalar(f"select private.email_link('support', 'Reply from Gigvanta support', '{rid}')") == "#/support"
    items = json.loads(_db_scalar(f"select private.email_items_for('{w.id}', array['{note[0]['id']}'::uuid])"))
    assert items == [{"kind": "support", "title": "Reply from Gigvanta support", "link_id": rid, "job": None,
                      "name": None}]
    mail_ = json.loads(_db_scalar("select private.email_compose('x@testy.gigvanta.eu', 'account', 'worker', "
                                  f"'{json.dumps(items)}'::jsonb, true, '{w.id}')"))
    assert "pořádku" not in mail_["html"] + mail_["text"], "the email never carries the reply"
    assert "Gigvanta support replied" in mail_["text"] and "https://gigvanta.eu/#/support" in mail_["text"]
    # The sender reads it on the support page, without who wrote it.
    mine = ok(rpc("my_support_requests", {}, w))[0]
    assert mine["replies"] == [{"body": reply, "created_at": mine["replies"][0]["created_at"]}]
    # Staff see who answered.
    assert in_queue(a, rid)["replies"][0]["staff_name"] == a.data["full_name"]


def test_a_signed_out_sender_is_answered_by_email_not_by_a_notice():
    a = admin()
    rid, _ = send_signed_out("other")
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Dobrý den"}, a), 400, "support_no_account")


def test_done_reopen_and_the_log():
    w, a, m = worker(), admin(), moderator()
    rid = send_signed_in(w, "safety")
    secret = send_signed_in(employer(), "privacy")
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Řešíme to."}, m))
    assert ok(rpc("mod_support_done", {"p_request": rid}, m)) == {"id": rid, "state": "done"}
    assert in_queue(m, rid) is None and in_queue(m, rid, "done")["done_at"]
    assert row(f"id = '{rid}'")["done_by"] == m.id
    ok(rpc("mod_support_done", {"p_request": secret}, a))
    ok(rpc("mod_support_done", {"p_request": rid, "p_done": False}, a))
    assert in_queue(a, rid)["state"] == "new"
    assert ok(rpc("my_support_requests", {}, w))[0]["state"] == "new"

    log = [r for r in ok(rpc("mod_log", {"p_limit": 200}, a)) if r["action"] == "support"]
    mine = [(r["decision"], r["moderator_id"]) for r in log if r["target_id"] == rid]
    assert mine == [("reopen", a.id), ("done", m.id), ("reply", m.id)]
    r = next(r for r in log if r["target_id"] == rid and r["decision"] == "reply")
    assert (r["target_kind"], r["note"], r["details"]) == ("support", None, {"topic": "safety"})
    assert "Řešíme" not in json.dumps(log)
    # A moderator's log has the safety ones only.
    mod_log = [r for r in ok(rpc("mod_log", {"p_limit": 200}, m)) if r["action"] == "support"]
    assert any(r["target_id"] == rid for r in mod_log)
    assert not any(r["target_id"] == secret for r in mod_log)
    assert any(r["target_id"] == secret for r in log)


def test_the_data_download_has_the_own_requests_and_replies():
    w, a = worker(), admin()
    rid = send_signed_in(w, "privacy")
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Data vám pošleme."}, a))
    data = ok(rpc("export_my_data", {}, w))
    got = [s for s in data["support_requests"] if s["id"] == rid]
    assert len(got) == 1 and got[0]["replies"][0]["body"] == "Data vám pošleme."
    assert "staff_id" not in json.dumps(got) and "ip_hash" not in json.dumps(got)
    assert a.id not in json.dumps(data["support_requests"])
    assert ok(rpc("export_my_data", {}, worker()))["support_requests"] == []


def test_a_deleted_account_s_request_stays_without_a_way_to_answer():
    w, a = worker(), admin()
    rid = send_signed_in(w, "account")
    _db_scalar(f"delete from auth.users where id = '{w.id}'")
    kept = row(f"id = '{rid}'")
    assert kept is not None and kept["user_id"] is None
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Dobrý den"}, a), 400, "support_no_account")


def test_the_migration_applies_again():
    from email_kit import migrate_again
    out = migrate_again(MIGRATION)
    assert out.returncode == 0, out.stderr
    out = migrate_again(MIGRATION)
    assert out.returncode == 0, out.stderr
    assert _db_scalar("select count(*) from private.support_settings") == "1"
    assert _db_scalar("select count(*) from private.rate_limits where kind = 'support'") == "2"


def test_a_moderator_s_log_leaves_out_their_own_requests_and_the_download_has_both_keys():
    """20261229000600_review_followups.sql keeps what main's 20261228 files give mod_log and
    export_my_data."""
    a, m = admin(), moderator()
    rid = send_signed_in(m, "safety")
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Řešíme to."}, a))
    assert any(r["target_id"] == rid for r in ok(rpc("mod_log", {"p_limit": 200}, a)))
    assert not any(r["target_id"] == rid for r in ok(rpc("mod_log", {"p_limit": 200}, m)))
    # A moderation_log row about the moderator's own account.
    _db_scalar(f"insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision) "
               f"values ('{a.id}', 'report', 'user', '{m.id}', 'uphold')")
    assert any(r["target_id"] == m.id for r in ok(rpc("mod_log", {"p_limit": 200}, a)))
    assert not any(r["target_id"] == m.id for r in ok(rpc("mod_log", {"p_limit": 200}, m)))
    data = ok(rpc("export_my_data", {}, m))
    assert "profile_text_held" in data and "support_requests" in data
    assert [s["id"] for s in data["support_requests"]] == [rid]
