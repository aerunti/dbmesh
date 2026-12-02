#!/usr/bin/env bash
# FR-31: per-event and cumulative value limits on offline grants.
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
CONF="$T/provider.conf"
OUT="$T/provider.out"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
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
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_grants;
DROP TABLE IF EXISTS dbmesh_operations;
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
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_grants;
DROP TABLE IF EXISTS dbmesh_operations;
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
    echo "usage: grant-value-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

printf '%s\nport=%s\ntoken=secret\ngrant_secret=grantsig\ngrant_ttl_seconds=3600\ngrant_max_value=200.00\ngrant_max_total_value=300.00\n' \
  "$SOURCE_KEYS" "$PORT" >"$CONF"
"$EXE" serve "$CONF" >"$OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT"; exit 1; }

scalar() {
  case "$PROVIDER" in
    sqlite) python3 - "$SRC" "$1" <<'PY'
import sqlite3, sys
print(sqlite3.connect(sys.argv[1]).execute(sys.argv[2]).fetchone()[0])
PY
      ;;
    postgres) psql -h 127.0.0.1 -U seed -d seed -tAc "$1" ;;
    mysql) podman exec -i seed-mysql mysql -uroot -proot -N -B seed -e "$1" ;;
  esac
}

issue_grant() {
  local body="$1"
  curl -sS -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
    --data-binary "$body" "http://127.0.0.1:$PORT/v1/offline-grants"
}

GRANT=$(issue_grant '{"grant_id":"gv1","device_id":"pdv","allowed_operations":["item.create"],"max_events":10,"max_value":"100.00","max_total_value":"150.00"}')
printf '%s\n' "$GRANT" | grep -q '"max_value":"100.00"'
printf '%s\n' "$GRANT" | grep -q '"max_total_value":"150.00"'

CAP=$(issue_grant '{"grant_id":"gv3","device_id":"pdv","allowed_operations":["item.create"],"max_events":10,"max_value":"500.00","max_total_value":"600.00"}')
printf '%s\n' "$CAP" | grep -q '"max_value":"200.00"'
printf '%s\n' "$CAP" | grep -q '"max_total_value":"300.00"'

sign_event() {
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import hashlib, hmac, sys
secret, event_id, idem, typ, payload = sys.argv[1:6]
canonical = f"{len(event_id)}:{event_id}|{len(idem)}:{idem}|{len(typ)}:{typ}|{len(payload)}:{payload}"
print(hmac.new(secret.encode(), canonical.encode(), hashlib.sha256).hexdigest())
PY
}

offline_body() {
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import json, sys
grant, event_id, typ, payload, signature = sys.argv[1:6]
print(json.dumps({"offline": True, "grant": json.loads(grant), "events": [
    {"event_id": event_id, "idempotency_key": event_id, "type": typ,
     "payload": payload, "signature": signature}]}, separators=(",", ":")))
PY
}

post_event() {
  local grant="$1" event_id="$2" payload="$3"
  local sig body
  sig=$(sign_event grantsig "$event_id" "$event_id" item.create "$payload")
  body=$(offline_body "$grant" "$event_id" item.create "$payload" "$sig")
  "$EXE" outbox-post "$PORT" secret "$body"
}

inbox() {
  case "$PROVIDER" in
    sqlite) "$EXE" inbox-count "$SRC" ;;
    postgres) scalar "select count(*) from dbmesh_inbox" ;;
    mysql) scalar "select count(*) from dbmesh_inbox" ;;
  esac
}

R=$(post_event "$GRANT" gv-e1 '{"id":1,"price":"50.00"}')
printf '%s\n' "$R" | grep -q '"status":"applied"'
[ "$(inbox)" = "1" ]

R=$(post_event "$GRANT" gv-e2 '{"id":2,"price":"120.00"}')
printf '%s\n' "$R" | grep -q 'GRANT_VALUE_EXCEEDED'
[ "$(inbox)" = "1" ]

R=$(post_event "$GRANT" gv-e3 '{"id":3,"price":"110.00"}')
printf '%s\n' "$R" | grep -q 'GRANT_VALUE_EXCEEDED'
[ "$(inbox)" = "1" ]

R=$(post_event "$GRANT" gv-e4 '{"id":4,"price":"90.00"}')
printf '%s\n' "$R" | grep -q '"status":"applied"'
[ "$(inbox)" = "2" ]

R=$(post_event "$GRANT" gv-e5 '{"id":5,"price":"20.00"}')
printf '%s\n' "$R" | grep -q 'GRANT_TOTAL_VALUE_EXCEEDED'
[ "$(inbox)" = "2" ]

R=$(post_event "$GRANT" gv-e6 '{"id":6,"name":"no-price"}')
printf '%s\n' "$R" | grep -q 'GRANT_VALUE_REQUIRED'
[ "$(inbox)" = "2" ]

R=$(post_event "$GRANT" gv-e7 '{"id":7,"price":"abc"}')
printf '%s\n' "$R" | grep -q 'GRANT_VALUE_REQUIRED'
[ "$(inbox)" = "2" ]

[ "$(scalar "select used_value from dbmesh_grants where grant_id = 'gv1'")" = "14000" ]

UNLIMITED=$(issue_grant '{"grant_id":"gv2","device_id":"pdv","allowed_operations":["item.create"],"max_events":5}')
printf '%s\n' "$UNLIMITED" | grep -q '"max_value":"200.00"'
R=$(post_event "$UNLIMITED" gv-e8 '{"id":8,"price":"199.00"}')
printf '%s\n' "$R" | grep -q '"status":"applied"'
[ "$(inbox)" = "3" ]

TAMPERED=$(printf '%s' "$GRANT" | python3 -c 'import json,sys; d=json.load(sys.stdin); d["max_value"]="999.00"; print(json.dumps(d,separators=(",",":")))')
BODY=$(offline_body "$TAMPERED" gv-e9 item.create '{"id":9,"price":"1.00"}' \
  "$(sign_event grantsig gv-e9 gv-e9 item.create '{"id":9,"price":"1.00"}')")
R=$("$EXE" outbox-post "$PORT" secret "$BODY")
printf '%s\n' "$R" | grep -q '^403 '
printf '%s\n' "$R" | grep -q 'GRANT_SIGNATURE_INVALID'
[ "$(inbox)" = "3" ]

echo "ok ($PROVIDER grant-value)"
