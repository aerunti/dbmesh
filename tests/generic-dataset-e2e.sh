#!/usr/bin/env bash
# Generic dataset publication: a configured table (catalog) is published with
# its own name, columns, role and write_mode, not the built-in items table.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
REG="$T/registry.db"
P_CONF="$T/provider.conf"
S_CONF="$T/sink.conf"
R_CONF="$T/registry.conf"
P_OUT="$T/provider.out"
R_OUT="$T/registry.out"
PP=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
RP=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
RPID=""
cleanup() {
  [ -n "$RPID" ] && kill "$RPID" 2>/dev/null || true
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$RPID" ] && wait "$RPID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$SRC"
python3 - "$SRC" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create table catalog (id integer primary key, sku text, name text, price text, version integer)")
c.execute("insert into catalog values (1, 'A-1', 'alpha', '10.00', 1)")
c.execute("insert into catalog values (2, 'B-2', 'beta', '20.00', 2)")
c.commit()
c.close()
PY

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ndataset=catalog\ntable=catalog\nrole=reference\naccess=authenticated\nwrite_mode=none\nschema_version=1\ncolumn=id|int64\ncolumn=sku|text\ncolumn=name|text\ncolumn=price|text\ncolumn=version|int64\n' \
  "$SRC" "$PP" >"$P_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ndataset=catalog\n' "$SINK" "$PP" >"$S_CONF"
printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret|80\n' \
  "$REG" "$RP" "$PP" >"$R_CONF"

"$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$P_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$P_OUT" || { cat "$P_OUT"; exit 1; }

AUTH='Authorization: Bearer secret'
MANIFEST=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PP/v1/manifest")
printf '%s\n' "$MANIFEST" | grep -q '"name":"localhost/catalog"'
printf '%s\n' "$MANIFEST" | grep -q '"name":"catalog"'
printf '%s\n' "$MANIFEST" | grep -q '"role":"reference"'
printf '%s\n' "$MANIFEST" | grep -q '"write_mode":"none"'
printf '%s\n' "$MANIFEST" | grep -q '"operations":\[\]'
printf '%s\n' "$MANIFEST" | grep -q '"feed":"poll"'
printf '%s\n' "$MANIFEST" | grep -q '"primary_key":\["id"\]'

SCHEMA=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PP/v1/datasets/catalog/schema")
printf '%s\n' "$SCHEMA" | grep -q '"dataset":"catalog"'
printf '%s\n' "$SCHEMA" | grep -q '"name":"sku"'

SNAP=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PP/v1/datasets/catalog/snapshot?page=1&limit=10")
printf '%s\n' "$SNAP" | grep -q '"row_count":2'
printf '%s\n' "$SNAP" | grep -q '\[1,"A-1","alpha","10.00",1\]'

QUERY=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"catalog","columns":["id","sku"],"filters":[{"column":"sku","op":"eq","value":"B-2"}],"limit":5}' \
  "http://127.0.0.1:$PP/v1/query")
printf '%s\n' "$QUERY" | grep -q '"dataset":"catalog"'
printf '%s\n' "$QUERY" | grep -q '\[2,"B-2"\]'

CHANGES=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PP/v1/datasets/catalog/changes?cursor=0&limit=10")
printf '%s\n' "$CHANGES" | grep -q '"changes":\[\]'

OP=$(curl -sS -o /dev/null -w '%{http_code}' -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"operation_id":"x","type":"item.create","payload":{"id":9,"name":"x","price":"1"}}' \
  "http://127.0.0.1:$PP/v1/operations")
[ "$OP" = "501" ]

"$EXE" sync-config "$S_CONF" >/dev/null
DUMP=$("$EXE" dump-config "$S_CONF")
printf '%s\n' "$DUMP" | grep -q '^1|alpha|10.00|1$'
printf '%s\n' "$DUMP" | grep -q '^2|beta|20.00|2$'

python3 - "$SRC" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("update catalog set price = '22.00', version = 3 where id = 2")
c.commit()
c.close()
PY
CHANGES=$(curl -sS -H "$AUTH" "http://127.0.0.1:$PP/v1/datasets/catalog/changes?cursor=0&limit=10")
printf '%s\n' "$CHANGES" | grep -q '"next_cursor":1'
printf '%s\n' "$CHANGES" | grep -q '\[2,"B-2","beta","22.00",3\]'
"$EXE" sync-config "$S_CONF" >/dev/null
DUMP=$("$EXE" dump-config "$S_CONF")
printf '%s\n' "$DUMP" | grep -q '^2|beta|22.00|3$'

"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
RPID=$!
for i in $(seq 1 50); do grep -q 'registry listening' "$R_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q 'registry listening' "$R_OUT" || { cat "$R_OUT"; exit 1; }
"$EXE" registry-crawl "$R_CONF" >/dev/null
DATASETS=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$RP/v1/registry/datasets?dataset=catalog")
printf '%s\n' "$DATASETS" | grep -q '"dataset":"catalog"'
printf '%s\n' "$DATASETS" | grep -q '"role":"reference"'
FED=$(curl -sS -H 'Authorization: Bearer regsecret' -H 'Content-Type: application/json' \
  --data-binary '{"datasets":[{"provider":"p1","dataset":"catalog","alias":"c"}],"columns":["id","sku"],"limit":10}' \
  "http://127.0.0.1:$RP/v1/registry/query")
printf '%s\n' "$FED" | grep -q '"row_count":2'
printf '%s\n' "$FED" | grep -q '\[2,"B-2"\]'

echo ok
