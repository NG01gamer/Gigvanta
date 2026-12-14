#!/usr/bin/env python3
"""Reads the production health report and decides whether the run fails.

    psql "$HEALTH_DB_URL" -XAt -c 'select private.health_report()' | python3 supabase/tools/health_check.py

The report (private.health_report(), 20261227100000_health_report.sql) holds
counts only. Exit code:
  0  every safety count is 0 (watch counts and an open pg_net queue only warn)
  1  a safety count is not 0, or the report is missing, malformed or of an
     unknown version (the check must never pass by accident)

Prints one line per count, in GitHub Actions' ::error:: / ::warning:: form
where it matters, so the run's summary names what is wrong. Never prints
anything but the report's own keys and numbers.
"""
import json
import sys

# Every safety count the workflow knows. A report without one of them fails:
# a count that silently disappears must not read as "0".
SAFETY = ("minors_public", "employers_unconfirmed_open_jobs", "reported_reviews_visible", "youth_jobs_outside_hours",
          "health_role_exposed")
# Reported only, until stage 5 holds youth jobs without times.
WATCH = ("youth_jobs_without_times",)

EXPLAIN = {
    "minors_public": "possible minors whose profile signed-out visitors can read",
    "employers_unconfirmed_open_jobs": "employers without a confirmed adult birth year who own an open job",
    "reported_reviews_visible": "visible reviews reported by 3 or more people",
    "youth_jobs_outside_hours": "open youth jobs outside the youth hours",
    "health_role_exposed": "things gigvanta_health can reach beyond the report while it can log in; "
                           "run select private.health_role_refresh() in the SQL editor",
    "youth_jobs_without_times": "open youth jobs that give no times",
}


def check(text):
    """(exit code, lines to print) for the report's text."""
    lines = []
    try:
        report = json.loads(text.strip())
    except (ValueError, AttributeError):
        return 1, ["::error::the health report is not JSON (did the query run?)"]
    if not isinstance(report, dict) or report.get("version") != 1:
        return 1, ["::error::unknown health report version: %r" % (report.get("version") if isinstance(report, dict)
                                                                     else None)]
    safety, watch = report.get("safety"), report.get("watch")
    if not isinstance(safety, dict) or not isinstance(watch, dict):
        return 1, ["::error::the health report has no safety or watch counts"]

    failed = False
    for key in SAFETY:
        n = safety.get(key)
        if not isinstance(n, int) or isinstance(n, bool) or n < 0:
            lines.append("::error::safety count %s is missing or not a number" % key)
            failed = True
        elif n:
            lines.append("::error::%s: %d (%s)" % (key, n, EXPLAIN[key]))
            failed = True
        else:
            lines.append("ok %s: 0" % key)
    for key in sorted(set(safety) - set(SAFETY)):
        # A count added to the database before this script knows it: still a failure if not 0.
        n = safety[key]
        if not isinstance(n, int) or isinstance(n, bool) or n:
            lines.append("::error::%s: %r (a safety count this check doesn't know yet)" % (key, n))
            failed = True
        else:
            lines.append("ok %s: 0" % key)
    for key in WATCH:
        n = watch.get(key)
        if isinstance(n, int) and not isinstance(n, bool) and n > 0:
            lines.append("::warning::%s: %d (%s; reported only)" % (key, n, EXPLAIN[key]))
        else:
            lines.append("watch %s: %s" % (key, n))
    if report.get("net_queue_readable") is not False:
        note = (report.get("notes") or {}).get("net_queue", "") if isinstance(report.get("notes"), dict) else ""
        lines.append("::warning::pg_net's request queue is still readable by PUBLIC, anon or authenticated "
                     "(%s). Keep the Resend key out of Vault until stage 4." % (note or "no note"))
    return (1 if failed else 0), lines


def main(argv):
    text = open(argv[1], encoding="utf-8").read() if len(argv) > 1 else sys.stdin.read()
    code, lines = check(text)
    for line in lines:
        print(line)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv))
