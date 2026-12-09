"""Daily emails with new jobs for saved searches (20261217000500_search_alerts.sql).

The server keeps its own copy of Find work's filters (private.job_matches),
checked here against the same cases the website's filterJobs is checked
against (supabase/tests/fixtures/job_filter_cases.json).

Run against the local stack (`supabase/dev/stack.sh up`), like test_backend.py.
"""
import json
import os
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
FILE = "supabase/migrations/20261217000500_search_alerts.sql"
CASES = os.path.join(HERE, "fixtures", "job_filter_cases.json")
_PSQL = ["docker", "exec", "-i", "-e", "PGPASSWORD=postgres", "microwork-db", "psql", "-X", "-qtA",
         "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-U", "postgres", "-d", "postgres"]


def _db_stdin(sql):
    """One value from the dev database; the SQL goes in on stdin (it may be long)."""
    return subprocess.run(_PSQL, input=sql, capture_output=True, text=True, check=True).stdout.strip()


# ----------------------------------------------------------------------------
# the filters in SQL
# ----------------------------------------------------------------------------

def test_sql_and_browser_agree():
    with open(CASES, encoding="utf-8") as f:
        cases = json.load(f)
    tag = "$cases$"
    assert tag not in json.dumps(cases, ensure_ascii=False)
    got = json.loads(_db_stdin(
        "select jsonb_agg(private.job_matches(c -> 'filters', c -> 'job', c -> 'me', (c ->> 'today')::date) "
        "order by o) "
        f"from jsonb_array_elements({tag}{json.dumps(cases, ensure_ascii=False)}{tag}::jsonb) with ordinality x(c, o);"))
    wrong = [c["name"] for c, g in zip(cases, got) if g is not c["match"]]
    assert len(got) == len(cases) and wrong == []
