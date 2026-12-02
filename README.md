# DBMesh

DBMesh is a **federated mesh of SQL datasets**: a provider publishes a dataset
(table or view) over HTTP, consumers sync that dataset into a local database,
and a registry discovers and queries providers. The normal write path is
**central-first**; local offline writes require a signed grant with explicit
limits.

DBMesh is **not** a database, an ORM or a generic SQL proxy. It exposes
published datasets with a declared schema and declared operations.

- **Status:** executable alpha (`0.1.x`), with E2E coverage on SQLite,
  PostgreSQL, MySQL and MariaDB.
- **Language:** [Seed](https://github.com/aerunti/seed-lang).
- **Libraries:** [seed-libs](https://github.com/aerunti/seed-libs).

## What works today

| Area | Implementation |
|---|---|
| Sources | SQLite, PostgreSQL, MySQL, MariaDB |
| Sinks | SQLite, PostgreSQL, MySQL, MariaDB |
| Transport | HTTP/1.1, chunked snapshot >10 MiB, HTTPS/mTLS at the terminator |
| Authentication | Bearer API key / `X-DBMesh-Key`, OIDC JWT (HS256/RS256, PEM, JWKS file or HTTP JWKS URL); `access=public` allows anonymous reads under rate limit |
| Reading | signed manifest, schema, paginated snapshot (streamed per row), CDC change feed, read-only query and restricted SQL over the published view |
| Policies | per-dataset column allowlist and tenant row filter on every read path |
| CDC | change log + triggers per published table on all four sources |
| Datasets | `items` and generic datasets with central-first writes and CDC (`catalog`, ...) |
| Writes | `POST /v1/operations` central-first, idempotent, `expected_version`; `item.*` and `<dataset>.create/update/delete`, plus the `item.adjust` price handler |
| SQL CRUD | `POST /v1/exec` (parameters, `RETURNING`), `/v1/batch`, `/v1/transaction` and interactive sessions; OpenAPI, pg-api-compatible `/pg/v1/query`, dataset mounts |
| Offline | HMAC-SHA256/Ed25519 grants, allowlist, validity, `max_events`, per-event/total value limits, statuses `offline_pending`/`syncing`/`confirmed`/`rejected`/`expired`/`needs_review` |
| Local write | record change + outbox enqueue in one SQLite transaction, with replay/conflict semantics |
| Audit | grant issuance/use, rejections and offline start/end markers in `dbmesh_audit`; `/v1/audit` and `audit-status` |
| Outbox | lease, backoff retry, dead-letter, per-event signature |
| Manifest | HMAC-SHA256/Ed25519 signature and consumer verification |
| Batches | SHA-256 checksum on snapshot/change batches, verified by the consumer |
| Registry | manifest crawl, search, `trust`/`rank`, `min_trust` |
| Federation | cross-provider query, alias pushdown, inner/left joins across 2+ datasets, `count`/`sum`, `group_by` |
| Schema | `schema_version`, schema endpoint, add/rename/drop propagated |
| Operations | rate limit, CORS, `/ready`, `/metrics`, structured JSON logs, threshold alerts, `status`/`verify`/`compact`, continuous daemon, edge placement |

## Architecture

```text
        +-------------------+          +-------------------+
        |  Provider         |  HTTP    |  Consumer         |
        |  SQLite/PG/MySQL  |<-------->|  SQLite/PG/MySQL  |
        |  MariaDB          |          |  outbox + sink    |
        +---------+---------+          +---------+---------+
                  ^                              ^
                  | manifest/query/snapshot      | sync/outbox
                  |                              |
        +---------+---------+          +---------+---------+
        |  Registry         |          |  Edge             |
        |  index + search   |          |  mirror read-only |
        |  trust/ranking    |          |  role=edge        |
        +-------------------+          +-------------------+
```

- **Provider** reads the source database and publishes the dataset.
- **Consumer** keeps a local sink and a transactional outbox.
- **Registry** stores manifest metadata only, never rows.
- **Edge** is a terminal consumer that serves the local mirror read-only.

## Requirements

- Seed compiler **0.1.5-alpha or newer** (includes `clock_epoch_ms` and
  `sleep_ms`).
- A `seed-libs` checkout as a sibling directory of `dbmesh` (imports use
  `../../libs`).
- Client libraries for the databases in use: SQLite, PostgreSQL (`libpq`) and/or
  MySQL/MariaDB (`libmysqlclient`/`libmariadb`).
- OpenSSL 3 only for the mTLS proxy (`src/tls_proxy.sd`).

Per-system details are in [INSTALL.md](INSTALL.md).

## Quick start

Workspace layout:

```text
workspace/
  dbmesh/
  libs/        # seed-libs
```

Build and run the first SQLite sync:

```sh
cd dbmesh
seedc src/main.sd out/dbmesh
./out/dbmesh seed /tmp/source.db

cat > /tmp/provider.conf <<'EOF'
kind=sqlite
sqlite=/tmp/source.db
port=18585
token=secret
EOF

./out/dbmesh serve /tmp/provider.conf
```

In another terminal:

```sh
./out/dbmesh sync 18585 /tmp/sink.db secret
./out/dbmesh dump /tmp/sink.db
```

Expected output:

```text
1|alpha|10.00|1
2|beta|20.00|2
```

Query the provider directly:

```sh
curl -H 'Authorization: Bearer secret' \
  http://127.0.0.1:18585/v1/datasets/items/snapshot?page=1&limit=10
```

More examples (continuous consumer, edge, registry, federation, grants, mTLS)
are in [USAGE.md](USAGE.md).

## Main commands

```text
serve CONFIG            provider/edge HTTP server
sync PORT SINK TOKEN    one-shot sync
sync-config CONFIG      sync from a config file
sync-daemon CONFIG      continuous sync
dump-config CONFIG      dump the sink
seed DB                 create the sample dataset
operate PORT TOKEN BODY central-first operation
grant-issue ...         issue an offline grant
outbox-post ...         send a batch to the provider
outbox-flush ...        drain the local outbox
registry-serve CONFIG   registry HTTP server
registry-crawl CONFIG   manifest crawl
status CONFIG           consumer cursor/lag/rows/outbox
verify CONFIG           check schema, cursor and provider consistency
compact CONFIG          prune acked outbox rows
```

Full reference in [USAGE.md](USAGE.md).

## Endpoints

Provider/edge:

| Method | Route |
|---|---|
| GET | `/.well-known/dbmesh.json` |
| GET | `/v1/health` |
| GET | `/v1/ready` |
| GET | `/v1/metrics` |
| GET | `/v1/manifest` |
| GET | `/v1/datasets/<dataset>/schema` |
| GET | `/v1/datasets/<dataset>/snapshot` |
| GET | `/v1/datasets/<dataset>/changes` |
| POST | `/v1/query` |
| POST | `/v1/sql` |
| POST | `/v1/exec` |
| POST | `/v1/batch` |
| POST | `/v1/transaction` |
| POST | `/v1/transaction/sessions` |
| POST | `/v1/transaction/sessions/<id>/query` |
| POST | `/v1/transaction/sessions/<id>/commit` |
| DELETE | `/v1/transaction/sessions/<id>` |
| GET | `/openapi.json` |
| GET | `/docs` |
| GET | `/v1/datasets` |
| POST | `/v1/datasets/<dataset>/sql` |
| POST | `/v1/datasets/<dataset>/exec` |
| POST | `/v1/datasets/<dataset>/batch` |
| POST | `/v1/datasets/<dataset>/transaction` |
| POST | `/pg/v1/query` |
| POST | `/v1/operations` |
| POST | `/v1/offline-grants` |
| POST | `/v1/outbox` |

Registry:

| Method | Route |
|---|---|
| GET | `/v1/registry/health` |
| GET | `/v1/registry/ready` |
| GET | `/v1/registry/metrics` |
| GET | `/v1/registry/providers` |
| GET | `/v1/registry/datasets` |
| POST | `/v1/registry/query` |
| POST | `/v1/registry/crawl` |

## Tests

Each feature has its own E2E suite under `tests/`. The main ones:

```sh
bash tests/e2e.sh /path/to/seedc
bash tests/stream-e2e.sh /path/to/seedc
bash tests/snapshot-stream-e2e.sh /path/to/seedc
bash tests/cdc-e2e.sh sqlite /path/to/seedc
bash tests/cdc-e2e.sh postgres /path/to/seedc
bash tests/cdc-e2e.sh mysql /path/to/seedc
bash tests/generic-dataset-e2e.sh /path/to/seedc
bash tests/generic-cdc-e2e.sh sqlite /path/to/seedc
bash tests/generic-cdc-e2e.sh postgres /path/to/seedc
bash tests/generic-cdc-e2e.sh mysql /path/to/seedc
bash tests/generic-write-e2e.sh sqlite /path/to/seedc
bash tests/generic-write-e2e.sh postgres /path/to/seedc
bash tests/generic-write-e2e.sh mysql /path/to/seedc
bash tests/manifest-signature-e2e.sh sqlite /path/to/seedc
bash tests/manifest-signature-e2e.sh postgres /path/to/seedc
bash tests/manifest-signature-e2e.sh mysql /path/to/seedc
bash tests/public-read-e2e.sh sqlite /path/to/seedc
bash tests/public-read-e2e.sh postgres /path/to/seedc
bash tests/public-read-e2e.sh mysql /path/to/seedc
bash tests/checksum-e2e.sh sqlite /path/to/seedc
bash tests/checksum-e2e.sh postgres /path/to/seedc
bash tests/checksum-e2e.sh mysql /path/to/seedc
bash tests/oidc-e2e.sh sqlite /path/to/seedc
bash tests/oidc-e2e.sh postgres /path/to/seedc
bash tests/oidc-e2e.sh mysql /path/to/seedc
bash tests/policy-e2e.sh sqlite /path/to/seedc
bash tests/policy-e2e.sh postgres /path/to/seedc
bash tests/policy-e2e.sh mysql /path/to/seedc
bash tests/consumer-tools-e2e.sh /path/to/seedc
bash tests/structured-logs-e2e.sh /path/to/seedc
bash tests/offline-status-e2e.sh /path/to/seedc
bash tests/alerts-e2e.sh /path/to/seedc
bash tests/local-write-e2e.sh /path/to/seedc
bash tests/grant-value-e2e.sh sqlite /path/to/seedc
bash tests/grant-value-e2e.sh postgres /path/to/seedc
bash tests/grant-value-e2e.sh mysql /path/to/seedc
bash tests/audit-e2e.sh sqlite /path/to/seedc
bash tests/audit-e2e.sh postgres /path/to/seedc
bash tests/audit-e2e.sh mysql /path/to/seedc
bash tests/sql-view-e2e.sh sqlite /path/to/seedc
bash tests/sql-view-e2e.sh postgres /path/to/seedc
bash tests/sql-view-e2e.sh mysql /path/to/seedc
bash tests/sql-crud-e2e.sh sqlite /path/to/seedc
bash tests/sql-crud-e2e.sh postgres /path/to/seedc
bash tests/sql-crud-e2e.sh mysql /path/to/seedc
bash tests/oidc-jwks-url-e2e.sh sqlite /path/to/seedc
bash tests/oidc-jwks-url-e2e.sh postgres /path/to/seedc
bash tests/oidc-jwks-url-e2e.sh mysql /path/to/seedc
bash tests/mariadb-e2e.sh /path/to/seedc
bash tests/outbox-lease-e2e.sh sqlite /path/to/seedc
bash tests/registry-e2e.sh /path/to/seedc
bash tests/query-federation-e2e.sh /path/to/seedc
bash tests/federation-join-e2e.sh /path/to/seedc
bash tests/federation-multi-e2e.sh /path/to/seedc
bash tests/schema-evolution-e2e.sh /path/to/seedc
bash tests/mtls-e2e.sh /path/to/seedc
bash tests/observability-e2e.sh /path/to/seedc
bash tests/rate-limit-cors-e2e.sh /path/to/seedc
bash tests/daemon-e2e.sh /path/to/seedc
bash tests/edge-placement-e2e.sh /path/to/seedc
bash tests/ed25519-e2e.sh /path/to/seedc
bash tests/item-adjust-e2e.sh sqlite /path/to/seedc
bash tests/item-adjust-e2e.sh postgres /path/to/seedc
bash tests/item-adjust-e2e.sh mysql /path/to/seedc
```

Windows:

```powershell
pwsh -File tests/e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/cdc-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/generic-cdc-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/generic-write-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/manifest-signature-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/public-read-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/checksum-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/oidc-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/policy-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/consumer-tools-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/structured-logs-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/offline-status-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/alerts-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/local-write-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/grant-value-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/audit-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/sql-view-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/sql-crud-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/oidc-jwks-url-e2e.ps1 -Seedc C:\path\seedc.exe
pwsh -File tests/edge-placement-e2e.ps1 -Seedc C:\path\seedc.exe
```

PostgreSQL/MySQL/MariaDB tests expect local servers and create/drop tables; see
[INSTALL.md](INSTALL.md).

## Known limitations

- The `items` dataset has `item.create/update/delete` and the domain handler
  `item.adjust` (signed price delta); generic datasets use
  `<dataset>.create/update/delete`. Other bespoke handlers require a new scope.
- Writable generic datasets require `write_mode=central-first` and `id` (int64)
  and `version` (int64) columns; the payload carries the remaining columns.
- Generic datasets are read-only unless `write_mode=central-first` is set.
- Snapshot rows are serialized per page and streamed while an incremental SHA-256
  folds the body; the checksum is appended after the closing brace. There is
  still a per-route `page_max_bytes` limit.
- mTLS is terminated by a separate process (`dbmesh-tls-proxy`), not by the main
  binary.
- Offline writes require a signed grant and per-event signatures when
  `require_event_signature=1`.
- The provider signs the manifest when a key is configured; the consumer
  verifies it if it has the key and can require signatures with
  `require_manifest_signature=1`.
- Snapshot/change batches carry a SHA-256 checksum; the consumer verifies it
  when present and can require it with `require_batch_checksum=1`.
- The SQL CRUD surface (`/v1/exec`, batch, transactions, sessions) is opt-in
  with `sql_allow_write=1`; it runs against the base table and bypasses row and
  column policies, so a policy provider refuses it unless
  `sql_bypass_policies=1`.
- `sql_dialect` is a passthrough check: an explicit dialect must match the
  backend, and SQL is not translated across engines. `RETURNING` is portable on
  SQLite/PostgreSQL only.
- Interactive sessions hold one backend connection open: `/query` executes
  immediately and sees its own uncommitted writes; `/commit` or `DELETE`
  (rollback) ends it. One interactive session is active per provider.
- `mount=` routes only the SQL CRUD surface; snapshot/operations/registry stay on
  the primary dataset.
- `access=public` only opens anonymous reads (manifest, discovery, schema,
  snapshot, changes, query); writes, grants, outbox and metrics still require a
  token.
- OIDC validates issuer, audience, expiry and signature (HS256 with a shared
  secret, RS256 with a PEM public key or a JWKS key file).
- Provider-rejected offline events become terminal `needs_review` rows; they are
  preserved by `compact` for manual review.
- Row/column policies use `expose_column`, `tenant_column` and `tenant_value`;
  policy datasets are read-only and must expose `id` and `version`. Physical
  deletes of rows outside the tenant filter are not emitted (no tenant data in
  the change log).
- Old cursors (based on `version`) are migrated with a fresh snapshot when they
  are ahead of the change-log sequence.
- Federation is read-only and does no sharding/rebalancing.

## Documentation

- [INSTALL.md](INSTALL.md) — installation, dependencies and per-platform build
- [USAGE.md](USAGE.md) — configuration, CLI, API and scenarios
- [TECHNICAL_SPEC.md](TECHNICAL_SPEC.md) — technical specification
- [PRD.md](PRD.md) — product requirements
- [HTTP_STACK_PREREQUISITES.md](HTTP_STACK_PREREQUISITES.md) — HTTP(S) stack
- [IMPLEMENTATION_STATUS.md](IMPLEMENTATION_STATUS.md) — status and evidence
- [SCOPE_V0_1.md](SCOPE_V0_1.md) — explicit 0.1 scope
- [CHANGELOG.md](CHANGELOG.md)

## License

MIT — see [LICENSE](LICENSE).
