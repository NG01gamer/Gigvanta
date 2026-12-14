"""The password-reset code: 8 digits, and refused after 15 minutes.

supabase/config.toml sets otp_length = 8 and otp_expiry = 900, and the local
stack's Auth runs with the same values (supabase/dev/stack.sh,
GOTRUE_MAILER_OTP_LENGTH and GOTRUE_MAILER_OTP_EXP). The local stack sends no
email, so the code is read the way an operator can: Auth's admin
generate_link (service key) makes a recovery code exactly as /recover does.
How long it works is checked by moving the time it was sent.

The hosted project keeps its own dashboard values until the owner changes them
(supabase/templates/README.md); the website takes a code of 6 to 10 digits
and the desktop app sends whatever code is typed (the server checks it).

Start the stack first (`supabase/dev/stack.sh up`), as for test_backend.py.
"""
import re

from test_backend import URL, S, SERVICE, worker, _headers, _db_scalar


def recovery_code(email):
    r = S.post(f"{URL}/auth/v1/admin/generate_link",
               headers={"apikey": SERVICE, "Authorization": f"Bearer {SERVICE}", "Content-Type": "application/json"},
               json={"type": "recovery", "email": email})
    assert r.status_code == 200, r.text
    body = r.json()
    return body.get("email_otp") or body.get("properties", {}).get("email_otp")


def verify(email, code):
    return S.post(f"{URL}/auth/v1/verify", headers=_headers(prefer=None),
                  json={"type": "recovery", "email": email, "token": code})


def sent_minutes_ago(email, minutes):
    _db_scalar(f"update auth.users set recovery_sent_at = now() - interval '{minutes} minutes' "
               f"where email = '{email}'")


def test_a_reset_code_has_eight_digits_and_signs_in_once():
    w = worker()
    code = recovery_code(w.email)
    assert re.fullmatch(r"\d{8}", code), code
    r = verify(w.email, code)
    assert r.status_code == 200 and r.json().get("access_token"), r.text
    # Once only.
    assert verify(w.email, code).status_code in (400, 401, 403)


def test_a_reset_code_works_for_15_minutes_and_not_after():
    w = worker()
    code = recovery_code(w.email)
    sent_minutes_ago(w.email, 14)
    r = verify(w.email, code)
    assert r.status_code == 200 and r.json().get("access_token"), r.text

    code = recovery_code(w.email)
    sent_minutes_ago(w.email, 16)
    r = verify(w.email, code)
    assert r.status_code in (400, 401, 403), r.text
    assert r.json().get("error_code") == "otp_expired", r.text


def test_a_six_digit_guess_is_refused():
    w = worker()
    recovery_code(w.email)
    r = verify(w.email, "123456")
    assert r.status_code in (400, 401, 403), r.text
