"""Employer verification: the request, the state an employer reads back, the
public badge fields and the private bucket for ID documents.

Companies are checked by their IČO; private persons upload a photo of their
ID and a selfie, which only Gigvanta's moderators can open once sent.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import uuid

import pytest

from test_backend import (worker, employer, signup, new_job, get, post, patch, ok, rpc, YEAR, URL, ANON,
                          SERVICE, S, _svc, _db_scalar)
from test_moderators import make_moderator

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


def upload(user, name, data=JPEG, mime="image/jpeg", folder=None):
    """Uploads `name` (for example "document.jpg") into a folder, the user's own by default."""
    path = f"{folder or user.id}/{name}"
    return S.post(f"{URL}/storage/v1/object/{BUCKET}/{path}",
                  headers={**_user_headers(user), "Content-Type": mime}, data=data)


def remove(user, name, folder=None):
    return S.delete(f"{URL}/storage/v1/object/{BUCKET}/{folder or user.id}/{name}", headers=_user_headers(user))


def sign(user, path):
    return S.post(f"{URL}/storage/v1/object/sign/{BUCKET}/{path}",
                  headers={**_user_headers(user), "Content-Type": "application/json"}, json={"expiresIn": 60})


def objects(prefix):
    """The file names under `prefix` ("<uid>/"), listed with the service key."""
    folder = prefix.rstrip("/")
    r = S.post(f"{URL}/storage/v1/object/list/{BUCKET}",
               headers={**_service_headers(), "Content-Type": "application/json"},
               json={"prefix": folder, "limit": 100, "offset": 0})
    assert r.status_code == 200, r.text
    return sorted(f"{folder}/{o['name']}" for o in r.json() if o.get("id"))


def remove_as_service(path):
    r = S.delete(f"{URL}/storage/v1/object/{BUCKET}/{path}", headers=_service_headers())
    assert r.status_code == 200, r.text


def request(user, kind="company", **fields):
    body = {"p_kind": kind}
    body.update({f"p_{k}": v for k, v in fields.items()})
    return rpc("request_verification", body, user)


def company_request(user, name="Firma Test s.r.o.", ico=GOOD_ICO, **fields):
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
    """Stands in for a moderator's approval (decided in a later step)."""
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
    young = signup("Mlady Podnikatel", "employer", 16)  # birth year YEAR - 17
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


def test_public_jobs_keeps_its_columns_and_adds_two_at_the_end():
    new_job(employer(), title="Sloupce v poradi")
    rows = ok(get("public_jobs", params={"limit": 1}))
    assert list(rows[0].keys()) == OLD_PUBLIC_JOBS + ["employer_verification", "employer_company_name"]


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
    path = f"{p.id}/document.jpg"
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
    r = S.post(f"{URL}/storage/v1/object/{BUCKET}/{p.id}/document.jpg",
               headers={**_user_headers(p), "Content-Type": "image/jpeg", "x-upsert": "true"}, data=JPEG)
    assert r.status_code in (400, 403, 409), r.text

    assert ok(request(p, "person", legal_name="Jana Testová")) == "pending"
    r = remove(p, "document.jpg")
    assert r.status_code in (400, 403, 404), r.text
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]

    # Another employer can't remove them either; a moderator can.
    assert remove(employer(), "selfie.png", folder=p.id).status_code in (400, 403, 404)
    m = make_moderator(worker(age=30))
    assert remove(m, "selfie.png", folder=p.id).status_code == 200
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg"]


def test_uploader_can_list_their_own_folder_while_it_is_open():
    p = person_with_documents()
    r = S.post(f"{URL}/storage/v1/object/list/{BUCKET}",
               headers={**_user_headers(p), "Content-Type": "application/json"}, json={"prefix": p.id})
    assert sorted(o["name"] for o in ok(r)) == ["document.jpg", "selfie.png"]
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
