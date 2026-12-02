#!/usr/bin/env bash
# FR-41: JSON request logs from the provider and structured sync logs from the
# consumer.
set -euo pipefail
SEEDC=${1:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
LOG="$T/provider.log"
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
"$EXE" seed "$SRC"

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

start_provider() {
  local port="$1" extra="$2" log="$3"
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n%s\n' \
    "$SRC" "$port" "$extra" >"$T/provider.conf"
  "$EXE" serve "$T/provider.conf" >"$log" 2>&1 &
  PID=$!
  for i in $(seq 1 50); do grep -q listening "$log" 2>/dev/null && return 0; sleep 0.1; done
  cat "$log"
  exit 1
}

stop_provider() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  PID=""
}

AUTH='Authorization: Bearer secret'
PORT=$(free_port)
start_provider "$PORT" "" "$LOG"

curl -sS -H "$AUTH" -H 'X-Request-ID: log-schema-1' \
  "http://127.0.0.1:$PORT/v1/datasets/items/schema" >/dev/null
curl -sS -H "$AUTH" -H 'X-Request-ID: log-snap-1' \
  "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10" >/dev/null
curl -sS -H "$AUTH" -H 'X-Request-ID: log-op-1' -H 'Content-Type: application/json' \
  --data-binary '{"operation_id":"op-log-1","type":"item.create","payload":{"id":9,"name":"logged","price":"9.00"}}' \
  "http://127.0.0.1:$PORT/v1/operations" >/dev/null
curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/metrics" >/dev/null

python3 - "$LOG" <<'PY'
import json, sys

lines = [json.loads(line) for line in open(sys.argv[1]) if line.startswith("{")]
by_id = {entry.get("request_id"): entry for entry in lines}

def check(cond, message):
    if not cond:
        raise SystemExit("structured log failed: " + message)

schema = by_id.get("log-schema-1")
check(schema is not None, "missing schema request log")
check(schema["role"] == "provider", "schema role")
check(schema["route"] == "schema", "schema route")
check(schema["status"] == 200, "schema status")
check(schema["method"] == "GET", "schema method")
check(schema["dataset"] == "items", "schema dataset")
check(schema["latency_ms"] >= 0, "schema latency")

snap = by_id.get("log-snap-1")
check(snap is not None and snap["route"] == "snapshot" and snap["status"] == 200,
      "snapshot log")

op = by_id.get("log-op-1")
check(op is not None, "missing operation log")
check(op["route"] == "operations" and op["status"] == 200, "operation route/status")
check(op["operation_id"] == "op-log-1", "operation_id field")

generated = [entry for entry in lines
             if entry.get("route") == "metrics" and entry.get("request_id", "").startswith("dm-")]
check(len(generated) == 1, "generated request id")
print("provider-logs-ok")
PY
stop_provider

# ---------------------------------------------------------- rate limited log
PORT=$(free_port)
start_provider "$PORT" "rate_limit_per_minute=1" "$T/limited.log"
curl -sS -H "$AUTH" "http://127.0.0.1:$PORT/v1/datasets/items/schema" >/dev/null
curl -sS -H "$AUTH" -H 'X-Request-ID: log-429-1' \
  "http://127.0.0.1:$PORT/v1/datasets/items/schema" >/dev/null
python3 - "$T/limited.log" <<'PY'
import json, sys
lines = [json.loads(line) for line in open(sys.argv[1]) if line.startswith("{")]
limited = [e for e in lines if e.get("request_id") == "log-429-1"]
if len(limited) != 1 or limited[0]["status"] != 429 or limited[0]["route"] != "schema":
    raise SystemExit("structured log failed: 429 log")
print("rate-limit-log-ok")
PY
stop_provider

# ---------------------------------------------------------- consumer logs
PORT=$(free_port)
start_provider "$PORT" "" "$T/consumer-provider.log"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$T/sink.db" "$PORT" >"$T/sink.conf"
"$EXE" sync-config "$T/sink.conf" >"$T/consumer.out" 2>&1
python3 - "$T/consumer.out" <<'PY'
import json, sys
logs = [json.loads(line) for line in open(sys.argv[1]) if line.startswith("{")]
syncs = [e for e in logs if e.get("role") == "consumer" and e.get("operation") == "sync"]
if len(syncs) != 1:
    raise SystemExit("structured log failed: consumer sync log count")
entry = syncs[0]
if entry["status"] != "ok" or entry["dataset"] != "items":
    raise SystemExit("structured log failed: consumer status")
if entry["cursor"] != entry["watermark"] or entry["cursor"] < 2:
    raise SystemExit("structured log failed: consumer cursor")
if not entry["request_id"].startswith("cons-") or entry["latency_ms"] < 0:
    raise SystemExit("structured log failed: consumer id/latency")
print("consumer-log-ok")
PY

BAD_PORT=$(free_port)
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$T/bad-sink.db" "$BAD_PORT" >"$T/bad.conf"
set +e
"$EXE" sync-config "$T/bad.conf" >"$T/consumer-bad.out" 2>&1
set -e
python3 - "$T/consumer-bad.out" <<'PY'
import json, sys
logs = [json.loads(line) for line in open(sys.argv[1]) if line.startswith("{")]
errors = [e for e in logs if e.get("role") == "consumer" and e.get("status") == "error"]
if len(errors) != 1 or errors[0]["error"] != "manifest":
    raise SystemExit("structured log failed: consumer error log")
print("consumer-error-log-ok")
PY
stop_provider

echo "ok (structured logs)"
