#!/usr/bin/env bash
# Edge placement: a synced local mirror serves read-only datasets with role=edge.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
MIRROR="$T/edge.db"
P_CONF="$T/provider.conf"
S_CONF="$T/sink.conf"
E_CONF="$T/edge.conf"
P_OUT="$T/provider.out"
E_OUT="$T/edge.out"
PP=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
EP=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
EPID=""
cleanup() {
  [ -n "$EPID" ] && kill "$EPID" 2>/dev/null || true
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$EPID" ] && wait "$EPID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$SRC"

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$PP" >"$P_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$MIRROR" "$PP" >"$S_CONF"
printf 'kind=edge\nsqlite=%s\nport=%s\ntoken=secret\n' "$MIRROR" "$EP" >"$E_CONF"

"$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$P_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$P_OUT" || { cat "$P_OUT"; exit 1; }
"$EXE" sync-config "$S_CONF" >/dev/null

"$EXE" serve "$E_CONF" >"$E_OUT" 2>&1 &
EPID=$!
for i in $(seq 1 50); do grep -q listening "$E_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$E_OUT" || { cat "$E_OUT"; exit 1; }

AUTH='Authorization: Bearer secret'
HEALTH=$(curl -sS -H "$AUTH" "http://127.0.0.1:$EP/v1/health")
printf '%s\n' "$HEALTH" | grep -q '"role":"edge"'
MANIFEST=$(curl -sS -H "$AUTH" "http://127.0.0.1:$EP/v1/manifest")
printf '%s\n' "$MANIFEST" | grep -q '"role":"edge"'
printf '%s\n' "$MANIFEST" | grep -q '"write_mode":"none"'
printf '%s\n' "$MANIFEST" | grep -q '"operations":\[\]'
SCHEMA=$(curl -sS -H "$AUTH" "http://127.0.0.1:$EP/v1/datasets/items/schema")
printf '%s\n' "$SCHEMA" | grep -q '"name":"id"'
SNAP=$(curl -sS -H "$AUTH" "http://127.0.0.1:$EP/v1/datasets/items/snapshot?page=1&limit=10")
printf '%s\n' "$SNAP" | grep -q '"row_count":2'
printf '%s\n' "$SNAP" | grep -q '\[1,"alpha","10.00",1\]'
Q=$(curl -sS -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","columns":["id","name"],"filters":[{"column":"id","op":"eq","value":2}],"limit":5}' \
  "http://127.0.0.1:$EP/v1/query")
printf '%s\n' "$Q" | grep -q '"row_count":1'
printf '%s\n' "$Q" | grep -q '\[2,"beta"\]'
CHANGES=$(curl -sS -H "$AUTH" "http://127.0.0.1:$EP/v1/datasets/items/changes?cursor=0&limit=10")
printf '%s\n' "$CHANGES" | grep -q '"changes":\[\]'
OP=$(curl -sS -o /dev/null -w '%{http_code}' -H "$AUTH" -H 'Content-Type: application/json' \
  --data-binary '{"operation_id":"edge-op","type":"item.create","payload":{"id":9,"name":"x","price":"1"}}' \
  "http://127.0.0.1:$EP/v1/operations")
[ "$OP" = "501" ]

"$EXE" mutate "$SRC"
"$EXE" sync-config "$S_CONF" >/dev/null
UPDATED=$(curl -sS -H "$AUTH" "http://127.0.0.1:$EP/v1/datasets/items/snapshot?page=1&limit=10")
printf '%s\n' "$UPDATED" | grep -q '\[2,"beta-v2","22.00",3\]'
printf '%s\n' "$UPDATED" | grep -q '"row_count":2'

echo ok
