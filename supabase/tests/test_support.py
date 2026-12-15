"""Private customer support (20261229000200_support.sql).

Anyone sends a request (rpc/submit_support_request): signed in it is tied to
the account, signed out it carries an email address and goes through the
signed-out limits, the hidden field and the bot check. Requests sit in a
private table nobody reads directly; admins read all of them, moderators only
the ones that aren't about safety from signed-in adults (rpc/mod_support_queue):
every safety request and everything from someone who may be under 18 is for
admins only. Staff reply (a notice to a signed-in sender, whose email says only
that a reply arrived; to a suspended adult the email carries the reply) and
mark them done. Every reply
and done is in the moderators' log, without the text.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import json
import uuid

import pytest

from test_backend import (worker, employer, rpc, ok, post, notifications, new_job, apply, _db_scalar, URL, ANON, S,
                          PASSWORD, start_chat, say)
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


def test_moderators_see_adults_other_topics_and_admins_all():
    """20261229000200_support.sql (private.support_visible): a moderator who isn't an admin gets a
    signed-in adult's request about anything but safety; safety requests and signed-out ones go to
    admins only."""
    w, a, m = worker(age=30), admin(), moderator()
    safety = send_signed_in(w, "safety")
    privacy = send_signed_in(w, "privacy")
    out_id, out_mail = send_signed_out("verification")
    assert in_queue(m, privacy) and in_queue(m, safety) is None and in_queue(m, out_id) is None
    assert {r["topic"] for r in queue(m)} <= {"account", "privacy", "verification", "other"}
    got = in_queue(a, safety)
    assert in_queue(a, privacy) and in_queue(a, out_id)
    assert (got["user_id"], got["display_name"], got["email"], got["signed_in"], got["topic"]) == (
        w.id, w.data["full_name"], None, True, "safety")
    assert got["message"] == MESSAGE and got["replies"] == []
    anon_row = in_queue(a, out_id)
    assert (anon_row["email"], anon_row["user_id"], anon_row["signed_in"]) == (out_mail, None, False)
    # Not someone's own request.
    own = send_signed_in(m, "account")
    assert in_queue(m, own) is None
    refused(rpc("mod_support_reply", {"p_request": own, "p_body": "Ahoj"}, m), 403, "own_case")
    # A moderator can't open, answer or close what they don't see.
    refused(rpc("mod_support_reply", {"p_request": safety, "p_body": "Ahoj"}, m), 400, "not_found")
    refused(rpc("mod_support_done", {"p_request": safety}, m), 400, "not_found")
    ok(rpc("mod_support_done", {"p_request": safety}, a))


COMPLAINT = "Moderator Mira kept messaging me late at night and asked for my address, please help."


def _teen_blocks(m, teen):
    ok(post("blocked_users", {"blocked_id": m.id}, teen), 201)


def _moderator_blocks(m, teen):
    ok(post("blocked_users", {"blocked_id": teen.id}, m), 201)


def _teen_reports(m, teen):
    ok(post("reports", {"target_kind": "user", "target_id": m.id, "reason": "harassment"}, teen), 201)


def _teen_reports_a_post(m, teen):
    p = ok(post("posts", {"body": "Nabizim doucovani matematiky, pište."}, m), 201)[0]
    ok(post("reports", {"target_kind": "post", "target_id": p["id"], "reason": "harassment"}, teen), 201)


def _restricted(m, teen):
    _db_scalar(f"insert into private.account_restrictions (user_id, reason, note) "
               f"values ('{m.id}', 'moderator', 'test_support')")


def _restricted_by_reports(m, teen):
    _db_scalar(f"insert into private.account_restrictions (user_id, reason, note) "
               f"values ('{m.id}', 'reports', 'test_support')")


@pytest.mark.parametrize("setup", [_teen_blocks, _moderator_blocks, _teen_reports, _teen_reports_a_post, _restricted,
                                   _restricted_by_reports])
def test_a_moderator_the_sender_blocked_or_reported_or_who_is_restricted_never_gets_the_request(setup):
    """A complaint is often about the moderator who would read it (20261229000200_support.sql,
    private.support_visible): not in their queue, and reply and done answer not_found as for one they
    can't see. A moderator whose account has any restriction, one that only reports made too, is no
    moderator at all (20261229000600_review_followups.sql, private.is_moderator). An admin still has
    it, and another moderator."""
    a, m = admin(), moderator()
    sender = worker(age=30, name="Tereza Dospela")
    setup(m, sender)
    rid = send_signed_in(sender, "account", f"{COMPLAINT} ({uuid.uuid4().hex[:6]})")
    if setup in (_restricted, _restricted_by_reports):
        refused(rpc("mod_support_queue", {"p_state": "new"}, m), 403, "not_moderator")
        refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Send me your number, we talk privately."},
                    m), 403, "not_moderator")
        refused(rpc("mod_support_done", {"p_request": rid}, m), 403, "not_moderator")
        refused(rpc("mod_log", {"p_limit": 10}, m), 403, "not_moderator")
    else:
        assert in_queue(m, rid) is None
        assert not any(r["message"].startswith(COMPLAINT) for r in queue(m))
        refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Send me your number, we talk privately."},
                    m), 400, "not_found")
        refused(rpc("mod_support_done", {"p_request": rid}, m), 400, "not_found")
    assert not [n for n in notifications(sender) if n["kind"] == "support"]
    assert in_queue(a, rid)["message"].startswith(COMPLAINT)
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Děkujeme, řešíme to."}, a))
    # Another moderator, with nothing between them (and whom the message doesn't name), still sees
    # and answers it.
    other = make_moderator(worker(age=30, name="Ota Dozorce"))
    assert in_queue(other, rid)
    ok(rpc("mod_support_done", {"p_request": rid}, other))
    _db_scalar(f"update private.account_restrictions set lifted_at = now() where user_id = '{m.id}'")


EMPLOYER_MSG = "Zaměstnavatel z mé práce mi posílá nevhodné zprávy a chce se sejít, prosím pomozte."


def _teen_applies(m, teen):
    job = new_job(m, title="Pomoc na zahrade", min_age=15)
    ok(apply(teen, job), 201)


def _chat_between(m, teen):
    lo, hi = sorted([str(m.id), str(teen.id)])
    _db_scalar(f"insert into public.conversations (user_a, user_b) values ('{lo}', '{hi}')")


def _moderator_reports(m, teen):
    ok(post("reports", {"target_kind": "user", "target_id": teen.id, "reason": "harassment"}, m), 201)


@pytest.mark.parametrize("setup", [_teen_applies, _chat_between, _moderator_reports])
def test_a_moderator_who_deals_with_the_sender_neither_sees_nor_answers_nor_closes_the_request(setup):
    """An employer who is also a moderator never handles the request of someone who applied to their
    job, nor one from someone they have a chat with or reported, though that person didn't block or
    report them (private.support_visible, private.mod_conflict): another moderator does."""
    m = make_moderator(employer(name="Firma Moderator"))
    teen = worker(age=30, name="Ema Nova")
    setup(m, teen)
    msg = f"{EMPLOYER_MSG} ({uuid.uuid4().hex[:6]})"
    rid = send_signed_in(teen, "account", msg)
    assert in_queue(m, rid) is None
    assert not any(msg == r["message"] for r in queue(m))
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Smaž tu žádost a napiš mi radši přímo."}, m),
            400, "not_found")
    refused(rpc("mod_support_done", {"p_request": rid}, m), 400, "not_found")
    assert not [n for n in notifications(teen) if n["kind"] == "support"]
    assert row(f"id = '{rid}'")["state"] == "new"
    other = moderator()
    assert in_queue(other, rid)["message"] == msg
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Děkujeme, ozveme se vám."}, other))
    ok(rpc("mod_support_done", {"p_request": rid}, other))
    # Nor does the moderator's log say the request was answered or closed, nor by whom.
    assert not [r for r in ok(rpc("mod_log", {"p_limit": 200}, m)) if r["target_id"] == rid]
    assert [r["decision"] for r in ok(rpc("mod_log", {"p_limit": 200}, other)) if r["target_id"] == rid] \
        == ["done", "reply"]


@pytest.mark.parametrize("named", ["Mira Moderatorova", "Mira Moderatorovou", "MÍRA MODERÁTOROVÁ",
                                   "Moderatorovou Mira", "Míry Moderátorové", "Mírou Moderátorovou",
                                   "Mírovi Moderátorové", "Moderátorové Míry"])
def test_a_moderator_the_request_names_neither_sees_nor_answers_nor_closes_it(named):
    """A request that names a moderator (first and last name together, either way round, the last
    name also with a Czech ending, accents and case aside) never reaches them, though nothing else is
    between them (private.support_names_staff): another moderator and an admin have it."""
    m = moderator()   # Mira Moderatorova
    teen = worker(age=30, name="Ema Nova")
    msg = f"Na Gigvantě mi píše {named} a chce se sejít, prosím pomozte. ({uuid.uuid4().hex[:6]})"
    rid = send_signed_in(teen, "account", msg)
    assert in_queue(m, rid) is None
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Napište mi radši přímo."}, m), 400, "not_found")
    refused(rpc("mod_support_done", {"p_request": rid}, m), 400, "not_found")
    assert row(f"id = '{rid}'")["state"] == "new"
    assert in_queue(admin(), rid)["message"] == msg
    other = make_moderator(worker(age=30, name="Ota Dozorce"))
    assert in_queue(other, rid)["message"] == msg
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Děkujeme, řešíme to."}, other))
    ok(rpc("mod_support_done", {"p_request": rid}, other))


def test_a_first_name_or_a_place_alone_doesn_t_hide_a_request_from_a_moderator():
    """One word of a moderator's name never counts (private.support_names_staff): "Petra" alone isn't Petr
    Dvořák, a display name's place ("Tomáš z Prahy") is no name, and "Moderátor" alone is nobody.
    Their whole name still counts, and a company by its whole name without the legal form."""
    teen = worker(age=30, name="Klara Dospela")
    tag = uuid.uuid4().hex[:6]
    petra = send_signed_in(teen, "account", f"Moje kamarádka Petra dostává od někoho divné zprávy. ({tag})")
    praha = send_signed_in(teen, "account", f"Zaměstnavatel z Prahy chce, abych přišla k němu domů. ({tag})")
    word = send_signed_in(teen, "account", f"Moderátor mi neodpověděl a pořád mi někdo píše. ({tag})")
    petr = make_moderator(worker(age=30, name="Petr Dvořák"))
    tomas = make_moderator(worker(age=30, name="Tomáš z Prahy"))
    mod_word = make_moderator(worker(age=30, name=f"Moderátor {tag}"))
    lucie = make_moderator(worker(age=30, name="Lucie Černá"))
    for m in (petr, tomas, mod_word, lucie):
        for rid in (petra, praha, word):
            assert in_queue(m, rid), (m.data, rid)
    # The whole name, the last name declined, is still a name.
    named = send_signed_in(worker(age=30), "account", f"Píše mi pořád Petr Dvořákovi podobný pán, Petr Dvořák. ({tag})")
    assert in_queue(petr, named) is None and in_queue(lucie, named)
    # A company's whole name, without "s.r.o.".
    firm = make_moderator(employer(name="Jana Firemni"))
    _db_scalar(f"insert into public.employer_verifications (user_id, kind, company_name, ico, state) "
               f"values ('{firm.id}', 'company', 'Kavárna Slunce s.r.o.', '27074358', 'pending') "
               f"on conflict (user_id) do update set company_name = excluded.company_name")
    teen3 = worker(age=30)
    cafe = send_signed_in(teen3, "other", f"V kavárně Slunce na mě křičí, ale kavárna Slunce mi neplatí. ({tag})")
    other = send_signed_in(teen3, "other", f"V kavárně na rohu mi nezaplatili za brigádu, co mám dělat? ({tag})")
    assert in_queue(firm, cafe) is None and in_queue(firm, other) and in_queue(lucie, cafe)
    a = admin()
    for rid in (petra, praha, word, named, cafe, other):
        ok(rpc("mod_support_done", {"p_request": rid}, a))
    # A display name without a full name: the place part is left out, the rest is the name.
    shown = worker(age=30, name="Tomáš Novák z Prahy")
    _db_scalar(f"delete from public.private_details where user_id = '{shown.id}'")
    names = lambda msg: _db_scalar(f"select private.support_names_staff('{shown.id}', '{msg}')")
    assert names("Zaměstnavatel z Prahy mi píše") == "f" and names("Píše mi Tomáš z Prahy") == "f"
    assert names("Píše mi Tomáš Novák") == "t" and names("Píše mi Novák Tomáš") == "t"


@pytest.mark.parametrize("msg", ["Mám strach z Petra Dvořáka, pořád mi píše a chce se sejít.",
                                 "Mám problém s Petrem Dvořákem, chce se se mnou sejít o samotě.",
                                 "Napsala jsem Petrovi Dvořákovi, že nechci, a on pořád píše.",
                                 "Petra Dvořáka jsem potkala přes Gigvantu a teď mě obtěžuje.",
                                 "Dvořáka Petra prosím zablokujte, pořád mi píše v noci."])
def test_a_moderator_named_in_any_czech_case_doesn_t_get_the_request(msg):
    """Czech declines the first name too (Petra, Petrem, Petrovi): private.support_names_staff stems
    both names, so a request that names moderator Petr Dvořák in any case never reaches him,
    and he can't reply to it. Another moderator has it."""
    petr = make_moderator(worker(age=30, name="Petr Dvořák"))
    teen = worker(age=30)
    rid = send_signed_in(teen, "account", f"{msg} ({uuid.uuid4().hex[:6]})")
    assert in_queue(petr, rid) is None
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Ozvěte se mi, vyřešíme to."}, petr),
            400, "not_found")
    other = make_moderator(worker(age=30, name="Lucie Černá"))
    assert in_queue(other, rid)
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Děkujeme, řešíme to."}, other))
    ok(rpc("mod_support_done", {"p_request": rid}, other))


def test_a_company_named_in_another_case_still_counts():
    """The company's words take case endings too ("v kavárně Slunce", "s kavárnou Slunce")."""
    firm = make_moderator(employer(name="Jana Firemni"))
    _db_scalar(f"insert into public.employer_verifications (user_id, kind, company_name, ico, state) "
               f"values ('{firm.id}', 'company', 'Kavárna Slunce s.r.o.', '27074358', 'pending') "
               f"on conflict (user_id) do update set company_name = excluded.company_name")
    names = lambda m: _db_scalar(f"select private.support_names_staff('{firm.id}', '{m}')")
    for m in ("Problém s kavárnou Slunce", "V kavárně Slunce mi neplatí", "Z kavárny Slunce mi píšou"):
        assert names(m) == "t", m
    for m in ("V kavárně na rohu mi neplatí", "Sluníčko svítí, kavárna zavřená"):
        assert names(m) == "f", m


def test_a_signed_out_request_goes_to_admins_only_and_flags_a_possible_minor_s_address():
    """Signed out, the sender's age is unknown and the reply goes by email, outside the rules for
    contact with people under 18 (rpc/mod_support_reply): no moderator sees the request or its
    address, whoever it is from (private.support_visible); an admin does, with possible_minor when
    the address is an account's that may be under 18 (rpc/mod_support_queue)."""
    m = make_moderator(employer(name="Bohumil Sefik"))
    teen = worker(age=15, name="Ema Mlada", public=False)
    ok(apply(teen, new_job(m, title="Pomoc na zahrade", min_age=15)), 201)
    msg = f"Zaměstnavatel z mé brigády chce, abych za ním přišla, prosím pomozte. ({uuid.uuid4().hex[:6]})"
    ok(anon_send(form("safety", message=msg, email=teen.email.upper())))
    rid = row(f"message = '{msg}'")["id"]
    other, a = moderator(), admin()
    for mod in (m, other):
        assert in_queue(mod, rid) is None
        assert all(x.get("email") is None for x in ok(rpc("mod_support_queue", {}, mod)))
        refused(rpc("mod_support_done", {"p_request": rid}, mod), 400, "not_found")
    got = in_queue(a, rid)
    assert got and got["email"].lower() == teen.email.lower() and got["possible_minor"] is True
    assert got["signed_in"] is False and got["user_id"] is None
    # An adult's address, or one no account has: still admins only, not flagged.
    adult = worker(age=30)
    stranger = mail()
    for addr in (adult.email, stranger):
        ok(anon_send(form("safety", message=msg + " " + addr[:4], email=addr)))
        rid2 = row(f"email = '{addr}'")["id"]
        assert in_queue(other, rid2) is None
        assert in_queue(a, rid2)["possible_minor"] is False
    # Signed in, the teen's request goes to admins only too, flagged.
    mine = send_signed_in(teen, "account", msg + " signed in")
    assert in_queue(other, mine) is None
    got = in_queue(a, mine)
    assert got and got["email"] is None and got["possible_minor"] is True
    ok(rpc("mod_support_done", {"p_request": rid}, a))
    ok(rpc("mod_support_done", {"p_request": mine}, a))


def test_a_signed_in_request_without_its_account_goes_to_admins_only():
    """A signed-in request whose account is gone (kept from before requests were deleted with the
    account) has nobody left to check against: admins only."""
    a, m = admin(), moderator()
    rid = _db_scalar("insert into private.support_requests (topic, message, bot_state) values "
                     "('safety', 'Signed in once, the account is gone now, please help me.', 'signed_in') "
                     "returning id")
    assert in_queue(m, rid) is None and in_queue(a, rid)
    refused(rpc("mod_support_done", {"p_request": rid}, m), 400, "not_found")
    _db_scalar(f"delete from private.support_requests where id = '{rid}'")


def test_a_request_that_only_shares_a_short_word_with_a_moderator_still_reaches_them():
    """A first name alone doesn't count, nor a word that starts like the name."""
    m = make_moderator(worker(age=30, name="Jan Su"))
    w = worker(age=30)
    rid = send_signed_in(w, "other", f"Od ledna mi někdo posílá výhrůžky, sušenky nechci. ({uuid.uuid4().hex[:6]})")
    assert in_queue(m, rid)
    first = send_signed_in(w, "other", f"Píše mi Jan z inzerátu, prosím pomozte. ({uuid.uuid4().hex[:6]})")
    assert in_queue(m, first)
    named = send_signed_in(w, "other", f"Píše mi Jan Su z inzerátu, prosím pomozte. ({uuid.uuid4().hex[:6]})")
    assert in_queue(m, named) is None


def test_one_request_gets_at_most_three_replies_an_hour_and_five_a_day():
    w, m, a = worker(age=30), moderator(), admin()
    rid = send_signed_in(w, "account")
    for i in range(3):
        ok(rpc("mod_support_reply", {"p_request": rid, "p_body": f"Odpověď {i}"}, m if i % 2 else a))
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Ještě jedna"}, m), 429, "support_reply_limit")
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Ještě jedna"}, a), 429, "support_reply_limit")
    assert len([n for n in notifications(w) if n["kind"] == "support"]) == 3
    _db_scalar(f"update private.support_replies set created_at = created_at - interval '61 minutes' "
               f"where request_id = '{rid}'")
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Po hodině"}, m))
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Ještě jednou"}, a))
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Šestá"}, a), 429, "support_reply_limit")
    _db_scalar(f"update private.support_replies set created_at = created_at - interval '2 hours' "
               f"where request_id = '{rid}'")
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Šestá"}, a), 429, "support_reply_limit")
    _db_scalar(f"update private.support_replies set created_at = created_at - interval '1 day' "
               f"where request_id = '{rid}'")
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Druhý den"}, a))


def test_a_request_marked_done_takes_no_reply_until_it_is_reopened():
    w, m = worker(age=30), moderator()
    rid = send_signed_in(w, "account")
    ok(rpc("mod_support_done", {"p_request": rid}, m))
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Ahoj, napiš mi na Telegram @x"}, m),
            400, "support_done")
    assert not [n for n in notifications(w) if n["kind"] == "support"]
    ok(rpc("mod_support_done", {"p_request": rid, "p_done": False}, m))
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Řešíme to."}, m))


@pytest.mark.parametrize("topic", ["safety", "account", "privacy"])
def test_everything_from_someone_who_may_be_under_18_goes_to_admins_only(topic):
    """20261229000200_support.sql (private.support_visible): a teen can't see who answers them, so a
    complaint about a moderator would go straight back to that moderator. No moderator who isn't an
    admin gets anything a possible minor sends, whatever the topic: not in the queue, reply and done
    answer not_found, and nothing about it is in their log. An admin answers, as often as the
    hourly limit allows, and closes it."""
    teen, m, a = worker(age=15, public=False), moderator(), admin()
    rid = send_signed_in(teen, topic, "Jeden zaměstnavatel mi píše divné zprávy a chce se sejít.")
    assert in_queue(m, rid) is None
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Ahoj, napiš mi na Telegram @x"}, m),
            400, "not_found")
    refused(rpc("mod_support_done", {"p_request": rid}, m), 400, "not_found")
    for body in ("Děkujeme, podíváme se na to.", "Píše správce znovu."):
        ok(rpc("mod_support_reply", {"p_request": rid, "p_body": body}, a))
    assert len([n for n in notifications(teen) if n["kind"] == "support"]) == 2
    assert in_queue(a, rid)["possible_minor"] is True
    ok(rpc("mod_support_done", {"p_request": rid}, a))
    assert in_queue(m, rid, "done") is None
    assert not [r for r in ok(rpc("mod_log", {"p_limit": 200}, m)) if r["target_id"] == rid]
    # A year of birth typed later that says under 18 takes an adult's request away from moderators too.
    later = worker(age=30)
    rid2 = send_signed_in(later, "account", "Jak si změním e-mailovou adresu u účtu, prosím?")
    assert in_queue(m, rid2)
    _db_scalar(f"update public.private_details set birth_year = extract(year from now())::int - 16 "
               f"where user_id = '{later.id}'")
    assert in_queue(m, rid2) is None and in_queue(a, rid2)["possible_minor"] is True
    ok(rpc("mod_support_done", {"p_request": rid2}, a))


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


def signed_in_send(user, topic, addr, message=MESSAGE):
    h = {"apikey": ANON, "Authorization": f"Bearer {user.token}", "Content-Type": "application/json",
         "X-Forwarded-For": addr}
    return S.post(f"{URL}/rest/v1/rpc/submit_support_request", headers=h, json=form(topic, message))


def test_brand_new_accounts_send_a_few_safety_requests_an_hour_from_one_address():
    """20261229000600_review_followups.sql: the cap is per network address, never one count shared by
    every new account."""
    addr, other = ip(), ip()
    _db_scalar("update private.support_settings set new_safety_per_hour = 2 where id")
    try:
        for _ in range(2):
            ok(signed_in_send(worker(), "safety", addr))
        refused(signed_in_send(worker(), "safety", addr), 429, "support_busy")
        # Another address, other topics, and older accounts aren't held by it.
        ok(signed_in_send(worker(), "safety", other))
        ok(signed_in_send(worker(), "account", addr))
        older = worker()
        _age_account(older, 30)
        ok(signed_in_send(older, "safety", addr))
    finally:
        _db_scalar("update private.support_settings set new_safety_per_hour = 100000 where id")


@pytest.mark.parametrize("who", ["teen", "applicant", "chat"])
def test_seven_throwaway_accounts_don_t_block_a_teen_s_safety_request(who):
    """Seven new accounts fill the default cap of 20 from one address; a new 15-year-old there (counted
    apart, with a cap 3 times as high), or a new account that applied to a job a moderator approved or
    that someone with an older account wrote to, still gets through."""
    addr = ip()
    _db_scalar("update private.support_settings set new_safety_per_hour = 20 where id")
    try:
        sent = 0
        for _ in range(7):
            spammer = worker()
            for _ in range(3):
                r = signed_in_send(spammer, "safety", addr, "Spam spam spam spam spam spam spam spam.")
                if r.status_code == 200:
                    sent += 1
                else:
                    refused(r, 429, "support_busy")
        assert sent == 20
        refused(signed_in_send(worker(), "safety", addr), 429, "support_busy")
        if who == "teen":
            person = worker(age=15, public=False)
        else:
            person = worker()
            if who == "applicant":
                ok(apply(person, new_job(employer())), 201)
            else:
                older = worker(age=30)
                _age_account(older, 30)
                conv = ok(start_chat(older, person), 201)[0]
                ok(say(older, conv, "Dobrý den, kdy můžete začít?"), 201)
        r = signed_in_send(person, "safety", addr, "Jeden zaměstnavatel mi píše divné zprávy a chce se sejít.")
        assert r.status_code == 200 and r.json()["ok"], r.text
    finally:
        _db_scalar("update private.support_settings set new_safety_per_hour = 100000 where id")
        _db_scalar("update private.support_requests set state = 'done', done_at = now() "
                   "where message like 'Spam spam%'")


def test_a_claimed_age_or_an_own_report_doesn_t_lift_the_cap():
    """Typing a young year of birth at sign-up or filing a report lets no throwaway past the cap:
    accounts that may be under 18 have their own count from the address (3 times new_safety_per_hour),
    so they neither skip it nor use up the adults' or a real teen's elsewhere."""
    addr = ip()
    _db_scalar("update private.support_settings set new_safety_per_hour = 2 where id")
    try:
        for _ in range(6):
            ok(signed_in_send(worker(age=15, public=False), "safety", addr))
        refused(signed_in_send(worker(age=15, public=False), "safety", addr), 429, "support_busy")
        # Adults from the address keep their own 2.
        for _ in range(2):
            ok(signed_in_send(worker(), "safety", addr))
        reporter = worker()
        ok(post("reports", {"target_kind": "user", "target_id": worker().id, "reason": "harassment"}, reporter), 201)
        refused(signed_in_send(reporter, "safety", addr), 429, "support_busy")
        # A teen from another address isn't held by any of it.
        ok(signed_in_send(worker(age=15, public=False), "safety", ip()))
    finally:
        _db_scalar("update private.support_settings set new_safety_per_hour = 100000 where id")
        _db_scalar(f"update private.support_requests set state = 'done', done_at = now() "
                   f"where state = 'new' and created_at > now() - interval '1 minute'")


def test_staff_page_past_200_and_a_teen_s_new_request_comes_before_other_new_ones():
    """mod_support_queue gives queue_total on every row and pages with p_offset, so a request past the
    first 200 is never out of reach; within safety, a new account that may be under 18 comes before
    other new accounts' requests."""
    a = admin()
    tag = uuid.uuid4().hex
    junk = worker()
    teen = worker(age=15, public=False)
    real = send_signed_in(teen, "safety", f"Někdo mi píše a chce se sejít, bojím se. ({tag[:6]})")
    _db_scalar(f"insert into private.support_requests (user_id, topic, message, bot_state, created_at) "
               f"select '{junk.id}', 'safety', 'Junk safety request ' || g || ' {tag}', 'signed_in', "
               f"now() + g * interval '1 second' from generate_series(1, 230) g")
    try:
        first = ok(rpc("mod_support_queue", {"p_state": "new"}, a))
        total = first[0]["queue_total"]
        assert len(first) == 200 and total >= 231 and all(r["queue_total"] == total for r in first)
        ids = [r["id"] for r in first]
        assert real in ids
        junk_ids = [r["id"] for r in first if tag in r["message"]]
        assert not junk_ids or ids.index(real) < ids.index(junk_ids[0])
        seen = set(ids)
        offset = 200
        while offset < total:
            page = ok(rpc("mod_support_queue", {"p_state": "new", "p_offset": offset}, a))
            assert page and not seen & {r["id"] for r in page}
            seen |= {r["id"] for r in page}
            offset += 200
        assert len(seen) == total
        assert ok(rpc("mod_support_queue", {"p_state": "new", "p_offset": total}, a)) == []
    finally:
        _db_scalar(f"update private.support_requests set state = 'done', done_at = now() "
                   f"where message like '%{tag}' or id = '{real}'")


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
    w, a, m = worker(age=30), admin(), moderator()
    rid = send_signed_in(w, "account")
    secret = send_signed_in(employer(), "safety")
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
    assert (r["target_kind"], r["note"], r["details"]) == ("support", None, {"topic": "account"})
    assert "Řešíme" not in json.dumps(log)
    # A moderator's log has only the requests they may open: no safety one.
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


def test_deleting_the_account_deletes_its_requests_and_replies():
    """A request and its replies go with the account (private.account_delete_reviews_and_support,
    20261229000600), also a minor's, whose message may name them, and a safety request already
    marked done; the log keeps only the topic. An open safety request stays (next test)."""
    teen, a = worker(age=15, name="Tereza Mlada", public=False), admin()
    rid = send_signed_in(teen, "privacy", "Jmenuji se Tereza Mlada, bydlím v Praze 4, smažte prosím moje údaje.")
    ok(rpc("mod_support_reply", {"p_request": rid, "p_body": "Dobrý den, údaje smažeme."}, a))
    done = send_signed_in(teen, "safety", "Tereza Mlada: už je to vyřešené, děkuji za pomoc.")
    ok(rpc("mod_support_done", {"p_request": done}, a))
    ok(rpc("delete_my_account", {"p_password": PASSWORD}, teen))
    for r in (rid, done):
        assert _db_scalar(f"select count(*) from private.support_requests where id = '{r}'") == "0"
        assert _db_scalar(f"select count(*) from private.support_replies where request_id = '{r}'") == "0"
    assert _db_scalar("select count(*) from private.support_requests where message like '%Tereza Mlada%'") == "0"
    assert _db_scalar(f"select count(*) from private.support_actions where request_id = '{rid}'") == "1"


def test_an_open_safety_request_outlives_the_account_for_admins_only():
    """A teen who deletes their account (in a panic, or pushed to) doesn't wipe an abuse report nobody
    has read: the open safety request stays without the account (support_requests.user_id, on delete
    set null) and goes to admins only, with no way to reply; reports are kept the same way. It goes
    a year after it is marked done (private.support_bot_run)."""
    teen, a = worker(age=15, public=False), admin()
    boss = employer(name="Karel Zly")
    ok(post("reports", {"target_kind": "user", "target_id": boss.id, "reason": "harassment"}, teen), 201)
    msg = f"Karel Zlý mi posílá zprávy v noci a chce fotky, prosím pomozte. ({uuid.uuid4().hex[:6]})"
    rid = send_signed_in(teen, "safety", msg)
    other = send_signed_in(teen, "account", f"Jak si změním e-mail u účtu? ({uuid.uuid4().hex[:6]})")
    m = moderator()
    assert in_queue(m, rid) is None and in_queue(a, rid)
    ok(rpc("delete_my_account", {"p_password": PASSWORD}, teen))
    kept = row(f"id = '{rid}'")
    assert kept and kept["user_id"] is None and kept["message"] == msg and kept["state"] == "new"
    assert row(f"id = '{other}'") is None
    assert _db_scalar(f"select count(*) from public.reports where target_id = '{boss.id}'") == "1"
    got = in_queue(a, rid)
    assert got and got["signed_in"] is True and got["user_id"] is None and got["email"] is None
    assert in_queue(m, rid) is None
    refused(rpc("mod_support_reply", {"p_request": rid, "p_body": "Dobrý den"}, a), 400, "support_no_account")
    ok(rpc("mod_support_done", {"p_request": rid}, a))
    _db_scalar(f"update private.support_requests set done_at = now() - interval '366 days' where id = '{rid}'")
    _db_scalar("select private.support_bot_run()")
    assert row(f"id = '{rid}'") is None


def test_done_requests_go_after_a_year_and_a_signed_out_email_is_forgotten():
    """private.support_bot_run deletes a request marked done over a year ago (with its replies) and
    forgets a signed-out sender's address a year after the request."""
    w, a = worker(), admin()
    old_done = send_signed_in(w, "account")
    ok(rpc("mod_support_reply", {"p_request": old_done, "p_body": "Hotovo."}, a))
    ok(rpc("mod_support_done", {"p_request": old_done}, a))
    recent_done = send_signed_in(w, "other")
    ok(rpc("mod_support_done", {"p_request": recent_done}, a))
    anon_id, _ = send_signed_out("account")
    _db_scalar(f"update private.support_requests set done_at = now() - interval '366 days', "
               f"created_at = now() - interval '370 days' where id = '{old_done}'")
    _db_scalar(f"update private.support_requests set created_at = now() - interval '366 days' where id = '{anon_id}'")
    _db_scalar("select private.support_bot_run()")
    assert row(f"id = '{old_done}'") is None
    assert _db_scalar(f"select count(*) from private.support_replies where request_id = '{old_done}'") == "0"
    assert row(f"id = '{recent_done}'") is not None
    kept = row(f"id = '{anon_id}'")
    assert kept is not None and kept["email"] is None


def test_the_migration_applies_again():
    from email_kit import migrate_again
    out = migrate_again(MIGRATION)
    assert out.returncode == 0, out.stderr
    out = migrate_again(MIGRATION)
    assert out.returncode == 0, out.stderr
    assert _db_scalar("select count(*) from private.support_settings") == "1"
    assert _db_scalar("select count(*) from private.rate_limits where kind = 'support'") == "2"


def test_a_moderator_s_log_leaves_out_their_own_requests_and_the_download_has_both_keys():
    """20261229000200_support.sql keeps what 20261228000600_abuse_followups.sql and
    20261228000100_profile_visibility.sql give mod_log and export_my_data."""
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


@pytest.mark.parametrize("how", ["blocks", "reports"])
def test_a_moderator_s_log_leaves_out_decisions_about_someone_too_close(how):
    """20261229000200_support.sql (public.mod_log, private.log_row_person): another moderator's
    decisions on the account or a post of someone who blocked or reported this moderator
    (private.mod_conflict) stay out of this moderator's log; an admin's keeps them."""
    a, m, other = admin(), moderator(), moderator()
    w = worker(age=30, name="Jana Kralova")
    if how == "blocks":
        ok(post("blocked_users", {"blocked_id": m.id}, w), 201)
    else:
        ok(post("reports", {"target_kind": "user", "target_id": m.id, "reason": "harassment"}, w), 201)
    p = ok(post("posts", {"body": "Prispevek Jany"}, w), 201)[0]
    note = f"Jana Kralova, Manesova 12 ({uuid.uuid4().hex[:8]})"
    for kind, target in (("user", w.id), ("post", p["id"])):
        _db_scalar(f"insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision, note) "
                   f"values ('{other.id}', 'report', '{kind}', '{target}', 'uphold', '{note}')")
    log = ok(rpc("mod_log", {"p_limit": 200}, m))
    assert not [r for r in log if r["target_id"] in (w.id, p["id"])] and note not in json.dumps(log)
    assert {r["target_id"] for r in ok(rpc("mod_log", {"p_limit": 200}, other))} >= {w.id, p["id"]}
    assert {r["target_id"] for r in ok(rpc("mod_log", {"p_limit": 200}, a))} >= {w.id, p["id"]}


# ----------------------------------------------------------------------------
# a restricted moderator; a suspended sender
# ----------------------------------------------------------------------------

def test_a_moderator_reported_by_three_teens_is_no_moderator_until_it_is_looked_at():
    """Three 15-year-olds report moderator M: the account is restricted by reports alone
    (private.is_restricted), which the minors' rules already treat as unsafe for anyone under 18.
    M is then no moderator at all (20261229000600_review_followups.sql, private.is_moderator): no
    queue, no reply, no done, no log. A fourth teen's safety request, with school and area, goes to
    admins only in any case. Another moderator's restore of M's account lifts it, and M's rights come
    back."""
    m, a = moderator(), admin()
    for _ in range(3):
        reporter = worker(age=15, public=False)
        _db_scalar(f"update auth.users set created_at = now() - interval '30 days' where id = '{reporter.id}'")
        _db_scalar(f"update public.profiles set created_at = now() - interval '30 days' where id = '{reporter.id}'")
        ok(post("reports", {"target_kind": "user", "target_id": m.id, "reason": "harassment"}, reporter), 201)
    assert _db_scalar(f"select private.is_restricted('{m.id}')") == "t"
    assert _db_scalar(f"select private.is_moderator('{m.id}')") == "f"
    teen = worker(age=15, public=False)
    msg = "Dobrý den, trenér mi posílá fotky a chce se sejít, bydlím v Praze 4, škola ZŠ Kunratice."
    rid = send_signed_in(teen, "safety", msg)
    adult = send_signed_in(worker(age=30), "account")
    for fn, body in (("mod_support_queue", {}), ("mod_support_reply", {"p_request": rid, "p_body": "Napiš mi."}),
                     ("mod_support_done", {"p_request": rid}), ("mod_support_done", {"p_request": adult}),
                     ("mod_log", {"p_limit": 10})):
        refused(rpc(fn, body, m), 403, "not_moderator")
    assert row(f"id = '{rid}'")["state"] == "new"
    assert in_queue(a, rid)["message"] == msg
    assert in_queue(make_moderator(worker(age=30, name="Ota Dozorce")), rid) is None
    # Another moderator looks at the reports and restores the account: the rights come back.
    other = make_moderator(worker(age=30, name="Ota Dozorce"))
    ok(rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": m.id, "p_decision": "restore"}, other))
    assert _db_scalar(f"select private.is_moderator('{m.id}')") == "t"
    assert in_queue(m, adult) and in_queue(m, rid) is None
    ok(rpc("mod_support_done", {"p_request": rid}, a))


def _suspend(a, user):
    ok(rpc("admin_suspend_account", {"p_user": user.id, "p_reason": "Opakované porušování pravidel."}, a))


def test_a_suspended_adult_gets_the_whole_reply_by_email():
    """A suspended account can't sign in, so a reply kept on Gigvanta would never be read: the queue
    marks the request `suspended` and gives an admin the account's address (a moderator none), and
    the reply's email carries the whole reply ("Reply from Gigvanta support by email",
    private.email_items_for gives it to an adult only), even with account emails turned off."""
    from email_kit import proven
    a, m = admin(), moderator()
    e = proven(role="employer", name="Karel Zamestnavatel")
    rid = send_signed_in(e, "account", "Proč mi zmizela nabídka? Nikdo mi nic neřekl, prosím o vysvětlení.")
    assert in_queue(a, rid)["suspended"] is False and in_queue(a, rid)["email"] is None
    ok(post("email_settings", {"account": "off"}, e, params={"on_conflict": "user_id"},
            prefer="resolution=merge-duplicates,return=representation"), 201)
    _suspend(a, e)
    got = in_queue(a, rid)
    assert got["suspended"] is True and got["email"] == e.email
    mod_row = in_queue(m, rid)
    assert mod_row["suspended"] is True and mod_row["email"] is None
    # Longer than the 500 characters a notice keeps: the email has all of it.
    reply = ("Dobrý den, nabídku jsme skryli, protože porušovala pravidla <b>Gigvanty</b>."
             + " Podrobnosti najdete na gigvanta.eu/#/guide." * 15 + " Konec odpovědi.")
    assert len(reply) > 600
    assert ok(rpc("mod_support_reply", {"p_request": rid, "p_body": reply}, m)) == {
        "id": rid, "replied": True, "by_email": "full"}
    note = _db_scalar(f"select id from public.notifications where user_id = '{e.id}' and kind = 'support'")
    assert _db_scalar(f"select title from public.notifications where id = '{note}'") \
        == "Reply from Gigvanta support by email"
    since = _db_scalar("select coalesce(sending_since::text, '') from private.email_config where id")
    _db_scalar("update private.email_config set sending_since = now() - interval '1 day' where id")
    try:
        assert _db_scalar(f"select count(*) from private.email_candidates(now() + interval '10 minutes') "
                          f"where notification_id = '{note}'") == "1"
    finally:
        _db_scalar("update private.email_config set sending_since = "
                   + (f"'{since}'" if since else "null") + " where id")
    items = json.loads(_db_scalar(f"select private.email_items_for('{e.id}', array['{note}'::uuid])"))
    assert items[0]["reply"] == reply
    mail_ = json.loads(_db_scalar("select private.email_compose('x@testy.gigvanta.eu', 'account', 'employer', "
                                  f"$j${json.dumps(items)}$j$::jsonb, false, '{e.id}')"))
    assert reply in mail_["text"]
    assert "&lt;b&gt;Gigvanty&lt;/b&gt;" in mail_["html"] and "<b>Gigvanty</b>" not in mail_["html"]
    assert mail_["subject"] == "Odpověď podpory Gigvanty / Reply from Gigvanta support"
    ok(rpc("mod_support_done", {"p_request": rid}, a))
    # Its address is a proven one: read now, so the email tests' runs on this stack don't send it.
    _db_scalar(f"update public.notifications set read = true where user_id = '{e.id}'")


def test_a_suspended_teen_s_email_has_no_text_and_says_an_admin_will_write():
    """To a suspended account that may be under 18 (only admins get its requests), the reply's email
    carries no text: it says an admin will write to the account's address ("Reply from Gigvanta
    support, an admin writes"), which the admin then does from the shared support mailbox."""
    a, m = admin(), moderator()
    teen = worker(age=16, public=False)
    rid = send_signed_in(teen, "account", "Proč mi zablokovali účet? Nic jsem neudělal, prosím o vysvětlení.")
    _suspend(a, teen)
    assert in_queue(m, rid) is None
    got = in_queue(a, rid)
    assert got["suspended"] is True and got["possible_minor"] is True and got["email"] == teen.email
    reply = "Dobrý den, Tomáši, váš účet jsme pozastavili kvůli nahlášení od Petra."
    assert ok(rpc("mod_support_reply", {"p_request": rid, "p_body": reply}, a))["by_email"] == "admin_writes"
    note = _db_scalar(f"select id from public.notifications where user_id = '{teen.id}' and kind = 'support'")
    items = json.loads(_db_scalar(f"select private.email_items_for('{teen.id}', array['{note}'::uuid])"))
    assert items[0]["title"] == "Reply from Gigvanta support, an admin writes" and items[0].get("reply") is None
    mail_ = json.loads(_db_scalar("select private.email_compose('x@testy.gigvanta.eu', 'account', 'worker', "
                                  f"$j${json.dumps(items)}$j$::jsonb, true, '{teen.id}')"))
    assert "Petra" not in mail_["html"] + mail_["text"] and "pozastavili" not in mail_["text"]
    assert "a Gigvanta admin will write to you at this email address" in mail_["text"]
    assert "správce Gigvanty napíše na tuto e-mailovou adresu" in mail_["text"]
    # A title that asks for the whole reply still carries none to someone who may be under 18.
    _db_scalar(f"update public.notifications set title = 'Reply from Gigvanta support by email' where id = '{note}'")
    items = json.loads(_db_scalar(f"select private.email_items_for('{teen.id}', array['{note}'::uuid])"))
    assert items[0].get("reply") is None
    mail_ = json.loads(_db_scalar("select private.email_compose('x@testy.gigvanta.eu', 'account', 'worker', "
                                  f"$j${json.dumps(items)}$j$::jsonb, true, '{teen.id}')"))
    assert "Petra" not in mail_["html"] + mail_["text"]
    ok(rpc("mod_support_done", {"p_request": rid}, a))
