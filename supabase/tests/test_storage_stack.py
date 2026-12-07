"""Storage in the local stack: `/storage/v1` goes through the gateway to the
Storage API, as on a hosted project, so upload tests can run locally.

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import uuid

from test_backend import worker, URL, ANON, SERVICE, S


def _service_headers():
    return {"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}"}


def test_storage_route_answers_through_the_gateway():
    r = S.get(f"{URL}/storage/v1/bucket", headers=_service_headers())
    assert r.status_code == 200, r.text
    assert isinstance(r.json(), list)

    # A browser upload sends x-upsert (and may send cache-control), so the
    # preflight must allow both.
    r = S.options(f"{URL}/storage/v1/object/x", headers={
        "Origin": "http://127.0.0.1:3000",
        "Access-Control-Request-Method": "POST",
        "Access-Control-Request-Headers": "authorization, apikey, content-type, x-upsert",
    })
    assert r.status_code in (200, 204), r.text
    allowed = {h.strip().lower() for h in r.headers.get("Access-Control-Allow-Headers", "").split(",")}
    assert {"x-upsert", "cache-control"} <= allowed


def test_storage_needs_an_api_key_like_the_other_routes():
    r = S.get(f"{URL}/storage/v1/bucket")
    assert r.status_code == 401, r.text


def test_anon_key_cannot_create_a_bucket():
    # Storage applies row-level security to storage.buckets for every key
    # except the service key.
    r = S.post(f"{URL}/storage/v1/bucket", headers={"apikey": ANON, "Authorization": f"Bearer {ANON}"},
               json={"name": "anon-made", "public": False})
    assert r.status_code in (400, 401, 403), r.text


def test_files_go_up_and_come_back_through_the_gateway():
    """Upload, sign and fetch through the gateway, as the web does later; a
    signed-in user without a policy that allows it is refused."""
    bucket = f"stack-test-{uuid.uuid4().hex[:8]}"
    h = _service_headers()
    r = S.post(f"{URL}/storage/v1/bucket", headers=h, json={"name": bucket, "public": False})
    assert r.status_code == 200, r.text
    try:
        data = b"%PDF-1.4 test file"
        r = S.post(f"{URL}/storage/v1/object/{bucket}/a/test.pdf",
                   headers={**h, "Content-Type": "application/pdf"}, data=data)
        assert r.status_code == 200, r.text

        r = S.post(f"{URL}/storage/v1/object/sign/{bucket}/a/test.pdf", headers=h, json={"expiresIn": 60})
        assert r.status_code == 200, r.text
        signed = r.json()["signedURL"]
        r = S.get(f"{URL}/storage/v1{signed}", headers={"apikey": ANON})
        assert r.status_code == 200, r.text
        assert r.content == data

        u = worker()
        user_h = {"apikey": ANON, "Authorization": f"Bearer {u.token}"}
        r = S.post(f"{URL}/storage/v1/object/{bucket}/{u.id}/x.pdf",
                   headers={**user_h, "Content-Type": "application/pdf"}, data=data)
        assert r.status_code in (400, 403), r.text
        r = S.post(f"{URL}/storage/v1/object/sign/{bucket}/a/test.pdf", headers=user_h, json={"expiresIn": 60})
        assert r.status_code in (400, 403, 404), r.text
    finally:
        S.post(f"{URL}/storage/v1/bucket/{bucket}/empty", headers=h)
        S.delete(f"{URL}/storage/v1/bucket/{bucket}", headers=h)
