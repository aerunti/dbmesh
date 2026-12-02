# Version 0.1 scope

This document fixes what the **0.1.x** line delivers against
[TECHNICAL_SPEC.md](TECHNICAL_SPEC.md) and [PRD.md](PRD.md), and what is
explicitly out of scope.

## Delivered

| Specification area | State |
|---|---|
| Read provider (SQLite/PostgreSQL/MySQL/MariaDB) | delivered |
| Consumer/sink (SQLite/PostgreSQL/MySQL/MariaDB) | delivered |
| Signed manifest (HMAC-SHA256/Ed25519), Bearer auth, paginated snapshot | delivered |
| OIDC JWT auth (HS256/RS256 via PEM or JWKS) alongside the API key | delivered |
| Row/column policies (`expose_column`, `tenant_column`/`tenant_value`) | delivered |
| Consumer `status`, `verify` and `compact` | delivered |
| Structured JSON logs with request/operation id, route, status and latency | delivered |
| Offline outbox statuses `offline_pending`/`syncing`/`confirmed`/`rejected`/`expired` | delivered |
| Terminal `needs_review` for rejected offline events, preserving local records | delivered |
| Configurable alerts for outbox, lag and feed expiry in `/metrics` and `status` | delivered |
| Atomic local record+outbox transaction with replay and rollback | delivered |
| Offline grant per-event and cumulative value limits | delivered |
| Contingency audit (grant issuance/use, offline start/end) | delivered |
| Read-only SQL over the published view with statement restrictions | delivered |
| Remote JWKS URL fetch at startup (HTTP; HTTPS via JWKS file) | delivered |
| Federation join across three or more datasets (equi-join chain) | delivered |
| Non-materialized snapshot pages (per-row streaming + incremental SHA-256) | delivered |
| Public discovery at `/.well-known/dbmesh.json` | delivered |
| `access=public` with anonymous reads under rate limit | delivered |
| Chunked snapshot above 10 MiB, per-route limit | delivered |
| SHA-256 checksum on snapshot/change batches, consumer verification | delivered |
| CDC change feed with native triggers | delivered per published table (`items` and generic datasets) |
| Central-first operations, idempotency and `expected_version` | delivered for `items` and generic datasets (`<dataset>.create/update/delete`) |
| Domain handler beyond CRUD (`item.adjust` signed price delta) | delivered |
| SQL CRUD (`/v1/exec`, parameters, dialect check, `RETURNING`) | delivered |
| `/v1/batch` and `/v1/transaction` | delivered |
| Interactive transaction sessions (held connection, mid-session visibility) | delivered |
| OpenAPI, `/docs` and pg-api-compatible `/pg/v1/query` | delivered |
| Mounted datasets for the SQL CRUD surface | delivered |
| HMAC-SHA256/Ed25519 offline grants, allowlist, validity and limit | delivered for `items` and generic datasets |
| Outbox with lease, retry, backoff and dead-letter | delivered |
| Per-event signature | delivered |
| Metadata-only registry/index, search, `trust`/`rank`/`min_trust` | delivered |
| Read-only federation, pushdown, inner/left join, `count`/`sum`, `group_by` | delivered across two or more datasets |
| Schema evolution (`schema_version`, add/rename/drop) | delivered for `items` |
| mTLS through a terminator | delivered on Linux/macOS |
| Rate limit, CORS, `/ready`, `/metrics` | delivered |
| Continuous daemon and edge placement | delivered |
| Portable `sleep_ms` in the compiler | delivered in 0.1.5-alpha |
| Generic dataset publication (read-only and central-first) | delivered (0.1.x) |

### Generic datasets (0.1.x)

The provider can publish a configured table/view with its own name, columns,
`role`, `access`, `write_mode` and `primary_key`:

```ini
dataset=catalog
table=catalog
role=reference
access=authenticated
write_mode=none
column=id|int64
column=sku|text
column=name|text
column=price|text
column=version|int64
```

Routes: `/v1/datasets/catalog/schema`, `/snapshot`, `/changes`, `/v1/query`,
manifest, registry and federation. Each published table gets
`<table>_change_log` and `<table>_cdc_*` triggers; the feed is `poll` and the
consumer applies changes incrementally.

A generic dataset can also be writable:

```ini
dataset=catalog
table=catalog
role=production
write_mode=central-first
grant_secret=hmac-secret
column=id|int64
column=sku|text
column=name|text
column=price|text
column=version|int64
```

- operations `<dataset>.create`, `<dataset>.update` and `<dataset>.delete` in
  `POST /v1/operations`, idempotent, with optional `expected_version`;
- the payload carries every published column except `version`; the server
  assigns the next version;
- offline grants and outbox ingestion work with the dataset's
  `allowed_operations`;
- the table must publish `id` (int64) and `version` (int64) columns;
- without `write_mode`, a generic dataset stays read-only.

## Out of scope for 0.1

- SQL translation across engines (the dialect is a passthrough check, not a
  translator).
- Multiple concurrent interactive sessions per provider (one is active at a
  time; a second open returns `SESSION_BUSY`).
- Two-phase commit or a distributed transaction across mounts.
- Snapshot/operations/registry over mounts (only the SQL CRUD surface routes).
- Additional bespoke domain handlers beyond `item.*` (`create/update/delete/adjust`)
  and `<dataset>.create/update/delete`; new handlers require a scope decision.
- Sharding, rebalancing and global 2PC.
- Databases beyond SQLite, PostgreSQL, MySQL and MariaDB.
- Federation subqueries and arbitrary SQL (joins are an equi-join chain on one
  column).

## 0.1 acceptance criteria

- `tests/e2e.sh`/`e2e.ps1` green on Linux, Windows and macOS arm64.
- `tests/generic-dataset-e2e.sh`, `generic-cdc-e2e.sh`, `generic-write-e2e.sh`,
  `manifest-signature-e2e.sh`, `public-read-e2e.sh`, `checksum-e2e.sh`,
  `oidc-e2e.sh`, `policy-e2e.sh`, `consumer-tools-e2e.sh` and
  `structured-logs-e2e.sh`, `offline-status-e2e.sh` (including `needs_review`)
  `alerts-e2e.sh`, `local-write-e2e.sh`, `grant-value-e2e.sh` and
  `audit-e2e.sh`, `sql-view-e2e.sh`, `oidc-jwks-url-e2e.sh` and
  `federation-multi-e2e.sh`, `snapshot-stream-e2e.sh`, `item-adjust-e2e.sh` and
  `sql-crud-e2e.sh`
  green on Linux (SQLite/PostgreSQL/MySQL) and macOS; the matching `.ps1` suites
  on Windows.
- `tests/cdc-e2e.sh` green on SQLite, PostgreSQL and MySQL.
- `tests/mariadb-e2e.sh` green.

Items outside the scope above require a product decision and a new scope
document before entering a release.
