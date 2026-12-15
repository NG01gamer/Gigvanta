"""Review of new employers' first listings (20261229000100_listing_review.sql).

A job from an employer with no approved listing is held (jobs.review_state
'pending'): nobody but the employer sees it, through any path, until a
moderator approves it (rpc/mod_decide_listing). Declined, the employer reads
the reason; a change sends it back to the queue. After trusted_after approved
listings (private.listing_rules, default 1), new ones go live at once (while those approved
listings are still there: deleting them, or a report hiding them, takes the trust away).

The other test files run with the review off (conftest.py: trusted_after 0);
this one sets trusted_after to 1 for its tests and back to 0 after.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import json
import uuid

import pytest

from test_backend import (_headers, employer, worker, post, patch, get, ok, rpc, notifications, _svc, _db_scalar,
                          URL, ANON, S, YEAR)
from test_backend import new_job as _new_job, new_job_body, start_chat, say


def new_job(emp, **fields):
    """test_backend's job for adults (min_age 18) and without schedule details, unless `fields` say
    otherwise: every job open to people under 18 waits for a moderator whoever posts it
    (20261229000600_review_followups.sql), which most tests below don't mean to test."""
    return _new_job(emp, **{"duration": "", "min_age": 18, **fields})
from test_moderators import make_moderator
from test_admins import make_admin


@pytest.fixture(scope="module", autouse=True)
def review_on():
    _db_scalar("select public.set_listing_rules(null, 1, true)")
    yield
    _db_scalar("select public.set_listing_rules(null, 0, false)")


def trusted_after(n):
    _db_scalar(f"select public.set_listing_rules(null, {n})")


def anon_get(path, params):
    return S.get(f"{URL}/rest/v1/{path}", headers={"apikey": ANON, "Authorization": f"Bearer {ANON}"}, params=params)


def moderator():
    return make_moderator(worker(age=30, name="Mira Moderatorova"))


def queue(mod):
    return ok(rpc("mod_listing_queue", {}, mod))


def in_queue(mod, job):
    rows = [r for r in queue(mod) if r["id"] == job["id"]]
    return rows[0] if rows else None


CURRENT = object()


def version(job):
    """What the queue gives as the job's version now (private.listing_version)."""
    return _db_scalar(f"select private.listing_version(j) from public.jobs j where j.id = '{job['id']}'") or None


def decide(mod, job, decision, reason=None, seen=CURRENT):
    """A decision on the job as it is now, unless `seen` names the version the moderator read."""
    body = {"p_job": job["id"], "p_decision": decision, "p_reason": reason,
            "p_seen": version(job) if seen is CURRENT else seen}
    return rpc("mod_decide_listing", body, mod)


def seen_by_others(job):
    """Every way someone else could read the job: anon, a signed-in worker, public_jobs, the alerts."""
    w = worker()
    q = {"id": f"eq.{job['id']}", "select": "id"}
    return {
        "anon_jobs": ok(anon_get("jobs", q)) != [],
        "anon_public_jobs": ok(anon_get("public_jobs", q)) != [],
        "worker_jobs": ok(get("jobs", w, params=q)) != [],
        "worker_public_jobs": ok(get("public_jobs", w, params=q)) != [],
        "alerts": _db_scalar(f"select exists (select 1 from private.jobs_visible_to('{w.id}', '-infinity', "
                             f"'infinity') j where j.id = '{job['id']}')") == "t",
    }


def own(emp, job, cols="id,status,review_state,review_reason,listed_at"):
    rows = ok(get("jobs", emp, params={"id": f"eq.{job['id']}", "select": cols}))
    return rows[0] if rows else None


def refused(r, code, hint):
    assert r.status_code == code, r.text
    assert r.json().get("hint") == hint, r.text


# ----------------------------------------------------------------------------
# a new employer's first job is held
# ----------------------------------------------------------------------------

def test_a_new_employer_s_first_job_is_held_and_seen_by_nobody_else():
    e = employer()
    job = new_job(e)
    assert job["review_state"] == "pending" and job["listed_at"] is None
    assert own(e, job)["review_state"] == "pending"
    assert seen_by_others(job) == {k: False for k in seen_by_others(job)}
    # Nobody can apply to it.
    w = worker()
    assert post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, w).status_code in (401, 403)


def test_the_employer_can_t_set_the_review_columns():
    e = employer()
    job = new_job(e, review_state="approved", listed_at="2026-01-01T00:00:00Z", review_reason="x")
    assert (job["review_state"], job["listed_at"], job["review_reason"]) == ("pending", None, None)
    ok(patch("jobs", {"review_state": "approved", "listed_at": "2026-01-01T00:00:00Z"}, e,
             params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending" and own(e, job)["listed_at"] is None


def test_signed_out_visitors_read_every_column_of_approved_jobs_only():
    # Every column is granted (select=* keeps working); only approved jobs, whose reason is empty.
    # One approved job at least, also on a freshly reset stack.
    ok(_svc("POST", "jobs", {"employer_id": employer().id, "title": "Schvalena nabidka", "description": "Pro test",
                             "category": "Pet sitting", "location": "Praha 1", "payment_type": "fixed", "payment": 500,
                             "duration": "1 h", "min_age": 15}), 201)
    rows = ok(anon_get("jobs", {"select": "*", "limit": "50"}))
    assert rows and all(r["review_state"] == "approved" and r["review_reason"] is None for r in rows)
    ok(anon_get("public_jobs", {"select": "*", "limit": "1"}))


def test_old_employers_are_trusted():
    e = employer()
    # A job from before the review (the column's default, as the service role writes it).
    ok(_svc("POST", "jobs", {"employer_id": e.id, "title": "Stara nabidka", "description": "Z doby pred kontrolou",
                             "category": "Pet sitting", "location": "Praha 1", "payment_type": "fixed", "payment": 500,
                             "duration": "1 h", "min_age": 15}), 201)
    job = new_job(e)
    assert job["review_state"] == "approved" and job["listed_at"] is None
    assert seen_by_others(job)["anon_public_jobs"]


def test_admins_are_trusted_but_their_jobs_for_people_under_18_wait_too():
    """Every job open to people under 18 waits for a moderator, an admin's own too
    (private.listing_youth_review, 20261229000600_review_followups.sql): the employers page says
    a moderator checks every such job. The admin can't approve it themselves; another moderator
    does, and only then can a 15-year-old apply."""
    a = make_admin(employer(name="Admin Zamestnavatel"))
    assert new_job(a)["review_state"] == "approved"
    teen_job = new_job(a, min_age=15, schedule_kind="flexible", duration="Asi 3 hodiny")
    assert teen_job["review_state"] == "pending"
    teen = worker(age=15)
    assert post("applications", {"job_id": teen_job["id"], "cover_message": "Rada pomohu."}, teen).status_code >= 400
    refused(decide(a, teen_job, "approve"), 403, "own_case")
    ok(decide(moderator(), teen_job, "approve"))
    ok(post("applications", {"job_id": teen_job["id"], "cover_message": "Rada pomohu."}, teen), 201)


# ----------------------------------------------------------------------------
# the queue and the decision
# ----------------------------------------------------------------------------

def test_the_queue_shows_the_job_and_who_posted_it():
    e = employer(name="Nova Firma")
    ok(post("rpc/request_verification", {"p_kind": "company", "p_company_name": "Nova Firma s.r.o.",
                                         "p_ico": "27074358"}, e))
    job = new_job(e, title="Pomoc se stehovanim", description="Nosit krabice")
    row = in_queue(moderator(), job)
    assert row is not None
    assert row["title"] == "Pomoc se stehovanim" and row["description"] == "Nosit krabice"
    assert row["employer_id"] == e.id and row["employer_name"] == "Nova Firma"
    assert row["employer_created_at"] and row["verification_state"] == "pending"
    assert row["verification_kind"] == "company" and row["ico"] == "27074358"
    assert row["other_jobs"] == 0 and row["suspended"] is False and row["restricted"] is False
    assert row["resubmitted"] is False
    # A draft or a closed job isn't in it.
    draft = new_job(e, status="draft")
    assert draft["review_state"] == "pending" and in_queue(moderator(), draft) is None


def test_only_moderators_and_not_on_their_own_job():
    e = employer()
    job = new_job(e)
    refused(rpc("mod_listing_queue", {}, worker()), 403, "not_moderator")
    refused(decide(e, job, "approve"), 403, "not_moderator")
    m = make_moderator(employer(name="Moderator Zamestnavatel"))
    mine = new_job(m)
    assert mine["review_state"] == "pending"
    assert in_queue(m, mine) is None
    refused(decide(m, mine, "approve"), 403, "own_case")
    assert anon_get("rpc/mod_listing_queue", {}).status_code in (401, 403, 404)


def test_approve_puts_it_live_tells_the_employer_and_is_logged():
    e, m = employer(), moderator()
    job = new_job(e)
    before = own(e, job)
    res = ok(decide(m, job, "approve"))
    assert res == {"id": job["id"], "review_state": "approved"}
    after = own(e, job)
    assert after["review_state"] == "approved" and after["listed_at"] is not None
    assert all(seen_by_others(job).values())
    assert after["listed_at"] >= own(e, job, "created_at")["created_at"]
    # Workers can apply now.
    ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, worker()), 201)

    note = [n for n in notifications(e) if n["kind"] == "listing_review"]
    assert len(note) == 1 and note[0]["title"] == "Listing approved" and note[0]["link_id"] == job["id"]
    assert job["title"] not in note[0]["body"]
    assert _db_scalar("select private.email_group('listing_review', 'Listing approved')") == "account"
    items = json.loads(_db_scalar(f"select private.email_items_for('{e.id}', array['{note[0]['id']}'::uuid])"))
    assert items[0]["job"] is None and items[0]["link_id"] == job["id"]

    log = [r for r in ok(rpc("mod_log", {"p_limit": 200}, m)) if r["target_id"] == job["id"]]
    assert len(log) == 1 and log[0]["action"] == "listing" and log[0]["decision"] == "approve"
    assert log[0]["target_kind"] == "job" and log[0]["details"] == {"title": job["title"], "deleted": False}
    assert _db_scalar(f"select decided_by from private.job_reviews where job_id = '{job['id']}'") == m.id
    assert before["review_state"] == "pending"
    # Decided once.
    refused(decide(m, job, "approve"), 400, "not_pending")


def test_after_one_approved_listing_the_next_goes_live_at_once():
    e, m = employer(), moderator()
    ok(decide(m, new_job(e), "approve"))
    nxt = new_job(e)
    assert nxt["review_state"] == "approved" and nxt["listed_at"] is None
    assert seen_by_others(nxt)["anon_public_jobs"]


def test_a_closed_listing_doesn_t_keep_its_employer_trusted():
    """Trust counts the approved listings that are on Gigvanta (open), as the employers page says
    (20261229000600_review_followups.sql, private.listing_counts_for_trust)."""
    e, m = employer(), moderator()
    first = new_job(e)
    ok(decide(m, first, "approve"))
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{first['id']}"}))
    nxt = new_job(e)
    assert nxt["review_state"] == "pending"
    assert not seen_by_others(nxt)["anon_public_jobs"]
    # Open again, the first one makes the next live at once.
    ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{first['id']}"}))
    assert own(e, first)["review_state"] == "approved"
    assert new_job(e)["review_state"] == "approved"


@pytest.mark.parametrize("limit", ["restrict", "suspend"])
def test_a_restricted_or_suspended_employer_is_no_longer_trusted(limit):
    """private.employer_trusted leaves out an employer whose account is restricted (after reports)
    or suspended: their new listings wait for a moderator again, a reviewed one changed goes back
    to the queue (private.listing_reheld), and an approval doesn't put their others live."""
    e, m = employer(), moderator()
    first = new_job(e)
    ok(decide(m, first, "approve"))
    assert _db_scalar(f"select private.employer_trusted('{e.id}')") == "t"
    if limit == "restrict":
        _db_scalar(f"select private.restrict_account('{e.id}', 'reports')")
    else:
        _db_scalar(f"insert into private.suspensions (user_id, reason, suspended_by) values ('{e.id}', 'test', '{m.id}')")
    assert _db_scalar(f"select private.employer_trusted('{e.id}')") == "f"
    if limit == "restrict":
        nxt = new_job(e, min_age=15)
        assert nxt["review_state"] == "pending"
        assert not seen_by_others(nxt)["anon_public_jobs"]
        row = in_queue(m, nxt)
        assert row and row["restricted"] is True
        later = new_job(e, title="Uklid garaze v sobotu")
        ok(decide(m, nxt, "approve"))
        assert own(e, later)["review_state"] == "pending"
        ok(patch("jobs", {"title": "Pomoc se zahradou a uklidem listi"}, e, params={"id": f"eq.{first['id']}"}))
        assert own(e, first)["review_state"] == "pending"


@pytest.mark.parametrize("how", ["employer_blocks", "moderator_blocks", "employer_reports", "moderator_reports",
                                 "chat"])
def test_a_moderator_too_close_to_the_employer_neither_reads_nor_decides_their_listings(how):
    """private.mod_conflict: an employer who blocked or reported the moderator, whom the moderator
    blocked or reported, or who deals with them, isn't in their listing queue (nor its count), and the decision
    refuses (own_case): a decline reason would reach them across the block. Another moderator and
    an admin decide."""
    e = employer(name="Eva Dvorakova")
    m = make_moderator(worker(age=30, name="Karel Moderator"))
    if how == "employer_blocks":
        ok(post("blocked_users", {"blocked_id": m.id}, e), 201)
    elif how == "moderator_blocks":
        ok(post("blocked_users", {"blocked_id": e.id}, m), 201)
    elif how == "employer_reports":
        ok(post("reports", {"target_kind": "user", "target_id": m.id, "reason": "harassment"}, e), 201)
    elif how == "moderator_reports":
        ok(post("reports", {"target_kind": "user", "target_id": e.id, "reason": "harassment"}, m), 201)
    else:
        _db_scalar(f"insert into public.conversations (user_a, user_b) values "
                   f"(least('{e.id}'::uuid, '{m.id}'::uuid), greatest('{e.id}'::uuid, '{m.id}'::uuid))")
    job = new_job(e)
    assert own(e, job)["review_state"] == "pending"
    other = moderator()
    assert in_queue(m, job) is None and in_queue(other, job)
    rows = queue(m)
    assert all(r["employer_id"] != e.id for r in rows)
    assert not rows or rows[0]["queue_total"] == queue(other)[0]["queue_total"] - 1
    refused(decide(m, job, "decline", "Neverohodne."), 403, "own_case")
    assert own(e, job)["review_state"] == "pending"
    assert not [n for n in notifications(e) if n["kind"] == "listing_review"]
    a = make_admin(worker(age=30))
    if how == "employer_blocks":
        ok(post("blocked_users", {"blocked_id": a.id}, e), 201)
    assert in_queue(a, job)
    ok(decide(other, job, "approve"))


def test_deleting_a_job_clears_its_review_s_title_and_reason():
    """private.jobs_before_delete: a deleted job's review rows keep who decided what and when, not
    the title nor the moderator's reason (often quoting the listing); mod_log says "deleted". A
    reported job keeps them (as the reported job itself), until the minute job's yearly clean-up."""
    e, m = employer(), moderator()
    title = "Hlidani Anicky Novakove, Praha 10 Strasnice"
    reason = "Neuvadejte jmeno ditete (Anicka Novakova) ani ulici."
    job = new_job(e, title=title)
    ok(decide(m, job, "decline", reason))
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    _db_scalar(f"delete from public.jobs where id = '{job['id']}'")
    kept = _db_scalar(f"select count(*) from private.job_reviews where job_id = '{job['id']}' "
                      f"and title is null and reason is null and decision = 'decline' and decided_by = '{m.id}'")
    assert kept == "1"
    log = [r for r in ok(rpc("mod_log", {"p_limit": 200}, moderator())) if r["target_id"] == job["id"]]
    assert log and log[0]["details"] == {"title": None, "deleted": True} and log[0]["note"] is None
    assert title not in json.dumps(log) and "Anicka" not in json.dumps(log)

    # A reported job keeps them for a year after the decision.
    e2 = employer()
    rep = new_job(e2, title="Pomoc se stehovanim v sobotu")
    ok(decide(m, rep, "decline", "Popiste praci podrobneji."))
    ok(post("reports", {"target_kind": "job", "target_id": rep["id"], "reason": "spam"}, worker()), 201)
    ok(patch("jobs", {"status": "closed"}, e2, params={"id": f"eq.{rep['id']}"}))
    _db_scalar(f"delete from public.jobs where id = '{rep['id']}'")
    q = f"select count(*) from private.job_reviews where job_id = '{rep['id']}' and title is not null and reason is not null"
    assert _db_scalar(q) == "1"
    _db_scalar("select private.support_bot_run(now() + interval '366 days')")
    assert _db_scalar(q) == "0"


def test_deleting_the_account_deletes_its_listing_reviews_and_support_requests():
    """private.account_delete_reviews_and_support (20261229000600 §12): the review rows of every job
    of a deleted employer go (also those of a job deleted before), but a reported job's stay; the
    support requests the account sent signed in (by the foreign key) and signed out from its
    address go too. Nothing of them is left in mod_log or the support queue."""
    from test_backend import PASSWORD
    e, m, a = employer(), moderator(), make_admin(worker(age=30))
    email = _db_scalar(f"select email from auth.users where id = '{e.id}'")
    title = "Hlidani Anicky Novakove, Praha 10 Strasnice"
    reason = "Neuvadejte jmeno ditete (Anicka Novakova) ani ulici."
    job = new_job(e, title=title)
    ok(decide(m, job, "decline", reason))
    gone_before = new_job(e, title="Uklid zahrady u domu")
    ok(decide(m, gone_before, "approve"))
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{gone_before['id']}"}))
    _db_scalar(f"delete from public.jobs where id = '{gone_before['id']}'")
    reported = new_job(e, title="Pomoc se stehovanim v sobotu")
    ok(decide(m, reported, "decline", "Popiste praci podrobneji."))
    ok(post("reports", {"target_kind": "job", "target_id": reported["id"], "reason": "spam"}, worker()), 201)
    msg = "Potrebuji pomoc s mym uctem a s nabidkou, dekuji moc."
    ok(rpc("submit_support_request", {"p_topic": "account", "p_message": msg}, e))
    anon = {"apikey": ANON, "Authorization": f"Bearer {ANON}"}
    r = S.post(f"{URL}/rest/v1/rpc/submit_support_request", headers=anon,
               json={"p_topic": "privacy", "p_message": "Prosim o smazani mych udaju, dekuji.", "p_email": email})
    assert r.status_code == 200, r.text
    count = lambda: _db_scalar(f"select count(*) from private.support_requests "
                               f"where user_id = '{e.id}' or lower(email) = lower('{email}')")
    assert count() == "2"
    ok(rpc("delete_my_account", {"p_password": PASSWORD}, e))
    assert _db_scalar(f"select count(*) from private.job_reviews "
                      f"where job_id in ('{job['id']}', '{gone_before['id']}')") == "0"
    assert _db_scalar(f"select count(*) from private.job_reviews where job_id = '{reported['id']}'") == "1"
    assert count() == "0"
    log = json.dumps(ok(rpc("mod_log", {"p_limit": 200}, a)))
    assert job["id"] not in log and gone_before["id"] not in log and "Anicka" not in log
    assert email not in json.dumps(ok(rpc("mod_support_queue", {}, a)))


def test_a_moderator_whose_account_is_restricted_neither_reads_nor_decides_listings():
    """As private.support_visible: a restricted moderator gets not_moderator from the listing queue
    and the decision (and the verification decision); an admin who is restricted still can."""
    m, e = moderator(), employer()
    job = new_job(e, min_age=15, duration="Odpoledne podle domluvy, asi 2 hodiny", schedule_kind="flexible",
                  start_date=None, start_time=None, end_time=None)
    assert own(e, job)["review_state"] == "pending"
    _db_scalar(f"select private.restrict_account('{m.id}', 'test')")
    refused(rpc("mod_listing_queue", {}, m), 403, "not_moderator")
    refused(decide(m, job, "approve"), 403, "not_moderator")
    refused(rpc("mod_decide_verification", {"p_user": e.id, "p_decision": "reject", "p_reason": "x"}, m), 403,
            "not_moderator")
    assert own(e, job)["review_state"] == "pending"
    a = make_admin(worker(age=30))
    _db_scalar(f"select private.restrict_account('{a.id}', 'test')")
    assert in_queue(a, job)
    ok(decide(a, job, "approve"))


@pytest.mark.parametrize("how", ["employer_blocks", "employer_reports"])
def test_the_log_leaves_out_listing_decisions_on_someone_too_close_but_not_an_admins(how):
    """20261229000200_support.sql (public.mod_log): a moderator too close to the employer
    (private.mod_conflict) doesn't read another moderator's decision on their listing (its title
    and the decline reason) in the log; an admin does."""
    e = employer(name="Jana Kralova")
    m, other = moderator(), moderator()
    if how == "employer_blocks":
        ok(post("blocked_users", {"blocked_id": m.id}, e), 201)
    else:
        ok(post("reports", {"target_kind": "user", "target_id": m.id, "reason": "harassment"}, e), 201)
    tag = uuid.uuid4().hex[:8]
    job = new_job(e, title=f"Hlidani deti Kralova Vinohrady {tag}")
    reason = f"Neuvadejte v textu adresu Kralova, Manesova 12, a telefon 777123456 ({tag})."
    ok(decide(other, job, "decline", reason))
    log = json.dumps(ok(rpc("mod_log", {"p_limit": 200}, m)))
    assert job["id"] not in log and tag not in log
    assert job["id"] in json.dumps(ok(rpc("mod_log", {"p_limit": 200}, other)))
    a = make_admin(worker(age=30))
    ok(post("blocked_users", {"blocked_id": a.id}, e), 201)
    rows = [r for r in ok(rpc("mod_log", {"p_limit": 200}, a)) if r["target_id"] == job["id"]]
    assert [(r["action"], r["note"]) for r in rows] == [("listing", reason)]


def test_reports_take_a_moderator_s_rights_until_another_moderator_restores_the_account():
    """20261229000600_review_followups.sql (private.is_moderator, private.is_restricted): three
    accounts reporting a moderator restrict the account ('reports'), and a restricted moderator is no
    moderator: no queue, no decision. The reports reach another moderator; a restore lifts the
    restriction and gives the rights back, an uphold keeps them away."""
    m, other, e = moderator(), moderator(), employer()
    job = new_job(e)
    for _ in range(3):
        ok(post("reports", {"target_kind": "user", "target_id": m.id, "reason": "spam"}, worker()), 201)
    assert _db_scalar(f"select private.is_restricted('{m.id}')") == "t"
    assert ok(rpc("am_i_moderator", {}, m)) is False
    for fn in ("mod_report_queue", "mod_listing_queue", "mod_verification_queue", "mod_support_queue"):
        refused(rpc(fn, {}, m), 403, "not_moderator")
    refused(decide(m, job, "approve"), 403, "not_moderator")
    assert m.id in json.dumps(ok(rpc("mod_report_queue", {}, other)))
    r = rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": m.id, "p_decision": "restore"}, other)
    assert r.status_code in (200, 204), r.text
    assert ok(rpc("am_i_moderator", {}, m)) is True
    assert in_queue(m, job)
    for _ in range(3):
        ok(post("reports", {"target_kind": "user", "target_id": m.id, "reason": "spam"}, worker()), 201)
    r = rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": m.id, "p_decision": "uphold",
                                   "p_note": "Potvrzeno"}, other)
    assert r.status_code in (200, 204), r.text
    assert ok(rpc("am_i_moderator", {}, m)) is False
    refused(rpc("mod_listing_queue", {}, m), 403, "not_moderator")
    assert own(e, job)["review_state"] == "pending"


def test_decline_needs_a_reason_which_only_the_employer_reads():
    e, m = employer(), moderator()
    job = new_job(e)
    refused(decide(m, job, "decline"), 400, "reason_needed")
    refused(decide(m, job, "decline", "   "), 400, "reason_needed")
    refused(decide(m, job, "decline", "x" * 501), 400, "reason_needed")
    refused(decide(m, job, "maybe"), 400, "bad_decision")
    ok(decide(m, job, "decline", "Popiste prosim, co presne bude prace obnaset."))
    mine = own(e, job)
    assert mine["review_state"] == "declined"
    assert mine["review_reason"] == "Popiste prosim, co presne bude prace obnaset."
    assert not any(seen_by_others(job).values())
    note = [n for n in notifications(e) if n["kind"] == "listing_review"]
    assert note[-1]["title"] == "Listing not approved"
    assert note[-1]["body"] == "Popiste prosim, co presne bude prace obnaset."
    assert _db_scalar("select private.email_group('listing_review', 'Listing not approved')") == "account"
    # A declined listing doesn't make the employer trusted.
    assert new_job(e)["review_state"] == "pending"


def test_a_changed_declined_job_goes_back_to_the_queue():
    e, m = employer(), moderator()
    job = new_job(e)
    ok(decide(m, job, "decline", "Chybi popis prace."))
    # A change the moderator didn't read about (the status) leaves it declined.
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "declined"
    ok(patch("jobs", {"status": "open", "description": "Nosit krabice do tretiho patra, s vytahem."}, e,
             params={"id": f"eq.{job['id']}"}))
    mine = own(e, job)
    assert mine["review_state"] == "pending" and mine["review_reason"] is None
    row = in_queue(m, job)
    assert row is not None and row["resubmitted"] is True
    ok(decide(m, job, "approve"))
    assert own(e, job)["review_state"] == "approved"


def test_a_reviewed_job_changed_after_approval_goes_back_to_the_queue():
    """The first listing can't be rewritten once approved (20261229000400_listing_support_checks.sql)."""
    e, m = employer(), moderator()
    job = new_job(e, title="Venceni psa v Krci", description="Prochazka se psem po parku")
    ok(decide(m, job, "approve"))
    q = {"id": f"eq.{job['id']}"}
    # Closing and opening it again leaves it live.
    ok(patch("jobs", {"status": "closed"}, e, params=q))
    ok(patch("jobs", {"status": "open"}, e, params=q))
    assert own(e, job)["review_state"] == "approved"
    ok(patch("jobs", {"title": "Rychly vydelek pro holky", "description": "Napiste na telegram, prijdte sama"}, e,
             params=q))
    mine = own(e, job)
    assert mine["review_state"] == "pending"
    assert not any(seen_by_others(job).values())
    row = in_queue(m, job)
    assert row is not None and row["resubmitted"] is True and row["title"] == "Rychly vydelek pro holky"
    # Nor is the employer trusted meanwhile.
    assert new_job(e)["review_state"] == "pending"
    ok(decide(m, job, "decline", "Nabidka porusuje pravidla."))
    assert own(e, job)["review_state"] == "declined"


@pytest.mark.parametrize("change", [
    {"min_age": 15},
    {"skills": "Volejte 777 123 456, piste na instagram @xyz, platba hotove bez smlouvy"},
    {"category": "Tutoring"},
    {"location": "Brno"},
    {"remote": True},
    {"experience_level": "experienced"},
    {"duration_kind": "ongoing"},
], ids=lambda c: next(iter(c)))
def test_any_change_to_what_the_moderator_read_sends_it_back(change):
    """20261229000500_review_hold_fixes.sql: an adults-only first listing can't be opened to
    15-year-olds (or moved, or its skills rewritten) after its approval without another review."""
    e, m = employer(), moderator()
    job = new_job(e, min_age=18, experience_level="none", duration_kind="hours")
    ok(decide(m, job, "approve"))
    teen = worker(age=16)
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", change, e, params=q))
    assert own(e, job)["review_state"] == "pending"
    assert ok(get("jobs", teen, params={**q, "select": "id,skills"})) == []
    assert not any(seen_by_others(job).values())
    assert in_queue(m, job) is not None


def test_a_declined_job_whose_lowest_age_changes_goes_back_to_the_queue():
    e, m = employer(), moderator()
    job = new_job(e, min_age=18)
    ok(decide(m, job, "decline", "Popiste praci podrobneji."))
    ok(patch("jobs", {"min_age": 15}, e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"


def test_applicants_don_t_read_a_held_job_or_the_reason_and_nobody_is_hired_on_it():
    """20261229000500_review_hold_fixes.sql: a rewrite waiting for review and a moderator's
    reason reach only the owner; the employer can't accept or start work until it is approved."""
    e, m = employer(), moderator()
    job = new_job(e, min_age=15)
    ok(decide(m, job, "approve"))
    teen, other = worker(age=16), worker(age=22)
    app = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, teen), 201)[0]
    app2 = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, other), 201)[0]
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"description": "Novy text, ktery moderator jeste necetl"}, e, params=q))
    assert own(e, job)["review_state"] == "pending"

    def applicant_reads(w):
        direct = ok(get("jobs", w, params={**q, "select": "id,description,review_state,review_reason"}))
        embed = ok(get("applications", w, params={"job_id": f"eq.{job['id']}",
                                                  "select": "id,jobs(description,review_state,review_reason)"}))
        return direct, embed

    direct, embed = applicant_reads(teen)
    assert direct == [] and embed == [{"id": app["id"], "jobs": None}]
    for st in ("accepted", "in_progress", "completed"):
        r = patch("applications", {"status": st}, e, params={"id": f"eq.{app['id']}"})
        refused(r, 403, "job_under_review")

    ok(decide(m, job, "decline", "Neni jasne, co prace obnasi."))
    for w in (teen, other):
        direct, embed = applicant_reads(w)
        assert direct == [] and embed[0]["jobs"] is None
    refused(patch("applications", {"status": "accepted"}, e, params={"id": f"eq.{app2['id']}"}), 403,
            "job_under_review")
    # Rejecting stays possible; once approved again, hiring is too.
    ok(patch("applications", {"status": "rejected"}, e, params={"id": f"eq.{app2['id']}"}))
    ok(patch("jobs", {"description": "Opraveny popis prace pro moderatora"}, e, params=q))
    ok(decide(m, job, "approve"))
    direct, _ = applicant_reads(teen)
    assert direct and direct[0]["review_reason"] is None
    assert ok(patch("applications", {"status": "accepted"}, e, params={"id": f"eq.{app['id']}"}))[0]["status"] \
        == "accepted"


def test_work_under_way_can_still_be_completed_while_the_job_is_held():
    e, m = employer(), moderator()
    job = new_job(e)
    ok(decide(m, job, "approve"))
    w = worker()
    app = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, w), 201)[0]
    for st in ("accepted", "in_progress"):
        ok(patch("applications", {"status": st}, e, params={"id": f"eq.{app['id']}"}))
    ok(patch("jobs", {"title": "Venceni psa v Krci a okoli"}, e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"
    assert ok(patch("applications", {"status": "completed"}, e,
                    params={"id": f"eq.{app['id']}"}))[0]["status"] == "completed"


def test_a_changed_job_stays_live_once_other_listings_make_the_employer_trusted():
    trusted_after(2)
    try:
        e, m = employer(), moderator()
        first = new_job(e)
        ok(decide(m, first, "approve"))
        second = new_job(e)
        assert second["review_state"] == "pending"
        ok(decide(m, second, "approve"))
        third = new_job(e)
        assert third["review_state"] == "approved"
        # first: two other approved listings now; third was never reviewed.
        for job in (first, third):
            ok(patch("jobs", {"title": "Jina prace uplne", "description": "Jiny popis"}, e,
                     params={"id": f"eq.{job['id']}"}))
            assert own(e, job)["review_state"] == "approved"
    finally:
        trusted_after(1)


def test_jobs_from_before_the_review_never_go_back_to_it_unless_open_to_under_18s():
    e = employer()
    olds = {age: ok(_svc("POST", "jobs", {"employer_id": e.id, "title": "Stara nabidka",
                                          "description": "Z doby pred kontrolou", "category": "Pet sitting",
                                          "location": "Praha 1", "payment_type": "fixed", "payment": 500,
                                          "duration": "1 h", "min_age": age}), 201)[0] for age in (18, 15)}
    for age, old in olds.items():
        ok(patch("jobs", {"title": "Stara nabidka upravena", "description": "Novy popis"}, e,
                 params={"id": f"eq.{old['id']}"}))
    assert own(e, olds[18])["review_state"] == "approved"
    # Open to people under 18: its new words wait for a moderator like any.
    assert own(e, olds[15])["review_state"] == "pending"


# ----------------------------------------------------------------------------
# the moderator decides on what they read
# ----------------------------------------------------------------------------

def test_a_job_changed_while_it_waits_is_refused_until_read_again():
    e, m = employer(), moderator()
    job = new_job(e, title="Venceni psa v Krci", description="Prochazka se psem po parku")
    seen = in_queue(m, job)["version"]
    assert seen == version(job)
    ok(patch("jobs", {"title": "Rychly vydelek pro holky", "description": "Napiste na telegram"}, e,
             params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"
    refused(decide(m, job, "approve", seen=seen), 400, "listing_changed")
    refused(decide(m, job, "approve", seen=None), 400, "listing_changed")
    assert own(e, job)["review_state"] == "pending"
    # Read again, then decided.
    fresh = in_queue(m, job)
    assert fresh["title"] == "Rychly vydelek pro holky" and fresh["version"] != seen
    ok(decide(m, job, "decline", "Nabidka porusuje pravidla.", seen=fresh["version"]))
    # A save that changes nothing (as an app syncs the whole row) leaves the version as it was.
    other = new_job(e)
    seen = in_queue(m, other)["version"]
    ok(patch("jobs", {"title": other["title"], "description": other["description"]}, e,
             params={"id": f"eq.{other['id']}"}))
    ok(decide(m, other, "approve", seen=seen))


def test_trusted_after_zero_turns_the_review_off():
    trusted_after(0)
    try:
        job = new_job(employer())
        assert job["review_state"] == "approved" and job["listed_at"] is None
    finally:
        trusted_after(1)


def test_trusted_after_zero_still_has_a_moderator_check_every_job_open_to_under_18s():
    """trusted_after 0 turns off only the review of new employers' listings: a job open to people
    under 18 still waits for a moderator (private.listing_rules.youth_review, which only a test
    stack turns off), as the employers page, the one-pager and Post job promise."""
    trusted_after(0)
    try:
        e = employer()
        job = new_job(e, min_age=15, title="Pomoc s letaky", description="Roznaseni letaku po sidlisti.")
        assert job["review_state"] == "pending"
        assert ok(get("public_jobs", worker(age=15), params={"id": f"eq.{job['id']}", "select": "id"})) == []
        assert new_job(e)["review_state"] == "approved"
    finally:
        trusted_after(1)
    assert json.loads(_db_scalar("select public.set_listing_rules()"))["youth_review"] is True


def test_a_draft_of_a_trusted_employer_goes_live_when_published():
    e, m = employer(), moderator()
    ok(decide(m, new_job(e), "approve"))
    draft = new_job(e, status="draft")
    assert draft["review_state"] == "approved" and draft["listed_at"] is None
    ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))
    assert own(e, draft)["listed_at"] is not None


def test_a_held_draft_goes_live_when_published_after_the_employer_became_trusted():
    e, m = employer(), moderator()
    first = new_job(e)
    draft = new_job(e, status="draft")
    assert draft["review_state"] == "pending"
    ok(decide(m, first, "approve"))
    ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))
    mine = own(e, draft)
    assert (mine["status"], mine["review_state"]) == ("open", "approved") and mine["listed_at"] is not None
    assert in_queue(m, draft) is None
    assert seen_by_others(draft)["anon_public_jobs"]


def test_a_held_draft_published_waits_in_the_queue():
    e, m = employer(), moderator()
    draft = new_job(e, status="draft")
    ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))
    assert own(e, draft)["review_state"] == "pending"
    assert in_queue(m, draft) is not None


# ----------------------------------------------------------------------------
# alerts count a job as new from when it went live
# ----------------------------------------------------------------------------

def test_alerts_count_an_approved_job_from_its_approval():
    e, m, w = employer(), moderator(), worker()
    job = new_job(e)
    created = own(e, job, "created_at")["created_at"]
    # Approved a day later (as if): the alert window after created_at still finds it.
    ok(decide(m, job, "approve"))
    _db_scalar(f"update public.jobs set listed_at = created_at + interval '1 day' where id = '{job['id']}'")
    def seen(after, upto):
        return _db_scalar(f"select exists (select 1 from private.jobs_visible_to('{w.id}', '{after}'::timestamptz, "
                          f"{upto}) j where j.id = '{job['id']}')") == "t"
    assert seen(created, "'infinity'")
    assert not seen("-infinity", f"'{created}'::timestamptz + interval '1 hour'")


# ----------------------------------------------------------------------------
# the emails
# ----------------------------------------------------------------------------

@pytest.mark.parametrize("title,line", [("Listing approved", "approved your job"),
                                        ("Listing not approved", "didn't approve your job")])
def test_the_email_names_neither_the_job_nor_the_reason(title, line):
    job = str(uuid.uuid4())
    items = json.dumps([{"kind": "listing_review", "title": title, "link_id": job}])
    mail = json.loads(_db_scalar(f"select private.email_compose('x@testy.gigvanta.eu', 'account', 'employer', "
                                 f"'{items}'::jsonb, false, null)"))
    assert line in mail["text"]
    assert f"https://gigvanta.eu/#/my-jobs/{job}" in mail["text"]
    assert _db_scalar(f"select private.email_link('listing_review', '{title}', '{job}')") == f"#/my-jobs/{job}"


# ----------------------------------------------------------------------------
# grants
# ----------------------------------------------------------------------------

def test_the_decisions_table_and_helpers_are_private():
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_table_privilege('{role}', 'private.job_reviews', 'select')") == "f"
        assert _db_scalar(f"select has_function_privilege('{role}', 'private.jobs_review_hold()', 'execute')") == "f"
    assert _db_scalar("select has_function_privilege('anon', 'public.mod_decide_listing(uuid, text, text, text)', "
                      "'execute')") == "f"
    assert _db_scalar("select has_column_privilege('anon', 'public.jobs', 'review_reason', 'select')") == "t"
    # The log's action check is as before (20261222000000_admins.sql can run again).
    assert _db_scalar("select count(*) from public.moderation_log where action = 'listing'") == "0"


# ----------------------------------------------------------------------------
# 20261229000600_review_followups.sql
# ----------------------------------------------------------------------------

def _items(user, kind):
    return json.loads(_db_scalar(
        f"select private.email_items_for('{user.id}', array(select n.id from public.notifications n "
        f"where n.user_id = '{user.id}' and n.kind = '{kind}' order by n.created_at))"))


HELD_TITLE = "Prijd sama vecer do bytu Karlin"


def test_a_held_job_s_new_title_reaches_no_minor_who_applied_in_a_notice_or_an_email():
    e, m = employer(), moderator()
    job = new_job(e, min_age=15)
    ok(decide(m, job, "approve"))
    teen = worker(age=16)
    app = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, teen), 201)[0]
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"title": HELD_TITLE}, e, params=q))
    assert own(e, job)["review_state"] == "pending"
    ok(patch("applications", {"status": "rejected"}, e, params={"id": f"eq.{app['id']}"}))
    notes = [n for n in notifications(teen) if n["kind"] == "application_status"]
    assert [n["body"] for n in notes] == ["A job you applied to: rejected"]
    items = _items(teen, "application_status")
    assert items and all(i["job"] is None for i in items)
    assert HELD_TITLE not in json.dumps(items)
    # The employer's own notices still name the job.
    assert HELD_TITLE in json.dumps(_items(e, "application"))


@pytest.mark.parametrize("age", [16, 25])
def test_a_held_job_s_pay_change_close_and_deletion_leave_its_title_out(age):
    e, m = employer(), moderator()
    job = new_job(e, min_age=15)
    ok(decide(m, job, "approve"))
    w = worker(age=age)
    ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, w), 201)
    q = {"id": f"eq.{job['id']}"}
    title = "Volejte 777 123 456 rychly vydelek"
    ok(patch("jobs", {"title": title, "payment": 170}, e, params=q))
    assert own(e, job)["review_state"] == "pending"
    ok(patch("jobs", {"status": "closed"}, e, params=q))
    bodies = {n["title"]: n["body"] for n in notifications(w)}
    assert bodies["Pay changed"] == "The pay for a job you applied to has changed."
    # Nobody is accepted while the job is held: no "the employer can still accept yours".
    assert bodies["Job closed"] == ("A job you applied to is no longer taking applications. You can withdraw "
                                    "your application from My applications.")
    for kind in ("job", "job_closed"):
        items = _items(w, kind)
        assert items and all(i["job"] is None for i in items), kind
        assert title not in json.dumps(items)
    ok(S.delete(f"{URL}/rest/v1/jobs", params=q, headers=_headers(e)))
    bodies = {n["title"]: n["body"] for n in notifications(w)}
    assert bodies["Job removed"] == "A job you applied to was removed by the employer, so your application was closed."
    assert not any(title in json.dumps(n) for n in notifications(w))
    assert title not in json.dumps(_items(w, "job_removed"))


def test_a_held_job_s_raised_age_limit_and_a_later_birth_year_leave_its_title_out():
    e, m = employer(), moderator()
    job = new_job(e, min_age=15)
    ok(decide(m, job, "approve"))
    teen, adult = worker(age=16), worker(age=25)
    for w in (teen, adult):
        ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, w), 201)
    q = {"id": f"eq.{job['id']}"}
    ok(patch("jobs", {"title": HELD_TITLE}, e, params=q))
    assert own(e, job)["review_state"] == "pending"
    ok(patch("jobs", {"min_age": 18}, e, params=q))
    closed = [n for n in notifications(teen) if n["title"] == "Application closed"]
    assert [n["body"] for n in closed] == ["A job you applied to is now only open to people aged 18 or over, so your "
                                           "application was closed."]
    assert HELD_TITLE not in json.dumps(_items(teen, "application_status"))
    # The adult's year of birth made later (now 17): closed without the held title.
    ok(patch("private_details", {"birth_year": YEAR - 17 - 1}, adult, params={"user_id": f"eq.{adult.id}"}))
    notes = [n for n in notifications(adult) if n["kind"] == "application_status"]
    assert notes and not any(HELD_TITLE in json.dumps(n) for n in notes)
    assert notes[-1]["body"].startswith("A job you applied to has age rules")
    assert HELD_TITLE not in json.dumps(_items(adult, "application_status"))


def test_a_review_of_the_worker_on_a_held_job_leaves_its_title_out():
    e, m = employer(), moderator()
    job = new_job(e)
    ok(decide(m, job, "approve"))
    w = worker(age=25)
    app = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, w), 201)[0]
    for st in ("accepted", "in_progress"):
        ok(patch("applications", {"status": st}, e, params={"id": f"eq.{app['id']}"}))
    ok(patch("jobs", {"title": HELD_TITLE}, e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"
    ok(patch("applications", {"status": "completed"}, e, params={"id": f"eq.{app['id']}"}))
    ok(rpc("confirm_completed", {"p_application": app["id"]}, w))
    ok(post("reviews", {"job_id": job["id"], "target_id": w.id, "rating": 4}, e), 201)
    ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 5}, w), 201)
    mine = [n for n in notifications(w) if n["kind"] == "review"]
    assert len(mine) == 1 and mine[0]["body"].endswith("rated you 4/5 for a job.")
    assert not any(HELD_TITLE in json.dumps(n) for n in notifications(w))
    # The employer's own notice names the job.
    assert any(HELD_TITLE in n["body"] for n in notifications(e) if n["kind"] == "review")


def test_an_approved_job_s_notices_still_name_it():
    e, m = employer(), moderator()
    first = new_job(e)
    job = new_job(e, title="Venceni psa v Krci")
    ok(decide(m, first, "approve"))
    w = worker(age=25)
    app = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, w), 201)[0]
    ok(patch("jobs", {"payment": 170}, e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "approved"
    ok(patch("applications", {"status": "rejected"}, e, params={"id": f"eq.{app['id']}"}))
    bodies = {n["title"]: n["body"] for n in notifications(w)}
    assert bodies["Pay changed"].startswith('The pay for "Venceni psa v Krci" is now')
    assert bodies["Application rejected"] == '"Venceni psa v Krci": rejected'
    assert [i["job"] for i in _items(w, "application_status")] == ["Venceni psa v Krci"]


def test_a_second_job_posted_before_the_first_was_approved_goes_live_with_it():
    e, m = employer(), moderator()
    a, b = new_job(e, title="Venceni psa v Krci"), new_job(e, title="Venceni psa v Modranech")
    declined = new_job(e, title="Venceni psa v Hodkovicich")
    ok(decide(m, declined, "decline", "Popiste praci podrobneji."))
    ok(patch("jobs", {"description": "Delsi popis prace se psem"}, e, params={"id": f"eq.{declined['id']}"}))
    draft = new_job(e, title="Venceni psa v Lhotce", status="draft")
    assert own(e, b)["review_state"] == "pending"
    ok(decide(m, a, "approve"))
    mine = own(e, b)
    assert mine["review_state"] == "approved" and mine["listed_at"] is not None
    assert in_queue(m, b) is None
    assert all(seen_by_others(b).values())
    approvals = [n for n in notifications(e) if n["title"] == "Listing approved"]
    assert sorted(n["link_id"] for n in approvals) == sorted([a["id"], b["id"]])
    # Live as a trusted employer's new job goes: not logged as the moderator's approval of it, and
    # no moderator's copy of words they never read (20261229000600 §mod_decide_listing).
    log = ok(rpc("mod_log", {"p_limit": 200}, make_admin(worker(age=40))))
    assert any(r["action"] == "listing" and r["target_id"] == a["id"] and r["decision"] == "approve" for r in log)
    assert not any(r["action"] == "listing" and r["target_id"] == b["id"] for r in log)
    assert _db_scalar(f"select count(*) from private.job_approved where job_id = '{b['id']}'") == "0"
    # A job declined before goes back to a moderator; a draft waits until it is published.
    assert own(e, declined)["review_state"] == "pending" and in_queue(m, declined) is not None
    assert own(e, draft)["review_state"] == "pending"
    ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))
    assert own(e, draft)["review_state"] == "approved"


def test_a_listing_the_queue_leaves_out_is_neither_decided_nor_put_live_with_another():
    """20261229000600 §5: mod_decide_listing decides only what mod_listing_queue shows. A pending job
    that is hidden after reports, or whose employer is suspended, is refused (not_pending), and the
    approval that makes the employer trusted leaves it pending: no approval row, no job_approved
    copy, no "It is now visible" notice. It waits until it is back in the queue."""
    e, m = employer(), moderator()
    hidden, other = new_job(e, title="Venceni psa v Krci"), new_job(e, title="Venceni psa v Modranech")
    _db_scalar("set session_replication_role = replica; "
               f"update public.jobs set hidden = true where id = '{hidden['id']}'")
    assert in_queue(m, hidden) is None
    refused(decide(m, hidden, "approve"), 400, "not_pending")
    ok(decide(m, other, "approve"))
    assert _db_scalar(f"select private.employer_trusted('{e.id}')") == "t"
    assert own(e, hidden)["review_state"] == "pending"
    assert _db_scalar(f"select count(*) from private.job_reviews where job_id = '{hidden['id']}'") == "0"
    assert _db_scalar(f"select count(*) from private.job_approved where job_id = '{hidden['id']}'") == "0"
    approvals = [n["link_id"] for n in notifications(e) if n["title"] == "Listing approved"]
    assert approvals == [other["id"]]
    # Back in the queue once the report is decided: then a moderator reads and decides it.
    _db_scalar("set session_replication_role = replica; "
               f"update public.jobs set hidden = false where id = '{hidden['id']}'")
    assert in_queue(m, hidden) is not None
    ok(decide(m, hidden, "approve"))
    # A suspended employer's waiting listing: refused, even to an admin, as the queue leaves it out.
    s = employer()
    held = new_job(s, title="Uklid garaze v sobotu")
    _db_scalar(f"insert into private.suspensions (user_id, reason, suspended_by) values ('{s.id}', 'test', '{m.id}')")
    refused(decide(m, held, "approve"), 400, "not_pending")
    refused(decide(make_admin(worker(age=40)), held, "approve"), 400, "not_pending")
    assert not [n for n in notifications(s) if n["title"] == "Listing approved"]


def test_a_draft_from_before_the_review_doesn_t_make_its_employer_trusted():
    """Every row before 20261229000100 got review_state 'approved' by default, drafts included."""
    e = employer()
    body = {**{"title": "Venceni psa", "description": "Prochazka se psem", "category": "Pet sitting",
               "location": "Praha 10", "payment_type": "hourly", "payment": 150, "duration": "2 h",
               "min_age": 15}, "employer_id": e.id, "status": "draft"}
    draft = ok(_svc("POST", "jobs", body), 201)[0]
    assert draft["review_state"] == "approved" and draft["status"] == "draft"
    assert new_job(e)["review_state"] == "pending"
    # A job from before the review that is public counts; a closed one doesn't.
    e2 = employer()
    ok(_svc("POST", "jobs", {**body, "employer_id": e2.id, "status": "closed"}), 201)
    assert new_job(e2)["review_state"] == "pending"
    ok(_svc("POST", "jobs", {**body, "employer_id": e2.id, "status": "open"}), 201)
    assert new_job(e2)["review_state"] == "approved"


# ----------------------------------------------------------------------------
# a draft saved before the review existed (20261229000600_review_followups.sql §6)
# ----------------------------------------------------------------------------

def _pre_review_draft(emp, min_age=15):
    """A draft as every one saved before 20261229000100 is: inserted without the trigger, so
    review_state is 'approved' by the column's default and listed_at is null."""
    jid = _db_scalar(f"""insert into public.jobs (employer_id, title, description, category, location, payment_type,
                           payment, duration, remote, skills, min_age, status)
                         values ('{emp.id}', 'Stary koncept', 'Pred nasazenim', 'Pet sitting', 'Praha 10', 'hourly',
                                 150, '', false, 'dogs', {int(min_age)}, 'draft') returning id""").splitlines()[0]
    assert _db_scalar(f"select review_state || ' ' || coalesce(listed_at::text, '-') from public.jobs "
                      f"where id = '{jid}'") == "approved -"
    return {"id": jid}


def test_a_draft_from_before_the_review_is_held_when_a_new_employer_publishes_it():
    e, m = employer(), moderator()
    job = _pre_review_draft(e)
    ok(patch("jobs", {"title": "Hlidani deti u mne doma", "status": "open"}, e, params={"id": f"eq.{job['id']}"}))
    mine = own(e, job)
    assert (mine["status"], mine["review_state"], mine["listed_at"]) == ("open", "pending", None)
    assert seen_by_others(job) == {k: False for k in seen_by_others(job)}
    teen = worker(age=16, public=False)
    assert post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, teen).status_code in (401, 403)
    assert in_queue(m, job)
    # Publishing it gave no trust: the employer's next job is held too.
    assert _db_scalar(f"select private.employer_trusted('{e.id}')") == "f"
    assert new_job(e)["review_state"] == "pending"


def test_a_draft_from_before_the_review_goes_live_for_a_trusted_employer():
    e, m = employer(), moderator()
    ok(decide(m, new_job(e), "approve"))
    job = _pre_review_draft(e, min_age=18)
    ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{job['id']}"}))
    mine = own(e, job)
    assert mine["review_state"] == "approved" and mine["listed_at"] is not None
    assert seen_by_others(job)["anon_public_jobs"]
    # One open to people under 18 waits for a moderator, as any.
    youth = _pre_review_draft(e)
    ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{youth['id']}"}))
    assert own(e, youth)["review_state"] == "pending"


def test_the_migration_holds_untrusted_employers_old_drafts():
    """The one-time data step: such drafts wait for review, so the employer's list says so before
    they publish; a trusted employer's stay as they are."""
    new, trusted, m = employer(), employer(), moderator()
    ok(decide(m, new_job(trusted), "approve"))
    held, kept = _pre_review_draft(new), _pre_review_draft(trusted)
    step = open(__file__.replace("tests/test_listing_review.py",
                                 "migrations/20261229000600_review_followups.sql"), encoding="utf-8").read()
    start = step.index("update public.jobs j\n   set review_state = 'pending'")
    _db_scalar(step[start:step.index(";", start) + 1])
    assert own(new, held)["review_state"] == "pending"
    assert own(trusted, kept)["review_state"] == "approved"


# ----------------------------------------------------------------------------
# the saved searches' digest: new from listed_at
# ----------------------------------------------------------------------------

def test_a_job_approved_after_a_search_s_last_alert_is_in_the_next_digest():
    w = worker(age=25)
    s = ok(post("saved_searches", {"name": "Psi", "filters": {"q": "venceni"}, "alert": "daily"}, w), 201)[0]
    e, m = employer(), moderator()
    job = new_job(e, title="Venceni psa Strasnice")
    assert job["review_state"] == "pending"
    # The daily alert ran while the job was held: its cutoff is after the job was created.
    _db_scalar(f"update public.saved_searches set last_alert_at = clock_timestamp(), "
               f"created_at = now() - interval '1 day' where id = '{s['id']}'")
    _db_scalar("select pg_sleep(0.2)")
    ok(decide(m, job, "approve"))

    def in_digest():
        return _db_scalar(f"select coalesce(bool_or('{job['id']}' = any(job_ids)), false) "
                          f"from private.saved_search_digest(now() + interval '4 hours', array['{w.id}'::uuid])")
    assert in_digest() == "t"
    # Not again after an alert that came after it went live.
    _db_scalar(f"update public.saved_searches set last_alert_at = clock_timestamp() where id = '{s['id']}'")
    assert in_digest() == "f"


# ----------------------------------------------------------------------------
# a small fix of an approved listing stays live (20261229000600_review_followups.sql §5)
# ----------------------------------------------------------------------------

def _approved_first_listing(**fields):
    """For adults unless `min_age` says otherwise: a job open to people under 18 gets no small fix."""
    e, m = employer(), moderator()
    job = new_job(e, **{"title": "Venceni psa v parku",
                        "description": "Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi.",
                        "min_age": 18, **fields})
    ok(decide(m, job, "approve"))
    return e, m, job, {"id": f"eq.{job['id']}"}


def test_fixing_a_typo_keeps_the_only_approved_listing_live_and_the_employer_trusted():
    e, m, job, q = _approved_first_listing()
    teen = worker(age=19)
    ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, teen), 201)
    ok(patch("jobs", {"title": "Venčení psa v parku"}, e, params=q))
    ok(patch("jobs", {"description": "Procházka se psem v parku každé odpoledne, pes je klidný a zvyklý na lidi, "
                                     "díky."}, e, params=q))
    assert own(e, job)["review_state"] == "approved"
    assert ok(get("jobs", teen, params={**q, "select": "id"})) != []
    assert new_job(e)["review_state"] == "approved"
    # A higher pay is no reason to look again either.
    ok(patch("jobs", {"payment": 200}, e, params=q))
    assert own(e, job)["review_state"] == "approved"


@pytest.mark.parametrize("change", [
    {"description": "Prochazka se psem v parku kazde odpoledne, pes je klidny. Pište na telegram, rychle."},
    {"description": "Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi. 777123456"},
    {"description": "Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi. ja@seznam.cz"},
    {"title": "Hlidani deti u mne doma vecer"},
    {"payment": 100},
    {"duration": "3 h"},
], ids=["contact-word", "number", "address", "new-title", "lower-pay", "details"])
def test_more_than_a_small_fix_sends_the_only_approved_listing_back(change):
    e, m, job, q = _approved_first_listing()
    ok(patch("jobs", change, e, params=q))
    assert own(e, job)["review_state"] == "pending"
    assert in_queue(m, job) is not None


@pytest.mark.parametrize("typo,fixed", [
    ("telocvcne", "telocvicne"), ("piskvisti", "piskovisti"), ("textlni", "textilni"),
    ("webinrovne", "webinarovne"), ("cilso", "cislo"), ("instalatr", "instalater"), ("volejbal", "volejbalu"),
])
def test_fixing_a_typo_in_an_ordinary_word_that_starts_like_a_contact_word_keeps_it_live(typo, fixed):
    """Contact words are matched on their whole known forms (with their Czech case endings), so a
    typo fixed in "telocvicne", "piskovisti" or "textilni" is a small fix like any other."""
    e, m, job, q = _approved_first_listing(
        description=f"Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi. Sraz u {typo}.")
    ok(patch("jobs", {"description": f"Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi. "
                                     f"Sraz u {fixed}."}, e, params=q))
    assert own(e, job)["review_state"] == "approved"


def test_fixing_a_typo_in_skills_keeps_it_live_and_a_contact_there_does_not():
    """Skills is words like the title and the description: a typo fixed there is a small fix, a way
    to get in touch added there is not."""
    e, m, job, q = _approved_first_listing(skills="Peclivost, spolehlvost")
    ok(patch("jobs", {"skills": "Peclivost, spolehlivost"}, e, params=q))
    assert own(e, job)["review_state"] == "approved"
    ok(patch("jobs", {"skills": "Peclivost, spolehlivost, pis na whatsapp"}, e, params=q))
    assert own(e, job)["review_state"] == "pending"


@pytest.mark.parametrize("added", ["na snapchatu petrnovak", "pis na whatsappu", "instagramu petrnovak",
                                   "ozvete se mailem", "telefonem", "kontaktujte Petra"])
def test_a_way_to_get_in_touch_in_any_of_its_forms_sends_the_listing_back(added):
    """Contact words are matched on their whole known forms, their Czech case endings included."""
    e, m, job, q = _approved_first_listing()
    ok(patch("jobs", {"description": "Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi. "
                                     + added}, e, params=q))
    assert own(e, job)["review_state"] == "pending"


def test_a_listing_open_to_under_18s_gets_no_small_fix():
    """Any change to the words of an approved job for people under 18 sends it back to a moderator,
    fixing diacritics too; a higher pay doesn't."""
    e, m, job, q = _approved_first_listing(min_age=15)
    teen = worker(age=15)
    ok(patch("jobs", {"payment": 900}, e, params=q))
    assert own(e, job)["review_state"] == "approved"
    ok(patch("jobs", {"title": "Venčení psa v parku"}, e, params=q))
    assert own(e, job)["review_state"] == "pending"
    ok(decide(m, job, "approve"))
    ok(patch("jobs", {"description": "Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi "
                                     "petrnovak"}, e, params=q))
    assert own(e, job)["review_state"] == "pending"
    assert ok(get("public_jobs", teen, params={**q, "select": "id"})) == []
    ok(decide(m, job, "approve"))
    ok(patch("jobs", {"description": "Prochazka se psem v parku kazde odpoledne, pes je klidny."}, e, params=q))
    assert own(e, job)["review_state"] == "pending"


def test_edit_job_asks_whether_a_bigger_change_sends_the_listing_back():
    """rpc/my_listing_change_rechecked: true for the employer's only approved listing, false once
    another is live, and false for anyone else's job; always true for a job open to people under 18."""
    e, m, job, q = _approved_first_listing()
    ask = lambda who, j=job: ok(rpc("my_listing_change_rechecked", {"p_job": j["id"]}, who))
    assert ask(e) is True
    assert ask(worker()) is False and ask(employer()) is False
    assert new_job(e)["review_state"] == "approved"
    assert ask(e) is False
    youth = new_job(e, min_age=15)
    ok(decide(m, youth, "approve"))
    assert ask(e, youth) is True


def test_small_fixes_don_t_add_up_to_another_listing():
    """Each fix is measured against what the moderator approved, not against the last fix."""
    e, m, job, q = _approved_first_listing()
    ok(patch("jobs", {"description": "Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi. "
                                     "Prijdte vcas."}, e, params=q))
    assert own(e, job)["review_state"] == "approved"
    ok(patch("jobs", {"description": "Prochazka se psem v parku kazde odpoledne, pes je klidny a zvykly na lidi. "
                                     "Prijdte vcas a pozdravte souseda."}, e, params=q))
    assert own(e, job)["review_state"] == "pending"


# ----------------------------------------------------------------------------
# every job open to people under 18 waits for a moderator (20261229000600_review_followups.sql §5)
# ----------------------------------------------------------------------------

def _trusted_employer():
    e, m = employer(), moderator()
    ok(decide(m, new_job(e, min_age=18), "approve"))
    return e, m


FLEX = {"schedule_kind": "flexible"}
WEEKLY = {"schedule_kind": "weekly", "weekdays": [2, 4], "start_time": "16:00", "end_time": "20:00"}


@pytest.mark.parametrize("fields,own_words", [
    ({**FLEX, "duration": "Asi 3 hodiny v sobotu dopoledne"}, True),
    ({"duration": "2 h"}, True),
    ({**WEEKLY, "duration": "Každý týden: út, čt, 16:00–20:00, občas i déle"}, True),
    ({**WEEKLY, "duration": "Každý týden: út, čt, 16:00–20:00"}, False),
    ({**WEEKLY, "duration": "Every week: Tue, Thu, 16:00–20:00"}, False),
    ({"duration": ""}, False),
], ids=["flexible", "no-schedule", "weekly-own-words", "weekly-cs", "weekly-en", "no-details"])
def test_a_trusted_employer_s_job_open_to_under_18s_always_waits_for_a_moderator(fields, own_words):
    """Whatever its words: the text checks only refuse early; the moderator, with the youth rules as a
    checklist (`youth`), is the guarantee. The same job for adults goes live at once."""
    e, m = _trusted_employer()
    job = new_job(e, min_age=15, **fields)
    assert job["review_state"] == "pending"
    row = in_queue(m, job)
    assert row["youth"] is True and row["youth_details"] is own_words and row["min_age"] == 15
    assert not any(seen_by_others(job).values())
    assert new_job(e, min_age=18, **fields)["review_state"] == "approved"
    assert in_queue(m, new_job(e, min_age=18, title="Uklid garaze")) is None


def test_a_job_for_under_18s_goes_back_when_its_words_schedule_or_age_change():
    e, m = _trusted_employer()
    job = new_job(e, min_age=15, **FLEX, duration="Asi 3 hodiny v sobotu")
    q = {"id": f"eq.{job['id']}"}
    ok(decide(m, job, "approve"))
    ok(patch("jobs", {"payment": 900}, e, params=q))
    assert own(e, job)["review_state"] == "approved"
    for change in [{"title": "Venčení psa v sobotu"}, {"description": new_job_body()["description"] + " Díky."},
                   {"duration": "Asi 4 hodiny v sobotu"}, {"min_age": 16}, {"skills": "dogs,cats"},
                   {**WEEKLY, "duration": ""}]:
        ok(patch("jobs", change, e, params=q))
        assert own(e, job)["review_state"] == "pending", change
        ok(decide(m, job, "approve"))
    adult = new_job(e, min_age=18, **FLEX, duration="Asi 4 hodiny v sobotu")
    assert adult["review_state"] == "approved"
    ok(patch("jobs", {"min_age": 16}, e, params={"id": f"eq.{adult['id']}"}))
    assert own(e, adult)["review_state"] == "pending"


@pytest.mark.parametrize("description", [
    "We work 12-hour shifts, 8am-8pm, three days a week.",
    "Shifts are 8am to 8pm on weekends.",
    "Sklad má nepřetržitý provoz a třísměnný provoz, směny po dvanáctkách.",
    "10-hour shift every Saturday and Sunday.",
])
def test_a_trusted_employer_s_job_for_under_18s_can_t_ask_for_long_or_night_shifts_in_english_or_shift_patterns(
        description):
    """The youth-hours check reads "12-hour shifts", am/pm spans and shift patterns
    (private.listing_flexible_youth_problem): refused, never live for a 15-year-old."""
    e, m = _trusted_employer()
    body = {**new_job_body(), "min_age": 15, "duration": "", "title": "Pomoc na skladu",
            "description": description + " Práce na skladu, pomoc s balením zboží a úklidem regálů, "
                                         "vše vysvětlíme na místě a půjčíme pracovní rukavice a vestu."}
    r = post("jobs", body, e)
    assert r.status_code == 403 and r.json()["hint"] == "youth_hours", r.text
    # For adults the same text goes live.
    assert ok(post("jobs", {**body, "min_age": 18}, e), 201)[0]["review_state"] == "approved"


def test_the_approval_that_makes_an_employer_trusted_leaves_their_waiting_under_18_job():
    e, m = employer(), moderator()
    first = new_job(e, min_age=18)
    youth = new_job(e, min_age=15)
    plain = new_job(e, min_age=18, title="Uklid zahrady")
    ok(decide(m, first, "approve"))
    assert own(e, plain)["review_state"] == "approved"
    assert own(e, youth)["review_state"] == "pending"


# ----------------------------------------------------------------------------
# the queue can't be flooded (20261229000600_review_followups.sql §5)
# ----------------------------------------------------------------------------

def test_an_employer_who_isn_t_trusted_has_at_most_three_listings_waiting():
    e, m = employer(), moderator()
    first, *rest = [new_job(e, min_age=18, title=f"Uklid zahrady {i}") for i in range(3)]
    assert all(j["review_state"] == "pending" for j in [first, *rest])
    refused(post("jobs", {**_body(), "title": "Uklid zahrady 4"}, e), 403, "listing_pending_limit")
    # A draft still saves, and isn't published while three wait.
    draft = new_job(e, min_age=18, status="draft", title="Uklid zahrady 5")
    refused(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}), 403, "listing_pending_limit")
    # Once one is approved the employer is trusted: the rest go live and new ones too.
    ok(decide(m, first, "approve"))
    assert new_job(e, min_age=18, title="Uklid zahrady 6")["review_state"] == "approved"
    ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))


def _body(**fields):
    return {**new_job_body(), "duration": "", **fields}


def test_an_employer_posts_at_most_ten_jobs_an_hour():
    trusted_after(0)
    try:
        e = employer()
        for i in range(10):
            ok(post("jobs", _body(title=f"Venceni psa {i}"), e), 201)
        r = post("jobs", _body(title="Venceni psa 10"), e)
        assert r.status_code == 429, r.text
        assert r.json()["hint"] == "rate_limit" and r.json()["details"] == "job"
    finally:
        trusted_after(1)


def _pending_via_service(emp, n):
    """`n` more waiting listings of one employer, as if they came before the cap (the service key)."""
    return ok(_svc("POST", "jobs", [{**_body(title=f"Hrabani listi {i}"), "employer_id": emp.id,
                                     "review_state": "pending"} for i in range(n)]), 201)


def test_the_queue_takes_each_employer_in_turn_and_counts_them_all():
    m = moderator()
    flooder = employer(name="Firma Spam")
    flood = _pending_via_service(flooder, 6)
    victim = new_job(employer(name="Kavarna Skutecna"), min_age=18)
    rows = queue(m)
    ids = [r["id"] for r in rows]
    assert victim["id"] in ids
    # The victim's first listing comes before the flooder's second (the flood shares one
    # created_at, so which one is "second" is the queue's own order).
    flooded = [i for i in ids if i in {f["id"] for f in flood}]
    assert ids.index(victim["id"]) < ids.index(flooded[1])
    assert all(r["queue_total"] >= len(rows) for r in rows)
    assert rows[0]["queue_total"] == int(_db_scalar(
        "select count(*) from public.jobs j where j.review_state = 'pending' and j.status = 'open' "
        f"and j.employer_id <> '{m.id}' and not j.hidden and not private.is_suspended(j.employer_id)"))


def test_the_queue_leaves_out_hidden_listings_and_suspended_employers():
    m, a = moderator(), make_admin(worker(age=30, name="Alena Spravcova"))
    flooder, other = employer(name="Firma Spam"), employer(name="Firma Druha")
    flood = _pending_via_service(flooder, 3)
    hidden = new_job(other, min_age=18)
    assert in_queue(m, hidden)
    _db_scalar(f"update public.jobs set hidden = true where id = '{hidden['id']}'")
    assert in_queue(m, hidden) is None
    assert all(in_queue(m, j) for j in flood)
    ok(rpc("admin_suspend_account", {"p_user": flooder.id, "p_reason": "Spam v nabídkách"}, a))
    assert not any(r["employer_id"] == flooder.id for r in queue(m))


# ----------------------------------------------------------------------------
# an employer who says they are under 18 after posting (20261229000600_review_followups.sql, 16)
# ----------------------------------------------------------------------------

ADULT_ONLY = "Employers on Gigvanta must be 18 or over, so this listing was taken out of review."
ADULT_DOWN = "Employers on Gigvanta must be 18 or over, so this listing was taken off Gigvanta."


def test_an_employer_who_becomes_16_while_a_listing_waits_has_it_taken_out_of_review():
    """An employer may type a later year of birth after posting (is_minor). Their waiting listings
    are then taken out of review at once (private.withdraw_unconfirmed_listings): declined with fixed
    words, a fixed notice, no moderator's text, no review row. Nobody, an admin neither, can approve
    or decline one (not_pending), and a change that would send it back is refused
    (adult_unconfirmed). Their verification request leaves a moderator's queue (an admin keeps it)."""
    e, m, a = employer(name="Nova Firma"), moderator(), make_admin(worker(age=30, name="Alena Spravcova"))
    ok(post("rpc/request_verification", {"p_kind": "company", "p_company_name": "Nova Firma s.r.o.",
                                         "p_ico": "27074358"}, e))
    job = new_job(e, title="Pomoc se stehovanim")
    draft = ok(post("jobs", {**new_job_body(), "title": "Koncept nabidky", "status": "draft"}, e), 201)[0]
    assert in_queue(m, job) and in_queue(m, job)["employer_unconfirmed"] is False
    vq = lambda who: [r["user_id"] for r in ok(rpc("mod_verification_queue", {}, who))["requests"]]
    assert e.id in vq(m)
    ok(patch("private_details", {"birth_year": YEAR - 16}, e, params={"user_id": f"eq.{e.id}"}))
    assert _db_scalar(f"select private.is_minor('{e.id}')") == "t"
    refused(post("jobs", {**new_job_body(), "min_age": 18, "duration": ""}, e), 403, "adult_unconfirmed")
    mine = own(e, job)
    assert (mine["review_state"], mine["review_reason"]) == ("declined", ADULT_ONLY)
    assert own(e, draft)["review_state"] in ("declined", "approved")
    notes = [n for n in notifications(e) if n["kind"] == "listing_review"]
    assert [(n["title"], n["body"], n["link_id"]) for n in notes if n["link_id"] == job["id"]] == [
        ("Listing not approved", ADULT_ONLY, job["id"])]
    assert _db_scalar(f"select count(*) from private.job_reviews where job_id = '{job['id']}'") == "0"
    for who in (m, a):
        assert in_queue(who, job) is None
        refused(decide(who, job, "approve"), 400, "not_pending")
        refused(decide(who, job, "decline", "zprava 0: napiš mi na WhatsApp"), 400, "not_pending")
    assert not any(seen_by_others(job).values())
    refused(patch("jobs", {"description": "Nosit krabice, nový popis po zamítnutí nabídky."}, e,
                  params={"id": f"eq.{job['id']}"}), 403, "adult_unconfirmed")
    assert own(e, job)["review_state"] == "declined"
    assert e.id not in vq(m) and e.id in vq(a)
    refused(rpc("mod_decide_verification", {"p_user": e.id, "p_decision": "reject", "p_reason": "napiš mi"}, m),
            403, "not_pending")


def test_a_waiting_listing_is_taken_out_of_review_when_the_oldest_year_says_under_18():
    """private.birth_year_floor (the oldest year of birth given, which private.may_be_minor reads)
    changing is enough too; an adult employer's waiting listing stays."""
    e, adult, m = employer(name="Druha Firma"), employer(name="Dospela Firma"), moderator()
    job, kept = new_job(e, title="Pomoc s balenim"), new_job(adult, title="Pomoc s balenim")
    _db_scalar(f"insert into private.birth_year_floor (user_id, birth_year) values ('{e.id}', {YEAR - 15}) "
               f"on conflict (user_id) do update set birth_year = excluded.birth_year")
    assert own(e, job)["review_state"] == "declined" and in_queue(m, job) is None
    assert own(adult, kept)["review_state"] == "pending" and in_queue(m, kept)


# ----------------------------------------------------------------------------
# applicants keep a held job (20261229000600_review_followups.sql, 14)
# ----------------------------------------------------------------------------

def test_a_hired_teen_keeps_the_approved_job_when_an_edit_sends_it_back_to_review():
    """A 16-year-old hired on a job for 15+ loses nothing when the employer's one-word edit sends
    the job back to a moderator: rpc/my_application_jobs gives them the job as a moderator approved
    it (never the unchecked words), with its own status, so the website keeps the job page, Message,
    Something went wrong and Leave review; the chat, a report and the review work on the server.
    Someone still waiting on their application keeps it too; nobody after a block."""
    e, m = employer(), moderator()
    job = new_job(e, min_age=15, description="Venceni psa kazdy vecer, pes je hodny a zvykly na lidi.")
    ok(decide(m, job, "approve"))
    teen, waiting = worker(age=16), worker(age=17)
    app = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, teen), 201)[0]
    ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, waiting), 201)
    for st in ("accepted", "in_progress"):
        ok(patch("applications", {"status": st}, e, params={"id": f"eq.{app['id']}"}))
    assert ok(rpc("my_application_jobs", {}, teen)) == []
    ok(patch("jobs", {"description": "Venceni psa kazdy vecer, pes je hodny a zvykly na lidi. Dekujeme."}, e,
             params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"
    held = ok(rpc("my_application_jobs", {}, teen))
    assert [j["id"] for j in held] == [job["id"]]
    got = held[0]
    assert got["description"] == "Venceni psa kazdy vecer, pes je hodny a zvykly na lidi."
    assert (got["employer_id"], got["status"], got["under_review"], got["approved_copy"], got["min_age"]) == (
        e.id, "open", True, True, 15)
    assert [j["id"] for j in ok(rpc("my_application_jobs", {}, waiting))] == [job["id"]]
    assert ok(rpc("my_application_jobs", {}, waiting))[0]["description"] == got["description"]
    # Nobody else sees it, signed in or out, while it waits.
    assert not any(seen_by_others(job).values())
    # The chat with the employer and a report still work.
    conv = ok(start_chat(teen, e, job), 201)[0]
    ok(say(teen, conv, "Dobry den, prijdu zitra v 16:00."), 201)
    ok(say(e, conv, "Dobre, dekuji."), 201)
    ok(post("reports", {"target_kind": "job", "target_id": job["id"], "reason": "scam"}, teen), 201)
    ok(post("reports", {"target_kind": "user", "target_id": e.id, "reason": "harassment"}, waiting), 201)
    # Work goes on: completed, and both sides review.
    ok(patch("applications", {"status": "completed"}, e, params={"id": f"eq.{app['id']}"}))
    assert ok(rpc("my_application_jobs", {}, teen))[0]["status"] == "open"
    ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 5}, teen), 201)
    # Not after a block.
    ok(post("blocked_users", {"blocked_id": e.id}, teen), 201)
    assert ok(rpc("my_application_jobs", {}, teen)) == []
    r = S.post(f"{URL}/rest/v1/rpc/my_application_jobs", headers={"apikey": ANON, "Authorization": f"Bearer {ANON}",
                                                                    "Content-Type": "application/json"}, json={})
    assert r.status_code in (401, 403), r.text


def test_an_accepted_worker_keeps_a_trusted_employer_s_job_as_it_was_public():
    """A trusted employer's job went live without a moderator (no copy on record). When an edit to
    its words sends it back (every job open to people under 18 does), the version that was public is
    kept for its applicants (private.listing_keep_shown, private.job_approved.by_moderator false):
    an accepted worker sees that, never the new words, and keeps the chat. A small fix measures
    nothing against that copy (private.listing_material_change reads a moderator's copy only)."""
    e = employer()
    job = new_job(e, min_age=15, title="Hlidani psa", description="Prochazky se psem kazdy den odpoledne v parku.")
    # Live without a moderator, as a trusted employer's job goes (no private.job_approved row).
    _db_scalar(f"update public.jobs set review_state = 'approved', listed_at = now() where id = '{job['id']}'")
    w = worker(age=17)
    app = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, w), 201)[0]
    ok(patch("applications", {"status": "accepted"}, e, params={"id": f"eq.{app['id']}"}))
    ok(patch("jobs", {"description": "Prochazky se psem kazdy den odpoledne v parku. Novy text."}, e,
             params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"
    got = ok(rpc("my_application_jobs", {}, w))
    assert [j["id"] for j in got] == [job["id"]]
    assert (got[0]["description"], got[0]["approved_copy"]) == ("Prochazky se psem kazdy den odpoledne v parku.", True)
    assert _db_scalar(f"select by_moderator from private.job_approved where job_id = '{job['id']}'") == "f"
    conv = ok(start_chat(w, e, job), 201)[0]
    ok(say(w, conv, "Dobry den, kdy mam prijit?"), 201)


def test_a_trusted_employer_s_live_job_sent_back_by_an_under_18_edit_keeps_its_public_words():
    """A trusted employer's adult job goes live at once with listed_at null. An edit that opens it
    to people under 18 with new words sends it back to a moderator; its adult applicant keeps the
    version that was public (private.jobs_review_hold calls private.listing_keep_shown for an open
    or closed listing, whatever listed_at says), never the words no moderator has read."""
    e, _m = _trusted_employer()
    job = new_job(e, title="Venceni psa v parku", description="Prochazky se psem kazdy den odpoledne v parku.")
    assert job["review_state"] == "approved"
    assert own(e, job)["listed_at"] is None
    w = worker(age=25)
    ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, w), 201)
    ok(patch("jobs", {"min_age": 16, "title": "Hlidani deti u nas doma vecer",
                      "description": "Nova slova, ktera zadny moderator jeste necetl, a ktera maji zustat skryta."},
             e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"
    got = [j for j in ok(rpc("my_application_jobs", {}, w)) if j["id"] == job["id"]]
    assert len(got) == 1
    assert (got[0]["approved_copy"], got[0]["title"], got[0]["description"], got[0]["min_age"]) == (
        True, "Venceni psa v parku", "Prochazky se psem kazdy den odpoledne v parku.", 18)


def test_a_listing_approved_after_a_wait_is_dated_and_sorted_from_its_approval():
    """public_jobs.created_at is when the job went live (coalesce(listed_at, created_at),
    20261229000100_listing_review.sql): a new employer's first listing approved after a wait comes
    above jobs posted while it waited (the website orders by it) and reads as posted then."""
    m = moderator()
    a_emp, b_emp = employer(), employer()
    job_a = new_job(a_emp, title="Prvni nabidka cekala")
    job_b = new_job(b_emp, title="Druha nabidka hned")
    ok(decide(m, job_b, "approve"))
    ok(decide(m, job_a, "approve"))
    rows = ok(get("public_jobs", worker(), params={"id": f"in.({job_a['id']},{job_b['id']})",
                                                   "select": "id,created_at", "order": "created_at.desc"}))
    assert [r["id"] for r in rows] == [job_a["id"], job_b["id"]]
    listed = _db_scalar(f"select to_json(listed_at) #>> '{{}}' from public.jobs where id = '{job_a['id']}'")
    raw = _db_scalar(f"select to_json(created_at) #>> '{{}}' from public.jobs where id = '{job_a['id']}'")
    assert listed > raw
    shown = rows[0]["created_at"]
    assert shown[:19] == listed[:19]


# ----------------------------------------------------------------------------
# 20261229000600, second round: admins' edits, re-held listings, trust and order
# ----------------------------------------------------------------------------

def test_words_an_admin_removed_never_come_back_to_applicants_after_the_employer_s_next_edit():
    """public.admin_update_job also changes the job's last approved copy (private.job_approved): an
    employer's later edit that sends the job back to review shows its applicants the admin's text,
    never the phone number the moderator missed and the admin took out."""
    e, m = employer(), moderator()
    bad = "Pomoc na zahrade, hrabani listi a zalevani zahonu u rodinneho domu, odpoledne po skole. Volejte 777 123 456."
    clean = "Pomoc na zahrade, hrabani listi a zalevani zahonu u rodinneho domu, odpoledne po skole. Naradi zapujcime."
    job = new_job(e, min_age=15, title="Pomoc na zahrade", description=bad)
    ok(decide(m, job, "approve"))
    teen = worker(age=16)
    ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, teen), 201)
    admin = make_admin(worker(age=40))
    ok(rpc("admin_update_job", {"p_job": job["id"], "p_patch": {"description": clean},
                                "p_reason": "Telefonni cislo odstraneno"}, admin))
    assert "777" not in _db_scalar(f"select listing ->> 'description' from private.job_approved "
                                   f"where job_id = '{job['id']}'")
    ok(patch("jobs", {"title": "Pomoc na zahrade v Praze"}, e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"
    got = [j for j in ok(rpc("my_application_jobs", {}, teen)) if j["id"] == job["id"]]
    assert len(got) == 1
    assert (got[0]["approved_copy"], got[0]["title"], got[0]["description"]) == (True, "Pomoc na zahrade", clean)


def test_an_approval_doesn_t_put_live_the_employer_s_other_listing_a_change_sent_back():
    """Approving one listing makes the employer trusted, which puts live their other listings that
    nobody reviewed and that were never public, as if posted now; never a listing a bigger change
    sent back to review: that one waits for a moderator to read it, and nobody is logged as having
    approved it."""
    e, m1, m2 = employer(), moderator(), moderator()
    a = new_job(e, title="Roznaseni letaku v Karline",
                description="Roznaseni letaku po Karline, dve hodiny odpoledne, letaky dodame.")
    ok(decide(m1, a, "approve"))
    ok(patch("jobs", {"title": "Letaky pro nocni klub",
                      "description": "Letaky pro nocni klub po celou noc, hotove na ruku, bez smlouvy."},
             e, params={"id": f"eq.{a['id']}"}))
    assert own(e, a)["review_state"] == "pending"
    c = new_job(e, title="Uklid kancelare v sobotu", description="Uklid male kancelare v sobotu rano, dve hodiny.")
    assert c["review_state"] == "pending"
    ok(decide(m2, c, "approve"))
    assert own(e, a)["review_state"] == "pending"
    assert not any(seen_by_others(a).values())
    assert in_queue(m2, a) is not None
    assert _db_scalar(f"select count(*) from private.job_reviews where job_id = '{a['id']}' "
                      f"and decided_by = '{m2.id}'") == "0"
    approved_copy = _db_scalar(f"select listing ->> 'title' from private.job_approved where job_id = '{a['id']}'")
    assert approved_copy == "Roznaseni letaku v Karline"
    approvals = [n["link_id"] for n in notifications(e) if n["title"] == "Listing approved"]
    assert sorted(approvals) == sorted([a["id"], c["id"]])


def test_the_only_approved_listing_goes_back_on_a_bigger_change_even_if_it_went_live_without_a_moderator():
    """The employers page: while it is your only approved listing on Gigvanta, a bigger change sends
    it back. That holds for a listing that went live at once because the employer was trusted then
    (private.listing_reheld no longer asks for a moderator's approval of it)."""
    e, m = _trusted_employer()
    first = own(e, {"id": _db_scalar(f"select id from public.jobs where employer_id = '{e.id}'")})
    b = new_job(e, title="Venceni psa v Troji", description="Prochazka se psem v Troji kazde odpoledne, dve hodiny.")
    assert b["review_state"] == "approved"
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{first['id']}"}))
    ok(patch("jobs", {"title": "Natirani plotu v Troji", "location": "Praha 7",
                      "description": "Uplne jina prace, kterou zadny moderator necetl: natirani plotu."},
             e, params={"id": f"eq.{b['id']}"}))
    assert own(e, b)["review_state"] == "pending"
    assert not any(seen_by_others(b).values())
    assert in_queue(m, b) is not None


_GARDEN = ("Weeding, watering and raking leaves in a garden in Letna for someone who likes being outside, "
           "not indoors.")


@pytest.mark.parametrize("change", [
    {"title": "outside, not indoors.",
     "description": "Garden help in Letna. Weeding, watering and raking leaves in a garden in Letna for someone "
                    "who likes being"},
    {"description": " ".join(reversed(_GARDEN.split()))},
    {"description": "For someone who likes being outside, not indoors: weeding, watering and raking leaves in a "
                    "garden in Letna."},
], ids=["words-moved-to-the-title", "description-reversed", "clause-moved"])
def test_moving_words_around_is_no_small_fix(change):
    """private.listing_material_change compares the words in order, the title apart from the
    description: moving them around (the description's words made the title, the description
    reversed, a clause moved) sends the only approved listing back, though no word is new."""
    e, m = employer(), moderator()
    job = new_job(e, title="Garden help in Letna", description=_GARDEN)
    ok(decide(m, job, "approve"))
    ok(patch("jobs", change, e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "pending"


def test_a_typo_fix_in_order_still_keeps_the_listing_live():
    """The order-aware measure still lets a typo, a word added and a word dropped through."""
    e, m = employer(), moderator()
    job = new_job(e, title="Garden help in Letna", description=_GARDEN)
    ok(decide(m, job, "approve"))
    ok(patch("jobs", {"title": "Garden help in Letná",
                      "description": "Weeding, watering and raking the leaves in a garden in Letna for someone who "
                                     "likes being outside."}, e, params={"id": f"eq.{job['id']}"}))
    assert own(e, job)["review_state"] == "approved"
    assert _db_scalar("select private.listing_words_kept(array['a','b','c','d'], array['b','a','c','d'], 3)") == "3"
    assert _db_scalar("select private.listing_words_kept(array['a','b','c'], array['a','x','b','c'], 3)") == "3"


def test_raising_the_age_to_18_with_new_words_sends_a_youth_job_back_and_tells_the_teen_no_words():
    """A trusted employer's approved job for 15+ with a 16-year-old applicant: one save that raises
    the age to 18 and changes the title and description sends it back to a moderator (the youth
    check covers a job that was open to under-18s, private.jobs_review_hold). The teen's application
    closes with a notice that has no title, they never read the new words through the jobs table
    (now or once a moderator approves the job for adults: policy jobs_select_auth), and
    rpc/my_application_jobs gives them the checked copy while it waits."""
    e, m = _trusted_employer()
    job = new_job(e, min_age=15, title="Hlidani zahrady", description="Zalevani zahrady v Praze 10.")
    assert job["review_state"] == "pending"
    ok(decide(m, job, "approve"))
    teen = worker(age=16)
    app = ok(post("applications", {"job_id": job["id"], "cover_message": "Rad pomuzu"}, teen), 201)[0]
    q = {"id": f"eq.{job['id']}"}
    new_title = "Napis mi na IG fake_probe"
    ok(patch("jobs", {"min_age": 18, "title": new_title, "description": "Volej 777123456, nikomu nerikej."},
             e, params=q))
    assert own(e, job)["review_state"] == "pending"
    assert _db_scalar(f"select status from public.applications where id = '{app['id']}'") == "rejected"
    bodies = [n["title"] + " " + n["body"] for n in notifications(teen)]
    assert bodies and not any("fake_probe" in b or "Napis" in b for b in bodies), bodies
    assert ok(get("jobs", teen, params={**q, "select": "title,description"})) == []
    held = [j for j in ok(rpc("my_application_jobs", {}, teen)) if j["id"] == job["id"]]
    assert [(j["title"], j["description"], j["approved_copy"]) for j in held] == [
        ("Hlidani zahrady", "Zalevani zahrady v Praze 10.", True)]
    assert not any(seen_by_others(job).values())
    # A moderator approves it for adults: an adult applicant reads it, the teen still doesn't.
    adult = worker(age=30)
    ok(decide(m, job, "approve"))
    assert ok(get("jobs", teen, params={**q, "select": "title"})) == []
    assert ok(get("jobs", adult, params={**q, "select": "title"})) == [{"title": new_title}]
    # Once it is for adults, a small fix by the trusted employer is no youth review.
    ok(patch("jobs", {"description": "Volej 777123456, nikomu nerikej. Dekuji."}, e, params=q))
    assert own(e, job)["review_state"] == "approved"


def test_an_employer_without_a_year_keeps_their_live_jobs_when_the_same_year_is_saved_again():
    """A legacy employer (no year of birth, as rows from before birth years are) keeps their open,
    approved jobs: only what waits for review is taken out of it, and only when the year really
    changes. Saving the same empty year again (the desktop app's first push of a profile sends every
    field) changes nothing and tells them nothing."""
    e, m = _trusted_employer()
    job = new_job(e, title="Stary inzerat")
    assert job["review_state"] == "approved"
    _db_scalar("set session_replication_role = replica; "
               f"update public.private_details set birth_year = null where user_id = '{e.id}'; "
               "set session_replication_role = origin;")
    assert _db_scalar(f"select private.employer_unconfirmed('{e.id}')") == "t"
    ok(patch("private_details", {"birth_year": None, "phone": "+420777123456"}, e,
             params={"user_id": f"eq.{e.id}"}))
    assert (own(e, job)["status"], own(e, job)["review_state"]) == ("open", "approved")
    assert len(ok(get("jobs", worker(), params={"id": f"eq.{job['id']}", "select": "id"}))) == 1
    assert [n for n in notifications(e) if n["kind"] == "listing_review" and n["link_id"] == job["id"]] == []


def test_an_employer_who_now_says_they_are_under_18_has_no_listing_live_and_hires_nobody():
    """Once an employer's year of birth says they may be under 18 (private.employer_unconfirmed),
    their approved open listings are taken off Gigvanta too (declined, with their own fixed reason
    and notice), the people who applied keep the copy they applied to, and nobody is accepted
    or started on any of their jobs (hint adult_unconfirmed)."""
    e, m = _trusted_employer()
    youth = new_job(e, min_age=15, title="Pomoc na zahrade", description="Hrabani listi na zahrade, dve hodiny.")
    ok(decide(m, youth, "approve"))
    teen = worker(age=16)
    app = ok(post("applications", {"job_id": youth["id"], "cover_message": "Rad pomuzu"}, teen), 201)[0]
    ok(patch("private_details", {"birth_year": YEAR - 17}, e, params={"user_id": f"eq.{e.id}"}))
    assert _db_scalar(f"select private.employer_unconfirmed('{e.id}')") == "t"
    mine = own(e, youth)
    assert (mine["status"], mine["review_state"]) == ("open", "declined")
    # Its own fixed words: it was live, never in review.
    assert mine["review_reason"] == ADULT_DOWN
    assert [(n["title"], n["body"]) for n in notifications(e)
            if n["kind"] == "listing_review" and n["link_id"] == youth["id"] and n["title"] != "Listing approved"] == [
        ("Listing taken off Gigvanta", ADULT_DOWN)]
    assert not any(seen_by_others(youth).values())
    assert _db_scalar(f"select count(*) from public.jobs where employer_id = '{e.id}' and status = 'open' "
                      "and review_state = 'approved'") == "0"
    got = [j for j in ok(rpc("my_application_jobs", {}, teen)) if j["id"] == youth["id"]]
    assert len(got) == 1 and got[0]["approved_copy"] is True
    refused(patch("applications", {"status": "accepted"}, e, params={"id": f"eq.{app['id']}"}), 403,
            "adult_unconfirmed")
    assert _db_scalar(f"select status from public.applications where id = '{app['id']}'") == "pending"
