#!/usr/bin/env bash
# Fresh footage: a separate local stack named "mkt" (never the live service),
# reset, filled with sample data, the website served from this checkout, and
# every screen captured into public/footage.
#
#   marketing/capture/run.sh
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MKT="$(cd "$HERE/.." && pwd)"
REPO="$(cd "$MKT/.." && pwd)"
export MICROWORK_STACK=mkt MICROWORK_GW_PORT=57321 MICROWORK_DB_PORT=57322 MICROWORK_AUTH_PORT=57331 \
       MICROWORK_REST_PORT=57332 MICROWORK_STORAGE_PORT=57333 MICROWORK_FAKE_RESEND_PORT=57334
WEB_PORT=${MARKETING_WEB_PORT:-8840}
"$REPO/supabase/dev/stack.sh" reset >&2
set -a; eval "$("$REPO/supabase/dev/stack.sh" env)"; set +a
SEED="$(mktemp)"; trap 'rm -f "$SEED"; [ -n "${SERVER:-}" ] && kill "$SERVER" 2>/dev/null || true' EXIT
node "$HERE/seed.mjs" > "$SEED"
python3 "$REPO/tests/web/serve.py" --port "$WEB_PORT" --signup-open >/dev/null 2>&1 &
SERVER=$!
for _ in $(seq 1 50); do curl -fsS -o /dev/null "http://127.0.0.1:$WEB_PORT/" && break; sleep 0.2; done
rm -rf "$MKT/public/footage"
node "$HERE/capture.mjs" --seed "$SEED" --base "http://127.0.0.1:$WEB_PORT/" --out "$MKT/public/footage"
