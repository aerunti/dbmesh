# Installation

DBMesh is a Seed binary. Installation has three parts: the compiler, the
`seed-libs` checkout, and the client libraries for the databases you plan to
use.

## 1. Seed compiler

Use release **0.1.5-alpha or newer**, which includes `clock_epoch_ms` and
`sleep_ms`.

```sh
seedc --help
```

To build the compiler from source:

```sh
cd seed-lang
./tools/seedbuild.sh build compiler/seedc.sd --out .build/seedc
```

On macOS arm64, use `seed0` plus the compiler source if a local release does not
map `sendto` (fixed from 0.1.5-alpha):

```sh
./bootstrap/seed0 compiler/seedc.sd -- compiler/seedc.sd .build/seedc macos-arm64
```

## 2. Workspace layout

DBMesh imports point at `../../libs`:

```text
workspace/
  dbmesh/
    src/main.sd
    src/tls_proxy.sd
    tests/
  libs/
    http/
    net/
    sqlite/
    postgres/
    mysql/
    time/
    ed25519/
    ...
```

```sh
git clone https://github.com/aerunti/seed-libs.git libs
git clone https://github.com/aerunti/dbmesh.git dbmesh
```

## 3. Platform dependencies

### Linux

```sh
sudo apt-get install -y build-essential libsqlite3-dev libpq-dev \
  libmysqlclient-dev openssl python3
```

The main binary loads `libsqlite3.so.0`, `libpq.so.5` and the MySQL/MariaDB
client at runtime. The mTLS proxy uses OpenSSL 3 (`libssl.so.3`).

### macOS (arm64)

```sh
brew install sqlite libpq mysql-client openssl@3
```

The compiler maps:

- SQLite to `/usr/lib/libsqlite3.dylib`;
- libpq to `/opt/homebrew/opt/libpq/lib/libpq.5.dylib`;
- OpenSSL to `/opt/homebrew/opt/openssl@3/lib/libssl.dylib`.

### Windows (x86-64)

- SQLite ships with the system as `winsqlite3.dll`.
- PostgreSQL: install the client and put `libpq.dll` on `PATH`.
- MySQL/MariaDB: install the client and put the matching DLL on `PATH`.
- The mTLS proxy is not validated on Windows; the main binary stays portable
  and uses local HTTP only.

## 4. Build

### Linux/macOS

```sh
cd dbmesh
seedc src/main.sd out/dbmesh
chmod +x out/dbmesh
```

mTLS proxy:

```sh
seedc src/tls_proxy.sd out/dbmesh-tls-proxy
```

### Windows

```powershell
cd dbmesh
seedc.exe src\main.sd out\dbmesh.exe windows
```

If you use a release compiler, the third `windows` argument is already the
default for the Windows executable; for cross builds it is required.

## 5. Verification

```sh
./out/dbmesh seed /tmp/source.db
```

The full smoke test (provider, sync and snapshot) is the E2E suite:

```sh
bash tests/e2e.sh "$(command -v seedc)"
```

Windows:

```powershell
pwsh -File tests/e2e.ps1 -Seedc (Get-Command seedc.exe).Source
```

## 6. Databases for integration tests

The E2E suites expect local servers:

| Test | Server |
|---|---|
| `postgres-e2e.sh`, `postgres-ops-e2e.sh`, `postgres-sink-e2e.sh`, `item-adjust-e2e.sh postgres` | PostgreSQL on `127.0.0.1:5432`, user `seed`, password `seed`, database `seed` |
| `mysql-e2e.sh`, `mysql-ops-e2e.sh`, `mysql-sink-e2e.sh`, `item-adjust-e2e.sh mysql` | MySQL on `127.0.0.1:3307` |
| `mariadb-e2e.sh` | MariaDB 11 on `127.0.0.1:3308` |
| `cdc-e2e.sh postgres|mysql` | the servers above |
| `generic-cdc-e2e.sh`, `generic-write-e2e.sh`, `manifest-signature-e2e.sh`, `public-read-e2e.sh` (postgres/mysql) | the servers above |
| `checksum-e2e.sh`, `oidc-e2e.sh`, `policy-e2e.sh` (postgres/mysql) | the servers above |
| `consumer-tools-e2e.sh`, `structured-logs-e2e.sh`, `offline-status-e2e.sh`, `alerts-e2e.sh`, `local-write-e2e.sh`, `snapshot-stream-e2e.sh` | SQLite only (no server) |
| `grant-value-e2e.sh`, `audit-e2e.sh`, `sql-view-e2e.sh`, `oidc-jwks-url-e2e.sh`, `sql-crud-e2e.sh` (postgres/mysql) | the servers above |

Example with containers:

```sh
podman run -d --name seed-mysql -e MYSQL_ROOT_PASSWORD=root \
  -e MYSQL_DATABASE=seed -e MYSQL_USER=seed -e MYSQL_PASSWORD=seed \
  -p 127.0.0.1:3307:3306 mysql:5.7

podman run -d --name seed-mariadb -e MARIADB_ROOT_PASSWORD=root \
  -e MARIADB_DATABASE=seed -e MARIADB_USER=seed -e MARIADB_PASSWORD=seed \
  -p 127.0.0.1:3308:3306 mariadb:11
```

## 7. Service installation

The binary is a long-running process with no built-in daemonization. Use the
system service manager. systemd example for a provider:

```ini
[Unit]
Description=DBMesh provider
After=network-online.target

[Service]
WorkingDirectory=/opt/dbmesh
ExecStart=/opt/dbmesh/out/dbmesh serve /etc/dbmesh/provider.conf
Restart=on-failure
User=dbmesh

[Install]
WantedBy=multi-user.target
```

For continuous sync, replace `serve` with `sync-daemon` and point it at the sink
config.

## 8. Upgrades

1. stop the service;
2. replace the binary;
3. run `sync-config` or let the daemon run its next cycle;
4. if `schema_version` changed, the consumer re-snapshots automatically;
5. if the stored cursor predates CDC, the consumer detects it and re-snapshots
   once.

## Common problems

- **`cannot open writer`**: another process holds the SQLite file or the path is
  invalid; use one file per provider.
- **`libpq` not found (macOS)**: install `libpq` with Homebrew; the absolute path
  is already in the 0.1.5+ compiler.
- **`cannot open source` on MySQL/MariaDB**: check port, user, database and that
  the driver loaded (`ldd out/dbmesh`).
- **`PAGE_TOO_LARGE`**: raise `page_max_bytes` on the provider and
  `response_max_bytes` on the consumer.
- **mTLS rejected**: check `client_ca`, the server certificate SAN and the CA
  used by the client.
