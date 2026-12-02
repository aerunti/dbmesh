#!/usr/bin/env bash
# FR-33: local record + outbox commit atomically, with duplicate replay and
# rollback on failure.
set -euo pipefail
SEEDC=${1:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SINK="$T/sink.db"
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

mkbody() {
  python3 -c 'import json,sys; print(json.dumps({"event_id":sys.argv[1],"type":sys.argv[2],"payload":sys.argv[3]}))' "$1" "$2" "$3"
}

lw() {
  local body="$1"
  set +e
  OUT=$("$EXE" local-write "$SINK" "$body" 2>&1)
  RC=$?
  set -e
}

rows() {
  "$EXE" dump "$SINK"
}

pending() {
  "$EXE" outbox-status "$SINK" | python3 -c 'import re,sys; t=sys.stdin.read(); print(int(re.search(r"pending=(\d+)", t).group(1)))'
}

# --------------------------------------------------------------- commit
BODY=$(mkbody e1 item.create '{"id":1,"name":"alpha","price":"10.00"}')
lw "$BODY"
[ "$RC" = "0" ]
printf '%s\n' "$OUT" | grep -q '"status":"applied"'
printf '%s\n' "$OUT" | grep -q '"version":1'
[ "$(rows)" = "1|alpha|10.00|1" ]
[ "$(pending)" = "1" ]

# -------------------------------------------------------------- replay
lw "$BODY"
[ "$RC" = "0" ]
printf '%s\n' "$OUT" | grep -q '"status":"duplicate"'
[ "$(rows)" = "1|alpha|10.00|1" ]
[ "$(pending)" = "1" ]

# same event id, different payload -> conflict, no change
BODY2=$(mkbody e1 item.create '{"id":1,"name":"beta","price":"20.00"}')
lw "$BODY2"
[ "$RC" = "1" ]
printf '%s\n' "$OUT" | grep -q 'EVENT_ID_CONFLICT'
[ "$(rows)" = "1|alpha|10.00|1" ]
[ "$(pending)" = "1" ]

# invalid payload -> rollback, no record or outbox row
BODY3=$(mkbody e9 item.create '{"id":9,"name":"missing-price"}')
lw "$BODY3"
[ "$RC" = "1" ]
printf '%s\n' "$OUT" | grep -q 'BAD_REQUEST'
[ "$(rows)" = "1|alpha|10.00|1" ]
[ "$(pending)" = "1" ]

# outbox failure after the local write -> the whole transaction rolls back
python3 - "$SINK" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("create trigger force_outbox_fail before insert on dbmesh_outbox begin select raise(abort, 'forced'); end")
c.commit(); c.close()
PY
BODY4=$(mkbody e2 item.create '{"id":2,"name":"two","price":"2.00"}')
lw "$BODY4"
[ "$RC" = "1" ]
printf '%s\n' "$OUT" | grep -q '"error":"OUTBOX"'
[ "$(rows)" = "1|alpha|10.00|1" ]
[ "$(pending)" = "1" ]
python3 - "$SINK" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("drop trigger force_outbox_fail")
c.commit(); c.close()
PY

# --------------------------------------------------------------- update
BODY5=$(mkbody e3 item.update '{"id":1,"name":"alpha2","price":"11.00"}')
lw "$BODY5"
[ "$RC" = "0" ]
printf '%s\n' "$OUT" | grep -q '"status":"applied"'
[ "$(rows)" = "1|alpha2|11.00|2" ]
[ "$(pending)" = "2" ]

# delete missing row -> rollback
BODY6=$(mkbody e6 item.delete '{"id":99}')
lw "$BODY6"
[ "$RC" = "1" ]
printf '%s\n' "$OUT" | grep -q 'NOT_FOUND'
[ "$(pending)" = "2" ]

# --------------------------------------------------------------- delete
BODY7=$(mkbody e4 item.delete '{"id":1}')
lw "$BODY7"
[ "$RC" = "0" ]
[ -z "$(rows)" ]
[ "$(pending)" = "3" ]

# ------------------------------------- replay after the event was flushed
"$EXE" seed "$SRC"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$PORT" >"$T/provider.conf"
"$EXE" serve "$T/provider.conf" >"$T/provider.out" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$T/provider.out" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$T/provider.out" || { cat "$T/provider.out"; exit 1; }
"$EXE" outbox-flush "$PORT" "$SINK" secret >/dev/null
[ "$("$EXE" inbox-count "$SRC")" = "3" ]
lw "$BODY"
[ "$RC" = "0" ]
printf '%s\n' "$OUT" | grep -q '"status":"duplicate"'
[ "$("$EXE" inbox-count "$SRC")" = "3" ]

echo "ok (local write)"
