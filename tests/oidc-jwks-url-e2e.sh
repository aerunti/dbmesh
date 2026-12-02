#!/usr/bin/env bash
# Remote JWKS URL: fetch at startup, accept the matching RS256 key and reject
# wrong keys or unavailable URLs.
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
PID=""
JPID=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$JPID" ] && kill "$JPID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  [ -n "$JPID" ] && wait "$JPID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"

case "$PROVIDER" in
  sqlite)
    "$EXE" seed "$SRC"
    SOURCE_KEYS="kind=sqlite
sqlite=$SRC"
    ;;
  postgres)
    export PGPASSWORD=seed
    psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS items CASCADE;
DROP TABLE IF EXISTS items_change_log CASCADE;
DROP FUNCTION IF EXISTS dbmesh_items_cdc() CASCADE;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INTEGER);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL
    SOURCE_KEYS="kind=postgres
host=127.0.0.1
dbport=5432
user=seed
password=seed
database=seed"
    ;;
  mysql)
    podman start seed-mysql >/dev/null 2>&1 || true
    podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
DROP TRIGGER IF EXISTS items_cdc_insert;
DROP TRIGGER IF EXISTS items_cdc_update;
DROP TRIGGER IF EXISTS items_cdc_delete;
DROP TABLE IF EXISTS items_change_log;
DROP TABLE IF EXISTS items;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INT);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL
    SOURCE_KEYS="kind=mysql
host=127.0.0.1
dbport=3307
user=seed
password=seed
database=seed"
    ;;
  *)
    echo "usage: oidc-jwks-url-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

openssl genrsa -out "$T/key1.pem" 2048 >/dev/null 2>&1
openssl genrsa -out "$T/key2.pem" 2048 >/dev/null 2>&1

cat >"$T/jwkskey.py" <<'PY'
import base64, json, pathlib, subprocess, sys
key, out = sys.argv[1], sys.argv[2]
mod_hex = subprocess.check_output(["openssl", "rsa", "-in", key,
                                   "-modulus", "-noout"], text=True)
mod = bytes.fromhex(mod_hex.strip().split("=")[1])
def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()
jwks = {"keys": [{"kty": "RSA", "kid": "k1", "alg": "RS256",
                  "n": b64(mod), "e": b64(bytes.fromhex("010001"))}]}
pathlib.Path(out).write_text(json.dumps(jwks))
PY
python3 "$T/jwkskey.py" "$T/key1.pem" "$T/jwks.json"

cat >"$T/mkjwt.py" <<'PY'
import base64, json, pathlib, subprocess, sys
key, iss, aud, exp = sys.argv[1:5]
def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()
header = b64(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
payload = b64(json.dumps({"iss": iss, "aud": aud, "sub": "device-1",
                          "exp": int(exp), "iat": 1700000000}).encode())
signing = f"{header}.{payload}".encode()
sig_path = pathlib.Path(key + ".sig")
subprocess.run(["openssl", "dgst", "-sha256", "-sign", key,
                "-out", str(sig_path)], input=signing, check=True)
print(f"{header}.{payload}." + b64(sig_path.read_bytes()))
PY

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

start_provider() {
  local port="$1" extra="$2" log="$3"
  printf '%s\nport=%s\ntoken=secret\noidc_issuer=https://issuer.test\noidc_audience=dbmesh\n%s\n' \
    "$SOURCE_KEYS" "$port" "$extra" >"$T/provider.conf"
  "$EXE" serve "$T/provider.conf" >"$log" 2>&1 &
  PID=$!
  for i in $(seq 1 50); do grep -q listening "$log" 2>/dev/null && return 0; sleep 0.1; done
  cat "$log"
  exit 1
}

stop_provider() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  PID=""
}

snapshot_status() {
  local port="$1"
  shift
  curl -sS -o "$T/body" -w '%{http_code}' "$@" \
    "http://127.0.0.1:$port/v1/datasets/items/snapshot?page=1&limit=10"
}

NOW=$(date +%s)
TOKEN1=$(python3 "$T/mkjwt.py" "$T/key1.pem" https://issuer.test dbmesh $((NOW + 600)))
TOKEN2=$(python3 "$T/mkjwt.py" "$T/key2.pem" https://issuer.test dbmesh $((NOW + 600)))

# ---------------------------------------------------------- valid remote key
JPORT=$(free_port)
python3 -m http.server "$JPORT" --bind 127.0.0.1 --directory "$T" \
  >"$T/http.out" 2>&1 &
JPID=$!
for i in $(seq 1 50); do
  curl -sS -o /dev/null "http://127.0.0.1:$JPORT/jwks.json" && break
  sleep 0.1
done

PORT=$(free_port)
start_provider "$PORT" "oidc_jwks_url=http://127.0.0.1:$JPORT/jwks.json" "$T/provider.log"
grep -q 'fetched JWKS' "$T/provider.log"
[ "$(snapshot_status "$PORT")" = "401" ]
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $TOKEN1")" = "200" ]
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $TOKEN2")" = "401" ]
[ "$(snapshot_status "$PORT" -H 'Authorization: Bearer secret')" = "200" ]
stop_provider

# ------------------------------------------------------------ unavailable URL
DEAD_PORT=$(free_port)
PORT=$(free_port)
start_provider "$PORT" "oidc_jwks_url=http://127.0.0.1:$DEAD_PORT/jwks.json" "$T/provider-dead.log"
grep -q 'JWKS fetch failed' "$T/provider-dead.log"
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $TOKEN1")" = "401" ]
[ "$(snapshot_status "$PORT" -H 'Authorization: Bearer secret')" = "200" ]
stop_provider

# ------------------------------------------------------------------- 404 URL
PORT=$(free_port)
start_provider "$PORT" "oidc_jwks_url=http://127.0.0.1:$JPORT/missing.json" "$T/provider-404.log"
grep -q 'JWKS fetch failed' "$T/provider-404.log"
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $TOKEN1")" = "401" ]
[ "$(snapshot_status "$PORT" -H 'Authorization: Bearer secret')" = "200" ]
stop_provider

echo "ok ($PROVIDER jwks-url)"
