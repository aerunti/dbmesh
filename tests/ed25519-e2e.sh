#!/usr/bin/env bash
# Ed25519 signatures for grants and outbox batches on the SQLite provider.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SRC2="$T/source2.db"
SINK="$T/sink.db"
CONF="$T/provider.conf"
CONF2="$T/provider2.conf"
O_CONF="$T/outbox.conf"
P_OUT="$T/provider.out"
P2_OUT="$T/provider2.out"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PORT2=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
PID2=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID2" ] && kill "$PID2" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  [ -n "$PID2" ] && wait "$PID2" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$SRC"
cp "$SRC" "$SRC2"

SEED1="9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
SEED2="4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb"
PUB1=$("$EXE" ed25519-pub "$SEED1")
PUB2=$("$EXE" ed25519-pub "$SEED2")
[ "$PUB1" = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a" ]
[ "$PUB2" = "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c" ]

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ngrant_ttl_seconds=3600\nsignature_scheme=ed25519\ngrant_public_key=%s\ngrant_private_key=%s\nrequire_event_signature=1\n' \
  "$SRC" "$PORT" "$PUB1" "$SEED1" >"$CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ngrant_ttl_seconds=3600\nsignature_scheme=ed25519\ngrant_public_key=%s\ngrant_private_key=%s\nrequire_event_signature=1\n' \
  "$SRC2" "$PORT2" "$PUB2" "$SEED2" >"$CONF2"

"$EXE" serve "$CONF" >"$P_OUT" 2>&1 &
PID=$!
"$EXE" serve "$CONF2" >"$P2_OUT" 2>&1 &
PID2=$!
for i in $(seq 1 50); do
  grep -q listening "$P_OUT" 2>/dev/null &&
  grep -q listening "$P2_OUT" 2>/dev/null && break
  sleep 0.1
done
grep -q listening "$P_OUT" || { cat "$P_OUT"; exit 1; }
grep -q listening "$P2_OUT" || { cat "$P2_OUT"; exit 1; }

GRANT=$("$EXE" grant-issue "$PORT" secret og-ed)
printf '%s\n' "$GRANT" | grep -q '^200 '
GRANT_BODY=${GRANT#* }
SIG=$(printf '%s' "$GRANT_BODY" | python3 -c 'import json,sys; print(json.load(sys.stdin)["signature"])')
[ "${#SIG}" = "128" ]

canonical() {
  python3 - "$1" "$2" "$3" "$4" <<'PY'
import sys
event_id, idem, typ, payload = sys.argv[1:5]
print(f"{len(event_id)}:{event_id}|{len(idem)}:{idem}|"
      f"{len(typ)}:{typ}|{len(payload)}:{payload}")
PY
}

offline_body() {
  local grant_json="$1" event_id="$2" signature="$3"
  printf '{"offline":true,"grant":%s,"events":[{"event_id":"%s","idempotency_key":"%s","type":"item.create","payload":"x","signature":"%s"}]}' \
    "$grant_json" "$event_id" "$event_id" "$signature"
}

EV1=$(canonical ed-1 ed-1 item.create x)
SIG1=$("$EXE" ed25519-sign "$SEED1" "$EV1")
OFFLINE=$(offline_body "$GRANT_BODY" ed-1 "$SIG1")
R=$("$EXE" outbox-post "$PORT" secret "$OFFLINE")
printf '%s\n' "$R" | grep -q '"status":"applied"'
[ "$("$EXE" inbox-count "$SRC")" = "1" ]

R=$("$EXE" outbox-post "$PORT" secret "$OFFLINE")
printf '%s\n' "$R" | grep -q '"status":"duplicate"'

BAD=$(offline_body "$GRANT_BODY" ed-2 deadbeef)
R=$("$EXE" outbox-post "$PORT" secret "$BAD")
printf '%s\n' "$R" | grep -q 'EVENT_SIGNATURE_INVALID'
[ "$("$EXE" inbox-count "$SRC")" = "1" ]

EV3=$(canonical ed-3 ed-3 item.create x)
SIG3=$("$EXE" ed25519-sign "$SEED2" "$EV3")
WRONG=$(offline_body "$GRANT_BODY" ed-3 "$SIG3")
R=$("$EXE" outbox-post "$PORT" secret "$WRONG")
printf '%s\n' "$R" | grep -q 'EVENT_SIGNATURE_INVALID'
[ "$("$EXE" inbox-count "$SRC")" = "1" ]

# The same token must fail against a provider configured with another key.
R=$("$EXE" outbox-post "$PORT2" secret "$OFFLINE")
printf '%s\n' "$R" | grep -q '^403 '
printf '%s\n' "$R" | grep -q 'GRANT_SIGNATURE_INVALID'

# A tampered grant field must fail even with a valid event signature.
BAD_GRANT=$(printf '%s' "$GRANT_BODY" | python3 -c 'import json,sys; d=json.load(sys.stdin); d["valid_until_ms"]=d["valid_until_ms"]+1000; print(json.dumps(d,separators=(",",":")))')
BAD_TOKEN=$(offline_body "$BAD_GRANT" ed-4 "$SIG1")
R=$("$EXE" outbox-post "$PORT" secret "$BAD_TOKEN")
printf '%s\n' "$R" | grep -q '^403 '
printf '%s\n' "$R" | grep -q 'GRANT_SIGNATURE_INVALID'

# The consumer signs its own outbox batches with the private key.
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ngrant_ttl_seconds=3600\nsignature_scheme=ed25519\ngrant_public_key=%s\ngrant_private_key=%s\nrequire_event_signature=1\n' \
  "$SINK" "$PORT" "$PUB1" "$SEED1" >"$O_CONF"
"$EXE" outbox-add "$SINK" ed-local >/dev/null
"$EXE" outbox-flush-config "$O_CONF" | grep -q 'outbox flush ok'
"$EXE" outbox-status "$SINK" | grep -q 'acked=1'
[ "$("$EXE" inbox-count "$SRC")" = "2" ]

echo ok
