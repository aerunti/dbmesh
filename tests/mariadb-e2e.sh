#!/usr/bin/env bash
# MariaDB adapter: the same driver paths as MySQL, with its own config kind.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
P_CONF="$T/provider.conf"
S_CONF="$T/sink.conf"
M_CONF="$T/mariadb-sink.conf"
P_OUT="$T/provider.out"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
cleanup() {
  [ -n "$PID" ] && kill "$PID" 2>/dev/null || true
  [ -n "$PID" ] && wait "$PID" 2>/dev/null || true
  rm -rf "$T"
}
trap cleanup EXIT

maria() { podman exec -i seed-mariadb mariadb -uroot -proot "$@"; }

maria seed >/dev/null <<'SQL'
DROP TRIGGER IF EXISTS items_cdc_insert;
DROP TRIGGER IF EXISTS items_cdc_update;
DROP TRIGGER IF EXISTS items_cdc_delete;
DROP TABLE IF EXISTS items_change_log;
DROP TABLE IF EXISTS items;
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_operations;
DROP TABLE IF EXISTS dbmesh_grants;
DROP TABLE IF EXISTS items_sync;
DROP TABLE IF EXISTS dbmesh_sync_state;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INT);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0), (2, 'beta', '20.00', 2, 0);
SQL

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
"$EXE" seed "$SRC"

printf 'kind=mariadb\nhost=127.0.0.1\ndbport=3308\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n' "$PORT" >"$P_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SINK" "$PORT" >"$S_CONF"

"$EXE" serve "$P_CONF" >"$P_OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$P_OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$P_OUT" || { cat "$P_OUT"; exit 1; }

"$EXE" sync-config "$S_CONF" >/dev/null
DUMP=$("$EXE" dump-config "$S_CONF")
printf '%s\n' "$DUMP" | grep -q '^1|alpha|10.00|1$'
printf '%s\n' "$DUMP" | grep -q '^2|beta|20.00|2$'

OP='{"operation_id":"maria-op-1","type":"item.create","payload":{"id":10,"name":"maria","price":"50.00"}}'
R=$("$EXE" operate "$PORT" secret "$OP")
printf '%s\n' "$R" | grep -q '"status":"confirmed"'
NAME=$(maria -N -B seed -e "select name from items where id = 10")
[ "$NAME" = "maria" ]
DUP=$("$EXE" operate "$PORT" secret "$OP")
printf '%s\n' "$DUP" | grep -q '"status":"duplicate"'
CONFLICT=$("$EXE" operate "$PORT" secret '{"operation_id":"maria-op-1","type":"item.delete","payload":{"id":10}}')
printf '%s\n' "$CONFLICT" | grep -q '^409 '

CHANGES=$(curl -sS -H 'Authorization: Bearer secret' \
  "http://127.0.0.1:$PORT/v1/datasets/items/changes?cursor=0&limit=10")
printf '%s\n' "$CHANGES" | grep -q '\[10,"maria","50.00",3\]'
printf '%s\n' "$CHANGES" | grep -q '"next_cursor":1'

"$EXE" sync-config "$S_CONF" >/dev/null
DUMP=$("$EXE" dump-config "$S_CONF")
printf '%s\n' "$DUMP" | grep -q '^10|maria|50.00|3$'

# MariaDB as a consumer sink.
printf 'kind=mariadb\nhost=127.0.0.1\ndbport=3308\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n' "$PORT" >"$M_CONF"
"$EXE" sync-config "$M_CONF" >/dev/null
SDUMP=$("$EXE" dump-config "$M_CONF")
printf '%s\n' "$SDUMP" | grep -q '^1|alpha|10.00|1$'
printf '%s\n' "$SDUMP" | grep -q '^10|maria|50.00|3$'

echo "ok (mariadb)"
