#!/usr/bin/env bash
# FR-04 well-known discovery and FR-06 anonymous read with rate limiting.
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
PID=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"

case "$PROVIDER" in
  sqlite)
    "$EXE" seed "$SRC"
    SOURCE_KEYS="kind=sqlite
sqlite=$SRC"
    ;;
  postgres)
    export PGPASSWORD=seed
    psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS items CASCADE;
DROP TABLE IF EXISTS items_change_log CASCADE;
DROP FUNCTION IF EXISTS dbmesh_items_cdc() CASCADE;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INTEGER);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL
    SOURCE_KEYS="kind=postgres
host=127.0.0.1
dbport=5432
user=seed
password=seed
database=seed"
    ;;
  mysql)
    podman start seed-mysql >/dev/null 2>&1 || true
    podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
DROP TRIGGER IF EXISTS items_cdc_insert;
DROP TRIGGER IF EXISTS items_cdc_update;
DROP TRIGGER IF EXISTS items_cdc_delete;
DROP TABLE IF EXISTS items_change_log;
DROP TABLE IF EXISTS items;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INT);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL
    SOURCE_KEYS="kind=mysql
host=127.0.0.1
dbport=3307
user=seed
password=seed
database=seed"
    ;;
  *)
    echo "usage: public-read-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

start_provider() {
  local port="$1" extra="$2"
  printf '%s\nport=%s\ntoken=secret\n%s\n' "$SOURCE_KEYS" "$port" "$extra" >"$T/p.conf"
  "$EXE" serve "$T/p.conf" >"$T/p.out" 2>&1 &
  PID=$!
  for i in $(seq 1 50); do grep -q listening "$T/p.out" 2>/dev/null && return 0; sleep 0.1; done
  cat "$T/p.out"
  exit 1
}

stop_provider() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  PID=""
}

status_of() {
  local url="$1"
  shift
  curl -sS -o "$T/body" -w '%{http_code}' "$@" "$url"
}

# ------------------------------------------------- public read + discovery
PORT=$(free_port)
start_provider "$PORT" "access=public"

DISC=$(curl -sS "http://127.0.0.1:$PORT/.well-known/dbmesh.json")
printf '%s\n' "$DISC" | grep -q '"schema":"dbmesh/discovery/v1"'
printf '%s\n' "$DISC" | grep -q '"access":"public"'
printf '%s\n' "$DISC" | grep -q '"required":false'
printf '%s\n' "$DISC" | grep -q '"/v1/datasets/items/snapshot"'
MANIFEST=$(curl -sS "http://127.0.0.1:$PORT/v1/manifest")
printf '%s\n' "$MANIFEST" | grep -q '"access":"public"'
SCHEMA=$(curl -sS "http://127.0.0.1:$PORT/v1/datasets/items/schema")
printf '%s\n' "$SCHEMA" | grep -q '"name":"id"'
SNAP=$(curl -sS "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10")
printf '%s\n' "$SNAP" | grep -q '"row_count":2'
CHANGES=$(curl -sS "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=0&limit=10")
printf '%s\n' "$CHANGES" | grep -q '"changes":'
QUERY=$(curl -sS -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","columns":["id","name"],"limit":5}' \
  "http://127.0.0.1:$PORT/v1/query")
printf '%s\n' "$QUERY" | grep -q '"row_count":2'
printf '%s\n' "$QUERY" | grep -q '\[1,"alpha"\]'

WRITE_STATUS=$(status_of "http://127.0.0.1:$PORT/v1/operations" \
  -X POST -H 'Content-Type: application/json' \
  --data-binary '{"operation_id":"anon","type":"item.create","payload":{"id":9,"name":"x","price":"1"}}')
[ "$WRITE_STATUS" = "401" ]
METRICS_STATUS=$(status_of "http://127.0.0.1:$PORT/v1/metrics")
[ "$METRICS_STATUS" = "401" ]
stop_provider

# --------------------------------------------------------- rate limiting
PORT=$(free_port)
start_provider "$PORT" "access=public
rate_limit_per_minute=2
rate_limit_window_ms=60000"
[ "$(status_of "http://127.0.0.1:$PORT/v1/datasets/items/schema")" = "200" ]
[ "$(status_of "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10")" = "200" ]
LIMITED=$(curl -sS -D "$T/headers" -o "$T/body" -w '%{http_code}' \
  "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=0&limit=10")
[ "$LIMITED" = "429" ]
grep -qi '^Retry-After:' "$T/headers"
grep -q 'RATE_LIMITED' "$T/body"
stop_provider

# -------------------------------------- authenticated dataset stays closed
PORT=$(free_port)
start_provider "$PORT" "access=authenticated"
[ "$(status_of "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10")" = "401" ]
[ "$(status_of "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10" \
  -H 'Authorization: Bearer secret')" = "200" ]
DISC=$(curl -sS "http://127.0.0.1:$PORT/.well-known/dbmesh.json")
printf '%s\n' "$DISC" | grep -q '"required":true'
stop_provider

echo "ok ($PROVIDER public-read)"
