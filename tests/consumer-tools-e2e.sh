#!/usr/bin/env bash
# FR-42: consumer status, verify and compact on a SQLite sink.
set -euo pipefail
SEEDC=${1:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
P_CONF="$T/provider.conf"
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

PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$PORT" >"$P_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SINK" "$PORT" >"$S_CONF"

"$EXE" serve "$P_CONF" >"$T/provider.out" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$T/provider.out" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$T/provider.out" || { cat "$T/provider.out"; exit 1; }

jget() {
  "$EXE" status "$S_CONF" | python3 -c '
import json, sys
value = [json.loads(line) for line in sys.stdin if line.startswith("{")]
value = [d for d in value if "alerts" in d][-1]
for part in sys.argv[1].split("."):
    value = value[part]
print(value)
' "$1"
}

run_verify() {
  set +e
  V=$("$EXE" verify "$S_CONF" 2>&1)
  RC=$?
  set -e
}

# ------------------------------------------------------------ before sync
[ "$(jget cursor)" = "0" ]
[ "$(jget provider_watermark)" = "2" ]
[ "$(jget lag)" = "2" ]
[ "$(jget rows)" = "0" ]

run_verify
[ "$RC" = "1" ]
printf '%s\n' "$V" | grep -q '"ok":false'
printf '%s\n' "$V" | grep -q 'missing sync state'

# ------------------------------------------------------------------ sync
"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
[ "$(jget cursor)" = "2" ]
[ "$(jget watermark)" = "2" ]
[ "$(jget lag)" = "0" ]
[ "$(jget rows)" = "2" ]
run_verify
[ "$RC" = "0" ]
printf '%s\n' "$V" | grep -q '"ok":true'

# --------------------------------------------------------------- provider ahead
"$EXE" mutate "$SRC"
[ "$(jget provider_watermark)" = "5" ]
[ "$(jget cursor)" = "2" ]
[ "$(jget lag)" = "3" ]
run_verify
[ "$RC" = "0" ]
[ "$(jget rows)" = "2" ]

"$EXE" sync-config "$S_CONF" | grep -q 'sync ok'
[ "$(jget cursor)" = "5" ]
[ "$(jget lag)" = "0" ]
[ "$(jget rows)" = "2" ]

# ------------------------------------------------------------------ outbox
"$EXE" outbox-add "$SINK" e1 >/dev/null
"$EXE" outbox-add "$SINK" e2 >/dev/null
[ "$(jget outbox.pending)" = "2" ]
"$EXE" outbox-flush "$PORT" "$SINK" secret >/dev/null
[ "$(jget outbox.acked)" = "2" ]
[ "$(jget outbox.pending)" = "0" ]

COMPACT=$("$EXE" compact "$S_CONF")
printf '%s\n' "$COMPACT" | grep -q 'compacted 2 acked outbox rows'
[ "$(jget outbox.acked)" = "0" ]
run_verify
[ "$RC" = "0" ]

# ------------------------------------------------- corrupt cursor is detected
python3 - "$SINK" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("update dbmesh_sync_state set cursor_pos = watermark_pos + 10 where dataset = 'items'")
c.commit(); c.close()
PY
run_verify
[ "$RC" = "1" ]
printf '%s\n' "$V" | grep -q 'cursor is ahead of watermark'

# --------------------------------------------- missing sink column detected
BAD="$T/bad.db"
python3 - "$BAD" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create table items_sync (id bigint primary key, name text)")
c.execute("create table dbmesh_sync_state (dataset varchar(128) primary key, cursor_pos bigint, watermark_pos bigint, schema_version integer default 0)")
c.execute("insert into dbmesh_sync_state values ('items', 2, 2, 1)")
c.commit(); c.close()
PY
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$BAD" "$PORT" >"$T/bad.conf"
set +e
V=$("$EXE" verify "$T/bad.conf" 2>&1)
RC=$?
set -e
[ "$RC" = "1" ]
printf '%s\n' "$V" | grep -q 'missing sink column: price'
printf '%s\n' "$V" | grep -q 'missing sink column: version'

echo "ok (consumer tools)"
