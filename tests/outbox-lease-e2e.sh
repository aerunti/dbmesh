#!/usr/bin/env bash
# Lease, retry/backoff and dead-letter for the consumer outbox against a
# SQLite, PostgreSQL or MySQL provider.
set -euo pipefail
PROVIDER=${1:-sqlite}
SEEDC=${2:-/root/seedlang/.build/seedc}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
EXE="$T/dbmesh"
SRC="$T/source.db"
SINK="$T/sink.db"
P_CONF="$T/provider.conf"
O_CONF="$T/outbox.conf"
BAD_CONF="$T/bad.conf"
P_OUT="$T/provider.out"
P_ERR="$T/provider.err"
PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
PID=""
cleanup() {
  if [ -n "$PID" ]; then kill "$PID" 2>/dev/null || true; wait "$PID" 2>/dev/null || true; fi
  rm -rf "$T"
}
trap cleanup EXIT

cd "$ROOT/src"
"$SEEDC" main.sd "$EXE"
chmod +x "$EXE"

case "$PROVIDER" in
  sqlite)
    "$EXE" seed "$SRC"
    printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ngrant_secret=outbox-sqlite-secret\nrequire_event_signature=1\n' "$SRC" "$PORT" >"$P_CONF"
    ;;
  postgres)
    export PGPASSWORD=seed
    psql -h 127.0.0.1 -U seed -d seed -v ON_ERROR_STOP=1 >/dev/null <<'SQL'
DROP TABLE IF EXISTS items;
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_operations;
DROP TABLE IF EXISTS dbmesh_grants;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INTEGER);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0);
SQL
    printf 'kind=postgres\nhost=127.0.0.1\ndbport=5432\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\ngrant_secret=outbox-postgres-secret\nrequire_event_signature=1\n' "$PORT" >"$P_CONF"
    ;;
  mysql)
    podman start seed-mysql >/dev/null 2>&1 || true
    podman exec -i seed-mysql mysql -uroot -proot seed >/dev/null <<'SQL'
DROP TABLE IF EXISTS items;
DROP TABLE IF EXISTS dbmesh_inbox;
DROP TABLE IF EXISTS dbmesh_operations;
DROP TABLE IF EXISTS dbmesh_grants;
CREATE TABLE items (id BIGINT PRIMARY KEY, name TEXT, price TEXT, version BIGINT, deleted INT);
INSERT INTO items VALUES (1, 'alpha', '10.00', 1, 0);
SQL
    printf 'kind=mysql\nhost=127.0.0.1\ndbport=3307\nuser=seed\npassword=seed\ndatabase=seed\nport=%s\ntoken=secret\ngrant_secret=outbox-mysql-secret\nrequire_event_signature=1\n' "$PORT" >"$P_CONF"
    ;;
  *)
    echo "usage: outbox-lease-e2e.sh sqlite|postgres|mysql [/path/to/seedc]" >&2
    exit 2
    ;;
esac

SECRET="outbox-${PROVIDER}-secret"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=secret\ngrant_secret=%s\nrequire_event_signature=1\noutbox_max_attempts=2\noutbox_batch_limit=10\noutbox_lease_ms=30000\noutbox_base_backoff_ms=100\noutbox_max_backoff_ms=1000\n' "$SINK" "$PORT" "$SECRET" >"$O_CONF"
printf 'kind=sqlite\nsqlite=%s\nport=%s\ntoken=wrong\ngrant_secret=%s\nrequire_event_signature=1\noutbox_max_attempts=2\noutbox_base_backoff_ms=100\n' "$SINK" "$PORT" "$SECRET" >"$BAD_CONF"

start_provider() {
  "$EXE" serve "$P_CONF" >"$P_OUT" 2>"$P_ERR" &
  PID=$!
  for i in $(seq 1 50); do grep -q listening "$P_OUT" 2>/dev/null && return 0; sleep 0.1; done
  cat "$P_OUT" "$P_ERR"
  exit 1
}

inbox_count() {
  case "$PROVIDER" in
    sqlite) "$EXE" inbox-count "$SRC" ;;
    postgres) psql -h 127.0.0.1 -U seed -d seed -tAc "select count(*) from dbmesh_inbox" ;;
    mysql) podman exec -i seed-mysql mysql -uroot -proot -N -B seed -e "select count(*) from dbmesh_inbox" ;;
  esac
}

start_provider

"$EXE" outbox-add "$SINK" e1 >/dev/null
"$EXE" outbox-flush-config "$O_CONF" | grep -q 'outbox flush ok'
"$EXE" outbox-status "$SINK" | grep -q 'acked=1'

"$EXE" outbox-add "$SINK" e2 >/dev/null
[ "$("$EXE" outbox-claim "$SINK" 100)" = "1" ]
"$EXE" outbox-status "$SINK" | grep -q 'inflight=1'
"$EXE" outbox-flush-config "$O_CONF" | grep -q 'outbox empty'
"$EXE" outbox-status "$SINK" | grep -q 'inflight=1'
sleep 0.2
"$EXE" outbox-flush-config "$O_CONF" | grep -q 'outbox flush ok'
"$EXE" outbox-status "$SINK" | grep -q 'acked=2'

"$EXE" outbox-add "$SINK" e3 >/dev/null
"$EXE" outbox-flush-config "$BAD_CONF" | grep -q 'outbox flush deferred'
"$EXE" outbox-status "$SINK" | grep -q 'dead=1'
"$EXE" outbox-show "$SINK" | grep -q '^e3|dead|1|0|'

kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
PID=""
PORT2=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
python3 - "$P_CONF" "$O_CONF" "$BAD_CONF" "$PORT2" <<'PY'
import pathlib, sys
port = sys.argv[4]
for name in sys.argv[1:4]:
    path = pathlib.Path(name)
    lines = path.read_text().splitlines()
    path.write_text("\n".join("port=" + port if line.startswith("port=") else line
                              for line in lines) + "\n")
PY

"$EXE" outbox-add "$SINK" e4 >/dev/null
"$EXE" outbox-flush-config "$O_CONF" | grep -q 'outbox flush deferred'
"$EXE" outbox-show "$SINK" | grep -q '^e4|pending|1|'
"$EXE" outbox-flush-config "$O_CONF" | grep -q 'outbox empty'
sleep 0.3
start_provider
"$EXE" outbox-flush-config "$O_CONF" | grep -q 'outbox flush ok'
"$EXE" outbox-status "$SINK" | grep -q 'pending=0 inflight=0 acked=3 dead=1'
[ "$(inbox_count)" = "3" ]

echo "ok ($PROVIDER)"
