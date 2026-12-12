"""Shared set-up for the server tests.

Employer verification (the request and the ID uploads) is closed on the server
until the owner opens it (20261224100000_minor_privacy.sql); the tests open it
once for the whole run. test_minor_privacy.py closes it for a moment to check
the refusals, and opens it again.
"""
import pytest

from test_backend import _db_scalar


@pytest.fixture(scope="session", autouse=True)
def verification_open_for_the_tests():
    _db_scalar("do $$ begin if to_regprocedure('public.set_verification_open(boolean)') is not null then "
               "perform public.set_verification_open(true); end if; end $$;")
    yield
