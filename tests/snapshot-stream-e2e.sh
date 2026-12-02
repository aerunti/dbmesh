#!/usr/bin/env bash
# Non-materialized snapshot pages: rows are streamed while a streaming SHA-256
# folds the body, then the checksum is appended. Verifies the checksum the
# consumer relies on and that the consumer accepts the page.
set -euo pipefail
SEEDC=${1:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
BIG_SRC="$T/big.db"
SINK="$T/sink.db"
P_CONF="$T/provider.conf"
S_CONF="$T/sink.conf"
BP_CONF="$T/big-provider.conf"
BS_CONF="$T/big-sink.conf"
PID=""
BPID=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$BPID" ] && kill "$BPID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  [ -n "$BPID" ] && wait "$BPID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

verify_checksum() {
  python3 - "$1" <<'PY'
import hashlib, sys
data = open(sys.argv[1], "rb").read()
marker = b',"checksum":"'
at = data.rfind(marker)
if at < 0:
    raise SystemExit("missing checksum field")
unsigned = data[:at] + b'}'
digest = hashlib.sha256(unsigned).hexdigest()
claimed = data[at + len(marker):].split(b'"', 1)[0].decode()
if digest != claimed:
    raise SystemExit("checksum mismatch: %s != %s" % (digest, claimed))
print("checksum-ok")
PY
}

body_size() {
  python3 -c 'import os, sys; print(os.path.getsize(sys.argv[1]))' "$1"
}

# --------------------------------------------------------------- small page
"$EXE" seed "$SRC"
PORT=$(free_port)
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$PORT" >"$P_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SINK" "$PORT" >"$S_CONF"
"$EXE" serve "$P_CONF" >"$T/provider.out" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$T/provider.out" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$T/provider.out" || { cat "$T/provider.out"; exit 1; }

curl -sS -D "$T/headers" -o "$T/small.json" -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/datasets/items/snapshot?page=1&limit=10"
grep -qi 'transfer-encoding: chunked' "$T/headers"
[ "$(verify_checksum "$T/small.json")" = "checksum-ok" ]
python3 - "$T/small.json" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
assert doc["columns"] == ["id", "name", "price", "version"], doc["columns"]
assert doc["row_count"] == 2, doc["row_count"]
assert doc["rows"] == [[1, "alpha", "10.00", 1], [2, "beta", "20.00", 2]], doc["rows"]
assert len(doc["checksum"]) == 64, doc["checksum"]
print("small-page-ok")
PY

"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
[ "$("$EXE" dump "$SINK")" = "$(printf '1|alpha|10.00|1\n2|beta|20.00|2')" ]
"$EXE" mutate "$SRC"
"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
DUMP=$("$EXE" dump "$SINK")
printf '%s\n' "$DUMP" | grep -q '^2|beta-v2|22.00|3$'
printf '%s\n' "$DUMP" | grep -q '^3|gamma|30.00|4$'
stop() { [ -n "$PID" ] && kill "$PID" 2>/dev/null || true; [ -n "$PID" ] && wait "$PID" 2>/dev/null || true; PID=""; }
stop

# ---------------------------------------------------- large streamed page
"$EXE" seed-large "$BIG_SRC"
BPORT=$(free_port)
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\npage_max_bytes=16777216\n' "$BIG_SRC" "$BPORT" >"$BP_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nresponse_max_bytes=33554432\n' "$T/big-sink.db" "$BPORT" >"$BS_CONF"
"$EXE" serve "$BP_CONF" >"$T/big.out" 2>&1 &
BPID=$!
for i in $(seq 1 50); do grep -q listening "$T/big.out" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$T/big.out" || { cat "$T/big.out"; exit 1; }

curl -sS -o "$T/big.json" -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$BPORT/v1/datasets/items/snapshot?page=1&limit=100"
[ "$(body_size "$T/big.json")" -gt 10000000 ]
[ "$(verify_checksum "$T/big.json")" = "checksum-ok" ]
"$EXE" sync-config "$BS_CONF" | grep -q 'sync ok'
[ "$("$EXE" count "$T/big-sink.db")" = "100|12000000" ]

echo "ok (snapshot stream)"
