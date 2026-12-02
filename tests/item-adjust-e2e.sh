#!/usr/bin/env bash
# Domain handler beyond CRUD: item.adjust adjusts the price by a signed delta,
# with idempotency, expected_version, audit and offline outbox acceptance.
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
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
DROP TABLE IF EXISTS dbmesh_audit;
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
DROP TABLE IF EXISTS dbmesh_audit;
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
    echo "usage: item-adjust-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

printf '%s\nport=%s\ntoken=secret\ngrant_secret=grantsig\ngrant_ttl_seconds=3600\n' \
  "$SOURCE_KEYS" "$PORT" >"$CONF"
"$EXE" serve "$CONF" >"$OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT"; exit 1; }

scalar() {
  case "$PROVIDER" in
    sqlite) python3 - "$SRC" "$1" <<'PY'
import sqlite3, sys
row = sqlite3.connect(sys.argv[1]).execute(sys.argv[2]).fetchone()
print(row[0] if row else "")
PY
      ;;
    postgres) psql -h 127.0.0.1 -U seed -d seed -tAc "$1" ;;
    mysql) podman exec -i seed-mysql mysql -uroot -proot -N -B seed -e "$1" ;;
  esac
}

AUTH='Authorization: Bearer secret'
post_op() {
  curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
    --data-binary "$1" "http://127.0.0.1:$PORT/v1/operations"
}

# Manifest advertises the handler.
MANIFEST=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/manifest")
printf '%s\n' "$MANIFEST" | grep -q '"type":"item.adjust"'

# 10.00 + 5.50 = 15.50
R=$(post_op '{"operation_id":"adj-1","type":"item.adjust","payload":{"id":1,"delta":"+5.50","expected_version":1}}')
printf '%s\n' "$R" | grep -q '"status":"confirmed"'
printf '%s\n' "$R" | grep -q '"price":"15.50"'
[ "$(scalar "select price from items where id = 1")" = "15.50" ]
[ "$(scalar "select version from items where id = 1")" = "3" ]

# Idempotent replay of the same payload.
R=$(post_op '{"operation_id":"adj-1","type":"item.adjust","payload":{"id":1,"delta":"+5.50","expected_version":1}}')
printf '%s\n' "$R" | grep -q '"status":"duplicate"'
[ "$(scalar "select price from items where id = 1")" = "15.50" ]

# Same operation id with a different payload conflicts.
R=$(post_op '{"operation_id":"adj-1","type":"item.adjust","payload":{"id":1,"delta":"+1.00"}}')
printf '%s\n' "$R" | grep -q 'OPERATION_CONFLICT'

# Stale expected_version conflicts.
R=$(post_op '{"operation_id":"adj-2","type":"item.adjust","payload":{"id":1,"delta":"+1.00","expected_version":1}}')
printf '%s\n' "$R" | grep -q 'CONFLICT'
[ "$(scalar "select price from items where id = 1")" = "15.50" ]

# A negative result is refused.
R=$(post_op '{"operation_id":"adj-3","type":"item.adjust","payload":{"id":2,"delta":"-100.00"}}')
printf '%s\n' "$R" | grep -q 'NEGATIVE_PRICE'
[ "$(scalar "select price from items where id = 2")" = "20.00" ]

# Missing row and malformed delta are rejected.
R=$(post_op '{"operation_id":"adj-4","type":"item.adjust","payload":{"id":99,"delta":"+1.00"}}')
printf '%s\n' "$R" | grep -q 'NOT_FOUND'
R=$(post_op '{"operation_id":"adj-5","type":"item.adjust","payload":{"id":1,"delta":"abc"}}')
printf '%s\n' "$R" | grep -q 'BAD_REQUEST'

# Audit records the domain operation.
AUDIT=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/audit?limit=20")
printf '%s\n' "$AUDIT" | grep -q '"action":"operation.adjust"'
printf '%s\n' "$AUDIT" | grep -q '"event_id":"adj-1"'

# ---------------------------------------------------------- offline outbox
GRANT=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"grant_id":"ag-1","device_id":"pdv","allowed_operations":["item.adjust"],"max_events":2}' \
  "http://127.0.0.1:$PORT/v1/offline-grants")
printf '%s\n' "$GRANT" | grep -q '"item.adjust"'

sign_event() {
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import hashlib, hmac, sys
secret, event_id, idem, typ, payload = sys.argv[1:6]
canonical = f"{len(event_id)}:{event_id}|{len(idem)}:{idem}|{len(typ)}:{typ}|{len(payload)}:{payload}"
print(hmac.new(secret.encode(), canonical.encode(), hashlib.sha256).hexdigest())
PY
}

PAYLOAD='{"id":2,"delta":"1.50"}'
SIG=$(sign_event grantsig ag-e1 ag-e1 item.adjust "$PAYLOAD")
BODY=$(python3 - "$GRANT" "$SIG" "$PAYLOAD" <<'PY'
import json, sys
grant, signature, payload = sys.argv[1:4]
print(json.dumps({"offline": True, "grant": json.loads(grant),
                  "events": [{"event_id": "ag-e1", "idempotency_key": "ag-e1",
                              "type": "item.adjust", "payload": payload,
                              "signature": signature}]}, separators=(",", ":")))
PY
)
inbox_before() {
  case "$PROVIDER" in
    sqlite) "$EXE" inbox-count "$SRC" ;;
    *) scalar "select count(*) from dbmesh_inbox" ;;
  esac
}
BEFORE=$(inbox_before)
R=$("$EXE" outbox-post "$PORT" secret "$BODY")
printf '%s\n' "$R" | grep -q '"status":"applied"'
[ "$(inbox_before)" = "$((BEFORE + 1))" ]
[ "$(scalar "select used_events from dbmesh_grants where grant_id = 'ag-1'")" = "1" ]
AUDIT=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/audit?limit=20")
printf '%s\n' "$AUDIT" | grep -q '"action":"grant.used"'

# ------------------------------------------------ consumer local write + sync
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SINK" "$PORT" >"$T/sink.conf"
"$EXE" sync-config "$T/sink.conf" | grep -q 'sync ok'
[ "$("$EXE" dump "$SINK" | grep '^1|')" = "1|alpha|15.50|3" ]
LW=$("$EXE" local-write "$SINK" '{"event_id":"lw-adjust","type":"item.adjust","payload":"{\"id\":1,\"delta\":\"2.00\"}"}')
printf '%s\n' "$LW" | grep -q '"status":"applied"'
[ "$("$EXE" dump "$SINK" | grep '^1|')" = "1|alpha|17.50|4" ]
"$EXE" outbox-status "$SINK" | grep -q 'offline_pending=1'
NEG=$("$EXE" local-write "$SINK" '{"event_id":"lw-neg","type":"item.adjust","payload":"{\"id\":2,\"delta\":\"-50.00\"}"}' || true)
printf '%s\n' "$NEG" | grep -q 'NEGATIVE_PRICE'
[ "$("$EXE" dump "$SINK" | grep '^2|')" = "2|beta|20.00|2" ]

echo "ok ($PROVIDER item-adjust)"
