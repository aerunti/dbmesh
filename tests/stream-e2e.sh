#!/usr/bin/env bash
# Authenticated snapshot page above 10 MiB, streamed as HTTP/1.1 chunked, plus
# the per-route page_max_bytes refusal.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
SMALL_SINK="$T/small-sink.db"
P_CONF="$T/provider.conf"
S_CONF="$T/sink.conf"
SP_CONF="$T/small-provider.conf"
SS_CONF="$T/small-sink.conf"
P_OUT="$T/provider.out"
SP_OUT="$T/small.out"
PORT=18642
SMALL_PORT=18643
P1=""
P2=""
cleanup() {
  if [ -n "$P1" ]; then kill "$P1" 2>/dev/null || true; wait "$P1" 2>/dev/null || true; fi
  if [ -n "$P2" ]; then kill "$P2" 2>/dev/null || true; wait "$P2" 2>/dev/null || true; fi
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed-large "$SRC"

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\npage_max_bytes=16777216\n' "$SRC" "$PORT" >"$P_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nresponse_max_bytes=33554432\n' "$SINK" "$PORT" >"$S_CONF"
"$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
P1=$!
for i in $(seq 1 50); do grep -q listening "$P_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$P_OUT" || { cat "$P_OUT"; exit 1; }

"$EXE" sync-config "$S_CONF" >/dev/null
COUNT=$("$EXE" count "$SINK")
[ "$COUNT" = "100|12000000" ] || { echo "large count: $COUNT"; exit 1; }

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\npage_max_bytes=1048576\n' "$SRC" "$SMALL_PORT" >"$SP_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nresponse_max_bytes=33554432\n' "$SMALL_SINK" "$SMALL_PORT" >"$SS_CONF"
"$EXE" serve "$SP_CONF" >"$SP_OUT" 2>&1 &
P2=$!
for i in $(seq 1 50); do grep -q listening "$SP_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$SP_OUT" || { cat "$SP_OUT"; exit 1; }

REFUSED=$("$EXE" sync-config "$SS_CONF" 2>&1 || true)
printf '%s\n' "$REFUSED" | grep -q 'PAGE_TOO_LARGE' || {
  echo "route limit was not enforced: $REFUSED"
  exit 1
}

echo ok
