#!/usr/bin/env bash
# mTLS for provider/registry endpoints: TLS terminator verifies client certs.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
PROXY="$T/tls_proxy"
CLIENT="$T/mtls_client"
SRC="$T/source.db"
REG="$T/registry.db"
P_CONF="$T/provider.conf"
R_CONF="$T/registry.conf"
PP_CONF="$T/provider-proxy.conf"
RP_CONF="$T/registry-proxy.conf"
P_OUT="$T/provider.out"
R_OUT="$T/registry.out"
PP_OUT="$T/provider-proxy.out"
RP_OUT="$T/registry-proxy.out"
P_PID=""
R_PID=""
PP_PID=""
RP_PID=""
cleanup() {
  for pid in "$P_PID" "$R_PID" "$PP_PID" "$RP_PID"; do
    if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; fi
  done
  for pid in "$P_PID" "$R_PID" "$PP_PID" "$RP_PID"; do
    if [ -n "$pid" ]; then wait "$pid" 2>/dev/null || true; fi
  done
  if [ "${KEEP_MTLS_TMP:-0}" = 1 ]; then
    echo "mtls: preserved $T"
  else
    rm -rf "$T"
  fi
}
trap cleanup EXIT

free_port() {
  python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()'
}

# CA and server certificate.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/ca.key" \
  -out "$T/ca.pem" -days 2 -subj "/CN=DBMesh mTLS CA" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$T/server.key" \
  -out "$T/server.csr" -subj "/CN=localhost" >/dev/null 2>&1
cat >"$T/server.ext" <<'EOF'
subjectAltName=DNS:localhost,IP:127.0.0.1
extendedKeyUsage=serverAuth
keyUsage=digitalSignature,keyEncipherment
EOF
openssl x509 -req -in "$T/server.csr" -CA "$T/ca.pem" -CAkey "$T/ca.key" \
  -CAcreateserial -out "$T/server.pem" -days 2 \
  -extfile "$T/server.ext" >/dev/null 2>&1

# Trusted client certificate.
openssl req -newkey rsa:2048 -nodes -keyout "$T/client.key" \
  -out "$T/client.csr" -subj "/CN=dbmesh-client" >/dev/null 2>&1
cat >"$T/client.ext" <<'EOF'
extendedKeyUsage=clientAuth
keyUsage=digitalSignature
EOF
openssl x509 -req -in "$T/client.csr" -CA "$T/ca.pem" -CAkey "$T/ca.key" \
  -CAcreateserial -out "$T/client.pem" -days 2 \
  -extfile "$T/client.ext" >/dev/null 2>&1

# Untrusted client certificate.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/other-ca.key" \
  -out "$T/other-ca.pem" -days 2 -subj "/CN=Other mTLS CA" \
  -addext "basicConstraints=critical,CA:TRUE" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" >/dev/null 2>&1
openssl req -newkey rsa:2048 -nodes -keyout "$T/other-client.key" \
  -out "$T/other-client.csr" -subj "/CN=other-client" >/dev/null 2>&1
openssl x509 -req -in "$T/other-client.csr" -CA "$T/other-ca.pem" \
  -CAkey "$T/other-ca.key" -CAcreateserial -out "$T/other-client.pem" \
  -days 2 -extfile "$T/client.ext" >/dev/null 2>&1

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
"$SEEDC" tls_proxy.sd "$PROXY"
"$SEEDC" ../tests/mtls_client.sd "$CLIENT"
chmod +x "$EXE" "$PROXY" "$CLIENT"
"$EXE" seed "$SRC"

P_PORT=$(free_port)
PP_PORT=$(free_port)
R_PORT=$(free_port)
RP_PORT=$(free_port)

printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$P_PORT" >"$P_CONF"
printf 'listen_port=%s\nbackend_port=%s\nbackend_host=127.0.0.1\ntls_cert=%s\ntls_key=%s\nclient_ca=%s\n' \
  "$PP_PORT" "$P_PORT" "$T/server.pem" "$T/server.key" "$T/ca.pem" >"$PP_CONF"
printf 'kind=registry\nsqlite=%s\nport=%s\ntoken=regsecret\nprovider=p1|127.0.0.1:%s|secret\n' \
  "$REG" "$R_PORT" "$P_PORT" >"$R_CONF"
printf 'listen_port=%s\nbackend_port=%s\nbackend_host=127.0.0.1\ntls_cert=%s\ntls_key=%s\nclient_ca=%s\n' \
  "$RP_PORT" "$R_PORT" "$T/server.pem" "$T/server.key" "$T/ca.pem" >"$RP_CONF"

"$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
P_PID=$!
"$EXE" registry-serve "$R_CONF" >"$R_OUT" 2>&1 &
R_PID=$!
"$PROXY" "$PP_CONF" >"$PP_OUT" 2>&1 &
PP_PID=$!
"$PROXY" "$RP_CONF" >"$RP_OUT" 2>&1 &
RP_PID=$!
for i in $(seq 1 100); do
  grep -q listening "$P_OUT" 2>/dev/null &&
  grep -q listening "$R_OUT" 2>/dev/null &&
  grep -q 'tls-proxy: listening' "$PP_OUT" 2>/dev/null &&
  grep -q 'tls-proxy: listening' "$RP_OUT" 2>/dev/null && break
  sleep 0.1
done
grep -q 'tls-proxy: listening' "$PP_OUT" || { cat "$PP_OUT"; exit 1; }
grep -q 'tls-proxy: listening' "$RP_OUT" || { cat "$RP_OUT"; exit 1; }

CURL_BASE="curl -sS --max-time 5 --cacert $T/ca.pem"
VALID=("--cert" "$T/client.pem" "--key" "$T/client.key")
OTHER=("--cert" "$T/other-client.pem" "--key" "$T/other-client.key")

CODE=$(curl -sS --max-time 5 --cacert "$T/ca.pem" "${VALID[@]}" \
  -o "$T/health.json" -w '%{http_code}' "https://localhost:$PP_PORT/v1/health")
[ "$CODE" = "200" ]
grep -q '"status":"ok"' "$T/health.json"

if curl -sS --max-time 5 --cacert "$T/ca.pem" \
     -o /dev/null "https://localhost:$PP_PORT/v1/health" 2>/dev/null; then
  echo "provider accepted a client without certificate"
  exit 1
fi
if curl -sS --max-time 5 --cacert "$T/ca.pem" "${OTHER[@]}" \
     -o /dev/null "https://localhost:$PP_PORT/v1/health" 2>/dev/null; then
  echo "provider accepted an untrusted client certificate"
  exit 1
fi

SCHEMA=$(curl -sS --max-time 5 --cacert "$T/ca.pem" "${VALID[@]}" \
  -H 'Authorization: Bearer secret' \
  "https://localhost:$PP_PORT/v1/datasets/items/schema")
printf '%s\n' "$SCHEMA" | grep -q '"schema_version"'

RCODE=$(curl -sS --max-time 5 --cacert "$T/ca.pem" "${VALID[@]}" \
  -o "$T/registry.json" -w '%{http_code}' \
  "https://localhost:$RP_PORT/v1/registry/health")
[ "$RCODE" = "200" ]
grep -q '"status":"ok"' "$T/registry.json"
if curl -sS --max-time 5 --cacert "$T/ca.pem" \
     -o /dev/null "https://localhost:$RP_PORT/v1/registry/health" 2>/dev/null; then
  echo "registry accepted a client without certificate"
  exit 1
fi
RDATA=$(curl -sS --max-time 5 --cacert "$T/ca.pem" "${VALID[@]}" \
  -H 'Authorization: Bearer regsecret' \
  "https://localhost:$RP_PORT/v1/registry/providers")
printf '%s\n' "$RDATA" | grep -q '"providers"'

VALID_CLIENT=$("$CLIENT" "$PP_PORT" "$T/ca.pem" "$T/client.pem" "$T/client.key")
[ "$VALID_CLIENT" = "ok" ]
NO_CERT=$("$CLIENT" "$PP_PORT" "$T/ca.pem" "none" "none")
[ "$NO_CERT" = "rejected" ]
OTHER_CLIENT=$("$CLIENT" "$PP_PORT" "$T/ca.pem" "$T/other-client.pem" "$T/other-client.key")
[ "$OTHER_CLIENT" = "rejected" ]

echo ok
