"""Who sees a profile, the feed's author line, new workers private, minors
never public, and a restricted account's profile text
(20261228000100_profile_visibility.sql).

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import os
import re
import subprocess

from test_backend import (YEAR, signup, worker, employer, get, post, patch, ok, rpc, new_job, apply,
                          complete_application, start_chat, say, notifications, _svc, _db_scalar)

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
MIGRATION = "supabase/migrations/20261228000100_profile_visibility.sql"
DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

PRIVATE_BODY = ("Because your year of birth says you may be under 18, your profile is now private: signed-in "
                "members you have no contact with don't see it, others see only your first name and the first "
                "letter of your surname. People under 18 always have a private profile.")
LOCKED = ("A Gigvanta moderator limited this account, so its profile text, location, skills and experience are "
          "hidden and can't be changed until the limit is lifted.")
HELD_BODY = ("While your account is limited, your profile text, location, skills and experience are hidden and "
             "can't be changed. They come back when the limit is lifted.")
TEXT = {"bio": "Pomuzu se zahradou", "location": "Praha 4", "skills": "sekani travy", "experience": "3 roky"}


def apply_again():
    with open(os.path.join(ROOT, MIGRATION)) as f:
        r = subprocess.run(["docker", "exec", "-i", DB_CONTAINER, "psql", "-U", "postgres", "-d", "postgres",
                            "-v", "ON_ERROR_STOP=1", "-q"], stdin=f, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    # The later files once more, so what they redefine (private.related_to:
    # 20261228000500_visibility_followups.sql) is as the stack has it again.
    from email_kit import reapply_later
    reapply_later(os.path.join(ROOT, MIGRATION))
    return r.stderr


def sees(viewer, who):
    rows = ok(get("profiles", viewer, params={"id": f"eq.{who.id}", "select": "id,display_name,private_profile"}))
    return rows[0] if rows else None


def kid(name="Ema Mladikova", age=16):
    return signup(name, "worker", age, public=False)


def make_admin(user):
    ok(_svc("POST", "admins", {"user_id": user.id, "note": "test admin"}), 201)
    return user


def make_moderator(user):
    ok(_svc("POST", "moderators", {"user_id": user.id, "note": "test moderator"}), 201)
    return user


# ----------------------------------------------------------------------------
# who sees whom
# ----------------------------------------------------------------------------

def test_a_stranger_never_finds_someone_under_18():
    k = kid()
    stranger = worker()
    assert sees(stranger, k) is None
    rows = ok(get("profiles", stranger, params={"role": "eq.worker", "private_profile": "eq.true", "select": "id",
                                                "order": "created_at.desc", "limit": "500"}))
    assert k.id not in {r["id"] for r in rows}
    # They still see themselves, and adults see each other.
    assert sees(k, k)["display_name"] == "Ema M."
    assert sees(stranger, worker()) is not None


def test_a_post_and_comment_stay_readable_without_the_profile():
    k = kid("Ema Pisici")
    adult = worker(25, "Adam Verejny")
    kid_post = ok(post("posts", {"body": "Hledam brigadu"}, k), 201)[0]
    adult_post = ok(post("posts", {"body": "Dospely prispevek"}, adult), 201)[0]
    kid_comment = ok(post("post_comments", {"post_id": adult_post["id"], "body": "Komentar od mladsi"}, k), 201)[0]
    stranger = worker()
    feed = ok(get("public_feed", stranger, params={"id": f"eq.{kid_post['id']}"}))
    assert len(feed) == 1
    assert feed[0]["author_name"] == "Ema P." and feed[0]["author_avatar_color"]
    assert feed[0]["author_id"] == k.id
    rows = ok(get("post_comments", stranger, params={"id": f"eq.{kid_comment['id']}",
                                                     "select": "*,profiles(display_name)"}))
    assert len(rows) == 1 and rows[0]["profiles"] is None, rows
    assert sees(stranger, k) is None
    # The feed of an adult's post still counts the young person's comment.
    assert ok(get("public_feed", stranger, params={"id": f"eq.{adult_post['id']}"}))[0]["comment_count"] == 1


def test_signed_out_visitors_see_no_one_under_18_and_none_of_their_posts():
    k = kid("Ema Anonymni")
    p = ok(post("posts", {"body": "Ahoj vsem"}, k), 201)[0]
    assert ok(get("profiles", params={"id": f"eq.{k.id}"})) == []
    assert ok(get("public_feed", params={"id": f"eq.{p['id']}"})) == []
    assert ok(get("posts", params={"id": f"eq.{p['id']}"})) == []


def test_people_with_something_to_do_with_them_see_the_profile():
    k = kid("Ema Vztahova")
    # The employer the young person applied to.
    emp = employer()
    ok(apply(k, new_job(emp)), 201)
    assert sees(emp, k)["display_name"] == "Ema V."
    # A chat partner (the young person wrote first).
    partner = worker(30)
    assert sees(partner, k) is None
    conv = ok(start_chat(k, partner), 201)[0]
    # The chat relates them once the young person has written in it
    # (20261228000500_visibility_followups.sql).
    assert sees(partner, k) is None
    ok(say(k, conv, "Dobry den"), 201)
    assert sees(partner, k) is not None
    # The reviewer and the one reviewed, after the work.
    emp2 = employer("Firma Hodnotici")
    job, app = complete_application(emp2, k)
    ok(rpc("confirm_completed", {"p_application": app["id"]}, k))
    ok(post("reviews", {"job_id": job["id"], "target_id": k.id, "rating": 5, "comment": "Dobre"}, emp2), 201)
    assert sees(emp2, k) is not None
    # A review alone relates the two (the check, apart from the application).
    a, b = worker(30), kid("Ema Recenze")
    assert _db_scalar(f"select private.related_to('{a.id}', '{b.id}')") == "f"
    _db_scalar("set session_replication_role = replica; "
               f"insert into public.reviews (job_id, reviewer_id, target_id, rating) "
               f"values ('{job['id']}', '{b.id}', '{a.id}', 4);")
    try:
        assert _db_scalar(f"select private.related_to('{a.id}', '{b.id}')") == "t"
        assert _db_scalar(f"select private.related_to('{b.id}', '{a.id}')") == "t"
        assert sees(a, b) is not None
    finally:
        _db_scalar("set session_replication_role = replica; "
                   f"delete from public.reviews where reviewer_id = '{b.id}' and target_id = '{a.id}';")
    assert sees(a, b) is None
    # Posts and comments make no relationship.
    other = worker(30)
    p = ok(post("posts", {"body": "Kdo pomuze?"}, other), 201)[0]
    ok(post("post_comments", {"post_id": p["id"], "body": "Ja"}, b), 201)
    assert sees(other, b) is None


def test_moderators_and_admins_see_everyone():
    k = kid("Ema Moderovana")
    m = make_moderator(worker(30))
    a = make_admin(worker(30))
    assert sees(m, k)["display_name"] == "Ema M."
    assert sees(a, k)["display_name"] == "Ema M."


# ----------------------------------------------------------------------------
# private by default, never public under 18
# ----------------------------------------------------------------------------

def test_new_workers_start_private_and_employers_as_before():
    adult = signup("Petr Dospely", "worker", 25, public=False)
    young = kid("Jana Mlada")
    viewer = worker()
    assert sees(viewer, adult) == {"id": adult.id, "display_name": "Petr D.", "private_profile": True}
    assert sees(young, young) == {"id": young.id, "display_name": "Jana M.", "private_profile": True}
    emp = employer("Firma Verejna")
    assert sees(viewer, emp)["private_profile"] is False
    # An adult may make it public; nothing is said about starting private.
    r = ok(patch("profiles", {"private_profile": False}, adult, params={"id": f"eq.{adult.id}"}))
    assert r[0]["display_name"] == "Petr Dospely"
    assert [n for n in notifications(young) if n["kind"] == "profile_private"] == []


def test_someone_under_18_cannot_make_the_profile_public():
    k = kid()
    r = patch("profiles", {"private_profile": False}, k, params={"id": f"eq.{k.id}"})
    assert r.status_code == 403, r.text
    assert r.json()["hint"] == "minor_private"
    assert r.json()["message"] == "People under 18 always have a private profile on Gigvanta."
    # Not with the service key either.
    r = _svc("PATCH", "profiles", {"private_profile": False}, params={"id": f"eq.{k.id}"})
    assert r.status_code == 403 and r.json()["hint"] == "minor_private", r.text
    # Other changes still go through.
    ok(patch("profiles", {"bio": "Rada pomuzu"}, k, params={"id": f"eq.{k.id}"}))


def test_a_year_that_says_under_18_makes_any_profile_private_and_says_so():
    adult = worker(30, "Adam Opraveny")
    assert sees(adult, adult)["private_profile"] is False
    ok(_svc("PATCH", "private_details", {"birth_year": YEAR - 16 - 1}, params={"user_id": f"eq.{adult.id}"}))
    assert sees(adult, adult)["private_profile"] is True
    notes = [(n["title"], n["body"]) for n in notifications(adult) if n["kind"] == "profile_private"]
    assert notes == [("Your profile is now private", PRIVATE_BODY)]


def test_the_migration_applies_again_keeps_adults_choice_and_catches_a_public_minor():
    adult = worker(30, "Adam Volici")          # made public
    shy = signup("Bara Ticha", "worker", 30, public=False)
    k = kid("Ema Stara")
    # A young person's public profile from before (written past the triggers).
    _db_scalar("set session_replication_role = replica; "
               f"update public.profiles set private_profile = false, display_name = 'Ema Stara' where id = '{k.id}';")
    out = apply_again()
    assert re.search(r"profiles made private \(may be under 18\): [1-9]", out), out
    assert sees(adult, adult)["private_profile"] is False
    assert sees(shy, shy)["private_profile"] is True
    assert sees(k, k) == {"id": k.id, "display_name": "Ema S.", "private_profile": True}
    assert [n["body"] for n in notifications(k) if n["kind"] == "profile_private"] == [PRIVATE_BODY]
    assert "profiles made private (may be under 18): 0" in apply_again()


# ----------------------------------------------------------------------------
# a restricted account's profile text
# ----------------------------------------------------------------------------

def text_of(viewer, who):
    rows = ok(get("profiles", viewer, params={"id": f"eq.{who.id}", "select": "bio,location,skills,experience"}))
    return rows[0] if rows else None


def blank():
    return {k: "" for k in TEXT}


def test_a_restricted_accounts_profile_text_is_hidden_locked_and_given_back():
    rogue = worker(35, "Roman Nahlaseny")
    ok(patch("profiles", TEXT, rogue, params={"id": f"eq.{rogue.id}"}))
    a = make_admin(worker(30))
    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": True, "p_reason": "Hlaseni"}, a)) is True
    for viewer in (rogue, worker(), a, None):
        assert text_of(viewer, rogue) == blank(), viewer
    r = patch("profiles", {"bio": "Novy text"}, rogue, params={"id": f"eq.{rogue.id}"})
    assert r.status_code == 403 and r.json()["hint"] == "profile_text_locked", r.text
    assert r.json()["message"] == LOCKED
    # The same empty text sent back (an app syncing its row) goes through.
    ok(patch("profiles", {**blank(), "private_profile": True}, rogue, params={"id": f"eq.{rogue.id}"}))
    held = ok(rpc("export_my_data", {}, rogue))["profile_text_held"]
    assert {k: held[k] for k in TEXT} == TEXT and held["held_at"]
    # Restricting again keeps the first held text.
    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": True, "p_reason": None}, a)) is True
    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": False, "p_reason": "Ok"}, a)) is False
    assert text_of(worker(), rogue) == TEXT
    assert ok(rpc("export_my_data", {}, rogue))["profile_text_held"] is None
    ok(patch("profiles", {"bio": "Uz zase muzu"}, rogue, params={"id": f"eq.{rogue.id}"}))


def held_notes(user):
    return [n["body"] for n in notifications(user)
            if n["kind"] == "account_restricted" and n["title"] == "Profile text hidden"]


def test_reports_alone_limit_messaging_but_leave_the_text_until_a_moderator_upholds():
    """Three new accounts with no contact can limit messaging, but not blank
    and lock the profile (20261228000600_abuse_followups.sql)."""
    rogue = employer("Radek Nahlaseny")
    ok(patch("profiles", TEXT, rogue, params={"id": f"eq.{rogue.id}"}))
    for _ in range(3):
        ok(post("reports", {"target_kind": "user", "target_id": rogue.id, "reason": "spam"}, worker()), 201)
    assert _db_scalar(f"select private.is_restricted('{rogue.id}')") == "t"
    for viewer in (rogue, worker()):
        assert text_of(viewer, rogue) == TEXT
    ok(patch("profiles", {"bio": "Stale muzu psat"}, rogue, params={"id": f"eq.{rogue.id}"}))
    ok(patch("profiles", {"bio": TEXT["bio"]}, rogue, params={"id": f"eq.{rogue.id}"}))
    assert ok(rpc("export_my_data", {}, rogue))["profile_text_held"] is None
    assert held_notes(rogue) == []
    # A moderator upholds: now the text is held, locked, and the account told.
    m = make_moderator(worker(30))
    r = rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": rogue.id, "p_decision": "uphold",
                                   "p_note": None}, m)
    assert r.status_code in (200, 204), r.text
    assert text_of(worker(), rogue) == blank()
    r = patch("profiles", {"bio": "Novy text"}, rogue, params={"id": f"eq.{rogue.id}"})
    assert r.status_code == 403 and r.json()["hint"] == "profile_text_locked", r.text
    assert held_notes(rogue) == [HELD_BODY]
    r = rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": rogue.id, "p_decision": "restore",
                                   "p_note": None}, m)
    assert r.status_code in (200, 204), r.text
    assert text_of(worker(), rogue) == TEXT


def test_an_admin_limiting_an_account_reports_limited_holds_the_text():
    rogue = worker(35, "Rostislav Nahlaseny")
    ok(patch("profiles", TEXT, rogue, params={"id": f"eq.{rogue.id}"}))
    for _ in range(3):
        ok(post("reports", {"target_kind": "user", "target_id": rogue.id, "reason": "spam"}, worker()), 201)
    assert text_of(worker(), rogue) == TEXT
    a = make_admin(worker(30))
    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": True, "p_reason": "Hlaseni"}, a)) is True
    assert text_of(worker(), rogue) == blank()
    assert held_notes(rogue) == [HELD_BODY]
    assert ok(rpc("admin_set_restricted", {"p_user": rogue.id, "p_on": False, "p_reason": "Ok"}, a)) is False
    assert text_of(worker(), rogue) == TEXT


def test_a_moderators_restore_gives_the_text_back():
    rogue = worker(35, "Radek Nahlaseny")
    ok(patch("profiles", TEXT, rogue, params={"id": f"eq.{rogue.id}"}))
    for _ in range(3):
        ok(post("reports", {"target_kind": "user", "target_id": rogue.id, "reason": "rude"}, worker()), 201)
    m = make_moderator(worker(30))
    r = rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": rogue.id, "p_decision": "uphold",
                                   "p_note": None}, m)
    assert r.status_code in (200, 204), r.text
    assert _db_scalar(f"select private.is_restricted('{rogue.id}')") == "t"
    assert text_of(worker(), rogue) == blank()
    r = rpc("mod_resolve_report", {"p_target_kind": "user", "p_target_id": rogue.id, "p_decision": "restore",
                                   "p_note": None}, m)
    assert r.status_code in (200, 204), r.text
    assert _db_scalar(f"select private.is_restricted('{rogue.id}')") == "f"
    assert text_of(worker(), rogue) == TEXT


# ----------------------------------------------------------------------------
# a chat relates only after the other person wrote; a block ends it; reviews;
# pulls (20261228000500_visibility_followups.sql)
# ----------------------------------------------------------------------------

KID_TEXT = {"bio": "Chodim do 9. tridy ZS Kunratice", "location": "Praha 4", "skills": "doucovani"}


def full_of(viewer, who):
    rows = ok(get("profiles", viewer, params={"id": f"eq.{who.id}", "select": "display_name,bio,location,skills"}))
    return rows[0] if rows else None


def test_a_chat_only_the_viewer_opened_or_wrote_in_shows_nothing():
    ema = kid("Ema Skryta")
    ok(patch("profiles", KID_TEXT, ema, params={"id": f"eq.{ema.id}"}))
    ok(post("posts", {"body": "Hledam brigadu"}, ema), 201)
    sock = worker(15, "Novy Ucet")   # a birth year that says 15
    assert full_of(sock, ema) is None
    conv = ok(start_chat(sock, ema), 201)[0]
    assert full_of(sock, ema) is None
    assert _db_scalar(f"select private.related_to('{sock.id}', '{ema.id}')") == "f"
    ok(say(sock, conv, "Ahoj"), 201)
    assert full_of(sock, ema) is None
    # She hears the sock out (their profile is shown to her now), and once
    # she replies they are related both ways.
    assert full_of(ema, sock) is not None
    ok(say(ema, conv, "Ahoj, kdo jsi?"), 201)
    assert full_of(sock, ema)["bio"] == KID_TEXT["bio"]


def test_a_block_ends_the_relationship():
    ema = kid("Ema Blokujici")
    ok(patch("profiles", {"bio": "moje skola", "location": "Brno"}, ema, params={"id": f"eq.{ema.id}"}))
    adult = worker(30, "Adam Dospely")
    conv = ok(start_chat(ema, adult), 201)[0]
    ok(say(ema, conv, "Dobry den"), 201)
    assert full_of(adult, ema)["location"] == "Brno"
    assert ok(post("rpc/contact_check", {"p_other": ema.id}, adult))["refusal"] is None
    ok(post("blocked_users", {"blocked_id": adult.id}, ema), 201)
    assert full_of(adult, ema) is None
    assert ok(post("rpc/contact_check", {"p_other": ema.id}, adult)) == {"refusal": "unavailable"}
    # Staff still see her; she still sees herself.
    assert full_of(make_moderator(worker(30)), ema) is not None
    assert full_of(ema, ema) is not None
    # Blocked the other way round too.
    ema2 = kid("Ema Blokovana")
    adult2 = worker(30)
    conv2 = ok(start_chat(ema2, adult2), 201)[0]
    ok(say(ema2, conv2), 201)
    ok(post("blocked_users", {"blocked_id": ema2.id}, adult2), 201)
    assert full_of(adult2, ema2) is None
    # Unblocked: related again.
    ok(patch("blocked_users", {"deleted": True}, adult2, params={"blocked_id": f"eq.{ema2.id}"}))
    assert full_of(adult2, ema2) is not None


def reviews_seen(viewer, **where):
    return {r["comment"] for r in ok(get("reviews", viewer, params={
        **{k: f"eq.{v}" for k, v in where.items()}, "select": "comment"}))}


def test_reviews_of_and_by_a_hidden_young_person_stay_with_the_two():
    ema = kid("Ema Hodnocena")
    emp = employer("Firma Recenzni")
    job, app = complete_application(emp, ema)
    ok(rpc("confirm_completed", {"p_application": app["id"]}, ema))
    about = "Ema byla skvela, bydli kousek od nas v Praze 4"
    by = "Muj vlastni text, je mi 16"
    ok(post("reviews", {"job_id": job["id"], "target_id": ema.id, "rating": 5, "comment": about}, emp), 201)
    ok(post("reviews", {"job_id": job["id"], "target_id": emp.id, "rating": 5, "comment": by}, ema), 201)
    stranger = worker(30)
    assert full_of(stranger, ema) is None
    assert reviews_seen(stranger, target_id=ema.id) == set()
    assert reviews_seen(stranger, reviewer_id=ema.id) == set()
    assert reviews_seen(stranger, target_id=emp.id) == set()
    assert reviews_seen(None, target_id=emp.id) == set()
    for who in (ema, emp, make_moderator(worker(30)), make_admin(worker(30))):
        assert reviews_seen(who, target_id=ema.id) == {about}, who
        assert reviews_seen(who, reviewer_id=ema.id) == {by}, who
    # A review between adults is read by everyone, as before.
    w = worker(30)
    job2, app2 = complete_application(emp, w)
    ok(rpc("confirm_completed", {"p_application": app2["id"]}, w))
    ok(post("reviews", {"job_id": job2["id"], "target_id": emp.id, "rating": 4, "comment": "Dospely"}, w), 201)
    assert reviews_seen(stranger, target_id=emp.id) == {"Dospely"}


def rating_on_jobs(viewer, job):
    rows = ok(get("public_jobs", viewer, params={"id": f"eq.{job['id']}",
                                                "select": "employer_review_count,employer_rating"}))
    return (rows[0]["employer_review_count"], float(rows[0]["employer_rating"] or 0)) if rows else None


def test_an_employers_rating_counts_reviews_from_young_workers_for_everyone():
    """The text stays with the two, the numbers are everyone's
    (20261228000600_abuse_followups.sql)."""
    ema = kid("Ema Kriticka")
    emp = employer("Firma Hodnocena")
    job, app = complete_application(emp, ema)
    ok(rpc("confirm_completed", {"p_application": app["id"]}, ema))
    ok(post("reviews", {"job_id": job["id"], "target_id": emp.id, "rating": 1, "comment": "Nezaplatili"}, ema), 201)
    open_job = new_job(emp)
    adult, teen = worker(30), kid("Tereza Hledajici")
    for who in (emp, ema, adult, teen, None):
        assert rating_on_jobs(who, open_job) == (1, 1.0), who
    assert reviews_seen(adult, target_id=emp.id) == set()
    assert reviews_seen(teen, target_id=emp.id) == set()
    # A hidden review isn't counted, for anyone.
    _db_scalar(f"update public.reviews set hidden = true where reviewer_id = '{ema.id}'")
    for who in (emp, adult, None):
        assert rating_on_jobs(who, open_job) == (0, 0.0), who


def test_comment_authors_notification_actors_and_blocked_people_keep_their_name():
    """The name and colour only, where the profile is hidden
    (20261228000600_abuse_followups.sql)."""
    author, stranger = worker(30, "Adam Autor"), worker(30)
    c = kid("Cyril Komentujici")
    p = ok(post("posts", {"body": "Kdo pomuze se zahradou?"}, author), 201)[0]
    ok(post("post_comments", {"post_id": p["id"], "body": "Ja!"}, c), 201)
    color = ok(get("profiles", c, params={"id": f"eq.{c.id}", "select": "avatar_color"}))[0]["avatar_color"]
    for viewer in (author, stranger):
        assert sees(viewer, c) is None
        assert ok(rpc("comment_authors", {"p_post": p["id"]}, viewer)) == [
            {"id": c.id, "display_name": "Cyril K.", "avatar_color": color}]
    # A hidden comment's author isn't named to others.
    _db_scalar(f"update public.post_comments set hidden = true where post_id = '{p['id']}'")
    assert ok(rpc("comment_authors", {"p_post": p["id"]}, stranger)) == []
    # The comment notice's actor, for the post's author only.
    assert [a["display_name"] for a in ok(rpc("notification_actors", {"p_ids": [c.id]}, author))] == ["Cyril K."]
    assert ok(rpc("notification_actors", {"p_ids": [c.id]}, stranger)) == []
    # Two young people who chatted; one blocks the other and still sees whom.
    a, b = kid("Anna Mladsi"), kid("Bara Mladsi")
    conv = ok(start_chat(a, b), 201)[0]
    ok(say(a, conv), 201)
    ok(say(b, conv), 201)
    assert sees(b, a)["display_name"] == "Anna M."
    ok(post("blocked_users", {"blocked_id": a.id}, b), 201)
    assert sees(b, a) is None
    assert [(r["id"], r["display_name"]) for r in ok(rpc("my_blocked_people", {}, b))] == [(a.id, "Anna M.")]
    assert ok(rpc("my_blocked_people", {}, a)) == []
    for fn, body in (("comment_authors", {"p_post": p["id"]}), ("notification_actors", {"p_ids": [c.id]}),
                     ("my_blocked_people", {})):
        assert rpc(fn, body).status_code in (401, 403), fn


def newest_profile_time(viewer):
    return ok(get("profiles", viewer, params={"select": "updated_at", "order": "updated_at.desc",
                                             "limit": "1"}))[0]["updated_at"]


def pulled_after(viewer, cursor):
    return {r["id"] for r in ok(get("profiles", viewer, params={"updated_at": f"gt.{cursor}", "select": "id",
                                                               "order": "updated_at", "limit": "1000"}))}


def test_a_profile_that_becomes_visible_arrives_in_the_next_incremental_pull():
    # An application.
    emp, teen = employer("Firma Synchronizacni"), kid("Ema Synchronni")
    job = new_job(emp)
    cursor = newest_profile_time(emp)
    assert teen.id not in pulled_after(emp, cursor)
    ok(apply(teen, job), 201)
    assert teen.id in pulled_after(emp, cursor)
    # Her first message in a chat she opened.
    partner = worker(30)
    conv = ok(start_chat(teen, partner), 201)[0]
    cursor = newest_profile_time(partner)
    ok(say(teen, conv, "Dobry den"), 201)
    assert teen.id in pulled_after(partner, cursor)
    # Later messages don't move it again.
    before = _db_scalar(f"select updated_at from public.profiles where id = '{teen.id}'")
    ok(say(partner, conv, "Dobry"), 201)
    ok(say(teen, conv, "Jeste neco"), 201)
    assert _db_scalar(f"select updated_at from public.profiles where id = '{teen.id}'") == before


# ----------------------------------------------------------------------------
# 20261228000700_existence_and_ratings.sql
# ----------------------------------------------------------------------------

def test_blocking_a_hidden_stranger_gives_no_name():
    """A block of someone hidden with nothing between the two names nobody;
    someone in contact or shown to every member keeps the name."""
    a = worker(30)
    ema = kid("Ema Mladikova")
    adult = worker(30, "Adam Viditelny")
    ok(post("blocked_users", {"blocked_id": ema.id}, a), 201)
    ok(post("blocked_users", {"blocked_id": adult.id}, a), 201)
    rows = {r["id"]: r for r in ok(rpc("my_blocked_people", {}, a))}
    assert rows[ema.id]["display_name"] is None and rows[ema.id]["avatar_color"] is None, rows[ema.id]
    assert rows[adult.id]["display_name"] == "Adam Viditelny" and rows[adult.id]["avatar_color"], rows[adult.id]


def stats_of(viewer, who):
    rows = ok(rpc("profile_review_stats", {"p_user": who.id}, viewer))
    return (rows[0]["review_count"], float(rows[0]["avg_rating"] or 0)) if rows else None


def test_a_profiles_rating_is_the_job_cards_rating():
    """A young worker's low rating counts on the profile as on the job card,
    for a viewer who doesn't see that review."""
    ema, older = kid("Ema Hodnotici"), worker(25)
    emp = employer("Firma Dvakrat")
    for w, stars, text in ((ema, 1, "Nic moc"), (older, 5, "Skvele")):
        job, app = complete_application(emp, w)
        ok(rpc("confirm_completed", {"p_application": app["id"]}, w))
        ok(post("reviews", {"job_id": job["id"], "target_id": emp.id, "rating": stars, "comment": text}, w), 201)
    open_job = new_job(emp)
    viewer = worker(30)
    assert reviews_seen(viewer, target_id=emp.id) == {"Skvele"}
    for who in (viewer, emp, ema, None):
        assert rating_on_jobs(who, open_job) == (2, 3.0), who
        assert stats_of(who, emp) == (2, 3.0), who
    # A profile the caller can't see gives no figures.
    assert stats_of(viewer, ema) is None
    assert stats_of(None, ema) is None
    assert stats_of(ema, ema) == (0, 0.0)
