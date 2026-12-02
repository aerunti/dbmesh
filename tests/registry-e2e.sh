#!/usr/bin/env bash
# Registry/index metadata-only: crawl provider manifests, register, update and
# query datasets by name.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
REG="$T/registry.db"
P_CONF="$T/provider.conf"
R_CONF="$T/registry.conf"
P_OUT="$T/provider.out"
R_OUT="$T/registry.out"
PROV_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
REG_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PROV_PID=""
REG_PID=""
cleanup() {
  [ -n "$PROV_PID" ] && kill "$PROV_PID" 2>/dev/null || true
  [ -n "$REG_PID" ] && kill "$REG_PID" 2>/dev/null || true
  [ -n "$PROV_PID" ] && wait "$PROV_PID" 2>/dev/null || true
  [ -n "$REG_PID" ] && wait "$REG_PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$SRC"

write_provider() {
  local port="$1" version="$2"
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ndataset_version=%s\n' "$SRC" "$port" "$version" >"$P_CONF"
}

start_provider() {
  "$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
  PROV_PID=$!
  for i in $(seq 1 50); do grep -q listening "$P_OUT" 2>/dev/null && return 0; sleep 0.1; done
  cat "$P_OUT"
  exit 1
}

write_provider "$PROV_PORT" 1
start_provider

printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret\n' "$REG" "$REG_PORT" "$PROV_PORT" >"$R_CONF"
"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
REG_PID=$!
for i in $(seq 1 50); do grep -q 'registry listening' "$R_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q 'registry listening' "$R_OUT" || { cat "$R_OUT"; exit 1; }

"$EXE" registry-crawl "$R_CONF" | grep -q 'registry crawl ok'

HEALTH=$(curl -sS "http://127.0.0.1:$REG_PORT/v1/registry/health")
printf '%s\n' "$HEALTH" | grep -q '"status":"ok"'
UNAUTH=$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:$REG_PORT/v1/registry/datasets")
[ "$UNAUTH" = "401" ]

LIST=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets")
printf '%s\n' "$LIST" | grep -q '"provider":"p1"'
printf '%s\n' "$LIST" | grep -q '"dataset":"items"'
printf '%s\n' "$LIST" | grep -q '"version":1'
printf '%s\n' "$LIST" | grep -q '"columns":\['
if printf '%s\n' "$LIST" | grep -q '"rows"'; then
  echo "registry leaked row data"
  exit 1
fi

BY_NAME=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets?dataset=items")
printf '%s\n' "$BY_NAME" | grep -q '"version":1'
SEARCH=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets?q=ite")
printf '%s\n' "$SEARCH" | grep -q '"dataset":"items"'
MISS=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets?q=missing")
printf '%s\n' "$MISS" | grep -q '"datasets":\[\]'

PROVIDERS=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/providers")
printf '%s\n' "$PROVIDERS" | grep -q '"id":"p1"'
printf '%s\n' "$PROVIDERS" | grep -q '"last_error":""'

# Update: restart the provider with a new dataset version and crawl again.
kill "$PROV_PID" 2>/dev/null || true
wait "$PROV_PID" 2>/dev/null || true
PROV_PID=""
NEW_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
write_provider "$NEW_PORT" 2
start_provider
printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret\n' "$REG" "$REG_PORT" "$NEW_PORT" >"$R_CONF"
"$EXE" registry-crawl "$R_CONF" | grep -q 'registry crawl ok'

HTTP_CRAWL=$(curl -sS -X POST -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/crawl")
printf '%s\n' "$HTTP_CRAWL" | grep -q '"status":"ok"'
printf '%s\n' "$HTTP_CRAWL" | grep -q '"datasets":1'

UPDATED=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets?dataset=items")
printf '%s\n' "$UPDATED" | grep -q '"version":2'
COUNT=$(printf '%s\n' "$UPDATED" | grep -o '"dataset":"items"' | wc -l | tr -d ' ')
[ "$COUNT" = "1" ]

echo ok
