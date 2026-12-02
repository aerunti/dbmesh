#!/usr/bin/env bash
# FR-07: API key or OIDC JWT (HS256, RS256 PEM and RS256 JWKS).
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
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
DROP TABLE IF EXISTS dbmesh_operations;
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_grants;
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
DROP TABLE IF EXISTS dbmesh_operations;
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_grants;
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
    echo "usage: oidc-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

openssl genrsa -out "$T/key1.pem" 2048 >/dev/null 2>&1
openssl genrsa -out "$T/key2.pem" 2048 >/dev/null 2>&1
openssl rsa -in "$T/key1.pem" -pubout -out "$T/pub1.pem" >/dev/null 2>&1

cat >"$T/jwks.py" <<'PY'
import base64, json, pathlib, subprocess, sys
mode, key, iss, aud, exp, iat = sys.argv[1:7]
def b64(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()
header = b64(json.dumps({"alg": "HS256" if mode == "hs" else "RS256",
                         "typ": "JWT"}).encode())
payload = b64(json.dumps({"iss": iss, "aud": json.loads(aud),
                          "sub": "device-1", "exp": int(exp),
                          "iat": int(iat)}).encode())
signing = f"{header}.{payload}".encode()
if mode == "hs":
    import hashlib, hmac
    sig = hmac.new(key.encode(), signing, hashlib.sha256).digest()
else:
    path = pathlib.Path(key + ".sig")
    subprocess.run(["openssl", "dgst", "-sha256", "-sign", key,
                    "-out", str(path)], input=signing, check=True)
    sig = path.read_bytes()
print(f"{header}.{payload}." + b64(sig))
PY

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
python3 "$T/jwkskey.py" "$T/key2.pem" "$T/jwks2.json"

NOW=$(date +%s)
make_jwt() {
  local mode="$1" key="$2" iss="$3" aud="$4" exp="$5"
  python3 "$T/jwks.py" "$mode" "$key" "$iss" "$aud" "$exp" "$NOW"
}

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

start_provider() {
  local port="$1" extra="$2"
  printf '%s\nport=%s\ntoken=secret\n%s\n' "$SOURCE_KEYS" "$port" "$extra" >"$T/p.conf"
  "$EXE" serve "$T/p.conf" >"$T/p.out" 2>&1 &
  PID=$!
  for i in $(seq 1 50); do grep -q listening "$T/p.out" 2>/dev/null && return 0; sleep 0.1; done
  cat "$T/p.out"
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

# --------------------------------------------------------------- HS256
PORT=$(free_port)
start_provider "$PORT" "oidc_issuer=https://issuer.test
oidc_audience=dbmesh
oidc_hmac_secret=oidc-secret"

[ "$(snapshot_status "$PORT")" = "401" ]
[ "$(snapshot_status "$PORT" -H 'Authorization: Bearer secret')" = "200" ]
HS_GOOD=$(make_jwt hs oidc-secret https://issuer.test '"dbmesh"' $((NOW + 600)))
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $HS_GOOD")" = "200" ]
HS_ARRAY=$(make_jwt hs oidc-secret https://issuer.test '["other","dbmesh"]' $((NOW + 600)))
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $HS_ARRAY")" = "200" ]
HS_EXPIRED=$(make_jwt hs oidc-secret https://issuer.test '"dbmesh"' $((NOW - 120)))
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $HS_EXPIRED")" = "401" ]
HS_WRONG_ISS=$(make_jwt hs oidc-secret https://evil.test '"dbmesh"' $((NOW + 600)))
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $HS_WRONG_ISS")" = "401" ]
HS_WRONG_AUD=$(make_jwt hs oidc-secret https://issuer.test '"other"' $((NOW + 600)))
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $HS_WRONG_AUD")" = "401" ]
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer ${HS_GOOD}A")" = "401" ]

OP_ID="oidc-op-$PROVIDER-$(date +%s)"
OP=$(curl -sS -H "Authorization: Bearer $HS_GOOD" -H 'Content-Type: application/json' \
  --data-binary "{\"operation_id\":\"$OP_ID\",\"type\":\"item.create\",\"payload\":{\"id\":7,\"name\":\"oidc\",\"price\":\"70.00\"}}" \
  "http://127.0.0.1:$PORT/v1/operations")
printf '%s\n' "$OP" | grep -q '"status":"confirmed"'
stop_provider

# --------------------------------------------------------------- RS256 PEM
PORT=$(free_port)
start_provider "$PORT" "oidc_issuer=https://issuer.test
oidc_audience=dbmesh
oidc_public_key_file=$T/pub1.pem"

RS_GOOD=$(make_jwt rs "$T/key1.pem" https://issuer.test '"dbmesh"' $((NOW + 600)))
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $RS_GOOD")" = "200" ]
RS_WRONG_KEY=$(make_jwt rs "$T/key2.pem" https://issuer.test '"dbmesh"' $((NOW + 600)))
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $RS_WRONG_KEY")" = "401" ]
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $HS_GOOD")" = "401" ]
stop_provider

# --------------------------------------------------------------- RS256 JWKS
PORT=$(free_port)
start_provider "$PORT" "oidc_issuer=https://issuer.test
oidc_audience=dbmesh
oidc_jwks_file=$T/jwks.json"

[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $RS_GOOD")" = "200" ]
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $RS_WRONG_KEY")" = "401" ]
[ "$(snapshot_status "$PORT")" = "401" ]
stop_provider

# ----------------------------------------------- API key only (no OIDC)
PORT=$(free_port)
start_provider "$PORT" ""
[ "$(snapshot_status "$PORT")" = "401" ]
[ "$(snapshot_status "$PORT" -H 'Authorization: Bearer secret')" = "200" ]
[ "$(snapshot_status "$PORT" -H "Authorization: Bearer $HS_GOOD")" = "401" ]
stop_provider

echo "ok ($PROVIDER oidc)"
