"""What goes into a notification email (20261216000100_email_sending.sql).

Which notifications are emailed and where each email links, who an email may
go to, how names and job titles are made safe, and how one email is written.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import json
import os
import re
import uuid

import pytest

from email_kit import *
from test_backend import S, URL, ANON, YEAR
from test_admins import make_admin

pytestmark = pytest.mark.usefixtures("email_env")
FIX = json.load(open(os.path.join(os.path.dirname(__file__), "fixtures", "email_links.json"), encoding="utf-8"))


# ----------------------------------------------------------------------------
# which notifications, and their links
# ----------------------------------------------------------------------------

@pytest.mark.parametrize("row", FIX, ids=lambda r: f"{r['kind']}:{r['title']}")
def test_links_equal_the_shared_fixture(row):
    lid = f"'{row['link_id']}'" if row["link_id"] else "null"
    assert db_scalar(f"select private.email_link('{row['kind']}', {lit(row['title'])}, {lid})") == row["link"]


@pytest.mark.parametrize("row", FIX, ids=lambda r: f"{r['kind']}:{r['title']}")
def test_every_linked_notification_is_in_a_group(row):
    assert db_scalar(f"select private.email_group('{row['kind']}', {lit(row['title'])})") \
        in ("applications", "messages", "account")


@pytest.mark.parametrize("kind,title", [("application_withdrawn", "Application withdrawn"), ("job", "Pay changed"),
    ("job_closed", "Job closed"), ("job_hidden", "Job on hold"), ("application_status", "Job started"),
    ("application_status", "Job completed"), ("application_status", "Application updated"), ("review", "New review"),
    ("comment", "New comment on your post"), ("report_reviewed", "Your report was reviewed"),
    ("moderation", "Profile edited by a moderator"), ("later_kind", "x")])
def test_unmapped_kinds_and_titles_are_never_emailed(kind, title):
    assert db_scalar(f"select private.email_group('{kind}', '{title}') is null") == "t"


# The four notices of kind `moderation` an admin's action writes (admin_update_job,
# admin_delete_job, admin_delete_post, admin_delete_comment) go with the employer's
# "Job hidden after reports" and the account's limit: the "Your account" group.
MOD_TITLES = ["Job edited by a moderator", "Job removed by a moderator", "Post removed by a moderator",
              "Comment removed by a moderator"]


@pytest.mark.parametrize("title", MOD_TITLES)
def test_a_moderator_s_notices_are_in_the_account_group(title):
    assert db_scalar(f"select private.email_group('moderation', {lit(title)})") == "account"
    assert db_scalar("select private.email_group('job_hidden', 'Job hidden after reports')") == "account"
    # The applicants' notice of a job a moderator removed stays with their applications.
    assert db_scalar("select private.email_group('job_removed', 'Job removed by a moderator')") == "applications"


# The job edited: that job in My jobs; removed: My jobs; a post removed: the
# Community; a comment removed: the post it was on (link_id), or the Community
# when email_items_for left the post out because it can't be seen any more.
@pytest.mark.parametrize("title,link_id,link", [
    ("Job edited by a moderator", JOB, f"#/my-jobs/{JOB}"),
    ("Job edited by a moderator", None, "#/my-jobs"),
    ("Job removed by a moderator", None, "#/my-jobs"),
    ("Post removed by a moderator", None, "#/community"),
    ("Post removed by a moderator", JOB, "#/community"),
    ("Comment removed by a moderator", JOB, f"#/community/{JOB}"),
    ("Comment removed by a moderator", None, "#/community"),
])
def test_a_moderator_s_notice_links_to_the_job_or_the_community(title, link_id, link):
    lid = f"'{link_id}'" if link_id else "null"
    assert db_scalar(f"select private.email_link('moderation', {lit(title)}, {lid})") == link


@pytest.mark.parametrize("grp,role,link", [("applications", "employer", "#/my-jobs"),
    ("applications", "worker", "#/applications"), ("messages", "worker", "#/messages"),
    ("messages", "employer", "#/messages"), ("account", "employer", "#/notifications")])
def test_several_items_link_to_the_group_page(grp, role, link):
    assert db_scalar(f"select private.email_group_link('{grp}', '{role}')") == link


# ----------------------------------------------------------------------------
# who an email goes to, and who a notification is from
# ----------------------------------------------------------------------------

ADDR = json.load(open(os.path.join(os.path.dirname(__file__), "fixtures", "email_addresses.json"), encoding="utf-8"))


def test_only_proven_unreserved_addresses_are_used():
    u = proven()
    assert db_scalar(f"select private.email_address('{u.id}')") == u.email
    plain = worker()   # autoconfirmed, nothing ever sent, and on example.com
    assert db_scalar(f"select private.email_address('{plain.id}') is null") == "t"
    for row in ADDR:
        addr = row["email"].replace("x@", f"x{u.id[:8]}@")
        db_scalar(f"update auth.users set email = {lit(addr)} where id = '{u.id}'")
        assert db_scalar(f"select private.email_address('{u.id}') is null") == ("t" if row["reserved"] else "f"), addr
    db_scalar(f"update auth.users set email = 'x-{u.id[:8]}@posta.testy.gigvanta.eu', confirmation_sent_at = null, "
              f"email_change_sent_at = now() where id = '{u.id}'")
    assert db_scalar(f"select private.email_address('{u.id}')").endswith("@posta.testy.gigvanta.eu")


def test_a_pending_change_does_not_prove_the_old_address():
    u = proven()
    db_scalar(f"update auth.users set confirmation_sent_at = null, email_change_sent_at = null where id = '{u.id}'")
    assert db_scalar(f"select private.email_address('{u.id}') is null") == "t"
    db_scalar(f"update auth.users set email_change = 'y-{u.id[:8]}@testy.gigvanta.eu', email_change_sent_at = now() "
              f"where id = '{u.id}'")
    assert db_scalar(f"select private.email_address('{u.id}') is null") == "t"
    db_scalar(f"update auth.users set email = email_change, email_change = '' where id = '{u.id}'")
    assert db_scalar(f"select private.email_address('{u.id}')") == f"y-{u.id[:8]}@testy.gigvanta.eu"
    db_scalar(f"update auth.users set confirmation_sent_at = now(), email_change = 'z-{u.id[:8]}@testy.gigvanta.eu' "
              f"where id = '{u.id}'")   # proven first, then a change asked for: the current address still counts
    assert db_scalar(f"select private.email_address('{u.id}')") == f"y-{u.id[:8]}@testy.gigvanta.eu"


def test_an_unconfirmed_address_is_never_used():
    u = proven()
    db_scalar(f"update auth.users set email_confirmed_at = null where id = '{u.id}'")
    assert db_scalar(f"select private.email_address('{u.id}') is null") == "t"


def test_adult_means_a_birth_year_saying_18_or_over():
    assert db_scalar(f"select private.email_adult('{proven(age=20).id}')") == "t"
    assert db_scalar(f"select private.email_adult('{proven(age=16).id}')") == "f"
    assert db_scalar(f"select private.email_adult('{proven(role='employer').id}')") == "t"
    # An employer from before sign-up asked for a birth year
    legacy = forget_birth_year(proven(role="employer"))
    assert db_scalar(f"select private.email_adult('{legacy.id}')") == "f"


def test_a_birth_year_corrected_to_under_18_is_not_adult():
    # The oldest year given (birth_year_floor) still says 25; the current one
    # says 16, and the app treats the account as under 18.
    w = proven(age=25)
    ok(patch("private_details", {"birth_year": YEAR - 17}, w, params={"user_id": f"eq.{w.id}"}))
    assert db_scalar(f"select private.is_minor('{w.id}')") == "t"
    assert db_scalar(f"select private.may_be_minor('{w.id}')") == "f"
    assert db_scalar(f"select private.email_adult('{w.id}')") == "f"


def test_sender_rule_per_kind():
    e, w = proven(role="employer", age=None), proven()
    job = new_job(e)
    conv = conversation(w, e)["id"]
    assert db_scalar(f"select private.email_sender('application', '{w.id}', '{job['id']}', '{e.id}')") == w.id
    assert db_scalar(f"select private.email_sender('message', null, '{conv}', '{w.id}')") == e.id
    assert db_scalar(f"select private.email_sender('message', '{e.id}', '{conv}', '{w.id}')") == e.id
    assert db_scalar(f"select private.email_sender('application_status', null, '{job['id']}', '{w.id}')") == e.id
    for k in ("job_removed", "verification", "account_restricted", "job_hidden"):
        assert db_scalar(f"select private.email_sender('{k}', null, '{job['id']}', '{e.id}') is null") == "t"


# ----------------------------------------------------------------------------
# names and job titles
# ----------------------------------------------------------------------------

ZW = "\u200b"


@pytest.mark.parametrize("raw,n,out", [
    ("Eva Nováková", 60, "Eva Nováková"),
    ("Doučování 3. ročník", 80, f"Doučování 3.{ZW} ročník"),
    ("Line\nbreak\tx", 80, "Line break x"),
    ("  two   spaces  ", 80, "two spaces"),
    ("a" * 81, 80, "a" * 79 + "…"),
    ("a" * 80, 80, "a" * 80),
    ('<b>"Pes" & 3.třída</b>', 80, f'<b>"Pes" & 3.{ZW}třída</b>'),
    ("Eva\u202eNováková", 60, "EvaNováková"),
    ("Eva\u00a0\u3000Nováková", 60, "Eva Nováková"),
    ("Eva\u034f\ufe0f\U000E0020\u3164 Nová", 60, "Eva Nová"),
    ("Andrew Williams", 60, "Andrew Williams"),
    ("Úklid 3.třída", 80, f"Úklid 3.{ZW}třída"),
    ("Doučování 2.ročník", 80, f"Doučování 2.{ZW}ročník"),
    # names in other scripts, and dates, stay
    ("Олександра Коваленко", 60, "Олександра Коваленко"),
    ("Ольга Іванова", 60, "Ольга Іванова"),
    ("ВАСИЛЬ ТКАЧЕНКО", 60, "ВАСИЛЬ ТКАЧЕНКО"),
    ("Γιώργος Παπαδόπουλος", 60, "Γιώργος Παπαδόπουλος"),
    ("Paweł Wiśniewski", 60, "Paweł Wiśniewski"),
    ("Giovanna Rossi", 60, "Giovanna Rossi"),
    ("Brigáda 13.12.2026", 80, f"Brigáda 13.{ZW}12.{ZW}2026"),
])
def test_clean_keeps_safe_text(raw, n, out):
    assert db_scalar(f"select private.email_clean({lit(raw)}, {n})") == out


@pytest.mark.parametrize("raw", ["x@y.cz", "Gigvanta podpora", "GIGVANTA", "ověřte na xyz.cz", "http://a", "www",
                                 '<script>"x.cz', "   ", "gig\u200bvanta", "xyz.\u200bcz",
    # characters that show nothing, between the letters
    "Gig\u034fvanta podpora", "Gig\ufe00vanta", "Gig\ufe0fvanta", "Gig\U000E0067vanta", "Gig\U000E0020vanta",
    "Gig\U000E0100vanta", "Gig\u180bvanta", "Gig\u17b4vanta", "Gig\u3164vanta", "Gig\uffa0vanta", "Gig\u115fvanta",
    "Gig\u0301vanta", "xyz.\u034fcz", "xyz\U000E0020.cz", "w\u034fww",
    # letters and signs that look like others
    "\uff27\uff49\uff47\uff56\uff41\uff4e\uff54\uff41", "\U0001D420\U0001D422\U0001D420\U0001D42F\U0001D41A\U0001D427\U0001D42D\U0001D41A",
    "G\u0456gvanta", "Gigv\u0430nta", "G\u0131gvanta", "\u0262\u0406GVANTA", "\u0261igvanta", "Gigva\u03b7ta",
    "Gígvanta", "G1gvanta", "Glgvanta", "Gig vanta",
    "x\uff20y", "x\ufe6by", "xyz\uff0ecz", "xyz\u3002cz", "xyz\uff61cz", "xyz\ufe52cz", "xyz\u2024cz",
    "http\uff1a//a", "http:\u2215\u2215a",
    # capitals that look like Latin ones only as capitals, small capitals and
    # other look-alikes
    "GIGVA\u039dTA", "GIGVAN\u0422A", "GIGV\u0410N\u0422\u0410", "GIGV\u0410N\u0422\u0410 PODPORA", "\u050cIGVANTA",
    "\u0262\u026a\u0262\u1d20\u1d00\u0274\u1d1b\u1d00 podpora", "Gig\u028banta", "GIGV\u039bNTA", "\ua4d6igvanta",
    "\u13c0igvanta", "G!gvanta", "G|gvanta", "Gigvant\u0251", "Gigv\u237anta", "G\u0269gvanta", "G\u0268gvanta",
    "Gigv\u0250nta", "Gig\u1d20anta", "Gigva\u0274ta", "Gigva\u0272ta", "Gigvan\u1d1ba", "Gigvan\u0288a",
    "Gigvan\u0167a", "Gigvan\u01aba", "\u01e5igvanta", "\u0260igvanta", "Gigva\u0578ta",
    # anything else that stands in for a few of its letters
    "Gigv4nta", "Gigvan7a", "6igvanta", "\U0001F156igvanta", "Gig\u2c71anta", "G\u2c79g\u2c71anta",
    "Gig\u2228anta", "Gig-\u2c71anta", "\u0393\u0399\u0393VANTA",
    # dots that NFKC keeps as they are
    "seznam\u00b7cz", "xyz\u2027cz", "xyz\u2e31cz", "xyz\ua4f8cz", "evil\u00b7com/login", "bit\u2027ly",
    "bit\u2219ly", "bit\u22c5ly", "bit\u06d4ly",
    # an IP address
    "192.168.1.1", "Ověřte na 10.0.0.7/login",
    # a domain with a digit before the dot
    "ověřte na xyz1.cz", "Ověřte účet na overeni24.cz",
    # nothing left that can be read
    "\u00a0\u00a0", "\u3164", "\u2800", "\u3000 \u2003", "\u034f\ufe0f", "...",
])
def test_clean_drops_what_looks_like_an_address_or_us(raw):
    assert db_scalar(f"select private.email_clean({lit(raw)}, 80) is null") == "t"


def test_clean_of_nothing_is_nothing():
    assert db_scalar("select private.email_clean(null, 80) is null") == "t"


def test_html_escape():
    assert db_scalar("""select private.email_html('<b a="1">&''</b>')""") == "&lt;b a=&quot;1&quot;&gt;&amp;&#39;&lt;/b&gt;"


# ----------------------------------------------------------------------------
# one email
# ----------------------------------------------------------------------------

def test_one_item_subject_link_order_and_unsubscribe():
    e = compose(grp="applications", role="worker", items=[{"kind": "application_status", "title": "Application accepted",
                "link_id": JOB, "job": "Venčení psa", "name": None}], minor=False, user=U)
    assert e["subject"] == "Vaše přihláška byla přijata / Your application was accepted"
    assert e["from"] == "Gigvanta <upozorneni@gigvanta.eu>" and e["to"] == ["x@testy.gigvanta.eu"]
    assert "<title>Gigvanta</title>" in e["html"]
    assert "Něco na Gigvantě na vás čeká. / Something on Gigvanta is waiting for you." in e["html"]
    assert f'href="https://gigvanta.eu/#/job/{JOB}"' in e["html"]
    assert plain(e["html"]).index("Vaše přihláška na „Venčení psa“ byla přijata.") < plain(e["html"]).index("Your application for “Venčení psa” was accepted.")
    assert e["text"].index("byla přijata") < e["text"].index("---") < e["text"].index("was accepted")
    tok = db_scalar(f"select private.email_stop_token('{U}')")
    assert e["headers"] == {"List-Unsubscribe": f"<https://gigvanta.eu/#/email-off?t={tok}&g=applications>"}
    assert all(h.startswith("https://gigvanta.eu/") for h in re.findall(r'href="([^"]+)"', e["html"]))
    assert f'href="https://gigvanta.eu/#/email-off?t={tok}&amp;g=applications"' in e["html"]
    assert "https://gigvanta.eu/#/settings/emails" in e["text"] and "https://gigvanta.eu/#/privacy" in e["text"]
    assert f"https://gigvanta.eu/#/email-off?t={tok}&g=applications" in e["text"]
    assert not re.search(r"\{(job|name|n)\}|\{\{", e["html"] + e["text"])


def test_several_items_use_the_group_page_and_count_the_rest():
    items = [{"kind": "message", "title": "New message from X", "link_id": str(uuid.uuid4()), "job": None, "name": None}
             for _ in range(12)]
    e = compose(grp="messages", role="worker", items=items, minor=False, user=U)
    assert e["subject"] == "Máte nové zprávy na Gigvantě / You have new messages"
    assert 'href="https://gigvanta.eu/#/messages"' in e["html"]
    assert e["html"].count("Nová zpráva v jednom z vašich chatů.") == 10 and "and 2 more" in e["html"]
    assert "a další (2)" in e["text"]
    e = compose(grp="applications", role="employer", items=[APP_ITEM, APP_ITEM], minor=False, user=U)
    assert 'href="https://gigvanta.eu/#/my-jobs"' in e["html"]
    assert e["subject"] == "Novinky k vašim přihláškám / News about your applications"


def test_safety_line_only_for_minors_on_message_emails():
    msg = [{"kind": "message", "title": "t", "link_id": None, "job": None, "name": None}]
    assert "v chatu Nahlásit nebo Zablokovat" in compose(grp="messages", items=msg, minor=True)["html"]
    assert "use Report or Block in the chat" in compose(grp="messages", items=msg, minor=True)["text"]
    assert "Report or Block" not in compose(grp="messages", items=msg, minor=False)["html"]
    assert "Report or Block" not in compose(grp="applications", items=[APP_ITEM], minor=True)["html"]


def test_values_are_escaped_and_job_removed_has_no_title():
    e = compose(grp="applications", items=[{**APP_ITEM, "job": '<b>"Pes" & 3.\u200btřída</b>'}])
    assert "&lt;b&gt;&quot;Pes&quot; &amp; 3." in e["html"] and "<b>\"Pes\"" not in e["html"]
    e = compose(grp="applications", items=[{"kind": "job_removed", "title": "Job removed", "link_id": None, "job": None, "name": None}])
    assert "A job you applied for was removed by the employer, so your application was closed." in e["text"]
    assert e["subject"] == "Vaše přihláška byla uzavřena / Your application was closed"
    assert 'href="https://gigvanta.eu/#/applications"' in e["html"]
    e = compose(grp="applications", items=[{**APP_ITEM, "job": None}])
    assert "A new application for one of your jobs." in e["text"] and "None" not in e["text"] and "null" not in e["text"]


REMOVED_BY_MODERATOR = {
    "cs": "Nabídku, na kterou jste se přihlásili, odstranila moderace Gigvanty, a tak byla vaše přihláška uzavřena.",
    "en": "A job you applied for was removed by Gigvanta's moderators, so your application was closed.",
}
REMOVED_BY_EMPLOYER = "A job you applied for was removed by the employer, so your application was closed."


def test_a_job_a_moderator_removed_has_its_own_line_and_no_title():
    item = {"kind": "job_removed", "title": "Job removed by a moderator", "link_id": None, "job": None, "name": None}
    for minor in (False, True):
        e = compose(grp="applications", items=[item], minor=minor)
        czech, english = halves(e["html"])
        assert REMOVED_BY_MODERATOR["cs"] in plain(czech) and REMOVED_BY_MODERATOR["en"] in plain(english).replace("&#39;", "'")
        assert REMOVED_BY_MODERATOR["cs"] in e["text"] and REMOVED_BY_MODERATOR["en"] in e["text"]
        assert REMOVED_BY_EMPLOYER not in e["text"] and "employer" not in e["text"].split("---")[1]
        assert e["subject"] == "Vaše přihláška byla uzavřena / Your application was closed"
        assert 'href="https://gigvanta.eu/#/applications"' in e["html"]
        assert "<strong>" not in e["html"]            # no job, no name
    # With the employer's own removal in one email, each keeps its line.
    both = compose(grp="applications", items=[item, {**item, "title": "Job removed"}])
    assert both["text"].index(REMOVED_BY_MODERATOR["en"]) < both["text"].index(REMOVED_BY_EMPLOYER)
    assert both["subject"] == "Novinky k vašim přihláškám / News about your applications"


# A moderator's notice to the employer or the author: title -> the line without
# a job (Czech, English), the subject of an email with only it, the tag's look,
# and the item's link_id as email_items_for gives it.
MOD_EMAIL = {
    "Job edited by a moderator": (
        "Moderace Gigvanty upravila jednu z vašich nabídek.", "A Gigvanta moderator edited one of your jobs.",
        "Moderace Gigvanty upravila vaši nabídku / A Gigvanta moderator edited your job", "line", JOB),
    "Job removed by a moderator": (
        "Moderace Gigvanty odstranila jednu z vašich nabídek.", "A Gigvanta moderator removed one of your jobs.",
        "Moderace Gigvanty odstranila vaši nabídku / A Gigvanta moderator removed your job", "grey", None),
    "Post removed by a moderator": (
        "Moderace Gigvanty odstranila jeden z vašich příspěvků.", "A Gigvanta moderator removed one of your posts.",
        "Moderace Gigvanty odstranila váš příspěvek / A Gigvanta moderator removed your post", "grey", None),
    "Comment removed by a moderator": (
        "Moderace Gigvanty odstranila jeden z vašich komentářů.", "A Gigvanta moderator removed one of your comments.",
        "Moderace Gigvanty odstranila váš komentář / A Gigvanta moderator removed your comment", "grey", JOB),
}
MOD_LINK = {"Job edited by a moderator": f"#/my-jobs/{JOB}", "Job removed by a moderator": "#/my-jobs",
            "Post removed by a moderator": "#/community", "Comment removed by a moderator": f"#/community/{JOB}"}


def mod_item(title, job=None):
    return {"kind": "moderation", "title": title, "link_id": MOD_EMAIL[title][4], "job": job, "name": None}


def tags_of(html):
    """[(look, Czech tag)], [(look, English tag)] of an email's items."""
    look = {v: k for k, v in LOOK.items()}
    return [[(next(k for p, k in look.items() if span.startswith(p)), t)
             for span, t in re.findall(r'(<span [^>]*>)([^<]*)</span><p class="gv-text"', part)]
            for part in halves(html)]


@pytest.mark.parametrize("minor", [False, True], ids=["adult", "under 18"])
@pytest.mark.parametrize("title", MOD_TITLES)
def test_a_moderator_s_notice_has_its_own_line_tag_and_subject(title, minor):
    cs, en, subject, look, _ = MOD_EMAIL[title]
    e = compose(grp="account", role="employer" if title.startswith("Job") else "worker", items=[mod_item(title)],
                minor=minor)
    assert e["subject"] == subject
    czech, english = halves(e["html"])
    assert cs in plain(czech) and en in plain(english)
    assert e["text"].index(cs) < e["text"].index("---") < e["text"].index(en)
    assert f'href="https://gigvanta.eu/{MOD_LINK[title]}"' in e["html"]
    assert f"Otevřít na Gigvantě: https://gigvanta.eu/{MOD_LINK[title]}" in e["text"]
    assert tags_of(e["html"]) == [[(look, "Moderace")], [(look, "Moderation")]]
    assert label(e["html"]) == "Účet &middot; Account"
    tok = db_scalar(f"select private.email_stop_token('{U}')")
    assert e["headers"] == {"List-Unsubscribe": f"<https://gigvanta.eu/#/email-off?t={tok}&g=account>"}
    # No job, no name, no reason, and the chat's safety note is for message emails only.
    assert "<strong>" not in e["html"]
    assert not re.search(r"Reason|Důvod|\{(job|name)\}|Report or Block", e["html"] + e["text"])


@pytest.mark.parametrize("minor", [False, True], ids=["adult", "under 18"])
def test_a_job_a_moderator_edited_is_named_where_job_hidden_names_it(minor):
    # The job's title as email_items_for gives it (the job as it is now), bold,
    # as in the employer's "Job hidden after reports"; never in the subject.
    e = compose(grp="account", role="employer", items=[mod_item("Job edited by a moderator", "Venčení psa")],
                minor=minor)
    assert "Moderace Gigvanty upravila vaši nabídku „Venčení psa“." in e["text"]
    assert "A Gigvanta moderator edited your job “Venčení psa”." in e["text"]
    assert e["html"].count("<strong>Venčení psa</strong>") == 2
    assert e["subject"] == MOD_EMAIL["Job edited by a moderator"][2]
    hidden = compose(grp="account", role="employer", minor=minor, items=[
        {"kind": "job_hidden", "title": "Job hidden after reports", "link_id": JOB, "job": "Venčení psa", "name": None}])
    assert hidden["html"].count("<strong>Venčení psa</strong>") == 2
    # The removals' lines have no place for a job, even if one were given.
    for title in MOD_TITLES[1:]:
        e = compose(grp="account", items=[mod_item(title, "Venčení psa")], minor=minor)
        assert "Venčení" not in e["html"] + e["text"] and MOD_EMAIL[title][1] in e["text"]


def test_a_digest_lists_a_moderator_s_notices_with_the_other_account_news():
    items = [{"kind": "job_hidden", "title": "Job hidden after reports", "link_id": JOB, "job": "Venčení psa",
              "name": None},
             mod_item("Job edited by a moderator", "Hlídání psa"), mod_item("Job removed by a moderator"),
             mod_item("Post removed by a moderator"), mod_item("Comment removed by a moderator"),
             {"kind": "account_restricted", "title": "Messaging limited", "link_id": None, "job": None, "name": None}]
    for minor in (False, True):
        e = compose(grp="account", role="employer", items=items, minor=minor)
        assert e["subject"] == "K vašemu účtu na Gigvantě / About your Gigvanta account"
        assert 'href="https://gigvanta.eu/#/notifications"' in e["html"]
        assert tags_of(e["html"]) == [
            [("grey", "Pozastaveno"), ("line", "Moderace"), ("grey", "Moderace"), ("grey", "Moderace"),
             ("grey", "Moderace"), ("grey", "Omezení")],
            [("grey", "On hold"), ("line", "Moderation"), ("grey", "Moderation"), ("grey", "Moderation"),
             ("grey", "Moderation"), ("grey", "Restriction")]]
        english = e["text"].split("---")[1]
        assert [line for line in english.splitlines() if line.startswith("- ")] == [
            "- Your job “Venčení psa” is on hold after reports until a moderator has reviewed it.",
            "- A Gigvanta moderator edited your job “Hlídání psa”.",
            "- " + MOD_EMAIL["Job removed by a moderator"][1],
            "- " + MOD_EMAIL["Post removed by a moderator"][1],
            "- " + MOD_EMAIL["Comment removed by a moderator"][1],
            "- There's a limit on your account now."]
        assert "Report or Block" not in e["text"]


def test_a_full_digest_of_a_moderator_s_notices_stays_compact():
    # 12 notices, ten shown, the edited jobs with the longest titles that are
    # kept, full of characters that HTML escapes: far from a request's 60,000 bytes.
    job = ('Pes & "kočka" <dům> ' * 6)[:80]
    items = [mod_item(t, job if t == "Job edited by a moderator" else None) for t in MOD_TITLES] * 3
    size, big = db_scalar(f"select octet_length(m::text) || ' ' || private.email_too_big(m) from "
                          f"private.email_compose('x@testy.gigvanta.eu', 'account', 'employer', "
                          f"{lit(json.dumps(items))}::jsonb, true, '{U}') m").split()
    assert big == "false" and int(size) < 40000, size


def test_a_name_is_used_only_where_the_line_has_one():
    e = compose(grp="applications", role="employer", items=[{**APP_ITEM, "name": "Petr Novák"}])
    assert "Petr Novák applied for “Venčení psa”." in e["text"]
    assert "Petr Novák: nová přihláška na nabídku „Venčení psa“." in e["text"]
    assert "Petr" not in e["subject"] and "Venčení" not in e["subject"]
    e = compose(grp="messages", items=[{"kind": "message", "title": "t", "link_id": JOB, "job": None, "name": "Jana Malá"}])
    assert "A new message from Jana Malá." in e["text"] and f'href="https://gigvanta.eu/#/messages/{JOB}"' in e["html"]


def test_a_test_email_signs_its_stop_link_for_nobody():
    e = compose(user=None)
    tok = db_scalar("select private.email_stop_token('00000000-0000-0000-0000-000000000000')")
    assert e["headers"]["List-Unsubscribe"] == f"<https://gigvanta.eu/#/email-off?t={tok}&g=applications>"


def plain(html):
    """The HTML's text, tags left out (the job and the name are bold)."""
    return re.sub(r"<[^>]+>", "", html)


def halves(html):
    """The Czech and the English part of an email's HTML."""
    at = html.index("<h2")
    return html[:at], html[at:]


def label(html):
    return re.search(r'<td class="gv-label"[^>]*>(.*?)</td>', html).group(1)


# kind, fixed title -> Czech tag, English tag, its look (lime fill, grey fill, outline)
TAGS = [
    ("application", "New application", "Přihláška", "Application", "lime"),
    ("application_status", "Application accepted", "Přijato", "Accepted", "lime"),
    ("application_status", "Application rejected", "Nepřijato", "Not accepted", "grey"),
    ("application_status", "Place cancelled", "Zrušeno", "Cancelled", "grey"),
    ("application_status", "Application closed", "Uzavřeno", "Closed", "line"),
    ("job_removed", "Job removed", "Uzavřeno", "Closed", "line"),
    ("job_removed", "Job removed by a moderator", "Uzavřeno", "Closed", "line"),
    ("message", None, "Zpráva", "Message", "lime"),
    ("verification", "Verification approved", "Ověření", "Verification", "line"),
    ("account_restricted", "Account restricted", "Omezení", "Restriction", "grey"),
    ("job_hidden", "Job hidden after reports", "Pozastaveno", "On hold", "grey"),
]
LOOK = {"lime": '<span style="display:inline-block;background-color:#C5F653;',
        "grey": '<span class="gv-tag2" ', "line": '<span class="gv-tag3" '}


@pytest.mark.parametrize("kind,title,cs,en,look", TAGS, ids=lambda v: str(v))
def test_every_item_has_its_status_tag_in_both_languages(kind, title, cs, en, look):
    grp = {"message": "messages", "verification": "account", "account_restricted": "account",
           "job_hidden": "account"}.get(kind, "applications")
    e = compose(grp=grp, items=[{"kind": kind, "title": title, "link_id": JOB, "job": "Venčení psa", "name": None}])
    czech, english = halves(e["html"])
    tags = [re.findall(r'(<span [^>]*>)([^<]*)</span><p class="gv-text"', part) for part in (czech, english)]
    assert [[t for _, t in found] for found in tags] == [[cs], [en]]
    assert all(span.startswith(LOOK[look]) for found in tags for span, _ in found)
    # each item is a box with the lime bar
    assert czech.count('class="gv-box" bgcolor="#F5F5EF" style="background-color:#F5F5EF;border-left:5px solid #C5F653;') == 1


def test_a_digest_tags_each_item_in_order():
    items = [{"kind": k, "title": t, "link_id": JOB, "job": "Venčení psa", "name": None} for k, t, *_ in TAGS[1:7]]
    czech, english = halves(compose(items=items)["html"])
    assert re.findall(r'>([^<>]*)</span><p class="gv-text"', czech) == [cs for _, _, cs, *_ in TAGS[1:7]]
    assert re.findall(r'>([^<>]*)</span><p class="gv-text"', english) == [en for _, _, _, en, _ in TAGS[1:7]]


# Each group's email with a job title and names in it: none of them may reach
# the header band, whose label only names the group.
LABELLED = {
    "applications": ("Přihlášky &middot; Applications",
                     [{"kind": "application", "title": "New application", "link_id": JOB, "job": "Tajná práce Xyz",
                       "name": "Petr Novák"}]),
    "messages": ("Zprávy &middot; Messages",
                 [{"kind": "message", "title": "t", "link_id": JOB, "job": None, "name": "Jana Malá"}]),
    "account": ("Účet &middot; Account",
                [{"kind": "job_hidden", "title": "Job hidden after reports", "link_id": JOB, "job": "Tajná práce Xyz",
                  "name": None}]),
}


@pytest.mark.parametrize("grp", LABELLED)
def test_the_header_label_names_the_group_and_nobody(grp):
    want, items = LABELLED[grp]
    e = compose(grp=grp, items=items)
    assert label(e["html"]) == want
    head = e["html"][:e["html"].index('<tr><td class="gv-card"')]
    body = e["html"][len(head):]
    secrets = [v for i in items for v in (i["job"], i["name"]) if v]
    assert secrets and all(v in body and v not in head for v in secrets)


def test_notification_emails_take_the_account_emails_look():
    e = compose()
    html = e["html"]
    assert html.index('class="gv-hd gv-pad" bgcolor="#111310"') < html.index('height:5px') < html.index('class="gv-card"') \
        < html.index('>CS</td>') < html.index("<h1") < html.index('>EN</td>') < html.index("<h2") \
        < html.index('class="gv-foot gv-pad"') < html.index("Začněte v malém. Dojděte dál.")
    assert 'class="gv-btn gv-full" bgcolor="#C5F653"' in html and "border-bottom:3px solid #9CC52F" in html
    assert 'class="gv-btn2 gv-full" style="mso-padding-alt:14px 27px;border:2px solid #111310;' in html
    assert "{{" not in html


def test_a_minor_s_message_email_names_nobody_and_keeps_the_safety_line():
    emp, teen = proven(role="employer", age=None, name="Jana Malá"), proven(age=16)
    job = new_job(emp, title="Venčení psa")
    ok(apply(teen, job))
    marker = "marker-" + uuid.uuid4().hex
    send_message(emp, teen, marker, job=job)   # an adult may write to a minor who applied
    e = compose_for(teen, "messages")
    assert label(e["html"]) == "Zprávy &middot; Messages"
    assert "Jana" not in json.dumps(e, ensure_ascii=False) and marker not in json.dumps(e)
    czech, english = halves(e["html"])
    assert ">Zpráva</span>" in czech and ">Message</span>" in english
    assert 'class="gv-box gv-boxline"' in czech and "v chatu Nahlásit nebo Zablokovat" in czech
    assert "use Report or Block in the chat" in english and "use Report or Block in the chat" in e["text"]


def test_a_full_digest_stays_compact():
    # 12 items, ten shown, with the longest job titles and names that are kept,
    # full of characters that HTML escapes
    job = ('Pes & "kočka" <dům> ' * 6)[:80]
    name = ('Žofie & "Ola" ' * 6)[:60]
    items = [{"kind": "application", "title": "New application", "link_id": JOB, "job": job, "name": name}] * 12
    size, big = db_scalar(f"select octet_length(m::text) || ' ' || private.email_too_big(m) from "
                          f"private.email_compose('x@testy.gigvanta.eu', 'applications', 'employer', "
                          f"{lit(json.dumps(items))}::jsonb, false, '{U}') m").split()
    assert big == "false" and int(size) < 40000, size


# ----------------------------------------------------------------------------
# items from current data
# ----------------------------------------------------------------------------

def test_names_only_for_adults_titles_as_they_are_now():
    e, adult, teen = proven(role="employer", age=None, name="Jana Malá"), proven(age=20, name="Petr Novák"), proven(age=16)
    job = new_job(e, title="Venčení psa")
    send_message(e, adult, "ahoj")
    ok(apply(teen, job)); send_message(e, teen, "ahoj", job=job)   # an adult may write to a minor who applied
    forget_birth_year(e)                                              # an employer from before birth years
    service_patch("jobs", {"title": "Hlídání psa"}, id=job["id"])
    assert items(adult, "message")[0]["name"] == "Jana Malá"
    assert items(teen, "message")[0]["name"] is None
    ok(apply(adult, job))
    assert items(e, "application")[-1] == {"kind": "application", "title": "New application",
                                          "link_id": job["id"], "job": "Hlídání psa", "name": None}  # employer: no birth year


def test_an_adult_recipient_sees_who_applied():
    emp, w = proven(role="employer", age=None, name="Jana Malá"), proven(age=20, name="Petr Novák")
    db_scalar(f"insert into private.birth_year_floor (user_id, birth_year) values ('{emp.id}', 1990) "
              "on conflict (user_id) do update set birth_year = excluded.birth_year")   # an employer who gave a birth year
    job = new_job(emp, title="Úklid zahrady")
    ok(apply(w, job))
    assert items(emp, "application")[-1] == {"kind": "application", "title": "New application",
                                            "link_id": job["id"], "job": "Úklid zahrady", "name": "Petr Novák"}


def test_a_job_that_is_gone_has_no_title():
    e, w = proven(role="employer", age=None), proven()
    job = new_job(e, title="Venčení psa")
    ok(apply(w, job))
    r = S.delete(f"{URL}/rest/v1/jobs", headers={"apikey": ANON, "Authorization": f"Bearer {e.token}",
                                                 "Prefer": "return=representation"}, params={"id": f"eq.{job['id']}"})
    assert len(ok(r)) == 1
    assert items(e, "application")[-1]["job"] is None
    removed = items(w, "job_removed")
    assert removed == [{"kind": "job_removed", "title": "Job removed", "link_id": None, "job": None, "name": None}]


def test_a_job_an_admin_deleted_reaches_its_applicants_without_its_title():
    e = proven(role="employer", age=None, name="Jana Malá")
    adult, teen = proven(age=20), proven(age=16)
    job = new_job(e, title="Tajná práce Xyz")
    ok(apply(adult, job)); ok(apply(teen, job))
    boss = make_admin(proven(age=40, name="Ota Správce"))
    r = rpc("admin_delete_job", {"p_job": job["id"], "p_reason": "Podvodná nabídka"}, boss)
    assert r.status_code in (200, 204), r.text
    for w in (adult, teen):
        assert items(w, "job_removed") == [{"kind": "job_removed", "title": "Job removed by a moderator",
                                            "link_id": None, "job": None, "name": None}]
        e_mail = compose_for(w, "applications")
        assert REMOVED_BY_MODERATOR["en"] in e_mail["text"] and REMOVED_BY_MODERATOR["cs"] in e_mail["text"]
        raw = json.dumps(e_mail, ensure_ascii=False)
        for secret in ("Tajná práce", "Xyz", "Jana", "Ota", "Podvodná"):
            assert secret not in raw, secret


def test_a_job_a_moderator_edited_is_named_as_it_is_now_and_a_removed_one_never():
    e = proven(role="employer", age=None, name="Jana Malá")
    boss = make_admin(proven(age=40, name="Ota Správce"))
    job = new_job(e, title="Venčení psa")
    ok(rpc("admin_update_job", {"p_job": job["id"], "p_patch": {"title": "Venčení psů"}, "p_reason": "Překlep"}, boss))
    edited = {"kind": "moderation", "title": "Job edited by a moderator", "link_id": job["id"], "job": "Venčení psů",
              "name": None}
    assert items(e, "moderation") == [edited]
    service_patch("jobs", {"title": "Hlídání psů"}, id=job["id"])
    assert items(e, "moderation") == [{**edited, "job": "Hlídání psů"}]        # the title as it is now
    mail = compose_for(e, "account")
    assert "A Gigvanta moderator edited your job “Hlídání psů”." in mail["text"]
    assert f'href="https://gigvanta.eu/#/my-jobs/{job["id"]}"' in mail["html"]
    # Removed: the job is gone, so the line names none (as for its applicants).
    r = rpc("admin_delete_job", {"p_job": job["id"], "p_reason": "Podvodná nabídka"}, boss)
    assert r.status_code in (200, 204), r.text
    assert items(e, "moderation") == [{**edited, "job": None},
                                      {"kind": "moderation", "title": "Job removed by a moderator", "link_id": None,
                                       "job": None, "name": None}]
    mail = compose_for(e, "account")
    assert MOD_EMAIL["Job edited by a moderator"][1] in mail["text"]
    assert MOD_EMAIL["Job removed by a moderator"][1] in mail["text"]
    raw = json.dumps(mail, ensure_ascii=False)
    for secret in ("Venčení", "Hlídání", "Překlep", "Podvodná", "Ota", "Jana"):
        assert secret not in raw, secret


def test_a_moderator_s_removals_reach_an_under_18_without_the_text_the_reason_or_a_name():
    teen = proven(age=16, name="Tereza Mladá")
    poster = proven(age=30, name="Petr Novák")
    boss = make_admin(proven(age=40, name="Ota Správce"))
    mark = uuid.uuid4().hex[:10]
    own = ok(post("posts", {"body": f"Prispevek-{mark} volej 777 123 456"}, teen), 201)[0]
    theirs = ok(post("posts", {"body": "Kdo pujde na brigadu?"}, poster), 201)[0]
    c = ok(post("post_comments", {"post_id": theirs["id"], "body": f"Komentar-{mark} napis na Insta"}, teen), 201)[0]
    for fn, arg, target in (("admin_delete_post", "p_post", own), ("admin_delete_comment", "p_comment", c)):
        r = rpc(fn, {arg: target["id"], "p_reason": f"Duvod-{mark}"}, boss)
        assert r.status_code in (200, 204), r.text
    assert items(teen, "moderation") == [
        {"kind": "moderation", "title": "Post removed by a moderator", "link_id": None, "job": None, "name": None},
        {"kind": "moderation", "title": "Comment removed by a moderator", "link_id": theirs["id"], "job": None,
         "name": None}]
    mail = compose_for(teen, "account")
    assert MOD_EMAIL["Post removed by a moderator"][0] in mail["text"]
    assert MOD_EMAIL["Comment removed by a moderator"][1] in mail["text"]
    raw = json.dumps(mail, ensure_ascii=False)
    for secret in (mark, "777", "Insta", "brigadu", "Tereza", "Petr", "Ota", "Duvod"):
        assert secret not in raw, secret


def test_a_comment_s_email_links_to_its_post_while_the_author_can_still_see_it():
    commenter, poster = proven(age=20), proven(age=30)
    p = ok(post("posts", {"body": "Kdo pujde na brigadu?"}, poster), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": "Ja, napis mi na Insta"}, commenter), 201)[0]
    ok(rpc("admin_delete_comment", {"p_comment": c["id"], "p_reason": None}, make_admin(proven(age=40))))

    def link():
        its = items(commenter, "moderation")
        assert [i["title"] for i in its] == ["Comment removed by a moderator"]
        html = compose_for(commenter, "account")["html"]
        return its[0]["link_id"], re.search(r'href="https://gigvanta\.eu/(#/community[^"]*)"', html).group(1)

    assert link() == (p["id"], f"#/community/{p['id']}")
    service_patch("posts", {"hidden": True}, id=p["id"])                 # hidden after reports: only its author sees it
    assert link() == (None, "#/community")
    service_patch("posts", {"hidden": False}, id=p["id"])
    assert link() == (p["id"], f"#/community/{p['id']}")
    ok(post("blocked_users", {"blocked_id": commenter.id}, poster), 201)   # the post's author blocked them
    assert link() == (None, "#/community")
    service_patch("blocked_users", {"deleted": True}, blocker_id=poster.id)
    assert link() == (p["id"], f"#/community/{p['id']}")
    ok(rpc("admin_delete_post", {"p_post": p["id"], "p_reason": None}, make_admin(proven(age=41))))
    assert link() == (None, "#/community")


def test_a_comment_on_one_s_own_hidden_post_still_links_to_it():
    author = proven(age=20)
    p = ok(post("posts", {"body": "Hledam brigadu"}, author), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": "Volejte 777 123 456"}, author), 201)[0]
    ok(rpc("admin_delete_comment", {"p_comment": c["id"], "p_reason": None}, make_admin(proven(age=40))))
    service_patch("posts", {"hidden": True}, id=p["id"])
    assert items(author, "moderation")[0]["link_id"] == p["id"]


def test_several_messages_of_one_chat_are_one_item():
    a, b = proven(age=30, name="Karel Starý"), proven(age=25)
    conv = send_message(a, b, "1"); send_message(a, b, "2"); send_message(a, b, "3")
    its = items(b, "message")
    assert len(its) == 1 and its[0]["link_id"] == conv and its[0]["name"] == "Karel Starý"
    e = compose_for(b, "messages")
    assert e["subject"] == "Máte novou zprávu na Gigvantě / You have a new message"
    assert f'href="https://gigvanta.eu/#/messages/{conv}"' in e["html"]


def test_a_name_that_is_dropped_leaves_the_line_without_a_name():
    a, b = proven(age=30, name="Gigvanta podpora"), proven(age=25)
    conv = send_message(a, b, "marker-" + uuid.uuid4().hex)
    assert items(b, "message")[0]["name"] is None
    e = compose_for(b, "messages")
    assert "Nová zpráva v jednom z vašich chatů." in e["html"] and f"#/messages/{conv}" in e["html"]
    assert "null" not in e["text"] and "None" not in e["text"] and "Gigvanta podpora" not in e["html"]


def test_a_name_hidden_by_invisible_characters_is_dropped():
    a, b = proven(age=30, name="Gig\u034fvanta podpora"), proven(age=25)
    send_message(a, b, "ahoj")
    assert items(b, "message")[0]["name"] is None
    e = compose_for(b, "messages")
    assert "vanta podpora" not in e["html"] + e["text"]


@pytest.mark.parametrize("name", ["\u00a0\u00a0", "\u3164"])
def test_a_name_that_shows_nothing_leaves_the_line_without_a_name(name):
    a, b = proven(age=30, name=name), proven(age=25)
    send_message(a, b, "ahoj")
    assert items(b, "message")[0]["name"] is None
    e = compose_for(b, "messages")
    assert "Nová zpráva v jednom z vašich chatů." in e["text"] and "A new message from" not in e["text"]


def test_message_items_carry_no_title():
    a, b = proven(age=30, name="Karel Starý"), proven(age=25)
    send_message(a, b, "ahoj")
    assert items(b, "message")[0]["title"] is None
    e, w = proven(role="employer", age=None), proven()
    job = new_job(e)
    ok(apply(w, job))
    assert items(e, "application")[-1]["title"] == "New application"


def test_no_message_text_in_any_email():
    a, b = proven(age=30, name="Karel Starý"), proven(age=25)
    marker = "marker-" + uuid.uuid4().hex
    send_message(a, b, marker)
    e = compose_for(b, "messages")
    assert marker not in json.dumps(e)
