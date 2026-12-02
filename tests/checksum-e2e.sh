#!/usr/bin/env bash
# FR-24: snapshot/change batches carry a checksum and the consumer rejects
# corrupted batches. The proxy mutates a row or strips the checksum.
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
PID=""
PROXIES=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  for p in $PROXIES; do kill "$p" 2>/dev/null || true; done
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  for p in $PROXIES; do wait "$p" 2>/dev/null || true; done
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
    echo "usage: checksum-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

PORT=$(free_port)
printf '%s\nport=%s\ntoken=secret\n' "$SOURCE_KEYS" "$PORT" >"$T/provider.conf"
"$EXE" serve "$T/provider.conf" >"$T/provider.out" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$T/provider.out" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$T/provider.out" || { cat "$T/provider.out"; exit 1; }

AUTH='Authorization: Bearer secret'

verify_body() {
  python3 - "$1" <<'PY'
import hashlib, json, sys
body = sys.argv[1]
parsed = json.loads(body)
checksum = parsed["checksum"]
unsigned = body[:body.rfind(',"checksum":"')] + "}"
if hashlib.sha256(unsigned.encode()).hexdigest() != checksum:
    raise SystemExit("checksum does not cover the body")
print(checksum)
PY
}

SNAP=$(curl -sS -H "$AUTH" \
  "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10")
verify_body "$SNAP" >/dev/null
CHANGES=$(curl -sS -H "$AUTH" \
  "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=0&limit=10")
verify_body "$CHANGES" >/dev/null

sync_result() {
  local port="$1" sink="$2" extra="$3"
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n%s\n' \
    "$sink" "$port" "$extra" >"$T/sink.conf"
  "$EXE" sync-config "$T/sink.conf" 2>&1 || true
}

OUT=$(sync_result "$PORT" "$T/clean.db" "")
printf '%s\n' "$OUT" | grep -q 'sync ok'
[ "$("$EXE" dump-config "$T/sink.conf" | grep -c "|")" = "2" ]

start_proxy() {
  local mode="$1" port="$2"
  python3 "$ROOT/tests/checksum-proxy.py" "http://127.0.0.1:$PORT" "$port" "$mode" &
  PROXIES="$PROXIES $!"
  for i in $(seq 1 50); do
    curl -sS -o /dev/null "http://127.0.0.1:$port/v1/health" 2>/dev/null && return 0
    sleep 0.1
  done
  echo "proxy ($mode) did not start"
  exit 1
}

CORRUPT_PORT=$(free_port)
start_proxy corrupt "$CORRUPT_PORT"
OUT=$(sync_result "$CORRUPT_PORT" "$T/corrupt.db" "")
printf '%s\n' "$OUT" | grep -q 'BATCH_CHECKSUM_INVALID'
[ "$("$EXE" dump-config "$T/corrupt.db" | grep -c "|")" = "0" ]

STRIP_PORT=$(free_port)
start_proxy strip "$STRIP_PORT"
OUT=$(sync_result "$STRIP_PORT" "$T/strip-required.db" "require_batch_checksum=1")
printf '%s\n' "$OUT" | grep -q 'BATCH_CHECKSUM_REQUIRED'
OUT=$(sync_result "$STRIP_PORT" "$T/strip-compat.db" "")
printf '%s\n' "$OUT" | grep -q 'sync ok'
[ "$("$EXE" dump-config "$T/sink.conf" | grep -c "|")" = "2" ]

echo "ok ($PROVIDER checksum)"
