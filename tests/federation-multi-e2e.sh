#!/usr/bin/env bash
# Federation joins across three datasets (N-way equi-join on the on column).
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
P1_DB="$T/p1.db"
P2_DB="$T/p2.db"
P3_DB="$T/p3.db"
REG="$T/registry.db"
P1_CONF="$T/p1.conf"
P2_CONF="$T/p2.conf"
P3_CONF="$T/p3.conf"
R_CONF="$T/registry.conf"
P1_OUT="$T/p1.out"
P2_OUT="$T/p2.out"
P3_OUT="$T/p3.out"
R_OUT="$T/registry.out"
P1_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
P2_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
P3_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
REG_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
P1_PID=""
P2_PID=""
P3_PID=""
R_PID=""
cleanup() {
  for pid in "$P1_PID" "$P2_PID" "$P3_PID" "$R_PID"; do
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  done
  for pid in "$P1_PID" "$P2_PID" "$P3_PID" "$R_PID"; do
    [ -n "$pid" ] && wait "$pid" 2>/dev/null || true
  done
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$P1_DB"
"$EXE" seed "$P2_DB"
"$EXE" seed "$P3_DB"
python3 - "$P3_DB" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("update items set name = 'gamma' where id = 1")
c.execute("delete from items where id = 2")
c.commit()
c.close()
PY

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$P1_DB" "$P1_PORT" >"$P1_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$P2_DB" "$P2_PORT" >"$P2_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$P3_DB" "$P3_PORT" >"$P3_CONF"
printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret|90\nprovider=p2|127.0.0.1:%s|secret|50\nprovider=p3|127.0.0.1:%s|secret|10\n' \
  "$REG" "$REG_PORT" "$P1_PORT" "$P2_PORT" "$P3_PORT" >"$R_CONF"

"$EXE" serve "$P1_CONF" >"$P1_OUT" 2>&1 &
P1_PID=$!
"$EXE" serve "$P2_CONF" >"$P2_OUT" 2>&1 &
P2_PID=$!
"$EXE" serve "$P3_CONF" >"$P3_OUT" 2>&1 &
P3_PID=$!
"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
R_PID=$!
for i in $(seq 1 50); do
  grep -q listening "$P1_OUT" 2>/dev/null &&
  grep -q listening "$P2_OUT" 2>/dev/null &&
  grep -q listening "$P3_OUT" 2>/dev/null &&
  grep -q 'registry listening' "$R_OUT" 2>/dev/null && break
  sleep 0.1
done
grep -q listening "$P1_OUT" || { cat "$P1_OUT"; exit 1; }
grep -q listening "$P2_OUT" || { cat "$P2_OUT"; exit 1; }
grep -q listening "$P3_OUT" || { cat "$P3_OUT"; exit 1; }
grep -q 'registry listening' "$R_OUT" || { cat "$R_OUT"; exit 1; }
"$EXE" registry-crawl "$R_CONF" | grep -q 'registry crawl ok'

query() {
  local body="$1"
  curl -sS -X POST -H 'Authorization: Bearer regsecret' \
    -H 'Content-Type: application/json' --data-binary "$body" \
    "http://127.0.0.1:$REG_PORT/v1/registry/query"
}

# Money is not involved: a three-dataset inner join on id keeps only id 1.
INNER='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"},{"provider":"p2","dataset":"items","alias":"b"},{"provider":"p3","dataset":"items","alias":"c"}],"join":{"on":"id","type":"inner"},"columns":["a.id","a.name","b.name","c.name"],"limit":10}'
R=$(query "$INNER")
printf '%s' "$R" | python3 -m json.tool >/dev/null
printf '%s\n' "$R" | grep -q '"row_count":1'
printf '%s\n' "$R" | grep -q '\[1,"alpha","alpha","gamma"\]'
printf '%s\n' "$R" | grep -q '"join":"inner"'
printf '%s\n' "$R" | grep -q '"pushdown"'
printf '%s\n' "$R" | grep -q '"alias":"c"'

# A three-dataset left join keeps id 2 with a null for the missing p3 row.
LEFT='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"},{"provider":"p2","dataset":"items","alias":"b"},{"provider":"p3","dataset":"items","alias":"c"}],"join":{"on":"id","type":"left"},"columns":["a.id","a.name","b.name","c.name"],"limit":10}'
R=$(query "$LEFT")
printf '%s\n' "$R" | grep -q '"row_count":2'
printf '%s\n' "$R" | grep -q '\[1,"alpha","alpha","gamma"\]'
printf '%s\n' "$R" | grep -q '\[2,"beta","beta",null\]'

# Aggregation across the three-way join.
AGG='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"},{"provider":"p2","dataset":"items","alias":"b"},{"provider":"p3","dataset":"items","alias":"c"}],"join":{"on":"id","type":"inner"},"aggregate":{"count":true},"limit":10}'
R=$(query "$AGG")
printf '%s\n' "$R" | grep -q '"rows":\[\[1\]\]'

# A join with a single dataset is still rejected.
ONE='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"}],"join":{"on":"id","type":"inner"},"limit":10}'
R=$(query "$ONE")
printf '%s\n' "$R" | grep -q 'at least two datasets'

echo ok
