#!/usr/bin/env bash
# Manifest signing (HMAC-SHA256 and Ed25519) and consumer verification.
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
    echo "usage: manifest-signature-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

start_provider() {
  local conf="$1" out="$2"
  "$EXE" serve "$conf" >"$out" 2>&1 &
  PID=$!
  for i in $(seq 1 50); do grep -q listening "$out" 2>/dev/null && return 0; sleep 0.1; done
  cat "$out"
  exit 1
}

stop_provider() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  PID=""
}

write_conf() {
  local path="$1" port="$2" extra="$3"
  printf '%s\nport=%s\ntoken=secret\n%s\n' "$SOURCE_KEYS" "$port" "$extra" >"$path"
}

sync_ok() {
  local sink="$1" port="$2" extra="$3"
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n%s\n' \
    "$sink" "$port" "$extra" >"$T/sink.conf"
  local out
  out=$("$EXE" sync-config "$T/sink.conf" 2>&1) || { echo "$out"; return 1; }
  printf '%s\n' "$out" | grep -q 'sync ok'
  "$EXE" dump-config "$T/sink.conf" | grep -q '^1|alpha|10.00|1$'
}

sync_fails() {
  local sink="$1" port="$2" extra="$3" want="$4"
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n%s\n' \
    "$sink" "$port" "$extra" >"$T/sink.conf"
  local out
  out=$("$EXE" sync-config "$T/sink.conf" 2>&1) || true
  printf '%s\n' "$out" | grep -q "$want"
}

# ---------------------------------------------------------------- HMAC
PORT=$(free_port)
write_conf "$T/hmac.conf" "$PORT" "grant_secret=manifest-secret"
start_provider "$T/hmac.conf" "$T/hmac.out"

MANIFEST=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/manifest")
printf '%s\n' "$MANIFEST" | grep -q '"signature":"'
SIG=$(printf '%s' "$MANIFEST" | python3 -c \
  'import json,sys; print(json.load(sys.stdin)["signature"])')
[ "${#SIG}" = "64" ]

sync_ok "$T/sink-good.db" "$PORT" "grant_secret=manifest-secret"
sync_fails "$T/sink-bad.db" "$PORT" "grant_secret=wrong-secret" \
  "MANIFEST_SIGNATURE_INVALID"
sync_fails "$T/sink-req.db" "$PORT" "require_manifest_signature=1" \
  "MANIFEST_SIGNATURE_UNAVAILABLE"
stop_provider

# ------------------------------------------------------------ unsigned
PORT=$(free_port)
write_conf "$T/plain.conf" "$PORT" ""
start_provider "$T/plain.conf" "$T/plain.out"
PLAIN=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/manifest")
if printf '%s\n' "$PLAIN" | grep -q '"signature"'; then
  echo "unsigned provider emitted a signature"
  exit 1
fi
sync_fails "$T/sink-unsigned.db" "$PORT" \
  "grant_secret=manifest-secret
require_manifest_signature=1" "MANIFEST_SIGNATURE_REQUIRED"
stop_provider

# --------------------------------------------------------------- Ed25519
SEED1="9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
SEED2="4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb"
PUB1=$("$EXE" ed25519-pub "$SEED1")
PUB2=$("$EXE" ed25519-pub "$SEED2")

PORT=$(free_port)
write_conf "$T/ed.conf" "$PORT" "signature_scheme=ed25519
grant_public_key=$PUB1
grant_private_key=$SEED1"
start_provider "$T/ed.conf" "$T/ed.out"

MANIFEST=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/manifest")
SIG=$(printf '%s' "$MANIFEST" | python3 -c \
  'import json,sys; print(json.load(sys.stdin)["signature"])')
[ "${#SIG}" = "128" ]

sync_ok "$T/sink-ed.db" "$PORT" "signature_scheme=ed25519
grant_public_key=$PUB1"
sync_fails "$T/sink-ed-bad.db" "$PORT" "signature_scheme=ed25519
grant_public_key=$PUB2" "MANIFEST_SIGNATURE_INVALID"
stop_provider

echo "ok ($PROVIDER manifest-signature)"
