#!/usr/bin/env bash
# Central-first operations, signed offline grants and idempotent outbox against
# a PostgreSQL source.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
CONF="$T/provider.conf"
OUT="$T/provider.out"
ERR="$T/provider.err"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
cleanup() {
  if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi
  rm -rf "$T"
}
trap cleanup EXIT
export PGPASSWORD=seed

sign_event() {
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import hashlib, hmac, sys
secret, event_id, idem, event_type, payload = sys.argv[1:6]
canonical = (f"{len(event_id)}:{event_id}|{len(idem)}:{idem}|"
             f"{len(event_type)}:{event_type}|{len(payload)}:{payload}")
print(hmac.new(secret.encode(), canonical.encode(), hashlib.sha256).hexdigest())
PY
}

psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS items;
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_operations;
DROP TABLE IF EXISTS dbmesh_grants;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INTEGER);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
printf 'kind=postgres\nhost=127.0.0.1\ndbport=5432\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\ngrant_secret=pg-grant-secret\nrequire_event_signature=1\n' "$PORT" >"$CONF"
"$EXE" serve "$CONF" >"$OUT" 2>"$ERR" &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT" "$ERR"; exit 1; }

OP1='{"operation_id":"pg-op-1","type":"item.create","payload":{"id":10,"name":"postgres-item","price":"50.00"}}'
R1=$("$EXE" operate "$PORT" secret "$OP1")
printf '%s\n' "$R1" | grep -q '"status":"confirmed"'
printf '%s\n' "$R1" | grep -q '"version":3'
R1DUP=$("$EXE" operate "$PORT" secret "$OP1")
printf '%s\n' "$R1DUP" | grep -q '"status":"duplicate"'
CONFLICT=$("$EXE" operate "$PORT" secret '{"operation_id":"pg-op-1","type":"item.delete","payload":{"id":10}}')
printf '%s\n' "$CONFLICT" | grep -q '^409 '

OP2='{"operation_id":"pg-op-2","type":"item.update","payload":{"id":10,"name":"postgres-v2","price":"55.00","expected_version":3}}'
R2=$("$EXE" operate "$PORT" secret "$OP2")
printf '%s\n' "$R2" | grep -q '"status":"confirmed"'
printf '%s\n' "$R2" | grep -q '"version":4'
BAD_VERSION=$("$EXE" operate "$PORT" secret '{"operation_id":"pg-op-3","type":"item.update","payload":{"id":10,"name":"x","price":"1","expected_version":1}}')
printf '%s\n' "$BAD_VERSION" | grep -q '^409 '
DELETE=$("$EXE" operate "$PORT" secret '{"operation_id":"pg-op-del","type":"item.delete","payload":{"id":10,"expected_version":4}}')
printf '%s\n' "$DELETE" | grep -q '"status":"confirmed"'
printf '%s\n' "$DELETE" | grep -q '"version":5'

QUERY=$(curl -sS -X POST -H 'Authorization: Bearer secret' \
  -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","columns":["id","name"],"filters":[{"column":"id","op":"eq","value":2}],"limit":5}' \
  "http://127.0.0.1:$PORT/v1/query")
printf '%s\n' "$QUERY" | grep -q '"row_count":1'
printf '%s\n' "$QUERY" | grep -q '\[2,"beta"\]'

GRANT=$("$EXE" grant-issue "$PORT" secret og-pg)
printf '%s\n' "$GRANT" | grep -Eq '"signature":"[0-9a-f]+"'
GRANT_BODY=${GRANT#* }
OFF_SIG=$(sign_event pg-grant-secret pg-off-1 pg-off-1 item.create x)
OFFLINE_BODY="{\"offline\":true,\"grant\":$GRANT_BODY,\"events\":[{\"event_id\":\"pg-off-1\",\"idempotency_key\":\"pg-off-1\",\"type\":\"item.create\",\"payload\":\"x\",\"signature\":\"$OFF_SIG\"}]}"
OFFLINE=$("$EXE" outbox-post "$PORT" secret "$OFFLINE_BODY")
printf '%s\n' "$OFFLINE" | grep -q '"status":"applied"'
DUPLICATE=$("$EXE" outbox-post "$PORT" secret "$OFFLINE_BODY")
printf '%s\n' "$DUPLICATE" | grep -q '"status":"duplicate"'
BAD_SIG_BODY="{\"offline\":true,\"grant\":$GRANT_BODY,\"events\":[{\"event_id\":\"pg-off-2\",\"idempotency_key\":\"pg-off-2\",\"type\":\"item.create\",\"payload\":\"x\",\"signature\":\"deadbeef\"}]}"
BAD_SIG=$("$EXE" outbox-post "$PORT" secret "$BAD_SIG_BODY")
printf '%s\n' "$BAD_SIG" | grep -q '"status":"rejected"'
printf '%s\n' "$BAD_SIG" | grep -q 'EVENT_SIGNATURE_INVALID'
MISSING_SIG_BODY="{\"offline\":true,\"grant\":$GRANT_BODY,\"events\":[{\"event_id\":\"pg-off-3\",\"idempotency_key\":\"pg-off-3\",\"type\":\"item.create\",\"payload\":\"x\"}]}"
MISSING_SIG=$("$EXE" outbox-post "$PORT" secret "$MISSING_SIG_BODY")
printf '%s\n' "$MISSING_SIG" | grep -q 'EVENT_SIGNATURE_REQUIRED'
ONLINE_SIG=$(sign_event pg-grant-secret pg-on-1 pg-on-1 item.create online)
ONLINE_BODY="{\"events\":[{\"event_id\":\"pg-on-1\",\"idempotency_key\":\"pg-on-1\",\"type\":\"item.create\",\"payload\":\"online\",\"signature\":\"$ONLINE_SIG\"}]}"
ONLINE=$("$EXE" outbox-post "$PORT" secret "$ONLINE_BODY")
printf '%s\n' "$ONLINE" | grep -q '"status":"applied"'
ONLINE_BAD="{\"events\":[{\"event_id\":\"pg-on-2\",\"idempotency_key\":\"pg-on-2\",\"type\":\"item.create\",\"payload\":\"online\",\"signature\":\"deadbeef\"}]}"
ONLINE_BAD_RESPONSE=$("$EXE" outbox-post "$PORT" secret "$ONLINE_BAD")
printf '%s\n' "$ONLINE_BAD_RESPONSE" | grep -q 'EVENT_SIGNATURE_INVALID'
BAD_GRANT=$(printf '%s' "$GRANT_BODY" | sed 's/og-pg/og-missing/')
BAD_BODY="{\"offline\":true,\"grant\":$BAD_GRANT,\"events\":[{\"event_id\":\"pg-off-4\",\"idempotency_key\":\"pg-off-4\",\"type\":\"item.create\",\"payload\":\"x\",\"signature\":\"$OFF_SIG\"}]}"
BAD=$("$EXE" outbox-post "$PORT" secret "$BAD_BODY")
printf '%s\n' "$BAD" | grep -q '^403 '
printf '%s\n' "$BAD" | grep -q 'GRANT_SIGNATURE_INVALID'

OPS=$(psql -h 127.0.0.1 -U seed -d seed -tAc "select count(*) from dbmesh_operations")
[ "$OPS" = "3" ]
NAME=$(psql -h 127.0.0.1 -U seed -d seed -tAc "select name from items where id = 10")
[ "$NAME" = "postgres-v2" ]
VERSION=$(psql -h 127.0.0.1 -U seed -d seed -tAc "select version from items where id = 10")
[ "$VERSION" = "5" ]
DELETED=$(psql -h 127.0.0.1 -U seed -d seed -tAc "select deleted from items where id = 10")
[ "$DELETED" = "1" ]
INBOX=$(psql -h 127.0.0.1 -U seed -d seed -tAc "select count(*) from dbmesh_inbox")
[ "$INBOX" = "2" ]
USED=$(psql -h 127.0.0.1 -U seed -d seed -tAc "select used_events from dbmesh_grants where grant_id = 'og-pg'")
[ "$USED" = "1" ]

echo ok
