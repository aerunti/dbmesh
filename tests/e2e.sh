#!/usr/bin/env bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
OUT="$T/provider.out"
ERR="$T/provider.err"
CONF="$T/provider.conf"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
cleanup() {
  if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi
  rm -rf "$T"
}
trap cleanup EXIT

sign_event() {
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import hashlib, hmac, sys
secret, event_id, idem, event_type, payload = sys.argv[1:6]
canonical = (f"{len(event_id)}:{event_id}|{len(idem)}:{idem}|"
             f"{len(event_type)}:{event_type}|{len(payload)}:{payload}")
print(hmac.new(secret.encode(), canonical.encode(), hashlib.sha256).hexdigest())
PY
}

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"

"$EXE" seed "$SRC"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ngrant_secret=test-grant-secret\n' "$SRC" "$PORT" >"$CONF"
"$EXE" serve "$CONF" >"$OUT" 2>"$ERR" &
PID=$!
for i in $(seq 1 50); do
  if grep -q listening "$OUT" 2>/dev/null; then break; fi
  if ! kill -0 "$PID" 2>/dev/null; then echo "provider exited"; cat "$OUT" "$ERR"; exit 1; fi
  sleep 0.1
done
grep -q listening "$OUT" || { echo "provider not listening"; cat "$OUT" "$ERR"; exit 1; }

"$EXE" sync "$PORT" "$SINK" secret
DUMP1=$("$EXE" dump "$SINK")
printf '%s\n' "$DUMP1" | grep -q '^1|alpha|10.00|1$'
printf '%s\n' "$DUMP1" | grep -q '^2|beta|20.00|2$'

"$EXE" mutate "$SRC"
"$EXE" sync "$PORT" "$SINK" secret
DUMP2=$("$EXE" dump "$SINK")
printf '%s\n' "$DUMP2" | grep -q '^2|beta-v2|22.00|3$'
printf '%s\n' "$DUMP2" | grep -q '^3|gamma|30.00|4$'
if printf '%s\n' "$DUMP2" | grep -q '^1|'; then echo "deleted row remained"; exit 1; fi

POST=$("$EXE" post "$PORT" secret abc)
printf '%s\n' "$POST" | grep -q '^200 '
BAD=$("$EXE" post "$PORT" wrong abc)
printf '%s\n' "$BAD" | grep -q '^401 '

"$EXE" outbox-add "$SINK" local-event-1 >/dev/null
[ "$("$EXE" outbox-pending "$SINK")" = "1" ]
"$EXE" outbox-flush "$PORT" "$SINK" secret >/dev/null
[ "$("$EXE" outbox-pending "$SINK")" = "0" ]
[ "$("$EXE" inbox-count "$SRC")" = "1" ]

OP_BODY='{"operation_id":"op-1","type":"item.create","payload":{"id":9,"name":"omega","price":"90.00"}}'
OP=$("$EXE" operate "$PORT" secret "$OP_BODY")
printf '%s\n' "$OP" | grep -q '^200 '
printf '%s\n' "$OP" | grep -q '"status":"confirmed"'
OP_DUP=$("$EXE" operate "$PORT" secret "$OP_BODY")
printf '%s\n' "$OP_DUP" | grep -q '"status":"duplicate"'
OP_CONFLICT=$("$EXE" operate "$PORT" secret '{"operation_id":"op-1","type":"item.delete","payload":{"id":9}}')
printf '%s\n' "$OP_CONFLICT" | grep -q '^409 '

"$EXE" sync "$PORT" "$SINK" secret >/dev/null
DUMP_OP=$("$EXE" dump "$SINK")
printf '%s\n' "$DUMP_OP" | grep -q '^9|omega|90.00|6$'

GRANT=$("$EXE" grant-issue "$PORT" secret og-1)
printf '%s\n' "$GRANT" | grep -q '^200 '
printf '%s\n' "$GRANT" | grep -Eq '"signature":"[0-9a-f]+"'
GRANT_BODY=${GRANT#* }
OFF_SIG=$(sign_event test-grant-secret off-1 off-1 item.create x)
OFFLINE_BODY="{\"offline\":true,\"grant\":$GRANT_BODY,\"events\":[{\"event_id\":\"off-1\",\"idempotency_key\":\"off-1\",\"type\":\"item.create\",\"payload\":\"x\",\"signature\":\"$OFF_SIG\"}]}"
OFFLINE=$("$EXE" outbox-post "$PORT" secret "$OFFLINE_BODY")
printf '%s\n' "$OFFLINE" | grep -q '"status":"applied"'
TAMPERED_BODY="{\"offline\":true,\"grant\":$GRANT_BODY,\"events\":[{\"event_id\":\"off-2\",\"idempotency_key\":\"off-2\",\"type\":\"item.create\",\"payload\":\"x\",\"signature\":\"deadbeef\"}]}"
TAMPERED=$("$EXE" outbox-post "$PORT" secret "$TAMPERED_BODY")
printf '%s\n' "$TAMPERED" | grep -q '"status":"rejected"'
printf '%s\n' "$TAMPERED" | grep -q 'EVENT_SIGNATURE_INVALID'
MISSING_BODY="{\"offline\":true,\"grant\":$GRANT_BODY,\"events\":[{\"event_id\":\"off-3\",\"idempotency_key\":\"off-3\",\"type\":\"item.create\",\"payload\":\"x\"}]}"
MISSING=$("$EXE" outbox-post "$PORT" secret "$MISSING_BODY")
printf '%s\n' "$MISSING" | grep -q 'EVENT_SIGNATURE_REQUIRED'
[ "$("$EXE" inbox-count "$SRC")" = "2" ]
BAD_GRANT=$(printf '%s' "$GRANT_BODY" | sed 's/og-1/og-missing/')
BAD_OFFLINE_BODY="{\"offline\":true,\"grant\":$BAD_GRANT,\"events\":[{\"event_id\":\"off-2\",\"idempotency_key\":\"off-2\",\"type\":\"item.create\",\"payload\":\"x\"}]}"
BAD_OFFLINE=$("$EXE" outbox-post "$PORT" secret "$BAD_OFFLINE_BODY")
printf '%s\n' "$BAD_OFFLINE" | grep -q '^403 '
printf '%s\n' "$BAD_OFFLINE" | grep -q 'GRANT_SIGNATURE_INVALID'

echo ok
