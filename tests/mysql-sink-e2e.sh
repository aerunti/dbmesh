#!/usr/bin/env bash
set -euo pipefail
ROOT=/opt/sandbox/dbmesh
SEEDC=${1:-/root/seedlang/.build/seedc}
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
P_CONF="$T/provider.conf"
S_CONF="$T/sink.conf"
OUT="$T/provider.out"
PORT=18612
PID=""
cleanup() { if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi; rm -rf "$T"; }
trap cleanup EXIT
cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"
podman start seed-mysql >/dev/null 2>&1 || true
podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
DROP TABLE IF EXISTS items_sync;
DROP TABLE IF EXISTS dbmesh_sync_state;
SQL
"$EXE" seed "$SRC"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\n' "$SRC" "$PORT" > "$P_CONF"
printf 'kind=mysql\nhost=127.0.0.1\ndbport=3307\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n' "$PORT" > "$S_CONF"
"$EXE" serve "$P_CONF" >"$OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT"; exit 1; }

"$EXE" sync-config "$S_CONF"
DUMP=$("$EXE" dump-config "$S_CONF")
printf '%s\n' "$DUMP" | grep -q '^1|alpha|10.00|1$'
printf '%s\n' "$DUMP" | grep -q '^2|beta|20.00|2$'

"$EXE" mutate "$SRC"
"$EXE" sync-config "$S_CONF"
DUMP=$("$EXE" dump-config "$S_CONF")
printf '%s\n' "$DUMP" | grep -q '^2|beta-v2|22.00|3$'
printf '%s\n' "$DUMP" | grep -q '^3|gamma|30.00|4$'
if printf '%s\n' "$DUMP" | grep -q '^1|'; then echo deleted-row-remained; exit 1; fi

# Schema evolution: add a published column and verify the MySQL sink.
"$EXE" evolve-add "$SRC"
kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
PORT2=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\nschema_version=2\ncolumn=id|int64\ncolumn=name|text\ncolumn=price|text\ncolumn=version|int64\ncolumn=sku|text\n' "$SRC" "$PORT2" > "$P_CONF"
printf 'kind=mysql\nhost=127.0.0.1\ndbport=3307\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\n' "$PORT2" > "$S_CONF"
"$EXE" serve "$P_CONF" >"$OUT" 2>&1 &
PID=$!
for i in $(seq 1 50); do grep -q listening "$OUT" 2>/dev/null && break; sleep 0.1; done
grep -q listening "$OUT" || { cat "$OUT"; exit 1; }
"$EXE" sync-config "$S_CONF"
SKU=$(podman exec -i seed-mysql mysql -uroot -proot -N -B seed -e "select sku from items_sync where id = 2")
[ "$SKU" = "sku-2" ]

echo ok
