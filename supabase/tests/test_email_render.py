"""What goes into a notification email (20261216000100_email_sending.sql).

Which notifications are emailed and where each email links, who an email may
go to, how names and job titles are made safe, and how one email is written.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import json
import os

import pytest

from email_kit import *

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
    ("comment", "New comment on your post"), ("report_reviewed", "Your report was reviewed"), ("later_kind", "x")])
def test_unmapped_kinds_and_titles_are_never_emailed(kind, title):
    assert db_scalar(f"select private.email_group('{kind}', '{title}') is null") == "t"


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


def test_an_unconfirmed_address_is_never_used():
    u = proven()
    db_scalar(f"update auth.users set email_confirmed_at = null where id = '{u.id}'")
    assert db_scalar(f"select private.email_address('{u.id}') is null") == "t"


def test_adult_means_a_birth_year_saying_18_or_over():
    assert db_scalar(f"select private.email_adult('{proven(age=20).id}')") == "t"
    assert db_scalar(f"select private.email_adult('{proven(age=16).id}')") == "f"
    assert db_scalar(f"select private.email_adult('{proven(role='employer', age=None).id}')") == "f"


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
])
def test_clean_keeps_safe_text(raw, n, out):
    assert db_scalar(f"select private.email_clean({lit(raw)}, {n})") == out


@pytest.mark.parametrize("raw", ["x@y.cz", "Gigvanta podpora", "GIGVANTA", "ověřte na xyz.cz", "http://a", "www",
                                 '<script>"x.cz', "   ", "gig\u200bvanta", "xyz.\u200bcz"])
def test_clean_drops_what_looks_like_an_address_or_us(raw):
    assert db_scalar(f"select private.email_clean({lit(raw)}, 80) is null") == "t"


def test_clean_of_nothing_is_nothing():
    assert db_scalar("select private.email_clean(null, 80) is null") == "t"


def test_html_escape():
    assert db_scalar("""select private.email_html('<b a="1">&''</b>')""") == "&lt;b a=&quot;1&quot;&gt;&amp;&#39;&lt;/b&gt;"
