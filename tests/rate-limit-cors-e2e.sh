#!/usr/bin/env bash
# Rate limiting and CORS for provider/registry endpoints.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
REG="$T/registry.db"
P_CONF="$T/provider.conf"
R_CONF="$T/registry.conf"
P_OUT="$T/provider.out"
R_OUT="$T/registry.out"
P_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
R_PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
P_PID=""
R_PID=""
cleanup() {
  [ -n "$P_PID" ] && kill "$P_PID" 2>/dev/null || true
  [ -n "$R_PID" ] && kill "$R_PID" 2>/dev/null || true
  [ -n "$P_PID" ] && wait "$P_PID" 2>/dev/null || true
  [ -n "$R_PID" ] && wait "$R_PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$SRC"

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nrate_limit_per_minute=3\nrate_limit_window_ms=60000\ncors_allow_origin=*\n' \
  "$SRC" "$P_PORT" >"$P_CONF"
printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nrate_limit_per_minute=2\nrate_limit_window_ms=60000\ncors_allow_origin=https://app.example\n' \
  "$REG" "$R_PORT" >"$R_CONF"

"$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
P_PID=$!
"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
R_PID=$!
for i in $(seq 1 50); do
  grep -q listening "$P_OUT" 2>/dev/null &&
  grep -q 'registry listening' "$R_OUT" 2>/dev/null && break
  sleep 0.1
done
grep -q listening "$P_OUT" || { cat "$P_OUT"; exit 1; }
grep -q 'registry listening' "$R_OUT" || { cat "$R_OUT"; exit 1; }

# Provider CORS actual response.
curl -sS -D "$T/h1" -o "$T/b1" -H 'Origin: https://app.example' \
  "http://127.0.0.1:$P_PORT/v1/health" >/dev/null
grep -qi '^Access-Control-Allow-Origin: \*' "$T/h1"
grep -qi '^Vary: Origin' "$T/h1"

# Provider preflight.
CODE=$(curl -sS -D "$T/h2" -o /dev/null -w '%{http_code}' -X OPTIONS \
  -H 'Origin: https://app.example' \
  -H 'Access-Control-Request-Method: POST' \
  "http://127.0.0.1:$P_PORT/v1/datasets/items/schema")
[ "$CODE" = "204" ]
grep -qi '^Access-Control-Allow-Methods: GET,POST,OPTIONS' "$T/h2"
grep -qi '^Access-Control-Allow-Headers: Authorization' "$T/h2"
grep -qi '^Access-Control-Max-Age: 600' "$T/h2"

# Provider rate limit: 3 allowed, fourth is 429.
for n in 1 2 3; do
  CODE=$(curl -sS -D "$T/ph$n" -o /dev/null -w '%{http_code}' \
    -H 'Authorization: Bearer secret' \
    "http://127.0.0.1:$P_PORT/v1/manifest")
  [ "$CODE" = "200" ]
done
REM=$(grep -i '^X-RateLimit-Remaining:' "$T/ph3" | tr -d '\r' | awk '{print $2}')
[ "$REM" = "0" ]
CODE=$(curl -sS -D "$T/ph4" -o "$T/pb4" -w '%{http_code}' \
  -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$P_PORT/v1/manifest")
[ "$CODE" = "429" ]
grep -q 'RATE_LIMITED' "$T/pb4"
grep -qi '^Retry-After:' "$T/ph4"
grep -qi '^X-RateLimit-Limit: 3' "$T/ph4"
grep -qi '^X-RateLimit-Remaining: 0' "$T/ph4"

# Registry CORS restricted origin.
curl -sS -D "$T/rh1" -o /dev/null -H 'Origin: https://app.example' \
  "http://127.0.0.1:$R_PORT/v1/registry/health" >/dev/null
grep -qi '^Access-Control-Allow-Origin: https://app.example' "$T/rh1"
curl -sS -D "$T/rh2" -o /dev/null -H 'Origin: https://other.example' \
  "http://127.0.0.1:$R_PORT/v1/registry/health" >/dev/null
if grep -qi '^Access-Control-Allow-Origin:' "$T/rh2"; then
  echo "registry echoed a disallowed origin"
  exit 1
fi
CODE=$(curl -sS -D "$T/rh3" -o /dev/null -w '%{http_code}' -X OPTIONS \
  -H 'Origin: https://app.example' \
  -H 'Access-Control-Request-Method: POST' \
  "http://127.0.0.1:$R_PORT/v1/registry/crawl")
[ "$CODE" = "204" ]
grep -qi '^Access-Control-Allow-Origin: https://app.example' "$T/rh3"

# Registry rate limit: 2 allowed, third is 429.
for n in 1 2; do
  CODE=$(curl -sS -o /dev/null -w '%{http_code}' \
    -H 'Authorization: Bearer regsecret' \
    "http://127.0.0.1:$R_PORT/v1/registry/providers")
  [ "$CODE" = "200" ]
done
CODE=$(curl -sS -D "$T/rh4" -o "$T/rb4" -w '%{http_code}' \
  -H 'Authorization: Bearer regsecret' \
  "http://127.0.0.1:$R_PORT/v1/registry/providers")
[ "$CODE" = "429" ]
grep -q 'RATE_LIMITED' "$T/rb4"
grep -qi '^X-RateLimit-Limit: 2' "$T/rh4"

echo ok
