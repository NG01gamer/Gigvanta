"""Integration tests for the Gigvanta Supabase backend.

They talk ONLY through the gateway, exactly like the desktop app:
  * auth:  POST /auth/v1/signup, /auth/v1/token?grant_type=password
  * data:  /rest/v1/<table> with `apikey: <anon key>` + `Authorization: Bearer <access token>`

Start the stack first (`supabase/dev/stack.sh up`). SUPABASE_URL,
SUPABASE_ANON_KEY and SUPABASE_SERVICE_KEY are read from the environment, or
from `stack.sh env`. The service key (which bypasses row-level security) is
used only to reach server-side guards that RLS already stands in front of,
and the dev database container only to read function privileges.
"""
import contextlib
import datetime
import os
import subprocess
import time
import uuid
import zoneinfo

import pytest
import requests

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")
AUTH_CONTAINER = os.environ.get("MICROWORK_AUTH_CONTAINER", "microwork-auth")

HERE = os.path.dirname(os.path.abspath(__file__))


def _load_env():
    env = {k: os.environ.get(k) for k in ("SUPABASE_URL", "SUPABASE_ANON_KEY", "SUPABASE_SERVICE_KEY")}
    if not all(env.values()):
        out = subprocess.run([os.path.join(HERE, "..", "dev", "stack.sh"), "env"],
                             capture_output=True, text=True, check=True).stdout
        for line in out.splitlines():
            k, _, v = line.partition("=")
            if k in env and not env[k]:
                env[k] = v.strip()
    return env["SUPABASE_URL"].rstrip("/"), env["SUPABASE_ANON_KEY"], env["SUPABASE_SERVICE_KEY"]


URL, ANON, SERVICE = _load_env()
# Age rules count the year in Prague (private.prague_year), as the app does.
YEAR = datetime.datetime.now(zoneinfo.ZoneInfo("Europe/Prague")).year
PASSWORD = "Test-password-123"
S = requests.Session()


# ----------------------------------------------------------------------------
# helpers
# ----------------------------------------------------------------------------

class User:
    def __init__(self, email, data, token, uid):
        self.email, self.data, self.token, self.id = email, data, token, uid

    @property
    def role(self):
        return self.data["role"]


def _headers(user=None, prefer="return=representation", extra=None):
    h = {"apikey": ANON, "Content-Type": "application/json"}
    if user is not None:
        h["Authorization"] = f"Bearer {user.token}"
    if prefer:
        h["Prefer"] = prefer
    if extra:
        h.update(extra)
    return h


def signup_raw(full_name, role, birth_year=None, email=None):
    email = email or f"t-{uuid.uuid4().hex[:12]}@example.com"
    data = {"full_name": full_name, "role": role}
    if birth_year is not None:
        data["birth_year"] = birth_year
    r = S.post(f"{URL}/auth/v1/signup", headers=_headers(prefer=None),
               json={"email": email, "password": PASSWORD, "data": data})
    return email, data, r


def signup(full_name="Test User", role="worker", age=20, public=True):
    """A new account. Every new worker starts with a private profile
    (20261228000100_profile_visibility.sql); with public=True an adult
    worker then makes it public, as most tests here assume. A test of the
    new default passes public=False."""
    birth_year = None if age is None else YEAR - age - 1  # conservative age == `age`
    email, data, r = signup_raw(full_name, role, birth_year)
    assert r.status_code == 200, r.text
    body = r.json()
    user = User(email, data, body["access_token"], body["user"]["id"])
    if public and role == "worker" and age is not None and age >= 18:
        r = S.patch(f"{URL}/rest/v1/profiles", headers=_headers(user), json={"private_profile": False},
                    params={"id": f"eq.{user.id}"})
        assert r.status_code == 200 and r.json(), r.text
    return user


def worker(age=20, name="Petr Svoboda", public=True):
    return signup(name, "worker", age, public)


def employer(name="Firma Novak", age=30):
    """Employers sign up with a birth year that says 18 or over
    (20261224100000_minor_privacy.sql)."""
    return signup(name, "employer", age)


def get(path, user=None, params=None, **kw):
    return S.get(f"{URL}/rest/v1/{path}", headers=_headers(user, **kw), params=params)


def post(path, body, user=None, params=None, **kw):
    return S.post(f"{URL}/rest/v1/{path}", headers=_headers(user, **kw), json=body, params=params)


def patch(path, body, user=None, params=None, **kw):
    return S.patch(f"{URL}/rest/v1/{path}", headers=_headers(user, **kw), json=body, params=params)


def ok(r, code=None):
    assert r.status_code < 300 if code is None else r.status_code == code, f"{r.status_code} {r.text}"
    return r.json() if r.text else None


def denied(r):
    """A write the server refused: RLS/guard (401/403), or nothing updated."""
    if r.status_code in (401, 403):
        return True
    assert r.status_code < 300, f"unexpected {r.status_code} {r.text}"
    return r.json() == []


def new_job_body():
    return {"title": "Venceni psa", "description": "Prochazka se psem ve Strasnicich",
            "category": "Pet sitting", "location": "Praha 10", "payment_type": "hourly",
            "payment": 150, "duration": "2 h", "remote": False, "skills": "dogs",
            "min_age": 15}


def new_job(emp, **fields):
    body = new_job_body()
    body.update(fields)
    return ok(post("jobs", body, emp), 201)[0]


def apply(w, job, msg="Rad pomuzu"):
    return post("applications", {"job_id": job["id"], "cover_message": msg}, w)


def set_status(user, app_id, status):
    return patch("applications", {"status": status}, user, params={"id": f"eq.{app_id}"})


def notifications(user):
    return ok(get("notifications", user, params={"order": "created_at.asc"}))


def complete_application(emp, w, **job_fields):
    job = new_job(emp, **job_fields)
    app = ok(apply(w, job), 201)[0]
    for st in ("accepted", "in_progress", "completed"):
        assert ok(set_status(emp, app["id"], st))[0]["status"] == st
    return job, app


# ----------------------------------------------------------------------------
# gateway + auth
# ----------------------------------------------------------------------------

def test_gateway_requires_apikey():
    assert S.get(f"{URL}/rest/v1/profiles").status_code == 401
    assert S.get(f"{URL}/rest/v1/profiles", headers={"apikey": "nope"}).status_code == 401
    assert S.get(f"{URL}/rest/v1/profiles", headers={"apikey": ANON}).status_code == 200


def test_signup_creates_profile_and_private_details():
    w = signup("Jana Novakova", "worker", 17)
    prof = ok(get("profiles", w, params={"id": f"eq.{w.id}"}))
    assert len(prof) == 1
    assert prof[0]["role"] == "worker"
    # Under 18: private from the start (20261224100000_minor_privacy.sql).
    assert prof[0]["display_name"] == "Jana N."
    assert prof[0]["private_profile"] is True
    det = ok(get("private_details", w, params={"user_id": f"eq.{w.id}"}))
    assert det == [dict(det[0], user_id=w.id, full_name="Jana Novakova", birth_year=YEAR - 18)]

    e = employer("Kavarna u Mostu")
    det = ok(get("private_details", e))
    assert len(det) == 1 and det[0]["birth_year"] == YEAR - 31
    assert ok(get("profiles", e, params={"id": f"eq.{e.id}"}))[0]["role"] == "employer"


def test_password_login_and_refresh():
    w = worker()
    r = S.post(f"{URL}/auth/v1/token", params={"grant_type": "password"},
               headers=_headers(prefer=None), json={"email": w.email, "password": PASSWORD})
    tok = ok(r)
    assert tok["user"]["id"] == w.id and tok["refresh_token"]
    r = S.post(f"{URL}/auth/v1/token", params={"grant_type": "refresh_token"},
               headers=_headers(prefer=None), json={"refresh_token": tok["refresh_token"]})
    assert ok(r)["access_token"]


def test_underage_or_missing_birth_year_worker_rejected():
    # conservative age = YEAR - birth_year - 1
    for by in (YEAR - 15, YEAR - 10, None):  # conservative age 14, 9, missing
        _, _, r = signup_raw("Mlady Pracant", "worker", by)
        assert r.status_code >= 400, (by, r.text)
    _, _, r = signup_raw("Bez Role", "admin", 1990)
    assert r.status_code >= 400
    _, _, r = signup_raw("", "employer", None)
    assert r.status_code >= 400
    # boundary: conservative age exactly 15 is fine
    _, _, r = signup_raw("Hranicni Vek", "worker", YEAR - 16)
    assert r.status_code == 200, r.text


# ----------------------------------------------------------------------------
# privacy
# ----------------------------------------------------------------------------

def test_anon_reads_public_data_but_never_private():
    w = signup("Tajna Osoba", "worker", 20)
    e = employer()
    new_job(e)
    ok(post("posts", {"body": "Ahoj vsichni"}, w), 201)

    profs = ok(get("profiles", params={"id": f"eq.{w.id}"}))
    assert profs[0]["display_name"] == "Tajna Osoba"
    assert "full_name" not in profs[0] and "birth_year" not in profs[0]
    assert len(ok(get("public_jobs", params={"employer_id": f"eq.{e.id}"}))) == 1
    assert len(ok(get("public_feed", params={"author_id": f"eq.{w.id}"}))) == 1
    assert len(ok(get("jobs", params={"employer_id": f"eq.{e.id}"}))) == 1

    # private_details: no grant for anon at all
    assert get("private_details").status_code in (401, 403)
    assert get("private_details", params={"select": "full_name"}).status_code in (401, 403)
    # no other way to reach names / emails / birth years
    assert get("profiles", params={"select": "full_name"}).status_code >= 400
    assert get("profiles", params={"select": "email"}).status_code >= 400
    assert get("profiles", params={"select": "*,private_details(*)"}).status_code >= 400
    for table in ("applications", "messages", "conversations", "notifications", "transactions",
                  "blocked_users", "saved_jobs", "reports"):
        r = get(table)
        assert r.status_code in (401, 403) or r.json() == [], (table, r.text)
    # anon cannot call internal helpers or write anything
    assert post("rpc/is_blocked", {"a": w.id, "b": e.id}).status_code >= 400
    assert post("rpc/viewer_max_age", {}).status_code >= 400
    assert post("posts", {"body": "anon"}).status_code in (401, 403)
    assert post("jobs", {"title": "x", "payment": 1}).status_code in (401, 403)


def test_private_details_owner_only():
    a = signup("Adam Cerny", "worker", 18)
    b = signup("Bara Bila", "worker", 19)
    mine = ok(get("private_details", a))
    assert [d["user_id"] for d in mine] == [a.id]
    assert ok(get("private_details", b, params={"user_id": f"eq.{a.id}"})) == []
    assert ok(get("private_details", b, params={"select": "full_name,birth_year"})) == [
        {"full_name": "Bara Bila", "birth_year": YEAR - 20}]
    # others cannot change it
    assert denied(patch("private_details", {"phone": "123"}, b, params={"user_id": f"eq.{a.id}"}))
    # owner can edit name/phone ...
    upd = ok(patch("private_details", {"phone": "+420 777 000 111"}, a, params={"user_id": f"eq.{a.id}"}))
    assert upd[0]["phone"] == "+420 777 000 111"
    # ... but not the birth year (would unlock 18+ jobs), and not the role
    assert patch("private_details", {"birth_year": 1990}, a,
                 params={"user_id": f"eq.{a.id}"}).status_code == 403
    assert patch("profiles", {"role": "employer"}, a, params={"id": f"eq.{a.id}"}).status_code == 403
    # upserting the same birth year back is fine (sync engine re-pushes rows)
    r = post("private_details", {"user_id": a.id, "full_name": "Adam Cerny", "birth_year": YEAR - 19},
             a, prefer="return=representation,resolution=merge-duplicates")
    assert r.status_code in (200, 201), r.text


def test_private_profile_masks_display_name():
    w = signup("Eliska Marie Dvorakova", "worker", 20)
    assert ok(get("profiles", params={"id": f"eq.{w.id}"}))[0]["display_name"] == "Eliska Marie Dvorakova"
    upd = ok(patch("profiles", {"private_profile": True, "bio": "Hi"}, w, params={"id": f"eq.{w.id}"}))
    assert upd[0]["display_name"] == "Eliska D."
    viewer = worker()   # private profiles are for signed-in users only
    assert ok(get("profiles", viewer, params={"id": f"eq.{w.id}"}))[0]["display_name"] == "Eliska D."
    # clients cannot set display_name directly
    upd = ok(patch("profiles", {"display_name": "Someone Else"}, w, params={"id": f"eq.{w.id}"}))
    assert upd[0]["display_name"] == "Eliska D."
    # renaming in private_details updates the derived name
    ok(patch("private_details", {"full_name": "Eliska Novotna"}, w, params={"user_id": f"eq.{w.id}"}))
    assert ok(get("profiles", viewer, params={"id": f"eq.{w.id}"}))[0]["display_name"] == "Eliska N."
    ok(patch("profiles", {"private_profile": False}, w, params={"id": f"eq.{w.id}"}))
    assert ok(get("profiles", params={"id": f"eq.{w.id}"}))[0]["display_name"] == "Eliska Novotna"
    # another user cannot edit my profile
    assert denied(patch("profiles", {"bio": "hacked"}, viewer, params={"id": f"eq.{w.id}"}))


# ----------------------------------------------------------------------------
# jobs + applications
# ----------------------------------------------------------------------------

def test_employer_can_post_job_worker_cannot():
    e, w = employer(), worker()
    job = new_job(e, title="Pomoc v kavarne")
    assert job["employer_id"] == e.id and job["status"] == "open" and job["hidden"] is False
    r = post("jobs", {"title": "Nope", "payment": 100}, w)
    assert r.status_code == 403, r.text
    # cannot post on behalf of someone else
    e2 = employer()
    assert post("jobs", {"title": "Spoof", "payment": 100, "employer_id": e2.id}, e).status_code == 403
    # cannot unhide / hide via the API, cannot edit someone else's job
    upd = ok(patch("jobs", {"hidden": True, "payment": 200}, e, params={"id": f"eq.{job['id']}"}))
    assert upd[0]["hidden"] is False and float(upd[0]["payment"]) == 200
    assert denied(patch("jobs", {"title": "mine now"}, e2, params={"id": f"eq.{job['id']}"}))
    # validation
    assert post("jobs", {"title": "Free", "payment": 0}, e).status_code == 400
    assert post("jobs", {"title": "Too young", "payment": 10, "min_age": 14}, e).status_code == 400


def test_age_gate_hides_and_blocks_applying():
    e = employer()
    adult_job = new_job(e, title="Brigada ve skladu", min_age=18)
    teen_job = new_job(e, title="Roznaseni letaku", min_age=15)
    teen = worker(age=16)
    adult = worker(age=19)

    def visible(u):
        return {j["id"] for j in ok(get("jobs", u, params={"employer_id": f"eq.{e.id}"}))}

    assert visible(teen) == {teen_job["id"]}
    assert visible(adult) == {teen_job["id"], adult_job["id"]}
    assert ok(get("public_jobs", teen, params={"id": f"eq.{adult_job['id']}"})) == []
    assert apply(teen, adult_job).status_code == 403
    assert apply(teen, teen_job).status_code == 201
    assert apply(adult, adult_job).status_code == 201
    # employers cannot apply
    assert apply(employer(), teen_job).status_code == 403
    # applying to a closed job fails
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{teen_job['id']}"}))
    assert apply(worker(age=20), teen_job).status_code == 403
    # ... but the applicant still sees the job they applied to (amendment 1)
    assert teen_job["id"] in visible(teen)


def test_full_workflow_creates_transaction_and_notifications():
    e = employer("Pekarstvi Zizkov")
    w = worker(name="Tomas Kral")
    job = new_job(e, title="Pomoc s pecenim", payment=500, payment_type="fixed")
    app = ok(apply(w, job), 201)[0]
    assert app["status"] == "pending" and app["worker_id"] == w.id
    assert apply(w, job).status_code == 409  # unique(job_id, worker_id)

    n = notifications(e)
    assert [x["kind"] for x in n] == ["application"] and n[0]["link_id"] == job["id"]
    assert "Tomas Kral" in n[0]["body"]

    # the worker can see it, the employer can see it, a stranger cannot
    assert len(ok(get("applications", e, params={"id": f"eq.{app['id']}"}))) == 1
    assert ok(get("applications", worker(), params={"id": f"eq.{app['id']}"})) == []

    # worker cannot accept their own application; cannot jump to completed
    assert set_status(w, app["id"], "accepted").status_code == 403
    assert set_status(w, app["id"], "completed").status_code == 403

    for st in ("accepted", "in_progress"):
        assert ok(set_status(e, app["id"], st))[0]["status"] == st
    # employer cannot withdraw on the worker's behalf
    assert set_status(e, app["id"], "withdrawn").status_code == 403
    assert ok(get("transactions", e)) == []
    assert ok(set_status(e, app["id"], "completed"))[0]["status"] == "completed"
    # terminal
    assert set_status(w, app["id"], "withdrawn").status_code == 403

    tx_e = ok(get("transactions", e))
    tx_w = ok(get("transactions", w))
    assert len(tx_e) == 1 and tx_e == tx_w
    assert tx_e[0]["application_id"] == app["id"] and float(tx_e[0]["amount"]) == 500
    assert ok(get("transactions", worker())) == []

    kinds = [(x["kind"], x["title"]) for x in notifications(w)]
    assert kinds == [("application_status", "Application accepted"),
                     ("application_status", "Job started"),
                     ("application_status", "Job completed")]
    # notifications: owner may mark read, nothing else; nobody else sees them
    nid = notifications(w)[0]["id"]
    assert ok(patch("notifications", {"read": True}, w, params={"id": f"eq.{nid}"}))[0]["read"] is True
    assert patch("notifications", {"title": "x"}, w, params={"id": f"eq.{nid}"}).status_code == 403
    assert ok(get("notifications", e, params={"id": f"eq.{nid}"})) == []
    assert post("notifications", {"user_id": w.id, "kind": "spam"}, e).status_code in (401, 403)


def test_worker_can_withdraw_and_employer_can_reject():
    e, w1, w2 = employer(), worker(), worker()
    job = new_job(e)
    a1 = ok(apply(w1, job), 201)[0]
    a2 = ok(apply(w2, job), 201)[0]
    assert ok(set_status(w1, a1["id"], "withdrawn"))[0]["status"] == "withdrawn"
    assert "application_withdrawn" in [x["kind"] for x in notifications(e)]
    assert ok(set_status(e, a2["id"], "rejected"))[0]["status"] == "rejected"
    assert set_status(e, a1["id"], "accepted").status_code == 403  # withdrawn is final
    # the worker may edit the cover message only while pending; the employer never
    a3 = ok(apply(worker(), new_job(e)), 201)[0]
    assert patch("applications", {"cover_message": "x"}, e, params={"id": f"eq.{a3['id']}"}).status_code == 403


def test_reviews_only_after_completion_between_the_two_sides():
    e, w, stranger = employer(), worker(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    # not completed yet
    assert post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 5}, w).status_code == 403
    for st in ("accepted", "in_progress", "completed"):
        ok(set_status(e, app["id"], st))
    r1 = ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 5, "comment": "Super"}, w), 201)
    # the employer reviews the worker once the worker confirmed the job happened
    # (20261224200000_review_safety.sql)
    assert post("reviews", {"job_id": job["id"], "target_id": w.id, "rating": 4}, e).status_code == 403
    ok(rpc("confirm_completed", {"p_application": app["id"]}, w))
    r2 = ok(post("reviews", {"job_id": job["id"], "target_id": w.id, "rating": 4}, e), 201)
    assert r1[0]["reviewer_id"] == w.id and r2[0]["reviewer_id"] == e.id
    # duplicates, outsiders, self-reviews, bad ratings
    assert post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 1}, w).status_code == 409
    assert post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 1}, stranger).status_code == 403
    assert post("reviews", {"job_id": job["id"], "target_id": w.id, "rating": 5}, w).status_code in (400, 403)
    other_job = new_job(e)
    assert post("reviews", {"job_id": other_job["id"], "target_id": e.id, "rating": 5}, w).status_code == 403
    # no editing
    assert patch("reviews", {"rating": 1}, w, params={"id": f"eq.{r1[0]['id']}"}).status_code in (401, 403)
    # reviews are public; target notified; rating appears on public_jobs
    assert len(ok(get("reviews", params={"target_id": f"eq.{e.id}"}))) == 1
    assert "review" in [x["kind"] for x in notifications(e)]
    pj = ok(get("public_jobs", params={"id": f"eq.{other_job['id']}"}))[0]
    assert float(pj["employer_rating"]) == 5 and pj["employer_review_count"] == 1
    assert pj["employer_name"] == ok(get("profiles", params={"id": f"eq.{e.id}"}))[0]["display_name"]


# ----------------------------------------------------------------------------
# blocking
# ----------------------------------------------------------------------------

def _conversation(u1, u2, job=None):
    a, b = sorted([u1.id, u2.id])
    return ok(post("conversations", {"user_a": a, "user_b": b, "job_id": job and job["id"]}, u1), 201)[0]


def test_blocking_hides_jobs_posts_and_stops_messages():
    e, w = employer(), worker()
    job = new_job(e)
    e_post = ok(post("posts", {"body": "Hledame posily"}, e), 201)[0]
    w_post = ok(post("posts", {"body": "Umim hlidat deti"}, w), 201)[0]
    conv = _conversation(w, e, job)
    ok(post("messages", {"conversation_id": conv["id"], "body": "Dobry den"}, w), 201)

    # w blocks e
    blk = ok(post("blocked_users", {"blocked_id": e.id}, w), 201)[0]
    assert blk["blocker_id"] == w.id
    # only the blocker sees the block row
    assert ok(get("blocked_users", e)) == []

    assert ok(get("jobs", w, params={"id": f"eq.{job['id']}"})) == []
    assert ok(get("posts", w, params={"id": f"eq.{e_post['id']}"})) == []
    assert ok(get("posts", e, params={"id": f"eq.{w_post['id']}"})) == []   # both ways
    assert ok(get("public_feed", w, params={"id": f"eq.{e_post['id']}"})) == []
    assert ok(get("jobs", e, params={"id": f"eq.{job['id']}"})) != []     # own job still visible
    assert apply(w, job).status_code == 403
    assert post("messages", {"conversation_id": conv["id"], "body": "ahoj"}, w).status_code == 403
    assert post("messages", {"conversation_id": conv["id"], "body": "ahoj"}, e).status_code == 403
    a, b = sorted([w.id, e.id])
    assert post("conversations", {"user_a": a, "user_b": b}, e).status_code == 403
    assert post("post_comments", {"post_id": e_post["id"], "body": "hi"}, w).status_code == 403
    # a third user is unaffected
    third = worker()
    assert ok(get("jobs", third, params={"id": f"eq.{job['id']}"})) != []
    # other users cannot probe the block via is_blocked()
    r = post("rpc/is_blocked", {"a": w.id, "b": e.id}, third)
    assert r.status_code >= 400 or r.json() is False

    # unblock = soft delete of the block row; effects disappear
    ok(patch("blocked_users", {"deleted": True}, w, params={"blocked_id": f"eq.{e.id}"}))
    assert ok(get("jobs", w, params={"id": f"eq.{job['id']}"})) != []
    assert post("messages", {"conversation_id": conv["id"], "body": "zase ahoj"}, e).status_code == 201


def test_messages_and_conversations():
    w, e, stranger = worker(), employer(), worker()
    conv = _conversation(e, w)
    assert conv["last_message_at"] is None
    m = ok(post("messages", {"conversation_id": conv["id"], "body": "Muzete zitra?"}, e), 201)[0]
    assert m["sender_id"] == e.id and m["read"] is False
    c = ok(get("conversations", w, params={"id": f"eq.{conv['id']}"}))[0]
    assert c["last_message_at"] is not None
    n = notifications(w)
    assert n[-1]["kind"] == "message" and n[-1]["link_id"] == conv["id"] and n[-1]["body"] == "Muzete zitra?"
    # recipient marks read; nobody can edit the text
    assert ok(patch("messages", {"read": True}, w, params={"id": f"eq.{m['id']}"}))[0]["read"] is True
    assert patch("messages", {"body": "edited"}, e, params={"id": f"eq.{m['id']}"}).status_code == 403
    # strangers see nothing and cannot post or spoof senders
    assert ok(get("messages", stranger, params={"conversation_id": f"eq.{conv['id']}"})) == []
    assert ok(get("conversations", stranger, params={"id": f"eq.{conv['id']}"})) == []
    assert post("messages", {"conversation_id": conv["id"], "body": "spam"}, stranger).status_code == 403
    assert post("messages", {"conversation_id": conv["id"], "body": "x", "sender_id": e.id}, w).status_code == 403
    a, b = sorted([w.id, e.id])
    assert post("conversations", {"user_a": a, "user_b": b}, stranger).status_code == 403
    assert post("conversations", {"user_a": a, "user_b": b}, w).status_code == 409  # unique pair (job NULL)
    assert post("messages", {"conversation_id": conv["id"], "body": ""}, w).status_code == 400


# ----------------------------------------------------------------------------
# moderation
# ----------------------------------------------------------------------------

def test_three_distinct_reports_hide_a_job():
    e = employer()
    job = new_job(e, title="Podezrela nabidka")
    jid = {"id": f"eq.{job['id']}"}
    reporters = [worker(), worker(), worker()]
    # the employer's own report and duplicate reports do not count
    ok(post("reports", {"target_kind": "job", "target_id": job["id"], "reason": "x"}, e), 201)
    for u in reporters[:2]:
        rep = ok(post("reports", {"target_kind": "job", "target_id": job["id"], "reason": "scam"}, u), 201)
        assert rep[0]["reporter_id"] == u.id
    assert post("reports", {"target_kind": "job", "target_id": job["id"]}, reporters[0]).status_code == 409
    # duplicate with ignore-duplicates is a harmless no-op (useful for sync re-push)
    r = post("reports", {"target_kind": "job", "target_id": job["id"]}, reporters[0],
             prefer="return=minimal,resolution=ignore-duplicates",
             params={"on_conflict": "reporter_id,target_kind,target_id"})
    assert r.status_code in (200, 201), r.text
    assert ok(get("jobs", params=jid)) != []
    ok(post("reports", {"target_kind": "job", "target_id": job["id"], "reason": "scam"}, reporters[2]), 201)

    assert ok(get("jobs", params=jid)) == []                  # anon
    assert ok(get("public_jobs", params=jid)) == []
    assert ok(get("jobs", worker(), params=jid)) == []        # other users
    own = ok(get("jobs", e, params=jid))
    assert own[0]["hidden"] is True                           # owner still sees it, flagged
    # the employer cannot unhide it
    assert ok(patch("jobs", {"hidden": False}, e, params=jid))[0]["hidden"] is True
    # reports are private to their author
    assert len(ok(get("reports", reporters[0]))) == 1
    assert ok(get("reports", reporters[1], params={"reporter_id": f"eq.{reporters[0].id}"})) == []


# ----------------------------------------------------------------------------
# community feed
# ----------------------------------------------------------------------------

def test_posts_comments_likes_crud_with_soft_delete():
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    p = ok(post("posts", {"body": "Kdo jde na brigadu?"}, a), 201)[0]
    assert p["author_id"] == a.id and p["deleted"] is False
    p = ok(patch("posts", {"body": "Kdo jde zitra na brigadu?"}, a, params={"id": f"eq.{p['id']}"}))[0]
    assert p["body"] == "Kdo jde zitra na brigadu?"
    assert denied(patch("posts", {"body": "hacked"}, b, params={"id": f"eq.{p['id']}"}))
    assert post("posts", {"body": "x" * 1001}, a).status_code == 400

    c = ok(post("post_comments", {"post_id": p["id"], "body": "Ja!"}, b), 201)[0]
    ok(post("post_likes", {"post_id": p["id"]}, b), 201)
    ok(post("post_likes", {"post_id": p["id"]}, a), 201)
    feed = ok(get("public_feed", params={"id": f"eq.{p['id']}"}))[0]
    assert feed["like_count"] == 2 and feed["comment_count"] == 1 and feed["author_name"] == "Lucie Mala"

    # unlike = soft delete; re-like via upsert on the composite key
    ok(patch("post_likes", {"deleted": True}, b, params={"post_id": f"eq.{p['id']}", "user_id": f"eq.{b.id}"}))
    assert ok(get("public_feed", params={"id": f"eq.{p['id']}"}))[0]["like_count"] == 1
    r = post("post_likes", {"post_id": p["id"], "user_id": b.id, "deleted": False}, b,
             prefer="return=representation,resolution=merge-duplicates")
    assert r.status_code in (200, 201) and r.json()[0]["deleted"] is False, r.text
    assert ok(get("public_feed", params={"id": f"eq.{p['id']}"}))[0]["like_count"] == 2
    assert post("post_likes", {"post_id": p["id"], "user_id": a.id}, b).status_code == 403  # spoof
    assert denied(patch("post_likes", {"deleted": True}, b, params={"user_id": f"eq.{a.id}"}))

    # delete comment and post (soft). Text is scrubbed; deletion is final.
    dc = ok(patch("post_comments", {"deleted": True}, b, params={"id": f"eq.{c['id']}"}))[0]
    assert dc["deleted"] is True and dc["body"] == "[deleted]"
    dp = ok(patch("posts", {"deleted": True}, a, params={"id": f"eq.{p['id']}"}))[0]
    assert dp["deleted"] is True and dp["body"] == "[deleted]"
    again = ok(patch("posts", {"deleted": False, "body": "back"}, a, params={"id": f"eq.{p['id']}"}))[0]
    assert again["deleted"] is True and again["body"] == "[deleted]"
    # anon: gone; signed-in: still pulled (as deleted) so other devices remove it
    assert ok(get("posts", params={"id": f"eq.{p['id']}"})) == []
    assert ok(get("post_comments", params={"id": f"eq.{c['id']}"})) == []
    assert ok(get("public_feed", params={"id": f"eq.{p['id']}"})) == []
    assert ok(get("posts", b, params={"id": f"eq.{p['id']}"}))[0]["deleted"] is True
    # no comments/likes on deleted posts, and no hard deletes at all
    assert post("post_comments", {"post_id": p["id"], "body": "late"}, b).status_code == 403
    r = S.delete(f"{URL}/rest/v1/posts", headers=_headers(a), params={"id": f"eq.{p['id']}"})
    assert r.status_code in (401, 403)


def test_three_distinct_reports_hide_a_post_and_a_comment():
    a, b = worker(name="Eva Novakova"), worker(name="Jan Dlouhy")
    p = ok(post("posts", {"body": "Nahlaseny prispevek"}, a), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": "Nahlaseny komentar"}, b), 201)[0]
    other = ok(post("post_comments", {"post_id": p["id"], "body": "Slusny komentar"}, a), 201)[0]
    pid, cid = {"id": f"eq.{p['id']}"}, {"id": f"eq.{c['id']}"}
    # clients cannot hide (or pre-hide) content themselves
    assert ok(post("posts", {"body": "x", "hidden": True}, a), 201)[0]["hidden"] is False
    assert ok(patch("posts", {"hidden": True}, a, params=pid))[0]["hidden"] is False

    reporters = [worker(), worker(), worker()]
    # the authors' own reports do not count
    ok(post("reports", {"target_kind": "post", "target_id": p["id"]}, a), 201)
    ok(post("reports", {"target_kind": "comment", "target_id": c["id"]}, b), 201)
    for u in reporters[:2]:
        ok(post("reports", {"target_kind": "post", "target_id": p["id"], "reason": "spam"}, u), 201)
        ok(post("reports", {"target_kind": "comment", "target_id": c["id"], "reason": "spam"}, u), 201)
    assert ok(get("public_feed", params=pid))[0]["comment_count"] == 2
    assert ok(get("post_comments", params=cid)) != []

    # third distinct reporter: the comment is hidden first
    ok(post("reports", {"target_kind": "comment", "target_id": c["id"]}, reporters[2]), 201)
    assert ok(get("post_comments", params=cid)) == []                    # anon
    assert ok(get("post_comments", worker(), params=cid)) == []          # other users
    assert ok(get("public_feed", params=pid))[0]["comment_count"] == 1
    own = ok(get("post_comments", b, params=cid))
    assert own[0]["hidden"] is True                                      # author syncs the flag
    assert ok(patch("post_comments", {"hidden": False}, b, params=cid))[0]["hidden"] is True

    ok(post("reports", {"target_kind": "post", "target_id": p["id"]}, reporters[2]), 201)
    assert ok(get("posts", params=pid)) == []                            # anon
    assert ok(get("public_feed", params=pid)) == []
    assert ok(get("public_feed", reporters[0], params=pid)) == []
    assert ok(get("posts", worker(), params=pid)) == []                  # other users
    assert ok(get("posts", a, params=pid))[0]["hidden"] is True          # author still sees it, flagged
    assert ok(patch("posts", {"hidden": False}, a, params=pid))[0]["hidden"] is True
    # comments under a hidden post are gone for anon; nobody can add more or like it
    assert ok(get("post_comments", params={"id": f"eq.{other['id']}"})) == []
    assert post("post_comments", {"post_id": p["id"], "body": "late"}, b).status_code == 403
    assert post("post_likes", {"post_id": p["id"]}, b).status_code == 403


def test_private_profile_is_invisible_to_anon():
    w = signup("Klara Mlada", "worker", 19)
    e = employer("Soukroma Firma")
    pub = worker(name="Verejny Clovek")
    p = ok(post("posts", {"body": "Soukromy prispevek"}, w), 201)[0]
    pub_post = ok(post("posts", {"body": "Verejny prispevek"}, pub), 201)[0]
    c = ok(post("post_comments", {"post_id": pub_post["id"], "body": "Soukromy komentar"}, w), 201)[0]
    job = new_job(e)
    ok(patch("profiles", {"private_profile": True}, w, params={"id": f"eq.{w.id}"}))
    ok(patch("profiles", {"private_profile": True}, e, params={"id": f"eq.{e.id}"}))

    # anon (website): no profile, no posts, comments or jobs, no reviews
    assert ok(get("profiles", params={"id": f"eq.{w.id}"})) == []
    assert ok(get("profiles", params={"id": f"in.({w.id},{e.id})"})) == []
    assert ok(get("public_feed", params={"author_id": f"eq.{w.id}"})) == []
    assert ok(get("posts", params={"id": f"eq.{p['id']}"})) == []
    assert ok(get("post_comments", params={"id": f"eq.{c['id']}"})) == []
    assert ok(get("public_feed", params={"id": f"eq.{pub_post['id']}"}))[0]["comment_count"] == 0
    assert ok(get("public_jobs", params={"employer_id": f"eq.{e.id}"})) == []
    assert ok(get("jobs", params={"id": f"eq.{job['id']}"})) == []
    # public people are unaffected
    assert len(ok(get("profiles", params={"id": f"eq.{pub.id}"}))) == 1
    assert len(ok(get("public_feed", params={"id": f"eq.{pub_post['id']}"}))) == 1

    # signed-in users still see everything, with the masked name
    viewer = worker()
    assert ok(get("profiles", viewer, params={"id": f"eq.{w.id}"}))[0]["display_name"] == "Klara M."
    assert ok(get("public_feed", viewer, params={"id": f"eq.{p['id']}"}))[0]["author_name"] == "Klara M."
    assert len(ok(get("post_comments", viewer, params={"id": f"eq.{c['id']}"}))) == 1
    assert len(ok(get("public_jobs", viewer, params={"employer_id": f"eq.{e.id}"}))) == 1

    # reviews involving a private profile are not public either
    w2 = worker(name="Recenze Autor")
    e2 = employer("Verejna Firma")
    job2, _ = complete_application(e2, w2)
    ok(post("reviews", {"job_id": job2["id"], "target_id": e2.id, "rating": 5, "comment": "Super"}, w2), 201)
    assert len(ok(get("reviews", params={"target_id": f"eq.{e2.id}"}))) == 1
    ok(patch("profiles", {"private_profile": True}, w2, params={"id": f"eq.{w2.id}"}))
    assert ok(get("reviews", params={"target_id": f"eq.{e2.id}"})) == []
    assert len(ok(get("reviews", viewer, params={"target_id": f"eq.{e2.id}"}))) == 1

    # going public again restores everything
    ok(patch("profiles", {"private_profile": False}, w, params={"id": f"eq.{w.id}"}))
    assert ok(get("profiles", params={"id": f"eq.{w.id}"}))[0]["display_name"] == "Klara Mlada"
    assert len(ok(get("public_feed", params={"author_id": f"eq.{w.id}"}))) == 1


def test_saved_jobs_upsert_and_toggle():
    e, w = employer(), worker()
    job = new_job(e)
    hdr = "return=representation,resolution=merge-duplicates"
    s = ok(post("saved_jobs", {"user_id": w.id, "job_id": job["id"]}, w, prefer=hdr))[0]
    assert s["deleted"] is False
    s = ok(post("saved_jobs", {"user_id": w.id, "job_id": job["id"], "deleted": True}, w, prefer=hdr))[0]
    assert s["deleted"] is True
    assert ok(get("saved_jobs", e)) == []
    assert post("saved_jobs", {"user_id": e.id, "job_id": job["id"]}, w).status_code == 403


# ----------------------------------------------------------------------------
# incremental sync
# ----------------------------------------------------------------------------

def test_incremental_pull_returns_changed_rows_in_order():
    a = worker(name="Sync Tester")
    old = ok(post("posts", {"body": "stary prispevek"}, a), 201)[0]
    untouched = ok(post("posts", {"body": "nezmeneny"}, a), 201)[0]
    cursor = ok(get("posts", a, params={"author_id": f"eq.{a.id}", "order": "updated_at.desc",
                                        "limit": 1}))[0]["updated_at"]
    time.sleep(0.05)
    new1 = ok(post("posts", {"body": "novy 1"}, a), 201)[0]
    ok(patch("posts", {"body": "upraveny"}, a, params={"id": f"eq.{old['id']}"}))
    new2 = ok(post("posts", {"body": "novy 2"}, a), 201)[0]
    ok(patch("posts", {"deleted": True}, a, params={"id": f"eq.{new1['id']}"}))

    rows = ok(get("posts", a, params={"author_id": f"eq.{a.id}", "updated_at": f"gt.{cursor}",
                                      "order": "updated_at.asc", "limit": 500}))
    ids = [r["id"] for r in rows]
    assert untouched["id"] not in ids
    assert ids == [old["id"], new2["id"], new1["id"]]          # by last change
    assert [r["updated_at"] for r in rows] == sorted(r["updated_at"] for r in rows)
    deleted = [r for r in rows if r["id"] == new1["id"]][0]
    assert deleted["deleted"] is True                          # soft-deleted rows are pulled
    # client cannot forge updated_at (cursor integrity)
    forged = ok(patch("posts", {"updated_at": "2000-01-01T00:00:00Z"}, a,
                      params={"id": f"eq.{new2['id']}"}))[0]
    assert forged["updated_at"] > cursor
    # next pull from the last cursor returns only the newer change
    cursor2 = rows[-1]["updated_at"]
    rows2 = ok(get("posts", a, params={"author_id": f"eq.{a.id}", "updated_at": f"gt.{cursor2}",
                                       "order": "updated_at.asc"}))
    assert [r["id"] for r in rows2] == [new2["id"]]


def test_incremental_pull_on_jobs_and_applications():
    e, w = employer(), worker()
    job = new_job(e)
    cursor = job["updated_at"]
    time.sleep(0.05)
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    rows = ok(get("jobs", e, params={"updated_at": f"gt.{cursor}", "employer_id": f"eq.{e.id}",
                                     "order": "updated_at.asc", "limit": 500}))
    assert [(r["id"], r["status"]) for r in rows] == [(job["id"], "closed")]
    job2 = new_job(e)
    app = ok(apply(w, job2), 201)[0]
    ok(set_status(e, app["id"], "accepted"))
    rows = ok(get("applications", w, params={"updated_at": f"gt.{app['updated_at']}",
                                             "order": "updated_at.asc"}))
    assert [(r["id"], r["status"]) for r in rows] == [(app["id"], "accepted")]


# ----------------------------------------------------------------------------
# client contract amendment (application history, reconciliation, pair tables,
# own-profile edits, mark-as-read)
# ----------------------------------------------------------------------------

def test_applicant_keeps_reading_job_closed_hidden_or_over_age_unless_blocked():
    e = employer()
    teen = worker(age=16)
    job = new_job(e, min_age=15, title="Historie prihlasek")
    jid = {"id": f"eq.{job['id']}"}
    ok(apply(teen, job), 201)
    # employer raises the age limit, then closes the job
    ok(patch("jobs", {"min_age": 17}, e, params=jid))
    assert len(ok(get("jobs", teen, params=jid))) == 1
    assert ok(get("jobs", worker(age=16), params=jid)) == []      # non-applicant teen: no
    # Raised to 18, an old application no longer opens it to the teen: a job for
    # adults' words never reach them (policy jobs_select_auth,
    # 20261229000600_review_followups.sql); back under 18, it does again.
    ok(patch("jobs", {"min_age": 18}, e, params=jid))
    assert ok(get("jobs", teen, params=jid)) == []
    ok(patch("jobs", {"min_age": 17}, e, params=jid))
    assert len(ok(get("jobs", teen, params=jid))) == 1
    ok(patch("jobs", {"status": "closed"}, e, params=jid))
    assert ok(get("jobs", teen, params=jid))[0]["status"] == "closed"
    # hidden by moderation: still readable by the applicant only
    for _ in range(3):
        ok(post("reports", {"target_kind": "job", "target_id": job["id"]}, worker()), 201)
    row = ok(get("jobs", teen, params=jid))
    assert row and row[0]["hidden"] is True
    assert ok(get("jobs", worker(), params=jid)) == []
    assert ok(get("jobs", params=jid)) == []
    # blocking wins, in both directions
    ok(post("blocked_users", {"blocked_id": teen.id}, e), 201)
    assert ok(get("jobs", teen, params=jid)) == []
    ok(patch("blocked_users", {"deleted": True}, e, params={"blocked_id": f"eq.{teen.id}"}))
    assert len(ok(get("jobs", teen, params=jid))) == 1
    ok(post("blocked_users", {"blocked_id": e.id}, teen), 201)
    assert ok(get("jobs", teen, params=jid)) == []


def reconcile_rows(table, user):
    """Every row of `table` the user can read, with select=id in pages of 1000
    ordered by id, as the app's reconcile reads them. The server sends at most
    1000 rows per request (db-max-rows), so a single request misses rows once a
    database that isn't reset between runs holds more than that. Each page
    starts after the last id seen, so rows other tests add or hide meanwhile
    can't shift a page over this test's row."""
    rows = []
    while True:
        params = {"select": "id", "order": "id", "limit": 1000}
        if rows:
            params["id"] = f"gt.{rows[-1]['id']}"
        page = ok(get(table, user, params=params))
        rows += page
        if len(page) < 1000:
            return rows


def test_reconcile_with_select_id():
    e, w = employer(), worker()
    job = new_job(e)
    p = ok(post("posts", {"body": "reconcile"}, e), 201)[0]
    ids = {r["id"] for r in reconcile_rows("jobs", w)}
    assert job["id"] in ids
    rows = reconcile_rows("posts", w)
    assert all(set(r) == {"id"} for r in rows) and p["id"] in {r["id"] for r in rows}
    ok(post("blocked_users", {"blocked_id": e.id}, w), 201)
    assert job["id"] not in {r["id"] for r in reconcile_rows("jobs", w)}
    assert p["id"] not in {r["id"] for r in reconcile_rows("posts", w)}


SYNCED = ["profiles", "jobs", "applications", "conversations", "messages", "reviews", "transactions",
          "notifications", "saved_jobs", "blocked_users", "reports", "posts", "post_comments", "post_likes"]


def test_every_synced_table_supports_incremental_pull():
    u = worker()
    for t in SYNCED:
        r = get(t, u, params={"updated_at": "gt.2000-01-01T00:00:00+00:00", "order": "updated_at.asc",
                              "limit": 500, "select": "updated_at,created_at"})
        assert r.status_code == 200, (t, r.text)
    for t in ("saved_jobs", "blocked_users", "post_likes"):
        assert get(t, u, params={"select": "created_at,updated_at,deleted"}).status_code == 200


@pytest.mark.parametrize("table,a,b", [("saved_jobs", "user_id", "job_id"),
                                       ("blocked_users", "blocker_id", "blocked_id"),
                                       ("post_likes", "post_id", "user_id")])
def test_pair_tables_upsert_on_conflict_and_soft_remove(table, a, b):
    me, e = worker(), employer()
    job = new_job(e)
    pst = ok(post("posts", {"body": "pair"}, e), 201)[0]
    vals = {"saved_jobs": {"user_id": me.id, "job_id": job["id"]},
            "blocked_users": {"blocker_id": me.id, "blocked_id": e.id},
            "post_likes": {"post_id": pst["id"], "user_id": me.id}}[table]
    prefer = "resolution=merge-duplicates,return=representation"
    q = {"on_conflict": f"{a},{b}"}
    row = ok(post(table, dict(vals, deleted=False), me, params=q, prefer=prefer))
    assert len(row) == 1 and row[0]["deleted"] is False and row[0]["created_at"]
    again = ok(post(table, dict(vals, deleted=False), me, params=q, prefer=prefer))  # re-push
    assert again[0]["created_at"] == row[0]["created_at"]
    if table == "blocked_users":
        ok(patch(table, {"deleted": True}, me, params={a: f"eq.{vals[a]}", b: f"eq.{vals[b]}"}))
        row = ok(get(table, me, params={a: f"eq.{vals[a]}", b: f"eq.{vals[b]}"}))
    else:
        row = ok(patch(table, {"deleted": True}, me, params={a: f"eq.{vals[a]}", b: f"eq.{vals[b]}"}))
    assert row[0]["deleted"] is True
    # re-add after removal via the same upsert
    row = ok(post(table, dict(vals, deleted=False), me, params=q, prefer=prefer))
    assert row[0]["deleted"] is False
    # someone else cannot upsert/patch my pair row
    other = worker()
    assert post(table, dict(vals, deleted=True), other, params=q, prefer=prefer).status_code in (401, 403)
    assert denied(patch(table, {"deleted": True}, other, params={a: f"eq.{vals[a]}", b: f"eq.{vals[b]}"}))
    assert ok(get(table, me, params={a: f"eq.{vals[a]}", b: f"eq.{vals[b]}"}))[0]["deleted"] is False


def test_own_profile_and_private_details_patches():
    w = signup("Karolina Horakova", "worker", 17)
    me = {"id": f"eq.{w.id}"}
    mine = {"user_id": f"eq.{w.id}"}
    p = ok(patch("profiles", {"bio": "Studentka", "skills": "Excel,English", "location": "Praha 4",
                              "private_profile": True}, w, params=me))[0]
    assert (p["bio"], p["skills"], p["location"], p["display_name"]) == \
        ("Studentka", "Excel,English", "Praha 4", "Karolina H.")
    by = YEAR - 18
    d = ok(patch("private_details", {"full_name": "Karolina Novakova", "phone": "777123456",
                                     "birth_year": by}, w, params=mine))[0]
    assert d["full_name"] == "Karolina Novakova" and d["birth_year"] == by
    assert ok(get("profiles", w, params=me))[0]["display_name"] == "Karolina N."
    # correcting to a later year (younger, stricter) is allowed, but not below 15 ...
    assert ok(patch("private_details", {"birth_year": by + 1}, w, params=mine))[0]["birth_year"] == by + 1
    assert patch("private_details", {"birth_year": YEAR - 10}, w, params=mine).status_code == 403
    # ... while an earlier year (older => unlocks 18+ jobs) is refused
    assert patch("private_details", {"birth_year": by - 5}, w, params=mine).status_code == 403
    assert patch("private_details", {"birth_year": None}, w, params=mine).status_code == 403


def test_mark_read_by_recipient_and_owner():
    a, b = worker(), employer()
    conv = _conversation(a, b)
    m = ok(post("messages", {"conversation_id": conv["id"], "body": "ahoj"}, a), 201)[0]
    # the sender cannot mark their own message read (silently kept)
    assert ok(patch("messages", {"read": True}, a, params={"id": f"eq.{m['id']}"}))[0]["read"] is False
    assert ok(patch("messages", {"read": True}, b, params={"id": f"eq.{m['id']}"}))[0]["read"] is True
    n = [x for x in notifications(b) if x["kind"] == "message"][0]
    assert ok(patch("notifications", {"read": True}, b, params={"id": f"eq.{n['id']}"}))[0]["read"] is True
    assert denied(patch("notifications", {"read": False}, a, params={"id": f"eq.{n['id']}"}))


# ----------------------------------------------------------------------------
# spec fields and workflow rules (20261203010000_spec_fields.sql)
# ----------------------------------------------------------------------------

def test_application_transitions_follow_the_spec_workflow():
    e, w = employer(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    ok(set_status(e, app["id"], "accepted"))
    ok(set_status(e, app["id"], "in_progress"))
    assert set_status(e, app["id"], "accepted").status_code == 403      # never backwards
    assert set_status(e, app["id"], "pending").status_code == 403
    # once under way the worker can no longer withdraw, nor can it be rejected
    assert set_status(w, app["id"], "withdrawn").status_code == 403
    assert set_status(e, app["id"], "rejected").status_code == 403
    # only the employer confirms completion
    assert set_status(w, app["id"], "completed").status_code == 403
    ok(set_status(e, app["id"], "completed"))
    # confirming twice is harmless: still one transaction, one notification
    assert ok(set_status(e, app["id"], "completed"))[0]["status"] == "completed"
    assert len(ok(get("transactions", e))) == 1
    assert [x["title"] for x in notifications(w)].count("Job completed") == 1
    assert set_status(e, app["id"], "in_progress").status_code == 403   # completed is final


def test_employer_steps_taken_offline_arrive_as_one_jump():
    # A device pushes only its latest state: accept + start + confirm done
    # offline reach the server as pending -> completed. That is the employer's
    # own path, so it is accepted (with one transaction); a worker can't.
    e, w = employer(), worker()
    job = new_job(e, payment=300, payment_type="fixed")
    app = ok(apply(w, job), 201)[0]
    assert set_status(w, app["id"], "completed").status_code == 403
    assert ok(set_status(e, app["id"], "completed"))[0]["status"] == "completed"
    tx = ok(get("transactions", e))
    assert len(tx) == 1 and float(tx[0]["amount"]) == 300
    a2 = ok(apply(worker(), new_job(e)), 201)[0]
    ok(set_status(e, a2["id"], "accepted"))
    assert ok(set_status(e, a2["id"], "completed"))[0]["status"] == "completed"
    a3 = ok(apply(worker(), new_job(e)), 201)[0]
    ok(set_status(e, a3["id"], "rejected"))
    assert set_status(e, a3["id"], "completed").status_code == 403    # rejected is final


def test_review_comment_length_and_rating_limits():
    e, w = employer(), worker()
    job, _ = complete_application(e, w)
    body = {"job_id": job["id"], "target_id": e.id, "rating": 5}
    assert post("reviews", {**body, "comment": "x" * 1001}, w).status_code == 400
    assert post("reviews", {**body, "rating": 0}, w).status_code in (400, 403)
    assert post("reviews", {**body, "rating": 6}, w).status_code in (400, 403)
    ok(post("reviews", {**body, "comment": "x" * 1000}, w), 201)


def test_spec_job_fields_and_category_name():
    e = employer()
    job = new_job(e, duration_kind="days", experience_level="some", category="Social media management")
    assert (job["duration_kind"], job["experience_level"]) == ("days", "some")
    plain = new_job(e)
    assert (plain["duration_kind"], plain["experience_level"]) == ("hours", "none")
    # the website (anon) sees the new fields through public_jobs and the table
    pj = ok(get("public_jobs", params={"id": f"eq.{job['id']}"}))[0]
    assert (pj["duration_kind"], pj["experience_level"]) == ("days", "some")
    row = ok(get("jobs", params={"id": f"eq.{job['id']}", "select": "duration_kind,experience_level"}))[0]
    assert row == {"duration_kind": "days", "experience_level": "some"}
    # only the fixed values (and the spec's category name) are accepted
    body = {"title": "x", "category": "Tutoring", "location": "Praha 1", "payment": 100}
    assert post("jobs", {**body, "duration_kind": "forever"}, e).status_code == 400
    assert post("jobs", {**body, "experience_level": "guru"}, e).status_code == 400
    assert post("jobs", {**body, "category": "Social posts"}, e).status_code == 400
    assert ok(patch("jobs", {"duration_kind": "ongoing"}, e,
                    params={"id": f"eq.{plain['id']}"}))[0]["duration_kind"] == "ongoing"


def test_profile_experience_is_public_and_limited():
    w = worker()
    me = {"id": f"eq.{w.id}"}
    assert ok(patch("profiles", {"experience": "Two summers at a cafe"}, w, params=me))[0]["experience"] \
        == "Two summers at a cafe"
    assert ok(get("profiles", params={**me, "select": "experience"}))[0]["experience"] == "Two summers at a cafe"
    assert patch("profiles", {"experience": "x" * 2001}, w, params=me).status_code == 400


def test_long_messages_up_to_4000_characters():
    a, b = worker(), employer()
    conv = _conversation(a, b)
    ok(post("messages", {"conversation_id": conv["id"], "body": "x" * 4000}, a), 201)
    assert post("messages", {"conversation_id": conv["id"], "body": "x" * 4001}, a).status_code == 400


def test_legacy_social_media_category_is_renamed_not_refused():
    # Apps released before the rename still send "Social media". Refusing it
    # would make their app undo the employer's new job, so it is renamed.
    e = employer()
    job = new_job(e, category="Social media")
    assert job["category"] == "Social media management"
    other = new_job(e)
    row = ok(patch("jobs", {"category": "Social media", "title": "Posts"}, e,
                   params={"id": f"eq.{other['id']}"}))[0]
    assert (row["category"], row["title"]) == ("Social media management", "Posts")
    # an update that leaves the category alone keeps working as before
    assert ok(patch("jobs", {"title": "Posts 2"}, e,
                    params={"id": f"eq.{other['id']}"}))[0]["category"] == "Social media management"


# ----------------------------------------------------------------------------
# 20261204000000_qa_fixes.sql
# ----------------------------------------------------------------------------

def test_worker_can_apply_again_after_withdrawing():
    e, w = employer(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    ok(set_status(w, app["id"], "withdrawn"))
    # reopening the same row: pending again with a new cover message
    again = ok(patch("applications", {"status": "pending", "cover_message": "Back again"}, w,
                     params={"id": f"eq.{app['id']}"}))[0]
    assert again["status"] == "pending" and again["cover_message"] == "Back again"
    assert any("applied again" in n["body"] for n in notifications(e))
    # and it carries on through the workflow as usual
    assert ok(set_status(e, app["id"], "accepted"))[0]["status"] == "accepted"
    # only the worker may reopen, and only their own withdrawn application
    a2 = ok(apply(worker(), job), 201)[0]
    ok(set_status(e, a2["id"], "rejected"))
    assert patch("applications", {"status": "pending"}, w, params={"id": f"eq.{a2['id']}"}).json() == []
    assert set_status(e, a2["id"], "pending").status_code == 403


def test_cannot_apply_again_to_a_closed_job():
    e, w = employer(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    ok(set_status(w, app["id"], "withdrawn"))
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))
    assert set_status(w, app["id"], "pending").status_code == 403


def test_employer_deletes_own_job_and_applicants_are_told():
    e, w1, w2 = employer(), worker(), worker()
    job = new_job(e, title="Delete me")
    a1 = ok(apply(w1, job), 201)[0]
    ok(apply(w2, job), 201)
    ok(set_status(e, a1["id"], "accepted"))
    conv = _conversation(e, w1, job)
    # nobody else may delete it
    assert S.delete(f"{URL}/rest/v1/jobs", headers=_headers(w1), params={"id": f"eq.{job['id']}"}).json() == []
    assert S.delete(f"{URL}/rest/v1/jobs", headers=_headers(employer()), params={"id": f"eq.{job['id']}"}).json() == []
    r = S.delete(f"{URL}/rest/v1/jobs", headers=_headers(e), params={"id": f"eq.{job['id']}"})
    assert [x["id"] for x in ok(r)] == [job["id"]]
    assert ok(get("jobs", e, params={"id": f"eq.{job['id']}"})) == []
    assert ok(get("public_jobs", params={"id": f"eq.{job['id']}"})) == []
    for w in (w1, w2):
        removed = [n for n in notifications(w) if n["kind"] == "job_removed"]
        assert len(removed) == 1 and "Delete me" in removed[0]["body"]
        assert ok(get("applications", w)) == []
    # the conversation about it stays, no longer tied to the job
    kept = ok(get("conversations", e, params={"id": f"eq.{conv['id']}"}))
    assert len(kept) == 1 and kept[0]["job_id"] is None


def test_job_with_work_under_way_cannot_be_deleted():
    e, w = employer(), worker()
    job, app = complete_application(e, w)
    r = S.delete(f"{URL}/rest/v1/jobs", headers=_headers(e), params={"id": f"eq.{job['id']}"})
    assert ok(r) == []
    assert len(ok(get("jobs", e, params={"id": f"eq.{job['id']}"}))) == 1


def test_private_profile_masks_name_in_notifications_already_sent():
    e, w = employer(), worker(name="Eva Novakova")
    job = new_job(e, title="Masking job")
    ok(apply(w, job), 201)
    assert any("Eva Novakova" in n["body"] for n in notifications(e))
    ok(patch("profiles", {"private_profile": True}, w, params={"id": f"eq.{w.id}"}))
    bodies = [n["body"] for n in notifications(e)]
    assert not any("Eva Novakova" in b for b in bodies)
    assert any("Eva N." in b for b in bodies)


def test_no_reviews_across_a_block():
    e, w = employer(), worker()
    job, app = complete_application(e, w)
    ok(post("blocked_users", {"blocker_id": w.id, "blocked_id": e.id}, w), 201)
    assert post("reviews", {"job_id": job["id"], "reviewer_id": w.id, "target_id": e.id, "rating": 5}, w).status_code in (401, 403)
    assert post("reviews", {"job_id": job["id"], "reviewer_id": e.id, "target_id": w.id, "rating": 5}, e).status_code in (401, 403)


def test_hourly_job_is_paid_for_the_hours_confirmed():
    e, w = employer(), worker()
    job = new_job(e, payment_type="hourly", payment=280)
    app = ok(apply(w, job), 201)[0]
    # nobody sets hours on a new application, and the worker never sets them
    assert post("applications", {"job_id": new_job(e)["id"], "cover_message": "x", "hours": 3}, w).status_code == 403
    for st in ("accepted", "in_progress"):
        ok(set_status(e, app["id"], st))
    assert denied(patch("applications", {"hours": 9}, w, params={"id": f"eq.{app['id']}"}))
    # the employer can't set hours without completing either
    assert patch("applications", {"hours": 9}, e, params={"id": f"eq.{app['id']}"}).status_code == 403
    done = ok(patch("applications", {"status": "completed", "hours": 3.5}, e, params={"id": f"eq.{app['id']}"}))[0]
    assert float(done["hours"]) == 3.5
    tx = ok(get("transactions", e, params={"application_id": f"eq.{app['id']}"}))
    assert len(tx) == 1 and float(tx[0]["amount"]) == 980.0
    # and the hours are final
    assert patch("applications", {"hours": 10}, e, params={"id": f"eq.{app['id']}"}).status_code == 403
    # a fixed-price job is paid its price, as before
    job2, app2 = complete_application(e, worker(), payment_type="fixed", payment=500)
    tx2 = ok(get("transactions", e, params={"application_id": f"eq.{app2['id']}"}))
    assert float(tx2[0]["amount"]) == 500.0


def test_publishing_a_draft_counts_as_posting_it():
    e = employer()
    draft = new_job(e, status="draft")
    time.sleep(1.1)
    opened = ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))[0]
    when = lambda row: datetime.datetime.fromisoformat(row["created_at"])
    assert when(opened) > when(draft)
    # closing and reopening a published job leaves it alone
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{draft['id']}"}))
    again = ok(patch("jobs", {"status": "open"}, e, params={"id": f"eq.{draft['id']}"}))[0]
    assert when(again) == when(opened)


def test_comment_notifies_the_post_author_but_not_a_self_comment():
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    p = ok(post("posts", {"body": "Hledam parta na sobotu"}, a), 201)[0]
    ok(post("post_comments", {"post_id": p["id"], "body": "Muzu ja, napis mi"}, b), 201)
    ok(post("post_comments", {"post_id": p["id"], "body": "Diky, ozvu se"}, a), 201)
    mine = [n for n in notifications(a) if n["kind"] == "comment"]
    assert len(mine) == 1, mine
    assert mine[0]["link_id"] == p["id"]
    assert mine[0]["title"] == "New comment on your post"
    assert mine[0]["body"].startswith("Ondrej Velky: Muzu ja")
    assert [n for n in notifications(b) if n["kind"] == "comment"] == []


# The comment-notification trigger's own guards. Row-level security already
# refuses a comment across a block or on a deleted post, so to reach the
# trigger the comment is written with the service key, which bypasses RLS
# (as a server-side job or a later policy change could). A comment written
# the same way on a visible post does notify, so a missing notification
# below is the guard's doing.
def service_comment(post_id, author):
    h = {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}", "Content-Type": "application/json",
         "Prefer": "return=representation"}
    r = S.post(f"{URL}/rest/v1/post_comments", headers=h,
               json={"post_id": post_id, "author_id": author.id, "body": "Napisu ti"})
    return ok(r, 201)[0]


def comment_notes(user):
    return [n for n in notifications(user) if n["kind"] == "comment"]


@pytest.mark.parametrize("author_blocks", [True, False], ids=["author_blocks", "commenter_blocks"])
def test_no_comment_notification_across_a_block(author_blocks):
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    p = ok(post("posts", {"body": "Hledam parta na sobotu"}, a), 201)[0]
    service_comment(p["id"], b)
    assert len(comment_notes(a)) == 1          # the service path does notify
    blocker, blocked = (a, b) if author_blocks else (b, a)
    ok(post("blocked_users", {"blocked_id": blocked.id}, blocker), 201)
    assert post("post_comments", {"post_id": p["id"], "body": "hi"}, b).status_code == 403
    service_comment(p["id"], b)
    assert len(comment_notes(a)) == 1, comment_notes(a)
    assert comment_notes(b) == []


def test_no_comment_notification_on_a_deleted_post():
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    p = ok(post("posts", {"body": "Kdo jde na brigadu?"}, a), 201)[0]
    service_comment(p["id"], b)
    assert len(comment_notes(a)) == 1
    ok(patch("posts", {"deleted": True}, a, params={"id": f"eq.{p['id']}"}))
    assert post("post_comments", {"post_id": p["id"], "body": "late"}, b).status_code == 403
    service_comment(p["id"], b)
    assert len(comment_notes(a)) == 1, comment_notes(a)


def _db_scalar(sql):
    """One value from the dev database, as the postgres role (stack.sh's container)."""
    out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                          "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                          "-U", "postgres", "-d", "postgres", "-c", sql],
                         capture_output=True, text=True, check=True).stdout
    return out.strip()


def open_verification_on_the_test_stack():
    """Opens employer verification on the test stack, past the owner's readiness
    check (20261229000300_verification_ready.sql: the stack has no Vault secrets)."""
    _db_scalar("do $$ begin if to_regclass('private.verification_settings') is not null then "
               "insert into private.verification_settings as s (id, open, changed_at) values (true, true, now()) "
               "on conflict (id) do update set open = true; end if; end $$;")


@contextlib.contextmanager
def _db_lock(name, shared):
    """Holds a Postgres advisory lock (shared or exclusive) until the block ends.

    The lock belongs to a psql session kept open for the block, so it is
    released even when this process dies."""
    take = "pg_advisory_lock_shared" if shared else "pg_advisory_lock"
    psql = subprocess.Popen(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                             "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                             "-U", "postgres", "-d", "postgres"],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    try:
        psql.stdin.write(f"select {take}(hashtext('{name}')); select 'held';\n")
        psql.stdin.flush()
        for line in psql.stdout:
            if line.strip() == "held":
                break
        else:
            raise RuntimeError(f"advisory lock {name!r} not taken (psql exited {psql.wait()})")
        yield
    finally:
        psql.stdin.close()
        psql.wait(timeout=60)


@pytest.mark.parametrize("role", ["anon", "authenticated"])
def test_comment_trigger_function_is_not_callable_by_clients(role):
    fn = "private.post_comments_after_insert()"
    assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f"
    # Nor reachable through the API under any name.
    u = None if role == "anon" else worker()
    r = post("rpc/post_comments_after_insert", {}, u)
    assert r.status_code in (401, 403, 404), r.text


# ----------------------------------------------------------------------------
# sync between an account's devices (20261206000000_sync_fixes.sql)
# ----------------------------------------------------------------------------

def _details(user):
    return ok(get("private_details", user, params={"user_id": f"eq.{user.id}"}))[0]


def _ts(value):
    return datetime.datetime.fromisoformat(value)


def test_unblocking_tells_both_peoples_devices_to_pull_again():
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    before_a, before_b = _details(a), _details(b)
    ok(post("blocked_users", {"blocked_id": b.id}, a), 201)
    # Blocking needs no full pull (what is hidden is dropped by each device).
    assert _details(a) == before_a
    assert _details(b) == before_b
    ok(patch("blocked_users", {"deleted": True}, a, params={"blocked_id": f"eq.{b.id}"}))
    after_a, after_b = _details(a), _details(b)
    # The blocker's own stamp moves; the blocked person's devices get a
    # separate one, which they act on at most every few minutes (the
    # blocker could otherwise make them pull everything again in a loop).
    assert after_a["blocks_changed_at"] and after_b["unblocked_by_others_at"]
    assert before_a["blocks_changed_at"] is None or _ts(after_a["blocks_changed_at"]) > _ts(before_a["blocks_changed_at"])
    assert after_a["unblocked_by_others_at"] == before_a["unblocked_by_others_at"]
    assert after_b["blocks_changed_at"] == before_b["blocks_changed_at"]
    # The blocked person learns only that something changed, not who: their
    # blocked_users stays invisible to them.
    assert ok(get("blocked_users", b)) == []


def test_blocks_changed_at_is_not_client_writable():
    w = worker()
    ok(patch("private_details", {"blocks_changed_at": "2030-01-01T00:00:00+00:00",
                                 "unblocked_by_others_at": "2030-01-01T00:00:00+00:00"}, w,
             params={"user_id": f"eq.{w.id}"}))
    assert _details(w)["blocks_changed_at"] is None
    assert _details(w)["unblocked_by_others_at"] is None


def test_hidden_categories_are_kept_with_the_account_and_private():
    w, other = worker(), worker()
    assert _details(w)["hidden_categories"] is None          # never chosen yet
    ok(patch("private_details", {"hidden_categories": ["Pet sitting", "Gardening"]}, w,
             params={"user_id": f"eq.{w.id}"}))
    assert _details(w)["hidden_categories"] == ["Pet sitting", "Gardening"]
    assert ok(get("private_details", other, params={"user_id": f"eq.{w.id}"})) == []
    r = patch("private_details", {"hidden_categories": ["x" * 101]}, w, params={"user_id": f"eq.{w.id}"})
    assert r.status_code >= 400
    r = patch("private_details", {"hidden_categories": [f"c{i}" for i in range(51)]}, w,
              params={"user_id": f"eq.{w.id}"})
    assert r.status_code >= 400


def _ago(**kw):
    return (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(**kw)).isoformat()


def _written(seconds):
    """What the app sends with an item written offline: how long ago, by its own clock."""
    return {"X-Written-Ago": str(seconds)}


def test_offline_written_items_keep_their_time_within_bounds():
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    now = datetime.datetime.now(datetime.timezone.utc)
    # A post written offline three minutes ago keeps that time.
    p = ok(post("posts", {"body": "Napsano v autobuse"}, a, extra=_written(180)), 201)[0]
    assert abs((now - _ts(p["created_at"])).total_seconds() - 180) < 30
    # Nothing can be dated more than a week back ...
    old = ok(post("posts", {"body": "Stary"}, a, extra=_written(30 * 86400)), 201)[0]
    assert 7 * 86400 - 60 < (now - _ts(old["created_at"])).total_seconds() < 7 * 86400 + 60
    # ... nor a comment before its post.
    c = ok(post("post_comments", {"post_id": p["id"], "body": "Driv?"}, b, extra=_written(600)), 201)[0]
    assert _ts(c["created_at"]) >= _ts(p["created_at"])
    # Messages: a week at most, and (below) not before their conversation.
    conv = ok(post("conversations", {"user_a": min(a.id, b.id), "user_b": max(a.id, b.id)}, a), 201)[0]
    m = ok(post("messages", {"conversation_id": conv["id"], "body": "Ahoj"}, a, extra=_written(40 * 86400)), 201)[0]
    assert _ts(m["created_at"]) >= _ts(conv["created_at"])
    # The conversation's last_message_at never goes back.
    after = ok(get("conversations", a, params={"id": f"eq.{conv['id']}"}))[0]
    assert _ts(after["last_message_at"]) >= _ts(m["created_at"])


def test_the_computers_clock_does_not_date_what_it_sends():
    # A computer whose clock runs three hours slow sends its own time with a
    # message written just now: the server takes its own time instead.
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    conv = ok(post("conversations", {"user_a": min(a.id, b.id), "user_b": max(a.id, b.id)}, a), 201)[0]
    ok(post("messages", {"conversation_id": conv["id"], "body": "Reply"}, b), 201)
    now = datetime.datetime.now(datetime.timezone.utc)
    slow = (now - datetime.timedelta(hours=3)).isoformat()
    m = ok(post("messages", {"conversation_id": conv["id"], "body": "I'm on my way", "created_at": slow}, a), 201)[0]
    assert abs((now - _ts(m["created_at"])).total_seconds()) < 30
    p = ok(post("posts", {"body": "Slow clock", "created_at": slow}, a), 201)[0]
    assert abs((now - _ts(p["created_at"])).total_seconds()) < 30
    # Even with how long ago it was written, only that span counts.
    m2 = ok(post("messages", {"conversation_id": conv["id"], "body": "Also now", "created_at": slow}, a,
                 extra=_written(1)), 201)[0]
    assert abs((now - _ts(m2["created_at"])).total_seconds()) < 30
    after = ok(get("conversations", b, params={"id": f"eq.{conv['id']}"}))[0]
    assert _ts(after["last_message_at"]) == _ts(m2["created_at"])
    # Nonsense is ignored rather than refused.
    for bad in ("soon", "NaN", "-5", "1e400"):
        r = ok(post("messages", {"conversation_id": conv["id"], "body": f"Bad {bad}"}, a,
                    extra={"X-Written-Ago": bad}), 201)[0]
        assert abs((now - _ts(r["created_at"])).total_seconds()) < 30


def test_a_message_cannot_be_dated_before_what_was_already_said():
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    conv = ok(post("conversations", {"user_a": min(a.id, b.id), "user_b": max(a.id, b.id)}, a), 201)[0]
    first = ok(post("messages", {"conversation_id": conv["id"], "body": "Monday then"}, a), 201)[0]
    ok(post("messages", {"conversation_id": conv["id"], "body": "OK"}, b), 201)
    # Claimed six days back: not before the conversation began, nor before
    # (or level with) what the sender already said.
    forged = ok(post("messages", {"conversation_id": conv["id"], "body": "As agreed I will not come",
                                  "created_at": _ago(days=6)}, a, extra=_written(6 * 86400)), 201)[0]
    assert _ts(forged["created_at"]) >= _ts(conv["created_at"])
    assert _ts(forged["created_at"]) > _ts(first["created_at"])
    history = ok(get("messages", a, params={"conversation_id": f"eq.{conv['id']}", "order": "created_at.asc,id.asc"}))
    assert history[0]["id"] == first["id"]
    # Messages written offline one after another keep their order, even when
    # all of them are older than the conversation.
    c, d = worker(name="Jana Nova"), worker(name="Karel Stary")
    c2 = _conversation(c, d)
    times = [ok(post("messages", {"conversation_id": c2["id"], "body": f"Offline {i}"}, c,
                     extra=_written(600 - i)), 201)[0]["created_at"] for i in range(3)]
    assert [_ts(t) for t in times] == sorted(_ts(t) for t in times)
    assert len(set(times)) == 3


# ----------------------------------------------------------------------------
# employer rules (20261206010000_employer_rules.sql): the same rules and
# notifications as the app keeps offline, with the same wording
# ----------------------------------------------------------------------------

NNBSP = " "


def _job_notes(user, job_id):
    return [(n["kind"], n["title"], n["body"]) for n in notifications(user) if n["link_id"] == job_id]


def _service_patch(table, body, **params):
    """A change made with the service key (another device of the server's own)."""
    h = {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}", "Content-Type": "application/json",
         "Prefer": "return=representation"}
    r = S.patch(f"{URL}/rest/v1/{table}", headers=h, json=body, params={k: f"eq.{v}" for k, v in params.items()})
    return ok(r)


def test_raising_min_age_closes_younger_applicants_and_tells_them():
    e = employer()
    w16, w17, w20, w17b = worker(16), worker(17), worker(20), worker(17)
    job = new_job(e, title="Sklad", min_age=15)
    a16 = ok(apply(w16, job), 201)[0]
    a17 = ok(apply(w17, job), 201)[0]
    a20 = ok(apply(w20, job), 201)[0]
    ab = ok(apply(w17b, job), 201)[0]
    ok(set_status(e, a16["id"], "accepted"))
    ok(set_status(e, ab["id"], "in_progress"))
    before = {w.id: len(notifications(w)) for w in (w16, w17, w20, w17b)}

    ok(patch("jobs", {"min_age": 18}, e, params={"id": f"eq.{job['id']}"}))
    status = {a["id"]: a["status"] for a in ok(get("applications", e, params={"job_id": f"eq.{job['id']}"}))}
    assert status == {a16["id"]: "rejected", a17["id"]: "rejected", a20["id"]: "pending",
                      ab["id"]: "in_progress"}   # work under way is left to finish
    closed = ("application_status", "Application closed",
              '"Sklad" is now only open to people aged 18 or over, so your application was closed.')
    # Someone already told "Accepted" hears their place was cancelled, as in the app.
    cancelled = ("application_status", "Place cancelled",
                 '"Sklad" is now only open to people aged 18 or over, so your place was cancelled.')
    for w, said in ((w16, cancelled), (w17, closed)):
        notes = _job_notes(w, job["id"])
        assert notes[-1] == said and len(notifications(w)) == before[w.id] + 1, notes
    assert len(notifications(w20)) == before[w20.id]
    assert len(notifications(w17b)) == before[w17b.id]

    # Lowering the limit again reopens nothing; raising it with nobody under it closes nothing.
    ok(patch("jobs", {"min_age": 15}, e, params={"id": f"eq.{job['id']}"}))
    ok(patch("jobs", {"min_age": 19}, e, params={"id": f"eq.{job['id']}"}))
    assert ok(get("applications", w17, params={"id": f"eq.{a17['id']}"}))[0]["status"] == "rejected"
    assert ok(get("applications", w20, params={"id": f"eq.{a20['id']}"}))[0]["status"] == "pending"
    assert len(notifications(w17)) == before[w17.id] + 1


def test_employer_cannot_accept_or_start_a_worker_under_the_age_limit():
    e, young, adult = employer(), worker(16), worker(20)
    job = new_job(e, title="Bar", min_age=15)
    ay = ok(apply(young, job), 201)[0]
    aa = ok(apply(adult, job), 201)[0]
    ok(patch("jobs", {"min_age": 18}, e, params={"id": f"eq.{job['id']}"}))
    # However the application got back to pending (here: the server's own
    # hand), the employer can't hire someone under the limit; the employer's
    # device need not know the worker's age for that.
    _service_patch("applications", {"status": "pending"}, id=ay["id"])
    for st in ("accepted", "in_progress", "completed"):
        r = set_status(e, ay["id"], st)
        assert r.status_code == 403 and "minimum age" in r.json()["message"], r.text
    # Nor by an upsert that merges into the existing row.
    r = post("applications", {"job_id": job["id"], "worker_id": young.id, "status": "accepted"}, e,
             params={"on_conflict": "job_id,worker_id"}, prefer="resolution=merge-duplicates,return=representation")
    assert r.status_code in (401, 403), r.text
    assert ok(get("applications", e, params={"id": f"eq.{ay['id']}"}))[0]["status"] == "pending"
    # Declining is still possible, and so is hiring someone old enough.
    assert ok(set_status(e, aa["id"], "accepted"))[0]["status"] == "accepted"
    assert ok(set_status(e, ay["id"], "rejected"))[0]["status"] == "rejected"

    # Work already under way when the limit went up is left to finish.
    job2 = new_job(e, title="Sklad 2", min_age=15)
    a2 = ok(apply(young, job2), 201)[0]
    ok(set_status(e, a2["id"], "in_progress"))
    ok(patch("jobs", {"min_age": 18}, e, params={"id": f"eq.{job2['id']}"}))
    assert ok(set_status(e, a2["id"], "completed"))[0]["status"] == "completed"


def test_pay_is_locked_once_someone_is_accepted_and_applicants_are_told():
    e, wp, wa, wr, wx = employer(), worker(), worker(), worker(), worker()
    job = new_job(e, title="Doucovani", payment_type="hourly", payment=150)
    jid = {"id": f"eq.{job['id']}"}
    ap = ok(apply(wp, job), 201)[0]
    aa = ok(apply(wa, job), 201)[0]
    ar = ok(apply(wr, job), 201)[0]
    ax = ok(apply(wx, job), 201)[0]
    ok(set_status(e, ar["id"], "rejected"))
    ok(set_status(wx, ax["id"], "withdrawn"))

    # Nobody accepted yet: the pay may go down; everyone waiting is told.
    ok(patch("jobs", {"payment": 120}, e, params=jid))
    changed = ("job", "Pay changed", 'The pay for "Doucovani" is now 120 Kč/h.')
    assert _job_notes(wp, job["id"])[-1] == changed
    assert _job_notes(wa, job["id"])[-1] == changed
    assert all(n[1] != "Pay changed" for n in _job_notes(wr, job["id"]) + _job_notes(wx, job["id"]))

    ok(set_status(e, aa["id"], "accepted"))
    count = len(notifications(wp))
    # Accepted: not lower, not switched between hourly and fixed ...
    for body in ({"payment": 100}, {"payment_type": "fixed"}, {"payment_type": "fixed", "payment": 5000},
                 {"payment": 119.99, "title": "Doucovani!"}):
        r = patch("jobs", body, e, params=jid)
        assert r.status_code == 403 and "pay can't go down" in r.json()["message"], (body, r.text)
    got = ok(get("jobs", e, params=jid))[0]
    assert (got["payment_type"], float(got["payment"]), got["title"]) == ("hourly", 120, "Doucovani")
    assert len(notifications(wp)) == count
    # ... but it can go up, and the same pay again or another field tells nobody.
    ok(patch("jobs", {"payment": 1500}, e, params=jid))
    assert _job_notes(wp, job["id"])[-1] == ("job", "Pay changed", f'The pay for "Doucovani" is now 1{NNBSP}500 Kč/h.')
    ok(patch("jobs", {"payment": 1500.5}, e, params=jid))
    # One "Pay changed" a day per job and applicant, brought up to date in place
    # (20261227000000_safety_highs.sql), so it stays before "Application accepted".
    assert [n for n in _job_notes(wa, job["id"]) if n[1] == "Pay changed"] == [
        ("job", "Pay changed", f'The pay for "Doucovani" is now 1{NNBSP}500,50 Kč/h.')]
    count = len(notifications(wa))
    ok(patch("jobs", {"payment": 1500.5, "description": "Matika"}, e, params=jid))
    assert len(notifications(wa)) == count

    # Working counts as accepted; once nobody is accepted the pay is free again.
    ok(set_status(e, aa["id"], "in_progress"))
    assert patch("jobs", {"payment": 1000}, e, params=jid).status_code == 403
    ok(set_status(e, aa["id"], "completed"))
    ok(patch("jobs", {"payment_type": "fixed", "payment": 2000000}, e, params=jid))
    assert _job_notes(wp, job["id"])[-1] == ("job", "Pay changed",
                                             f'The pay for "Doucovani" is now 2{NNBSP}000{NNBSP}000 Kč.')
    # The completed worker was paid what was agreed, and was told of the change too? No:
    # only pending, accepted and working applicants hear about the pay.
    assert _job_notes(wa, job["id"])[-1][1] != "Pay changed" or \
        _job_notes(wa, job["id"])[-1][2].endswith("1 500,50 Kč/h.")


def test_raising_age_and_pay_together_tells_each_worker_once():
    e, young, adult = employer(), worker(16), worker(20)
    job = new_job(e, title="Kavarna", payment_type="fixed", payment=400)
    ok(apply(young, job), 201)
    ok(apply(adult, job), 201)
    ok(patch("jobs", {"min_age": 18, "payment": 450}, e, params={"id": f"eq.{job['id']}"}))
    assert [n[1] for n in _job_notes(young, job["id"])] == ["Application closed"]
    assert _job_notes(adult, job["id"]) == [("job", "Pay changed", 'The pay for "Kavarna" is now 450 Kč.')]


def test_raising_age_past_the_only_accepted_worker_frees_the_pay_in_the_same_save():
    # The app lets one save raise the age past the only accepted worker and
    # cut the pay (or switch its type): the place that save cancels doesn't
    # hold the pay. The server used to check the lock before closing the
    # place, and refused it.
    e, young, pending_young, adult = employer(), worker(16), worker(17), worker(20)
    job = new_job(e, title="Sklep", payment_type="hourly", payment=200)
    jid = {"id": f"eq.{job['id']}"}
    ay = ok(apply(young, job), 201)[0]
    ap = ok(apply(pending_young, job), 201)[0]
    aa = ok(apply(adult, job), 201)[0]
    ok(set_status(e, ay["id"], "accepted"))
    young_before = len(notifications(young))

    got = ok(patch("jobs", {"min_age": 18, "payment_type": "fixed", "payment": 150}, e, params=jid))[0]
    assert (got["min_age"], got["payment_type"], float(got["payment"])) == (18, "fixed", 150)
    status = {a["id"]: a["status"] for a in ok(get("applications", e, params={"job_id": f"eq.{job['id']}"}))}
    assert status == {ay["id"]: "rejected", ap["id"]: "rejected", aa["id"]: "pending"}
    # The accepted worker hears once that their place was cancelled, and
    # nothing about the pay; the pending one that their application closed;
    # the one still waiting about the new pay.
    assert _job_notes(young, job["id"])[-1] == (
        "application_status", "Place cancelled",
        '"Sklep" is now only open to people aged 18 or over, so your place was cancelled.')
    assert len(notifications(young)) == young_before + 1
    assert [n[1] for n in _job_notes(pending_young, job["id"])] == ["Application closed"]
    assert _job_notes(adult, job["id"]) == [("job", "Pay changed", 'The pay for "Sklep" is now 150 Kč.')]


def test_raising_age_does_not_free_the_pay_held_by_someone_who_stays():
    e = employer()
    job_ids = []
    # An accepted worker old enough for the new limit keeps the pay locked,
    # whoever else the age closes ...
    young, old = worker(16), worker(20)
    job = new_job(e, title="Pult", payment=200)
    job_ids.append(job["id"])
    ay = ok(apply(young, job), 201)[0]
    ao = ok(apply(old, job), 201)[0]
    ok(set_status(e, ay["id"], "accepted"))
    ok(set_status(e, ao["id"], "accepted"))
    # ... and so does work under way, even by someone under the new limit
    # (it is left to finish).
    working = worker(16)
    job2 = new_job(e, title="Pult 2", payment=200)
    job_ids.append(job2["id"])
    aw = ok(apply(working, job2), 201)[0]
    ok(set_status(e, aw["id"], "in_progress"))

    for jid in job_ids:
        for body in ({"min_age": 18, "payment": 100}, {"min_age": 18, "payment_type": "fixed"}):
            r = patch("jobs", body, e, params={"id": f"eq.{jid}"})
            assert r.status_code == 403 and "pay can't go down" in r.json()["message"], (body, r.text)
        got = ok(get("jobs", e, params={"id": f"eq.{jid}"}))[0]
        assert (got["min_age"], got["payment_type"], float(got["payment"])) == (15, "hourly", 200)
    # Nothing was closed and nobody was told anything.
    assert ok(get("applications", e, params={"id": f"eq.{ay['id']}"}))[0]["status"] == "accepted"
    assert ok(get("applications", e, params={"id": f"eq.{aw['id']}"}))[0]["status"] == "in_progress"
    assert [n[1] for n in _job_notes(young, job["id"])] == ["Application accepted"]
    assert [n[1] for n in _job_notes(working, job2["id"])] == ["Job started"]
    # Raising only the age is still fine: the young accepted worker's place is cancelled.
    ok(patch("jobs", {"min_age": 18}, e, params={"id": f"eq.{job['id']}"}))
    assert [n[1] for n in _job_notes(young, job["id"])] == ["Application accepted", "Place cancelled"]


def test_closing_a_job_tells_pending_applicants():
    e, wp, wa = employer(), worker(), worker()
    job = new_job(e, title="Uklid")
    jid = {"id": f"eq.{job['id']}"}
    ap = ok(apply(wp, job), 201)[0]
    aa = ok(apply(wa, job), 201)[0]
    ok(set_status(e, aa["id"], "accepted"))
    ok(patch("jobs", {"status": "closed"}, e, params=jid))
    closed = ("job_closed", "Job closed",
              '"Uklid" is no longer taking applications. The employer can still accept yours, '
              "or you can withdraw it from My applications.")
    assert _job_notes(wp, job["id"]) == [closed]
    assert all(n[0] != "job_closed" for n in _job_notes(wa, job["id"]))
    # Closing isn't a rejection: the application stays, and can still be accepted.
    assert ok(get("applications", wp, params={"id": f"eq.{ap['id']}"}))[0]["status"] == "pending"
    # Saving it closed again says nothing more, and neither does reopening and
    # closing again the same day: "Job closed" comes at most once a day per job
    # and applicant (20261227000000_safety_highs.sql; test_safety_highs.py).
    ok(patch("jobs", {"status": "closed", "description": "x"}, e, params=jid))
    assert len(_job_notes(wp, job["id"])) == 1
    ok(patch("jobs", {"status": "open"}, e, params=jid))
    ok(patch("jobs", {"status": "closed"}, e, params=jid))
    assert _job_notes(wp, job["id"]) == [closed]
    assert ok(set_status(e, ap["id"], "accepted"))[0]["status"] == "accepted"


def test_declining_an_accepted_worker_says_their_place_was_cancelled():
    e, wa, wp = employer(), worker(), worker()
    job = new_job(e, title="Stehovani")
    aa = ok(apply(wa, job), 201)[0]
    ap = ok(apply(wp, job), 201)[0]
    ok(set_status(e, aa["id"], "accepted"))
    ok(set_status(e, aa["id"], "rejected"))
    ok(set_status(e, ap["id"], "rejected"))
    assert _job_notes(wa, job["id"])[-1] == ("application_status", "Place cancelled",
                                             "The employer cancelled your place on Stehovani.")
    assert [n[1] for n in _job_notes(wa, job["id"])] == ["Application accepted", "Place cancelled"]
    assert [n[1] for n in _job_notes(wp, job["id"])] == ["Application rejected"]


EMPLOYER_RULE_FUNCTIONS = ["private.worker_max_age(uuid)", "private.format_pay(text, numeric)",
                           "private.jobs_pay_guard()", "private.jobs_after_update()",
                           "private.applications_age_guard()", "private.applications_after()",
                           "private.lock_job_applications(uuid)"]


@pytest.mark.parametrize("role", ["anon", "authenticated"])
@pytest.mark.parametrize("fn", EMPLOYER_RULE_FUNCTIONS)
def test_employer_rule_functions_are_not_callable_by_clients(role, fn):
    assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f"
    name = fn.split(".")[1].split("(")[0]
    r = post(f"rpc/{name}", {}, None if role == "anon" else worker())
    assert r.status_code in (401, 403, 404), r.text


def test_employer_rule_functions_are_pinned_security_definer():
    for fn in EMPLOYER_RULE_FUNCTIONS:
        if fn.startswith("private.format_pay"):
            continue
        conf = _db_scalar(f"select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                          f"from pg_proc where oid = '{fn}'::regprocedure")
        assert conf == "true search_path=public, pg_temp", (fn, conf)


def test_clients_cannot_write_the_notifications_or_skip_the_rules():
    e, w, young = employer(), worker(), worker(16)
    job = new_job(e, title="Zahrada", payment=200)
    a = ok(apply(w, job), 201)[0]
    ok(apply(young, job), 201)
    ok(set_status(e, a["id"], "accepted"))
    # No notification can be written for someone else, as employer or worker.
    for u in (e, w):
        r = post("notifications", {"user_id": young.id, "kind": "job", "title": "Pay changed", "body": "x",
                                   "link_id": job["id"]}, u)
        assert r.status_code in (401, 403), r.text
    # A worker can't change the job (and so neither its age limit nor its pay).
    assert denied(patch("jobs", {"min_age": 21}, w, params={"id": f"eq.{job['id']}"}))
    assert denied(patch("jobs", {"payment": 1}, w, params={"id": f"eq.{job['id']}"}))
    # A worker can't make themselves older to dodge the limit.
    r = patch("private_details", {"birth_year": YEAR - 40}, young, params={"user_id": f"eq.{young.id}"})
    assert r.status_code >= 400


# ----------------------------------------------------------------------------
# An employer's job edit and an application step at the same moment
# (two devices, or two tabs). The pay lock and the age limit are decided on
# what is really there once the other has finished, not on what was there
# when the edit started.
# ----------------------------------------------------------------------------

class _Tx:
    """One open transaction as a signed-in user, in its own database session
    (as PostgREST runs a request), so two can overlap."""

    def __init__(self, user):
        import json, queue, threading
        self._out = queue.Queue()
        self._p = subprocess.Popen(
            ["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER, "psql", "-X", "-qtA",
             "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        threading.Thread(target=self._read, daemon=True).start()
        claims = json.dumps({"sub": user.id, "role": "authenticated"})
        self.pid = self._ask("select 'pid ' || pg_backend_pid();").split()[1]
        self._send(f"begin; set local role authenticated; "
                   f"select set_config('request.jwt.claims', '{claims}', true) is null;")
        self.lines = []

    def _read(self):
        for line in self._p.stdout:
            self._out.put(line.rstrip("\n"))

    def _send(self, sql):
        self._p.stdin.write(sql + "\n")
        self._p.stdin.flush()

    def _ask(self, sql, timeout=10):
        self._send(sql)
        return self._out.get(timeout=timeout)

    def run(self, sql):
        """Sends one statement and returns without waiting for it."""
        self._send(sql)
        self._send("select 'done';")

    def finished(self):
        while not self._out.empty():
            self.lines.append(self._out.get())
        return "done" in self.lines

    def waiting(self):
        return _db_scalar(f"select count(*) from pg_locks where pid = {self.pid} and not granted") != "0"

    def wait_until_blocked_or_finished(self, timeout=10):
        end = time.time() + timeout
        while time.time() < end:
            if self.finished() or self.waiting():
                return
            time.sleep(0.05)
        raise AssertionError("statement neither finished nor waited")

    def commit(self, timeout=15):
        """Commits (a failed transaction rolls back) and returns what the session printed."""
        self._send("commit;")
        self._p.stdin.close()
        self._p.wait(timeout=timeout)
        while not self._out.empty():
            self.lines.append(self._out.get())
        time.sleep(0.05)
        while not self._out.empty():
            self.lines.append(self._out.get())
        return "\n".join(self.lines)


def _overlap(first_user, first_sql, second_user, second_sql):
    """`first_sql` runs and stays uncommitted while `second_sql` starts; then
    the first commits, then the second. Returns what each printed."""
    first = _Tx(first_user)
    first.run(first_sql)
    end = time.time() + 10
    while not first.finished():
        assert time.time() < end, first.lines
        time.sleep(0.05)
    second = _Tx(second_user)
    second.run(second_sql)
    second.wait_until_blocked_or_finished()
    return first.commit(), second.commit()


def _job_row(e, job):
    got = ok(get("jobs", e, params={"id": f"eq.{job['id']}"}))[0]
    return got["min_age"], got["payment_type"], float(got["payment"])


def _app_status(e, app):
    return ok(get("applications", e, params={"id": f"eq.{app['id']}"}))[0]["status"]


def test_accepting_while_the_pay_is_cut_keeps_the_pay():
    e, w = employer(), worker(20)
    job = new_job(e, title="Soubeh", payment=200)
    a = ok(apply(w, job), 201)[0]
    out_accept, out_cut = _overlap(
        e, f"update public.applications set status = 'accepted' where id = '{a['id']}';",
        e, f"update public.jobs set payment = 50 where id = '{job['id']}';")
    assert "ERROR" not in out_accept, out_accept
    assert "pay can't go down" in out_cut, out_cut
    assert _app_status(e, a) == "accepted"
    assert _job_row(e, job) == (15, "hourly", 200)
    assert all(n[1] != "Pay changed" for n in _job_notes(w, job["id"]))


def test_starting_work_while_the_age_is_raised_and_pay_cut_keeps_the_pay():
    # The raised age would cancel an accepted young worker's place and free
    # the pay; work that has started is left to finish and keeps it.
    e, young = employer(), worker(16)
    job = new_job(e, title="Soubeh 2", payment=200)
    a = ok(apply(young, job), 201)[0]
    ok(set_status(e, a["id"], "accepted"))
    out_start, out_cut = _overlap(
        e, f"update public.applications set status = 'in_progress' where id = '{a['id']}';",
        e, f"update public.jobs set min_age = 18, payment = 50 where id = '{job['id']}';")
    assert "ERROR" not in out_start, out_start
    assert "pay can't go down" in out_cut, out_cut
    assert _app_status(e, a) == "in_progress"
    assert _job_row(e, job) == (15, "hourly", 200)
    assert [n[1] for n in _job_notes(young, job["id"])] == ["Application accepted", "Job started"]


def test_accepting_a_young_worker_while_the_age_is_raised_cancels_the_place():
    e, young = employer(), worker(16)
    job = new_job(e, title="Soubeh 3")
    a = ok(apply(young, job), 201)[0]
    out_accept, out_age = _overlap(
        e, f"update public.applications set status = 'accepted' where id = '{a['id']}';",
        e, f"update public.jobs set min_age = 18 where id = '{job['id']}';")
    assert "ERROR" not in out_accept and "ERROR" not in out_age, (out_accept, out_age)
    assert _app_status(e, a) == "rejected"
    assert _job_row(e, job)[0] == 18
    assert [n[1] for n in _job_notes(young, job["id"])] == ["Application accepted", "Place cancelled"]


def test_accepting_a_young_worker_after_the_age_is_raised_is_refused():
    e, young = employer(), worker(16)
    job = new_job(e, title="Soubeh 4")
    a = ok(apply(young, job), 201)[0]
    out_age, out_accept = _overlap(
        e, f"update public.jobs set min_age = 18 where id = '{job['id']}';",
        e, f"update public.applications set status = 'accepted' where id = '{a['id']}';")
    assert "ERROR" not in out_age, out_age
    assert "ERROR" in out_accept, out_accept
    assert _app_status(e, a) == "rejected"
    assert [n[1] for n in _job_notes(young, job["id"])] == ["Application closed"]


def test_cutting_the_pay_before_an_accept_lets_the_accept_follow():
    e, w = employer(), worker(20)
    job = new_job(e, title="Soubeh 5", payment=200)
    a = ok(apply(w, job), 201)[0]
    out_cut, out_accept = _overlap(
        e, f"update public.jobs set payment = 50 where id = '{job['id']}';",
        e, f"update public.applications set status = 'accepted' where id = '{a['id']}';")
    assert "ERROR" not in out_cut and "ERROR" not in out_accept, (out_cut, out_accept)
    assert _app_status(e, a) == "accepted"
    assert _job_row(e, job) == (15, "hourly", 50)


# ----------------------------------------------------------------------------
# notification previews (20261210000000_notification_previews.sql)
# ----------------------------------------------------------------------------

FAMILY = "\U0001F468‍\U0001F469‍\U0001F467"   # man ZWJ woman ZWJ girl


def _utf16_len(s):
    return len(s.encode("utf-16-le")) // 2


def _last_note(user, kind):
    return [n for n in notifications(user) if n["kind"] == kind][-1]


def test_message_preview_is_cut_between_whole_characters_with_an_ellipsis():
    w, e = worker(), employer()
    conv = _conversation(e, w)
    # The family emoji starts at UTF-16 position 117: left(body, 120) kept
    # "man + joiner + woman", which shows as two separate people.
    body = ("Ahoj " * 24)[:117] + FAMILY + " a pak dalsi text, ktery se nevejde do nahledu." * 2
    ok(post("messages", {"conversation_id": conv["id"], "body": body}, e), 201)
    preview = _last_note(w, "message")["body"]
    assert preview.endswith("…"), preview
    kept = preview[:-1]
    assert body.startswith(kept)
    assert FAMILY not in kept and "\U0001F468" not in kept and "‍" not in kept
    assert _utf16_len(preview) <= 120
    assert kept == body[:117]                      # backed off to before the emoji


def test_message_preview_keeps_a_short_message_whole_and_trimmed():
    w, e = worker(), employer()
    conv = _conversation(e, w)
    ok(post("messages", {"conversation_id": conv["id"], "body": "  Muzete zitra? " + FAMILY + "  "}, e), 201)
    assert _last_note(w, "message")["body"] == "Muzete zitra? " + FAMILY
    # Exactly 120 UTF-16 units fits as it is (an emoji counts two, as in the app).
    exact = "a" * 118 + "\U0001F600"
    ok(post("messages", {"conversation_id": conv["id"], "body": exact}, e), 201)
    assert _last_note(w, "message")["body"] == exact
    # One more and it is cut, and the emoji isn't split in half.
    longer = "a" * 119 + "\U0001F600"
    ok(post("messages", {"conversation_id": conv["id"], "body": longer}, e), 201)
    assert _last_note(w, "message")["body"] == "a" * 119 + "…"


@pytest.mark.parametrize("tail", [
    "é",                                   # e + combining acute
    "\U0001F44D\U0001F3FD",                      # thumbs up + skin tone
    "\U0001F1E8\U0001F1FF",                      # flag (two regional indicators)
    "1️⃣",                             # keycap
    "❤️",                              # heart + variation selector
])
def test_message_preview_never_splits_a_character(tail):
    w, e = worker(), employer()
    conv = _conversation(e, w)
    # The character straddles the cut whichever of its parts it ends on.
    for start in range(116, 120):
        body = "x" * start + tail + "y" * 20
        ok(post("messages", {"conversation_id": conv["id"], "body": body}, e), 201)
        preview = _last_note(w, "message")["body"]
        assert preview.endswith("\u2026")
        kept = preview[:-1]
        assert body.startswith(kept)
        assert len(kept) <= start or len(kept) >= start + len(tail), (start, kept)
        assert _utf16_len(kept) <= 119


def test_flag_pairs_are_counted_from_the_start_of_the_run():
    w, e = worker(), employer()
    conv = _conversation(e, w)
    cz, sk = "\U0001F1E8\U0001F1FF", "\U0001F1F8\U0001F1F0"
    body = "x" * 111 + cz + sk + "y" * 20      # flags end at 111 + 8 = 119 units
    ok(post("messages", {"conversation_id": conv["id"], "body": body}, e), 201)
    assert _last_note(w, "message")["body"] == "x" * 111 + cz + sk + "…"
    body = "x" * 112 + cz + sk + "y" * 20      # the second flag no longer fits
    ok(post("messages", {"conversation_id": conv["id"], "body": body}, e), 201)
    assert _last_note(w, "message")["body"] == "x" * 112 + cz + "…"


def test_comment_preview_is_cut_between_whole_characters_with_an_ellipsis():
    a, b = worker(name="Lucie Mala"), worker(name="Ondrej Velky")
    p = ok(post("posts", {"body": "Hledam parta na sobotu"}, a), 201)[0]
    body = "m" * 78 + FAMILY + " jdu taky"
    ok(post("post_comments", {"post_id": p["id"], "body": body}, b), 201)
    note = _last_note(a, "comment")["body"]
    assert note == "Ondrej Velky: " + "m" * 78 + "…", note
    ok(post("post_comments", {"post_id": p["id"], "body": "Kratky"}, b), 201)
    assert _last_note(a, "comment")["body"] == "Ondrej Velky: Kratky"


@pytest.mark.parametrize("fn", ["private.elide(text, integer)", "private.grapheme_kind(integer)"])
def test_preview_helpers_are_not_callable_by_clients(fn):
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f"


def test_preview_character_table_is_not_readable_by_clients():
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_table_privilege('{role}', 'private.grapheme_breaks', 'select')") == "f"


def _elide_all(texts, n):
    """private.elide on each text, as the postgres role."""
    arr = ", ".join("$q$" + t + "$q$" for t in texts)
    out = _db_scalar(f"select string_agg(private.elide(t, {n}), chr(31) order by o) "
                     f"from unnest(array[{arr}]) with ordinality as x(t, o)")
    return out.split("\x1f")


# Characters made of several code points. The first private.elide knew the
# marks of only a few scripts: in the others it kept the letter and dropped its
# vowel sign or the second half of a conjunct, which reads as another
# syllable ("কি" became "ক"), where the app (fmt::elide) drops the whole
# character.
CLUSTERS = {
    "bengali_vowel_sign": "\u0995\u09BF",
    "bengali_conjunct": "\u0995\u09CD\u09B7",
    "tamil_two_part_vowel": "\u0B95\u0BCA",
    "telugu": "\u0C15\u0C3F",
    "kannada": "\u0C95\u0CBF",
    "malayalam": "\u0D15\u0D3F",
    "gujarati": "\u0A95\u0ABF",
    "gurmukhi": "\u0A15\u0A3F",
    "sinhala": "\u0D9A\u0DCF",
    "myanmar": "\u1000\u102D",
    "khmer": "\u1780\u17B6",
    "tibetan": "\u0F40\u0F71",
    "lao": "\u0E81\u0EB1",
    "ethiopic": "\u1200\u135F",
    "mongolian_fvs": "\u1820\u180B",
    "kana_dakuten": "\u304B\u3099",
    "thai_sara_am": "\u0E01\u0E33",
    "arabic_number_sign": "\u0600\u0661",
    "devanagari_conjunct": "\u0915\u094D\u0937",
    "devanagari_vowel_sign": "\u0915\u093F",
    "hangul_jamo": "\u1100\u1161\u11A8",
    "hangul_syllable_and_final": "\uAC00\u11A8",
    "latin_accent": "e\u0301",
    "family_emoji": FAMILY,
    "keycap": "1\uFE0F\u20E3",
    "flag": "\U0001F1E8\U0001F1FF",
}


@pytest.mark.parametrize("cluster", CLUSTERS.values(), ids=CLUSTERS.keys())
def test_preview_cut_keeps_whole_characters_in_every_script(cluster):
    size = _utf16_len(cluster)
    starts = range(0, 10)
    got = _elide_all(["a" * s + cluster + "b" * 20 for s in starts], 10)
    for s, preview in zip(starts, got):
        # Nine units before the "…": the character fits whole or goes whole.
        kept = "a" * s + cluster + "b" * (9 - s - size) if s + size <= 9 else "a" * s
        assert preview == kept + "\u2026", (s, preview)


def test_preview_cut_does_not_join_what_unicode_keeps_apart():
    got = _elide_all([
        "abcdefgh\u200Dij",           # a joiner followed by a letter ends there
        "abcdefg\u0915\u094Dxyz",     # a virama followed by a Latin letter
        "abcdefgh\u0001\u0301ij",     # a control character takes no marks
        "abcdefgh\r\nij",             # CR LF stays together
        "abcdefgh\u1000\u102Cij",     # Myanmar aa is not a mark to UAX #29 (Qt joins it)
    ], 10)
    assert got == ["abcdefgh\u200D\u2026", "abcdefg\u0915\u094D\u2026", "abcdefgh\u0001\u2026",
                   "abcdefgh\u2026", "abcdefgh\u1000\u2026"]


# ----------------------------------------------------------------------------
# who a notification is from (20261210000001_notification_actor.sql)
# ----------------------------------------------------------------------------

def test_application_and_review_notifications_say_who_they_are_from():
    # The app hides a blocked person's "applied", "withdrew" and "rated you".
    # It guessed whose they were from the application nearest in time, and
    # applying again after withdrawing moves that application's time on, so
    # the withdrawal before it went with someone else.
    e, a, b = employer(), worker(name="Adam Prvni"), worker(name="Bara Druha")
    job = new_job(e)
    app_a = ok(apply(a, job), 201)[0]
    ok(apply(b, job), 201)
    ok(set_status(a, app_a["id"], "withdrawn"))
    ok(set_status(a, app_a["id"], "pending"))           # applied again
    notes = [n for n in notifications(e) if n["link_id"] == job["id"]]
    assert [(n["kind"], n["actor_id"]) for n in notes] == [
        ("application", a.id), ("application", b.id), ("application_withdrawn", a.id), ("application", a.id)]

    # What the employer does isn't put down to anyone: the worker knows
    # whose job it is, and a moderator's step would not be the employer's.
    for st in ("accepted", "in_progress", "completed"):
        ok(set_status(e, app_a["id"], st))
    assert all(n["actor_id"] is None for n in notifications(a))

    ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 5}, a), 201)
    ok(rpc("confirm_completed", {"p_application": app_a["id"]}, a))
    ok(post("reviews", {"job_id": job["id"], "target_id": a.id, "rating": 4}, e), 201)
    assert _last_note(e, "review")["actor_id"] == a.id
    assert _last_note(a, "review")["actor_id"] == e.id

    # Only read can be changed by the recipient.
    r = patch("notifications", {"actor_id": b.id}, e, params={"id": f"eq.{notes[2]['id']}"})
    assert r.status_code in (401, 403), r.text
    assert [n for n in notifications(e) if n["id"] == notes[2]["id"]][0]["actor_id"] == a.id
    # Nor can a client write one.
    r = post("notifications", {"user_id": e.id, "kind": "application", "title": "x", "actor_id": b.id}, a)
    assert r.status_code in (401, 403), r.text


def test_deleting_the_person_a_notification_is_from_keeps_it():
    e, w = employer(), worker()
    job = new_job(e)
    ok(apply(w, job), 201)
    note = [n for n in notifications(e) if n["link_id"] == job["id"]][0]
    assert note["actor_id"] == w.id
    _db_scalar(f"delete from auth.users where id = '{w.id}'")
    kept = [n for n in notifications(e) if n["id"] == note["id"]]
    assert kept and kept[0]["actor_id"] is None


def test_notify_is_not_callable_by_clients():
    for role in ("anon", "authenticated"):
        fn = "private.notify(uuid, text, text, text, uuid, uuid)"
        assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f"
    # and the five-argument one it replaced is gone
    assert _db_scalar("select count(*) from pg_proc p join pg_namespace s on s.oid = p.pronamespace "
                      "where s.nspname = 'private' and p.proname = 'notify'") == "1"


# ----------------------------------------------------------------------------
# safety for young users (20261211000000_youth_safety.sql)
# ----------------------------------------------------------------------------

def _svc(method, path, body=None, params=None):
    """A request with the service key: an operator, or the server itself."""
    h = {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}", "Content-Type": "application/json",
         "Prefer": "return=representation"}
    return S.request(method, f"{URL}/rest/v1/{path}", headers=h, json=body, params=params)


def start_chat(user, other, job=None):
    a, b = sorted([user.id, other.id])
    return post("conversations", {"user_a": a, "user_b": b, "job_id": job["id"] if job else None}, user)


def say(user, conv, text="Ahoj"):
    return post("messages", {"conversation_id": conv["id"], "body": text}, user)


def hint(r):
    """Why the server refused: the error's hint, or for a refused new chat
    (which is answered without an error, so that it still counts against
    the rate limit) the X-Gigvanta-Refusal header."""
    try:
        body = r.json()
    except ValueError:
        body = None
    if isinstance(body, dict) and body.get("hint"):
        return body["hint"]
    return r.headers.get("X-Gigvanta-Refusal")


def test_adult_cannot_start_a_chat_with_a_minor():
    e, kid = employer("Karel Dospely"), worker(15, "Ema Mala")
    # Someone under 18 they have nothing to do with isn't visible to them:
    # the answer a missing account gets (20261228000200_teen_friction.sql).
    r = start_chat(e, kid)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    adult = worker(20, "Petr Dospely")
    r = start_chat(adult, kid)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    # A private profile changes nothing about this.
    assert ok(get("conversations", kid)) == []

    # Between adults, and between two young people, nothing changes.
    assert ok(start_chat(e, adult), 201)[0]["minor_adult"] is False
    assert ok(start_chat(worker(16), kid), 201)[0]["minor_adult"] is False

    # Applying to the adult's job is a reason to talk.
    job = new_job(e)
    ok(apply(kid, job), 201)
    conv = ok(start_chat(e, kid, job), 201)[0]
    assert conv["minor_adult"] is True
    ok(say(e, conv, "Dekuji za prihlasku"), 201)
    # The flag is the server's.
    assert ok(patch("conversations", {"minor_adult": False}, e, params={"id": f"eq.{conv['id']}"}))[0]["minor_adult"] is True


def test_a_withdrawn_application_is_no_reason_to_start_a_chat():
    e, kid = employer(), worker(16)
    job = new_job(e)
    app = ok(apply(kid, job), 201)[0]
    ok(set_status(kid, app["id"], "withdrawn"))
    r = start_chat(e, kid, job)
    assert r.status_code == 403 and hint(r) == "minor_contact", r.text


def test_a_minor_writing_first_lets_the_adult_answer():
    e, kid = employer(), worker(15)
    conv = ok(start_chat(kid, e), 201)[0]
    assert conv["minor_adult"] is True
    ok(say(kid, conv, "Dobry den, mam zajem o praci"), 201)
    ok(say(e, conv, "Dobry den"), 201)
    # ... and start a chat about one of the adult's jobs.
    ok(start_chat(e, kid, new_job(e)), 201)
    # Sending the same conversation again is still an upsert, not a refusal.
    a, b = sorted([e.id, kid.id])
    r = post("conversations", {"id": conv["id"], "user_a": a, "user_b": b, "job_id": None}, e,
             prefer="return=representation,resolution=merge-duplicates")
    assert r.status_code in (200, 201), r.text


def test_existing_conversations_with_minors_keep_working():
    e, kid = employer(), worker(15)
    a, b = sorted([e.id, kid.id])
    conv = ok(_svc("POST", "conversations", {"user_a": a, "user_b": b}), 201)[0]
    assert conv["minor_adult"] is True
    ok(say(e, conv), 201)
    ok(say(kid, conv), 201)


def test_messages_are_rate_limited_and_resending_is_free():
    a, b = worker(20), worker(21)
    conv = ok(start_chat(a, b), 201)[0]
    sent = [ok(say(a, conv, f"spam {i}"), 201)[0] for i in range(15)]
    r = say(a, conv, "one too many")
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    # Sending one the server already has (a lost answer) isn't refused.
    r = post("messages", {"id": sent[0]["id"], "conversation_id": conv["id"], "body": "spam 0"}, a,
             prefer="return=representation,resolution=merge-duplicates")
    assert r.status_code in (200, 201), r.text
    # The other person isn't affected, nor reading.
    ok(say(b, conv), 201)
    ok(patch("messages", {"read": True}, b, params={"id": f"eq.{sent[1]['id']}"}))
    # An operator can reset the limit.
    assert _svc("POST", "rpc/moderation_reset_rate_limits", {"p_user": a.id}).status_code in (200, 204)
    ok(say(a, conv, "after the reset"), 201)


def test_posts_and_new_conversations_are_rate_limited():
    spammer = worker(20)
    for i in range(10):
        ok(post("posts", {"body": f"KUP TO http://scam.example/{i}"}, spammer), 201)
    r = post("posts", {"body": "KUP TO again"}, spammer)
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    assert len(ok(get("public_feed", params={"author_id": f"eq.{spammer.id}"}))) == 10

    e = employer()
    for _ in range(10):
        ok(start_chat(e, worker(20)), 201)
    r = start_chat(e, worker(20))
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text


def _report(user, kind, target, reason="Unsafe or unsuitable for young people"):
    return ok(post("reports", {"target_kind": kind, "target_id": target, "reason": reason}, user), 201)[0]


def test_reports_about_an_account_stop_it_messaging_minors():
    e = employer("Karel Dospely")
    kids, convs = [], []
    job = new_job(e)
    for _ in range(4):
        kid = worker(15)
        ok(apply(kid, job), 201)
        conv = ok(start_chat(e, kid, job), 201)[0]
        ok(say(e, conv, "napis mi na WhatsApp +420 777 123 456"), 201)
        kids.append(kid)
        convs.append(conv)
    msg = ok(get("messages", kids[0], params={"conversation_id": f"eq.{convs[0]['id']}"}))[0]
    # Reports by the account itself, or twice by one person, don't count.
    _report(e, "user", e.id)
    _report(kids[0], "user", e.id)
    _report(kids[0], "message", msg["id"])
    _report(kids[1], "user", e.id)
    ok(say(e, convs[2]), 201)
    assert [n for n in notifications(e) if n["kind"] == "account_restricted"] == []

    _report(kids[2], "message", ok(get("messages", kids[2]))[0]["id"])
    for conv in convs:
        r = say(e, conv)
        assert r.status_code == 403 and hint(r) == "restricted", r.text
    assert [n["title"] for n in notifications(e) if n["kind"] == "account_restricted"] == ["Messaging limited"]
    # Adults are still fine, and the young people can still write.
    adult = worker(25)
    ok(say(e, ok(start_chat(e, adult), 201)[0]), 201)
    ok(say(kids[3], convs[3], "Dobry den"), 201)

    # The operator sees why, and lifts it.
    queue = ok(_svc("GET", "moderation_queue", params={"target_kind": "eq.user", "target_id": f"eq.{e.id}"}))
    # (the account's own report isn't one of the reporters)
    assert queue[0]["reporters"] == 2 and queue[0]["acted_on"] is True and queue[0]["account_id"] == e.id
    limited = ok(_svc("GET", "moderation_restrictions", params={"user_id": f"eq.{e.id}"}))
    assert limited[0]["reporters"] == 3
    # (the account's own report was closed when it was filed)
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "user", "p_target_id": e.id, "p_decision": "restore"})) == 2
    ok(say(e, convs[0]), 201)
    assert ok(_svc("GET", "moderation_restrictions", params={"user_id": f"eq.{e.id}"})) == []
    # Every open report about the account was reviewed, and its reporters told.
    assert ok(_svc("GET", "moderation_queue", params={"account_id": f"eq.{e.id}"})) == []
    assert [n["kind"] for n in notifications(kids[1])].count("report_reviewed") == 1
    # A new report doesn't limit it again at once.
    _report(kids[3], "user", e.id)
    ok(say(e, convs[0]), 201)

    # Upholding limits the account straight away.
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "user", "p_target_id": e.id, "p_decision": "uphold"})) == 1
    r = say(e, convs[0])
    assert r.status_code == 403 and hint(r) == "restricted", r.text


def test_clients_cannot_review_reports_or_reach_moderation():
    w = worker()
    rep = _report(w, "user", employer().id)
    assert rep["resolution"] is None
    r = post("reports", {"target_kind": "user", "target_id": employer().id, "reason": "x",
                         "resolution": "dismissed", "reviewed_at": "2026-01-01T00:00:00Z"}, w)
    assert ok(r, 201)[0]["resolution"] is None and r.json()[0]["reviewed_at"] is None
    for u in (None, w):
        assert get("moderation_queue", u).status_code in (401, 403, 404)
        assert get("moderation_restrictions", u).status_code in (401, 403, 404)
        for fn, body in (("moderation_resolve", {"p_target_kind": "user", "p_target_id": w.id, "p_decision": "uphold"}),
                         ("moderation_reset_rate_limits", {"p_user": w.id})):
            assert post(f"rpc/{fn}", body, u).status_code in (401, 403, 404)
    assert _db_scalar("select has_function_privilege('authenticated', "
                      "'public.moderation_resolve(text, uuid, text, text)', 'execute')") == "f"


def test_a_hidden_job_takes_no_hires_and_cannot_be_posted_again():
    e = employer()
    job = new_job(e, title="Barman/ka - nalevani piva", description="Nalevani piva a panaku v baru")
    kid, other = worker(15), worker(16)
    app = ok(apply(kid, job), 201)[0]
    app2 = ok(apply(other, job), 201)[0]
    for _ in range(3):
        _report(worker(), "job", job["id"], "Unsafe or unsuitable for young people")
    assert ok(get("jobs", e, params={"id": f"eq.{job['id']}"}))[0]["hidden"] is True
    assert [n["kind"] for n in notifications(e) if n["link_id"] == job["id"]][-1] == "job_hidden"
    assert [n["title"] for n in notifications(kid) if n["kind"] == "job_hidden"] == ["Job on hold"]

    for st in ("accepted", "in_progress", "completed"):
        r = set_status(e, app["id"], st)
        assert r.status_code == 403 and hint(r) == "job_hidden", r.text
    assert ok(set_status(e, app2["id"], "rejected"))[0]["status"] == "rejected"
    assert [n for n in notifications(kid) if n["title"] == "Application accepted"] == []

    # The same title or description again, new or by editing another job, is refused.
    for fields in ({"title": "BARMAN/KA nalevani piva!"}, {"description": "nalevani piva a panaku v baru"}):
        r = post("jobs", dict({"title": "Venceni psa", "description": "Prochazka se psem", "category": "Pet sitting",
                               "location": "Praha 10", "payment_type": "hourly", "payment": 150, "duration": "2 h",
                               "min_age": 15}, **fields), e)
        assert r.status_code == 403 and hint(r) == "repost", r.text
    other_job = new_job(e, title="Venceni psa", description="Prochazka se psem")
    r = patch("jobs", {"title": "Barman/ka - nalevani piva"}, e, params={"id": f"eq.{other_job['id']}"})
    assert r.status_code == 403 and hint(r) == "repost", r.text
    # The hidden job's own text stays as reported (the moderator reviews it).
    r = patch("jobs", {"description": "Jen nealko"}, e, params={"id": f"eq.{job['id']}"})
    assert r.status_code == 403 and hint(r) == "job_hidden_locked", r.text
    # Another employer may use the words.
    new_job(employer(), title="Barman/ka - nalevani piva")

    # A moderator shows it again: hiring works.
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "job", "p_target_id": job["id"], "p_decision": "restore"})) == 3
    assert ok(set_status(e, app["id"], "accepted"))[0]["status"] == "accepted"
    # Dismissed reports don't count towards hiding it again.
    _report(worker(), "job", job["id"])
    assert ok(get("jobs", e, params={"id": f"eq.{job['id']}"}))[0]["hidden"] is False


@pytest.mark.parametrize("worker_blocks", [True, False], ids=["worker_blocks", "employer_blocks"])
def test_a_block_closes_applications_and_refuses_hiring_across_it(worker_blocks):
    e, kid = employer(), worker(15)
    job = new_job(e, title="Test job MOD7")
    app = ok(apply(kid, job), 201)[0]
    before_kid, before_e = len(notifications(kid)), len(notifications(e))
    blocker, blocked = (kid, e) if worker_blocks else (e, kid)
    ok(post("blocked_users", {"blocked_id": blocked.id}, blocker), 201)
    status = ok(_svc("GET", "applications", params={"id": f"eq.{app['id']}"}))[0]["status"]
    assert status == ("withdrawn" if worker_blocks else "rejected")
    # Closed quietly: nobody hears about it from the person they blocked.
    assert len(notifications(kid)) == before_kid and len(notifications(e)) == before_e

    # Even if it were open again (another device's old state), it can't go ahead.
    ok(_svc("PATCH", "applications", {"status": "pending"}, params={"id": f"eq.{app['id']}"}))
    for st in ("accepted", "in_progress", "completed"):
        r = set_status(e, app["id"], st)
        assert r.status_code == 403 and hint(r) == "blocked", r.text
    assert [n for n in notifications(kid) if n["title"] == "Application accepted"] == []


# ----------------------------------------------------------------------------
# safety for young users, second pass (20261211001000_youth_safety_fixes.sql)
# ----------------------------------------------------------------------------

def _my_birth_year(user, year):
    return patch("private_details", {"birth_year": year}, user, params={"user_id": f"eq.{user.id}"})


def test_an_adult_cannot_become_under_18_to_contact_one():
    kid = worker(15)
    # An employer who adds (or lowers) a birth year is still an adult here.
    # (Someone under 18 they have nothing to do with is "unavailable" to them:
    # 20261228000200_teen_friction.sql.)
    e = employer("Karel Mlady")
    ok(_my_birth_year(e, YEAR - 16))
    r = start_chat(e, kid)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    # So is a worker whose sign-up said 30: the older of the years counts.
    aw = worker(30)
    ok(_my_birth_year(aw, YEAR - 17))
    r = start_chat(aw, kid)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    # When the young person writes first, the chat carries the safety note.
    conv = ok(start_chat(kid, aw), 201)[0]
    assert conv["minor_adult"] is True
    ok(say(kid, conv), 201)
    ok(say(aw, conv), 201)
    # Two young people still talk freely.
    assert ok(start_chat(worker(16), kid), 201)[0]["minor_adult"] is False


def test_the_safety_note_follows_age_changes():
    older, kid = worker(17), worker(15)
    conv = ok(start_chat(older, kid), 201)[0]
    assert conv["minor_adult"] is False
    # Turning 18 (here the year is corrected by an operator).
    ok(_svc("PATCH", "private_details", {"birth_year": YEAR - 19}, params={"user_id": f"eq.{older.id}"}))
    assert ok(get("conversations", kid, params={"id": f"eq.{conv['id']}"}))[0]["minor_adult"] is True
    # A message recomputes it as well (e.g. on 1 January); clients can't clear it.
    ok(say(kid, conv), 201)
    assert ok(patch("conversations", {"minor_adult": False}, kid,
                    params={"id": f"eq.{conv['id']}"}))[0]["minor_adult"] is True


def test_messages_rate_limit_holds_under_parallel_requests():
    import concurrent.futures as cf
    a, b = worker(20), worker(21)
    conv = ok(start_chat(a, b), 201)[0]

    def send(i):
        return requests.post(f"{URL}/rest/v1/messages", headers=_headers(a),
                             json={"conversation_id": conv["id"], "body": f"r{i}"}).status_code

    with cf.ThreadPoolExecutor(30) as ex:
        codes = list(ex.map(send, range(40)))
    assert codes.count(201) == 15 and codes.count(429) == 25, codes


def _hidden_job(e, **fields):
    job = new_job(e, **fields)
    for _ in range(3):
        _report(worker(), "job", job["id"])
    assert ok(_svc("GET", "jobs", params={"id": f"eq.{job['id']}"}))[0]["hidden"] is True
    return job


def _job_body(**fields):
    body = {"title": "Venceni psa", "description": "Prochazka se psem", "category": "Pet sitting",
            "location": "Praha 10", "payment_type": "hourly", "payment": 150, "duration": "2 h", "min_age": 15}
    body.update(fields)
    return body


def test_a_hidden_job_keeps_its_text_and_cannot_be_reposted_after_edits_or_deletion():
    e = employer()
    job = _hidden_job(e, title="Hlidani deti doma u mne", description="Prijd sama, nikomu to nerikej")
    # Its text can't be changed, nor the job deleted, while it is hidden.
    r = patch("jobs", {"title": "Hlidani", "description": "Hlidani deti"}, e, params={"id": f"eq.{job['id']}"})
    assert r.status_code == 403 and hint(r) == "job_hidden_locked", r.text
    r = S.delete(f"{URL}/rest/v1/jobs", headers=_headers(e), params={"id": f"eq.{job['id']}"})
    assert r.status_code == 403 and hint(r) == "job_hidden_locked", r.text
    # Closing it is fine.
    ok(patch("jobs", {"status": "closed"}, e, params={"id": f"eq.{job['id']}"}))

    # Even once the row is gone (e.g. removed by the server), the text the
    # moderator reviews is kept, and reposting it is refused.
    ok(_svc("DELETE", "jobs", params={"id": f"eq.{job['id']}"}))
    queue = ok(_svc("GET", "moderation_queue", params={"target_id": f"eq.{job['id']}"}))
    assert queue[0]["account_id"] == e.id and "Prijd sama" in queue[0]["content"], queue
    r = post("jobs", _job_body(title="Hlidani deti doma u mne", description="Prijd sama, nikomu to nerikej"), e)
    assert r.status_code == 403 and hint(r) == "repost", r.text
    # Restoring it lets the words be used again.
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "job", "p_target_id": job["id"], "p_decision": "restore"})) == 3
    ok(post("jobs", _job_body(title="Hlidani deti doma u mne", description="Hlidani deti"), e), 201)


def test_an_empty_description_is_not_a_repost():
    e = employer()
    _hidden_job(e, title="Spam one", description="")
    ok(post("jobs", _job_body(title="Totally different", description=""), e), 201)


def test_work_agreed_before_a_job_was_hidden_can_be_finished():
    e, w = employer(), worker(16)
    job = new_job(e, title="Agreed before hiding", description="agreed before hiding")
    app = ok(apply(w, job), 201)[0]
    ok(set_status(e, app["id"], "accepted"))
    for _ in range(3):
        _report(worker(), "job", job["id"])
    assert ok(set_status(e, app["id"], "completed"))[0]["status"] == "completed"


def test_restoring_after_uphold_really_clears_the_reports():
    e = employer()
    job = new_job(e)
    kids = []
    for _ in range(4):
        k = worker(15)
        ok(apply(k, job), 201)
        kids.append(k)
    convs = [ok(start_chat(e, k, job), 201)[0] for k in kids]
    for k in kids[:3]:
        _report(k, "user", e.id)
    assert _svc("POST", "rpc/moderation_resolve",
                {"p_target_kind": "user", "p_target_id": e.id, "p_decision": "uphold"}).status_code == 200
    # On appeal, the moderator restores the account: one new report later doesn't limit it again.
    assert _svc("POST", "rpc/moderation_resolve",
                {"p_target_kind": "user", "p_target_id": e.id, "p_decision": "restore"}).status_code == 200
    ok(say(e, convs[0]), 201)
    _report(kids[3], "user", e.id)
    ok(say(e, convs[0]), 201)

    # The same for a job.
    j = _hidden_job(employer())
    for d in ("uphold", "restore"):
        ok(_svc("POST", "rpc/moderation_resolve", {"p_target_kind": "job", "p_target_id": j["id"], "p_decision": d}))
    _report(worker(), "job", j["id"])
    assert ok(_svc("GET", "jobs", params={"id": f"eq.{j['id']}"}))[0]["hidden"] is False


def test_a_moderator_hiding_a_job_tells_the_people_concerned():
    e, w = employer(), worker(16)
    job = new_job(e, title="Moderator hides", description="moderator hides it")
    ok(apply(w, job), 201)
    _report(worker(), "job", job["id"])
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "job", "p_target_id": job["id"], "p_decision": "uphold"})) == 1
    assert [n["kind"] for n in notifications(w) if n["kind"] == "job_hidden"] == ["job_hidden"]
    assert [n["kind"] for n in notifications(e) if n["kind"] == "job_hidden"] == ["job_hidden"]


def test_moderation_views_use_the_readers_rights():
    for v in ("moderation_queue", "moderation_restrictions"):
        assert _db_scalar(f"select coalesce(array_to_string(reloptions, ','), '') from pg_class "
                          f"where oid = 'public.{v}'::regclass") == "security_invoker=on"
    assert ok(_svc("GET", "moderation_restrictions")) is not None


def test_the_app_can_ask_before_opening_a_chat():
    e, kid, adult = employer(), worker(15), worker(25)
    def check(user, other):
        return ok(post("rpc/contact_check", {"p_other": other.id}, user))["refusal"]
    assert check(e, kid) == "unavailable"
    assert check(e, adult) is None
    assert check(kid, e) is None
    job = new_job(e)
    ok(apply(kid, job), 201)
    assert check(e, kid) is None
    assert post("rpc/contact_check", {"p_other": kid.id}).status_code in (401, 403, 404)


# ----------------------------------------------------------------------------
# a notification names the person as they are now
# (20261211010000_notification_names.sql)
# ----------------------------------------------------------------------------

def _rename(user, full_name):
    ok(patch("private_details", {"full_name": full_name}, user, params={"user_id": f"eq.{user.id}"}))


def _set_private(user, on=True):
    ok(patch("profiles", {"private_profile": on}, user, params={"id": f"eq.{user.id}"}))


def test_private_profile_masks_a_name_changed_after_the_notification():
    # The name was corrected after the employer was told about the
    # application; Private profile then looked only for the new spelling and
    # left "Petra Mladikova applied to ..." in the employer's notifications.
    e, w = employer(), worker(age=16, name="Petra Mladikova")
    job = new_job(e, title="Dog walking (names)")
    ok(apply(w, job), 201)
    _rename(w, "Petra Mladikova-Nova")
    _set_private(w)
    bodies = [n["body"] for n in notifications(e) if n["link_id"] == job["id"]]
    assert bodies == ['Petra M. applied to "Dog walking (names)"'], bodies


def test_notifications_follow_a_new_name_and_a_private_profile_both_ways():
    e, w = employer(), worker(name="Karel Stary")
    job = new_job(e, title="Moving boxes (names)")
    app = ok(apply(w, job), 201)[0]
    ok(set_status(w, app["id"], "withdrawn"))
    _rename(w, "Karel Novy")
    assert [n["body"] for n in notifications(e) if n["link_id"] == job["id"]] == [
        'Karel Novy applied to "Moving boxes (names)"', 'Karel Novy withdrew from "Moving boxes (names)"']
    _set_private(w)
    _set_private(w, False)
    assert [n["body"] for n in notifications(e) if n["link_id"] == job["id"]] == [
        'Karel Novy applied to "Moving boxes (names)"', 'Karel Novy withdrew from "Moving boxes (names)"']


def test_message_comment_and_review_notifications_follow_the_name():
    e, w = employer(name="Pekarna Rohlik"), worker(name="Jana Zmenova")
    conv = _conversation(w, e)
    ok(post("messages", {"conversation_id": conv["id"], "body": "Dobry den"}, w), 201)
    p = ok(post("posts", {"body": "Kdo pomuze v sobotu?"}, e), 201)[0]
    ok(post("post_comments", {"post_id": p["id"], "body": "Ja: klidne"}, w), 201)
    job, app = complete_application(e, w)
    ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 5}, w), 201)

    _rename(w, "Jana Uplne-Jina")
    _set_private(w)
    notes = notifications(e)
    message = [n for n in notes if n["kind"] == "message"]
    comment = [n for n in notes if n["kind"] == "comment"]
    review = [n for n in notes if n["kind"] == "review"]
    assert [n["title"] for n in message] == ["New message from Jana U."]
    assert [n["actor_id"] for n in message] == [w.id]
    assert [n["body"] for n in comment] == ["Jana U.: Ja: klidne"]
    assert [n["actor_id"] for n in comment] == [w.id]
    assert len(review) == 1 and review[0]["body"].startswith("Jana U. rated you 5/5 for "), review
    assert not any("Zmenova" in n["title"] + n["body"] for n in notes)
    # The employer's own name in what the worker was told is untouched.
    assert all("Jana" not in n["title"] + n["body"] for n in notifications(w))


def test_renaming_rewrites_only_rows_whose_text_changes():
    e, w = employer(), worker(name="Olga Klidna")
    job = new_job(e)
    ok(apply(w, job), 201)
    before = [n for n in notifications(e) if n["link_id"] == job["id"]][0]
    ok(patch("profiles", {"bio": "Rada pomuzu"}, w, params={"id": f"eq.{w.id}"}))
    after = [n for n in notifications(e) if n["id"] == before["id"]][0]
    assert after["updated_at"] == before["updated_at"]


@pytest.mark.parametrize("fn", ["private.notification_with_name(text, text, text, text, text)",
                                "private.notification_names_as(text, text, text, text)",
                                "private.notification_names(uuid)",
                                "private.notification_name_slot(text, text, text, uuid, uuid, text[])",
                                "private.rename_in_notifications(uuid, text, text)",
                                "private.notification_actor_guess(text, text, text, uuid, uuid, timestamptz)",
                                "private.attribute_notifications(uuid)",
                                "private.may_be_minor(uuid)",
                                "private.profiles_rename_notifications()"])
def test_rename_helpers_are_not_callable_by_clients(fn):
    for role in ("anon", "authenticated"):
        assert _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')") == "f"


# ----------------------------------------------------------------------------
# deleting an account and downloading its data
# (20261211010001_account_self_service.sql)
# ----------------------------------------------------------------------------

def rpc(fn, body, user=None):
    return S.post(f"{URL}/rest/v1/rpc/{fn}", headers=_headers(user, prefer=None), json=body)


def _service_get(table, **params):
    h = {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}"}
    return ok(S.get(f"{URL}/rest/v1/{table}", headers=h, params=params))


def _can_sign_in(user):
    r = S.post(f"{URL}/auth/v1/token?grant_type=password", headers=_headers(prefer=None),
               json={"email": user.email, "password": PASSWORD})
    return r.status_code == 200


def test_deleting_an_account_needs_its_password():
    w = worker(age=16)
    assert ok(rpc("delete_my_account", {"p_password": "not the password"}, w)) == "wrong_password"
    assert _can_sign_in(w)
    assert len(_service_get("profiles", id=f"eq.{w.id}")) == 1
    assert rpc("delete_my_account", {"p_password": PASSWORD}).status_code in (401, 403)


def test_wrong_passwords_lock_deleting_for_a_while():
    w = worker()
    for _ in range(5):
        assert ok(rpc("delete_my_account", {"p_password": "guess"}, w)) == "wrong_password"
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, w)) == "too_many_attempts"
    assert _can_sign_in(w)


def test_a_minor_deleting_their_account_leaves_nothing_of_them():
    e, w, other = employer(name="Kavarna Lipa"), worker(age=15, name="Tereza Mlada"), worker(name="Jiri Jiny")
    job, app = complete_application(e, w)
    ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 5}, w), 201)
    ok(rpc("confirm_completed", {"p_application": app["id"]}, w))
    ok(post("reviews", {"job_id": job["id"], "target_id": w.id, "rating": 4}, e), 201)
    conv = _conversation(w, e)
    ok(post("messages", {"conversation_id": conv["id"], "body": "Dekuji za praci"}, w), 201)
    ok(post("messages", {"conversation_id": conv["id"], "body": "Rado se stalo"}, e), 201)
    p = ok(post("posts", {"body": "Moje prvni brigada"}, w), 201)[0]
    ok(post("post_comments", {"post_id": p["id"], "body": "Gratuluju"}, other), 201)
    other_post = ok(post("posts", {"body": "Hledam doucovani"}, other), 201)[0]
    ok(post("post_comments", {"post_id": other_post["id"], "body": "Muzu pomoct"}, w), 201)
    ok(post("post_likes", {"post_id": other_post["id"]}, w), 201)
    ok(post("saved_jobs", {"job_id": new_job(e)["id"]}, w), 201)
    ok(post("blocked_users", {"blocked_id": other.id}, w), 201)
    ok(post("reports", {"target_kind": "user", "target_id": w.id, "reason": "spam"}, other), 201)
    ok(post("reports", {"target_kind": "post", "target_id": p["id"], "reason": "spam"}, e), 201)

    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, w)) == "deleted"

    assert not _can_sign_in(w)
    for table, column in [("profiles", "id"), ("private_details", "user_id"), ("applications", "worker_id"),
                          ("messages", "sender_id"), ("reviews", "reviewer_id"), ("reviews", "target_id"),
                          ("posts", "author_id"), ("post_comments", "author_id"), ("post_likes", "user_id"),
                          ("saved_jobs", "user_id"), ("blocked_users", "blocker_id"),
                          ("blocked_users", "blocked_id"), ("reports", "reporter_id"),
                          ("notifications", "user_id"), ("notifications", "actor_id")]:
        assert _service_get(table, **{column: f"eq.{w.id}"}) == [], table
    assert _service_get("conversations", id=f"eq.{conv['id']}") == []
    assert _service_get("transactions", application_id=f"eq.{app['id']}") == []
    # Reports about her stay for the moderators, with what was reported
    # (pseudonymised: no name, email or year of birth).
    assert len(_service_get("reports", target_id=f"in.({w.id},{p['id']})")) == 2
    kept = _db_scalar(f"select string_agg(kind || ' ' || record::text, ' | ') from private.retained_records "
                      f"where account_id = '{w.id}'")
    assert "Moje prvni brigada" in kept and "Tereza" not in kept and "Mlada" not in kept, kept
    assert _db_scalar(f"select was_minor and email_sha256 = encode(extensions.digest('{w.email}', 'sha256'), 'hex') "
                      f"from private.deleted_accounts where account_id = '{w.id}'") == "t"
    # The employer keeps their notifications, without her name.
    texts = [n["title"] + " " + n["body"] for n in notifications(e)]
    assert texts and not any("Tereza" in t for t in texts), texts
    assert any(t.startswith("New application Former member applied to") for t in texts), texts
    assert any("New message from Former member" in t for t in texts), texts
    # The others carry on.
    assert len(ok(get("posts", other, params={"id": f"eq.{other_post['id']}"}))) == 1
    assert _can_sign_in(e) and _can_sign_in(other)


def test_an_employer_deleting_their_account_removes_their_jobs_and_tells_applicants():
    e, w = employer(name="Firma Konci"), worker()
    job = new_job(e, title="Leaving job")
    ok(apply(w, job), 201)
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, e)) == "deleted"
    assert _service_get("jobs", id=f"eq.{job['id']}") == []
    assert ok(get("applications", w)) == []
    assert any(n["kind"] == "job_removed" and "Leaving job" in n["body"] for n in notifications(w))


def test_export_has_everything_about_the_person_and_nothing_private_of_others():
    e, w = employer(name="Obchod Export"), worker(age=17, name="Marie Exportova")
    ok(patch("private_details", {"phone": "+420 777 111 222"}, e, params={"user_id": f"eq.{e.id}"}))
    job, app = complete_application(e, w)
    ok(rpc("confirm_completed", {"p_application": app["id"]}, w))
    ok(post("reviews", {"job_id": job["id"], "target_id": w.id, "rating": 5}, e), 201)
    conv = _conversation(w, e)
    ok(post("messages", {"conversation_id": conv["id"], "body": "Ahoj"}, e), 201)
    ok(post("posts", {"body": "Export post"}, w), 201)

    data = ok(rpc("export_my_data", {}, w))
    assert data["format"] == "gigvanta-export-1"
    assert data["account"]["email"] == w.email
    assert data["profile"]["id"] == w.id
    assert data["private_details"]["birth_year"] == YEAR - 18
    assert [a["id"] for a in data["applications"]] == [app["id"]]
    assert [r["rating"] for r in data["reviews_received"]] == [5]
    assert [m["body"] for m in data["messages"]] == ["Ahoj"]
    assert [p["body"] for p in data["posts"]] == ["Export post"]
    assert len(data["transactions"]) == 1
    assert data["notifications"]
    assert "777 111 222" not in str(data)
    assert data["jobs"] == []
    assert rpc("export_my_data", {}).status_code in (401, 403)


@pytest.mark.parametrize("fn,args", [("public.delete_my_account", "text"), ("public.export_my_data", ""),
                                     ("private.check_my_password", "text")])
def test_account_functions_are_for_signed_in_people_only(fn, args):
    assert _db_scalar(f"select has_function_privilege('anon', '{fn}({args})', 'execute')") == "f"
    expected = "f" if fn.startswith("private.") else "t"
    assert _db_scalar(f"select has_function_privilege('authenticated', '{fn}({args})', 'execute')") == expected
    assert _db_scalar(f"select prosecdef and proconfig is not null from pg_proc where oid = '{fn}({args})'::regprocedure") == "t"


def _delete(user):
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, user)) == "deleted"


def test_deleting_an_account_rewrites_only_that_persons_notifications():
    # The name was looked for anywhere in every notification without a
    # sender: a name of "e" rewrote every "e" of every user's
    # notifications, and deleting one Jan Novak renamed the other.
    e = employer(name="Stehovani Praha")
    tiny, jan, other_jan = worker(name="e"), worker(name="Jan Novak"), worker(name="Jan Novak")
    job = new_job(e, title="Help Jan Novak move house")
    for w in (tiny, jan, other_jan):
        ok(apply(w, job), 201)
    other_app = [a for a in ok(get("applications", e, params={"job_id": f"eq.{job['id']}"}))
                 if a["worker_id"] == other_jan.id][0]
    ok(set_status(e, other_app["id"], "accepted"))
    before_e = {n["id"]: (n["title"], n["body"]) for n in notifications(e)}
    before_other = [(n["title"], n["body"]) for n in notifications(other_jan)]

    _delete(tiny)
    _delete(jan)

    after_e = {n["id"]: (n["title"], n["body"]) for n in notifications(e)}
    by_actor = {n["id"]: n["actor_id"] for n in notifications(e)}
    changed = {i: after_e[i] for i in after_e if after_e[i] != before_e.get(i)}
    assert sorted(b for _, b in changed.values()) == [
        'Former member applied to "Help Jan Novak move house"',
        'Former member applied to "Help Jan Novak move house"'], changed
    assert [after_e[i][1] for i in after_e if by_actor[i] == other_jan.id] == [
        'Jan Novak applied to "Help Jan Novak move house"']
    assert [(n["title"], n["body"]) for n in notifications(other_jan)] == before_other
    assert any("Help Jan Novak move house" in b for _, b in before_other)
    # Now the only applicant, the other Jan Novak isn't taken for the
    # sender of the deleted accounts' notifications.
    _set_private(other_jan)
    assert sorted(n["body"] for n in notifications(e) if n["kind"] == "application") == [
        'Former member applied to "Help Jan Novak move house"',
        'Former member applied to "Help Jan Novak move house"',
        'Jan N. applied to "Help Jan Novak move house"']


def test_private_profile_hides_the_name_in_application_and_review_notifications_written_without_a_sender():
    # Notifications written before 20261210000001 have no actor_id, so a
    # later change of name and Private profile didn't reach them.
    e, w = employer(name="Pekarna Stara"), worker(name="Lucie Starova")
    job, app = complete_application(e, w, title="Venceni psa (old rows)")
    ok(post("reviews", {"job_id": job["id"], "target_id": e.id, "rating": 4}, w), 201)
    _db_scalar(f"update public.notifications set actor_id = null where user_id = '{e.id}'")
    _rename(w, "Lucie Starova-Nova")
    _set_private(w)
    texts = [n["body"] for n in notifications(e) if n["kind"] in ("application", "review")]
    assert texts == ['Lucie S. applied to "Venceni psa (old rows)"',
                     'Lucie S. rated you 4/5 for "Venceni psa (old rows)"'], texts
    assert all(n["actor_id"] == w.id for n in notifications(e) if n["kind"] in ("application", "review"))


def test_the_migration_finds_who_old_application_and_review_notifications_are_from():
    e, w1, w2 = employer(), worker(name="Prvni Uchazec"), worker(name="Druhy Uchazec")
    job = new_job(e, title="Two applicants (backfill)")
    ok(apply(w1, job), 201)
    ok(apply(w2, job), 201)
    job2, _ = complete_application(e, w1, title="Rated (backfill)")
    ok(post("reviews", {"job_id": job2["id"], "target_id": e.id, "rating": 3}, w1), 201)
    _db_scalar(f"update public.notifications set actor_id = null where user_id = '{e.id}'")
    _db_scalar("select private.attribute_notifications(null)")
    got = {n["body"]: n["actor_id"] for n in notifications(e) if n["kind"] in ("application", "review")}
    assert got == {'Prvni Uchazec applied to "Two applicants (backfill)"': w1.id,
                   'Druhy Uchazec applied to "Two applicants (backfill)"': w2.id,
                   'Prvni Uchazec applied to "Rated (backfill)"': w1.id,
                   'Prvni Uchazec rated you 3/5 for "Rated (backfill)"': w1.id}, got


def test_a_name_with_the_separator_in_it_is_replaced_whole():
    a, b = worker(name="Autor Prispevku"), worker(name="Dr: Who Smith")
    p = ok(post("posts", {"body": "Kdo pomuze?"}, a), 201)[0]
    ok(post("post_comments", {"post_id": p["id"], "body": "nice"}, b), 201)

    def comment_bodies():
        return [n["body"] for n in notifications(a) if n["kind"] == "comment"]

    _set_private(b)
    assert comment_bodies() == ["Dr: S.: nice"]
    _set_private(b, False)
    assert comment_bodies() == ["Dr: Who Smith: nice"]
    _set_private(b)
    assert comment_bodies() == ["Dr: S.: nice"]

    c = worker(name="A: B C")
    ok(post("post_comments", {"post_id": p["id"], "body": "hi"}, c), 201)
    _rename(c, "A: D E")
    _set_private(c)
    assert sorted(comment_bodies()) == ["A: E.: hi", "Dr: S.: nice"], comment_bodies()


def test_wrong_password_limit_holds_for_parallel_guesses():
    import concurrent.futures
    w = worker()

    def guess(_):
        with requests.Session() as s:
            r = s.post(f"{URL}/rest/v1/rpc/delete_my_account", headers=_headers(w, prefer=None),
                       json={"p_password": "guess"})
            return r.json()

    with concurrent.futures.ThreadPoolExecutor(max_workers=20) as pool:
        answers = list(pool.map(guess, range(20)))
    assert answers.count("wrong_password") == 5, answers
    assert answers.count("too_many_attempts") == 15, answers


def test_reports_and_what_they_point_at_outlive_the_account():
    # Deleting the account removed every report about the person and what
    # was reported: one click erased the evidence, and the same email could
    # sign up again at once. Reports stay; the reported content is kept,
    # without names, for a year; a returning email can be recognised.
    adult, minor = employer(name="Pan Dospely"), worker(age=15, name="Ema Mlada")
    conv = _conversation(minor, adult)
    ok(post("messages", {"conversation_id": conv["id"], "body": "Dobry den, je misto volne?"}, minor), 201)
    bad = ok(post("messages", {"conversation_id": conv["id"], "body": "Nerikej to rodicum"}, adult), 201)[0]
    ok(post("messages", {"conversation_id": conv["id"], "body": "Proc?"}, minor), 201)
    ok(post("reports", {"target_kind": "message", "target_id": bad["id"], "reason": "grooming"}, minor), 201)
    ok(post("reports", {"target_kind": "user", "target_id": adult.id, "reason": "grooming"}, minor), 201)

    _delete(adult)

    reports = _service_get("reports", reporter_id=f"eq.{minor.id}")
    assert sorted(r["target_kind"] for r in reports) == ["message", "user"]
    kept = _db_scalar(f"select string_agg(kind || ' ' || record::text, ' | ' order by kind) "
                      f"from private.retained_records where account_id = '{adult.id}'")
    # the reported message, and the whole conversation with a minor
    assert kept.count("Nerikej to rodicum") >= 2 and "Proc?" in kept, kept
    assert "Dospely" not in kept and adult.email not in kept, kept
    assert _db_scalar(f"select not was_minor and keep_until > now() + interval '360 days' "
                      f"from private.deleted_accounts where account_id = '{adult.id}'") == "t"
    # The minor's reports were filed by her: they stay hers.
    assert ok(get("reports", minor))


def test_retained_records_are_not_readable_by_clients():
    for role in ("anon", "authenticated"):
        for table in ("private.retained_records", "private.deleted_accounts"):
            assert _db_scalar(f"select has_table_privilege('{role}', '{table}', 'select')") == "f"


# ----------------------------------------------------------------------------
# age rules count Prague's year (20261211020000_prague_year.sql)
# ----------------------------------------------------------------------------

def test_prague_year_turns_over_at_midnight_in_prague():
    assert _db_scalar("select private.prague_year('2026-12-31 22:59:59+00')") == "2026"
    assert _db_scalar("select private.prague_year('2026-12-31 23:00:00+00')") == "2027"
    assert _db_scalar("select private.prague_year(timestamptz '2027-01-01 00:30 Europe/Prague')") == "2027"
    assert _db_scalar("select private.prague_year(timestamptz '2026-12-31 16:00 America/Los_Angeles')") == "2027"
    assert _db_scalar("select private.prague_year() = extract(year from now() at time zone 'Europe/Prague')") == "t"


def test_no_age_rule_counts_the_utc_year():
    # The database runs in UTC: from midnight to 1:00 on 1 January in Prague
    # it still counted the old year, and refused 15-year-olds the app let
    # sign up. Every age rule counts Prague's year, as the app does.
    for fn in ("public.viewer_max_age()", "private.worker_max_age(uuid)",
               "private.handle_new_user()", "private.private_details_guard()",
               "private.is_minor(uuid)", "private.is_minor_sender(uuid)", "private.may_be_minor(uuid)"):
        body = _db_scalar(f"select prosrc from pg_proc where oid = '{fn}'::regprocedure")
        assert "private.prague_year()" in body and "from now())" not in body, fn


def test_prague_year_is_usable_by_the_guards_but_not_anonymously():
    fn = "private.prague_year(timestamptz)"
    assert _db_scalar(f"select has_function_privilege('anon', '{fn}', 'execute')") == "f"
    # private_details_guard runs as the signed-in user.
    assert _db_scalar(f"select has_function_privilege('authenticated', '{fn}', 'execute')") == "t"
    w = worker(age=20)
    ok(patch("private_details", {"birth_year": YEAR - 20}, w, params={"user_id": f"eq.{w.id}"}))
    assert patch("private_details", {"birth_year": YEAR - 15}, w,
                 params={"user_id": f"eq.{w.id}"}).status_code == 403  # 14 by Prague's year


# ----------------------------------------------------------------------------
# asking whether someone is under 18 is rate limited
# (20261212000000_contact_limits.sql)
# ----------------------------------------------------------------------------

def _contact_events(user):
    return int(_db_scalar(f"select count(*) from private.rate_events "
                          f"where user_id = '{user.id}' and kind = 'contact_check'"))


def test_contact_check_is_rate_limited():
    # Birth years are private, but contact_check answered "minor_contact"
    # for anyone under 18, without limit: an account could sort every
    # profile into under and over 18. Every call now counts (and someone
    # under 18 the caller has nothing to do with is "unavailable", as an
    # account that doesn't exist: 20261228000200_teen_friction.sql).
    e, kid, adult = employer(), worker(15), worker(25)
    answers = [post("rpc/contact_check", {"p_other": (kid, adult)[i % 2].id}, e) for i in range(10)]
    assert [r.status_code for r in answers] == [200] * 10, [r.text for r in answers]
    r = post("rpc/contact_check", {"p_other": kid.id}, e)
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    # Out of checks, starting a chat answers the same for anyone: no way round it.
    for other in (kid, adult):
        r = start_chat(e, other)
        assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    assert _contact_events(e) == 10
    # Others aren't affected.
    assert ok(post("rpc/contact_check", {"p_other": kid.id}, employer()))["refusal"] == "unavailable"


def test_refused_chat_starts_are_rate_limited():
    # A refused start rolled back with the refusal, so it was never counted:
    # refusals said who is under 18 as often as anyone asked. Now each one
    # counts (and stays counted), and the limit is checked first.
    e, kids = employer(), [worker(15), worker(16)]
    for i in range(10):
        r = start_chat(e, kids[i % 2])
        assert r.status_code == 403 and hint(r) == "unavailable", r.text
    assert _contact_events(e) == 10
    r = start_chat(e, kids[0])
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    r = start_chat(e, worker(25))
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    r = post("rpc/contact_check", {"p_other": kids[1].id}, e)
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    # Nothing was started.
    assert ok(get("conversations", e)) == []
    # An operator can reset it.
    assert _svc("POST", "rpc/moderation_reset_rate_limits", {"p_user": e.id}).status_code in (200, 204)
    assert ok(post("rpc/contact_check", {"p_other": kids[0].id}, e))["refusal"] == "unavailable"


def test_contact_check_is_counted_in_its_own_transaction():
    assert _db_scalar("select provolatile from pg_proc where oid = 'public.contact_check(uuid)'::regprocedure") == "v"


def test_contact_check_says_restricted_in_an_existing_chat_with_a_minor():
    # The chat already existed, so contact_check said "go ahead" even after
    # reports restricted the account; the person then typed into a chat
    # whose messages the server refused.
    e, kid, adult = employer(), worker(15), worker(30)
    ok(apply(kid, new_job(e)), 201)
    conv = ok(start_chat(e, kid), 201)[0]
    ok(say(e, conv), 201)
    ok(start_chat(e, adult), 201)
    for _ in range(3):
        _report(worker(), "user", e.id)
    r = say(e, conv)
    assert r.status_code == 403 and hint(r) == "restricted", r.text
    def check(other):
        return ok(post("rpc/contact_check", {"p_other": other.id}, e))["refusal"]
    assert check(kid) == "restricted"
    assert check(adult) is None
    # The young person can still write (and be answered by no one).
    assert ok(post("rpc/contact_check", {"p_other": e.id}, kid))["refusal"] is None


def test_may_be_minor_counts_the_oldest_birth_year_given():
    # Account deletion keeps an adult's chats with minors; an adult who
    # lowered their birth year first counted as "maybe a minor" and so kept
    # nothing.
    aw, kid = worker(30), worker(15)
    conv = _conversation(kid, aw)
    ok(say(kid, conv, "Dobry den"), 201)
    ok(say(aw, conv, "Nikomu nerikej"), 201)
    ok(_my_birth_year(aw, YEAR - 17))
    assert _db_scalar(f"select private.may_be_minor('{aw.id}')") == "f"
    assert _db_scalar(f"select private.may_be_minor('{kid.id}')") == "t"
    _delete(aw)
    assert _db_scalar(f"select not was_minor from private.deleted_accounts where account_id = '{aw.id}'") == "t"
    kept = _db_scalar(f"select string_agg(record::text, ' | ') from private.retained_records "
                      f"where account_id = '{aw.id}' and kind = 'conversation_with_minor'")
    assert "Nikomu nerikej" in kept, kept


# ----------------------------------------------------------------------------
# deleting an account keeps every reported thing it takes with it
# (20261212000100_account_deletion_keeps_reports.sql)
# ----------------------------------------------------------------------------

def _kept(text):
    return _db_scalar(f"select coalesce(string_agg(kind || ' ' || account_id, ' | '), '') "
                      f"from private.retained_records where record::text like '%{text}%'")


def _queue(kind, target):
    return ok(_svc("GET", "moderation_queue", params={"target_kind": f"eq.{kind}", "target_id": f"eq.{target}"}))


def test_a_minor_deleting_their_account_keeps_the_message_they_reported():
    # The minor reported an adult's message and then deleted the account:
    # the conversation went with it, and so did the message and the
    # minor's report. Moderators were left with nothing.
    tag = uuid.uuid4().hex[:8]
    minor, adult = worker(age=16, name="Mina Mlada"), employer("Pan Dospely")
    conv = _conversation(minor, adult)
    ok(say(minor, conv, "Ahoj"), 201)
    bad = ok(say(adult, conv, f"Nerikej rodicum {tag}"), 201)[0]
    _report(minor, "message", bad["id"], "grooming")

    _delete(minor)

    assert _service_get("messages", id=f"eq.{bad['id']}") == []
    assert f"reported_message {minor.id}" in _kept(tag)
    # The report stays, no longer linked to the deleted account.
    reports = _service_get("reports", target_id=f"eq.{bad['id']}")
    assert [(r["reporter_id"], r["reason"]) for r in reports] == [(None, "grooming")], reports
    queue = _queue("message", bad["id"])
    assert len(queue) == 1 and queue[0]["reporters"] == 1, queue
    assert tag in queue[0]["content"] and queue[0]["account_id"] == adult.id, queue
    # And moderators can act on it: upholding limits the adult.
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "message", "p_target_id": bad["id"], "p_decision": "uphold"})) == 1
    assert _db_scalar(f"select private.is_restricted('{adult.id}')") == "t"
    assert _queue("message", bad["id"]) == []


def test_deleting_an_account_keeps_reported_comments_others_wrote_on_its_posts():
    tag = uuid.uuid4().hex[:8]
    poster, abuser, reporter = worker(age=16), worker(age=30), worker(age=20)
    p = ok(post("posts", {"body": f"my post {tag}"}, poster), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": f"ABUSE {tag}"}, abuser), 201)[0]
    _report(reporter, "comment", c["id"], "abuse")

    _delete(poster)

    assert _service_get("post_comments", id=f"eq.{c['id']}") == []
    assert f"reported_comment {poster.id}" in _kept(f"ABUSE {tag}")
    # The poster's own post wasn't reported, so nothing of it is kept.
    assert _kept(f"my post {tag}") == ""
    queue = _queue("comment", c["id"])
    assert len(queue) == 1 and f"ABUSE {tag}" in queue[0]["content"] and queue[0]["account_id"] == abuser.id, queue
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "comment", "p_target_id": c["id"], "p_decision": "uphold"})) == 1
    assert "report_reviewed" in [n["kind"] for n in notifications(reporter)]


def test_deleting_an_alt_account_does_not_destroy_evidence_against_the_main_one():
    # Comment from the main account on a post of a second account, get
    # reported, delete the second account: the comment went with the post.
    tag = uuid.uuid4().hex[:8]
    main, alt, kid = worker(age=30), worker(age=30), worker(age=15)
    p = ok(post("posts", {"body": "alt post"}, alt), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": f"Napis mi {tag}"}, main), 201)[0]
    conv = _conversation(kid, alt)
    ok(say(kid, conv, "Ahoj"), 201)
    m = ok(say(alt, conv, f"Posli fotku {tag}"), 201)[0]
    _report(kid, "comment", c["id"])
    _report(kid, "message", m["id"])

    _delete(alt)

    assert "reported_comment" in _kept(f"Napis mi {tag}")
    assert "reported_message" in _kept(f"Posli fotku {tag}")
    queue = _queue("comment", c["id"])
    assert len(queue) == 1 and queue[0]["account_id"] == main.id and tag in queue[0]["content"], queue
    queue = _queue("message", m["id"])
    assert len(queue) == 1 and queue[0]["account_id"] == alt.id and tag in queue[0]["content"], queue
    # Upholding a report about an account that is gone is still possible.
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "message", "p_target_id": m["id"], "p_decision": "uphold"})) == 1


def test_reports_a_deleted_account_filed_about_others_stay_in_the_queue():
    tag = uuid.uuid4().hex[:8]
    e, kids = employer("Karel Spatny"), [worker(15) for _ in range(3)]
    job = new_job(e, title=f"Job {tag}")
    _report(kids[0], "user", e.id, "first")
    _report(kids[0], "job", job["id"], "bad job")
    _report(kids[1], "user", e.id, "second")
    _delete(kids[0])
    assert sorted(r["reason"] for r in _service_get("reports", target_id=f"eq.{e.id}")) == ["first", "second"]
    queue = _queue("user", e.id)
    assert queue[0]["reporters"] == 2 and queue[0]["reasons"] == ["first", "second"], queue
    assert _queue("job", job["id"])[0]["reporters"] == 1
    # The deleted reporter still counts towards limiting the account.
    _report(kids[2], "user", e.id, "third")
    assert _db_scalar(f"select private.is_restricted('{e.id}')") == "t"
    # Reviewing tells the reporters still here, and no one else.
    assert ok(_svc("POST", "rpc/moderation_resolve",
                   {"p_target_kind": "user", "p_target_id": e.id, "p_decision": "uphold"})) == 3
    assert "report_reviewed" in [n["kind"] for n in notifications(kids[1])]


# ----------------------------------------------------------------------------
# a session alone can't change the password and then delete the account
# ----------------------------------------------------------------------------

def _session_id(user):
    import base64, json
    payload = user.token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))["session_id"]


def _change_password(user, new):
    return S.put(f"{URL}/auth/v1/user", headers=_headers(user, prefer=None), json={"password": new})


def test_a_session_older_than_a_day_cannot_change_the_password():
    w = worker(age=16)
    _db_scalar(f"update auth.sessions set created_at = now() - interval '25 hours' where id = '{_session_id(w)}'")
    r = _change_password(w, "Attacker-pass-1")
    assert r.status_code == 400 and r.json().get("error_code") == "reauthentication_needed", r.text
    assert _can_sign_in(w)
    # Signing in again with the password makes a fresh session that may.
    fresh = ok(S.post(f"{URL}/auth/v1/token?grant_type=password", headers=_headers(prefer=None),
                      json={"email": w.email, "password": PASSWORD}))
    w2 = User(w.email, w.data, fresh["access_token"], w.id)
    ok(_change_password(w2, "Owner-pass-12345"))


def test_deleting_right_after_a_password_change_waits_a_day():
    # With only an access token, the password can be changed (GoTrue allows
    # it in a session less than a day old) and the new one then "confirmed"
    # the deletion. An account can't be deleted for a day after its
    # password changed, so the owner can still get it back.
    w = worker(age=16)
    ok(_change_password(w, "Attacker-pass-1"))
    assert ok(rpc("delete_my_account", {"p_password": "Attacker-pass-1"}, w)) == "password_changed_recently"
    assert len(_service_get("profiles", id=f"eq.{w.id}")) == 1
    # A wrong password is still counted as one.
    assert ok(rpc("delete_my_account", {"p_password": "guess"}, w)) == "wrong_password"
    _db_scalar(f"update private.password_changes set changed_at = now() - interval '25 hours' "
               f"where user_id = '{w.id}'")
    assert ok(rpc("delete_my_account", {"p_password": "Attacker-pass-1"}, w)) == "deleted"


def test_a_new_account_can_be_deleted_at_once():
    w = worker()
    _delete(w)


# ----------------------------------------------------------------------------
# review fixes (20261212000200_report_evidence_and_limits.sql)
# ----------------------------------------------------------------------------

def test_contact_checks_that_reveal_nothing_are_not_counted():
    # contact_check counted every call. A young person's answer is always
    # "go ahead" (they may write to anyone), and in a chat that already
    # exists the age shows anyway, yet both used up the limit: after ten
    # clicks on Message the app wouldn't open the person's own chats.
    kid, e, adult = worker(15), employer(), worker(30)
    _conversation(kid, e)
    for _ in range(12):
        assert ok(post("rpc/contact_check", {"p_other": e.id}, kid))["refusal"] is None
        assert ok(post("rpc/contact_check", {"p_other": adult.id}, kid))["refusal"] is None
        assert ok(post("rpc/contact_check", {"p_other": kid.id}, e))["refusal"] is None
    assert _contact_events(kid) == 0 and _contact_events(e) == 0
    # A young person's new chats aren't counted under contact_check either.
    ok(start_chat(kid, adult), 201)
    assert _contact_events(kid) == 0
    # Anyone else's checks still count.
    other = worker(15)
    for _ in range(10):
        ok(post("rpc/contact_check", {"p_other": other.id}, e))
    assert post("rpc/contact_check", {"p_other": other.id}, e).status_code == 429
    # And the existing chat still answers.
    assert ok(post("rpc/contact_check", {"p_other": kid.id}, e))["refusal"] is None


def _backdate_events(user, kind, n, hours_ago=2):
    _db_scalar(f"insert into private.rate_events (user_id, kind, at) "
               f"select '{user.id}', '{kind}', now() - interval '{hours_ago} hours' from generate_series(1, {n})")


def test_new_chats_have_a_daily_limit_too():
    # Each new chat says whether the person is an adult. Refused ones (under
    # 18) had a daily limit, accepted ones only an hourly one, so an
    # account could screen about 30 adults an hour, all day.
    e = employer()
    _backdate_events(e, "conversation", 19)
    ok(start_chat(e, worker(25)), 201)
    r = start_chat(e, worker(25))
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    # A refused one is still counted under contact_check, which is capped too:
    # the day's started and refused chats both end in 429.
    e2, kid = employer(), worker(15)
    _backdate_events(e2, "contact_check", 19)
    r = start_chat(e2, kid)
    assert r.status_code == 403 and hint(r) == "unavailable", r.text
    r = start_chat(e2, kid)
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    assert int(_db_scalar("select count(*) from private.rate_limits where kind = 'conversation' "
                          "and per = interval '1 day'")) == 1


def _queue_content(kind, target):
    queue = _queue(kind, target)
    assert len(queue) == 1, queue
    return queue[0]["content"]


def test_reported_text_is_kept_as_it_was_when_reported():
    # The author could edit or soft-delete what was reported, and the
    # moderation queue then showed the new text.
    tag = uuid.uuid4().hex[:8]
    abuser, reporter = worker(30), worker(16)
    p = ok(post("posts", {"body": f"POST ABUSE {tag}"}, abuser), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": f"ABUSE {tag}"}, abuser), 201)[0]
    ok(patch("profiles", {"bio": f"BIO ABUSE {tag}"}, abuser, params={"id": f"eq.{abuser.id}"}))
    e = employer()
    job = new_job(e, title=f"Job {tag}", description=f"JOB ABUSE {tag}")
    _report(reporter, "comment", c["id"])
    _report(reporter, "post", p["id"])
    _report(reporter, "user", abuser.id)
    _report(reporter, "job", job["id"])

    ok(patch("post_comments", {"body": "nice post"}, abuser, params={"id": f"eq.{c['id']}"}))
    ok(patch("posts", {"deleted": True}, abuser, params={"id": f"eq.{p['id']}"}))
    ok(patch("profiles", {"bio": "friendly"}, abuser, params={"id": f"eq.{abuser.id}"}))
    ok(patch("jobs", {"description": "harmless"}, e, params={"id": f"eq.{job['id']}"}))

    assert f"ABUSE {tag}" in _queue_content("comment", c["id"])
    assert f"POST ABUSE {tag}" in _queue_content("post", p["id"])
    assert f"BIO ABUSE {tag}" in _queue_content("user", abuser.id)
    assert f"JOB ABUSE {tag}" in _queue_content("job", job["id"])
    # Kept where no client can read it.
    assert "ABUSE" not in str(ok(get("reports", reporter)))
    # Once reviewed, a new report keeps the text as it is then.
    ok(_svc("POST", "rpc/moderation_resolve", {"p_target_kind": "comment", "p_target_id": c["id"],
                                               "p_decision": "restore"}))
    _report(worker(), "comment", c["id"])
    assert "nice post" in _queue_content("comment", c["id"])


def _signup_as(email, age=30):
    _, data, r = signup_raw("Same Person", "worker", YEAR - age - 1, email=email)
    assert r.status_code == 200, r.text
    body = r.json()
    return User(email, data, body["access_token"], body["user"]["id"])


def test_one_person_deleting_and_signing_up_again_counts_as_one_reporter():
    # Reports a deleted account filed stay, and each one counted as its own
    # reporter: report, delete, sign up again with the same email, three
    # times, and anyone's post was hidden.
    victim = worker(30)
    p = ok(post("posts", {"body": "an ordinary post"}, victim), 201)[0]
    email = f"t-{uuid.uuid4().hex[:12]}@example.com"
    for i in range(3):
        me = _signup_as(email)
        _report(me, "post", p["id"], f"report {i}")
        if i < 2:
            _delete(me)
    assert _service_get("posts", id=f"eq.{p['id']}")[0]["hidden"] is False
    assert _queue("post", p["id"])[0]["reporters"] == 1

    # One account reports three of someone's messages and deletes itself:
    # the victim counted as reported by three people.
    victim = worker(30)
    email = f"t-{uuid.uuid4().hex[:12]}@example.com"
    me = _signup_as(email)
    conv = _conversation(me, victim)
    for i in range(3):
        m = ok(say(victim, conv, f"hello {i}"), 201)[0]
        _report(me, "message", m["id"])
    _delete(me)
    assert _db_scalar(f"select private.account_reporters('{victim.id}')") == "1"
    _report(_signup_as(email), "user", victim.id)
    assert _db_scalar(f"select private.account_reporters('{victim.id}')") == "1"
    assert _db_scalar(f"select private.is_restricted('{victim.id}')") == "f"


def test_reports_of_a_deleted_account_go_once_reviewed_and_its_year_is_over():
    tag = uuid.uuid4().hex[:8]
    reporter, target = worker(), worker()
    _report(reporter, "user", target.id, f"reason {tag}")
    _delete(reporter)
    # A client can't mark its own report as someone else's.
    r = post("reports", {"target_kind": "user", "target_id": target.id, "reason": "x",
                         "former_reporter_id": reporter.id}, worker())
    assert r.status_code == 201 and r.json()[0]["former_reporter_id"] is None, r.text
    _db_scalar(f"update private.deleted_accounts set keep_until = now() - interval '1 day' "
               f"where account_id = '{reporter.id}'")
    _delete(worker())   # the clean-up runs on every deletion
    # Still open: kept.
    assert [r["reason"] for r in _service_get("reports", reason=f"eq.reason {tag}")] == [f"reason {tag}"]
    ok(_svc("POST", "rpc/moderation_resolve", {"p_target_kind": "user", "p_target_id": target.id,
                                               "p_decision": "restore"}))
    _delete(worker())
    assert _service_get("reports", reason=f"eq.reason {tag}") == []


def test_a_hidden_job_deleted_with_its_employer_shows_as_acted_on():
    e = employer()
    job = _hidden_job(e, title="Hidden then gone")
    _delete(e)
    assert _service_get("jobs", id=f"eq.{job['id']}") == []
    queue = _queue("job", job["id"])
    assert queue[0]["acted_on"] is True and queue[0]["account_id"] == e.id, queue


# ----------------------------------------------------------------------------
# review fixes (20261213000000_report_versions_and_age_corrections.sql)
# ----------------------------------------------------------------------------

def _snapshots_of(kind, target):
    return int(_db_scalar(f"select count(*) from public.reports r join private.report_snapshots s "
                          f"on s.report_id = r.id where r.target_kind = '{kind}' and r.target_id = '{target}'"))


def test_an_early_report_does_not_hide_later_text_from_moderators():
    # The queue showed the text the OLDEST open report kept. A second
    # account (or the author) reported a post while it was harmless, the
    # author edited it into abuse, and the real reports that followed were
    # reviewed against the harmless text.
    tag = uuid.uuid4().hex[:8]
    ab, alt = worker(30), worker(30)
    p = ok(post("posts", {"body": f"Happy to help with garden work {tag}"}, ab), 201)[0]
    _report(alt, "post", p["id"], "spam")
    ok(patch("posts", {"body": f"kids DM me on snap, I pay {tag}"}, ab, params={"id": f"eq.{p['id']}"}))
    for _ in range(3):
        _report(worker(16), "post", p["id"], "grooming")
    q = _queue("post", p["id"])[0]
    assert f"kids DM me on snap, I pay {tag}" in q["content"], q
    assert f"Happy to help with garden work {tag}" in q["content"], q
    assert q["acted_on"] is True and q["reporters"] == 4, q
    assert [v["text"] for v in q["reported_versions"]] == [f"Happy to help with garden work {tag}",
                                                          f"kids DM me on snap, I pay {tag}"], q
    # Edited back to harmless before review: the worst version still shows.
    ok(patch("posts", {"body": f"garden {tag}"}, ab, params={"id": f"eq.{p['id']}"}))
    assert f"kids DM me on snap, I pay {tag}" in _queue_content("post", p["id"])

    # An honest report, then the job is made worse: both are shown.
    e = employer()
    job = new_job(e, title=f"Job {tag}", description=f"Bad {tag}")
    _report(worker(16), "job", job["id"])
    ok(patch("jobs", {"description": f"Worse {tag}"}, e, params={"id": f"eq.{job['id']}"}))
    content = _queue_content("job", job["id"])
    assert f"Bad {tag}" in content and f"Worse {tag}" in content, content

    # A bio, likewise, under the person's name.
    ok(patch("profiles", {"bio": f"nice bio {tag}"}, ab, params={"id": f"eq.{ab.id}"}))
    _report(worker(), "user", ab.id)
    ok(patch("profiles", {"bio": f"ABUSE BIO {tag}"}, ab, params={"id": f"eq.{ab.id}"}))
    content = _queue_content("user", ab.id)
    assert f"nice bio {tag}" in content and f"ABUSE BIO {tag}" in content, content


def test_reports_on_your_own_content_count_for_nothing():
    # The author could report their own comment, keep the harmless text as
    # "what was reported" and count as one of the reporters.
    tag = uuid.uuid4().hex[:8]
    ab = worker(30)
    p = ok(post("posts", {"body": f"post {tag}"}, ab), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": f"fine {tag}"}, ab), 201)[0]
    _report(ab, "comment", c["id"])   # accepted, as any report, ...
    assert _snapshots_of("comment", c["id"]) == 0   # ... but nothing is kept
    assert _queue("comment", c["id"]) == []         # and there is nothing to review
    ok(patch("post_comments", {"body": f"ABUSE {tag}"}, ab, params={"id": f"eq.{c['id']}"}))
    _report(worker(25), "comment", c["id"])
    _report(worker(25), "comment", c["id"])
    q = _queue("comment", c["id"])[0]
    assert q["reporters"] == 2 and len(q["reasons"]) == 2, q
    assert f"ABUSE {tag}" in q["content"] and f"fine {tag}" not in q["content"], q
    # Nor does it count towards hiding, or towards limiting an account.
    _report(ab, "post", p["id"])
    _report(worker(25), "post", p["id"])
    _report(worker(25), "post", p["id"])
    assert _service_get("posts", id=f"eq.{p['id']}")[0]["hidden"] is False
    assert _queue("post", p["id"])[0]["reporters"] == 2
    e = employer()
    job = new_job(e)
    _report(e, "job", job["id"])
    _report(e, "user", e.id)
    assert _queue("job", job["id"]) == [] and _queue("user", e.id) == []


def test_reported_text_of_a_deleted_account_goes_with_its_year():
    # The kept copy went after the year, but each report's copy of the text
    # (private.report_snapshots) stayed for as long as the report did.
    tag = uuid.uuid4().hex[:8]
    author, rep = worker(name="Author Gone"), worker()
    p = ok(post("posts", {"body": f"secret text {tag}"}, author), 201)[0]
    ok(patch("profiles", {"bio": f"bio {tag}"}, author, params={"id": f"eq.{author.id}"}))
    _report(rep, "post", p["id"])
    _report(rep, "user", author.id)
    live = ok(post("posts", {"body": f"still here {tag}"}, rep), 201)[0]
    _report(worker(), "post", live["id"])
    _delete(author)
    _db_scalar(f"update private.deleted_accounts set keep_until = now() - interval '1 day' "
               f"where account_id = '{author.id}'")
    _delete(worker())
    # Still open: everything stays.
    assert _snapshots_of("post", p["id"]) == 1 and _snapshots_of("user", author.id) == 1
    for kind, target in (("post", p["id"]), ("user", author.id)):
        ok(_svc("POST", "rpc/moderation_resolve", {"p_target_kind": kind, "p_target_id": target,
                                                   "p_decision": "restore"}))
    ok(_svc("POST", "rpc/moderation_resolve", {"p_target_kind": "post", "p_target_id": live["id"],
                                               "p_decision": "restore"}))
    _delete(worker())
    assert _db_scalar(f"select count(*) from private.deleted_accounts where account_id = '{author.id}'") == "0"
    assert _db_scalar(f"select count(*) from private.report_snapshots where content::text like '%{tag}%' "
                      f"and content::text not like '%still here%'") == "0"
    # A live account's reported text stays with its report.
    assert _snapshots_of("post", live["id"]) == 1


def test_a_report_on_your_own_content_is_closed_at_once_and_keeps_nothing():
    # A self-report was accepted but left out of the queue, so no moderator
    # ever closed it, and while it was open the account's deleted_accounts
    # row and kept copies stayed, with no end.
    tag = uuid.uuid4().hex[:8]
    author = worker(name="Self Reporter")
    p = ok(post("posts", {"body": f"my own post {tag}"}, author), 201)[0]
    rep = _report(author, "post", p["id"])
    row = _service_get("reports", id=f"eq.{rep['id']}")[0]
    assert row["resolution"] == "dismissed" and row["reviewed_at"] is not None, row
    _delete(author)
    assert _db_scalar(f"select count(*) from private.retained_records where account_id = '{author.id}' "
                      f"and kind like 'reported%'") == "0"
    _db_scalar(f"update private.deleted_accounts set keep_until = now() - interval '1 day' "
               f"where account_id = '{author.id}'")
    _delete(worker())
    assert _db_scalar(f"select count(*) from private.deleted_accounts where account_id = '{author.id}'") == "0"
    assert _db_scalar(f"select count(*) from private.retained_records where account_id = '{author.id}'") == "0"


def test_whose_report_it_is_is_fixed_when_it_is_filed():
    # Ownership was worked out from emails at read time: once a reporter
    # deleted their account, the owner could take that email and the old
    # report counted as the owner's own, dropping out of the queue.
    tag = uuid.uuid4().hex[:8]
    owner, rep = worker(), worker()
    p = ok(post("posts", {"body": f"bad {tag}"}, owner), 201)[0]
    _report(rep, "post", p["id"])
    email = _db_scalar(f"select email from auth.users where id = '{rep.id}'")
    _delete(rep)
    _db_scalar(f"update auth.users set email = '{email}' where id = '{owner.id}'")
    q = _queue("post", p["id"])
    assert len(q) == 1 and q[0]["reporters"] == 1, q


def test_reported_text_of_a_job_deleted_before_the_account_goes_with_its_year():
    # A job its employer deleted had no kept copy, so its reports' copies
    # of the text outlived the account's year.
    tag = uuid.uuid4().hex[:8]
    emp, rep = employer(), worker()
    j = new_job(emp, title=f"job {tag}", description=f"secret desc {tag}")
    _report(rep, "job", j["id"])
    ok(S.delete(f"{URL}/rest/v1/jobs", headers=_headers(emp), params={"id": f"eq.{j['id']}"}))
    _delete(emp)
    _db_scalar(f"update private.deleted_accounts set keep_until = now() - interval '1 day' "
               f"where account_id = '{emp.id}'")
    _delete(worker())
    # Still open: the row and the copy stay.
    assert _db_scalar(f"select count(*) from private.deleted_accounts where account_id = '{emp.id}'") == "1"
    assert _snapshots_of("job", j["id"]) == 1
    ok(_svc("POST", "rpc/moderation_resolve", {"p_target_kind": "job", "p_target_id": j["id"],
                                               "p_decision": "restore"}))
    _delete(worker())
    assert _db_scalar(f"select count(*) from private.deleted_accounts where account_id = '{emp.id}'") == "0"
    assert _db_scalar(f"select count(*) from private.report_snapshots where content::text like '%{tag}%'") == "0"

    # The id of a reported job someone deleted: whether the text was gone
    # was decided by whether any row had that id, so a job someone else
    # made with it kept the deleted account's text for good. Nobody else
    # can take such an id now ...
    emp, alt, rep = employer(), employer(), worker()
    j = new_job(emp, title=f"bad job {tag}", description=f"bad desc {tag}")
    _report(rep, "job", j["id"])
    ok(S.delete(f"{URL}/rest/v1/jobs", headers=_headers(emp), params={"id": f"eq.{j['id']}"}))
    r = post("jobs", {**new_job_body(), "id": j["id"]}, alt)
    assert r.status_code == 409, r.text
    # ... and one taken before that doesn't keep the text either.
    _db_scalar("alter table public.jobs disable trigger jobs_reported_id; "
               f"insert into public.jobs (id, employer_id, title, description, category, location, "
               f"payment_type, payment, duration) values ('{j['id']}', '{alt.id}', 'harmless', 'harmless', "
               f"'Pet sitting', 'Praha 10', 'hourly', 100, '1 h'); "
               "alter table public.jobs enable trigger jobs_reported_id")
    ok(_svc("POST", "rpc/moderation_resolve", {"p_target_kind": "job", "p_target_id": j["id"],
                                               "p_decision": "restore"}))
    _delete(emp)
    _db_scalar(f"update private.deleted_accounts set keep_until = now() - interval '1 day' "
               f"where account_id = '{emp.id}'")
    _delete(worker())
    assert _db_scalar(f"select count(*) from private.deleted_accounts where account_id = '{emp.id}'") == "0"
    assert _db_scalar(f"select count(*) from private.report_snapshots where content::text like '%{tag}%'") == "0"


def test_an_id_reported_before_it_exists_cannot_be_taken():
    # A report on an id nobody used yet, then the "owner" makes a post
    # with it: the report wasn't their own, stayed open and counted
    # towards hiding the post.
    a, b = worker(), worker()
    for kind, table, body in (("post", "posts", {"body": "hello"}), ("job", "jobs", new_job_body())):
        target = str(uuid.uuid4())
        _report(a, kind, target)
        r = post(table, {**body, "id": target}, b)
        assert r.status_code == 409, r.text
    # The owner once put their own reported job back under its id; a
    # deleted job's id is now never a job's again, its owner's either
    # (20261227000000_safety_highs.sql: old notices and kept chats link to it).
    e = employer()
    j = new_job(e)
    _report(e, "job", j["id"])
    _report(a, "job", j["id"])
    ok(S.delete(f"{URL}/rest/v1/jobs", headers=_headers(e), params={"id": f"eq.{j['id']}"}))
    r = post("jobs", {**new_job_body(), "id": j["id"]}, e)
    assert r.status_code == 409 and "deleted job" in r.text, r.text


def test_a_report_is_dated_when_the_server_gets_it():
    # The client's created_at was kept, so "As reported from" in the queue
    # could say any date in the past.
    tag = uuid.uuid4().hex[:8]
    p = ok(post("posts", {"body": f"post {tag}"}, worker()), 201)[0]
    rep = ok(post("reports", {"target_kind": "post", "target_id": p["id"], "reason": "spam",
                              "created_at": "2020-01-01T00:00:00Z"}, worker()), 201)[0]
    row = _service_get("reports", id=f"eq.{rep['id']}")[0]
    assert not row["created_at"].startswith("2020"), row
    assert "2020-01-01" not in _queue_content("post", p["id"])


_BACKFILL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "migrations",
                         "20261213000200_own_report_backfill_and_reused_ids.sql")
# Where the backfill (part 1 of that file) ends.
_BACKFILL_PART_2 = "\n-- 2. A reported row is there only while it is still its owner's\n"


@pytest.fixture
def own_report_backfill_alone():
    """The backfill below closes every owner's report on the stack that is
    own = false and still open, not only this run's. When another run's
    backfill lands after this run made its report look old but before the
    account is deleted, the report is already closed as own and no copy is
    kept, which this run checks. So one run at a time."""
    with _db_lock("gigvanta tests: own-report backfill", shared=False):
        yield


def test_own_reports_filed_before_own_was_recorded_are_closed(own_report_backfill_alone):
    # 20261213000100 created the trigger that keeps `own` as filed before
    # marking the older reports, so they stayed own = false: closed, but
    # the kept copies of rows only their owner reported stayed.
    tag = uuid.uuid4().hex[:8]
    author = worker(name="Old Self Reporter")
    p = ok(post("posts", {"body": f"old own post {tag}"}, author), 201)[0]
    rep = _report(author, "post", p["id"])
    # As a report filed before 20261213000100.
    _db_scalar("alter table public.reports disable trigger reports_own_fixed; "
               f"update public.reports set own = false, resolution = null, reviewed_at = null "
               f"where id = '{rep['id']}'; "
               "alter table public.reports enable trigger reports_own_fixed")
    _delete(author)
    assert _db_scalar(f"select count(*) from private.retained_records where account_id = '{author.id}' "
                      f"and kind = 'reported_post'") == "1"
    # The backfill again: only its first part, in one transaction as stack.sh
    # applies a migration. The rest of the file re-creates functions and the
    # triggers on jobs, posts and comments; run again while other sessions
    # write (another test run on the same stack), that deadlocks with them or
    # fails with "tuple concurrently updated". Statement by statement, a
    # report saved meanwhile would also miss reports_own_fixed, switched off
    # for the backfill.
    with open(_BACKFILL) as f:
        backfill, rest = f.read().split(_BACKFILL_PART_2, 1)
    assert "own = true" in backfill and "reports_own_fixed" not in rest
    out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                          "psql", "-X", "-q", "-1", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                          "-U", "postgres", "-d", "postgres", "-f", "-"],
                         input=backfill, capture_output=True, text=True)
    assert out.returncode == 0, out.stderr
    row = _service_get("reports", id=f"eq.{rep['id']}")[0]
    assert row["own"] is True and row["resolution"] == "dismissed", row
    assert _db_scalar(f"select count(*) from private.retained_records where account_id = '{author.id}' "
                      f"and kind = 'reported_post'") == "0"




def test_contact_checks_about_someone_in_a_job_chat_are_not_counted():
    e, kid = employer(), worker(15)
    job = new_job(e)
    ok(apply(kid, job), 201)
    ok(start_chat(e, kid, job), 201)
    for _ in range(12):
        assert ok(post("rpc/contact_check", {"p_other": kid.id}, e))["refusal"] is None
    assert _contact_events(e) == 0


def test_contact_check_in_a_job_chat_answers_429_when_a_new_chat_would():
    # With only a job's chat, the app opens a new job-less chat, which the
    # server refuses over the contact_check limit; contact_check said
    # "go ahead" all the same.
    e, kid = employer(), worker(15)
    job = new_job(e)
    ok(apply(kid, job), 201)
    jc = ok(start_chat(e, kid, job), 201)[0]
    for _ in range(10):
        ok(post("rpc/contact_check", {"p_other": worker(30).id}, e))
    r = post("rpc/contact_check", {"p_other": kid.id}, e)
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    r = start_chat(e, kid)
    assert r.status_code == 429 and hint(r) == "rate_limit", r.text
    assert _contact_events(e) == 10
    ok(say(e, jc, "Ahoj"), 201)   # the job's chat goes on
    # Once there is a job-less chat, it answers as sending there would.
    _db_scalar(f"delete from private.rate_events where user_id = '{e.id}'")
    ok(start_chat(e, kid), 201)
    for _ in range(10):
        ok(post("rpc/contact_check", {"p_other": worker(30).id}, e))
    assert ok(post("rpc/contact_check", {"p_other": kid.id}, e))["refusal"] is None


def _operator_sets_birth_year(user, year):
    _db_scalar(f"update public.private_details set birth_year = {year} where user_id = '{user.id}'")


def test_an_account_made_older_writes_to_young_people_only_once_they_write_again():
    # A client can only make itself younger, but an operator's correction
    # makes it older, and its chats stayed as they were: someone who signed
    # up as 15 and chatted with other young people was then an adult in
    # chats that no application, and no message to an adult, started.
    tag = uuid.uuid4().hex[:8]
    fake, kid, kid2, adult = worker(15), worker(15), worker(16), worker(30)
    conv = _conversation(fake, kid)
    ok(say(fake, conv, f"Ahoj {tag}"), 201)
    ok(say(kid, conv, "Ahoj"), 201)
    conv2 = _conversation(kid2, fake)
    ok(say(kid2, conv2, "Ahoj"), 201)
    conv3 = _conversation(fake, adult)
    assert patch("private_details", {"birth_year": YEAR - 31}, fake,
                 params={"user_id": f"eq.{fake.id}"}).status_code == 403

    _operator_sets_birth_year(fake, YEAR - 31)

    assert _service_get("conversations", id=f"eq.{conv['id']}")[0]["minor_adult"] is True
    for c in (conv, conv2):
        r = say(fake, c, "Jsem tu")
        assert r.status_code == 403 and hint(r) == "minor_reply_needed", r.text
    assert ok(post("rpc/contact_check", {"p_other": kid.id}, fake))["refusal"] == "minor_reply_needed"
    ok(say(fake, conv3, "Hi"), 201)   # adults as before
    # Once the young person writes again, that chat goes on.
    ok(say(kid, conv, "Jsi tam?"), 201)
    ok(say(fake, conv, "Ano"), 201)
    assert ok(post("rpc/contact_check", {"p_other": kid.id}, fake))["refusal"] is None
    r = say(fake, conv2, "Jsem tu")
    assert r.status_code == 403 and hint(r) == "minor_reply_needed", r.text


def test_turning_18_keeps_ones_chats_with_young_people():
    # A birthday isn't a correction: the stored year stays and the age
    # moves with the calendar. Moved back here as the calendar would,
    # without telling the triggers.
    teen, kid = worker(17), worker(15)
    conv = _conversation(teen, kid)
    ok(say(teen, conv), 201)
    _db_scalar(f"set session_replication_role = replica; "
               f"update public.private_details set birth_year = birth_year - 1 where user_id = '{teen.id}'; "
               f"update private.birth_year_floor set birth_year = birth_year - 1 where user_id = '{teen.id}'")
    assert _db_scalar(f"select private.is_minor_sender('{teen.id}')") == "f"
    ok(say(teen, conv, "Uz je mi 18"), 201)


def test_a_row_keeps_its_id_and_key():
    """Reports, hiding and moderation all find a row by its id, so a client
    may never move a row to another id (or another key on the tables keyed
    by two columns): that would take a reported row out of moderation."""
    e, w = employer(), worker()
    job = new_job(e)
    app = ok(apply(w, job), 201)[0]
    conv = _conversation(w, e, job)
    msg = ok(post("messages", {"conversation_id": conv["id"], "body": "Dobry den"}, w), 201)[0]
    p = ok(post("posts", {"body": "Hledam brigadu"}, w), 201)[0]
    c = ok(post("post_comments", {"post_id": p["id"], "body": "Ozvi se"}, e), 201)[0]
    ok(post("post_likes", {"post_id": p["id"]}, e), 201)
    ok(post("saved_jobs", {"job_id": job["id"]}, w), 201)
    ok(post("blocked_users", {"blocked_id": e.id}, w), 201)
    other_job, other_post, third = new_job(e), ok(post("posts", {"body": "Jiny"}, w), 201)[0], worker()

    for table, owner, row_id in (("jobs", e, job["id"]), ("applications", w, app["id"]),
                                 ("conversations", w, conv["id"]), ("messages", w, msg["id"]),
                                 ("posts", w, p["id"]), ("post_comments", e, c["id"])):
        fresh = str(uuid.uuid4())
        assert denied(patch(table, {"id": fresh}, owner, params={"id": f"eq.{row_id}"})), table
        assert ok(get(table, owner, params={"id": f"eq.{row_id}"})) != [], table
        assert ok(get(table, owner, params={"id": f"eq.{fresh}"})) == [], table

    assert denied(patch("post_likes", {"post_id": other_post["id"]}, e, params={"post_id": f"eq.{p['id']}"}))
    assert denied(patch("saved_jobs", {"job_id": other_job["id"]}, w, params={"job_id": f"eq.{job['id']}"}))
    assert denied(patch("blocked_users", {"blocked_id": third.id}, w, params={"blocked_id": f"eq.{e.id}"}))
    assert ok(get("blocked_users", w)) [0]["blocked_id"] == e.id
    assert denied(patch("private_details", {"user_id": third.id}, w, params={"user_id": f"eq.{w.id}"}))
    for n in notifications(e)[:1]:
        assert denied(patch("notifications", {"id": str(uuid.uuid4())}, e, params={"id": f"eq.{n['id']}"}))
    # Ordinary edits still work.
    assert ok(patch("posts", {"body": "Hledam brigadu v Praze"}, w, params={"id": f"eq.{p['id']}"}))[0]["id"] == p["id"]


def _as_old_schema(sql):
    """Write rows the way production held them before the safety rules
    (20261211000000): with this session's triggers off."""
    _db_scalar(f"set session_replication_role = replica; {sql}")


@pytest.fixture
def safety_rules_catch_up_alone():
    """private.safety_rules_catch_up() goes over every account, which takes
    a while on a stack that is never reset. When another run of the test
    below starts it after this run's "lifted" account has its three reports
    but before its lifted row is in, it restricts that account again once
    it gets to it (or "rogue" before this run has checked that nothing caught
    up yet). So one run at a time."""
    with _db_lock("gigvanta tests: safety rules catch-up", shared=False):
        yield


def test_the_safety_rules_catch_up_on_what_was_there_before_them(safety_rules_catch_up_alone):
    # An account three people reported before the rule existed.
    rogue, kid = employer("Rogue Employer"), worker(15)
    job = new_job(rogue)
    ok(apply(kid, job), 201)
    conv = ok(start_chat(rogue, kid, job), 201)[0]
    reporters = [worker(16), worker(17), worker(30)]
    for r in reporters:
        _as_old_schema("insert into public.reports (reporter_id, target_kind, target_id, reason) "
                       f"values ('{r.id}', 'user', '{rogue.id}', 'old report')")
    # One whose limit a moderator already lifted keeps it lifted.
    lifted = employer("Lifted Employer")
    for r in reporters:
        _as_old_schema("insert into public.reports (reporter_id, target_kind, target_id, reason) "
                       f"values ('{r.id}', 'user', '{lifted.id}', 'old report')")
    _db_scalar("insert into private.account_restrictions (user_id, reason, lifted_at, note) "
               f"values ('{lifted.id}', 'moderator', now(), 'reviewed')")
    # A block made before blocks closed applications.
    boss, applicant = employer("Old Blocker"), worker(16)
    old_job = new_job(boss)
    app = ok(apply(applicant, old_job), 201)[0]
    _as_old_schema(f"insert into public.blocked_users (blocker_id, blocked_id) values ('{boss.id}', '{applicant.id}')")
    assert ok(say(rogue, conv), 201)       # nothing caught up yet

    _db_scalar("select private.safety_rules_catch_up()")

    r = say(rogue, conv)
    assert r.status_code == 403 and hint(r) == "restricted", r.text
    assert [n["title"] for n in notifications(rogue) if n["kind"] == "account_restricted"] == ["Messaging limited"]
    assert _db_scalar(f"select private.is_restricted('{lifted.id}')") == "f"
    got = _db_scalar(f"select status from public.applications where id = '{app['id']}'")
    assert got == "rejected", got
    # The applicant isn't told "Application rejected" for a block they didn't see.
    assert [n for n in notifications(applicant) if n["kind"] == "application_status"] == []
    # Running it again changes nothing.
    _db_scalar("select private.safety_rules_catch_up()")
    assert len([n for n in notifications(rogue) if n["kind"] == "account_restricted"]) == 1


# ----------------------------------------------------------------------------
# Cloudflare Turnstile (off by default; `CAPTCHA=1 stack.sh reset` turns it on)
# ----------------------------------------------------------------------------

# Cloudflare's test token: the always-pass test secret accepts it.
TURNSTILE_TEST_TOKEN = "XXXX.DUMMY.TOKEN.XXXX"


def _captcha_switched_on():
    """CAPTCHA=1 in this shell, or the running Auth container was started with it."""
    if os.environ.get("CAPTCHA") == "1":
        return True
    out = subprocess.run(["docker", "inspect", "-f", "{{range .Config.Env}}{{println .}}{{end}}", AUTH_CONTAINER],
                         capture_output=True, text=True).stdout
    return "GOTRUE_SECURITY_CAPTCHA_ENABLED=true" in out.splitlines()


def _cloudflare_reachable_from_auth():
    """GoTrue checks each token with challenges.cloudflare.com; can its container get there?"""
    probe = subprocess.run(
        ["docker", "exec", AUTH_CONTAINER, "wget", "-q", "-O", "/dev/null", "-T", "10",
         "https://challenges.cloudflare.com/turnstile/v0/siteverify"], capture_output=True, text=True)
    # Any HTTP answer (siteverify refuses a GET with 405) means the host is reachable.
    reachable = probe.returncode == 0 or "server returned error" in probe.stderr
    lines = [l for l in probe.stderr.strip().splitlines() if l.strip()]
    return reachable, lines[-1] if lines else f"exit {probe.returncode}"


@pytest.mark.skipif(not _captcha_switched_on(),
                    reason="bot check is off; run `CAPTCHA=1 supabase/dev/stack.sh reset` then "
                           "`CAPTCHA=1 pytest -k turnstile`")
def test_turnstile_is_required_when_switched_on():
    email = f"t-{uuid.uuid4().hex[:12]}@example.com"
    body = {"email": email, "password": PASSWORD,
            "data": {"full_name": "Bot Check", "role": "employer", "birth_year": YEAR - 31}}

    # Without a token every guarded call is refused. GoTrue (v2.164) answers a
    # missing token with a 500 "captcha verification process failed" and a
    # refused one with 400 captcha_failed; the app treats both as "do the check"
    # (SupabaseClient::needsHumanCheck).
    def asks_for_the_check(r):
        j = r.json()
        return ((r.status_code == 400 and j.get("error_code") == "captcha_failed")
                or (r.status_code == 500 and j.get("msg") == "captcha verification process failed"))

    r = S.post(f"{URL}/auth/v1/signup", headers=_headers(prefer=None), json=body)
    assert asks_for_the_check(r), r.text
    r = S.post(f"{URL}/auth/v1/token?grant_type=password", headers=_headers(prefer=None),
               json={"email": email, "password": PASSWORD})
    assert asks_for_the_check(r), r.text
    r = S.post(f"{URL}/auth/v1/recover", headers=_headers(prefer=None), json={"email": email})
    assert asks_for_the_check(r), r.text
    assert _db_scalar(f"select count(*) from auth.users where email = '{email}'") == "0"

    reachable, why = _cloudflare_reachable_from_auth()
    if not reachable:
        pytest.skip(f"Auth's container can't reach challenges.cloudflare.com to check a token ({why})")

    # With Cloudflare's always-pass test token, the same calls go through.
    meta = {"gotrue_meta_security": {"captcha_token": TURNSTILE_TEST_TOKEN}}
    r = S.post(f"{URL}/auth/v1/signup", headers=_headers(prefer=None), json={**body, **meta})
    assert r.status_code == 200 and r.json().get("access_token"), r.text
    r = S.post(f"{URL}/auth/v1/token?grant_type=password", headers=_headers(prefer=None),
               json={"email": email, "password": PASSWORD, **meta})
    assert r.status_code == 200 and r.json().get("access_token"), r.text
    # Refreshing a session is never asked for a check.
    r = S.post(f"{URL}/auth/v1/token?grant_type=refresh_token", headers=_headers(prefer=None),
               json={"refresh_token": r.json()["refresh_token"]})
    assert r.status_code == 200, r.text
