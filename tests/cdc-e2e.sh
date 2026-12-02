#!/usr/bin/env bash
# Native CDC: triggers append to items_change_log and /v1/changes follows the
# change-log sequence instead of polling item versions.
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
    printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$PORT" >"$CONF"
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
    printf 'kind=postgres\nhost=127.0.0.1\ndbport=5432\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n' "$PORT" >"$CONF"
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
    printf 'kind=mysql\nhost=127.0.0.1\ndbport=3307\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n' "$PORT" >"$CONF"
    ;;
  *)
    echo "usage: cdc-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

start() {
  "$EXE" serve "$CONF" >"$OUT" 2>&1 &
  PID=$!
  for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && return 0; sleep 0.1; done
  cat "$OUT"
  exit 1
}
start

mutate_sql() {
  case "$PROVIDER" in
    sqlite) "$EXE" mutate "$SRC" ;;
    postgres)
      psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
UPDATE items SET name = 'beta-v2', price = '22.00', version = 3 WHERE id = 2;
INSERT INTO items VALUES (3, 'gamma', '30.00', 4, 0);
UPDATE items SET deleted = 1, version = 5 WHERE id = 1;
SQL
      ;;
    mysql)
      podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
UPDATE items SET name = 'beta-v2', price = '22.00', version = 3 WHERE id = 2;
INSERT INTO items VALUES (3, 'gamma', '30.00', 4, 0);
UPDATE items SET deleted = 1, version = 5 WHERE id = 1;
SQL
      ;;
  esac
}

log_count() {
  case "$PROVIDER" in
    sqlite) python3 -c "import sqlite3; print(sqlite3.connect(r'$SRC').execute('select count(*) from items_change_log').fetchone()[0])" ;;
    postgres) psql -h 127.0.0.1 -U seed -d seed -tAc "select count(*) from items_change_log" ;;
    mysql) podman exec -i seed-mysql mysql -uroot -proot -N -B seed -e "select count(*) from items_change_log" ;;
  esac
}

# sqlite seeds with triggers: the two seed rows are already in the log.
if [ "$PROVIDER" = sqlite ]; then
  [ "$(log_count)" = "2" ]
  FIRST=2
else
  [ "$(log_count)" = "0" ]
  FIRST=0
fi

mutate_sql
RESP=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=$FIRST&limit=100")
printf '%s' "$RESP" | python3 -m json.tool >/dev/null
EXPECT=$((FIRST + 3))
printf '%s\n' "$RESP" | grep -q "\"next_cursor\":$EXPECT"
printf '%s\n' "$RESP" | grep -q "\"watermark\":$EXPECT"
printf '%s\n' "$RESP" | grep -q '\[2,"beta-v2","22.00",3\]'
printf '%s\n' "$RESP" | grep -q '\[3,"gamma","30.00",4\]'
printf '%s\n' "$RESP" | grep -q '"op":"delete","key":\[1\],"version":5'
[ "$(log_count)" = "$EXPECT" ]

# The cursor is the change-log sequence: no replay after it.
EMPTY=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=$EXPECT&limit=100")
printf '%s\n' "$EMPTY" | grep -q '"changes":\[\]'

# A later write gets a new sequence and is delivered from the same cursor.
case "$PROVIDER" in
  sqlite) python3 -c "import sqlite3; c=sqlite3.connect(r'$SRC'); c.execute('update items set version = 6 where id = 3'); c.commit()" ;;
  postgres) psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 -c "UPDATE items SET version = 6 WHERE id = 3" >/dev/null ;;
  mysql) podman exec -i seed-mysql mysql -uroot -proot seed -e "UPDATE items SET version = 6 WHERE id = 3" >/dev/null ;;
esac
NEXT=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=$EXPECT&limit=100")
printf '%s\n' "$NEXT" | grep -q '"version":6'
printf '%s\n' "$NEXT" | grep -q "\"next_cursor\":$((EXPECT + 1))"

echo "ok ($PROVIDER)"
