"""Shared set-up for the server tests.

Employer verification (the request and the ID uploads) is closed on the server
until the owner opens it (20261224100000_minor_privacy.sql); the tests open it
once for the whole run. The owner's switch refuses to open it on a stack
without the Vault secrets and a moderator (20261229000300_verification_ready.sql),
so the tests write the setting directly. test_minor_privacy.py closes it for a
moment to check the refusals, and opens it again.

The listing rules (20261229000000_listing_quality.sql: a long enough
description, a complete schedule, at least the minimum wage) are off for the
run, so the many tests that post a short job keep testing what they test;
test_listing_quality.py turns them on for its own tests.
"""
import pytest

from test_backend import _db_scalar, open_verification_on_the_test_stack


@pytest.fixture(scope="session", autouse=True)
def verification_open_for_the_tests():
    open_verification_on_the_test_stack()
    yield


@pytest.fixture(scope="session", autouse=True)
def listing_rules_off_for_the_tests():
    # trusted_after 0: no review of new employers' listings; youth_review off: jobs open to people
    # under 18 go live without a moderator too (test_listing_review.py turns both on for its own).
    _db_scalar("do $$ begin if to_regprocedure('public.set_listing_rules(boolean,integer,boolean)') is not null then "
               "perform public.set_listing_rules(false, 0, false); "
               "elsif to_regprocedure('public.set_listing_rules(boolean,integer)') is not null then "
               "perform public.set_listing_rules(false, 0); end if; end $$;")
    yield
