#!/usr/bin/env bash
# Registry trust/ranking and federated pushdown/inner-left join/aggregation.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
P1_DB="$T/p1.db"
P2_DB="$T/p2.db"
REG="$T/registry.db"
P1_CONF="$T/p1.conf"
P2_CONF="$T/p2.conf"
R_CONF="$T/registry.conf"
P1_OUT="$T/p1.out"
P2_OUT="$T/p2.out"
R_OUT="$T/registry.out"
P1_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
P2_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
REG_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
P1_PID=""
P2_PID=""
R_PID=""
cleanup() {
  for pid in "$P1_PID" "$P2_PID" "$R_PID"; do
    [ -n "$pid" ] && kill "$pid" 2>/dev/null || true
  done
  for pid in "$P1_PID" "$P2_PID" "$R_PID"; do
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
"$EXE" mutate "$P2_DB"

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$P1_DB" "$P1_PORT" >"$P1_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$P2_DB" "$P2_PORT" >"$P2_CONF"
printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret|90\nprovider=p2|127.0.0.1:%s|secret|10\n' \
  "$REG" "$REG_PORT" "$P1_PORT" "$P2_PORT" >"$R_CONF"

"$EXE" serve "$P1_CONF" >"$P1_OUT" 2>&1 &
P1_PID=$!
"$EXE" serve "$P2_CONF" >"$P2_OUT" 2>&1 &
P2_PID=$!
"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
R_PID=$!
for i in $(seq 1 50); do
  grep -q listening "$P1_OUT" 2>/dev/null &&
  grep -q listening "$P2_OUT" 2>/dev/null &&
  grep -q 'registry listening' "$R_OUT" 2>/dev/null && break
  sleep 0.1
done
grep -q listening "$P1_OUT" || { cat "$P1_OUT"; exit 1; }
grep -q listening "$P2_OUT" || { cat "$P2_OUT"; exit 1; }
grep -q 'registry listening' "$R_OUT" || { cat "$R_OUT"; exit 1; }
"$EXE" registry-crawl "$R_CONF" | grep -q 'registry crawl ok'

# Trust/ranking.
DATASETS=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets")
printf '%s\n' "$DATASETS" | grep -q '"provider":"p1".*"trust":90.*"rank":1'
printf '%s\n' "$DATASETS" | grep -q '"provider":"p2".*"trust":10.*"rank":2'
FILTERED=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets?min_trust=50")
printf '%s\n' "$FILTERED" | grep -q '"provider":"p1"'
if printf '%s\n' "$FILTERED" | grep -q '"provider":"p2"'; then
  echo "min_trust did not filter datasets"
  exit 1
fi
PROVIDERS=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/providers?min_trust=50")
printf '%s\n' "$PROVIDERS" | grep -q '"id":"p1"'
if printf '%s\n' "$PROVIDERS" | grep -q '"id":"p2"'; then
  echo "min_trust did not filter providers"
  exit 1
fi

query() {
  local name="$1"
  local body="$2"
  curl -sS -X POST -H 'Authorization: Bearer regsecret' \
    -H 'Content-Type: application/json' --data-binary "$body" \
    "http://127.0.0.1:$REG_PORT/v1/registry/query"
}

INNER='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"},{"provider":"p2","dataset":"items","alias":"b"}],"join":{"left":"a","right":"b","on":"id","type":"inner"},"columns":["a.id","a.name","b.name"],"limit":10}'
R=$(query inner "$INNER")
printf '%s' "$R" | python3 -m json.tool >/dev/null
printf '%s\n' "$R" | grep -q '"row_count":1'
printf '%s\n' "$R" | grep -q '\[2,"beta","beta-v2"\]'
printf '%s\n' "$R" | grep -q '"join":"inner"'
printf '%s\n' "$R" | grep -q '"pushdown"'
printf '%s\n' "$R" | grep -q '"dataset":"items"'

LEFT='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"},{"provider":"p2","dataset":"items","alias":"b"}],"join":{"left":"a","right":"b","on":"id","type":"left"},"columns":["a.id","a.name","b.name"],"limit":10}'
R=$(query left "$LEFT")
printf '%s\n' "$R" | grep -q '"row_count":2'
printf '%s\n' "$R" | grep -q '\[1,"alpha",null\]'
printf '%s\n' "$R" | grep -q '\[2,"beta","beta-v2"\]'

AGG='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"}],"aggregate":{"count":true},"limit":10}'
R=$(query agg "$AGG")
printf '%s\n' "$R" | grep -q '"columns":\["count"\]'
printf '%s\n' "$R" | grep -q '"rows":\[\[2\]\]'

GROUP='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"}],"columns":["a.name"],"aggregate":{"count":true},"group_by":["a.name"],"limit":10}'
R=$(query group "$GROUP")
printf '%s\n' "$R" | grep -q '\["alpha",1\]'
printf '%s\n' "$R" | grep -q '\["beta",1\]'

SUM='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"}],"aggregate":{"count":true,"sum":"a.version"},"limit":10}'
R=$(query sum "$SUM")
printf '%s\n' "$R" | grep -q '"count","sum"'
printf '%s\n' "$R" | grep -q '\[2,3\]'

FILTERED_AGG='{"datasets":[{"provider":"p1","dataset":"items","alias":"a"}],"filters":[{"column":"a.id","op":"eq","value":2}],"aggregate":{"count":true},"limit":10}'
R=$(query filtered "$FILTERED_AGG")
printf '%s\n' "$R" | grep -q '"rows":\[\[1\]\]'
printf '%s\n' "$R" | grep -q '"filters":\[{"column":"id","op":"eq","value":2}\]'

echo ok
