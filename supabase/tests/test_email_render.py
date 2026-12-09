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
