#!/usr/bin/env bash
# The five SQL-CRUD phases: /v1/exec (params + dialect), /v1/batch and
# /v1/transaction, deferred sessions, OpenAPI/pg-api compat/policy guard, and
# dataset-scoped routes over mounts.
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
CATALOG="$T/catalog.db"
CONF="$T/provider.conf"
OUT="$T/provider.out"
PID=""
PIDS=""
cleanup() {
  for pid in $PIDS; do kill "$pid" 2>/dev/null || true; done
  for pid in $PIDS; do wait "$pid" 2>/dev/null || true; done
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
    echo "usage: sql-crud-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

"$EXE" seed "$CATALOG"

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

start_provider() {
  local conf="$1" out="$2"
  "$EXE" serve "$conf" >"$out" 2>&1 &
  local pid=$!
  PIDS="$PIDS $pid"
  local port
  port=$(grep '^port=' "$conf" | cut -d= -f2)
  for i in $(seq 1 50); do grep -q listening "$out" 2>/dev/null && { PID=$pid; return 0; }; sleep 0.1; done
  cat "$out"
  exit 1
}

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
base_conf() {
  printf '%s\nport=%s\ntoken=secret\ngrant_secret=grantsig\nsql_allow_write=1\nsql_require_where=1\nsql_max_affected=100\nsql_max_batch=10\nmount=catalog|sqlite|%s|items\n' \
    "$SOURCE_KEYS" "$1" "$CATALOG"
}
PORT=$(free_port)
base_conf "$PORT" >"$CONF"
start_provider "$CONF" "$OUT"

post() {
  local path="$1" body="$2"
  curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
    --data-binary "$body" "http://127.0.0.1:$PORT$path"
}
status_of() {
  local path="$1" body="$2"
  curl -sS -o /dev/null -w '%{http_code}' -H "$AUTH" \
    -H 'Content-Type: application/json' --data-binary "$body" \
    "http://127.0.0.1:$PORT$path"
}

# ---------------------------------------------------------------- phase 1/2
R=$(post /v1/exec '{"sql":"select id, name from items where id = $1","params":[1]}')
printf '%s\n' "$R" | grep -q '"row_count":1'
printf '%s\n' "$R" | grep -q '"alpha"'
R=$(post /v1/exec '{"sql":"select id from items where id = ?","params":[2]}')
printf '%s\n' "$R" | grep -q '"row_count":1'

R=$(post /v1/exec '{"sql":"update items set price = ? where id = ?","params":["11.00",1]}')
printf '%s\n' "$R" | grep -q '"affected":1'
[ "$(scalar "select price from items where id = 1")" = "11.00" ]
R=$(post /v1/exec '{"sql":"insert into items (id,name,price,version,deleted) values ($1,$2,$3,$4,0)","params":[50,"zeta","50.00",50]}')
printf '%s\n' "$R" | grep -q '"affected":1'
[ "$(scalar "select count(*) from items where id = 50")" = "1" ]
R=$(post /v1/exec '{"sql":"delete from items where id = ?","params":[50]}')
printf '%s\n' "$R" | grep -q '"affected":1'
[ "$(scalar "select count(*) from items where id = 50")" = "0" ]

R=$(post /v1/exec '{"sql":"update items set price = ?","params":["1.00"]}')
printf '%s\n' "$R" | grep -q 'SQL_WHERE_REQUIRED'
R=$(post /v1/exec '{"sql":"delete from items"}')
printf '%s\n' "$R" | grep -q 'SQL_WHERE_REQUIRED'
R=$(post /v1/exec '{"sql":"select pg_read_file(''x'')"}')
printf '%s\n' "$R" | grep -q 'SQL_FUNCTION_NOT_ALLOWED'
R=$(post /v1/exec '{"sql":"select id from items; drop table items"}')
printf '%s\n' "$R" | grep -q 'SQL_MULTIPLE_STATEMENTS'
R=$(post /v1/exec '{"sql":"drop table items"}')
printf '%s\n' "$R" | grep -q 'SQL_STATEMENT_NOT_ALLOWED'

if [ "$PROVIDER" != "mysql" ]; then
  R=$(post /v1/exec '{"sql":"insert into items (id,name,price,version,deleted) values ($1,$2,$3,$4,0) returning id","params":[51,"ret","1.00",51]}')
  printf '%s\n' "$R" | grep -q '"row_count":1'
  [ "$(scalar "select count(*) from items where id = 51")" = "1" ]
fi

# restricted read-only endpoint still behaves
R=$(post /v1/sql '{"sql":"select id from items where id = 1"}')
printf '%s\n' "$R" | grep -q '"row_count":1'
R=$(post /v1/sql '{"sql":"select count(*) from items"}')
printf '%s\n' "$R" | grep -q 'SQL_FUNCTIONS_NOT_ALLOWED'

AUDIT=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/audit?limit=50")
printf '%s\n' "$AUDIT" | grep -q '"action":"sql.exec"'

# ---------------------------------------------------------------- phase 3
R=$(post /v1/batch '{"transaction":true,"statements":[{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[60,"b1","1.00",60]},{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[61,"b2","1.00",61]}]}')
printf '%s\n' "$R" | grep -q '"transaction":true'
[ "$(scalar "select count(*) from items where id in (60,61)")" = "2" ]

R=$(post /v1/batch '{"transaction":true,"statements":[{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[62,"b3","1.00",62]},{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[60,"dup","1.00",60]}]}')
printf '%s\n' "$R" | grep -q 'BATCH_FAILED'
[ "$(scalar "select count(*) from items where id = 62")" = "0" ]

R=$(post /v1/transaction '{"statements":[{"sql":"update items set price = ? where id = ?","params":["12.00",1]},{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[63,"b4","1.00",63]}]}')
printf '%s\n' "$R" | grep -q '"success":true'
[ "$(scalar "select price from items where id = 1")" = "12.00" ]
[ "$(scalar "select count(*) from items where id = 63")" = "1" ]

TOO_MANY=$(python3 - <<'PY'
import json
print(json.dumps({"statements":[{"sql":"select 1"}]*11}))
PY
)
R=$(post /v1/batch "$TOO_MANY")
printf '%s\n' "$R" | grep -q 'BATCH_TOO_LARGE'

SID=$(printf '%s' "$(curl -sS -X POST -H "$AUTH" "http://127.0.0.1:$PORT/v1/transaction/sessions")" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_id"])')
R=$(post "/v1/transaction/sessions/$SID/query" '{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[70,"s1","1.00",70]}')
printf '%s\n' "$R" | grep -q '"mode":"interactive"'
printf '%s\n' "$R" | grep -q '"affected":1'
# The session sees its own uncommitted write.
R=$(post "/v1/transaction/sessions/$SID/query" '{"sql":"select count(*) from items where id = 70"}')
printf '%s\n' "$R" | grep -q '"rows":\[\[1\]\]'
R=$(curl -sS -X POST -H "$AUTH" "http://127.0.0.1:$PORT/v1/transaction/sessions")
printf '%s\n' "$R" | grep -q 'SESSION_BUSY'
R=$(post "/v1/transaction/sessions/$SID/query" '{"sql":"update items set price = ? where id = ?","params":["13.00",1]}')
printf '%s\n' "$R" | grep -q '"affected":1'
R=$(post "/v1/transaction/sessions/$SID/commit" '{}')
printf '%s\n' "$R" | grep -q '"committed":true'
[ "$(scalar "select count(*) from items where id = 70")" = "1" ]
[ "$(scalar "select price from items where id = 1")" = "13.00" ]

# Rollback discards the open transaction.
SID2=$(printf '%s' "$(curl -sS -X POST -H "$AUTH" "http://127.0.0.1:$PORT/v1/transaction/sessions")" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_id"])')
post "/v1/transaction/sessions/$SID2/query" '{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[71,"s2","1.00",71]}' >/dev/null
curl -sS -X DELETE -H "$AUTH" "http://127.0.0.1:$PORT/v1/transaction/sessions/$SID2" >/dev/null
[ "$(scalar "select count(*) from items where id = 71")" = "0" ]

# A failed statement does not commit; rollback discards the rest.
SID3=$(printf '%s' "$(curl -sS -X POST -H "$AUTH" "http://127.0.0.1:$PORT/v1/transaction/sessions")" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_id"])')
post "/v1/transaction/sessions/$SID3/query" '{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[72,"s3","1.00",72]}' >/dev/null
R=$(post "/v1/transaction/sessions/$SID3/query" '{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[70,"dup","1.00",70]}')
printf '%s\n' "$R" | grep -q '"success":false'
curl -sS -X DELETE -H "$AUTH" "http://127.0.0.1:$PORT/v1/transaction/sessions/$SID3" >/dev/null
[ "$(scalar "select count(*) from items where id = 72")" = "0" ]

R=$(post "/v1/transaction/sessions/nope/commit" '{}')
printf '%s\n' "$R" | grep -q 'SESSION_NOT_FOUND'

# Expiry rolls the transaction back and rejects the session.
EXP_PORT=$(free_port)
printf '%s\nport=%s\ntoken=secret\nsql_allow_write=1\nsql_session_ttl_ms=200\n' \
  "$SOURCE_KEYS" "$EXP_PORT" >"$T/exp.conf"
start_provider "$T/exp.conf" "$T/exp.out"
SID4=$(printf '%s' "$(curl -sS -X POST -H "$AUTH" "http://127.0.0.1:$EXP_PORT/v1/transaction/sessions")" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session_id"])')
curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"sql":"select 1"}' \
  "http://127.0.0.1:$EXP_PORT/v1/transaction/sessions/$SID4/query" >/dev/null
sleep 0.4
R=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"sql":"select 1"}' \
  "http://127.0.0.1:$EXP_PORT/v1/transaction/sessions/$SID4/query")
printf '%s\n' "$R" | grep -q 'SESSION_NOT_FOUND'

# ---------------------------------------------------------------- phase 4
SPEC=$(curl -sS "http://127.0.0.1:$PORT/openapi.json")
printf '%s\n' "$SPEC" | grep -q '"openapi":"3.0.0"'
printf '%s\n' "$SPEC" | grep -q '/v1/exec'
DOCS=$(curl -sS "http://127.0.0.1:$PORT/docs")
printf '%s\n' "$DOCS" | grep -q 'DBMesh API'
R=$(post /pg/v1/query '{"database":"seed","query":"select id from items where id = $1","params":[1]}')
printf '%s\n' "$R" | grep -q '"row_count":1'
[ "$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/pg/health")" = "200" ]
R=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/databases")
printf '%s\n' "$R" | grep -q '"name":"items"'
printf '%s\n' "$R" | grep -q '"name":"catalog"'

# write disabled
RO_PORT=$(free_port)
printf '%s\nport=%s\ntoken=secret\nsql_allow_write=0\n' "$SOURCE_KEYS" "$RO_PORT" >"$T/ro.conf"
start_provider "$T/ro.conf" "$T/ro.out"
R=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"sql":"update items set price = ? where id = 1","params":["1.00"]}' \
  "http://127.0.0.1:$RO_PORT/v1/exec")
printf '%s\n' "$R" | grep -q 'SQL_WRITE_DISABLED'

# policy conflict
POL_PORT=$(free_port)
printf '%s\nport=%s\ntoken=secret\nwrite_mode=none\nsql_allow_write=1\ntenant_column=tenant_id\ntenant_value=acme\n' \
  "$SOURCE_KEYS" "$POL_PORT" >"$T/pol.conf"
start_provider "$T/pol.conf" "$T/pol.out"
R=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"sql":"select 1"}' "http://127.0.0.1:$POL_PORT/v1/exec")
printf '%s\n' "$R" | grep -q 'SQL_POLICY_CONFLICT'

# dialect mismatch
if [ "$PROVIDER" = "sqlite" ]; then WRONG=postgres; else WRONG=sqlite; fi
DIAL_PORT=$(free_port)
printf '%s\nport=%s\ntoken=secret\nsql_allow_write=1\nsql_dialect=%s\n' \
  "$SOURCE_KEYS" "$DIAL_PORT" "$WRONG" >"$T/dial.conf"
start_provider "$T/dial.conf" "$T/dial.out"
R=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"sql":"select 1"}' "http://127.0.0.1:$DIAL_PORT/v1/exec")
printf '%s\n' "$R" | grep -q 'DIALECT_MISMATCH'

# ---------------------------------------------------------------- phase 5
R=$(post /v1/datasets/catalog/sql '{"sql":"select id, name from items where id = 1"}')
printf '%s\n' "$R" | grep -q '"alpha"'
R=$(post /v1/exec '{"dataset":"catalog","sql":"select id, name from items where id = 2"}')
printf '%s\n' "$R" | grep -q '"beta"'
R=$(post /v1/exec '{"dataset":"missing","sql":"select 1"}')
printf '%s\n' "$R" | grep -q 'DATASET_NOT_FOUND'
R=$(post /v1/batch '{"dataset":"catalog","statements":[{"sql":"select id from items where id = 1"}]}')
printf '%s\n' "$R" | grep -q '"success":true'

echo "ok ($PROVIDER sql-crud)"
