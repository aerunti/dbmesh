#!/usr/bin/env bash
# CDC for a configured generic dataset: per-table change log and triggers.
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
    python3 - "$SRC" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create table catalog (id integer primary key, sku text, name text, price text, version integer)")
c.execute("insert into catalog values (1, 'A-1', 'alpha', '10.00', 1)")
c.execute("insert into catalog values (2, 'B-2', 'beta', '20.00', 2)")
c.commit(); c.close()
PY
    printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ndataset=catalog\ntable=catalog\nrole=reference\nwrite_mode=none\ncolumn=id|int64\ncolumn=sku|text\ncolumn=name|text\ncolumn=price|text\ncolumn=version|int64\n' "$SRC" "$PORT" >"$CONF"
    ;;
  postgres)
    export PGPASSWORD=seed
    psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS catalog CASCADE;
DROP TABLE IF EXISTS catalog_change_log CASCADE;
DROP FUNCTION IF EXISTS dbmesh_catalog_cdc() CASCADE;
CREATE TABLE catalog (id BIGINT PRIMARY KEY, sku TEXT, name TEXT, price TEXT, version BIGINT);
INSERT INTO catalog VALUES (1, 'A-1', 'alpha', '10.00', 1), (2, 'B-2', 'beta', '20.00', 2);
SQL
    printf 'kind=postgres\nhost=127.0.0.1\ndbport=5432\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\ndataset=catalog\ntable=catalog\nrole=reference\nwrite_mode=none\ncolumn=id|int64\ncolumn=sku|text\ncolumn=name|text\ncolumn=price|text\ncolumn=version|int64\n' "$PORT" >"$CONF"
    ;;
  mysql)
    podman start seed-mysql >/dev/null 2>&1 || true
    podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
DROP TRIGGER IF EXISTS catalog_cdc_insert;
DROP TRIGGER IF EXISTS catalog_cdc_update;
DROP TRIGGER IF EXISTS catalog_cdc_delete;
DROP TABLE IF EXISTS catalog_change_log;
DROP TABLE IF EXISTS catalog;
CREATE TABLE catalog (id BIGINT PRIMARY KEY, sku TEXT, name TEXT, price TEXT, version BIGINT);
INSERT INTO catalog VALUES (1, 'A-1', 'alpha', '10.00', 1), (2, 'B-2', 'beta', '20.00', 2);
SQL
    printf 'kind=mysql\nhost=127.0.0.1\ndbport=3307\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\ndataset=catalog\ntable=catalog\nrole=reference\nwrite_mode=none\ncolumn=id|int64\ncolumn=sku|text\ncolumn=name|text\ncolumn=price|text\ncolumn=version|int64\n' "$PORT" >"$CONF"
    ;;
  *)
    echo "usage: generic-cdc-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

"$EXE" serve "$CONF" >"$OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT"; exit 1; }

case "$PROVIDER" in
  sqlite)
    python3 - "$SRC" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("insert into catalog values (3, 'C-3', 'gamma', '30.00', 3)")
c.execute("update catalog set price = '22.00', version = 4 where id = 2")
c.execute("delete from catalog where id = 1")
c.commit(); c.close()
PY
    ;;
  postgres)
    psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
INSERT INTO catalog VALUES (3, 'C-3', 'gamma', '30.00', 3);
UPDATE catalog SET price = '22.00', version = 4 WHERE id = 2;
DELETE FROM catalog WHERE id = 1;
SQL
    ;;
  mysql)
    podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
INSERT INTO catalog VALUES (3, 'C-3', 'gamma', '30.00', 3);
UPDATE catalog SET price = '22.00', version = 4 WHERE id = 2;
DELETE FROM catalog WHERE id = 1;
SQL
    ;;
esac

RESP=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/datasets/catalog/changes?cursor=0&limit=100")
printf '%s' "$RESP" | python3 -m json.tool >/dev/null
printf '%s\n' "$RESP" | grep -q '"next_cursor":3'
printf '%s\n' "$RESP" | grep -q '"watermark":3'
printf '%s\n' "$RESP" | grep -q '\[3,"C-3","gamma","30.00",3\]'
printf '%s\n' "$RESP" | grep -q '\[2,"B-2","beta","22.00",4\]'
printf '%s\n' "$RESP" | grep -q '"op":"delete","key":\[1\],"version":1'

EMPTY=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/datasets/catalog/changes?cursor=3&limit=100")
printf '%s\n' "$EMPTY" | grep -q '"changes":\[\]'

echo "ok ($PROVIDER generic-cdc)"
