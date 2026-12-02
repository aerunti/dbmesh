#!/usr/bin/env bash
# FR-09: column allowlists and tenant row filters on reads.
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
    python3 - "$SRC" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create table items (id integer primary key, name text, price text, version integer, deleted integer, tenant_id text)")
c.execute("insert into items values (1,'alpha-acme','10.00',1,0,'acme')")
c.execute("insert into items values (2,'beta-acme','20.00',2,0,'acme')")
c.execute("insert into items values (3,'gamma-beta','30.00',3,0,'beta')")
c.commit(); c.close()
PY
    SOURCE_KEYS="kind=sqlite
sqlite=$SRC"
    ;;
  postgres)
    export PGPASSWORD=seed
    psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS items CASCADE;
DROP TABLE IF EXISTS items_change_log CASCADE;
DROP FUNCTION IF EXISTS dbmesh_items_cdc() CASCADE;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INTEGER, tenant_id TEXT);
INSERT INTO items VALUES
  (1,'alpha-acme','10.00',1,0,'acme'),
  (2,'beta-acme','20.00',2,0,'acme'),
  (3,'gamma-beta','30.00',3,0,'beta');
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
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INT, tenant_id TEXT);
INSERT INTO items VALUES
  (1,'alpha-acme','10.00',1,0,'acme'),
  (2,'beta-acme','20.00',2,0,'acme'),
  (3,'gamma-beta','30.00',3,0,'beta');
SQL
    SOURCE_KEYS="kind=mysql
host=127.0.0.1
dbport=3307
user=seed
password=seed
database=seed"
    ;;
  *)
    echo "usage: policy-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

sql_exec() {
  case "$PROVIDER" in
    sqlite) python3 - "$SRC" "$1" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript(sys.argv[2])
c.commit(); c.close()
PY
      ;;
    postgres) psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 -c "$1" >/dev/null ;;
    mysql) podman exec -i seed-mysql mysql -uroot -proot seed -e "$1" >/dev/null ;;
  esac
}

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

write_conf() {
  local path="$1" port="$2" extra="$3"
  printf '%s\nport=%s\ntoken=secret\ndataset=items\naccess=authenticated\nwrite_mode=none\ncolumn=id|int64\ncolumn=name|text\ncolumn=price|text\ncolumn=version|int64\ncolumn=tenant_id|text\n%s\n' \
    "$SOURCE_KEYS" "$port" "$extra" >"$path"
}

start_provider() {
  local conf="$1"
  "$EXE" serve "$conf" >"$T/p.out" 2>&1 &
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

AUTH='Authorization: Bearer secret'

run_serve_check() {
  local conf="$1" out="$2" pattern="$3"
  if command -v timeout >/dev/null 2>&1; then
    timeout 3 "$EXE" serve "$conf" >"$out" 2>&1 || true
  else
    "$EXE" serve "$conf" >"$out" 2>&1 &
    local pid=$!
    sleep 1
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  grep -q "$pattern" "$out"
}

# ------------------------------------------------------------- acme policy
PORT=$(free_port)
write_conf "$T/acme.conf" "$PORT" "expose_column=id
expose_column=name
expose_column=version
tenant_column=tenant_id
tenant_value=acme"
start_provider "$T/acme.conf"

MANIFEST=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/manifest")
printf '%s\n' "$MANIFEST" | grep -q '"name":"id".*"name":"name".*"name":"version"'
if printf '%s\n' "$MANIFEST" | grep -q '"name":"tenant_id"\|"name":"price"'; then
  echo "policy manifest leaked a hidden column"
  exit 1
fi

SNAP=$(curl -sS -H "$AUTH" \
  "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10")
printf '%s\n' "$SNAP" | grep -q '"columns":\["id","name","version"\]'
printf '%s\n' "$SNAP" | grep -q '"row_count":2'
printf '%s\n' "$SNAP" | grep -q '\[1,"alpha-acme",1\]'
printf '%s\n' "$SNAP" | grep -q '\[2,"beta-acme",2\]'
if printf '%s\n' "$SNAP" | grep -q 'gamma-beta'; then
  echo "policy snapshot leaked another tenant"
  exit 1
fi

Q=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","columns":["id","name"],"limit":10}' \
  "http://127.0.0.1:$PORT/v1/query")
printf '%s\n' "$Q" | grep -q '"row_count":2'
printf '%s\n' "$Q" | grep -q '\[1,"alpha-acme"\]'
if printf '%s\n' "$Q" | grep -q 'gamma-beta'; then
  echo "policy query leaked another tenant"
  exit 1
fi

HIDDEN=$(curl -sS -o "$T/body" -w '%{http_code}' -H "$AUTH" \
  -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","columns":["tenant_id"],"limit":10}' \
  "http://127.0.0.1:$PORT/v1/query")
[ "$HIDDEN" = "400" ]
grep -q 'INVALID_COLUMN' "$T/body"
HIDDEN=$(curl -sS -o "$T/body" -w '%{http_code}' -H "$AUTH" \
  -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","columns":["price"],"limit":10}' \
  "http://127.0.0.1:$PORT/v1/query")
[ "$HIDDEN" = "400" ]

# mutations for the change feed: acme update/delete/insert, beta update
sql_exec "update items set name = 'beta-acme-v2', version = 4 where id = 2"
sql_exec "update items set name = 'gamma-beta-v2', version = 5 where id = 3"
sql_exec "update items set deleted = 1, version = 6 where id = 1"
sql_exec "insert into items values (4,'delta-acme','40.00',7,0,'acme')"

CHANGES=$(curl -sS -H "$AUTH" \
  "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=0&limit=100")
printf '%s\n' "$CHANGES" | grep -q '"next_cursor":4'
printf '%s\n' "$CHANGES" | grep -q '\[2,"beta-acme-v2",4\]'
printf '%s\n' "$CHANGES" | grep -q '\[4,"delta-acme",7\]'
printf '%s\n' "$CHANGES" | grep -q '"op":"delete","key":\[1\]'
if printf '%s\n' "$CHANGES" | grep -q 'gamma-beta'; then
  echo "policy changes leaked another tenant"
  exit 1
fi
stop_provider

# ------------------------------------------------------------- beta policy
PORT=$(free_port)
write_conf "$T/beta.conf" "$PORT" "expose_column=id
expose_column=name
expose_column=version
tenant_column=tenant_id
tenant_value=beta"
start_provider "$T/beta.conf"
SNAP=$(curl -sS -H "$AUTH" \
  "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10")
printf '%s\n' "$SNAP" | grep -q '"row_count":1'
printf '%s\n' "$SNAP" | grep -q '\[3,"gamma-beta-v2",5\]'
CHANGES=$(curl -sS -H "$AUTH" \
  "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=0&limit=100")
printf '%s\n' "$CHANGES" | grep -q '"next_cursor":4'
printf '%s\n' "$CHANGES" | grep -q '\[3,"gamma-beta-v2",5\]'
if printf '%s\n' "$CHANGES" | grep -q 'acme'; then
  echo "beta changes leaked another tenant"
  exit 1
fi
stop_provider

# --------------------------------------------------------- no policy (all)
PORT=$(free_port)
write_conf "$T/all.conf" "$PORT" ""
start_provider "$T/all.conf"
SNAP=$(curl -sS -H "$AUTH" \
  "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10")
printf '%s\n' "$SNAP" | grep -q '"columns":\["id","name","price","version","tenant_id"\]'
printf '%s\n' "$SNAP" | grep -q '"row_count":3'
printf '%s\n' "$SNAP" | grep -q 'gamma-beta-v2'
printf '%s\n' "$SNAP" | grep -q 'delta-acme'
stop_provider

# ------------------------------------------------- consumer follows policy
PORT=$(free_port)
write_conf "$T/acme-consumer.conf" "$PORT" "expose_column=id
expose_column=name
expose_column=version
tenant_column=tenant_id
tenant_value=acme"
start_provider "$T/acme-consumer.conf"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$T/sink.db" "$PORT" >"$T/sink.conf"
"$EXE" sync-config "$T/sink.conf" | grep -q 'sync ok'
DUMP=$("$EXE" dump-config "$T/sink.conf")
printf '%s\n' "$DUMP" | grep -q '^2|beta-acme-v2||4$'
printf '%s\n' "$DUMP" | grep -q '^4|delta-acme||7$'
if printf '%s\n' "$DUMP" | grep -q 'gamma-beta\|alpha-acme'; then
  echo "policy sync leaked another tenant"
  exit 1
fi
stop_provider

# ------------------------------------------------ writable policy refused
NEG="$T/neg.conf"
write_conf "$NEG" "$(free_port)" "expose_column=id
expose_column=name
expose_column=version
tenant_column=tenant_id
tenant_value=acme
write_mode=central-first"
run_serve_check "$NEG" "$T/neg.out" "policy datasets are read-only"

# ------------------------------------------- allowlist must expose id/version
write_conf "$NEG" "$(free_port)" "expose_column=name
tenant_column=tenant_id
tenant_value=acme"
run_serve_check "$NEG" "$T/neg.out" "expose_column must include id and version"

echo "ok ($PROVIDER policy)"
