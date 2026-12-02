#!/usr/bin/env bash
# FR-32: contingency audit for grant issuance/use and offline start/end.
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
    echo "usage: audit-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

printf '%s\nport=%s\ntoken=secret\ngrant_secret=grantsig\ngrant_ttl_seconds=3600\n' \
  "$SOURCE_KEYS" "$PORT" >"$CONF"
"$EXE" serve "$CONF" >"$OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT"; exit 1; }

AUTH='Authorization: Bearer secret'

GRANT=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"grant_id":"g1","device_id":"pdv","allowed_operations":["item.create"],"max_events":10,"max_value":"100.00"}' \
  "http://127.0.0.1:$PORT/v1/offline-grants")
printf '%s\n' "$GRANT" | grep -q '"grant_id":"g1"'

# provider audit: issuance recorded and authenticated
AUDIT=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/audit?limit=10")
printf '%s\n' "$AUDIT" | grep -q '"action":"grant.issued"'
printf '%s\n' "$AUDIT" | grep -q '"grant_id":"g1"'
printf '%s\n' "$AUDIT" | grep -q '"device_id":"pdv"'
[ "$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/v1/audit")" = "401" ]
grep -q '"kind":"audit","action":"grant.issued"' "$OUT"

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
  local event_id="$1" payload="$2"
  local sig body
  sig=$(sign_event grantsig "$event_id" "$event_id" item.create "$payload")
  body=$(offline_body "$GRANT" "$event_id" item.create "$payload" "$sig")
  "$EXE" outbox-post "$PORT" secret "$body"
}

R=$(post_event ev-1 '{"id":1,"price":"10.00"}')
printf '%s\n' "$R" | grep -q '"status":"applied"'
R=$(post_event ev-2 '{"id":2,"price":"150.00"}')
printf '%s\n' "$R" | grep -q 'GRANT_VALUE_EXCEEDED'

AUDIT=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/audit?limit=10")
printf '%s\n' "$AUDIT" | grep -q '"action":"grant.used"'
printf '%s\n' "$AUDIT" | grep -q '"event_id":"ev-1"'
printf '%s\n' "$AUDIT" | grep -q '"action":"grant.rejected"'
printf '%s\n' "$AUDIT" | grep -q '"event_id":"ev-2"'
printf '%s\n' "$AUDIT" | grep -q 'GRANT_VALUE_EXCEEDED'

# consumer markers
START=$("$EXE" offline-start "$SINK" g1)
printf '%s\n' "$START" | grep -q '"action":"offline.start"'
printf '%s\n' "$START" | grep -q '"kind":"audit"'
STATUS=$("$EXE" audit-status "$SINK")
printf '%s\n' "$STATUS" | grep -q '"active":\["g1"\]'
printf '%s\n' "$STATUS" | grep -q '"offline.start":1'
printf '%s\n' "$STATUS" | grep -q '"entries":1'

END=$("$EXE" offline-end "$SINK" g1)
printf '%s\n' "$END" | grep -q '"action":"offline.end"'
printf '%s\n' "$END" | grep -q '"kind":"audit"'
STATUS=$("$EXE" audit-status "$SINK")
printf '%s\n' "$STATUS" | grep -q '"active":\[\]'
printf '%s\n' "$STATUS" | grep -q '"offline.start":1'
printf '%s\n' "$STATUS" | grep -q '"offline.end":1'
printf '%s\n' "$STATUS" | grep -q '"entries":2'

SHOW=$("$EXE" audit "$SINK" 10)
printf '%s\n' "$SHOW" | grep -q '"action":"offline.start"'
printf '%s\n' "$SHOW" | grep -q '"action":"offline.end"'
printf '%s\n' "$SHOW" | grep -q '"grant_id":"g1"'

echo "ok ($PROVIDER audit)"
