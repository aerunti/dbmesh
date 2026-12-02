#!/usr/bin/env bash
# Schema evolution: add, rename and drop metadata through provider, consumer
# and registry.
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
P_PID=""
R_PID=""
cleanup() {
  [ -n "$P_PID" ] && kill "$P_PID" 2>/dev/null || true
  [ -n "$R_PID" ] && kill "$R_PID" 2>/dev/null || true
  [ -n "$P_PID" ] && wait "$P_PID" 2>/dev/null || true
  [ -n "$R_PID" ] && wait "$R_PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$SRC"

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

write_provider_v1() {
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nschema_version=1\n' "$SRC" "$1" >"$P_CONF"
}
write_provider_v2() {
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nschema_version=2\ncolumn=id|int64\ncolumn=name|text\ncolumn=price|text\ncolumn=version|int64\ncolumn=sku|text\n' "$SRC" "$1" >"$P_CONF"
}
write_provider_v3() {
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nschema_version=3\ncolumn=id|int64\ncolumn=name|text\ncolumn=cost|text\ncolumn=version|int64\ncolumn=sku|text\n' "$SRC" "$1" >"$P_CONF"
}
write_provider_v4() {
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nschema_version=4\ncolumn=id|int64\ncolumn=name|text\ncolumn=cost|text\ncolumn=version|int64\n' "$SRC" "$1" >"$P_CONF"
}

start_provider() {
  [ -n "$P_PID" ] && kill "$P_PID" 2>/dev/null || true
  [ -n "$P_PID" ] && wait "$P_PID" 2>/dev/null || true
  "$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
  P_PID=$!
  for i in $(seq 1 50); do grep -q listening "$P_OUT" 2>/dev/null && return 0; sleep 0.1; done
  cat "$P_OUT"
  exit 1
}

write_sink() {
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SINK" "$1" >"$S_CONF"
}

P1=$(free_port)
write_provider_v1 "$P1"
start_provider
write_sink "$P1"
"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
"$EXE" schema-show "$SINK" | grep -q 'schema_version=1 columns=id,name,price,version'

"$EXE" evolve-add "$SRC"
P2=$(free_port)
write_provider_v2 "$P2"
start_provider
write_sink "$P2"
"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
"$EXE" schema-show "$SINK" | grep -q 'schema_version=2'
"$EXE" schema-show "$SINK" | grep -q 'sku'
"$EXE" schema-row "$SINK" | grep -q 'sku-1'
SCHEMA2=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$P2/v1/datasets/items/schema")
printf '%s\n' "$SCHEMA2" | grep -q '"schema_version":2'
printf '%s\n' "$SCHEMA2" | grep -q '"name":"sku"'

printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret\n' "$REG" "$(free_port)" "$P2" >"$R_CONF"
REG_PORT=$(sed -n 's/^port=//p' "$R_CONF")
"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
R_PID=$!
for i in $(seq 1 50); do grep -q 'registry listening' "$R_OUT" 2>/dev/null && break; sleep 0.1; done
"$EXE" registry-crawl "$R_CONF" | grep -q 'registry crawl ok'
REG2=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets?dataset=items")
printf '%s\n' "$REG2" | grep -q '"schema_version":2'
printf '%s\n' "$REG2" | grep -q '"name":"sku"'

"$EXE" evolve-rename "$SRC"
P3=$(free_port)
write_provider_v3 "$P3"
start_provider
write_sink "$P3"
"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
"$EXE" schema-show "$SINK" | grep -q 'schema_version=3'
"$EXE" schema-show "$SINK" | grep -q 'cost'
"$EXE" schema-row "$SINK" | grep -q '10.00'

P4=$(free_port)
write_provider_v4 "$P4"
start_provider
write_sink "$P4"
"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
"$EXE" schema-show "$SINK" | grep -q 'schema_version=4'
SCHEMA4=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$P4/v1/datasets/items/schema")
printf '%s\n' "$SCHEMA4" | grep -q '"schema_version":4'
if printf '%s\n' "$SCHEMA4" | grep -q '"name":"sku"'; then
  echo "dropped column still published"
  exit 1
fi

printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret\n' "$REG" "$REG_PORT" "$P4" >"$R_CONF"
"$EXE" registry-crawl "$R_CONF" | grep -q 'registry crawl ok'
REG4=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$REG_PORT/v1/registry/datasets?dataset=items")
printf '%s\n' "$REG4" | grep -q '"schema_version":4'
if printf '%s\n' "$REG4" | grep -q '"name":"sku"'; then
  echo "registry retained dropped column"
  exit 1
fi

echo ok
