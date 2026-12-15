"""Employer verification: the request, the state an employer reads back, the
public badge fields and the private bucket for ID documents.

Companies are checked by their IČO; private persons upload a photo of their
ID and a selfie, which only Gigvanta's moderators can open once sent.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import os
import re
import uuid

import pytest

from test_backend import (worker, employer, signup, new_job, get, post, patch, ok, rpc, YEAR, URL, ANON,
                          SERVICE, S, _svc, _db_scalar, _db_lock)
from test_moderators import make_moderator
from test_admins import make_admin

DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

BUCKET = "id-documents"
JPEG = b"\xff\xd8\xff\xe0" + b"\x00" * 64
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 64
PDF = b"%PDF-1.4\n" + b"\x00" * 64
GOOD_ICO = "25596641"
BAD_ICO = "25596642"


# ----------------------------------------------------------------------------
# helpers
# ----------------------------------------------------------------------------

def _user_headers(user):
    return {"apikey": ANON, "Authorization": f"Bearer {user.token}"}


def _service_headers():
    return {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}"}


# A file goes up as <slot>-<32 hex digits>.<ext>, a name never used again. The
# tests name files by slot and type ("document.jpg"); these helpers pick a new
# stored name on upload and find the stored name again for the rest.
SHORT_NAME = re.compile(r"^(document|document-back|selfie)\.(jpg|png|pdf)$")
STORED_NAME = re.compile(r"/(document|document-back|selfie)-[0-9a-f]{32}\.(jpg|png|pdf)$")


def stored_name(name):
    """A new stored name for "document.jpg" ("document-<hex>.jpg"); any other name as it is."""
    m = SHORT_NAME.match(name)
    return f"{m[1]}-{uuid.uuid4().hex}.{m[2]}" if m else name


def short(path):
    """ "<uid>/document-<hex>.jpg" -> "<uid>/document.jpg"; any other path as it is."""
    return STORED_NAME.sub(lambda m: f"/{m[1]}.{m[2]}", path)


def stored_objects(prefix):
    """The stored paths under `prefix` ("<uid>/"), listed with the service key."""
    folder = prefix.rstrip("/")
    r = S.post(f"{URL}/storage/v1/object/list/{BUCKET}",
               headers={**_service_headers(), "Content-Type": "application/json"},
               json={"prefix": folder, "limit": 100, "offset": 0})
    assert r.status_code == 200, r.text
    return sorted(f"{folder}/{o['name']}" for o in r.json() if o.get("id"))


def objects(prefix):
    """The paths under `prefix`, each file named by its slot and type ("<uid>/document.jpg")."""
    return sorted(short(p) for p in stored_objects(prefix))


def stored_path(path):
    """The stored path of "<uid>/document.jpg" (the newest such file), or `path` when there is none."""
    folder = path.split("/", 1)[0]
    found = [p for p in stored_objects(folder) if short(p) == path and p != path]
    if not found:
        return path
    return _db_scalar("select name from storage.objects where bucket_id = 'id-documents' and name in ("
                      + ", ".join(f"'{p}'" for p in found) + ") order by created_at desc limit 1")


def upload(user, name, data=JPEG, mime="image/jpeg", folder=None):
    """Uploads `name` (for example "document.jpg", stored under a new name) into a folder, the user's own by default."""
    path = f"{folder or user.id}/{stored_name(name)}"
    return S.post(f"{URL}/storage/v1/object/{BUCKET}/{path}",
                  headers={**_user_headers(user), "Content-Type": mime}, data=data)


def remove(user, name, folder=None):
    path = stored_path(f"{folder or user.id}/{name}")
    return S.delete(f"{URL}/storage/v1/object/{BUCKET}/{path}", headers=_user_headers(user))


def sign(user, path, expires=60):
    return S.post(f"{URL}/storage/v1/object/sign/{BUCKET}/{stored_path(path)}",
                  headers={**_user_headers(user), "Content-Type": "application/json"}, json={"expiresIn": expires})


def remove_as_service(path):
    r = S.delete(f"{URL}/storage/v1/object/{BUCKET}/{stored_path(path)}", headers=_service_headers())
    assert r.status_code == 200, r.text


def request(user, kind="company", **fields):
    body = {"p_kind": kind}
    body.update({f"p_{k}": v for k, v in fields.items()})
    return rpc("request_verification", body, user)


def company_request(user, name="Firma Test s.r.o.", ico=GOOD_ICO, **fields):
    """A company's request, with an address on its own domain unless `business_email` says otherwise
    (writing there is the only way to confirm the link: 20261229000400_listing_support_checks.sql)."""
    fields.setdefault("business_email", "jana@firmatest.cz")
    return request(user, "company", company_name=name, ico=ico, **fields)


def hint(r, code=403):
    assert r.status_code == code, r.text
    return r.json()["hint"]


def my_row(user, select="user_id,kind,state,company_name,ico,legal_name,name_changed_from,reject_reason,"
                        "rejected_by,requested_at,documents_deleted_at"):
    rows = ok(get("employer_verifications", user, params={"select": select}))
    assert len(rows) <= 1
    return rows[0] if rows else None


def badge(user):
    return ok(_svc("GET", "profiles", params={"id": f"eq.{user.id}",
                                             "select": "verification,verified_company_name"}))[0]


def person(name="Jana Testová"):
    return signup(name, "employer", 30)


def person_with_documents(name="Jana Testová"):
    p = person(name)
    assert upload(p, "document.jpg").status_code == 200
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    return p


def force_verified(user, kind, company_name=None, legal_name=None):
    """Sets the approved state directly, without a moderator (and deletes the files)."""
    name = "null" if company_name is None else f"'{company_name}'"
    legal = "null" if legal_name is None else f"'{legal_name}'"
    _db_scalar(
        "select set_config('gigvanta.verification_write', 'on', true);"
        f"update public.employer_verifications set state = 'verified', decided_at = now(),"
        f" adult_confirmed = {'true' if kind == 'person' else 'false'},"
        f" legal_name = coalesce({legal}, legal_name) where user_id = '{user.id}';"
        f"update public.profiles set verification = '{kind}', verified_company_name = {name}"
        f" where id = '{user.id}';")
    for path in objects(f"{user.id}/"):
        remove_as_service(path)


# Accounts these tests sign up (test_backend.signup_raw). The website's tests,
# the app's online tests and anyone trying the stack by hand use others.
SERVER_TEST_ACCOUNTS = r"select id from auth.users where email ~ '^t-[0-9a-f]{12}@example\.com$'"


@pytest.fixture(scope="module", autouse=True)
def no_requests_left_from_earlier_runs():
    """Expires the requests earlier runs of these tests left pending, as the
    30-day clean-up (private.verification_housekeeping) would: the request is
    closed, any badge goes and the account is told.

    The moderator queue (mod_verification_queue) lists the 200 oldest pending
    requests. Each run of the server tests leaves about 50 behind. On a stack
    that isn't reset between runs, a fresh request falls off the end of the
    queue by the fourth run and the tests that look for it there fail. Only
    these tests' own accounts are touched, and only requests nobody has
    changed for ten minutes (any write, a backdating one too, moves
    updated_at), so a run going on at the same time keeps the requests its
    tests work with."""
    _db_scalar(f"""
        do $$
        declare
          v_user uuid;
        begin
          perform set_config('gigvanta.verification_write', 'on', true);
          for v_user in
            update public.employer_verifications v
               set state = 'rejected', rejected_by = 'expired', reject_reason = null, adult_confirmed = false,
                   decided_at = now(), decided_by = null, documents_deleted_at = null
             where v.state = 'pending' and v.updated_at < now() - interval '10 minutes'
               and v.user_id in ({SERVER_TEST_ACCOUNTS})
            returning v.user_id
          loop
            perform private.clear_verification_badge(v_user);
            perform private.notify(v_user, 'verification', 'Verification request expired',
                                   'Nobody reviewed your request, so it was closed. You can ask again.',
                                   null::uuid, null::uuid);
          end loop;
        end
        $$;""")


@pytest.fixture
def runs_the_clean_up():
    """Marks a test that runs the clean-up for every account's ID files (the
    script, the database job or its housekeeping), changes the Vault secrets
    that job reads, or counts every account's overdue files."""


@pytest.fixture(autouse=True)
def id_documents_lock(request):
    """Keeps the bucket-wide clean-up of one test run away from the tests of
    another run on the same stack.

    The clean-up deletes every file that is due, any account's, and the Vault
    secrets are one pair for the whole database. A test that runs it (marked
    with runs_the_clean_up) takes this lock alone; every other test here takes
    it shared. Without it, a run deletes the files a parallel run's test has
    just had decided and checks, or drops the secrets that test has just
    created, and that test fails."""
    with _db_lock("gigvanta tests: id-document clean-up", shared="runs_the_clean_up" not in request.fixturenames):
        yield


def set_full_name(user, full_name, **extra):
    row = ok(get("private_details", user))[0]
    row.update(full_name=full_name, **extra)
    for k in ("created_at", "updated_at"):
        row.pop(k, None)
    return ok(patch("private_details", row, user, params={"user_id": f"eq.{user.id}"}))


# ----------------------------------------------------------------------------
# the request
# ----------------------------------------------------------------------------

def test_company_request_goes_pending_and_bad_ico_is_refused():
    e = employer()
    assert hint(company_request(e, ico=BAD_ICO)) == "bad_ico"
    assert hint(company_request(e, name="  ")) == "bad_ico"
    assert hint(company_request(e, ico="1234567")) == "bad_ico"
    assert my_row(e) is None

    assert ok(company_request(e, ico="255 966 41")) == "pending"
    row = my_row(e)
    assert row["state"] == "pending" and row["kind"] == "company"
    assert row["company_name"] == "Firma Test s.r.o." and row["ico"] == GOOD_ICO
    assert row["requested_at"]
    assert ok(get("employer_verifications", employer(), params={"select": "user_id,state"})) == []
    assert ok(get("employer_verifications", worker(), params={"select": "user_id,state"})) == []


@pytest.mark.parametrize("how", ["employer_blocks", "moderator_reports"])
def test_a_moderator_too_close_to_the_person_neither_reads_nor_decides_their_verification(how):
    """private.mod_conflict: someone who blocked or reported the moderator, whom the moderator
    reported, or who deals with them, isn't in their verification queue, and the decision and the ID
    photos refuse (own_case); another moderator and an admin see the request."""
    e = employer()
    m = make_moderator(worker(age=30))
    if how == "employer_blocks":
        ok(post("blocked_users", {"blocked_id": m.id}, e), 201)
    else:
        ok(post("reports", {"target_kind": "user", "target_id": e.id, "reason": "harassment"}, m), 201)
    assert ok(company_request(e)) == "pending"
    other = make_moderator(worker(age=30))
    assert e.id not in rpc("mod_verification_queue", {}, m).text
    assert e.id in rpc("mod_verification_queue", {}, other).text
    r = rpc("mod_decide_verification", {"p_user": e.id, "p_decision": "reject", "p_reason": "Nelze overit."}, m)
    assert hint(r) == "own_case"
    assert hint(rpc("mod_open_document", {"p_user": e.id}, m)) == "own_case"
    assert my_row(e)["state"] == "pending"
    # Another moderator's rejection, whose reason may say where the person lives, stays out of
    # this moderator's log (20261229000200_support.sql, public.mod_log); an admin's has it.
    reason = f"ICO patri jine firme; pani Kralova bydli na adrese Manesova 12 podle ARES ({uuid.uuid4().hex[:8]})."
    r = rpc("mod_decide_verification", {"p_user": e.id, "p_decision": "reject", "p_reason": reason}, other)
    assert r.status_code == 200, r.text
    log = ok(rpc("mod_log", {"p_limit": 200}, m))
    assert not [x for x in log if x["target_id"] == e.id] and reason not in json.dumps(log, ensure_ascii=False)
    a = make_admin(worker(age=30))
    rows = [x for x in ok(rpc("mod_log", {"p_limit": 200}, a)) if x["target_id"] == e.id]
    assert [(x["action"], x["note"]) for x in rows] == [("verification", reason)]


def test_worker_cannot_request():
    w = worker()
    assert hint(company_request(w)) == "not_employer"
    assert hint(request(w, "person")) == "not_employer"


def test_person_needs_both_documents():
    p = person()
    assert hint(request(p, "person", legal_name="Jana Testová")) == "documents_missing"
    assert upload(p, "document.jpg").status_code == 200
    assert hint(request(p, "person", legal_name="Jana Testová")) == "documents_missing"
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    assert ok(request(p, "person", legal_name="Jana Testová")) == "pending"
    row = my_row(p)
    assert row["kind"] == "person" and row["legal_name"] == "Jana Testová" and row["company_name"] is None


def test_person_without_a_legal_name_uses_the_account_name():
    p = person_with_documents("Eva Malá")
    assert ok(request(p, "person")) == "pending"
    assert my_row(p)["legal_name"] == "Eva Malá"


def test_person_under_18_is_refused():
    # Sign-up asks employers for 18 or over; an operator's correction can still say 16.
    young = signup("Mlady Podnikatel", "employer", 30)
    ok(_svc("PATCH", "private_details", {"birth_year": YEAR - 17}, params={"user_id": f"eq.{young.id}"}))
    assert hint(request(young, "person", legal_name="Mlady Podnikatel")) == "under_18"
    # A company account isn't checked for age here; a moderator checks the company.
    assert ok(company_request(young)) == "pending"


def test_an_unknown_kind_is_refused():
    r = request(employer(), "robot")
    assert r.status_code == 400, r.text


def test_website_must_be_http():
    e = employer()
    r = company_request(e, website="javascript:alert(1)")
    assert r.status_code == 400, r.text
    assert r.json()["code"] == "23514"
    assert my_row(e) is None
    assert ok(company_request(e, website="https://firma.cz", business_email="info@firma.cz")) == "pending"
    row = my_row(e, "website,business_email")
    assert row == {"website": "https://firma.cz", "business_email": "info@firma.cz"}


def test_request_rate_limited():
    e = employer()
    for name in ("Firma A s.r.o.", "Firma B s.r.o.", "Firma C s.r.o."):
        assert ok(company_request(e, name=name)) == "pending"
    r = company_request(e, name="Firma D s.r.o.")
    assert hint(r, 429) == "rate_limit"
    assert my_row(e)["company_name"] == "Firma C s.r.o."


def test_same_details_again_is_a_no_op():
    e = employer()
    for _ in range(5):
        assert ok(company_request(e)) == "pending"
    first = my_row(e)["requested_at"]
    assert ok(company_request(e, ico="2559 6641")) == "pending"
    assert my_row(e)["requested_at"] == first
    # Only the first one counted: two more distinct requests still fit.
    assert ok(company_request(e, name="Firma B s.r.o.")) == "pending"
    assert ok(company_request(e, name="Firma C s.r.o.")) == "pending"
    assert hint(company_request(e, name="Firma D s.r.o."), 429) == "rate_limit"


def test_a_new_request_after_a_rejection_clears_the_reason():
    e = employer()
    assert ok(company_request(e)) == "pending"
    _db_scalar("update public.employer_verifications set state = 'rejected', decided_at = now(),"
               f" rejected_by = 'moderator', reject_reason = 'Spatne ICO' where user_id = '{e.id}'")
    assert ok(company_request(e)) == "pending"
    row = my_row(e)
    assert row["state"] == "pending" and row["reject_reason"] is None and row["rejected_by"] is None


def test_changing_verified_company_details_takes_the_badge_away():
    e = employer()
    assert ok(company_request(e)) == "pending"
    force_verified(e, "company", "Firma Test s.r.o.")
    assert badge(e) == {"verification": "company", "verified_company_name": "Firma Test s.r.o."}
    # The same details again change nothing.
    assert ok(company_request(e)) == "verified"
    assert badge(e)["verification"] == "company"
    # A new IČO is checked again, without the badge meanwhile.
    assert ok(company_request(e, ico="00006947")) == "pending"
    assert badge(e) == {"verification": None, "verified_company_name": None}
    assert my_row(e)["state"] == "pending"


# ----------------------------------------------------------------------------
# what the employer can read
# ----------------------------------------------------------------------------

def test_verification_row_hides_the_moderator():
    e = employer()
    assert ok(company_request(e)) == "pending"
    r = get("employer_verifications", e, params={"select": "decided_by"})
    assert r.status_code == 403 and r.json()["code"] == "42501", r.text
    r = get("employer_verifications", e, params={"select": "*"})
    assert r.status_code == 403 and r.json()["code"] == "42501", r.text
    assert ok(get("employer_verifications", e, params={"select": "user_id,state"})) == [
        {"user_id": e.id, "state": "pending"}]
    r = get("employer_verifications", params={"select": "user_id,state"})
    assert r.status_code in (401, 403), r.text


def test_clients_cannot_write_the_verification_row():
    e = employer()
    assert ok(company_request(e)) == "pending"
    r = patch("employer_verifications", {"state": "verified"}, e, params={"user_id": f"eq.{e.id}"})
    assert r.status_code in (401, 403), r.text
    r = post("employer_verifications", {"user_id": employer().id, "kind": "company", "state": "verified"}, e)
    assert r.status_code in (401, 403), r.text
    r = S.delete(f"{URL}/rest/v1/employer_verifications", headers=_user_headers(e),
                 params={"user_id": f"eq.{e.id}"})
    assert r.status_code in (401, 403), r.text
    assert my_row(e)["state"] == "pending"


# ----------------------------------------------------------------------------
# the badge fields
# ----------------------------------------------------------------------------

def test_clients_cannot_set_badge_fields():
    e = employer()
    r = patch("profiles", {"verification": "company", "verified_company_name": "X"}, e,
              params={"id": f"eq.{e.id}"})
    assert r.status_code < 300, r.text
    assert badge(e) == {"verification": None, "verified_company_name": None}
    # An upsert takes the insert path first.
    r = post("profiles", {"id": e.id, "role": "employer", "verification": "person"}, e,
             prefer="return=representation,resolution=merge-duplicates")
    assert r.status_code < 300, r.text
    assert badge(e) == {"verification": None, "verified_company_name": None}
    # Nor take one away: a full-row save from an app keeps the badge.
    force_verified(e, "company", "Firma Test s.r.o.")
    prof = ok(get("profiles", e, params={"id": f"eq.{e.id}"}))[0]
    prof.update(verification=None, verified_company_name=None, bio="Nove bio")
    ok(patch("profiles", prof, e, params={"id": f"eq.{e.id}"}))
    assert badge(e) == {"verification": "company", "verified_company_name": "Firma Test s.r.o."}


OLD_PUBLIC_JOBS = ["id", "employer_id", "employer_name", "employer_avatar_color", "employer_rating",
                   "employer_review_count", "title", "description", "category", "location", "payment_type",
                   "payment", "duration", "remote", "skills", "min_age", "created_at", "updated_at",
                   "duration_kind", "experience_level"]


def test_public_jobs_keeps_its_columns_and_adds_two_after_them():
    # Later columns (the schedule) come after these two.
    new_job(employer(), title="Sloupce v poradi")
    rows = ok(get("public_jobs", params={"limit": 1}))
    keys = OLD_PUBLIC_JOBS + ["employer_verification", "employer_company_name"]
    assert list(rows[0].keys())[:len(keys)] == keys


def test_public_jobs_shows_the_badge():
    e = employer()
    job = new_job(e, title="Overena firma")
    assert ok(company_request(e)) == "pending"
    row = ok(get("public_jobs", params={"id": f"eq.{job['id']}"}))[0]
    assert row["employer_verification"] is None and row["employer_company_name"] is None
    force_verified(e, "company", "Firma Test s.r.o.")
    for reader in (None, worker()):
        row = ok(get("public_jobs", reader, params={"id": f"eq.{job['id']}"}))[0]
        assert row["employer_verification"] == "company"
        assert row["employer_company_name"] == "Firma Test s.r.o."


def test_anon_can_read_badge_fields_on_public_profiles():
    r = get("profiles", params={"select": "id,verification,verified_company_name", "limit": 5})
    assert r.status_code == 200, r.text


# ----------------------------------------------------------------------------
# the private bucket
# ----------------------------------------------------------------------------

def test_the_bucket_is_private_with_a_size_and_type_limit():
    r = S.get(f"{URL}/storage/v1/bucket/{BUCKET}", headers=_service_headers())
    assert r.status_code == 200, r.text
    b = r.json()
    assert b["public"] is False
    assert b["file_size_limit"] == 8388608
    assert sorted(b["allowed_mime_types"]) == ["application/pdf", "image/jpeg", "image/png"]


def test_uploads_are_limited_to_own_folder_type_and_count():
    p, other = person(), person()
    assert upload(p, "document.jpg", folder=other.id).status_code in (400, 403)
    assert upload(p, "document.gif", b"GIF89a", "image/gif").status_code in (400, 403, 415)
    assert upload(p, "photo.jpg").status_code in (400, 403)
    assert upload(p, "document.pdf", b"hello", "text/plain").status_code in (400, 403, 415)
    assert upload(p, "document.jpg", b"\xff\xd8\xff" + b"\x00" * (9 * 1024 * 1024)).status_code in (400, 413)
    assert objects(f"{p.id}/") == [] and objects(f"{other.id}/") == []

    assert upload(p, "document.jpg").status_code == 200
    assert upload(p, "document-back.pdf", PDF, "application/pdf").status_code == 200
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    assert upload(p, "document.png", PNG, "image/png").status_code in (400, 403)
    assert len(objects(f"{p.id}/")) == 3

    # Workers have nothing to verify.
    w = worker()
    assert upload(w, "document.jpg").status_code in (400, 403)

    # Once sent, the folder is closed until a moderator decides.
    e = employer()
    assert ok(company_request(e)) == "pending"
    assert upload(e, "document.jpg").status_code in (400, 403)
    assert objects(f"{e.id}/") == []


def test_uploads_are_rate_limited():
    p = person()
    for _ in range(5):
        assert upload(p, "document.jpg").status_code == 200
        assert remove(p, "document.jpg").status_code == 200
    for _ in range(5):
        assert upload(p, "selfie.jpg").status_code == 200
        assert remove(p, "selfie.jpg").status_code == 200
    assert upload(p, "document.jpg").status_code in (400, 403, 429)
    assert objects(f"{p.id}/") == []


def test_uploader_and_other_users_cannot_read_documents():
    p = person_with_documents()
    path = stored_path(f"{p.id}/document.jpg")
    # Before sending, the uploader can read back their own file.
    r = sign(p, path)
    assert r.status_code == 200, r.text
    assert ok(request(p, "person", legal_name="Jana Testová")) == "pending"

    for reader in (p, employer(), worker()):
        r = sign(reader, path)
        assert r.status_code in (400, 403, 404), r.text
        r = S.get(f"{URL}/storage/v1/object/authenticated/{BUCKET}/{path}", headers=_user_headers(reader))
        assert r.status_code in (400, 403, 404), r.text
    r = S.get(f"{URL}/storage/v1/object/public/{BUCKET}/{path}", headers={"apikey": ANON})
    assert r.status_code in (400, 403, 404), r.text

    m = make_moderator(worker(age=30))
    assert ok(rpc("mod_open_document", {"p_user": p.id}, m)) is None
    r = sign(m, path)
    assert r.status_code == 200, r.text
    signed = r.json()["signedURL"]
    r = S.get(f"{URL}/storage/v1{signed}", headers={"apikey": ANON})
    assert r.status_code == 200 and r.content == JPEG
    # A moderator can't write into someone's folder.
    assert upload(m, "document-back.jpg", folder=p.id).status_code in (400, 403)


def test_uploader_can_replace_and_remove_before_sending():
    p = person_with_documents()
    assert remove(p, "document.jpg").status_code == 200
    assert objects(f"{p.id}/") == [f"{p.id}/selfie.png"]
    assert upload(p, "document.jpg").status_code == 200
    # No upsert: the same slot can't be overwritten without removing it first.
    r = S.post(f"{URL}/storage/v1/object/{BUCKET}/{stored_path(f'{p.id}/document.jpg')}",
               headers={**_user_headers(p), "Content-Type": "image/jpeg", "x-upsert": "true"}, data=JPEG)
    assert r.status_code in (400, 403, 409), r.text

    assert ok(request(p, "person", legal_name="Jana Testová")) == "pending"
    r = remove(p, "document.jpg")
    assert r.status_code in (400, 403, 404), r.text
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]

    # Another employer can't remove them either; a moderator who has looked can.
    assert remove(employer(), "selfie.png", folder=p.id).status_code in (400, 403, 404)
    m = make_moderator(worker(age=30))
    assert ok(rpc("mod_open_document", {"p_user": p.id}, m)) is None
    assert remove(m, "selfie.png", folder=p.id).status_code == 200
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg"]


def test_uploader_can_list_their_own_folder_while_it_is_open():
    p = person_with_documents()
    r = S.post(f"{URL}/storage/v1/object/list/{BUCKET}",
               headers={**_user_headers(p), "Content-Type": "application/json"}, json={"prefix": p.id})
    assert sorted(short(f"/{o['name']}")[1:] for o in ok(r)) == ["document.jpg", "selfie.png"]
    other = employer()
    r = S.post(f"{URL}/storage/v1/object/list/{BUCKET}",
               headers={**_user_headers(other), "Content-Type": "application/json"}, json={"prefix": p.id})
    assert ok(r) == []


# ----------------------------------------------------------------------------
# a verified person who changes their name
# ----------------------------------------------------------------------------

def verified_person(name="Jana Testová"):
    p = person_with_documents(name)
    assert ok(request(p, "person", legal_name=name)) == "pending"
    force_verified(p, "person", legal_name=name)
    assert badge(p)["verification"] == "person"
    assert objects(f"{p.id}/") == []
    return p


def test_verified_person_renaming_goes_back_to_pending():
    p = verified_person()
    set_full_name(p, "Jiné Jméno")
    row = my_row(p)
    assert row["state"] == "pending"
    assert row["name_changed_from"] == "Jana Testová"
    assert row["documents_deleted_at"] is None
    assert badge(p) == {"verification": None, "verified_company_name": None}
    # New documents can go up while the rename is checked.
    assert upload(p, "document.jpg").status_code == 200
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    # Sending again keeps the note that the name changed, and the folder stays open.
    assert ok(request(p, "person", legal_name="Jiné Jméno")) == "pending"
    row = my_row(p)
    assert row["name_changed_from"] == "Jana Testová" and row["legal_name"] == "Jiné Jméno"
    assert remove(p, "selfie.png").status_code == 200


def test_rename_only_counts_when_the_name_changes():
    p = verified_person()
    set_full_name(p, "Jana Testová", phone="+420 777 123 456")
    assert my_row(p)["state"] == "verified"
    set_full_name(p, "jana  testová ")
    assert my_row(p)["state"] == "verified"
    assert badge(p)["verification"] == "person"
    # A verified company's people may rename freely: the badge names the company.
    e = employer()
    assert ok(company_request(e)) == "pending"
    force_verified(e, "company", "Firma Test s.r.o.")
    set_full_name(e, "Úplně Jiný")
    assert my_row(e)["state"] == "verified"


# ----------------------------------------------------------------------------
# privileges
# ----------------------------------------------------------------------------

def test_request_refuses_anon():
    r = S.post(f"{URL}/rest/v1/rpc/request_verification",
               headers={"apikey": ANON, "Content-Type": "application/json"}, json={"p_kind": "company"})
    assert r.status_code in (401, 403), r.text


@pytest.mark.parametrize("fn", ["can_upload_id", "id_folder_open", "norm_name", "ico_valid"])
def test_private_helpers_are_not_served(fn):
    r = rpc(fn, {}, employer())
    assert r.status_code == 404, r.text


def test_function_privileges():
    def can(role, fn):
        return _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')")

    f = "public.request_verification(text, text, text, text, text, text)"
    assert (can("anon", f), can("authenticated", f)) == ("f", "t")
    for f in ("private.can_upload_id(uuid)", "private.id_folder_open(uuid)"):
        assert (can("anon", f), can("authenticated", f)) == ("f", "t"), f
    for f in ("private.norm_name(text)", "private.ico_valid(text)"):
        assert (can("anon", f), can("authenticated", f)) == ("f", "f"), f
    triggers = _db_scalar(
        "select string_agg(p.oid::regprocedure::text, ',') from pg_trigger t join pg_proc p on p.oid = t.tgfoid"
        " where t.tgname in ('profiles_keep_verification', 'private_details_name_recheck',"
        " 'id_documents_count_upload')")
    assert triggers.count("(") == 3, triggers
    for f in triggers.split(","):
        assert (can("anon", f), can("authenticated", f)) == ("f", "f"), f
    for f in ("public.request_verification(text, text, text, text, text, text)",
              "private.can_upload_id(uuid)", "private.id_folder_open(uuid)"):
        conf = _db_scalar(f"select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                          f"from pg_proc where oid = '{f}'::regprocedure")
        assert conf == 'true search_path=""', (f, conf)
    assert _db_scalar("select relrowsecurity from pg_class where oid = 'public.employer_verifications'::regclass") == "t"


def test_norm_name():
    assert _db_scalar("select private.norm_name('  Jana   Testová ')") == "jana testová"
    assert _db_scalar("select private.norm_name('Jana Testova') = private.norm_name('Jana Testová')") == "f"


# ----------------------------------------------------------------------------
# moderators decide; the documents go afterwards
# ----------------------------------------------------------------------------

import json
import os
import subprocess
import time

from test_backend import PASSWORD, notifications

HERE = os.path.dirname(os.path.abspath(__file__))
PURGE_SCRIPT = os.path.join(HERE, "..", "tools", "purge_id_documents.py")
SECRET_NAMES = ("gigvanta_service_key", "gigvanta_storage_url")


def moderator():
    return make_moderator(worker(age=30, name="Mira Moderatorova"))


def decide(m, user, decision, reason=None, legal_name=None, adult=False, registered="Firma Test s.r.o.",
           link="business_email"):
    """A company's approval names how the link to it was confirmed and the registered name
    (20261229000400_listing_support_checks.sql); a person's ignores both."""
    return rpc("mod_decide_verification", {"p_user": user.id, "p_decision": decision, "p_reason": reason,
                                           "p_legal_name": legal_name, "p_adult_confirmed": adult,
                                           "p_registered_name": registered, "p_link": link}, m)


def open_documents(m, user):
    return rpc("mod_open_document", {"p_user": user.id}, m)


def documents_deleted(m, user):
    return rpc("mod_documents_deleted", {"p_user": user.id}, m)


def queue(m):
    return ok(rpc("mod_verification_queue", {}, m))


def queued(m, user):
    rows = [q for q in queue(m)["requests"] if q["user_id"] == user.id]
    assert len(rows) <= 1
    return rows[0] if rows else None


def log_for(m, user):
    return [r for r in ok(rpc("mod_log", {"p_limit": 200}, m)) if r["target_id"] == user.id]


def pending_person(name="Jana Testová"):
    p = person_with_documents(name)
    assert ok(request(p, "person", legal_name=name)) == "pending"
    return p


def backdate_objects(user, interval):
    _db_scalar(f"update storage.objects set created_at = created_at - interval '{interval}'"
               f" where bucket_id = 'id-documents' and name like '{user.id}/%'")


def backdate_request(user, interval):
    _db_scalar(f"update public.employer_verifications set requested_at = requested_at - interval '{interval}'"
               f" where user_id = '{user.id}'")


def to_purge():
    return [short(p) for p in ok(_svc("POST", "rpc/verification_documents_to_purge", {}))]


def run_purge_script(**env):
    full = {**os.environ, "SUPABASE_URL": URL, "SUPABASE_SERVICE_KEY": SERVICE, **env}
    return subprocess.run(["python3", PURGE_SCRIPT], capture_output=True, text=True, env=full, timeout=120)


def _db_with_notices(sql):
    """Runs SQL as postgres in the dev container; returns (stdout, stderr), notices included."""
    out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                          "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                          "-U", "postgres", "-d", "postgres", "-c", sql],
                         capture_output=True, text=True, check=True)
    return out.stdout.strip(), out.stderr


def _drop_vault_secrets():
    names = ", ".join(f"'{n}'" for n in SECRET_NAMES)
    _db_scalar(f"delete from vault.secrets where name in ({names})")


def test_moderator_approves_person_then_documents_are_deleted():
    p = pending_person()
    job = new_job(p, title="Pomoc se zahradou")
    m = moderator()
    assert [short(d) for d in queued(m, p)["documents"]] == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]

    assert ok(open_documents(m, p)) is None
    views = [r for r in log_for(m, p) if r["action"] == "view"]
    assert len(views) == 1 and views[0]["decision"] == "opened" and views[0]["target_kind"] == "verification"

    assert ok(decide(m, p, "verify", legal_name="Jana Testová", adult=True)) == "verified"
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]
    row = my_row(p, "state,legal_name,adult_confirmed,decided_at,documents_deleted_at")
    assert row["state"] == "verified" and row["adult_confirmed"] is True and row["decided_at"]
    assert row["documents_deleted_at"] is None

    assert hint(documents_deleted(m, p)) == "documents_remain"
    for path in stored_objects(f"{p.id}/"):
        assert S.delete(f"{URL}/storage/v1/object/{BUCKET}/{path}", headers=_user_headers(m)).status_code == 200
    assert ok(documents_deleted(m, p)) is None
    assert my_row(p)["documents_deleted_at"]

    row = ok(get("public_jobs", params={"id": f"eq.{job['id']}"}))[0]
    assert row["employer_verification"] == "person" and row["employer_company_name"] is None
    notes = [n for n in notifications(p) if n["kind"] == "verification"]
    assert len(notes) == 1
    assert notes[0]["title"] == "Verification approved"
    assert notes[0]["body"] == 'Your account now shows the "Verified person" badge.'
    decisions = [r for r in log_for(m, p) if r["action"] == "verification"]
    assert len(decisions) == 1 and decisions[0]["decision"] == "verify"
    assert decisions[0]["target_kind"] == "verification"
    assert queued(m, p) is None
    assert objects(f"{p.id}/") == []


def test_failed_decision_keeps_the_documents():
    p = pending_person()
    m = moderator()
    assert hint(decide(m, p, "reject")) == "reason_needed"
    assert hint(decide(m, p, "reject", reason="   ")) == "reason_needed"
    assert hint(decide(m, p, "reject", reason="x" * 501)) == "reason_needed"
    assert hint(decide(m, p, "verify", legal_name="Jana Testová")) == "reason_needed"
    assert hint(decide(m, p, "verify", adult=True)) == "reason_needed"
    assert decide(m, p, "approve").status_code == 400
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]
    assert my_row(p)["state"] == "pending"
    assert [r for r in log_for(m, p) if r["action"] == "verification"] == []
    assert [n for n in notifications(p) if n["kind"] == "verification"] == []


def test_person_name_must_match_the_account():
    p = pending_person()
    m = moderator()
    assert hint(decide(m, p, "verify", legal_name="Jiná Osoba", adult=True)) == "name_mismatch"
    assert my_row(p)["state"] == "pending"
    assert ok(decide(m, p, "verify", legal_name="jana  testová", adult=True)) == "verified"
    assert badge(p) == {"verification": "person", "verified_company_name": None}


def test_company_verification_shows_the_company_name():
    e = employer()
    job = new_job(e, title="Firemni brigada")
    assert ok(company_request(e)) == "pending"
    m = moderator()
    row = queued(m, e)
    assert row["kind"] == "company" and row["ico"] == GOOD_ICO and row["documents"] == []
    assert row["waiting_for_documents"] is False
    assert ok(decide(m, e, "verify")) == "verified"
    assert badge(e) == {"verification": "company", "verified_company_name": "Firma Test s.r.o."}
    notes = [n for n in notifications(e) if n["kind"] == "verification"]
    assert [n["body"] for n in notes] == ['Your account now shows the "Verified company" badge.']
    ok(patch("profiles", {"private_profile": True}, e, params={"id": f"eq.{e.id}"}))
    row = ok(get("public_jobs", worker(), params={"id": f"eq.{job['id']}"}))[0]
    assert row["employer_verification"] == "company"
    assert row["employer_company_name"] == "Firma Test s.r.o."


def test_a_company_needs_a_confirmed_link_and_the_badge_shows_the_registered_name():
    """ARES shows that a company exists, not that the person asking acts for it."""
    m = moderator()
    # No business email on the request: the moderator has nowhere to write, and nothing else confirms
    # the link (Gigvanta has no data box: 20261229000400_listing_support_checks.sql).
    without = employer()
    assert ok(company_request(without, business_email=None)) == "pending"
    assert hint(decide(m, without, "verify", link="business_email")) == "company_email_not_business"
    assert hint(decide(m, without, "verify", link="databox")) == "company_link_needed"
    assert my_row(without)["state"] == "pending"
    e = employer()
    assert ok(company_request(e, name="Velka Znama Firma")) == "pending"
    assert hint(decide(m, e, "verify", link=None)) == "company_link_needed"
    assert hint(decide(m, e, "verify", link="ares_match")) == "company_link_needed"
    assert hint(decide(m, e, "verify", link="databox")) == "company_link_needed"
    assert hint(decide(m, e, "verify", registered=None)) == "registered_name_needed"
    assert hint(decide(m, e, "verify", registered=" x ")) == "registered_name_needed"
    assert my_row(e)["state"] == "pending" and badge(e)["verification"] is None
    assert ok(decide(m, e, "verify", registered="  Velká  Známá firma a.s. ")) == "verified"
    assert badge(e) == {"verification": "company", "verified_company_name": "Velká Známá firma a.s."}
    log = [r for r in ok(rpc("mod_log", {"p_limit": 200}, m)) if r["target_id"] == e.id]
    assert log[0]["details"] == {"link": "business_email", "registered_name": "Velká Známá firma a.s."}


def test_a_business_email_must_be_on_the_company_s_own_domain():
    m = moderator()
    free = employer()
    assert ok(company_request(free, business_email="firma.test@gmail.com")) == "pending"
    assert hint(decide(m, free, "verify", link="business_email")) == "company_email_not_business"
    own = employer()
    assert ok(company_request(own, business_email="jana@firmatest.cz")) == "pending"
    assert ok(decide(m, own, "verify", link="business_email")) == "verified"


def test_the_website_knows_the_same_free_mailboxes():
    """The company form warns about a free mailbox (website/js/core/validate.js, FREE_MAIL_DOMAINS)
    with the list the server refuses (private.free_mail_domain)."""
    src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "website", "js", "core",
                            "validate.js"), encoding="utf-8").read()
    web = re.search(r"FREE_MAIL_DOMAINS = \[(.*?)\]", src, re.S).group(1)
    sql = _db_scalar("select pg_get_functiondef('private.free_mail_domain(text)'::regprocedure)")
    sql = re.search(r"any \(array\[(.*?)\]\)", sql, re.S).group(1)
    assert sorted(re.findall(r"'([^']+)'", web)) == sorted(re.findall(r"'([^']+)'", sql))


def test_reject_needs_a_reason_and_is_seen_by_the_employer():
    e = employer()
    assert ok(company_request(e)) == "pending"
    m = moderator()
    assert hint(decide(m, e, "reject")) == "reason_needed"
    assert ok(decide(m, e, "reject", reason="Fotka je rozmazaná")) == "rejected"
    row = my_row(e)
    assert row["state"] == "rejected" and row["reject_reason"] == "Fotka je rozmazaná"
    assert row["rejected_by"] == "moderator"
    notes = [n for n in notifications(e) if n["kind"] == "verification"]
    assert [(n["title"], n["body"]) for n in notes] == [("Verification not approved", "Fotka je rozmazaná")]
    assert badge(e) == {"verification": None, "verified_company_name": None}
    decisions = [r for r in log_for(m, e) if r["action"] == "verification"]
    assert [(r["decision"], r["note"]) for r in decisions] == [("reject", "Fotka je rozmazaná")]


def test_moderator_cannot_decide_own_verification():
    m = make_moderator(person_with_documents("Mira Moderatorova"))
    assert ok(request(m, "person", legal_name="Mira Moderatorova")) == "pending"
    assert hint(decide(m, m, "verify", legal_name="Mira Moderatorova", adult=True)) == "own_case"
    assert hint(open_documents(m, m)) == "own_case"
    assert queued(m, m) is None
    other = moderator()
    assert queued(other, m) is not None


def test_decided_request_cannot_be_decided_again():
    e = employer()
    assert ok(company_request(e)) == "pending"
    m = moderator()
    assert ok(decide(m, e, "verify")) == "verified"
    assert hint(decide(m, e, "reject", reason="Nevim")) == "not_pending"
    assert hint(decide(m, e, "verify")) == "not_pending"
    assert hint(open_documents(m, e)) == "not_pending"
    # No request at all.
    assert hint(decide(m, employer(), "verify")) == "not_pending"
    assert my_row(e)["state"] == "verified"


def test_non_moderators_cannot_decide_or_look():
    p = pending_person()
    w = worker()
    for r in (decide(w, p, "verify", legal_name="Jana Testová", adult=True), open_documents(w, p),
              documents_deleted(w, p), rpc("mod_verification_queue", {}, w)):
        assert hint(r) == "not_moderator"
    assert my_row(p)["state"] == "pending"


def test_changing_company_details_after_verification_goes_back_to_pending():
    e = employer()
    assert ok(company_request(e)) == "pending"
    m = moderator()
    assert ok(decide(m, e, "verify")) == "verified"
    assert ok(company_request(e, ico="00006947")) == "pending"
    assert my_row(e)["state"] == "pending"
    assert badge(e) == {"verification": None, "verified_company_name": None}
    assert queued(m, e)["ico"] == "00006947"


def test_verified_person_renaming_is_checked_again_with_new_documents():
    p = pending_person()
    m = moderator()
    assert ok(decide(m, p, "verify", legal_name="Jana Testová", adult=True)) == "verified"
    for path in objects(f"{p.id}/"):
        remove_as_service(path)
    assert ok(documents_deleted(m, p)) is None

    set_full_name(p, "Jiné Jméno")
    row = my_row(p)
    assert row["state"] == "pending" and row["name_changed_from"] == "Jana Testová"
    assert badge(p)["verification"] is None
    q = queued(m, p)
    assert q["waiting_for_documents"] is True and q["name_changed_from"] == "Jana Testová"
    assert q["full_name"] == "Jiné Jméno"
    assert hint(decide(m, p, "verify", legal_name="Jiné Jméno", adult=True)) == "documents_missing"

    assert upload(p, "document.jpg").status_code == 200
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    assert queued(m, p)["waiting_for_documents"] is False
    assert ok(decide(m, p, "verify", legal_name="Jiné Jméno", adult=True)) == "verified"
    row = my_row(p)
    assert row["state"] == "verified" and row["legal_name"] == "Jiné Jméno"
    assert badge(p)["verification"] == "person"


def test_approved_rename_keeps_the_badge_on_a_later_full_row_save():
    p = pending_person()
    m = moderator()
    assert ok(decide(m, p, "verify", legal_name="  jana   testová ", adult=True)) == "verified"
    # The name as checked, tidied: the account's own spelling of it.
    assert my_row(p)["legal_name"] == "jana testová"
    set_full_name(p, "Jana Testová", phone="+420 777 000 111")
    assert my_row(p)["state"] == "verified"


# ----------------------------------------------------------------------------
# automatic deletion
# ----------------------------------------------------------------------------

def test_fresh_upload_waiting_to_be_sent_is_not_purged():
    p = person()
    assert upload(p, "document.jpg").status_code == 200
    assert f"{p.id}/document.jpg" not in to_purge()
    backdate_objects(p, "25 hours")
    assert f"{p.id}/document.jpg" in to_purge()


def test_pending_documents_are_kept_until_the_request_expires():
    p = pending_person()
    backdate_objects(p, "5 days")
    backdate_request(p, "5 days")
    names = to_purge()
    assert f"{p.id}/document.jpg" not in names and f"{p.id}/selfie.png" not in names


def test_files_uploaded_after_a_decision_wait_for_the_new_request():
    m = moderator()
    p = pending_person()
    assert ok(decide(m, p, "reject", reason="Rozmazane")) == "rejected"
    due = to_purge()
    assert f"{p.id}/document.jpg" in due and f"{p.id}/selfie.png" in due
    for path in objects(f"{p.id}/"):
        remove_as_service(path)
    assert upload(p, "document.jpg").status_code == 200
    assert f"{p.id}/document.jpg" not in to_purge()


@pytest.mark.usefixtures("runs_the_clean_up")
def test_stale_requests_expire_and_documents_are_purged():
    p = pending_person()
    backdate_request(p, "31 days")
    backdate_objects(p, "31 days")
    r = run_purge_script()
    assert r.returncode == 0, r.stdout + r.stderr
    assert p.id not in r.stdout and "document" not in r.stdout
    row = my_row(p)
    assert row["state"] == "rejected" and row["rejected_by"] == "expired"
    assert objects(f"{p.id}/") == []
    # The script runs the housekeeping again after deleting, so the empty
    # folder is already on record; a second run changes nothing.
    assert my_row(p)["documents_deleted_at"]
    notes = [n for n in notifications(p) if n["kind"] == "verification"]
    assert [(n["title"], n["body"]) for n in notes] == [
        ("Verification request expired",
         "Nobody reviewed your request within 30 days, so it was closed and your documents will be deleted."
         " You can ask again.")]
    r = run_purge_script()
    assert r.returncode == 0, r.stdout + r.stderr
    assert len([n for n in notifications(p) if n["kind"] == "verification"]) == 1


def list_folder(user, prefix):
    return S.post(f"{URL}/storage/v1/object/list/{BUCKET}",
                  headers={**_user_headers(user), "Content-Type": "application/json"},
                  json={"prefix": prefix, "limit": 100, "offset": 0})


def backdate_log(m, user, action, interval):
    _db_scalar(f"update public.moderation_log set created_at = created_at - interval '{interval}'"
               f" where moderator_id = '{m.id}' and target_id = '{user.id}' and action = '{action}'")


def moderator_can(m, user, name="document.jpg"):
    """(list, sign, delete): what the moderator may do with the user's file now."""
    listed = list_folder(m, user.id)
    assert listed.status_code == 200, listed.text
    can_list = f"{user.id}/{name}" in [short(f"{user.id}/{o['name']}") for o in listed.json()]
    r = sign(m, f"{user.id}/{name}")
    can_sign = r.status_code == 200
    if can_sign:
        assert r.json().get("signedURL"), r.text
    before = objects(f"{user.id}/")
    remove(m, name, folder=user.id)
    can_delete = objects(f"{user.id}/") != before
    return can_list, can_sign, can_delete


def test_moderator_cannot_reach_an_unsent_folder():
    e = person()
    assert upload(e, "document.jpg").status_code == 200
    m = moderator()
    r = list_folder(m, "")
    assert r.status_code == 200 and r.json() == [], r.text
    assert hint(open_documents(m, e)) == "not_pending"
    assert moderator_can(m, e) == (False, False, False)
    r = S.post(f"{URL}/storage/v1/object/sign/{BUCKET}/{stored_path(f'{e.id}/document.jpg')}",
               headers={**_user_headers(m), "Content-Type": "application/json"}, json={"expiresIn": 31536000})
    assert r.status_code in (400, 403, 404), r.text
    assert objects(f"{e.id}/") == [f"{e.id}/document.jpg"]


def test_moderator_needs_a_recent_look_to_reach_a_waiting_request():
    p = pending_person()
    m, other = moderator(), moderator()
    assert list_folder(m, "").json() == []
    assert moderator_can(m, p, "document-back.jpg") == (False, False, False)
    assert moderator_can(m, p) == (False, False, False)
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]

    assert ok(open_documents(m, p)) is None
    # The look opens the folder to this moderator only, and only the folder.
    assert [o["name"] for o in list_folder(m, "").json()] == [p.id]
    assert sign(m, f"{p.id}/document.jpg").status_code == 200
    assert moderator_can(other, p) == (False, False, False)
    assert list_folder(other, "").json() == []

    # Five minutes later the look no longer counts.
    backdate_log(m, p, "view", "6 minutes")
    assert moderator_can(m, p) == (False, False, False)
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]

    # A fresh look counts again, and lets the moderator remove a file.
    assert ok(open_documents(m, p)) is None
    assert moderator_can(m, p, "selfie.png") == (True, True, True)


def test_a_restricted_moderator_reads_no_id_documents_nor_the_queue():
    """A moderator whose account has any open restriction is no moderator
    (20261229000600_review_followups.sql, private.is_moderator): not the verification queue, the
    documents, the reports or the log, and the storage policy refuses the files even after a look.
    A restriction that reports alone made takes the rights too (private.is_restricted)."""
    p = pending_person()
    m = moderator()
    assert queued(m, p)["full_name"] == "Jana Testová"
    assert ok(open_documents(m, p)) is None
    assert sign(m, f"{p.id}/document.jpg").status_code == 200
    _db_scalar(f"select private.restrict_account('{m.id}', 'reports')")
    refused_mod = rpc("mod_verification_queue", {}, m)
    assert refused_mod.status_code == 403 and refused_mod.json().get("hint") == "not_moderator", refused_mod.text
    _db_scalar(f"select private.restrict_account('{m.id}', 'moderator')")
    for fn, body in (("mod_verification_queue", {}), ("mod_open_document", {"p_user": p.id}),
                     ("mod_documents_deleted", {"p_user": p.id}), ("mod_report_queue", {}),
                     ("mod_log", {"p_limit": 5})):
        r = rpc(fn, body, m)
        assert r.status_code == 403 and r.json().get("hint") == "not_moderator", (fn, r.status_code, r.text)
    for name in ("document.jpg", "selfie.png"):
        r = sign(m, f"{p.id}/{name}")
        assert 400 <= r.status_code < 500, (name, r.status_code)
    assert list_folder(m, "").json() == []
    # Lifted, the moderator is one again.
    _db_scalar(f"update private.account_restrictions set lifted_at = now() where user_id = '{m.id}'")
    assert queued(m, p) is not None


@pytest.mark.parametrize("how", ["says_16", "no_year"])
def test_only_an_admin_reaches_the_id_photos_of_someone_who_may_be_under_18(how):
    """A request whose sender then says they may be under 18 (or takes their year of birth away:
    private.employer_unconfirmed) is in no moderator's queue, and a moderator who isn't an admin
    can't look at, sign or delete its ID photo and selfie, not even within the five minutes of a
    look made before (20261229000600_review_followups.sql, public.mod_open_document and
    private.moderator_may_open); an admin still can."""
    p = pending_person()
    m = moderator()
    assert ok(open_documents(m, p)) is None
    assert sign(m, f"{p.id}/document.jpg").status_code == 200
    if how == "says_16":
        r = patch("private_details", {"birth_year": YEAR - 16}, p, params={"user_id": f"eq.{p.id}"})
        assert r.status_code in (200, 204), r.text
        assert _db_scalar(f"select private.possibly_minor('{p.id}')") in (True, "t", "true")
    else:
        ok(_svc("PATCH", "private_details", {"birth_year": None}, params={"user_id": f"eq.{p.id}"}))
        assert _db_scalar(f"select private.employer_unconfirmed('{p.id}')") in (True, "t", "true")
    assert my_row(p)["state"] == "pending"
    assert queued(m, p) is None
    assert hint(open_documents(m, p)) == "not_pending"
    for name in ("document.jpg", "selfie.png"):
        r = sign(m, f"{p.id}/{name}")
        assert r.status_code in (400, 403, 404), (name, r.status_code, r.text)
    assert moderator_can(m, p, "selfie.png") == (False, False, False)
    assert list_folder(m, "").json() == []
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]
    a = make_admin(worker(age=30))
    assert queued(a, p) is not None
    assert ok(open_documents(a, p)) is None
    assert moderator_can(a, p, "selfie.png") == (True, True, True)
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg"]


def test_the_log_keeps_an_admin_s_verification_rows_about_someone_who_may_be_under_18_from_moderators():
    """rpc/mod_log (20261229000200_support.sql): a moderator who isn't an admin doesn't get the
    verification rows (the decision with its note, the look at the ID) about someone who may be
    under 18 or hasn't confirmed being 18 or over, nor the listing decisions on such an employer's
    jobs: the same people mod_verification_queue and mod_open_document keep from them. An admin's
    log keeps them; an adult's rows stay in every moderator's log."""
    p = pending_person("Adam Mlady")
    r = patch("private_details", {"birth_year": YEAR - 17}, p, params={"user_id": f"eq.{p.id}"})
    assert r.status_code in (200, 204), r.text
    a = make_admin(worker(age=40, name="Alena Adminova"))
    assert ok(open_documents(a, p)) is None
    note = "Na prukazu je rok narozeni 2010, je vam 16 let. Cislo OP 123456789."
    ok(rpc("mod_decide_verification", {"p_user": p.id, "p_decision": "reject", "p_reason": note}, a))
    # A listing decision on the employer's job from before they said so.
    job_id = _db_scalar("insert into private.job_reviews (job_id, decided_by, decision, reason, title, employer_id) "
                        f"values (gen_random_uuid(), '{a.id}', 'decline', 'Doplnte popis', 'Brigada', '{p.id}') "
                        "returning job_id")
    m = moderator()
    about = lambda who: [l for l in ok(rpc("mod_log", {"p_limit": 200}, who))
                         if l.get("target_id") in (p.id, job_id)]
    assert about(m) == []
    assert {(l["action"], l["decision"]) for l in about(a)} >= {("verification", "reject"), ("view", "opened"),
                                                               ("listing", "decline")}
    # An adult's rejected request stays in a moderator's log.
    q = pending_person("Eva Dospela")
    ok(rpc("mod_decide_verification", {"p_user": q.id, "p_decision": "reject", "p_reason": "Rozmazana fotka"}, a))
    assert [l["decision"] for l in ok(rpc("mod_log", {"p_limit": 200}, m))
            if l.get("target_id") == q.id and l["action"] == "verification"] == ["reject"]


@pytest.mark.usefixtures("runs_the_clean_up")
def test_a_look_counts_only_while_the_request_waits():
    p = pending_person()
    m = moderator()
    assert ok(open_documents(m, p)) is None
    # The request is closed without this moderator (it expired).
    backdate_request(p, "31 days")
    _db_scalar("select private.verification_housekeeping()")
    assert my_row(p)["state"] == "rejected"
    assert moderator_can(m, p) == (False, False, False)


def test_a_decision_lets_its_moderator_delete_the_files_for_a_while():
    p, q = pending_person(), pending_person()
    m, other = moderator(), moderator()
    assert ok(decide(m, p, "reject", reason="Rozmazane")) == "rejected"
    assert ok(decide(m, q, "reject", reason="Rozmazane")) == "rejected"
    assert moderator_can(other, p) == (False, False, False)

    backdate_log(m, q, "verification", "16 minutes")
    assert moderator_can(m, q) == (False, False, False)
    assert objects(f"{q.id}/") == [f"{q.id}/document.jpg", f"{q.id}/selfie.png"]

    assert moderator_can(m, p) == (True, True, True)
    remove(m, "selfie.png", folder=p.id)
    assert objects(f"{p.id}/") == []
    assert ok(documents_deleted(m, p)) is None

    # A file uploaded after the decision, for a new request not yet sent, is
    # not covered by it.
    assert upload(p, "document.jpg").status_code == 200
    assert moderator_can(m, p) == (False, False, False)
    assert list_folder(m, "").json() == []
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg"]


def test_a_moderator_never_reaches_their_own_folder():
    m = make_moderator(pending_person())
    _db_scalar(f"insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision)"
               f" values ('{m.id}', 'view', 'verification', '{m.id}', 'opened')")
    assert moderator_can(m, m) == (False, False, False)
    assert objects(f"{m.id}/") == [f"{m.id}/document.jpg", f"{m.id}/selfie.png"]


def test_the_storage_check_is_locked_down():
    def can(role):
        return _db_scalar(f"select has_function_privilege('{role}', 'private.moderator_may_open(text, timestamptz)', 'execute')")

    assert (can("anon"), can("authenticated")) == ("f", "t")
    conf = _db_scalar("select prosecdef::text || ' ' || provolatile::text || ' ' || array_to_string(proconfig, ',') "
                      "from pg_proc where oid = 'private.moderator_may_open(text, timestamptz)'::regprocedure")
    assert conf == 'true s search_path=""', conf
    assert _db_scalar("select private.moderator_may_open('not-a-uuid', now())") == "f"
    assert rpc("moderator_may_open", {"p_folder": str(uuid.uuid4()), "p_uploaded_at": "2026-01-01T00:00:00Z"},
               moderator()).status_code == 404


@pytest.mark.usefixtures("runs_the_clean_up")
def test_housekeeping_marks_emptied_folders():
    p = pending_person()
    m = moderator()
    assert ok(decide(m, p, "reject", reason="Rozmazane")) == "rejected"
    _db_scalar("select private.verification_housekeeping()")
    assert my_row(p)["documents_deleted_at"] is None
    for path in objects(f"{p.id}/"):
        remove_as_service(path)
    out = json_of(_db_scalar("select private.verification_housekeeping()"))
    assert out["marked"] >= 1 and "expired" in out
    assert my_row(p)["documents_deleted_at"]


def json_of(text):
    return json.loads(text)


def test_purge_script_without_a_key_does_nothing_and_says_so():
    p = person()
    assert upload(p, "document.jpg").status_code == 200
    backdate_objects(p, "25 hours")
    r = run_purge_script(SUPABASE_SERVICE_KEY="")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "The database job is the main clean-up; set SUPABASE_SERVICE_KEY to run this backup" in r.stdout
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg"]


def test_purge_script_fails_loudly_on_a_wrong_key():
    r = run_purge_script(SUPABASE_SERVICE_KEY=ANON)
    assert r.returncode != 0


@pytest.mark.usefixtures("runs_the_clean_up")
def test_database_job_without_vault_secrets_does_nothing_and_says_so():
    _drop_vault_secrets()
    p = person()
    assert upload(p, "document.jpg").status_code == 200
    backdate_objects(p, "25 hours")
    out, err = _db_with_notices("select private.purge_id_documents_http()")
    assert out == "0"
    assert ("ID documents not deleted: a Vault secret is missing (gigvanta_service_key, gigvanta_storage_url)"
            in err), err
    # The daily job's own command, as pg_cron runs it.
    if _has_cron_and_net():
        command = _db_scalar("select command from cron.job where jobname = 'gigvanta-id-documents'")
        out, err = _db_with_notices(command)
        assert out.splitlines()[-1] == "0" and "a Vault secret is missing" in err, (out, err)
    time.sleep(1)
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg"]


def _has_cron_and_net():
    return _db_scalar("select count(*) from pg_extension where extname in ('pg_cron', 'pg_net')") == "2"


@pytest.mark.usefixtures("runs_the_clean_up")
def test_database_job_deletes_files_through_storage():
    if not _has_cron_and_net():
        pytest.skip("pg_cron or pg_net isn't available in this database")
    assert _db_scalar("select count(*) from cron.job where jobname = 'gigvanta-id-documents'") == "1"
    assert _db_scalar("select schedule from cron.job where jobname = 'gigvanta-id-documents'") == "17 3 * * *"
    p = pending_person()
    backdate_request(p, "31 days")
    backdate_objects(p, "31 days")
    _drop_vault_secrets()
    try:
        _db_scalar(f"select vault.create_secret('{SERVICE}', 'gigvanta_service_key');"
                   "select vault.create_secret('http://microwork-storage:5000', 'gigvanta_storage_url')")
        _db_scalar("select private.verification_housekeeping()")
        queued_requests, err = _db_with_notices("select private.purge_id_documents_http()")
        assert int(queued_requests) >= 2 and "missing" not in err, err
        deadline = time.time() + 10
        while objects(f"{p.id}/") and time.time() < deadline:
            time.sleep(0.5)
        assert objects(f"{p.id}/") == []
        assert my_row(p)["state"] == "rejected"
    finally:
        _drop_vault_secrets()


@pytest.mark.usefixtures("runs_the_clean_up")
def test_watchdog_counts_overdue_documents():
    p = person()
    assert upload(p, "document.jpg").status_code == 200
    m = moderator()
    before = queue(m)["overdue_documents"]
    backdate_objects(p, "32 days")
    assert queue(m)["overdue_documents"] >= before + 1


@pytest.mark.usefixtures("runs_the_clean_up")
def test_delete_account_with_pending_documents():
    p = pending_person()
    uid = p.id
    assert ok(rpc("delete_my_account", {"p_password": PASSWORD}, p)) == "deleted"
    assert objects(f"{uid}/") == [f"{uid}/document.jpg", f"{uid}/selfie.png"]
    assert f"{uid}/document.jpg" not in to_purge()
    backdate_objects(p, "25 hours")
    r = run_purge_script()
    assert r.returncode == 0, r.stdout + r.stderr
    assert objects(f"{uid}/") == []


def test_new_functions_are_locked_down():
    for fn, body in (("mod_verification_queue", {}), ("mod_open_document", {"p_user": str(uuid.uuid4())}),
                     ("mod_decide_verification", {"p_user": str(uuid.uuid4()), "p_decision": "verify"}),
                     ("mod_documents_deleted", {"p_user": str(uuid.uuid4())})):
        r = S.post(f"{URL}/rest/v1/rpc/{fn}", headers={"apikey": ANON, "Content-Type": "application/json"},
                   json=body)
        assert r.status_code in (401, 403), (fn, r.text)
    e = employer()
    for fn in ("verification_expire_stale", "verification_documents_to_purge"):
        r = rpc(fn, {}, e)
        assert r.status_code in (401, 403, 404), (fn, r.text)
        r = S.post(f"{URL}/rest/v1/rpc/{fn}", headers={"apikey": ANON, "Content-Type": "application/json"},
                   json={})
        assert r.status_code in (401, 403, 404), (fn, r.text)
    for fn in ("id_documents_due", "verification_housekeeping", "purge_id_documents_http"):
        assert rpc(fn, {}, e).status_code == 404, fn

    def can(role, fn):
        return _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')")

    assert can("authenticated", "private.can_upload_id(uuid)") == "t"
    for f in ("public.mod_verification_queue()", "public.mod_open_document(uuid)",
              "public.mod_decide_verification(uuid, text, text, text, boolean, text, text)",
              "public.mod_documents_deleted(uuid)"):
        assert (can("anon", f), can("authenticated", f)) == ("f", "t"), f
    for f in ("public.verification_expire_stale()", "public.verification_documents_to_purge()"):
        assert (can("anon", f), can("authenticated", f), can("service_role", f)) == ("f", "f", "t"), f
    for f in ("private.id_documents_due()", "private.verification_housekeeping()",
              "private.purge_id_documents_http()"):
        assert (can("anon", f), can("authenticated", f)) == ("f", "f"), f
    for f in ("public.mod_verification_queue()", "public.mod_open_document(uuid)",
              "public.mod_decide_verification(uuid, text, text, text, boolean, text, text)",
              "public.mod_documents_deleted(uuid)", "public.verification_expire_stale()",
              "public.verification_documents_to_purge()"):
        conf = _db_scalar(f"select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                          f"from pg_proc where oid = '{f}'::regprocedure")
        assert conf == 'true search_path=""', (f, conf)


def test_export_includes_verification_without_moderator_id():
    e = employer()
    data = ok(rpc("export_my_data", {}, e))
    assert data["verification"] is None
    assert ok(company_request(e)) == "pending"
    assert ok(decide(moderator(), e, "verify")) == "verified"
    data = ok(rpc("export_my_data", {}, e))
    v = data["verification"]
    assert v["state"] == "verified" and v["company_name"] == "Firma Test s.r.o."
    assert "decided_by" not in v and v["decided_at"]
    for key in ("profile", "private_details", "jobs", "notifications"):
        assert key in data
    conf = _db_scalar("select prosecdef::text || ' ' || array_to_string(proconfig, ',') "
                      "from pg_proc where oid = 'public.export_my_data()'::regprocedure")
    assert conf == 'true search_path=""', conf


# ----------------------------------------------------------------------------
# files a moderator must not reach
# ----------------------------------------------------------------------------

def force_view(m, user):
    """A 'view' row written straight into the log, as if mod_open_document had let it through."""
    _db_scalar(f"insert into public.moderation_log (moderator_id, action, target_kind, target_id, decision)"
               f" values ('{m.id}', 'view', 'verification', '{user.id}', 'opened')")


def due_hours(user, name):
    """Hours from the file's upload to when it is due for deletion."""
    return float(_db_scalar(
        f"select extract(epoch from d.due_at - o.created_at) / 3600 from private.id_documents_due() d"
        f" join storage.objects o on o.bucket_id = 'id-documents' and o.name = d.name"
        f" where d.name = '{stored_path(f'{user.id}/{name}')}'"))


def test_person_files_left_behind_by_a_company_request_stay_out_of_reach():
    e = person_with_documents("Vera Firma")
    assert ok(company_request(e)) == "pending"
    m = moderator()
    row = queued(m, e)
    assert row["kind"] == "company" and row["documents"] == []
    assert hint(open_documents(m, e)) == "no_documents"
    assert [r for r in log_for(m, e) if r["action"] == "view"] == []
    # Even a look on record doesn't open a company's folder.
    force_view(m, e)
    assert moderator_can(m, e) == (False, False, False)
    assert list_folder(m, "").json() == []
    # Nobody sent them, so they go a day after the upload, as any unsent file.
    assert due_hours(e, "document.jpg") == 24
    assert f"{e.id}/document.jpg" not in to_purge()
    backdate_objects(e, "25 hours")
    assert f"{e.id}/document.jpg" in to_purge() and f"{e.id}/selfie.png" in to_purge()


def test_deciding_a_company_request_does_not_open_left_behind_person_files():
    e = person_with_documents("Vera Firma")
    assert ok(company_request(e)) == "pending"
    m = moderator()
    assert ok(decide(m, e, "reject", reason="IČO patří jiné firmě")) == "rejected"
    assert moderator_can(m, e) == (False, False, False)
    assert objects(f"{e.id}/") == [f"{e.id}/document.jpg", f"{e.id}/selfie.png"]
    # They were there before the decision, so they are due at once.
    assert f"{e.id}/document.jpg" in to_purge()


def test_renamed_person_files_stay_private_until_both_are_here():
    p = verified_person("Jana Testová")
    set_full_name(p, "Jana Nová")
    m = moderator()
    assert upload(p, "document.jpg").status_code == 200
    row = queued(m, p)
    assert row["documents"] == [] and row["waiting_for_documents"] is True
    assert hint(open_documents(m, p)) == "no_documents"
    force_view(m, p)
    assert moderator_can(m, p) == (False, False, False)

    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    assert [short(d) for d in queued(m, p)["documents"]] == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]
    assert ok(open_documents(m, p)) is None
    assert moderator_can(m, p, "selfie.png") == (True, True, True)


def test_a_look_covers_only_the_request_it_was_made_for():
    p = pending_person()
    m, other = moderator(), moderator()
    assert ok(open_documents(m, p)) is None
    assert ok(decide(other, p, "reject", reason="Rozmazane")) == "rejected"
    for path in objects(f"{p.id}/"):
        remove_as_service(path)
    assert upload(p, "document.jpg").status_code == 200
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    assert ok(request(p, "person", legal_name="Jana Testová")) == "pending"
    # The earlier look was for the earlier request.
    assert moderator_can(m, p) == (False, False, False)
    assert ok(open_documents(m, p)) is None
    assert moderator_can(m, p) == (True, True, True)


def test_a_moderator_cannot_copy_someone_s_file_into_their_own_folder():
    m = make_moderator(person("Mira Moderatorova"))
    p = pending_person()
    assert ok(open_documents(m, p)) is None
    headers = {**_user_headers(m), "Content-Type": "application/json"}
    for op in ("copy", "move"):
        r = S.post(f"{URL}/storage/v1/object/{op}", headers=headers,
                   json={"bucketId": BUCKET, "sourceKey": stored_path(f"{p.id}/document.jpg"),
                         "destinationKey": f"{m.id}/{stored_name('document.jpg')}"})
        assert r.status_code in (400, 403), (op, r.text)
    assert objects(f"{m.id}/") == []
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]
    # Once the look is over, the moderator's own uploads work again.
    backdate_log(m, p, "view", "16 minutes")
    assert upload(m, "document.jpg").status_code == 200


def test_the_sent_check_is_private():
    def can(role):
        return _db_scalar(f"select has_function_privilege('{role}', 'private.id_documents_sent(uuid)', 'execute')")

    assert (can("anon"), can("authenticated")) == ("f", "f")
    assert rpc("id_documents_sent", {"p": str(uuid.uuid4())}, moderator()).status_code == 404
