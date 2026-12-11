"""ID files in the id-documents bucket: names that are never used twice, every
upload route checked by the database, and files a decision covered never sent
again.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import subprocess
import uuid

import pytest

from test_backend import S, URL, ANON, ok, rpc, _db_scalar, _svc
from test_moderators import make_moderator
from test_verification import (BUCKET, JPEG, PNG, upload, remove, sign, objects, stored_objects, stored_path,
                               stored_name, request, company_request, person, person_with_documents,
                               pending_person, moderator, decide, open_documents, set_full_name, queued, hint,
                               my_row, due_hours, backdate_log, _user_headers, _db_with_notices)
# The fixtures that keep runs on a shared stack apart (see test_verification.py).
from test_verification import (no_requests_left_from_earlier_runs, runs_the_clean_up,  # noqa: F401
                               id_documents_lock)  # noqa: F401

import os
DB_CONTAINER = os.environ.get("MICROWORK_DB_CONTAINER", "microwork-db")

JPEG_A = b"\xff\xd8\xff\xe0" + b"A" * 64
JPEG_B = b"\xff\xd8\xff\xe0" + b"B-NEWER-FILE" * 4
PNG_B = b"\x89PNG\r\n\x1a\n" + b"NEWER-SELFIE" * 4
LONG = 10 * 365 * 24 * 3600


def post_raw(user, path, data=JPEG, mime="image/jpeg"):
    return S.post(f"{URL}/storage/v1/object/{BUCKET}/{path}",
                  headers={**_user_headers(user), "Content-Type": mime}, data=data)


def fetch_signed(signed_url):
    return S.get(f"{URL}/storage/v1{signed_url}", headers={"apikey": ANON})


def upload_token(user, path):
    """A signed upload URL (POST /object/upload/sign/...), as Storage makes them."""
    r = S.post(f"{URL}/storage/v1/object/upload/sign/{BUCKET}/{path}",
               headers={**_user_headers(user), "Content-Type": "application/json"}, json={})
    assert r.status_code == 200, r.text
    return r.json()["url"]


def put_with_token(url, data=JPEG, mime="image/jpeg"):
    return S.put(f"{URL}/storage/v1{url}", headers={"Content-Type": mime, "apikey": ANON}, data=data)


def message(r):
    try:
        return r.json().get("message", "")
    except ValueError:
        return r.text


# ----------------------------------------------------------------------------
# names that are never used twice
# ----------------------------------------------------------------------------

def test_files_need_a_name_with_a_random_part_and_one_file_per_slot():
    p = person()
    hexpart = uuid.uuid4().hex
    for bad in ("document.jpg", "selfie.png", f"document-{hexpart[:31]}.jpg", f"document-{hexpart.upper()}.jpg",
                f"passport-{hexpart}.jpg", f"document-{hexpart}.gif", f"x/document-{hexpart}.jpg"):
        assert post_raw(p, f"{p.id}/{bad}").status_code in (400, 403), bad
    assert stored_objects(f"{p.id}/") == []

    assert post_raw(p, f"{p.id}/document-{hexpart}.jpg").status_code == 200
    assert post_raw(p, f"{p.id}/document-back-{uuid.uuid4().hex}.pdf", b"%PDF-1.4\n",
                    "application/pdf").status_code == 200
    # Still one file per slot: a second ID photo is refused while the first is there.
    r = post_raw(p, f"{p.id}/document-{uuid.uuid4().hex}.png", PNG, "image/png")
    assert r.status_code in (400, 403) and message(r).startswith("slot_taken"), r.text
    assert objects(f"{p.id}/") == [f"{p.id}/document-back.pdf", f"{p.id}/document.jpg"]


def test_an_old_signed_link_never_reads_a_newer_file_in_the_same_slot():
    p = person_with_documents("Jana Odkazova")
    assert remove(p, "document.jpg").status_code == 200
    assert upload(p, "document.jpg", JPEG_A).status_code == 200
    assert ok(request(p, "person", legal_name="Jana Odkazova")) == "pending"
    m = moderator()
    assert ok(open_documents(m, p)) is None
    old_document = stored_path(f"{p.id}/document.jpg")
    r = sign(m, old_document, expires=LONG)
    assert r.status_code == 200, r.text
    doc_link = r.json()["signedURL"]
    selfie_link = sign(m, f"{p.id}/selfie.png", expires=LONG).json()["signedURL"]
    assert fetch_signed(doc_link).content == JPEG_A

    # Rejected; the moderator page deletes the files; later the moderator is removed.
    assert ok(decide(m, p, "reject", reason="Rozmazane")) == "rejected"
    for path in stored_objects(f"{p.id}/"):
        assert S.delete(f"{URL}/storage/v1/object/{BUCKET}/{path}", headers=_user_headers(m)).status_code == 200
    backdate_log(m, p, "view", "40 days")
    backdate_log(m, p, "verification", "40 days")
    ok(_svc("DELETE", "moderators", params={"user_id": f"eq.{m.id}"}))

    # New files in the same slots, never sent (the person then asks as a company).
    assert upload(p, "document.jpg", JPEG_B).status_code == 200
    assert upload(p, "selfie.png", PNG_B, "image/png").status_code == 200
    assert stored_path(f"{p.id}/document.jpg") != old_document
    for link, newer in ((doc_link, JPEG_B), (selfie_link, PNG_B)):
        got = fetch_signed(link)
        assert got.status_code != 200 and got.content != newer, (got.status_code, got.content[:40])
    assert ok(company_request(p)) == "pending"
    assert fetch_signed(selfie_link).status_code != 200


# ----------------------------------------------------------------------------
# every upload route is checked
# ----------------------------------------------------------------------------

def test_an_upload_token_made_while_the_folder_was_open_is_refused_once_it_is_sent():
    p = person("Jana Token")
    # Made while the folder was empty and open: a back side and a second ID photo.
    back = upload_token(p, f"{p.id}/{stored_name('document-back.jpg')}")
    second = upload_token(p, f"{p.id}/{stored_name('document.png')}")
    assert upload(p, "document.jpg").status_code == 200
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    assert ok(request(p, "person", legal_name="Jana Token")) == "pending"
    for url, data, mime in ((back, JPEG_A, "image/jpeg"), (second, PNG, "image/png")):
        r = put_with_token(url, data, mime)
        assert r.status_code in (400, 403), r.text
        assert message(r).startswith("folder_closed"), r.text
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg", f"{p.id}/selfie.png"]


def test_an_upload_token_is_held_to_one_file_per_slot_and_the_daily_limit():
    p = person("Jana Limit")
    second = upload_token(p, f"{p.id}/{stored_name('document.png')}")
    assert upload(p, "document.jpg").status_code == 200
    r = put_with_token(second, PNG, "image/png")
    assert r.status_code in (400, 403) and message(r).startswith("slot_taken"), r.text
    assert objects(f"{p.id}/") == [f"{p.id}/document.jpg"]

    # A token made before the daily limit was reached is refused after it.
    q = person("Jana Denni")
    late = upload_token(q, f"{q.id}/{stored_name('selfie.jpg')}")
    for _ in range(10):
        assert upload(q, "document.jpg").status_code == 200
        assert remove(q, "document.jpg").status_code == 200
    r = put_with_token(late, JPEG_A)
    assert r.status_code in (400, 403) and message(r).startswith("rate_limit"), r.text
    assert objects(f"{q.id}/") == []


def test_a_moderator_s_upload_token_is_refused_during_the_upload_block():
    m = make_moderator(person("Mira Token"))
    url = upload_token(m, f"{m.id}/{stored_name('document.jpg')}")
    p = pending_person()
    assert ok(open_documents(m, p)) is None
    r = put_with_token(url, JPEG_A)
    assert r.status_code in (400, 403) and message(r).startswith("moderator_block"), r.text
    # An ordinary upload says why too, so the website can tell the moderator.
    r = upload(m, "selfie.jpg")
    assert r.status_code in (400, 403) and message(r).startswith("moderator_block"), r.text
    assert objects(f"{m.id}/") == []


def test_the_upload_block_follows_looks_and_person_decisions_only():
    m = make_moderator(person("Mira Firemni"))
    e = person("Firma Test")
    assert ok(company_request(e)) == "pending"
    assert ok(decide(m, e, "verify")) == "verified"
    # A company's request never opens any file, so it doesn't block.
    assert upload(m, "document.jpg").status_code == 200

    p = pending_person()
    assert ok(decide(m, p, "reject", reason="Rozmazane")) == "rejected"
    r = upload(m, "selfie.png", PNG, "image/png")
    assert r.status_code in (400, 403) and message(r).startswith("moderator_block"), r.text
    backdate_log(m, p, "verification", "16 minutes")
    assert upload(m, "selfie.png", PNG, "image/png").status_code == 200


# ----------------------------------------------------------------------------
# files a decision covered
# ----------------------------------------------------------------------------

def test_a_rename_does_not_bring_back_approved_files_not_yet_deleted():
    p = person_with_documents("Jana Prejmenovana")
    assert ok(request(p, "person", legal_name="Jana Prejmenovana")) == "pending"
    m = moderator()
    assert ok(open_documents(m, p)) is None
    assert ok(decide(m, p, "verify", legal_name="Jana Prejmenovana", adult=True)) == "verified"
    # The moderator page didn't delete them (closed tab), and the clean-up hasn't run.
    assert due_hours(p, "document.jpg") < 1
    set_full_name(p, "Jana Nova")
    assert my_row(p)["state"] == "pending"
    assert due_hours(p, "document.jpg") < 1 and due_hours(p, "selfie.png") < 1

    other = moderator()
    row = queued(other, p)
    assert row["documents"] == [] and row["waiting_for_documents"] is True
    assert hint(open_documents(other, p)) == "no_documents"
    assert hint(decide(other, p, "verify", legal_name="Jana Nova", adult=True)) == "documents_missing"
    # The person's own folder shows only what counts for the new check.
    r = S.post(f"{URL}/storage/v1/object/list/{BUCKET}",
               headers={**_user_headers(p), "Content-Type": "application/json"}, json={"prefix": p.id})
    assert ok(r) == []

    # New files make the request whole again.
    assert upload(p, "document.jpg").status_code == 200
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    row = queued(other, p)
    assert len(row["documents"]) == 2 and row["waiting_for_documents"] is False
    assert ok(open_documents(other, p)) is None
    assert ok(decide(other, p, "verify", legal_name="Jana Nova", adult=True)) == "verified"


def test_a_company_decision_opens_no_file_once_a_person_request_follows():
    e = person_with_documents("Petra Firemni")
    old = stored_objects(f"{e.id}/")
    assert len(old) == 2
    assert ok(company_request(e)) == "pending"
    m = moderator()
    assert ok(decide(m, e, "verify")) == "verified"
    # New files, then a person request within the 15 minutes after the decision.
    assert upload(e, "document.png", PNG, "image/png").status_code == 200
    assert upload(e, "selfie.jpg").status_code == 200
    assert ok(request(e, "person", legal_name="Petra Firemni")) == "pending"
    new = [p for p in stored_objects(f"{e.id}/") if p not in old]
    assert len(new) == 2
    # The company decision opens neither the never-sent old files nor the new ones.
    for path in old + new:
        r = S.post(f"{URL}/storage/v1/object/sign/{BUCKET}/{path}",
                   headers={**_user_headers(m), "Content-Type": "application/json"}, json={"expiresIn": 60})
        assert r.status_code in (400, 403, 404), (path, r.text)
    r = S.post(f"{URL}/storage/v1/object/list/{BUCKET}",
               headers={**_user_headers(m), "Content-Type": "application/json"}, json={"prefix": e.id})
    assert ok(r) == []


def test_files_of_a_rejected_request_cannot_be_sent_again():
    p = pending_person("Jana Zamitnuta")
    m = moderator()
    assert ok(decide(m, p, "reject", reason="Rozmazane")) == "rejected"
    assert due_hours(p, "document.jpg") < 1
    assert hint(request(p, "person", legal_name="Jana Zamitnuta")) == "documents_missing"
    assert due_hours(p, "document.jpg") < 1
    # Files uploaded after the decision can.
    assert upload(p, "document.jpg").status_code == 200
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    assert ok(request(p, "person", legal_name="Jana Zamitnuta")) == "pending"
    row = queued(moderator(), p)
    assert len(row["documents"]) == 2


def test_a_lone_file_after_a_rename_goes_a_day_after_the_upload():
    p = pending_person("Jana Castecna")
    m = moderator()
    assert ok(decide(m, p, "verify", legal_name="Jana Castecna", adult=True)) == "verified"
    for path in stored_objects(f"{p.id}/"):
        assert S.delete(f"{URL}/storage/v1/object/{BUCKET}/{path}", headers=_user_headers(m)).status_code == 200
    set_full_name(p, "Jana Jina")
    assert upload(p, "document.jpg").status_code == 200
    assert abs(due_hours(p, "document.jpg") - 24) < 0.01
    # Once the selfie is there too, a moderator has them: kept until the decision.
    assert upload(p, "selfie.png", PNG, "image/png").status_code == 200
    assert due_hours(p, "document.jpg") == 720.0


# ----------------------------------------------------------------------------
# the clean-up job
# ----------------------------------------------------------------------------

def _db_as_admin(sql):
    out = subprocess.run(["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", DB_CONTAINER,
                          "psql", "-X", "-qtA", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1",
                          "-U", "supabase_admin", "-d", "postgres", "-c", sql],
                         capture_output=True, text=True, check=True)
    return out.stdout.strip(), out.stderr


@pytest.mark.usefixtures("runs_the_clean_up")
def test_the_clean_up_finds_pg_net_even_with_an_unrelated_http_delete():
    """The check for pg_net looks for net.http_delete by name, so another function of
    that name (here one that shares no parameters with pg_net's) doesn't hide it.
    One that shares pg_net's defaulted parameters would make the call itself
    ambiguous ("function ... is not unique"); no pg_net release ships such a pair."""
    if _db_scalar("select count(*) from pg_extension where extname = 'pg_net'") != "1":
        return
    _db_scalar("delete from vault.secrets where name in ('gigvanta_service_key', 'gigvanta_storage_url')")
    out, err = _db_as_admin(
        "begin;"
        "create function net.http_delete(p_only_a_test integer) returns bigint language sql as 'select 0::bigint';"
        "select private.purge_id_documents_http();"
        "rollback;")
    assert "pg_net (net.http_delete) is missing" not in err, err
    assert "a Vault secret is missing" in err, err
    out, err = _db_with_notices("select private.purge_id_documents_http()")
    assert "a Vault secret is missing" in err, err


def test_the_new_helpers_are_private():
    def can(role, fn):
        return _db_scalar(f"select has_function_privilege('{role}', '{fn}', 'execute')")

    for fn in ("private.id_upload_refusal(uuid, text)", "private.current_id_documents(uuid)",
               "private.id_documents_check_upload()"):
        assert (can("anon", fn), can("authenticated", fn)) == ("f", "f"), fn
    # The storage policies call these as the signed-in user; they tell nothing about anyone's files.
    for fn in ("private.id_document_slot(text)", "private.id_document_current(uuid, timestamp with time zone)"):
        assert (can("anon", fn), can("authenticated", fn)) == ("f", "t"), fn
    assert rpc("id_upload_refusal", {"p": str(uuid.uuid4()), "p_name": None}, moderator()).status_code == 404
