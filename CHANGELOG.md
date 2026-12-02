# Changelog

## [0.1.0] - 2026-12-02

First executable DBMesh release.

### Added

- provider and consumer for SQLite, PostgreSQL, MySQL and MariaDB;
- manifest, Bearer auth, chunked snapshot and trigger-based CDC change feed;
- central-first operations with idempotency and `expected_version`;
- HMAC-SHA256 and Ed25519 offline grants with allowlist, validity and
  `max_events`;
- per-event outbox signatures on all drivers;
- outbox with lease, exponential retry, backoff and dead-letter;
- metadata-only registry/index with crawl, search, `trust`/`rank` and
  `min_trust`;
- read-only query federation with pushdown, inner/left join, `count`/`sum` and
  `group_by`;
- schema evolution with `schema_version`, a schema endpoint and propagation to
  consumer and registry;
- mTLS at provider/registry through `dbmesh-tls-proxy`;
- rate limiting, CORS, `/ready` and `/metrics`;
- continuous sync daemon;
- edge placement with a read-only local mirror;
- portable `sleep_ms` in the Seed compiler (nanosleep/Sleep);
- publication of generic read-only datasets (`dataset`/`table`/`columns`/
  `role`/`write_mode`), with their own manifest, schema, snapshot, query,
  registry and federation;
- per-table CDC (`<table>_change_log` + `<table>_cdc_*` triggers) on SQLite,
  PostgreSQL and MySQL/MariaDB;
- central-first writes for generic datasets
  (`<dataset>.create/update/delete`), with idempotency, `expected_version` and
  CDC;
- offline grants and outbox ingestion for generic datasets;
- manifest signing with HMAC-SHA256 or Ed25519 and consumer verification, with
  `require_manifest_signature` to require signatures;
- public discovery at `/.well-known/dbmesh.json`;
- `access=public` with anonymous reads of manifest/schema/snapshot/changes/query
  under rate limit, while writes and metrics stay authenticated;
- SHA-256 checksums on snapshot/change batches and consumer verification, with
  `require_batch_checksum` to require them;
- OIDC bearer JWTs alongside the API key: HS256, RS256 with a PEM public key or
  a JWKS RSA key, validating issuer, audience, expiry and signature;
- per-dataset row and column policies: `expose_column` allowlist and
  `tenant_column`/`tenant_value` filter enforced on schema, snapshot, changes
  and query;
- consumer `status`, `verify` and `compact` commands, with feed-based lag and
  acked-outbox pruning;
- structured JSON logs per request (provider/registry) and per sync (consumer),
  with request id, route, status, latency and operation id;
- full offline outbox statuses (`offline_pending`, `syncing`, `confirmed`,
  `rejected`, `expired`) with `outbox-add-ttl` deadlines;
- terminal `needs_review` state for provider-rejected offline events, preserved
  by `compact` and counted in `outbox-status`/`status`;
- configurable alerts for outbox backlog/dead/needs-review, feed lag and feed
  expiry, exposed in `/v1/metrics` and `status` with structured alert logs;
- `local-write` applying the local record and the outbox enqueue in one SQLite
  transaction, with duplicate replay, conflict detection and rollback;
- per-event (`max_value`) and cumulative (`max_total_value`) offline grant
  value limits, enforced against event payload values with provider-level caps;
- contingency audit: grant issuance/use/rejection on the provider, offline
  start/end markers on the consumer, `GET /v1/audit`, `audit`, `audit-status`
  and structured audit log lines;
- restricted read-only SQL endpoint (`POST /v1/sql`) over the published view,
  with single-statement/table allowlist, DDL/function refusal and a row cap;
- remote JWKS fetch at serve startup (`oidc_jwks_url`, HTTP), with startup
  fetch/parse and RS256 key selection;
- federation joins across three or more datasets (sequential equi-join chain on
  the `on` column, `inner`/`left`), keeping two-dataset behavior;
- non-materialized snapshot pages: rows are streamed per chunk while an
  incremental SHA-256 (`seed-libs/crypto`) hashes the body, with the checksum
  appended at the end and the same `page_max_bytes` refusal;
- SQL CRUD phases: `/v1/exec` (parameters, dialect check, CRUD, `RETURNING`),
  `/v1/batch` and `/v1/transaction`, interactive sessions, OpenAPI/docs, pg-api
  compatibility (`/pg/v1/query`) and mounted datasets for the SQL surface;
- domain handler beyond CRUD: `item.adjust` applies a signed price delta with
  idempotency, `expected_version`, `NEGATIVE_PRICE`, audit and offline/local
  support;
- E2E suites on Linux, Windows and macOS arm64 for the features above.
