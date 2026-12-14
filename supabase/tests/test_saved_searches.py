"""Saved searches: a person keeps up to 10 Find work filters, with a name,
and sees how many jobs are new since they last opened each one.

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import datetime

from test_backend import (S, URL, PASSWORD, worker, employer, get, post, patch, ok, rpc, _headers,
                          _service_get, _db_scalar, _overlap)
from test_scheduling import apply_twice

FILE = "supabase/migrations/20261217000400_saved_searches.sql"
LIMIT_TEXT = "You can keep up to 10 saved searches. Delete one first."
EARLIER_EXPORT_KEYS = {"format", "exported_at", "account", "profile", "private_details", "jobs", "applications",
                       "conversations", "messages", "reviews_written", "reviews_received", "transactions",
                       "saved_jobs", "blocked_users", "reports", "posts", "post_comments", "post_likes",
                       "notifications", "verification"}


def save(user, name="Weekend", filters=None, **extra):
    body = {"name": name, **extra}
    if filters is not None:
        body["filters"] = filters
    return post("saved_searches", body, user)


def delete(path, user, params):
    return S.delete(f"{URL}/rest/v1/{path}", headers=_headers(user), params=params)


def mine(user):
    return ok(get("saved_searches", user, params={"order": "created_at"}))


def near_now(value):
    at = datetime.datetime.fromisoformat(value.replace("Z", "+00:00"))
    return abs((datetime.datetime.now(datetime.timezone.utc) - at).total_seconds()) < 60


def test_a_search_is_kept_with_its_defaults():
    w = worker()
    s = ok(save(w, filters={"when": "weekend"}), 201)[0]
    assert s["user_id"] == w.id
    assert s["name"] == "Weekend"
    assert s["filters"] == {"when": "weekend"}
    assert s["alert"] == "off"
    assert s["last_alert_at"] is None
    assert near_now(s["last_seen_at"]) and near_now(s["created_at"]) and near_now(s["updated_at"])
    assert ok(save(w, name="Vsechno"), 201)[0]["filters"] == {}


def test_only_the_owner_sees_and_changes_it():
    w, other = worker(), worker()
    s = ok(save(w), 201)[0]
    assert ok(get("saved_searches", other)) == []
    assert ok(get("saved_searches", other, params={"id": f"eq.{s['id']}"})) == []
    assert ok(patch("saved_searches", {"name": "Moje"}, other, params={"id": f"eq.{s['id']}"})) == []
    assert ok(delete("saved_searches", other, {"id": f"eq.{s['id']}"})) == []
    assert [x["name"] for x in mine(w)] == ["Weekend"]
    assert get("saved_searches", None, params={"select": "id"}).status_code in (401, 403)
    assert save(None).status_code in (401, 403)
    # Saving one for someone else is refused.
    assert save(other, user_id=w.id).status_code in (401, 403)


def test_the_owner_renames_and_deletes():
    w = worker()
    s = ok(save(w), 201)[0]
    assert ok(patch("saved_searches", {"name": "Sobota"}, w, params={"id": f"eq.{s['id']}"}))[0]["name"] == "Sobota"
    assert ok(patch("saved_searches", {"filters": {"when": "summer"}}, w,
                    params={"id": f"eq.{s['id']}"}))[0]["filters"] == {"when": "summer"}
    assert len(ok(delete("saved_searches", w, {"id": f"eq.{s['id']}"}))) == 1
    assert mine(w) == []


def test_the_eleventh_is_refused():
    w = worker()
    for i in range(10):
        ok(save(w, name=f"Search {i}"), 201)
    r = save(w, name="One too many")
    assert r.status_code == 403, r.text
    assert r.json()["hint"] == "too_many_searches"
    assert r.json()["message"] == LIMIT_TEXT
    assert len(mine(w)) == 10
    # Another person's searches don't count.
    ok(save(worker()), 201)
    # After a delete there is room again.
    ok(delete("saved_searches", w, {"id": f"eq.{mine(w)[0]['id']}"}))
    ok(save(w, name="Room again"), 201)


def test_two_inserts_at_once_cannot_pass_the_cap():
    w = worker()
    for i in range(9):
        ok(save(w, name=f"Search {i}"), 201)
    out_a, out_b = _overlap(w, "insert into public.saved_searches (name) values ('a');",
                            w, "insert into public.saved_searches (name) values ('b');")
    assert "too_many_searches" not in out_a, out_a
    assert "too_many_searches" in out_b, out_b
    assert len(mine(w)) == 10


def test_bad_filters():
    w = worker()
    for filters in ({"Q": "x"}, {"a" * 21: "x"}, {chr(97 + i): "x" for i in range(16)}, {"q": 1},
                    {"q": None}, {"q": ["x"]}, {"q": "x" * 201}, {"when_": "x"}, {"": "x"}, []):
        r = save(w, filters=filters)
        assert r.status_code == 400, (filters, r.text)
        assert r.json()["hint"] == "bad_filters", (filters, r.text)
    assert save(w, filters=None, name="x").status_code == 201
    r = ok(save(w, filters={"when": "weekend,summer", "fit": "1"}), 201)[0]
    assert ok(save(w, filters={chr(97 + i): "x" * 200 for i in range(15)}), 201)
    assert ok(save(w, filters={"a" * 20: ""}), 201)
    bad = patch("saved_searches", {"filters": {"Q": "x"}}, w, params={"id": f"eq.{r['id']}"})
    assert bad.status_code == 400 and bad.json()["hint"] == "bad_filters", bad.text
    # Every writer is checked, the server too.
    out = _db_scalar(f"do $$ begin update public.saved_searches set filters = '{{\"Q\": \"x\"}}' "
                     f"where id = '{r['id']}'; exception when check_violation then raise notice 'refused'; end $$; "
                     f"select filters::text from public.saved_searches where id = '{r['id']}'")
    assert "fit" in out


def test_name_limits():
    w = worker()
    for name in ("", "   ", "x" * 61, None, "\n\n\n", "\t \r\n", " " * 61 + "a", "\u00a0\u3000"):
        assert save(w, name=name).status_code == 400, repr(name)
    s = ok(save(w, name="Ok"), 201)[0]
    for name in ("\n\n", " " * 61 + "a"):
        r = patch("saved_searches", {"name": name}, w, params={"id": f"eq.{s['id']}"})
        assert r.status_code == 400, repr(name)
    assert ok(save(w, name="x" * 60), 201)
    assert ok(save(w, name="Víkend u Prahy"), 201)


def test_last_seen_at_is_set_by_the_server():
    w = worker()
    s = ok(save(w, last_seen_at="2000-01-01T00:00:00Z"), 201)[0]
    assert near_now(s["last_seen_at"])
    _db_scalar(f"update public.saved_searches set last_seen_at = now() - interval '1 day' where id = '{s['id']}'")
    p = ok(patch("saved_searches", {"last_seen_at": "2000-01-01T00:00:00Z"}, w, params={"id": f"eq.{s['id']}"}))[0]
    assert near_now(p["last_seen_at"])
    # A rename alone leaves it where it was.
    _db_scalar(f"update public.saved_searches set last_seen_at = '2020-01-01T00:00:00Z' where id = '{s['id']}'")
    p = ok(patch("saved_searches", {"name": "Jinak"}, w, params={"id": f"eq.{s['id']}"}))[0]
    assert p["last_seen_at"].startswith("2020-01-01")


def test_created_at_is_set_by_the_server():
    w = worker()
    s = ok(save(w, created_at="2000-01-01T00:00:00Z"), 201)[0]
    assert near_now(s["created_at"])
    p = ok(patch("saved_searches", {"created_at": "2000-01-01T00:00:00Z"}, w, params={"id": f"eq.{s['id']}"}))[0]
    assert p["created_at"] == s["created_at"]


def test_last_alert_at_is_server_only():
    w = worker()
    s = ok(save(w, last_alert_at="2026-01-01T00:00:00Z"), 201)[0]
    assert s["last_alert_at"] is None
    p = ok(patch("saved_searches", {"last_alert_at": "2026-01-01T00:00:00Z"}, w, params={"id": f"eq.{s['id']}"}))[0]
    assert p["last_alert_at"] is None
    _db_scalar(f"update public.saved_searches set last_alert_at = '2026-02-01T00:00:00Z' where id = '{s['id']}'")
    p = ok(patch("saved_searches", {"last_alert_at": None}, w, params={"id": f"eq.{s['id']}"}))[0]
    assert p["last_alert_at"].startswith("2026-02-01")


def test_alert_is_off_or_daily():
    w = worker()
    s = ok(save(w, alert="daily"), 201)[0]
    assert s["alert"] == "daily"
    assert patch("saved_searches", {"alert": "weekly"}, w, params={"id": f"eq.{s['id']}"}).status_code == 400


def test_ids_are_fixed():
    w, other = worker(), worker()
    s = ok(save(w), 201)[0]
    for change in ({"user_id": other.id}, {"id": "00000000-0000-0000-0000-000000000001"}):
        r = patch("saved_searches", change, w, params={"id": f"eq.{s['id']}"})
        assert r.status_code == 403, r.text
        assert r.json()["hint"] == "id_fixed", r.text
    # Sending the stored values again is fine.
    ok(patch("saved_searches", {"id": s["id"], "user_id": w.id, "name": "Znovu"}, w,
             params={"id": f"eq.{s['id']}"}))
    assert [x["user_id"] for x in mine(w)] == [w.id]


def test_export_keeps_every_key():
    # Earlier files' "applies twice" tests put their own export_my_data back on
    # the stack; this file's is the newest.
    apply_twice(FILE)
    w = worker()
    s = ok(save(w, filters={"when": "weekend"}), 201)[0]
    data = ok(rpc("export_my_data", {}, w))
    expected = EARLIER_EXPORT_KEYS | {"saved_searches"}
    if _db_scalar("select to_regclass('private.emails') is not null") == "t":
        expected |= {"email_settings", "emails"}
    if _db_scalar("select to_regclass('private.restricted_profile_text') is not null") == "t":
        expected |= {"profile_text_held"}   # 20261228000100_profile_visibility.sql
    if _db_scalar("select to_regclass('private.support_requests') is not null") == "t":
        expected |= {"support_requests"}  # 20261229000200_support.sql
    assert set(data) == expected
    assert [(x["id"], x["name"], x["filters"]) for x in data["saved_searches"]] == [(s["id"], "Weekend",
                                                                                      {"when": "weekend"})]
    assert ok(rpc("export_my_data", {}, worker()))["saved_searches"] == []
    assert 'search_path=""' in _db_scalar("select array_to_string(proconfig, ',') from pg_proc "
                                          "where proname = 'export_my_data'")


def test_gone_with_the_account():
    w = worker()
    ok(save(w), 201)
    ok(save(w, name="Druha"), 201)
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, w)) == "deleted"
    assert _service_get("saved_searches", user_id=f"eq.{w.id}") == []


def test_employers_may_keep_them_too():
    ok(save(employer()), 201)


def test_the_guard_is_not_callable_by_clients():
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_function_privilege('{role}', 'private.saved_searches_guard()', "
                          f"'execute')") == "f"
    assert _db_scalar("select prosecdef and array_to_string(proconfig, ',') = 'search_path=\"\"' "
                      "from pg_proc where oid = 'private.saved_searches_guard()'::regprocedure") == "t"


def test_saved_searches_file_applies_twice():
    apply_twice(FILE)
