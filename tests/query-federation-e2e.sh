#!/usr/bin/env bash
# Read-only federated query across registered providers.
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
REG_PID=""
cleanup() {
  [ -n "$P1_PID" ] && kill "$P1_PID" 2>/dev/null || true
  [ -n "$P2_PID" ] && kill "$P2_PID" 2>/dev/null || true
  [ -n "$REG_PID" ] && kill "$REG_PID" 2>/dev/null || true
  [ -n "$P1_PID" ] && wait "$P1_PID" 2>/dev/null || true
  [ -n "$P2_PID" ] && wait "$P2_PID" 2>/dev/null || true
  [ -n "$REG_PID" ] && wait "$REG_PID" 2>/dev/null || true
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
printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret\nprovider=p2|127.0.0.1:%s|secret\n' "$REG" "$REG_PORT" "$P1_PORT" "$P2_PORT" >"$R_CONF"

"$EXE" serve "$P1_CONF" >"$P1_OUT" 2>&1 &
P1_PID=$!
"$EXE" serve "$P2_CONF" >"$P2_OUT" 2>&1 &
P2_PID=$!
"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
REG_PID=$!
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

cat >"$T/query.json" <<'JSON'
{"datasets":[{"provider":"p1","dataset":"items"},{"provider":"p2","dataset":"items"}],"columns":["id","name"],"limit":100}
JSON
RESULT=$(curl -sS -X POST -H 'Authorization: Bearer regsecret' \
  -H 'Content-Type: application/json' --data-binary @"$T/query.json" \
  "http://127.0.0.1:$REG_PORT/v1/registry/query")
printf '%s' "$RESULT" | python3 -m json.tool >/dev/null || {
  echo "invalid federation JSON: $RESULT" >&2
  exit 1
}
printf '%s\n' "$RESULT" | grep -q '"success":true'
printf '%s\n' "$RESULT" | grep -q '"row_count":4'
printf '%s\n' "$RESULT" | grep -q '\[1,"alpha"\]'
printf '%s\n' "$RESULT" | grep -q '\[2,"beta"\]'
printf '%s\n' "$RESULT" | grep -q '\[2,"beta-v2"\]'
printf '%s\n' "$RESULT" | grep -q '\[3,"gamma"\]'
printf '%s\n' "$RESULT" | grep -q '"provider":"p1"'
printf '%s\n' "$RESULT" | grep -q '"provider":"p2"'

cat >"$T/filter.json" <<'JSON'
{"datasets":[{"provider":"p1","dataset":"items"}],"columns":["id","name"],"filters":[{"column":"id","op":"eq","value":2}],"limit":10}
JSON
FILTERED=$(curl -sS -X POST -H 'Authorization: Bearer regsecret' \
  -H 'Content-Type: application/json' --data-binary @"$T/filter.json" \
  "http://127.0.0.1:$REG_PORT/v1/registry/query")
printf '%s' "$FILTERED" | python3 -m json.tool >/dev/null
printf '%s\n' "$FILTERED" | grep -q '"row_count":1'
printf '%s\n' "$FILTERED" | grep -q '\[2,"beta"\]'

cat >"$T/limit.json" <<'JSON'
{"datasets":[{"provider":"p1","dataset":"items"},{"provider":"p2","dataset":"items"}],"columns":["id"],"limit":3}
JSON
LIMITED=$(curl -sS -X POST -H 'Authorization: Bearer regsecret' \
  -H 'Content-Type: application/json' --data-binary @"$T/limit.json" \
  "http://127.0.0.1:$REG_PORT/v1/registry/query")
printf '%s\n' "$LIMITED" | grep -q '"row_count":3'

PROV_UNAUTH=$(curl -sS -o /dev/null -w '%{http_code}' \
  -X POST -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","limit":1}' \
  "http://127.0.0.1:$P1_PORT/v1/query")
[ "$PROV_UNAUTH" = "401" ]
BAD_COLUMN=$(curl -sS -o /dev/null -w '%{http_code}' \
  -X POST -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","columns":["missing"],"limit":1}' \
  "http://127.0.0.1:$P1_PORT/v1/query")
[ "$BAD_COLUMN" = "400" ]

cat >"$T/missing.json" <<'JSON'
{"datasets":[{"provider":"missing","dataset":"items"}],"columns":["id"],"limit":10}
JSON
MISSING=$(curl -sS -o /dev/null -w '%{http_code}' -X POST \
  -H 'Authorization: Bearer regsecret' -H 'Content-Type: application/json' \
  --data-binary @"$T/missing.json" \
  "http://127.0.0.1:$REG_PORT/v1/registry/query")
[ "$MISSING" = "502" ]

echo ok
