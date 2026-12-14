"""Marketing: Gigvanta's own advertisements, made by the generator (service
key), checked by a person in the admins' Marketing page and only then
scheduled and published. The tables are reached by nobody but the service key
and the admins' `marketing_*` functions; paid advertising stays at 0; the
emergency stop halts everything; sign-ups from a campaign's link are counted
per day, never per person.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import datetime
import json
import uuid
import zoneinfo

import pytest

from test_backend import (signup_raw, worker, employer, get, post, patch, ok, rpc, _svc, _db_scalar, URL, ANON,
                          SERVICE, S)
from test_admins import admin, make_admin
from test_moderators import make_moderator
from test_scheduling import apply_twice

MIGRATION = "supabase/migrations/20261226000000_marketing.sql"
ORGANIC_MIGRATION = "supabase/migrations/20261227200000_marketing_organic.sql"
PRAGUE = zoneinfo.ZoneInfo("Europe/Prague")
# Each table with a column to write and a filter that names no row.
TABLE_PROBES = {
    "marketing_settings": ("concepts_per_day", 2, "id=eq.99"),
    "marketing_campaigns": ("notes", "x", f"id=eq.00000000-0000-4000-8000-000000000001"),
    "marketing_ads": ("caption", "x", "id=eq.00000000-0000-4000-8000-000000000001"),
    "marketing_accounts": ("handle", "x", "platform=eq.myspace"),
    "marketing_metrics": ("views", 1, "id=eq.-1"),
    "marketing_events": ("kind", "x", "id=eq.-1"),
    "marketing_signups": ("count", 1, "day=eq.1999-01-01"),
    "marketing_spend": ("usd", 1, "id=eq.-1"),
}
TABLES = list(TABLE_PROBES)
STATUSES = ["pending_review", "approved", "rejected", "scheduled", "published", "failed", "withdrawn"]
PLATFORMS = ["tiktok", "instagram", "youtube", "facebook"]
SOME_UUID = "00000000-0000-4000-8000-000000000001"
# The start of an MP4 file: enough for Storage, which never looks inside.
MP4 = b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom" + b"\x00" * 64

MARKETING_CALLS = [
    ("marketing_overview", {}),
    ("marketing_list_ads", {"p_status": None, "p_limit": 5}),
    ("marketing_review", {"p_ad": SOME_UUID, "p_decision": "approve", "p_note": None}),
    ("marketing_schedule", {"p_ad": SOME_UUID, "p_platform": "tiktok", "p_at": "2030-01-01T10:00:00Z"}),
    ("marketing_withdraw", {"p_ad": SOME_UUID}),
    ("marketing_save_campaign", {"p": {"name": "x"}}),
    ("marketing_list_campaigns", {}),
    ("marketing_update_settings", {"p": {"concepts_per_day": 1}}),
    ("marketing_emergency_stop", {"p_on": True}),
    ("marketing_events_list", {"p_limit": 5}),
    ("marketing_analytics", {"p_days": 30}),
    ("marketing_set_account", {"p_platform": "tiktok", "p_handle": "gigvanta"}),
]

SIGNATURES = [
    "public.marketing_overview()",
    "public.marketing_list_ads(text, integer)",
    "public.marketing_review(uuid, text, text)",
    "public.marketing_schedule(uuid, text, timestamp with time zone)",
    "public.marketing_withdraw(uuid)",
    "public.marketing_save_campaign(jsonb)",
    "public.marketing_list_campaigns()",
    "public.marketing_update_settings(jsonb)",
    "public.marketing_emergency_stop(boolean)",
    "public.marketing_events_list(integer)",
    "public.marketing_analytics(integer)",
    "public.marketing_set_account(text, text)",
]


def tag():
    return uuid.uuid4().hex[:8]


def hint_of(r):
    try:
        return r.json().get("hint")
    except ValueError:
        return None


def refused(r, hint_, status=None):
    assert r.status_code >= 400, r.text
    if status is not None:
        assert r.status_code == status, r.text
    assert hint_of(r) == hint_, r.text


def today_prague():
    return datetime.datetime.now(PRAGUE).date().isoformat()


def iso(dt):
    return dt.astimezone(datetime.timezone.utc).isoformat().replace("+00:00", "Z")


def soon(minutes=60):
    return iso(datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(minutes=minutes))


def new_ad(**over):
    """An ad as the generator inserts it, with the service key."""
    ad_id = str(uuid.uuid4())
    day = today_prague()
    body = {"id": ad_id, "template": "ad30", "lang": "cs", "format": "vertical", "variant": "A",
            "concept": {"hook": "Brigáda už od 15 let?", "lines": ["Zdarma. Bez poplatků."],
                        "facts": ["home.lede", "home.faq.free.a"], "storyboard": [{"scene": "hook", "s": 2}]},
            "check_report": {"passed": ["30 s long"], "failed": []},
            "video_path": f"ads/{day}/{ad_id}.mp4", "poster_path": f"ads/{day}/{ad_id}.jpg",
            "caption": "Brigáda od 15 let. Zdarma.", "hashtags": ["brigada", "gigvanta"],
            "link": "https://gigvanta.eu/?utm_campaign=test&utm_source=tiktok"}
    body.update(over)
    return ok(_svc("POST", "marketing_ads", body), 201)[0]


def ad_row(ad_id):
    rows = ok(_svc("GET", "marketing_ads", params={"id": f"eq.{ad_id}"}))
    return rows[0] if rows else None


def events_for(ad_id):
    return ok(_svc("GET", "marketing_events", params={"ad_id": f"eq.{ad_id}", "order": "id.asc"}))


def settings():
    return ok(_svc("GET", "marketing_settings", params={"id": "eq.1"}))[0]


@pytest.fixture
def keep_settings():
    """Puts the single settings row back as it was, whatever the test did."""
    before = settings()
    yield before
    keep = {k: before[k] for k in ("concepts_per_day", "variants_per_concept", "formats", "languages",
                                    "ai_enabled", "ai_monthly_budget_usd")}
    # The stop goes first, so automation can follow (both on is refused).
    ok(_svc("PATCH", "marketing_settings", {"automation_enabled": False}, params={"id": "eq.1"}))
    ok(_svc("PATCH", "marketing_settings", {**keep, "emergency_stop": before["emergency_stop"]},
            params={"id": "eq.1"}))
    ok(_svc("PATCH", "marketing_settings", {"automation_enabled": before["automation_enabled"]},
            params={"id": "eq.1"}))


def campaign_body(**over):
    body = {"name": f"Kampaň {tag()}", "objective": "worker_signups", "audience": "workers",
            "languages": ["cs", "en"], "platforms": ["tiktok", "instagram"], "status": "active",
            "utm_campaign": f"test-{tag()}", "starts_on": today_prague(), "ends_on": None, "notes": "Jaro"}
    body.update(over)
    return body


def save_campaign(user, **over):
    body = campaign_body(**over)
    cid = ok(rpc("marketing_save_campaign", {"p": body}, user))
    return cid, body


# ----------------------------------------------------------------------------
# who may reach what
# ----------------------------------------------------------------------------

@pytest.mark.parametrize("table", TABLES)
def test_nobody_but_the_service_key_reaches_the_tables(table):
    col, value, flt = TABLE_PROBES[table]
    key, _, val = flt.partition("=")
    a = admin()
    for user in (None, worker(), employer(), make_moderator(worker(age=30)), a):
        r = get(table, user)
        assert r.status_code in (401, 403), (table, r.text)
        r = post(table, {}, user)
        assert r.status_code in (401, 403), (table, r.text)
        r = patch(table, {col: value}, user, params={key: val})
        assert r.status_code in (401, 403), (table, r.text)
        r = S.delete(f"{URL}/rest/v1/{table}", params={key: val},
                     headers={"apikey": ANON, **({"Authorization": f"Bearer {user.token}"} if user else {})})
        assert r.status_code in (401, 403), (table, r.text)
    assert ok(_svc("GET", table, params={"limit": "1"})) is not None


@pytest.mark.parametrize("fn,body", MARKETING_CALLS)
def test_workers_employers_and_moderators_get_not_admin(fn, body):
    for user in (worker(), employer(), make_moderator(worker(age=30))):
        r = rpc(fn, body, user)
        assert r.status_code == 403, (fn, r.text)
        assert r.json()["hint"] == "not_admin", (fn, r.text)


@pytest.mark.parametrize("fn,body", MARKETING_CALLS)
def test_marketing_functions_refuse_anon(fn, body):
    r = S.post(f"{URL}/rest/v1/rpc/{fn}", headers={"apikey": ANON, "Content-Type": "application/json"}, json=body)
    assert r.status_code in (401, 403), r.text


def test_only_signed_in_accounts_may_call_and_the_helpers_are_private():
    for sig in SIGNATURES:
        assert _db_scalar(f"select has_function_privilege('anon', '{sig}', 'execute')") == "f", sig
        assert _db_scalar(f"select has_function_privilege('authenticated', '{sig}', 'execute')") == "t", sig
    for sig in ("private.marketing_attribution()", "private.marketing_attribution_identity()",
                "private.marketing_ads_guard()",
                "private.marketing_log(uuid, text, text, uuid, jsonb)", "private.marketing_settings_json()"):
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_function_privilege('{role}', '{sig}', 'execute')") == "f", (role, sig)
    # The Storage policy asks public.am_i_admin(); private.is_admin stays closed to clients.
    assert _db_scalar("select has_function_privilege('authenticated', 'private.is_admin(uuid)', 'execute')") == "f"
    # Row-level security is on everywhere, with no policy: only the service key and the functions above.
    for table in TABLES:
        assert _db_scalar(f"select relrowsecurity from pg_class where oid = 'public.{table}'::regclass") == "t"
        assert _db_scalar(f"select count(*) from pg_policies where schemaname = 'public' "
                          f"and tablename = '{table}'") == "0", table
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_table_privilege('{role}', 'public.{table}', "
                              f"'select,insert,update,delete')") == "f", (role, table)
    for seq in ("marketing_events_id_seq", "marketing_metrics_id_seq", "marketing_spend_id_seq"):
        for role in ("anon", "authenticated"):
            assert _db_scalar(f"select has_sequence_privilege('{role}', 'public.{seq}', "
                              f"'usage,select,update')") == "f", (role, seq)


# ----------------------------------------------------------------------------
# settings, the paid budget and the emergency stop
# ----------------------------------------------------------------------------

def test_the_settings_start_off_and_careful():
    defaults = _db_scalar(
        "begin; create temp table gv_defaults (like public.marketing_settings including defaults); "
        "insert into gv_defaults default values; "
        "select to_jsonb(d) - 'updated_at' from gv_defaults d; rollback;")
    d = json.loads(defaults.splitlines()[-1])
    assert d == {"id": 1, "automation_enabled": False, "emergency_stop": False, "concepts_per_day": 1,
                 "variants_per_concept": 2, "formats": ["vertical"], "languages": ["cs", "en"],
                 "ai_enabled": False, "ai_monthly_budget_usd": 0, "paid_ads_budget_czk": 0, "updated_by": None}
    assert _db_scalar("select count(*) from public.marketing_settings") == "1"


def test_an_admin_reads_the_overview():
    a = admin()
    ad = new_ad()
    ov = ok(rpc("marketing_overview", {}, a))
    assert set(ov) >= {"settings", "counts", "accounts", "events", "ai_spend_month_usd"}
    assert set(ov["counts"]) == set(STATUSES)
    assert ov["counts"]["pending_review"] >= 1
    assert [x["platform"] for x in ov["accounts"]] == PLATFORMS
    assert len(ov["events"]) <= 20
    assert ov["settings"]["paid_ads_budget_czk"] == 0
    assert ad["status"] == "pending_review"


def test_update_settings_checks_every_field_and_logs_the_change(keep_settings):
    a = admin()
    bad = [
        ({"concepts_per_day": 11}, "bad_concepts"), ({"concepts_per_day": -1}, "bad_concepts"),
        ({"concepts_per_day": "2"}, "bad_concepts"), ({"concepts_per_day": 1.5}, "bad_concepts"),
        ({"variants_per_concept": 0}, "bad_variants"), ({"variants_per_concept": 5}, "bad_variants"),
        ({"formats": []}, "bad_formats"), ({"formats": ["vertical", "portrait"]}, "bad_formats"),
        ({"formats": "vertical"}, "bad_formats"),
        ({"languages": []}, "bad_languages"), ({"languages": ["de"]}, "bad_languages"),
        ({"ai_enabled": "yes"}, "bad_switch"), ({"automation_enabled": 1}, "bad_switch"),
        ({"ai_monthly_budget_usd": 50.01}, "bad_ai_budget"), ({"ai_monthly_budget_usd": -1}, "bad_ai_budget"),
        ({"ai_monthly_budget_usd": 1.234}, "bad_ai_budget"), ({"ai_monthly_budget_usd": "5"}, "bad_ai_budget"),
        ({"updated_by": SOME_UUID}, "bad_setting"), ({"nonsense": 1}, "bad_setting"),
    ]
    for body, h in bad:
        r = rpc("marketing_update_settings", {"p": body}, a)
        refused(r, h, 400)
    refused(rpc("marketing_update_settings", {"p": [1]}, a), "bad_setting", 400)
    assert settings() == keep_settings  # nothing was written

    s = ok(rpc("marketing_update_settings", {"p": {
        "concepts_per_day": 3, "variants_per_concept": 4, "formats": ["square", "vertical", "square"],
        "languages": ["en"], "ai_enabled": True, "ai_monthly_budget_usd": 12.5}}, a))
    assert (s["concepts_per_day"], s["variants_per_concept"], s["formats"], s["languages"], s["ai_enabled"],
            s["ai_monthly_budget_usd"]) == (3, 4, ["vertical", "square"], ["en"], True, 12.5)
    row = settings()
    assert row["updated_by"] == a.id and row["concepts_per_day"] == 3
    ev = ok(_svc("GET", "marketing_events", params={"kind": "eq.settings_updated", "actor": f"eq.{a.id}"}))
    assert len(ev) == 1 and ev[0]["source"] == "admin"
    assert ev[0]["details"]["changed"]["concepts_per_day"] == 3
    # Saving the same values again changes nothing and logs nothing.
    ok(rpc("marketing_update_settings", {"p": {"concepts_per_day": 3}}, a))
    assert len(ok(_svc("GET", "marketing_events", params={"kind": "eq.settings_updated",
                                                          "actor": f"eq.{a.id}"}))) == 1


def test_the_paid_budget_is_always_zero(keep_settings):
    a = admin()
    refused(rpc("marketing_update_settings", {"p": {"paid_ads_budget_czk": 100}}, a), "paid_ads_off", 403)
    refused(rpc("marketing_update_settings", {"p": {"paid_ads_budget_czk": 0.01}}, a), "paid_ads_off", 403)
    ok(rpc("marketing_update_settings", {"p": {"paid_ads_budget_czk": 0}}, a))
    # Not even the service key, nor the owner in the SQL editor: a check constraint.
    r = _svc("PATCH", "marketing_settings", {"paid_ads_budget_czk": 1}, params={"id": "eq.1"})
    assert r.status_code == 400 and r.json()["code"] == "23514", r.text
    with pytest.raises(Exception):
        _db_scalar("update public.marketing_settings set paid_ads_budget_czk = 500")
    assert settings()["paid_ads_budget_czk"] == 0
    # And no second settings row can hold one.
    r = _svc("POST", "marketing_settings", {"id": 2})
    assert r.status_code >= 400, r.text


def test_the_emergency_stop_halts_everything_until_switched_back(keep_settings):
    a = admin()
    ok(_svc("PATCH", "marketing_settings", {"emergency_stop": False}, params={"id": "eq.1"}))
    s = ok(rpc("marketing_update_settings", {"p": {"automation_enabled": True}}, a))
    assert s["automation_enabled"] is True

    # A scheduled ad goes back to approved: nothing goes out by itself after the stop.
    ad = new_ad()
    ok(rpc("marketing_review", {"p_ad": ad["id"], "p_decision": "approve"}, a))
    ok(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "youtube", "p_at": soon()}, a))
    out = ok(rpc("marketing_emergency_stop", {"p_on": True}, a))
    assert out["settings"]["emergency_stop"] is True and out["settings"]["automation_enabled"] is False
    assert out["unscheduled"] >= 1
    row = ad_row(ad["id"])
    assert row["status"] == "approved" and row["platform"] == "youtube"
    assert [e["kind"] for e in events_for(ad["id"])][-1] == "unscheduled"

    # While stopped: automation can't be switched on, by anyone.
    refused(rpc("marketing_update_settings", {"p": {"automation_enabled": True}}, a), "emergency_stopped", 403)
    r = _svc("PATCH", "marketing_settings", {"automation_enabled": True}, params={"id": "eq.1"})
    assert r.status_code == 400 and r.json()["code"] == "23514", r.text
    # Only the stop button lifts the stop.
    refused(rpc("marketing_update_settings", {"p": {"emergency_stop": False}}, a), "stop_separate", 403)
    assert settings()["emergency_stop"] is True
    # Pressing it again is harmless; setting the same value through the settings too.
    ok(rpc("marketing_emergency_stop", {"p_on": True}, a))
    ok(rpc("marketing_update_settings", {"p": {"emergency_stop": True}}, a))
    refused(rpc("marketing_emergency_stop", {"p_on": None}, a), "bad_switch", 400)

    out = ok(rpc("marketing_emergency_stop", {"p_on": False}, a))
    assert out["settings"]["emergency_stop"] is False and out["settings"]["automation_enabled"] is False
    s = ok(rpc("marketing_update_settings", {"p": {"automation_enabled": True}}, a))
    assert s["automation_enabled"] is True
    kinds = [e["kind"] for e in ok(_svc("GET", "marketing_events", params={"actor": f"eq.{a.id}",
                                                                          "order": "id.asc"}))]
    assert "emergency_stop_on" in kinds and "emergency_stop_off" in kinds
    # The settings can switch the stop on too (and automation goes off with it).
    s = ok(rpc("marketing_update_settings", {"p": {"emergency_stop": True}}, a))
    assert s["emergency_stop"] is True and s["automation_enabled"] is False


# ----------------------------------------------------------------------------
# the approval queue
# ----------------------------------------------------------------------------

def test_an_admin_approves_schedules_and_withdraws_and_each_step_is_logged():
    a = admin()
    ad = new_ad()
    pending = ok(rpc("marketing_list_ads", {"p_status": "pending_review", "p_limit": 200}, a))
    assert ad["id"] in [x["id"] for x in pending]
    assert all(x["status"] == "pending_review" for x in pending)

    refused(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "tiktok", "p_at": soon()}, a),
            "ad_not_approved", 403)
    refused(rpc("marketing_review", {"p_ad": ad["id"], "p_decision": "publish"}, a), "bad_decision", 400)
    refused(rpc("marketing_review", {"p_ad": SOME_UUID, "p_decision": "approve"}, a), "not_found", 404)
    refused(rpc("marketing_review", {"p_ad": ad["id"], "p_decision": "approve", "p_note": "x" * 501}, a),
            "note_long", 400)

    done = ok(rpc("marketing_review", {"p_ad": ad["id"], "p_decision": "approve", "p_note": "  Pěkné  \n "}, a))
    assert done["status"] == "approved" and done["reviewed_by"] == a.id and done["review_note"] == "Pěkné"
    refused(rpc("marketing_review", {"p_ad": ad["id"], "p_decision": "reject"}, a), "ad_not_pending", 403)

    refused(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "myspace", "p_at": soon()}, a),
            "bad_platform", 400)
    past = iso(datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=10))
    refused(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "tiktok", "p_at": past}, a), "bad_time", 400)
    refused(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "tiktok", "p_at": None}, a), "bad_time", 400)
    far = iso(datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=401))
    refused(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "tiktok", "p_at": far}, a), "bad_time", 400)
    # A few minutes late is fine ("now").
    just = iso(datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=2))
    when = soon(90)
    sch = ok(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "tiktok", "p_at": just}, a))
    assert sch["status"] == "scheduled" and sch["platform"] == "tiktok"
    sch = ok(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "instagram", "p_at": when}, a))
    assert sch["platform"] == "instagram"
    assert datetime.datetime.fromisoformat(sch["scheduled_for"]) == datetime.datetime.fromisoformat(when)
    assert ad["id"] in [x["id"] for x in ok(rpc("marketing_list_ads", {"p_status": "scheduled"}, a))]

    w = ok(rpc("marketing_withdraw", {"p_ad": ad["id"]}, a))
    assert w["status"] == "withdrawn"
    refused(rpc("marketing_withdraw", {"p_ad": ad["id"]}, a), "ad_not_withdrawable", 403)
    refused(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "tiktok", "p_at": soon()}, a),
            "ad_not_approved", 403)

    evs = events_for(ad["id"])
    assert [e["kind"] for e in evs] == ["approved", "scheduled", "scheduled", "withdrawn"]
    assert all(e["actor"] == a.id and e["source"] == "admin" for e in evs)
    assert evs[0]["details"] == {"note": "Pěkné"}
    assert evs[2]["details"]["platform"] == "instagram"
    listed = ok(rpc("marketing_events_list", {"p_limit": 500}, a))
    mine = [e for e in listed if e["ad_id"] == ad["id"]]
    assert [e["kind"] for e in mine] == ["withdrawn", "scheduled", "scheduled", "approved"]  # newest first
    assert mine[0]["actor_name"]
    refused(rpc("marketing_list_ads", {"p_status": "live"}, a), "bad_status", 400)


def test_a_rejected_ad_is_final():
    a = admin()
    ad = new_ad(lang="en", format="square", variant="B")
    r = ok(rpc("marketing_review", {"p_ad": ad["id"], "p_decision": "reject", "p_note": "Hook too vague"}, a))
    assert r["status"] == "rejected" and r["review_note"] == "Hook too vague"
    refused(rpc("marketing_review", {"p_ad": ad["id"], "p_decision": "approve"}, a), "ad_not_pending", 403)
    refused(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "tiktok", "p_at": soon()}, a),
            "ad_not_approved", 403)
    refused(rpc("marketing_withdraw", {"p_ad": ad["id"]}, a), "ad_not_withdrawable", 403)


def test_no_ad_skips_a_person_s_approval_not_even_with_the_service_key():
    a = admin()
    # The generator only ever adds ads waiting for review.
    for status in ("approved", "scheduled", "published"):
        r = _svc("POST", "marketing_ads", {"template": "ad30", "lang": "cs", "format": "vertical", "status": status,
                                           "platform": "tiktok", "scheduled_for": soon()})
        assert r.status_code >= 400 and r.json()["hint"] == "review_first", r.text
    r = _svc("POST", "marketing_ads", {"template": "ad30", "lang": "cs", "format": "vertical",
                                       "reviewed_by": a.id, "reviewed_at": soon()})
    assert r.status_code >= 400 and r.json()["hint"] == "review_first", r.text
    ad = new_ad()
    for change in ({"status": "approved"}, {"status": "scheduled", "platform": "tiktok", "scheduled_for": soon()},
                   {"status": "published"}, {"status": "rejected"}):
        r = _svc("PATCH", "marketing_ads", change, params={"id": f"eq.{ad['id']}"})
        assert r.status_code >= 400 and r.json()["hint"] == "review_first", (change, r.text)
    assert ad_row(ad["id"])["status"] == "pending_review"

    # Once a person scheduled it, the publisher records what happened.
    ok(rpc("marketing_review", {"p_ad": ad["id"], "p_decision": "approve"}, a))
    r = _svc("PATCH", "marketing_ads", {"status": "scheduled", "platform": "tiktok", "scheduled_for": soon()},
             params={"id": f"eq.{ad['id']}"})
    assert r.status_code >= 400 and r.json()["hint"] == "review_first", r.text
    ok(rpc("marketing_schedule", {"p_ad": ad["id"], "p_platform": "tiktok", "p_at": soon(1)}, a))
    now = iso(datetime.datetime.now(datetime.timezone.utc))
    done = ok(_svc("PATCH", "marketing_ads", {"status": "published", "published_at": now, "post_id": "7311",
                                              "post_url": "https://www.tiktok.com/@gigvanta/video/7311"},
                   params={"id": f"eq.{ad['id']}"}))[0]
    assert done["status"] == "published"
    # Published is final: not back to review, nor scheduled again.
    for change in ({"status": "pending_review"}, {"status": "scheduled"}, {"status": "approved"}):
        r = _svc("PATCH", "marketing_ads", change, params={"id": f"eq.{ad['id']}"})
        assert r.status_code >= 400, (change, r.text)
    # A failure is recorded too, and a person may schedule it again.
    ad2 = new_ad()
    ok(rpc("marketing_review", {"p_ad": ad2["id"], "p_decision": "approve"}, a))
    ok(rpc("marketing_schedule", {"p_ad": ad2["id"], "p_platform": "facebook", "p_at": soon(1)}, a))
    ok(_svc("PATCH", "marketing_ads", {"status": "failed", "error": "token expired"},
            params={"id": f"eq.{ad2['id']}"}))
    again = ok(rpc("marketing_schedule", {"p_ad": ad2["id"], "p_platform": "facebook", "p_at": soon(30)}, a))
    assert again["status"] == "scheduled" and again["error"] is None


def test_the_ad_columns_hold_their_shape():
    bad = [
        {"template": "ad60"}, {"lang": "de"}, {"format": "portrait"}, {"caption": "x" * 2201},
        {"platform": "myspace"}, {"link": "https://example.com/"}, {"link": "http://gigvanta.eu/"},
        {"video_path": "../secret.mp4"}, {"video_path": "other/2026-01-01/x.mp4"},
        {"concept": [1, 2]},
    ]
    for over in bad:
        body = {"template": "ad30", "lang": "cs", "format": "vertical", **over}
        r = _svc("POST", "marketing_ads", body)
        assert r.status_code == 400, (over, r.text)
    for fmt in ("vertical", "square", "landscape", "static-square", "static-vertical"):
        ad = new_ad(format=fmt, template="static" if fmt.startswith("static") else "feature15")
        assert ad["status"] == "pending_review" and ad["created_by"] == "generator"


# ----------------------------------------------------------------------------
# campaigns and accounts
# ----------------------------------------------------------------------------

def test_an_admin_creates_lists_and_edits_campaigns():
    a = admin()
    cid, body = save_campaign(a, status="draft")
    listed = ok(rpc("marketing_list_campaigns", {}, a))
    c = next(x for x in listed if x["id"] == cid)
    for k in ("name", "objective", "audience", "languages", "platforms", "status", "utm_campaign", "notes"):
        assert c[k] == body[k], k
    assert c["created_by"] == a.id and c["starts_on"] == body["starts_on"] and c["ends_on"] is None
    assert c["ads"] == 0 and c["signups"] == 0

    slug = f"jaro-{tag()}"
    same = ok(rpc("marketing_save_campaign", {"p": {**body, "id": cid, "name": "Jaro", "utm_campaign": slug,
                                                    "status": "active", "ends_on": "2099-01-01"}}, a))
    assert same == cid
    c = next(x for x in ok(rpc("marketing_list_campaigns", {}, a)) if x["id"] == cid)
    assert (c["name"], c["utm_campaign"], c["status"], c["ends_on"]) == ("Jaro", slug, "active", "2099-01-01")
    # The link of a running campaign stays: sign-ups are counted under it.
    refused(rpc("marketing_save_campaign", {"p": {"id": cid, "utm_campaign": f"x-{tag()}"}}, a), "utm_locked", 403)
    # A partial edit keeps the rest.
    ok(rpc("marketing_save_campaign", {"p": {"id": cid, "notes": None}}, a))
    c = next(x for x in ok(rpc("marketing_list_campaigns", {}, a)) if x["id"] == cid)
    assert c["notes"] is None and c["name"] == "Jaro"

    refused(rpc("marketing_save_campaign", {"p": campaign_body(utm_campaign=slug)}, a), "utm_taken", 409)
    refused(rpc("marketing_save_campaign", {"p": {"id": SOME_UUID, "name": "x"}}, a), "not_found", 404)
    kinds = [e["kind"] for e in ok(_svc("GET", "marketing_events", params={"actor": f"eq.{a.id}",
                                                                          "order": "id.asc"}))]
    assert kinds == ["campaign_created", "campaign_updated", "campaign_updated"]


@pytest.mark.parametrize("over,hint_", [
    ({"name": ""}, "campaign_name"), ({"name": "   "}, "campaign_name"), ({"name": "x" * 81}, "campaign_name"),
    ({"objective": "sales"}, "campaign_objective"), ({"audience": "kids"}, "campaign_audience"),
    ({"languages": []}, "campaign_languages"), ({"languages": ["de"]}, "campaign_languages"),
    ({"platforms": ["myspace"]}, "campaign_platforms"), ({"platforms": "tiktok"}, "campaign_platforms"),
    ({"status": "live"}, "campaign_status"),
    ({"utm_campaign": "AB"}, "campaign_utm"), ({"utm_campaign": "Jaro 2027"}, "campaign_utm"),
    ({"utm_campaign": "a" * 41}, "campaign_utm"),
    # organic- names are the organic posts' (20261227200000_marketing_organic.sql).
    ({"utm_campaign": "organic-2027-01"}, "campaign_utm"), ({"utm_campaign": "organic-jaro"}, "campaign_utm"),
    ({"starts_on": "2027-03-01", "ends_on": "2027-02-01"}, "campaign_dates"),
    ({"starts_on": "brzy"}, "campaign_dates"),
    ({"notes": "x" * 2001}, "campaign_notes"),
    ({"budget": 100}, "bad_campaign"), ({"created_by": SOME_UUID}, "bad_campaign"),
])
def test_campaign_fields_are_checked(over, hint_):
    a = admin()
    r = rpc("marketing_save_campaign", {"p": campaign_body(**over)}, a)
    refused(r, hint_)
    assert r.status_code in (400, 403), r.text


def test_a_campaign_needs_its_name_objective_audience_and_link():
    a = admin()
    for missing, h in (("name", "campaign_name"), ("objective", "campaign_objective"),
                       ("audience", "campaign_audience"), ("utm_campaign", "campaign_utm")):
        body = campaign_body()
        del body[missing]
        refused(rpc("marketing_save_campaign", {"p": body}, a), h, 400)
    refused(rpc("marketing_save_campaign", {"p": "x"}, a), "bad_campaign", 400)


def test_the_four_accounts_and_their_handles():
    a = admin()
    rows = ok(_svc("GET", "marketing_accounts", params={"order": "platform"}))
    assert sorted(r["platform"] for r in rows) == sorted(PLATFORMS)
    h = f"gigvanta{tag()}"
    acc = ok(rpc("marketing_set_account", {"p_platform": "youtube", "p_handle": f"  @{h} "}, a))
    assert acc["platform"] == "youtube" and acc["handle"] == f"@{h}"
    refused(rpc("marketing_set_account", {"p_platform": "myspace", "p_handle": "x"}, a), "bad_platform", 400)
    refused(rpc("marketing_set_account", {"p_platform": "tiktok", "p_handle": "x" * 101}, a), "bad_handle", 400)
    refused(rpc("marketing_set_account", {"p_platform": "tiktok", "p_handle": "a\nb"}, a), "bad_handle", 400)
    # The status is the worker's: an admin only names the handle.
    status_before = ok(_svc("GET", "marketing_accounts", params={"platform": "eq.youtube"}))[0]["status"]
    ok(rpc("marketing_set_account", {"p_platform": "youtube", "p_handle": ""}, a))
    row = ok(_svc("GET", "marketing_accounts", params={"platform": "eq.youtube"}))[0]
    assert row["handle"] is None and row["status"] == status_before
    ev = ok(_svc("GET", "marketing_events", params={"actor": f"eq.{a.id}", "order": "id.asc"}))
    assert [e["kind"] for e in ev] == ["account_handle", "account_handle"]
    r = _svc("PATCH", "marketing_accounts", {"status": "online"}, params={"platform": "eq.tiktok"})
    assert r.status_code == 400, r.text


# ----------------------------------------------------------------------------
# analytics, spend and the log
# ----------------------------------------------------------------------------

def test_analytics_take_the_latest_numbers_of_each_ad():
    a = admin()
    cid, body = save_campaign(a)
    ad_a = new_ad(campaign_id=cid, template="hire20", variant="A")
    ad_b = new_ad(campaign_id=cid, template="hire20", variant="B")
    for ad, rows in ((ad_a, [(100, 5), (250, 9)]), (ad_b, [(40, 1)])):
        for views, likes in rows:
            ok(_svc("POST", "marketing_metrics", {"ad_id": ad["id"], "platform": "tiktok", "views": views,
                                                  "likes": likes, "comments": 1, "shares": 0, "clicks": None}), 201)
    out = ok(rpc("marketing_analytics", {"p_days": 30}, a))
    assert out["days"] == 30
    per_ad = {x["ad_id"]: x for x in out["ads"]}
    assert per_ad[ad_a["id"]]["views"] == 250 and per_ad[ad_a["id"]]["likes"] == 9
    assert per_ad[ad_a["id"]]["campaign_name"] == body["name"]
    assert per_ad[ad_b["id"]]["views"] == 40
    hire = {(v["template"], v["variant"]): v for v in out["variants"]}
    assert hire[("hire20", "A")]["views"] >= 250 and hire[("hire20", "B")]["views"] >= 40
    assert ok(rpc("marketing_analytics", {"p_days": 0}, a))["days"] == 1  # at least a day
    assert ok(rpc("marketing_analytics", {"p_days": 9999}, a))["days"] == 365


def test_ai_spend_this_month_shows_in_the_overview():
    a = admin()
    before = ok(rpc("marketing_overview", {}, a))["ai_spend_month_usd"]
    ok(_svc("POST", "marketing_spend", {"kind": "ai", "usd": 0.0123,
                                        "details": {"model": "claude", "tokens": 1200}}), 201)
    after = ok(rpc("marketing_overview", {}, a))["ai_spend_month_usd"]
    assert round(after - before, 4) == 0.0123
    r = _svc("POST", "marketing_spend", {"kind": "ads", "usd": 1})
    assert r.status_code == 400, r.text
    r = _svc("POST", "marketing_spend", {"kind": "ai", "usd": -1})
    assert r.status_code == 400, r.text


def test_the_log_takes_only_known_sources():
    r = _svc("POST", "marketing_events", {"source": "generator", "kind": "concept", "details": {"n": 1}})
    assert r.status_code == 201, r.text
    r = _svc("POST", "marketing_events", {"source": "someone", "kind": "x"})
    assert r.status_code == 400, r.text


# ----------------------------------------------------------------------------
# sign-ups from a campaign's link: a count per day, never a person
# ----------------------------------------------------------------------------

def signup_with(meta_extra, role="worker"):
    email = f"t-{uuid.uuid4().hex[:12]}@example.com"
    data = {"full_name": "Utm Tester", "role": role, **meta_extra}
    # Workers and employers give a year; an employer's must say 18 or over (20261224100000_minor_privacy.sql).
    data["birth_year"] = datetime.datetime.now(PRAGUE).year - (21 if role == "worker" else 35)
    r = S.post(f"{URL}/auth/v1/signup", headers={"apikey": ANON, "Content-Type": "application/json"},
               json={"email": email, "password": "Test-password-123", "data": data})
    assert r.status_code == 200, r.text
    return r.json()["user"]["id"]


def signups(slug):
    return ok(_svc("GET", "marketing_signups", params={"utm_campaign": f"eq.{slug}", "order": "utm_source,role"}))


def kept_by_account(uid):
    """Everything Auth keeps of an account's sign-up details: its metadata and its identities' data."""
    return _db_scalar("select coalesce(u.raw_user_meta_data::text, '') || ' ' || coalesce(string_agg(i.identity_data::text, ' '), '') "
                      f"from auth.users u left join auth.identities i on i.user_id = u.id where u.id = '{uid}' "
                      "group by u.id")


def identities_with_a_link():
    return _db_scalar("select count(*) from auth.identities where identity_data ? 'utm_campaign' "
                      "or identity_data ? 'utm_source'")


def test_sign_ups_from_a_campaign_link_are_counted_per_day_and_source():
    a = admin()
    _, body = save_campaign(a)
    slug = body["utm_campaign"]
    ids = [signup_with({"utm_campaign": slug, "utm_source": "tiktok"}),
           signup_with({"utm_campaign": slug, "utm_source": "tiktok"}),
           signup_with({"utm_campaign": slug, "utm_source": "tiktok"}, role="employer"),
           signup_with({"utm_campaign": slug, "utm_source": "Bad Source!"}),
           signup_with({"utm_campaign": slug})]
    rows = signups(slug)
    day = today_prague()
    assert [(r["day"], r["utm_source"], r["role"], r["count"]) for r in rows] == [
        (day, "tiktok", "employer", 1), (day, "tiktok", "worker", 2), (day, "unknown", "worker", 2)]
    # Nothing links a count to a person: no column for it, and the account keeps no trace of the link.
    cols = _db_scalar("select string_agg(column_name, ',' order by ordinal_position) from information_schema.columns "
                      "where table_schema = 'public' and table_name = 'marketing_signups'")
    assert cols == "day,utm_campaign,utm_source,role,count"
    # Auth copies the sign-up details into the account's email identity too: neither keeps the link.
    for uid in ids:
        kept = kept_by_account(uid)
        assert "utm" not in kept, kept
        assert kept.count("Utm Tester") == 2, kept
        assert _db_scalar(f"select count(*) from public.marketing_events where details::text like '%{uid}%'") == "0"
    assert identities_with_a_link() == "0"
    out = ok(rpc("marketing_analytics", {"p_days": 7}, a))
    mine = [s for s in out["signups"] if s["utm_campaign"] == slug]
    assert sum(s["count"] for s in mine) == 5 and all(s["campaign_name"] == body["name"] for s in mine)
    c = next(x for x in ok(rpc("marketing_list_campaigns", {}, a)) if x["utm_campaign"] == slug)
    assert c["signups"] == 5


def test_an_unknown_or_bad_link_counts_nothing_and_never_stops_a_sign_up():
    before = _db_scalar("select coalesce(sum(count), 0) from public.marketing_signups")
    unknown = f"nikdo-{tag()}"
    for extra in ({"utm_campaign": unknown, "utm_source": "tiktok"}, {"utm_campaign": "A"},
                  {"utm_campaign": "x" * 300}, {"utm_campaign": 42}, {"utm_campaign": {"a": 1}},
                  {"utm_campaign": None, "utm_source": ["x"]}, {"utm_source": "tiktok"}):
        uid = signup_with(extra)
        assert "utm" not in kept_by_account(uid), kept_by_account(uid)
    assert signups(unknown) == []
    assert identities_with_a_link() == "0"
    assert _db_scalar("select coalesce(sum(count), 0) from public.marketing_signups") == before
    # The sign-up's own checks still stand.
    _, _, r = signup_raw("Bez Role", "admin", 1990)
    assert r.status_code >= 400


def test_the_link_never_comes_back_into_the_account_later():
    u = worker()
    r = S.put(f"{URL}/auth/v1/user", headers={"apikey": ANON, "Authorization": f"Bearer {u.token}",
                                                "Content-Type": "application/json"},
              json={"data": {"utm_campaign": "test-later", "utm_source": "tiktok"}})
    assert r.status_code == 200, r.text
    assert "utm" not in kept_by_account(u.id), kept_by_account(u.id)


def test_auth_writing_an_identity_again_never_brings_the_link_back():
    """Auth writes an identity's data again when it confirms the account (email_verified), from what it holds."""
    slug = save_campaign(admin())[1]["utm_campaign"]
    uid = signup_with({"utm_campaign": slug, "utm_source": "tiktok"})
    merged = _db_scalar("set role supabase_auth_admin; "
                        "update auth.identities set identity_data = identity_data || jsonb_build_object("
                        f"'email_verified', true, 'utm_campaign', '{slug}', 'utm_source', 'tiktok') "
                        f"where user_id = '{uid}' and provider = 'email' returning identity_data::text")
    data = json.loads(merged)
    assert data["email_verified"] is True and data["full_name"] == "Utm Tester" and data["sub"] == uid
    assert "utm_campaign" not in data and "utm_source" not in data
    # Any other write of the row, or a value that isn't an object, goes through untouched.
    assert _db_scalar("set role supabase_auth_admin; update auth.identities set last_sign_in_at = now() "
                      f"where user_id = '{uid}' returning identity_data ->> 'full_name'") == "Utm Tester"
    assert _db_scalar("set role supabase_auth_admin; update auth.identities set identity_data = '[\"utm_source\"]' "
                      f"where user_id = '{uid}' returning identity_data::text") == '["utm_source"]'
    _db_scalar(f"update auth.identities set identity_data = '{merged}' where user_id = '{uid}'")
    assert identities_with_a_link() == "0"


# ----------------------------------------------------------------------------
# sign-ups from an organic post (an ad without a campaign: organic-YYYY-MM)
# ----------------------------------------------------------------------------

def prague_month(shift=0):
    """'organic-YYYY-MM' of this Prague month moved by `shift` months."""
    today = datetime.datetime.now(PRAGUE).date()
    n = today.year * 12 + today.month - 1 + shift
    return f"organic-{n // 12:04d}-{n % 12 + 1:02d}"


def counted(slug):
    return sum(r["count"] for r in signups(slug))


def test_sign_ups_from_an_organic_post_of_this_or_last_month_are_counted():
    this, last = prague_month(0), prague_month(-1)
    before = {s: {(r["utm_source"], r["role"]): r["count"] for r in signups(s) if r["day"] == today_prague()}
              for s in (this, last)}
    ids = [signup_with({"utm_campaign": this, "utm_source": "tiktok"}),
           signup_with({"utm_campaign": this, "utm_source": "tiktok"}, role="employer"),
           signup_with({"utm_campaign": this}),
           signup_with({"utm_campaign": last, "utm_source": "youtube"})]
    after = {s: {(r["utm_source"], r["role"]): r["count"] for r in signups(s) if r["day"] == today_prague()}
             for s in (this, last)}
    grew = {s: {k: v - before[s].get(k, 0) for k, v in after[s].items() if v != before[s].get(k, 0)}
            for s in (this, last)}
    assert grew == {this: {("tiktok", "worker"): 1, ("tiktok", "employer"): 1, ("unknown", "worker"): 1},
                    last: {("youtube", "worker"): 1}}
    # As with a campaign's link: a count, never a person, and no account keeps the link.
    for uid in ids:
        assert "utm" not in kept_by_account(uid), kept_by_account(uid)
        assert _db_scalar(f"select count(*) from public.marketing_events where details::text like '%{uid}%'") == "0"
    assert identities_with_a_link() == "0"



def test_an_organic_sign_up_s_source_is_one_of_the_platforms_or_unknown():
    """An organic name is public, so a made-up source can't add rows of its own."""
    this = prague_month(0)
    before = {(r["utm_source"], r["role"]): r["count"] for r in signups(this) if r["day"] == today_prague()}
    signup_with({"utm_campaign": this, "utm_source": f"x{tag()}"[:20]})
    signup_with({"utm_campaign": this, "utm_source": "instagram"})
    after = {(r["utm_source"], r["role"]): r["count"] for r in signups(this) if r["day"] == today_prague()}
    grew = {k: v - before.get(k, 0) for k, v in after.items() if v != before.get(k, 0)}
    assert grew == {("unknown", "worker"): 1, ("instagram", "worker"): 1}

def test_only_this_and_last_month_s_organic_names_count_so_nobody_fills_the_table():
    total = _db_scalar("select coalesce(sum(count), 0) from public.marketing_signups")
    rows = _db_scalar("select count(*) from public.marketing_signups")
    for name in (prague_month(-2), prague_month(1), prague_month(-13), "organic-2026-13", "organic-2026-00",
                 "organic-26-12", "organic-2026-12-01", "organic-", f"organic-{tag()}", "ORGANIC-2026-12"):
        uid = signup_with({"utm_campaign": name, "utm_source": "tiktok"})
        assert "utm" not in kept_by_account(uid), kept_by_account(uid)
    assert _db_scalar("select coalesce(sum(count), 0) from public.marketing_signups") == total
    assert _db_scalar("select count(*) from public.marketing_signups") == rows
    # The checks run in the database, not in the address: the two names of any moment.
    assert _db_scalar(f"select private.marketing_organic_now('{prague_month(0)}')::text || ',' || "
                      f"private.marketing_organic_now('{prague_month(-1)}')::text || ',' || "
                      f"private.marketing_organic_now('{prague_month(-2)}')::text || ',' || "
                      f"private.marketing_organic_now('{prague_month(1)}')::text") == "true,true,false,false"


def test_organic_sign_ups_show_as_organic_and_never_in_a_campaign_s_numbers():
    a = admin()
    this = prague_month(0)
    signup_with({"utm_campaign": this, "utm_source": "instagram"})
    cid, body = save_campaign(a)
    signup_with({"utm_campaign": body["utm_campaign"], "utm_source": "instagram"})
    out = ok(rpc("marketing_analytics", {"p_days": 7}, a))
    organic = [s for s in out["signups"] if s["utm_campaign"] == this]
    assert organic and sum(s["count"] for s in organic) == counted(this) - sum(
        r["count"] for r in signups(this) if r["day"] < out["since"])
    assert all(s["organic"] is True and s["month"] == this[8:] and s["campaign_id"] is None
               and s["campaign_name"] is None for s in organic)
    camp = [s for s in out["signups"] if s["utm_campaign"] == body["utm_campaign"]]
    assert camp and all(s["organic"] is False and s["month"] is None and s["campaign_id"] == cid for s in camp)
    listed = {c["utm_campaign"]: c for c in ok(rpc("marketing_list_campaigns", {}, a))}
    assert listed[body["utm_campaign"]]["signups"] == 1
    assert not any(k.startswith("organic-") for k in listed if listed[k]["signups"])


def test_a_campaign_can_t_take_an_organic_name_and_an_old_one_keeps_its_own():
    a = admin()
    cid, body = save_campaign(a, status="draft")
    refused(rpc("marketing_save_campaign", {"p": {"id": cid, "utm_campaign": prague_month(0)}}, a), "campaign_utm", 400)
    assert ok(rpc("marketing_save_campaign", {"p": {"id": cid, "utm_campaign": f"jaro-{tag()}"}}, a)) == cid
    # The service key is held to it too.
    r = _svc("POST", "marketing_campaigns", {"name": "x", "objective": "awareness", "audience": "all",
                                             "utm_campaign": "organic-1999-01"})
    assert r.status_code == 400 and hint_of(r) == "campaign_utm", r.text
    # A campaign made with such a name before this rule keeps it, still saves its other fields, and an
    # organic post's sign-ups under the same name are not counted as its own.
    old = "organic-2001-01"
    _db_scalar("set session_replication_role = replica; "
               "insert into public.marketing_campaigns (name, objective, audience, utm_campaign) "
               f"values ('Stará', 'awareness', 'all', '{old}') on conflict (utm_campaign) do nothing")
    _db_scalar("insert into public.marketing_signups (day, utm_campaign, utm_source, role, count) "
               f"values ('2001-01-15', '{old}', 'tiktok', 'worker', 3) on conflict do nothing")
    oid = _db_scalar(f"select id from public.marketing_campaigns where utm_campaign = '{old}'")
    ok(rpc("marketing_save_campaign", {"p": {"id": oid, "notes": f"jen poznámka {tag()}", "utm_campaign": old}}, a))
    c = next(x for x in ok(rpc("marketing_list_campaigns", {}, a)) if x["id"] == oid)
    assert c["signups"] == 0 and c["utm_campaign"] == old


# ----------------------------------------------------------------------------
# the private bucket
# ----------------------------------------------------------------------------

def _store(path, data=MP4, mime="video/mp4", key=SERVICE):
    return S.post(f"{URL}/storage/v1/object/marketing/{path}",
                  headers={"apikey": ANON if key != SERVICE else SERVICE, "Authorization": f"Bearer {key}",
                           "Content-Type": mime}, data=data)


def _download(path, user):
    return S.get(f"{URL}/storage/v1/object/authenticated/marketing/{path}",
                 headers={"apikey": ANON, "Authorization": f"Bearer {user.token}"})


def test_admins_download_what_the_generator_stored_and_nobody_else_can():
    row = _db_scalar("select public::text || ' ' || file_size_limit || ' ' || "
                     "array_to_string(allowed_mime_types, ',') from storage.buckets where id = 'marketing'")
    assert row == "false 62914560 video/mp4,image/jpeg,image/png,text/plain"
    path = f"ads/{today_prague()}/{uuid.uuid4()}.mp4"
    r = _store(path)
    assert r.status_code == 200, r.text
    a = admin()
    r = _download(path, a)
    assert r.status_code == 200, r.text
    assert r.content == MP4
    for user in (worker(), employer(), make_moderator(worker(age=30))):
        r = _download(path, user)
        assert r.status_code in (400, 403, 404), r.text
    # Not public, and not signable by a non-admin.
    r = S.get(f"{URL}/storage/v1/object/public/marketing/{path}", headers={"apikey": ANON})
    assert r.status_code in (400, 403, 404), r.text
    # Only the service key writes: not even an admin uploads, replaces or deletes.
    r = _store(f"ads/{today_prague()}/{uuid.uuid4()}.mp4", key=a.token)
    assert r.status_code in (400, 403), r.text
    r = S.delete(f"{URL}/storage/v1/object/marketing", headers={"apikey": ANON, "Authorization": f"Bearer {a.token}",
                                                                "Content-Type": "application/json"},
                 json={"prefixes": [path]})
    assert r.status_code == 200 and r.json() == [], r.text
    assert _download(path, a).status_code == 200
    # Other types are refused by the bucket.
    r = _store(f"ads/{today_prague()}/{uuid.uuid4()}.html", data=b"<script>", mime="text/html")
    assert r.status_code in (400, 415), r.text


# ----------------------------------------------------------------------------
# the migration
# ----------------------------------------------------------------------------

def test_the_migration_applies_again():
    a = admin()
    ad = new_ad()
    s_before = settings()
    apply_twice(MIGRATION)
    assert settings() == s_before
    assert ad_row(ad["id"])["status"] == "pending_review"
    assert len(ok(_svc("GET", "marketing_accounts"))) == 4
    assert ok(rpc("marketing_overview", {}, a))["settings"]["paid_ads_budget_czk"] == 0
    assert _db_scalar("select string_agg(tgrelid::regclass::text, ',' order by tgrelid::regclass::text) "
                      "from pg_trigger where tgname like 'marketing_attribution%'") == "auth.identities,auth.users"


def test_the_organic_migration_applies_again():
    a = admin()
    apply_twice(ORGANIC_MIGRATION)
    assert _db_scalar("select count(*) from pg_trigger where tgname = 'marketing_campaigns_organic'") == "1"
    assert _db_scalar("select count(*) from pg_trigger where tgname = 'marketing_attribution' "
                      "and tgrelid = 'auth.users'::regclass") == "1"
    assert ok(rpc("marketing_analytics", {"p_days": 1}, a))["days"] == 1
    for fn in ("private.marketing_is_organic(text)", "private.marketing_organic_now(text)",
               "private.marketing_campaigns_organic()"):
        assert _db_scalar(f"select has_function_privilege('authenticated', '{fn}', 'execute')::text") == "false"
