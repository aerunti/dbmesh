#!/usr/bin/env bash
# Observability: metrics, readiness, dependency status, dataset/query and
# outbox/registry counters.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
REG="$T/registry.db"
P_CONF="$T/provider.conf"
R_CONF="$T/registry.conf"
P_OUT="$T/provider.out"
R_OUT="$T/registry.out"
P_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
R_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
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
"$EXE" outbox-add "$SINK" e1 >/dev/null

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$P_PORT" >"$P_CONF"
printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret\nmetrics_outbox_db=%s\n' \
  "$REG" "$R_PORT" "$P_PORT" "$SINK" >"$R_CONF"

"$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
P_PID=$!
"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
R_PID=$!
for i in $(seq 1 50); do
  grep -q listening "$P_OUT" 2>/dev/null &&
  grep -q 'registry listening' "$R_OUT" 2>/dev/null && break
  sleep 0.1
done
grep -q listening "$P_OUT" || { cat "$P_OUT"; exit 1; }
grep -q 'registry listening' "$R_OUT" || { cat "$R_OUT"; exit 1; }
"$EXE" registry-crawl "$R_CONF" | grep -q 'registry crawl ok'

# Generate traffic.
curl -sS "http://127.0.0.1:$P_PORT/v1/health" >/dev/null
curl -sS -H 'Authorization: Bearer secret' "http://127.0.0.1:$P_PORT/v1/manifest" >/dev/null
curl -sS -H 'Authorization: Bearer secret' "http://127.0.0.1:$P_PORT/v1/datasets/items/schema" >/dev/null
curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$P_PORT/v1/datasets/items/snapshot?page=1&limit=10" >/dev/null
curl -sS -X POST -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  --data-binary '{"dataset":"items","columns":["id","name"],"limit":10}' \
  "http://127.0.0.1:$P_PORT/v1/query" >/dev/null
curl -sS -o /dev/null "http://127.0.0.1:$P_PORT/v1/datasets/items/schema"
curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$R_PORT/v1/registry/datasets" >/dev/null
curl -sS -o /dev/null -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$R_PORT/v1/registry/providers"

READY=$(curl -sS "http://127.0.0.1:$P_PORT/v1/ready")
printf '%s\n' "$READY" | grep -q '"status":"ready"'
printf '%s\n' "$READY" | grep -q '"source":"ok"'

METRICS=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$P_PORT/v1/metrics")
printf '%s' "$METRICS" | python3 -m json.tool >/dev/null
printf '%s\n' "$METRICS" | grep -q '"role":"provider"'
printf '%s\n' "$METRICS" | grep -q '"requests":{"total":'
printf '%s\n' "$METRICS" | grep -q '"manifest":'
printf '%s\n' "$METRICS" | grep -q '"snapshot":'
printf '%s\n' "$METRICS" | grep -q '"query":'
printf '%s\n' "$METRICS" | grep -q '"client_errors":1'
printf '%s\n' "$METRICS" | grep -q '"watermark":2'
printf '%s\n' "$METRICS" | grep -q '"snapshot_pages":1'
printf '%s\n' "$METRICS" | grep -q '"rows":'
printf '%s\n' "$METRICS" | grep -q '"outbox":{"pending":0'
UNAUTH=$(curl -sS -o /dev/null -w '%{http_code}' \
  "http://127.0.0.1:$P_PORT/v1/metrics")
[ "$UNAUTH" = "401" ]

RREADY=$(curl -sS "http://127.0.0.1:$R_PORT/v1/registry/ready")
printf '%s\n' "$RREADY" | grep -q '"status":"ready"'
RMETRICS=$(curl -sS -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$R_PORT/v1/registry/metrics")
printf '%s' "$RMETRICS" | python3 -m json.tool >/dev/null
printf '%s\n' "$RMETRICS" | grep -q '"role":"registry"'
printf '%s\n' "$RMETRICS" | grep -q '"providers":{"count":1'
printf '%s\n' "$RMETRICS" | grep -q '"datasets":{"count":1'
printf '%s\n' "$RMETRICS" | grep -q '"max_lag_ms":'
printf '%s\n' "$RMETRICS" | grep -q '"outbox":{"pending":1'
printf '%s\n' "$RMETRICS" | grep -q '"registry_datasets":'
RUNAUTH=$(curl -sS -o /dev/null -w '%{http_code}' \
  "http://127.0.0.1:$R_PORT/v1/registry/metrics")
[ "$RUNAUTH" = "401" ]

# Readiness must fail when the source dependency disappears.
SRC2="$T/source2.db"
P2_CONF="$T/provider2.conf"
P2_OUT="$T/provider2.out"
P2_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
"$EXE" seed "$SRC2"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC2" "$P2_PORT" >"$P2_CONF"
"$EXE" serve "$P2_CONF" >"$P2_OUT" 2>&1 &
P2_PID=$!
for i in $(seq 1 50); do grep -q listening "$P2_OUT" 2>/dev/null && break; sleep 0.1; done
rm -f "$SRC2"
CODE=$(curl -sS -o "$T/notready" -w '%{http_code}' \
  "http://127.0.0.1:$P2_PORT/v1/ready")
[ "$CODE" = "503" ]
grep -q '"status":"not_ready"' "$T/notready"
grep -q '"source":"error"' "$T/notready"
kill "$P2_PID" 2>/dev/null || true
wait "$P2_PID" 2>/dev/null || true

echo ok
