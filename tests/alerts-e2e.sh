#!/usr/bin/env bash
# FR-43: configurable alerts for outbox, lag and feed expiry.
set -euo pipefail
SEEDC=${1:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
S_CONF="$T/sink.conf"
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
  local port="$1" extra="$2"
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nalert_outbox_pending=1\nalert_outbox_dead=1\nalert_outbox_needs_review=1\n%s\n' \
    "$SRC" "$port" "$extra" >"$T/provider.conf"
  "$EXE" serve "$T/provider.conf" >"$T/provider.out" 2>&1 &
  PID=$!
  for i in $(seq 1 50); do grep -q listening "$T/provider.out" 2>/dev/null && return 0; sleep 0.1; done
  cat "$T/provider.out"
  exit 1
}

stop_provider() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  PID=""
}

alerts_of() {
  "$EXE" status "$S_CONF" | python3 -c '
import json, sys
docs = [json.loads(line) for line in sys.stdin if line.startswith("{")]
docs = [d for d in docs if "alerts" in d]
print(",".join(a["name"] for a in docs[-1]["alerts"]))
'
}

PORT=$(free_port)
start_provider "$PORT" ""
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nalert_outbox_pending=1\nalert_outbox_dead=1\nalert_outbox_needs_review=1\nalert_lag=1\nalert_feed_expiry_seconds=1\n' \
  "$SINK" "$PORT" >"$S_CONF"

# before sync: no last_sync, provider watermark ahead -> feed expiry + lag
STATUS_OUT=$("$EXE" status "$S_CONF")
printf '%s\n' "$STATUS_OUT" | grep -q '"kind":"alert"'
printf '%s\n' "$STATUS_OUT" | grep -q '"alert":"feed_expiry"'
ALERTS=$(printf '%s\n' "$STATUS_OUT" | python3 -c '
import json, sys
docs = [json.loads(line) for line in sys.stdin if line.startswith("{")]
docs = [d for d in docs if "alerts" in d]
print(",".join(a["name"] for a in docs[-1]["alerts"]))
')
printf '%s\n' "$ALERTS" | grep -q 'feed_expiry'
printf '%s\n' "$ALERTS" | grep -q 'lag'

# after sync: all clear
"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
[ "$(alerts_of)" = "" ]

# outbox pending alert triggers and clears
"$EXE" outbox-add "$SINK" a1 >/dev/null
"$EXE" outbox-add "$SINK" a2 >/dev/null
printf '%s\n' "$(alerts_of)" | grep -q "outbox_pending"
"$EXE" outbox-flush "$PORT" "$SINK" secret >/dev/null
if alerts_of | grep -q 'outbox_pending'; then
  echo "pending alert did not clear"
  exit 1
fi

# dead alert (expired row) triggers, then clears when the row is removed
"$EXE" outbox-add-ttl "$SINK" d1 1200 >/dev/null
sleep 1.6
printf '%s\n' "$(alerts_of)" | grep -q "outbox_dead"
python3 - "$SINK" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("delete from dbmesh_outbox where status = 'dead'")
c.commit(); c.close()
PY
if alerts_of | grep -q 'outbox_dead'; then
  echo "dead alert did not clear"
  exit 1
fi

# provider metrics alerts for its own outbox
python3 - "$SRC" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create table if not exists dbmesh_outbox (event_id text primary key, status text)")
c.execute("insert into dbmesh_outbox values ('p1', 'pending')")
c.execute("insert into dbmesh_outbox values ('p2', 'pending')")
c.execute("insert into dbmesh_outbox values ('r1', 'needs_review')")
c.commit(); c.close()
PY
METRICS=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/metrics")
printf '%s\n' "$METRICS" | grep -q '"name":"outbox_pending","value":2,"threshold":1'
printf '%s\n' "$METRICS" | grep -q '"name":"outbox_needs_review","value":1,"threshold":1'
python3 - "$SRC" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("delete from dbmesh_outbox")
c.commit(); c.close()
PY
METRICS=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/metrics")
printf '%s\n' "$METRICS" | grep -q '"alerts":\[\]'
stop_provider

# needs_review alert triggers on provider rejection and clears on resolution
SIG_PORT=$(free_port)
start_provider "$SIG_PORT" "grant_secret=manifest-secret
require_event_signature=1"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nalert_outbox_pending=1\nalert_outbox_dead=1\nalert_outbox_needs_review=1\nalert_lag=1\nalert_feed_expiry_seconds=1\n' \
  "$SINK" "$SIG_PORT" >"$S_CONF"
"$EXE" outbox-add "$SINK" r2 >/dev/null
"$EXE" outbox-flush "$SIG_PORT" "$SINK" secret >/dev/null
printf '%s\n' "$(alerts_of)" | grep -q "outbox_needs_review"
python3 - "$SINK" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("update dbmesh_outbox set status = 'acked' where event_id = 'r2'")
c.commit(); c.close()
PY
if alerts_of | grep -q 'outbox_needs_review'; then
  echo "needs_review alert did not clear"
  exit 1
fi
stop_provider

echo "ok (alerts)"
