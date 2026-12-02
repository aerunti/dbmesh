#!/usr/bin/env bash
# FR-37: offline_pending, syncing, confirmed, rejected and expired outbox states.
set -euo pipefail
SEEDC=${1:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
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
  printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n%s\n' \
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

PORT=$(free_port)
start_provider "$PORT" ""

S1="$T/sink1.db"
"$EXE" outbox-add "$S1" e1 >/dev/null

check_status() {
  local sink="$1" pattern="$2"
  "$EXE" outbox-status "$sink" | grep -q "$pattern"
}

check_status "$S1" 'offline_pending=1'
check_status "$S1" 'syncing=0 confirmed=0 rejected=0 expired=0'

"$EXE" outbox-claim "$S1" 200 | grep -q '^1$'
check_status "$S1" 'syncing=1'
sleep 0.4
"$EXE" outbox-flush "$PORT" "$S1" secret | grep -q 'outbox flush ok'
check_status "$S1" 'confirmed=1'
check_status "$S1" 'offline_pending=0 syncing=0'
check_status "$S1" 'rejected=0 expired=0'

"$EXE" outbox-add-ttl "$S1" e2 600000 >/dev/null
check_status "$S1" 'offline_pending=1'
check_status "$S1" 'confirmed=1 rejected=0 expired=0'

# ------------------------------------------------------------- rejected
S2="$T/sink2.db"
STOP_PORT=$(free_port)
stop_provider
start_provider "$STOP_PORT" "grant_secret=manifest-secret
require_event_signature=1"
"$EXE" outbox-add "$S2" r1 >/dev/null
"$EXE" outbox-flush "$STOP_PORT" "$S2" secret >/dev/null
check_status "$S2" 'needs_review=1'
check_status "$S2" 'rejected=0'
check_status "$S2" 'confirmed=0'
check_status "$S2" 'expired=0'
check_status "$S2" 'offline_pending=0 syncing=0'
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$S2" "$STOP_PORT" >"$T/sink2.conf"
"$EXE" status "$T/sink2.conf" | grep -q '"needs_review":1'
"$EXE" outbox-show "$S2" | grep -q 'r1|needs_review|'
"$EXE" compact "$T/sink2.conf" | grep -q 'compacted 0 acked outbox rows'
check_status "$S2" 'needs_review=1'
stop_provider

# ------------------------------------------------------------- expired
PORT=$(free_port)
start_provider "$PORT" ""
S3="$T/sink3.db"
INBOX_BEFORE=$("$EXE" inbox-count "$SRC")
"$EXE" outbox-add-ttl "$S3" x1 1200 >/dev/null
check_status "$S3" 'offline_pending=1'
sleep 1.5
check_status "$S3" 'expired=1'
check_status "$S3" 'offline_pending=0 syncing=0'
"$EXE" outbox-flush "$PORT" "$S3" secret | grep -q 'outbox empty'
[ "$("$EXE" inbox-count "$SRC")" = "$INBOX_BEFORE" ]
stop_provider

echo "ok (offline statuses)"
