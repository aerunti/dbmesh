#!/usr/bin/env bash
# Continuous sync daemon: repeated snapshot/feed cycles pick up later changes.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
P_CONF="$T/provider.conf"
S_CONF="$T/sink.conf"
P_OUT="$T/provider.out"
D_OUT="$T/daemon.out"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
DPID=""
cleanup() {
  [ -n "$DPID" ] && kill "$DPID" 2>/dev/null || true
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$DPID" ] && wait "$DPID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$SRC"

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$PORT" >"$P_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nsync_interval_ms=400\nsync_max_cycles=8\n' \
  "$SINK" "$PORT" >"$S_CONF"

"$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$P_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$P_OUT" || { cat "$P_OUT"; exit 1; }

"$EXE" sync-daemon "$S_CONF" >"$D_OUT" 2>&1 &
DPID=$!
sleep 1
"$EXE" mutate "$SRC"
wait "$DPID"
DPID=""

grep -q 'daemon stopped after 8 cycles' "$D_OUT"
CYCLES=$(grep -c 'daemon cycle [0-9]* ok' "$D_OUT")
[ "$CYCLES" -ge 5 ]
DUMP=$("$EXE" dump-config "$S_CONF")
printf '%s\n' "$DUMP" | grep -q '^2|beta-v2|22.00|3$'
printf '%s\n' "$DUMP" | grep -q '^3|gamma|30.00|4$'
if printf '%s\n' "$DUMP" | grep -q '^1|'; then
  echo "daemon did not apply the delete"
  exit 1
fi

echo ok
