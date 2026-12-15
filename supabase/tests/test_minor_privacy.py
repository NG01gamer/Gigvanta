"""People under 18 stay off the public website, employers are adults, the
completed-jobs figure every viewer gets, and ID uploads closed on the server
(20261224100000_minor_privacy.sql).

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import uuid

import pytest

from test_backend import (YEAR, S, URL, ANON, signup, signup_raw, worker, employer, get, post, patch, ok, rpc,
                          new_job, apply, set_status, notifications, complete_application, start_chat, say, hint,
                          _svc, _db_scalar, _db_lock, open_verification_on_the_test_stack)

PRIVATE_TITLE = "Your profile is now private"
# As 20261228000100_profile_visibility.sql words it.
PRIVATE_BODY = ("Because your year of birth says you may be under 18, your profile is now private: signed-in "
                "members you have no contact with don't see it, others see only your first name and the first "
                "letter of your surname. People under 18 always have a private profile.")


def make_public(user):
    return ok(patch("profiles", {"private_profile": False}, user, params={"id": f"eq.{user.id}"}))[0]


def legacy_public(user):
    """A public profile of someone under 18 from before they were always
    private (20261228000100_profile_visibility.sql): written past the
    triggers, which refuse it now."""
    _db_scalar("set session_replication_role = replica; "
               "update public.profiles p set private_profile = false, "
               "display_name = private.format_display_name(d.full_name, false) "
               f"from public.private_details d where d.user_id = p.id and p.id = '{user.id}';")
    return profile_as(user, user)


def refused_public(user):
    r = patch("profiles", {"private_profile": False}, user, params={"id": f"eq.{user.id}"})
    assert r.status_code == 403 and hint(r) == "minor_private", r.text


def profile_as(user, who):
    rows = ok(get("profiles", user, params={"id": f"eq.{who.id}", "select": "display_name,private_profile"}))
    return rows[0] if rows else None


def privacy_notes(user):
    return [(n["kind"], n["title"], n["body"], n["link_id"]) for n in notifications(user)
            if n["kind"] == "profile_private"]


def operator_year(user, age):
    """An operator corrects the birth year (after a report), either way."""
    return ok(_svc("PATCH", "private_details", {"birth_year": YEAR - age - 1}, params={"user_id": f"eq.{user.id}"}))


def legacy_employer(name="Stara Firma"):
    """An employer from before sign-up asked employers for a birth year: none at all."""
    e = employer(name)
    _db_scalar(f"update public.private_details set birth_year = null where user_id = '{e.id}';"
               f"delete from private.birth_year_floor where user_id = '{e.id}';")
    return e


def anon_sees(user):
    return ok(get("profiles", params={"id": f"eq.{user.id}", "select": "id"})) != []


# ----------------------------------------------------------------------------
# 1. nobody under 18 on the public website
# ----------------------------------------------------------------------------

def test_a_new_worker_under_18_starts_private_and_an_adult_starts_private_too():
    # Every new worker starts private (20261228000100_profile_visibility.sql);
    # a stranger doesn't see someone under 18 at all.
    kid = signup("Ema Mladikova", "worker", 16, public=False)
    viewer = worker()
    assert profile_as(viewer, kid) is None
    assert profile_as(kid, kid) == {"display_name": "Ema M.", "private_profile": True}
    adult = signup("Petr Dospely", "worker", 18, public=False)
    assert profile_as(viewer, adult) == {"display_name": "Petr D.", "private_profile": True}
    # Starting private tells nobody anything: it was never public.
    assert privacy_notes(kid) == []


def test_signed_out_visitors_never_see_someone_under_18_even_with_a_public_profile():
    kid = signup("Ema Verejna", "worker", 16)
    assert legacy_public(kid)["display_name"] == "Ema Verejna"
    adult = worker(25, "Adam Verejny")
    emp = employer("Firma Recenze")

    kid_post = ok(post("posts", {"body": "Ahoj, hledam brigadu"}, kid), 201)[0]
    adult_post = ok(post("posts", {"body": "Dospely prispevek"}, adult), 201)[0]
    kid_comment = ok(post("post_comments", {"post_id": adult_post["id"], "body": "Komentar od mladsi"}, kid), 201)[0]
    adult_comment = ok(post("post_comments", {"post_id": kid_post["id"], "body": "Komentar od dospeleho"}, adult),
                       201)[0]
    ok(post("post_likes", {"post_id": adult_post["id"], "user_id": kid.id}, kid), 201)
    job, app = complete_application(emp, kid)
    ok(rpc("confirm_completed", {"p_application": app["id"]}, kid))   # an employer reviews confirmed work only
    ok(post("reviews", {"job_id": job["id"], "target_id": kid.id, "rating": 5, "comment": "Sikovna"}, emp), 201)
    ok(post("reviews", {"job_id": job["id"], "target_id": emp.id, "rating": 4, "comment": "Fajn"}, kid), 201)

    # Signed out: no profile, nothing written by them or about them.
    assert not anon_sees(kid)
    assert ok(get("profiles", params={"display_name": "eq.Ema Verejna"})) == []
    assert ok(get("public_feed", params={"author_id": f"eq.{kid.id}"})) == []
    assert ok(get("posts", params={"id": f"eq.{kid_post['id']}"})) == []
    assert ok(get("post_comments", params={"id": f"in.({kid_comment['id']},{adult_comment['id']})"})) == []
    assert ok(get("reviews", params={"target_id": f"eq.{kid.id}"})) == []
    assert ok(get("reviews", params={"reviewer_id": f"eq.{kid.id}"})) == []
    # Who liked a post isn't readable signed out at all; the counts stay.
    assert get("post_likes", params={"select": "user_id", "post_id": f"eq.{adult_post['id']}"}).status_code in (401, 403)
    feed = ok(get("public_feed", params={"id": f"eq.{adult_post['id']}"}))[0]
    assert feed["like_count"] == 1 and feed["comment_count"] == 0

    # The adult next to them is shown as before.
    assert anon_sees(adult) and anon_sees(emp)
    assert len(ok(get("public_feed", params={"id": f"eq.{adult_post['id']}"}))) == 1

    # Signed in: the posts are there with their author line, but the profile
    # of someone under 18 is only for people with something to do with them
    # (20261228000100_profile_visibility.sql).
    viewer = worker()
    assert profile_as(viewer, kid) is None
    assert profile_as(emp, kid) == {"display_name": "Ema Verejna", "private_profile": False}
    assert len(ok(get("public_feed", viewer, params={"author_id": f"eq.{kid.id}"}))) == 1
    # Reviews about or by them too (20261228000500_visibility_followups.sql);
    # the employer they worked for still reads both.
    assert ok(get("reviews", viewer, params={"target_id": f"eq.{kid.id}"})) == []
    assert ok(get("reviews", viewer, params={"reviewer_id": f"eq.{kid.id}"})) == []
    assert len(ok(get("reviews", emp, params={"target_id": f"eq.{kid.id}"}))) == 1
    assert len(ok(get("reviews", emp, params={"reviewer_id": f"eq.{kid.id}"}))) == 1


def test_an_employer_whose_year_says_under_18_is_off_the_website_with_their_jobs():
    emp = employer("Mlada Firma")
    job = new_job(emp)
    assert anon_sees(emp)
    assert len(ok(get("public_jobs", params={"id": f"eq.{job['id']}"}))) == 1
    operator_year(emp, 16)
    assert not anon_sees(emp)
    assert ok(get("public_jobs", params={"id": f"eq.{job['id']}"})) == []
    assert ok(get("jobs", params={"id": f"eq.{job['id']}"})) == []
    # Signed in, nobody else finds it either: the live listing of an employer
    # whose year says they may be under 18 is taken off Gigvanta, with its own
    # fixed words (private.withdraw_unconfirmed_listings,
    # 20261229000600_review_followups.sql), and public_jobs leaves it out with
    # the profile (20261228000100_profile_visibility.sql).
    assert ok(get("jobs", worker(), params={"id": f"eq.{job['id']}"})) == []
    assert ok(get("public_jobs", worker(), params={"id": f"eq.{job['id']}"})) == []
    mine = ok(get("jobs", emp, params={"id": f"eq.{job['id']}", "select": "status,review_state,review_reason"}))[0]
    assert mine == {"status": "open", "review_state": "declined",
                    "review_reason": "Employers on Gigvanta must be 18 or over, so this listing was taken off Gigvanta."}
    # Private profile is a worker's switch: an employer's isn't touched and
    # nothing is said about one (they have no way to switch it back).
    assert profile_as(emp, emp) == {"display_name": "Mlada Firma", "private_profile": False}
    assert privacy_notes(emp) == []


def test_turning_18_keeps_the_profile_private():
    # Private until they make it public themselves
    # (20261228000100_profile_visibility.sql).
    w = worker(17, "Tereza Skoro")
    refused_public(w)
    assert not anon_sees(w)
    operator_year(w, 18)
    assert not anon_sees(w)
    assert profile_as(w, w)["private_profile"] is True
    make_public(w)
    assert anon_sees(w)


def test_the_check_is_not_reachable_through_the_api():
    w = worker(16)
    for fn in ("shown_to_anon", "possibly_minor", "may_be_minor"):
        assert rpc(fn, {"p_user": w.id}).status_code in (401, 403, 404)
        assert rpc(fn, {"p_user": w.id}, worker()).status_code in (401, 403, 404)
    assert _db_scalar("select has_function_privilege('anon', 'private.shown_to_anon(uuid)', 'execute')") == "t"
    for fn in ("private.possibly_minor(uuid)", "private.may_be_minor(uuid)", "private.is_minor(uuid)"):
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f", (fn, role)
    conf = _db_scalar("select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                      "from pg_proc where oid = 'private.shown_to_anon(uuid)'::regprocedure")
    assert conf == 'true search_path=""', conf
    # GraphQL (pg_graphql) reflects the schemas on the API's search path, which
    # schema private is never on: the check isn't a GraphQL query either.
    if _db_scalar("select count(*) from pg_extension where extname = 'pg_graphql'") == "1":
        fields = _db_scalar("begin; set local role anon; set local search_path = public, extensions; "
                            "select graphql.resolve($q$ { __schema { queryType { fields { name } } } } $q$)::text; "
                            "commit;")
        assert "profilesCollection" in fields and "shown_to_anon" not in fields, fields


def test_signed_out_runs_nothing_else_in_the_private_schema():
    """The anon policy on profiles calls private.shown_to_anon, so anon has
    USAGE on schema private: that one function, and no table, is all it opens."""
    fns = _db_scalar("select coalesce(string_agg(p.oid::regprocedure::text, ',' order by p.oid::regprocedure::text), '') from pg_proc p "
                     "join pg_namespace n on n.oid = p.pronamespace "
                     "where n.nspname = 'private' and has_function_privilege('anon', p.oid, 'execute')")
    # And the feed's author line (20261228000100_profile_visibility.sql):
    # a name and a colour, nothing else; and an employer's rating on
    # public_jobs (20261228000600_abuse_followups.sql): two numbers.
    assert fns == "private.feed_author(uuid),private.review_stats(uuid),private.shown_to_anon(uuid)", fns
    assert _db_scalar("select pg_get_function_result('private.feed_author(uuid)'::regprocedure)") == \
        "TABLE(name text, avatar_color text)"
    assert _db_scalar("select pg_get_function_result('private.review_stats(uuid)'::regprocedure)") == \
        "TABLE(avg_rating numeric, review_count integer)"
    tables = _db_scalar("select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace "
                        "where n.nspname = 'private' and c.relkind in ('r', 'v', 'm', 'S', 'p') "
                        "and (has_table_privilege('anon', c.oid, 'select') or has_table_privilege('anon', c.oid, 'insert') "
                        "or has_table_privilege('anon', c.oid, 'update') or has_table_privilege('anon', c.oid, 'delete'))")
    assert tables == "0", tables
    # And what it answers is only whether the website shows the person: no year, no age.
    assert _db_scalar("select pg_get_function_result('private.shown_to_anon(uuid)'::regprocedure)") == "boolean"


def test_running_the_migration_again_changes_nothing():
    kid = worker(16, "Opakovana Migrace")
    legacy = legacy_employer("Firma Znovu")
    was_open = _db_scalar("select private.verification_open()")
    # Public young profiles other tests wrote past the triggers (legacy_public)
    # are made private by the later file the rerun applies again: do that first.
    from email_kit import _pipe, MIGRATIONS
    import os
    assert _pipe(os.path.join(MIGRATIONS, "20261228000100_profile_visibility.sql")).returncode == 0
    before = int(_db_scalar("select count(*) from public.notifications where kind = 'profile_private'"))
    out = _pipe_migration()
    assert out.returncode == 0, out.stderr
    assert profile_as(kid, kid) == {"display_name": "Opakovana M.", "private_profile": True}
    assert privacy_notes(kid) == []
    assert int(_db_scalar("select count(*) from public.notifications where kind = 'profile_private'")) == before
    assert _db_scalar("select private.verification_open()") == was_open
    assert not anon_sees(kid)
    # The employer from before is still asked to confirm, with the account as it was.
    assert ok(get("private_details", legacy))[0]["birth_year"] is None
    r = post("jobs", {**_job(), "status": "open"}, legacy)
    assert r.status_code == 403 and hint(r) == "adult_unconfirmed", r.text


def _pipe_migration():
    """The file once more, then the files after it, so the functions a later
    file redefines (private.contact_refusal: 20261227000000_safety_highs.sql)
    keep their newest bodies for the tests that follow."""
    from email_kit import _pipe, reapply_later, MIGRATIONS
    import os
    path = os.path.join(MIGRATIONS, "20261224100000_minor_privacy.sql")
    out = _pipe(path)
    if out.returncode == 0:
        reapply_later(path)
    return out


# ----------------------------------------------------------------------------
# 2. a year that makes someone possibly under 18 makes the profile private
# ----------------------------------------------------------------------------

def test_a_correction_to_under_18_makes_the_profile_private_and_says_so():
    w = worker(20, "Lucie Opravena")
    viewer = worker()
    assert profile_as(viewer, w)["private_profile"] is False
    operator_year(w, 16)
    assert profile_as(viewer, w) is None
    assert profile_as(w, w) == {"display_name": "Lucie O.", "private_profile": True}
    assert privacy_notes(w) == [("profile_private", PRIVATE_TITLE, PRIVATE_BODY, None)]
    # An in-app notice only: never emailed.
    assert _db_scalar(f"select private.email_group('profile_private', '{PRIVATE_TITLE}') is null") == "t"
    # It stays private (20261228000100_profile_visibility.sql), and a later
    # correction says nothing again.
    refused_public(w)
    operator_year(w, 15)
    assert profile_as(w, w)["private_profile"] is True
    assert len(privacy_notes(w)) == 1
    assert not anon_sees(w)


def test_the_worker_s_own_later_year_does_the_same():
    w = worker(19, "Karel Vlastni")
    ok(patch("private_details", {"birth_year": YEAR - 18}, w, params={"user_id": f"eq.{w.id}"}))   # 17
    assert profile_as(w, w)["private_profile"] is True
    assert [n[1] for n in privacy_notes(w)] == [PRIVATE_TITLE]


def test_a_profile_already_private_gets_no_notice():
    w = worker(20)
    ok(patch("profiles", {"private_profile": True}, w, params={"id": f"eq.{w.id}"}))
    operator_year(w, 16)
    assert privacy_notes(w) == []


def test_an_earlier_year_changes_nothing():
    w = worker(16)
    operator_year(w, 20)
    assert profile_as(worker(), w)["private_profile"] is True
    assert privacy_notes(w) == []


def test_the_catch_up_switches_each_public_profile_under_18_once():
    kid = worker(16, "Jana Zpetne")
    legacy_public(kid)
    # As it was before this migration: someone under 18 with a public profile
    # the catch-up hasn't looked at yet.
    _db_scalar(f"delete from private.minor_privacy_applied where user_id = '{kid.id}'")
    adult = worker(30)
    young_employer = employer("Mlady Podnik")
    operator_year(young_employer, 16)
    _db_scalar(f"delete from private.minor_privacy_applied where user_id = '{young_employer.id}'")
    assert int(_db_scalar("select private.minor_privacy_catch_up()")) >= 1
    assert profile_as(kid, kid)["private_profile"] is True
    assert profile_as(young_employer, young_employer)["private_profile"] is False     # workers only
    assert privacy_notes(young_employer) == []
    assert privacy_notes(kid) == [("profile_private", PRIVATE_TITLE, PRIVATE_BODY, None)]
    assert profile_as(worker(), adult)["private_profile"] is False
    assert privacy_notes(adult) == []
    # It can't be made public again (20261228000100_profile_visibility.sql),
    # and the catch-up says nothing twice.
    refused_public(kid)
    _db_scalar("select private.minor_privacy_catch_up()")
    assert profile_as(kid, kid)["private_profile"] is True
    assert len(privacy_notes(kid)) == 1


# ----------------------------------------------------------------------------
# 3. employers are 18 or over
# ----------------------------------------------------------------------------

def test_employers_sign_up_only_with_a_year_that_says_18_or_over():
    for by in (None, YEAR - 18, YEAR - 10, YEAR):   # none, 17, 9, 0
        _, _, r = signup_raw("Mlady Zamestnavatel", "employer", by)
        assert r.status_code >= 400, (by, r.text)
    assert _db_scalar("select count(*) from public.profiles p join public.private_details d on d.user_id = p.id "
                      "where d.full_name = 'Mlady Zamestnavatel'") == "0"
    _, data, r = signup_raw("Dospely Zamestnavatel", "employer", YEAR - 19)   # 18
    assert r.status_code == 200, r.text
    uid = r.json()["user"]["id"]
    assert _db_scalar(f"select birth_year from public.private_details where user_id = '{uid}'") == str(YEAR - 19)
    assert _db_scalar(f"select private_profile from public.profiles where id = '{uid}'") == "f"


def test_an_employer_without_a_year_publishes_nothing_until_confirmed():
    e = legacy_employer()
    r = post("jobs", {**_job(), "status": "open"}, e)
    assert r.status_code == 403 and hint(r) == "adult_unconfirmed", r.text
    draft = ok(post("jobs", {**_job(), "status": "draft"}, e), 201)[0]
    r = patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"})
    assert r.status_code == 403 and hint(r) == "adult_unconfirmed", r.text
    # A draft can still be edited.
    assert ok(patch("jobs", {"title": "Novy nazev"}, e, params={"id": f"eq.{draft['id']}"}))[0]["title"] == "Novy nazev"

    assert ok(rpc("confirm_birth_year", {"p_birth_year": YEAR - 31}, e)) == "confirmed"
    assert ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))[0]["status"] == "open"
    assert ok(get("private_details", e))[0]["birth_year"] == YEAR - 31


def test_an_employer_without_a_year_keeps_their_jobs_open_but_reopens_none():
    e = employer("Firma Pred")
    job = new_job(e, title="Stary inzerat")
    closed = new_job(e, title="Zavreny inzerat")
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{closed['id']}"}))
    _db_scalar(f"update public.private_details set birth_year = null where user_id = '{e.id}';"
               f"delete from private.birth_year_floor where user_id = '{e.id}';")
    # The open job stays open and can be edited; workers still apply.
    assert ok(patch("jobs", {"description": "Upraveno"}, e, params={"id": f"eq.{job['id']}"}))[0]["status"] == "open"
    ok(apply(worker(), job), 201)
    r = patch("jobs", {"status": "open"}, e, params={"id": f"eq.{closed['id']}"})
    assert r.status_code == 403 and hint(r) == "adult_unconfirmed", r.text


def test_an_employer_without_a_year_starts_no_chat_with_anyone_under_18():
    e = employer("Stara Firma")
    job = new_job(e)                                  # posted before
    _db_scalar(f"update public.private_details set birth_year = null where user_id = '{e.id}';"
               f"delete from private.birth_year_floor where user_id = '{e.id}';")
    kid, adult = worker(16), worker(25)
    ok(apply(kid, job), 201)
    # Even someone under 18 who applied: confirm first.
    r = start_chat(e, kid, job)
    assert r.status_code == 403 and hint(r) == "adult_unconfirmed", r.text
    assert ok(rpc("contact_check", {"p_other": kid.id}, e)) == {"refusal": "adult_unconfirmed"}
    # Someone under 18 who didn't apply isn't visible to them at all
    # (20261228000200_teen_friction.sql).
    r = start_chat(e, worker(15))
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    # Adults as before.
    ok(start_chat(e, adult), 201)
    assert ok(rpc("contact_check", {"p_other": adult.id}, e)) == {"refusal": None}
    # A young person may still write first, and then the employer answers.
    writer = worker(16)
    conv = ok(start_chat(writer, e), 201)[0]
    ok(say(writer, conv, "Dobry den"), 201)
    ok(say(e, conv, "Dobry den"), 201)

    # Confirmed, the usual rules: the young person applied, so a chat about the job opens.
    ok(rpc("confirm_birth_year", {"p_birth_year": YEAR - 40}, e))
    assert ok(rpc("contact_check", {"p_other": kid.id}, e)) == {"refusal": None}
    ok(start_chat(e, kid, job), 201)
    r = start_chat(e, worker(15))
    assert r.status_code == 403 and hint(r) == "unavailable", r.text


def test_confirming_the_year_is_once_and_only_18_or_over():
    e = legacy_employer()
    r = rpc("confirm_birth_year", {"p_birth_year": YEAR - 18}, e)        # 17
    assert r.status_code == 403 and hint(r) == "employer_under_18", r.text
    for bad in (YEAR + 1, 1899, None):
        r = rpc("confirm_birth_year", {"p_birth_year": bad}, e)
        assert r.status_code == 400 and hint(r) == "bad_year", (bad, r.text)
    assert ok(get("private_details", e))[0]["birth_year"] is None
    assert ok(rpc("confirm_birth_year", {"p_birth_year": YEAR - 19}, e)) == "confirmed"   # 18
    r = rpc("confirm_birth_year", {"p_birth_year": YEAR - 50}, e)
    assert r.status_code == 403 and hint(r) == "birth_year_set", r.text
    assert ok(get("private_details", e))[0]["birth_year"] == YEAR - 19

    r = rpc("confirm_birth_year", {"p_birth_year": YEAR - 30}, worker())
    assert r.status_code == 403 and hint(r) == "not_employer", r.text
    r = rpc("confirm_birth_year", {"p_birth_year": YEAR - 30}, employer())
    assert r.status_code == 403 and hint(r) == "birth_year_set", r.text
    assert rpc("confirm_birth_year", {"p_birth_year": YEAR - 30}).status_code in (401, 403)
    conf = _db_scalar("select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                      "from pg_proc where oid = 'public.confirm_birth_year(int)'::regprocedure")
    assert conf == 'true search_path=""', conf


def test_a_year_once_given_under_18_still_counts_when_confirming():
    """An operator cleared the year of an account that once gave one under
    18: the oldest year given still counts, so no new year makes it adult."""
    e = employer()
    operator_year(e, 16)
    ok(_svc("PATCH", "private_details", {"birth_year": None}, params={"user_id": f"eq.{e.id}"}))
    r = rpc("confirm_birth_year", {"p_birth_year": YEAR - 40}, e)
    assert r.status_code == 403 and hint(r) == "employer_under_18", r.text
    # One whose earlier year said adult may give it again.
    a = employer()
    ok(_svc("PATCH", "private_details", {"birth_year": None}, params={"user_id": f"eq.{a.id}"}))
    r = post("jobs", {**_job(), "status": "open"}, a)
    assert r.status_code == 403 and hint(r) == "adult_unconfirmed", r.text
    assert ok(rpc("confirm_birth_year", {"p_birth_year": YEAR - 35}, a)) == "confirmed"
    ok(post("jobs", {**_job(), "status": "open"}, a), 201)


def test_an_employer_gives_a_missing_year_only_through_the_confirmation():
    """Writing private_details directly would skip confirm_birth_year's checks."""
    e = legacy_employer()
    for year in (YEAR - 40, YEAR - 10):
        r = patch("private_details", {"birth_year": year}, e, params={"user_id": f"eq.{e.id}"})
        assert r.status_code == 403 and hint(r) == "adult_unconfirmed", (year, r.text)
    assert ok(get("private_details", e))[0]["birth_year"] is None
    # The other details still change.
    assert ok(patch("private_details", {"phone": "+420 777 123 456"}, e,
                    params={"user_id": f"eq.{e.id}"}))[0]["phone"] == "+420 777 123 456"
    # Confirmed, the usual rule: a later year only, never an earlier one.
    ok(rpc("confirm_birth_year", {"p_birth_year": YEAR - 40}, e))
    r = patch("private_details", {"birth_year": YEAR - 50}, e, params={"user_id": f"eq.{e.id}"})
    assert r.status_code == 403, r.text
    assert ok(get("private_details", e))[0]["birth_year"] == YEAR - 40
    # An operator may still correct it either way.
    operator_year(e, 50)
    assert ok(get("private_details", e))[0]["birth_year"] == YEAR - 51
    # Workers are untouched: they always had a year, and may give a later one.
    w = worker(30)
    ok(patch("private_details", {"birth_year": YEAR - 25}, w, params={"user_id": f"eq.{w.id}"}))


def test_an_employer_whose_year_says_under_18_publishes_nothing():
    e = employer()
    operator_year(e, 17)
    r = post("jobs", {**_job(), "status": "open"}, e)
    assert r.status_code == 403 and hint(r) == "adult_unconfirmed", r.text


def _job(**fields):
    return {"title": f"Pomoc {uuid.uuid4().hex[:6]}", "description": "Pomoc se zahradou", "category": "Gardening",
            "location": "Praha 4", "payment_type": "hourly", "payment": 150, "duration": "2 h", "min_age": 15,
            **fields}


# ----------------------------------------------------------------------------
# 4. the completed jobs on a profile, the same for every viewer
# ----------------------------------------------------------------------------

def completed(who, viewer=None):
    return ok(rpc("profile_completed_jobs", {"p_user": who.id}, viewer))


def test_every_viewer_gets_the_same_count_of_completed_jobs():
    w, e = worker(25, "Pilny Pracant"), employer("Firma Hotovo")
    for _ in range(2):
        complete_application(e, w)
    stranger = worker()
    # Under row-level security a stranger reads none of these applications ...
    assert ok(get("applications", stranger, params={"worker_id": f"eq.{w.id}", "status": "eq.completed"})) == []
    # ... but the count is the server's.
    assert completed(w, stranger) == 2 and completed(e, stranger) == 2
    assert completed(w, w) == 2 and completed(e, e) == 2
    assert completed(w) == 2 and completed(e) == 2            # signed out: a public adult
    # Only the number: no rows, no names.
    r = rpc("profile_completed_jobs", {"p_user": w.id}, stranger)
    assert r.json() == 2


def test_signed_out_gets_no_count_for_a_private_profile_or_someone_under_18():
    kid, private = worker(16), worker(30)
    ok(patch("profiles", {"private_profile": True}, private, params={"id": f"eq.{private.id}"}))
    legacy_public(kid)
    assert completed(kid) is None and completed(private) is None
    # Signed in: nothing either about someone under 18 the caller can't see
    # (20261228000100_profile_visibility.sql), but their own and a related
    # caller's number.
    assert completed(kid, worker()) is None and completed(private, worker()) == 0
    assert completed(kid, kid) == 0
    assert completed(type("U", (), {"id": str(uuid.uuid4())})(), worker()) is None
    conf = _db_scalar("select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                      "from pg_proc where oid = 'public.profile_completed_jobs(uuid)'::regprocedure")
    assert conf == 'true search_path=""', conf


# ----------------------------------------------------------------------------
# 5. ID uploads and requests closed on the server until the owner opens them
# ----------------------------------------------------------------------------

JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 64


@pytest.fixture
def verification_closed():
    """Closes verification for one test and opens it again afterwards (the
    tests open it; see conftest.py). Other runs' verification tests wait."""
    with _db_lock("gigvanta tests: id-document clean-up", shared=False):
        _db_scalar("select public.set_verification_open(false)")
        try:
            yield
        finally:
            open_verification_on_the_test_stack()


def test_closed_verification_refuses_requests_and_uploads(verification_closed):
    e = employer("Zavrena Firma")
    r = rpc("request_verification", {"p_kind": "company", "p_company_name": "Firma s.r.o.", "p_ico": "25596641"}, e)
    assert r.status_code == 403 and hint(r) == "verification_closed", r.text
    r = S.post(f"{URL}/storage/v1/object/id-documents/{e.id}/document-{uuid.uuid4().hex}.jpg",
               headers={"apikey": ANON, "Authorization": f"Bearer {e.token}", "Content-Type": "image/jpeg"},
               data=JPEG)
    assert r.status_code in (400, 403), r.text
    assert _db_scalar(f"select count(*) from storage.objects where bucket_id = 'id-documents' "
                      f"and name like '{e.id}/%'") == "0"
    assert _db_scalar(f"select private.id_upload_refusal('{e.id}', null)") == "uploads_closed"


def test_the_switch_is_for_the_service_key_only():
    for user in (None, worker(), employer()):
        assert rpc("set_verification_open", {"p_open": True}, user).status_code in (401, 403, 404)
    h = {"apikey": _service_key(), "Authorization": f"Bearer {_service_key()}", "Content-Type": "application/json"}
    # Opening is refused while the test stack lacks the Vault secrets
    # (20261229000300_verification_ready.sql; test_verification_ready.py);
    # the service key reaches the switch either way.
    r = S.post(f"{URL}/rest/v1/rpc/set_verification_open", headers=h, json={"p_open": True})
    assert (r.status_code == 200 and r.json() is True) or hint(r) == "verification_not_ready", r.text
    assert _db_scalar("select private.verification_open()") == "t"


def _service_key():
    from test_backend import SERVICE
    return SERVICE


def test_open_verification_takes_requests():
    e = employer("Otevrena Firma")
    r = rpc("request_verification", {"p_kind": "company", "p_company_name": "Firma s.r.o.", "p_ico": "25596641"}, e)
    assert r.status_code == 200 and r.json() == "pending", r.text
