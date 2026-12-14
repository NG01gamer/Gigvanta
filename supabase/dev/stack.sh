#!/usr/bin/env bash
# Local Supabase-compatible dev stack for Gigvanta (Postgres + GoTrue + PostgREST
# + Storage + a tiny Kong-like gateway + a fake Resend). Usage: stack.sh {up|down|reset|env|status}
#
#   up     start everything (idempotent), apply new migrations, print env lines
#   down   stop and remove containers + network (all data is discarded)
#   reset  down + up (fresh database)
#   env    print SUPABASE_URL / SUPABASE_ANON_KEY / SUPABASE_SERVICE_KEY
#   status show container / gateway status
#
# CAPTCHA=1 with up/reset starts Auth with Cloudflare Turnstile switched on,
# using Cloudflare's always-pass test secret (sign-up, password sign-in and
# password reset then need a token; see supabase/README.md). Without it the
# check is off, as in supabase/config.toml. `up` keeps a running Auth as it is,
# so switch with `reset`.
#
# The fake Resend (fake_resend.py, container microwork-fake-resend) stands in
# for Resend's email API: it records what the database's email job posts and
# answers as a test tells it. Inside the stack it is
# http://microwork-fake-resend:8025; from the host 127.0.0.1:54334. It never
# sends an email.
#
# Images come from public.ecr.aws (Docker Hub is not needed); missing ones are pulled.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
# MICROWORK_STACK names a second, independent stack (its own containers,
# network and run folder) so two checkouts can test at once; give it its own
# MICROWORK_*_PORT values too. Inside each stack the containers also answer to
# the default names (microwork-db, microwork-storage, ...), so URLs stored in
# the database work in either.
STACK=${MICROWORK_STACK:-microwork}
RUN="$HERE/.run"
[ "$STACK" = microwork ] || RUN="$HERE/.run-$STACK"
MIGRATIONS="$ROOT/migrations"

PG_IMAGE=public.ecr.aws/supabase/postgres:15.8.1.020
AUTH_IMAGE=public.ecr.aws/supabase/gotrue:v2.164.0
REST_IMAGE=public.ecr.aws/supabase/postgrest:v12.2.3
# The Storage API version the hosted project reports at /storage/v1/version.
STORAGE_IMAGE=public.ecr.aws/supabase/storage-api:v1.100.1
FAKE_RESEND_IMAGE=public.ecr.aws/docker/library/python:3.12-alpine

NET="$STACK-dev"
DB="$STACK-db"
AUTH="$STACK-auth"
REST="$STACK-rest"
STORAGE="$STACK-storage"
FAKE_RESEND="$STACK-fake-resend"

DB_PORT=${MICROWORK_DB_PORT:-54322}       # host port for psql access
AUTH_PORT=${MICROWORK_AUTH_PORT:-54331}   # GoTrue  (container 9999)
REST_PORT=${MICROWORK_REST_PORT:-54332}   # PostgREST (container 3000)
STORAGE_PORT=${MICROWORK_STORAGE_PORT:-54333}  # Storage API (container 5000)
GW_PORT=${MICROWORK_GW_PORT:-54321}       # gateway = SUPABASE_URL
FAKE_RESEND_PORT=${MICROWORK_FAKE_RESEND_PORT:-54334}  # fake Resend (container 8025)

PG_PASSWORD=postgres   # dev only
export MICROWORK_DEV_JWT_SECRET="${MICROWORK_DEV_JWT_SECRET:-microwork-local-dev-jwt-secret-not-for-production-0123456789}"
JWT_SECRET="$MICROWORK_DEV_JWT_SECRET"

log() { echo "[stack] $*" >&2; }
die() { echo "[stack] ERROR: $*" >&2; exit 1; }

ensure_docker() {
  if ! docker info >/dev/null 2>&1; then
    log "docker daemon not reachable, starting dockerd ..."
    mkdir -p "$RUN"
    (nohup dockerd >"$RUN/dockerd.log" 2>&1 &)
    for _ in $(seq 1 60); do docker info >/dev/null 2>&1 && break; sleep 1; done
    docker info >/dev/null 2>&1 || die "dockerd did not start (see $RUN/dockerd.log)"
  fi
  for img in "$PG_IMAGE" "$AUTH_IMAGE" "$REST_IMAGE" "$STORAGE_IMAGE" "$FAKE_RESEND_IMAGE"; do
    docker image inspect "$img" >/dev/null 2>&1 && continue
    local try
    for try in 1 2 3 4; do   # public.ecr.aws sometimes refuses or throttles a pull
      docker pull -q "$img" >/dev/null && continue 2
      log "pulling $img failed (attempt $try), retrying ..."; sleep $((try * 10))
    done
    die "image $img couldn't be pulled"
  done
}

running() { [ "$(docker inspect -f '{{.State.Running}}' "$1" 2>/dev/null || echo false)" = true ]; }

psql_db() {  # psql inside the db container as the `postgres` role (like the Supabase SQL editor)
  docker exec -i -e PGPASSWORD="$PG_PASSWORD" -e PGOPTIONS="-c client_min_messages=warning" "$DB" \
    psql -v ON_ERROR_STOP=1 -X -q -h 127.0.0.1 -U postgres -d postgres "$@"
}

wait_for() {  # wait_for <desc> <seconds> <command...>
  local desc=$1 secs=$2; shift 2
  for _ in $(seq 1 "$secs"); do "$@" >/dev/null 2>&1 && return 0; sleep 1; done
  die "timed out waiting for $desc"
}

start_db() {
  if running "$DB"; then return; fi
  docker rm -f "$DB" >/dev/null 2>&1 || true
  mkdir -p "$RUN"
  # Dev-only role passwords (the image creates the roles without passwords).
  cat >"$RUN/99-dev-roles.sql" <<SQL
alter role authenticator with login password '$PG_PASSWORD';
alter role supabase_auth_admin with login password '$PG_PASSWORD';
alter role supabase_storage_admin with login password '$PG_PASSWORD';
alter role postgres with password '$PG_PASSWORD';
SQL
  log "starting postgres ($PG_IMAGE)"
  docker run -d --name "$DB" --network "$NET" --network-alias microwork-db \
    -e POSTGRES_PASSWORD="$PG_PASSWORD" \
    -e JWT_SECRET="$JWT_SECRET" \
    -p "127.0.0.1:$DB_PORT:5432" \
    -v "$RUN/99-dev-roles.sql:/docker-entrypoint-initdb.d/init-scripts/99-dev-roles.sql:ro" \
    "$PG_IMAGE" postgres -c config_file=/etc/postgresql/postgresql.conf >/dev/null
  # TCP on 127.0.0.1 only comes up after the init scripts have finished.
  wait_for "postgres" 180 docker exec -e PGPASSWORD="$PG_PASSWORD" "$DB" \
    psql -X -h 127.0.0.1 -U postgres -d postgres -c "select 1"
  # Verify (rather than assume) that the image created the Supabase roles.
  local missing
  missing=$(psql_db -At -c "select string_agg(r, ',') from unnest(array['anon','authenticated','service_role','authenticator','supabase_auth_admin','supabase_storage_admin']) r where not exists (select 1 from pg_roles where rolname = r)")
  [ -z "$missing" ] || die "postgres image did not create roles: $missing"
  log "postgres ready; Supabase roles present"
}

start_auth() {
  if running "$AUTH"; then return; fi
  docker rm -f "$AUTH" >/dev/null 2>&1 || true
  local captcha=()
  if [ "${CAPTCHA:-0}" = 1 ]; then
    # Cloudflare's public test secret: every token passes (needs Cloudflare on the network).
    captcha=(-e GOTRUE_SECURITY_CAPTCHA_ENABLED=true -e GOTRUE_SECURITY_CAPTCHA_PROVIDER=turnstile
             -e GOTRUE_SECURITY_CAPTCHA_SECRET=1x0000000000000000000000000000000AA)
    log "starting gotrue ($AUTH_IMAGE) with the Turnstile bot check ON (test secret)"
  else
    log "starting gotrue ($AUTH_IMAGE)"
  fi
  docker run -d --name "$AUTH" --network "$NET" --network-alias microwork-auth -p "127.0.0.1:$AUTH_PORT:9999" \
    ${captcha[@]+"${captcha[@]}"} \
    -e GOTRUE_API_HOST=0.0.0.0 -e GOTRUE_API_PORT=9999 \
    -e API_EXTERNAL_URL="http://127.0.0.1:$GW_PORT/auth/v1" \
    -e GOTRUE_DB_DRIVER=postgres \
    -e GOTRUE_DB_DATABASE_URL="postgres://supabase_auth_admin:$PG_PASSWORD@$DB:5432/postgres" \
    -e GOTRUE_SITE_URL="http://127.0.0.1:3000" \
    -e GOTRUE_URI_ALLOW_LIST="*" \
    -e GOTRUE_DISABLE_SIGNUP=false \
    -e GOTRUE_JWT_ADMIN_ROLES=service_role \
    -e GOTRUE_JWT_AUD=authenticated \
    -e GOTRUE_JWT_DEFAULT_GROUP_NAME=authenticated \
    -e GOTRUE_JWT_EXP=3600 \
    -e GOTRUE_JWT_SECRET="$JWT_SECRET" \
    -e GOTRUE_EXTERNAL_EMAIL_ENABLED=true \
    -e GOTRUE_MAILER_AUTOCONFIRM=true \
    -e GOTRUE_EXTERNAL_PHONE_ENABLED=false \
    -e GOTRUE_EXTERNAL_ANONYMOUS_USERS_ENABLED=false \
    -e GOTRUE_PASSWORD_MIN_LENGTH=8 \
    -e GOTRUE_MAILER_OTP_LENGTH=8 \
    -e GOTRUE_MAILER_OTP_EXP=900 \
    -e GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_REAUTHENTICATION=true \
    -e GOTRUE_RATE_LIMIT_EMAIL_SENT=100000 \
    -e GOTRUE_RATE_LIMIT_TOKEN_REFRESH=100000 \
    -e GOTRUE_RATE_LIMIT_VERIFY=100000 \
    -e GOTRUE_RATE_LIMIT_OTP=100000 \
    -e GOTRUE_LOG_LEVEL=warn \
    "$AUTH_IMAGE" >/dev/null
  # /health answers once GoTrue has run its auth-schema migrations.
  wait_for "gotrue" 120 curl -fsS "http://127.0.0.1:$AUTH_PORT/health"
  log "gotrue ready (auth schema migrated)"
}

start_storage() {
  # Storage runs its own migrations on the `storage` schema when it starts, so
  # it comes before ours (they may create policies on storage.objects).
  if running "$STORAGE"; then return; fi
  docker rm -f "$STORAGE" >/dev/null 2>&1 || true
  # A database created before Storage was part of the stack has no password
  # for this role yet; setting it again is harmless. The role is reserved, so
  # this needs the image's superuser (`postgres` may not change it).
  docker exec -i "$DB" psql -v ON_ERROR_STOP=1 -X -q -h 127.0.0.1 -U supabase_admin -d postgres \
    -c "alter role supabase_storage_admin with login password '$PG_PASSWORD'" >/dev/null
  local anon service
  anon=$(python3 "$HERE/gateway.py" keys | sed -n 's/^SUPABASE_ANON_KEY=//p')
  service=$(python3 "$HERE/gateway.py" keys | sed -n 's/^SUPABASE_SERVICE_KEY=//p')
  log "starting storage ($STORAGE_IMAGE)"
  # Files live inside the container (file backend), so `down` discards them
  # together with the database.
  docker run -d --name "$STORAGE" --network "$NET" --network-alias microwork-storage -p "127.0.0.1:$STORAGE_PORT:5000" \
    -e ANON_KEY="$anon" \
    -e SERVICE_KEY="$service" \
    -e PGRST_JWT_SECRET="$JWT_SECRET" \
    -e DATABASE_URL="postgres://supabase_storage_admin:$PG_PASSWORD@$DB:5432/postgres" \
    -e STORAGE_BACKEND=file \
    -e FILE_STORAGE_BACKEND_PATH=/var/lib/storage \
    -e TENANT_ID=stub \
    -e REGION=local \
    -e GLOBAL_S3_BUCKET=stub \
    -e FILE_SIZE_LIMIT=52428800 \
    "$STORAGE_IMAGE" >/dev/null
  # /status answers once Storage has migrated its schema.
  wait_for "storage" 120 curl -fsS "http://127.0.0.1:$STORAGE_PORT/status"
  log "storage ready"
}

fake_resend_stamp() { sha256sum "$HERE/fake_resend.py" | cut -d' ' -f1; }

start_fake_resend() {
  # A container started from an older fake_resend.py is replaced.
  if running "$FAKE_RESEND" && [ "$(docker inspect -f '{{index .Config.Labels "gigvanta.stamp"}}' "$FAKE_RESEND" \
       2>/dev/null)" = "$(fake_resend_stamp)" ]; then
    return
  fi
  docker rm -f "$FAKE_RESEND" >/dev/null 2>&1 || true
  log "starting the fake Resend ($FAKE_RESEND_IMAGE)"
  docker run -d --name "$FAKE_RESEND" --network "$NET" --network-alias microwork-fake-resend -p "127.0.0.1:$FAKE_RESEND_PORT:8025" \
    --label "gigvanta.stamp=$(fake_resend_stamp)" \
    -v "$HERE/fake_resend.py:/fake_resend.py:ro" \
    "$FAKE_RESEND_IMAGE" python /fake_resend.py 8025 >/dev/null
  wait_for "fake Resend" 30 curl -fsS "http://127.0.0.1:$FAKE_RESEND_PORT/_fake/requests"
  log "fake Resend ready"
}

apply_migrations() {
  # GoTrue must have migrated auth.users before our trigger on it is created.
  # Applied files are recorded in private.dev_migrations, so `up` on an existing
  # database applies only the files added since (in file-name order).
  local had_table
  had_table=$(psql_db -At -c "select to_regclass('private.dev_migrations') is not null")
  psql_db -c "create schema if not exists private; revoke all on schema private from public;
    create table if not exists private.dev_migrations(name text primary key, applied_at timestamptz not null default now());
    revoke all on private.dev_migrations from public;" >/dev/null
  if [ "$had_table" != t ]; then
    # Databases created before this tracking existed: record what the old
    # script had already applied, so it isn't run a second time.
    psql_db -c "insert into private.dev_migrations(name)
      select '20261202000000_microwork.sql' where to_regclass('public.profiles') is not null
      union all
      select '20261202010000_canonical_values.sql'
        where exists (select 1 from pg_constraint where conname = 'jobs_category_canonical')
      on conflict do nothing" >/dev/null
  fi
  local f n count=0
  for f in "$MIGRATIONS"/*.sql; do
    [ -e "$f" ] || continue
    n=$(basename "$f")
    [[ "$n" =~ ^[A-Za-z0-9_.-]+$ ]] || die "unexpected migration file name: $n"
    [ "$(psql_db -At -c "select 1 from private.dev_migrations where name = '$n'")" = 1 ] && continue
    log "applying $n"
    # The file and its tracking row go in one transaction: all or nothing.
    { cat "$f"; printf '\n;\ninsert into private.dev_migrations(name) values (%s);\n' "'$n'"; } \
      | psql_db -1 -f - >/dev/null || die "migration $n failed (stack.sh reset starts from a fresh database)"
    count=$((count + 1))
  done
  [ "$count" -gt 0 ] || log "migrations up to date"
}

start_rest() {
  if running "$REST"; then
    docker exec "$DB" true && psql_db -c "notify pgrst, 'reload schema'" >/dev/null
    return
  fi
  docker rm -f "$REST" >/dev/null 2>&1 || true
  log "starting postgrest ($REST_IMAGE)"
  docker run -d --name "$REST" --network "$NET" --network-alias microwork-rest -p "127.0.0.1:$REST_PORT:3000" \
    -e PGRST_DB_URI="postgres://authenticator:$PG_PASSWORD@$DB:5432/postgres" \
    -e PGRST_DB_SCHEMAS=public \
    -e PGRST_DB_ANON_ROLE=anon \
    -e PGRST_JWT_SECRET="$JWT_SECRET" \
    -e PGRST_DB_USE_LEGACY_GUCS=false \
    -e PGRST_APP_SETTINGS_JWT_SECRET="$JWT_SECRET" \
    -e PGRST_APP_SETTINGS_JWT_EXP=3600 \
    -e PGRST_DB_MAX_ROWS=1000 \
    "$REST_IMAGE" >/dev/null
  wait_for "postgrest" 60 curl -fsS "http://127.0.0.1:$REST_PORT/"
  log "postgrest ready"
}

gw_pid() { [ -f "$RUN/gateway.pid" ] && kill -0 "$(cat "$RUN/gateway.pid")" 2>/dev/null && cat "$RUN/gateway.pid"; }

gw_stamp() {  # what the running gateway was started with: its code and its upstreams
  { cat "$HERE/gateway.py"; echo "$AUTH_PORT $REST_PORT $STORAGE_PORT $GW_PORT"; } | sha256sum | cut -d' ' -f1
}

start_gateway() {
  local pid
  if pid=$(gw_pid); then
    # A gateway started from an older gateway.py (for example one without the
    # Storage route) is replaced, so `up` brings a running stack up to date.
    [ "$(cat "$RUN/gateway.stamp" 2>/dev/null)" = "$(gw_stamp)" ] && return
    log "gateway changed, restarting it"
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 20); do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
  fi
  log "starting gateway on 127.0.0.1:$GW_PORT"
  mkdir -p "$RUN"   # db/auth/rest may already run from an earlier checkout
  AUTH_UPSTREAM="http://127.0.0.1:$AUTH_PORT" REST_UPSTREAM="http://127.0.0.1:$REST_PORT" \
    STORAGE_UPSTREAM="http://127.0.0.1:$STORAGE_PORT" \
    nohup python3 "$HERE/gateway.py" serve --host 127.0.0.1 --port "$GW_PORT" \
    >"$RUN/gateway.log" 2>&1 &
  echo $! >"$RUN/gateway.pid"
  gw_stamp >"$RUN/gateway.stamp"
  local anon
  anon=$(python3 "$HERE/gateway.py" keys | sed -n 's/^SUPABASE_ANON_KEY=//p')
  wait_for "gateway" 30 curl -fsS -H "apikey: $anon" "http://127.0.0.1:$GW_PORT/auth/v1/health"
}

print_env() {
  echo "SUPABASE_URL=http://127.0.0.1:$GW_PORT"
  echo "MICROWORK_STACK=$STACK"
  echo "MICROWORK_DB_CONTAINER=$DB"
  echo "MICROWORK_AUTH_CONTAINER=$AUTH"
  echo "MICROWORK_FAKE_RESEND_PORT=$FAKE_RESEND_PORT"
  python3 "$HERE/gateway.py" keys
}

cmd_up() {
  ensure_docker
  docker network inspect "$NET" >/dev/null 2>&1 || docker network create "$NET" >/dev/null
  start_fake_resend
  start_db
  start_auth
  start_storage
  apply_migrations
  start_rest
  start_gateway
  log "stack is up"
  print_env
}

cmd_down() {
  if pid=$(gw_pid); then kill "$pid" 2>/dev/null || true; fi
  rm -f "$RUN/gateway.pid" "$RUN/gateway.stamp"
  if docker info >/dev/null 2>&1; then
    docker rm -f "$FAKE_RESEND" "$STORAGE" "$REST" "$AUTH" "$DB" >/dev/null 2>&1 || true
    docker network rm "$NET" >/dev/null 2>&1 || true
  fi
  log "stack is down"
}

cmd_status() {
  for c in "$DB" "$AUTH" "$REST" "$STORAGE" "$FAKE_RESEND"; do
    printf '%-21s %s\n' "$c" "$(running "$c" && echo running || echo stopped)"
  done
  if running "$AUTH"; then
    printf '%-21s %s\n' captcha "$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$AUTH" \
      | grep -qx GOTRUE_SECURITY_CAPTCHA_ENABLED=true && echo on || echo off)"
  fi
  printf '%-21s %s\n' gateway "$(gw_pid >/dev/null && echo running || echo stopped)"
}

case "${1:-}" in
  up) cmd_up ;;
  down) cmd_down ;;
  reset) cmd_down; cmd_up ;;
  env) print_env ;;
  status) cmd_status ;;
  *) echo "usage: $0 {up|down|reset|env|status}" >&2; exit 2 ;;
esac
