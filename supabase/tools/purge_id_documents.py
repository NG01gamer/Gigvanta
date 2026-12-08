#!/usr/bin/env python3
"""Deletes ID documents that are due for deletion (the backup clean-up).

The main clean-up is a daily job inside the database (pg_cron and pg_net, see
supabase/README.md, "Employer verification"). This script does the same from
outside, with the service key:

  1. closes verification requests nobody decided within 30 days
     (rpc/verification_expire_stale);
  2. lists the files that are due (rpc/verification_documents_to_purge);
  3. deletes them through the Storage API, 100 at a time;
  4. records the folders that are now empty (the housekeeping again).

It prints counts only, never file names, and exits with an error on any
failed request. Environment: SUPABASE_URL (https://<project>.supabase.co) and
SUPABASE_SERVICE_KEY. Without a service key it does nothing and exits 0.

Standard library only.
"""
import json
import os
import sys
import urllib.error
import urllib.request

BUCKET = "id-documents"
BATCH = 100
TIMEOUT = 60


class Failed(Exception):
    pass


def call(base, key, method, path, body=None):
    data = None if body is None else json.dumps(body).encode("utf-8")
    req = urllib.request.Request(f"{base}{path}", data=data, method=method, headers={
        "apikey": key,
        "Authorization": f"Bearer {key}",
        "Content-Type": "application/json",
        "Accept": "application/json",
    })
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
            raw = r.read()
    except urllib.error.HTTPError as e:
        # The status only: an error body may echo file names.
        raise Failed(f"{method} {path.split('?')[0]} failed with HTTP {e.code}") from None
    except urllib.error.URLError as e:
        raise Failed(f"{method} {path.split('?')[0]} failed: {e.reason}") from None
    return json.loads(raw) if raw.strip() else None


def main():
    base = os.environ.get("SUPABASE_URL", "").strip().rstrip("/")
    key = os.environ.get("SUPABASE_SERVICE_KEY", "").strip()
    if not key:
        print("The database job is the main clean-up; set SUPABASE_SERVICE_KEY to run this backup")
        return 0
    if not base.startswith(("https://", "http://")):
        print("Set SUPABASE_URL to the project's address, e.g. https://<project>.supabase.co", file=sys.stderr)
        return 2

    try:
        expired = call(base, key, "POST", "/rest/v1/rpc/verification_expire_stale", {})
        names = call(base, key, "POST", "/rest/v1/rpc/verification_documents_to_purge", {}) or []
        deleted = 0
        for i in range(0, len(names), BATCH):
            batch = names[i:i + BATCH]
            removed = call(base, key, "DELETE", f"/storage/v1/object/{BUCKET}", {"prefixes": batch}) or []
            deleted += len(removed)
        call(base, key, "POST", "/rest/v1/rpc/verification_expire_stale", {})
    except Failed as e:
        print(e, file=sys.stderr)
        return 1

    print(f"Requests expired: {expired}")
    print(f"Files due: {len(names)}")
    print(f"Files deleted: {deleted}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
