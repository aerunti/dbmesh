#!/usr/bin/env bash
# Central-first writes and offline grants for a configured generic dataset.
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

CONFIG_COMMON="dataset=catalog
table=catalog
role=production
write_mode=central-first
grant_secret=grantsig
grant_ttl_seconds=3600
column=id|int64
column=sku|text
column=name|text
column=price|text
column=version|int64"

case "$PROVIDER" in
  sqlite)
    python3 - "$SRC" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create table catalog (id integer primary key, sku text, name text, price text, version integer)")
c.execute("insert into catalog values (1, 'A-1', 'alpha', '10.00', 1)")
c.execute("insert into catalog values (2, 'B-2', 'beta', '20.00', 2)")
c.commit(); c.close()
PY
    printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n%s\n' "$SRC" "$PORT" "$CONFIG_COMMON" >"$CONF"
    ;;
  postgres)
    export PGPASSWORD=seed
    psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS catalog CASCADE;
DROP TABLE IF EXISTS catalog_change_log CASCADE;
DROP TABLE IF EXISTS dbmesh_operations;
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_grants;
DROP FUNCTION IF EXISTS dbmesh_catalog_cdc() CASCADE;
CREATE TABLE catalog (id BIGINT PRIMARY KEY, sku TEXT, name TEXT, price TEXT, version BIGINT);
INSERT INTO catalog VALUES (1, 'A-1', 'alpha', '10.00', 1), (2, 'B-2', 'beta', '20.00', 2);
SQL
    printf 'kind=postgres\nhost=127.0.0.1\ndbport=5432\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n%s\n' "$PORT" "$CONFIG_COMMON" >"$CONF"
    ;;
  mysql)
    podman start seed-mysql >/dev/null 2>&1 || true
    podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
DROP TRIGGER IF EXISTS catalog_cdc_insert;
DROP TRIGGER IF EXISTS catalog_cdc_update;
DROP TRIGGER IF EXISTS catalog_cdc_delete;
DROP TABLE IF EXISTS catalog_change_log;
DROP TABLE IF EXISTS dbmesh_operations;
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_grants;
DROP TABLE IF EXISTS catalog;
CREATE TABLE catalog (id BIGINT PRIMARY KEY, sku TEXT, name TEXT, price TEXT, version BIGINT);
INSERT INTO catalog VALUES (1, 'A-1', 'alpha', '10.00', 1), (2, 'B-2', 'beta', '20.00', 2);
SQL
    printf 'kind=mysql\nhost=127.0.0.1\ndbport=3307\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n%s\n' "$PORT" "$CONFIG_COMMON" >"$CONF"
    ;;
  *)
    echo "usage: generic-write-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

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

AUTH='Authorization: Bearer secret'
MANIFEST=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/manifest")
printf '%s\n' "$MANIFEST" | grep -q '"write_mode":"central-first"'
printf '%s\n' "$MANIFEST" | grep -q '"type":"catalog.create"'
printf '%s\n' "$MANIFEST" | grep -q '"requires_grant":true'

OP_CREATE='{"operation_id":"c-create","type":"catalog.create","payload":{"id":3,"sku":"C-3","name":"gamma","price":"30.00"}}'
R=$("$EXE" operate "$PORT" secret "$OP_CREATE")
printf '%s\n' "$R" | grep -q '"status":"confirmed"'
printf '%s\n' "$R" | grep -q '"version":3'
[ "$(scalar "select name from catalog where id = 3")" = "gamma" ]
[ "$(scalar "select version from catalog where id = 3")" = "3" ]

R=$("$EXE" operate "$PORT" secret "$OP_CREATE")
printf '%s\n' "$R" | grep -q '"status":"duplicate"'

CONFLICT='{"operation_id":"c-create","type":"catalog.update","payload":{"id":3,"sku":"C-3","name":"other","price":"30.00"}}'
R=$("$EXE" operate "$PORT" secret "$CONFLICT")
printf '%s\n' "$R" | grep -q '^409 '
printf '%s\n' "$R" | grep -q 'OPERATION_CONFLICT'

OP_UPDATE='{"operation_id":"c-update","type":"catalog.update","payload":{"id":2,"sku":"B-2","name":"beta","price":"22.00","expected_version":2}}'
R=$("$EXE" operate "$PORT" secret "$OP_UPDATE")
printf '%s\n' "$R" | grep -q '"status":"confirmed"'
printf '%s\n' "$R" | grep -q '"version":4'
[ "$(scalar "select price from catalog where id = 2")" = "22.00" ]
[ "$(scalar "select version from catalog where id = 2")" = "4" ]

STALE='{"operation_id":"c-stale","type":"catalog.update","payload":{"id":2,"sku":"B-2","name":"beta","price":"99.00","expected_version":99}}'
R=$("$EXE" operate "$PORT" secret "$STALE")
printf '%s\n' "$R" | grep -q '^409 '
printf '%s\n' "$R" | grep -q 'CONFLICT'

OP_DELETE='{"operation_id":"c-delete","type":"catalog.delete","payload":{"id":1}}'
R=$("$EXE" operate "$PORT" secret "$OP_DELETE")
printf '%s\n' "$R" | grep -q '"status":"confirmed"'
[ "$(scalar "select count(*) from catalog where id = 1")" = "0" ]

CHANGES=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/datasets/catalog/changes?cursor=0&limit=100")
printf '%s\n' "$CHANGES" | grep -q '\[3,"C-3","gamma","30.00",3\]'
printf '%s\n' "$CHANGES" | grep -q '\[2,"B-2","beta","22.00",4\]'
printf '%s\n' "$CHANGES" | grep -q '"op":"delete","key":\[1\]'

# Offline grant for the generic dataset.
GRANT=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"grant_id":"g-cat","device_id":"pdv","allowed_operations":["catalog.create"],"max_events":5}' \
  "http://127.0.0.1:$PORT/v1/offline-grants")
printf '%s\n' "$GRANT" | grep -q '"grant_id":"g-cat"'
printf '%s\n' "$GRANT" | grep -q '"allowed_operations":\["catalog.create"\]'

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

EV_PAYLOAD='{"id":99,"sku":"X-9","name":"x","price":"1.00"}'
SIG=$(sign_event grantsig e-cat-1 e-cat-1 catalog.create "$EV_PAYLOAD")
BODY=$(offline_body "$GRANT" e-cat-1 catalog.create "$EV_PAYLOAD" "$SIG")
R=$("$EXE" outbox-post "$PORT" secret "$BODY")
printf '%s\n' "$R" | grep -q '"status":"applied"'
[ "$(scalar "select count(*) from dbmesh_inbox")" = "1" ]

R=$("$EXE" outbox-post "$PORT" secret "$BODY")
printf '%s\n' "$R" | grep -q '"status":"duplicate"'

BAD_TYPE_SIG=$(sign_event grantsig e-cat-2 e-cat-2 catalog.update "$EV_PAYLOAD")
BAD_TYPE_BODY=$(offline_body "$GRANT" e-cat-2 catalog.update "$EV_PAYLOAD" "$BAD_TYPE_SIG")
R=$("$EXE" outbox-post "$PORT" secret "$BAD_TYPE_BODY")
printf '%s\n' "$R" | grep -q 'OFFLINE_NOT_AUTHORIZED'
[ "$(scalar "select count(*) from dbmesh_inbox")" = "1" ]

# A one-event grant blocks the second event.
GRANT1=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"grant_id":"g-one","device_id":"pdv","allowed_operations":["catalog.create"],"max_events":1}' \
  "http://127.0.0.1:$PORT/v1/offline-grants")
for id in o-one o-two; do
  SIG=$(sign_event grantsig "$id" "$id" catalog.create "$EV_PAYLOAD")
  BODY=$(offline_body "$GRANT1" "$id" catalog.create "$EV_PAYLOAD" "$SIG")
  R=$("$EXE" outbox-post "$PORT" secret "$BODY")
  if [ "$id" = "o-one" ]; then
    printf '%s\n' "$R" | grep -q '"status":"applied"'
  else
    printf '%s\n' "$R" | grep -q 'OFFLINE_LIMIT_EXCEEDED'
  fi
done

echo "ok ($PROVIDER generic-write)"
