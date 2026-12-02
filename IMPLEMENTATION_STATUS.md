# DBMesh — Implementation Status

- **Date:** 2026-12-02
- **Slice version:** 0.4
- **State:** executable vertical slice on Windows, Linux and macOS arm64;
  specification coverage is still partial

---

## 1. Delivered

### 1.1 `seed-libs/http` — Phase 0 P0-P5

- `http_response_headers` and `http_response_json`;
- response/request header validation;
- `http_target_path`, `http_target_query`, `http_query_value`,
  `http_url_decode`;
- `http_request_ipv4`/`http_request_ipv6` — HTTP client with method, headers,
  body, timeout and Content-Length;
- `http_tls_request_ipv4/ipv6[_with_ca]` — POST/headers/body over TLS with CA;
- chunked streaming above 10 MiB with per-route limits;
- rate-limit and CORS headers.

### 1.2 `seed-libs/net` — P5 portable DNS

- portable hostname resolution and explicit resolver lists;
- IPv4/IPv6 connect/listen with timeouts.

### 1.3 `seed-libs/sqlite`

- SQLite open/read-only/exec/query with typed parameters.

### 1.4 DBMesh

- provider with its own HTTP dispatcher;
- consumer CLI;
- `dbmesh/manifest/v1` with the `items` dataset and configured generic
  datasets;
- Bearer/API-key auth; `access=public` allows anonymous reads under rate limit;
- OIDC JWT auth alongside the API key: HS256, RS256 with a PEM public key or a
  JWKS RSA key, validating issuer, audience, expiry and signature;
- per-dataset row/column policies: `expose_column` allowlist and
  `tenant_column`/`tenant_value` filter enforced on schema, snapshot, changes
  and query; policy datasets are read-only;
- consumer `status` (cursor, watermark, provider feed lag, rows, outbox),
  `verify` (sync state, cursor order, sink schema, provider reachability) and
  `compact` (prune acked outbox rows), with `feed_watermark` in `/v1/metrics`;
- structured JSON logs per request (provider and registry) and per sync
  (consumer), with request id, operation id, route, status and latency;
- offline outbox statuses `offline_pending`, `syncing`, `confirmed`, `rejected`,
  `expired` and `needs_review`, with `outbox-add-ttl` deadlines, expiry before
  flush and provider rejections preserved for review;
- configurable alerts (`alert_outbox_pending`, `alert_outbox_dead`,
  `alert_outbox_needs_review`, `alert_lag`, `alert_feed_expiry_seconds`) exposed
  in `/v1/metrics` and `status`, with structured alert log lines;
- `local-write` applying the local record and outbox enqueue in one SQLite
  transaction, with duplicate replay, event-id conflict and rollback failure
  semantics;
- offline grant value limits (`max_value`, `max_total_value`), enforced against
  the event payload value with `GRANT_VALUE_REQUIRED`,
  `GRANT_VALUE_EXCEEDED` and `GRANT_TOTAL_VALUE_EXCEEDED`, plus provider-level
  caps;
- contingency audit: `grant.issued`, `grant.used`, `grant.rejected` on the
  provider and `offline.start`/`offline.end` on the consumer, stored in
  `dbmesh_audit`, exposed by `/v1/audit`, `audit` and `audit-status`, with
  structured audit log lines;
- `POST /v1/sql` read-only SQL over the published view, with single-statement,
  table allowlist, DDL/DML/function/comment refusal and a `sql_max_rows` cap;
- remote JWKS fetching (`oidc_jwks_url`, HTTP) at serve startup, with RSA key
  selection and clear startup failure logging;
- signed manifest (HMAC-SHA256/Ed25519) and consumer verification, with
  `require_manifest_signature`;
- public discovery at `/.well-known/dbmesh.json`;
- chunked snapshot with SHA-256 batch checksum and incremental change feed;
- provider sources and consumer sinks on SQLite, PostgreSQL, MySQL and MariaDB;
- central-first operations with idempotency (`POST /v1/operations`) on all
  sources, backed by a transactional idempotency table;
- SQL CRUD: `/v1/exec` with `?`/`$n` parameters, dialect check, CRUD and
  `RETURNING` on SQLite/PostgreSQL; `/v1/batch` and `/v1/transaction`;
  interactive sessions (held connection, mid-session visibility, `SESSION_BUSY`);
  `/openapi.json`, `/docs` and pg-api `/pg/v1/query`;
  mounted datasets for the SQL surface (`mount=`, `/v1/datasets/<ds>/*`);
- domain handler `item.adjust` (signed price delta) with idempotency,
  `expected_version`, `NEGATIVE_PRICE`, audit and offline/local-write support;
- generic dataset operations `<dataset>.create/update/delete`, with
  `expected_version` and server-assigned versions;
- offline grants signed with HMAC-SHA256 or Ed25519 (`POST /v1/offline-grants`)
  and outbox ingestion on all sources;
- HMAC/Ed25519 per-event signatures with length-prefixed canonicalization,
  verified on all sources; tampered/missing events rejected;
- `require_event_signature` also enforces signatures on online batches;
- outbox with lease (`inflight`), exponential retry, `next_attempt_ms`,
  `outbox_max_attempts` and dead-letter with `last_error`;
- metadata-only registry/index: manifest crawl, providers, datasets, search and
  per-dataset query;
- read-only query federation: `POST /v1/query` on the provider and
  `POST /v1/registry/query` on the registry, with column/operator whitelist,
  row merge, global limit, `sources` and `errors`;
- schema evolution: `GET /v1/datasets/items/schema`, `schema_version` in the
  manifest/registry, configurable columns, add/rename/drop propagated to the
  consumer and registry with non-destructive sink migration;
- mTLS at provider/registry through `dbmesh-tls-proxy`: server certificate,
  client CA and required client certificate;
- per-identity rate limiting with a configurable window, 429, `Retry-After` and
  `X-RateLimit-*`; CORS with preflight, `*`/exact origin and allowed headers;
- observability: `/v1/ready` and `/v1/registry/ready` with dependency status;
  `/v1/metrics` and `/v1/registry/metrics` with requests/routes/latency,
  watermark, queries, providers/lag, datasets and outbox counters;
- portable wall clock in `seed-libs/time` (`time_now_ms`) with `clock_epoch_ms`
  in the compiler; grants and timestamps use real epoch time on
  Windows/Linux/macOS and survive restarts;
- registry trust/ranking: per-provider `trust`, `rank`, `min_trust` filter and
  ordering by trust;
- federation pushdown/join/aggregation: per-alias filters/columns/limit,
  `inner`/`left` join, `count`/`sum` with `group_by` and `pushdown` metadata;
- multi-dataset joins: three or more datasets are equi-joined sequentially on the
  `join.on` column with `inner`/`left` semantics;
- streaming SHA-256 (`sha256_stream_*`) in `seed-libs/crypto`, used to stream
  snapshot rows without materializing the page while keeping the batch checksum;
- local outbox with retry and idempotent ingestion;
- per-route `page_max_bytes` and consumer `response_max_bytes`;
- per-table CDC: `<table>_change_log` plus `<table>_cdc_*` triggers on SQLite,
  PostgreSQL and MySQL/MariaDB, cursor over `seq`;
- generic datasets: `dataset`, `table`, `role`, `access`, `write_mode`,
  `primary_key` and `column`, with their own manifest, schema, snapshot, query,
  registry and federation;
- generic central-first writes, grants and outbox with an allowlist per
  operation;
- snapshot/change SHA-256 checksums with consumer verification and
  `require_batch_checksum`;
- commands:
  - `serve CONFIG`
  - `sync PORT SINK TOKEN`
  - `sync-config CONFIG`
  - `sync-daemon CONFIG`
  - `dump-config CONFIG`
  - `seed DB`
  - `seed-large DB`
  - `mutate DB`
  - `dump SINK`
  - `count SINK`
  - `post PORT TOKEN BODY`
  - `outbox-post PORT TOKEN BODY`
  - `operate PORT TOKEN BODY`
  - `grant-issue PORT TOKEN GRANT_ID`
  - `outbox-add SINK ID`
  - `outbox-pending SINK`
  - `outbox-flush PORT SINK TOKEN`
  - `inbox-count DB`.

### 1.5 Executable tests

- `tests/e2e.ps1` — Windows;
- `tests/e2e.sh` — Linux and macOS (ephemeral port);
- `tests/stream-e2e.ps1`/`stream-e2e.sh` — authenticated snapshot >10 MiB and
  `page_max_bytes` refusal;
- `tests/postgres-e2e.sh`, `tests/mysql-e2e.sh`;
- `tests/postgres-ops-e2e.sh`, `tests/mysql-ops-e2e.sh` — operations,
  transactional idempotency, signed grants, per-event signatures and outbox;
- `tests/outbox-lease-e2e.sh` — lease, retry/backoff and dead-letter against
  SQLite, PostgreSQL and MySQL;
- `tests/registry-e2e.sh` — registry, update and dataset query on the
  metadata-only registry;
- `tests/query-federation-e2e.sh` — read-only federated query, cross-provider
  filters, limit and authentication;
- `tests/schema-evolution-e2e.sh` — column add, rename and drop through
  provider, consumer and registry;
- `tests/mtls-e2e.sh` — CA, server certificate, accepted client, missing
  certificate and wrong-CA client rejected;
- `tests/rate-limit-cors-e2e.sh` — 429, limit headers, preflight and restricted
  CORS;
- `tests/federation-join-e2e.sh` — trust/rank, min_trust, inner/left join,
  pushdown, count/sum and group_by;
- `tests/grant-clock-e2e.ps1` — epoch wall clock and expired grant after a
  provider restart on Windows;
- `tests/mariadb-e2e.sh` — MariaDB 11 provider and consumer, central-first
  operation, CDC and sink;
- `tests/edge-placement-e2e.sh` / `.ps1` — synced mirror serving an `edge`
  manifest, read-only snapshot/query, empty feed and write `501`;
- `tests/cdc-e2e.sh` (SQLite/PostgreSQL/MySQL) and `cdc-e2e.ps1` — triggers,
  change-log sequence, upsert/update/delete and no replay;
- `tests/daemon-e2e.sh` / `.ps1` — daemon with repeated cycles, mutation during
  the run and incremental apply;
- `tests/ed25519-e2e.sh` / `.ps1` — Ed25519 grants and events, wrong key,
  tampered grant and consumer-signed outbox;
- `tests/observability-e2e.sh` — request/route/latency metrics, readiness with
  an unavailable source, watermark/queries, providers/lag and outbox;
- `tests/postgres-sink-e2e.sh`, `tests/mysql-sink-e2e.sh`;
- `tests/generic-dataset-e2e.sh` — configured `catalog` dataset, `reference`
  manifest, snapshot/query, feed, registry and federation;
- `tests/generic-cdc-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — per-table
  change log/triggers, insert/update/delete and no replay;
- `tests/generic-write-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` —
  central-first operations on a generic dataset, idempotency,
  `expected_version`, delete, CDC, offline grant, allowlist and event limit;
- `tests/manifest-signature-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` —
  HMAC/Ed25519 manifest signature, sync with the right key, wrong key, missing
  manifest and `require_manifest_signature`;
- `tests/public-read-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — public
  discovery, anonymous reads with `access=public`, 429 with `Retry-After`,
  write/metrics 401 and closed authenticated datasets;
- `tests/checksum-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — batch checksum
  covers the body, corrupted snapshot rejected, `require_batch_checksum`, and
  backward-compatible batches without checksum;
- `tests/oidc-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — API key and OIDC
  JWT paths, HS256/RS256 PEM/JWKS, array audience, expired token, wrong
  issuer/audience, tampered signature and JWT-authenticated write;
- `tests/policy-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — column allowlist,
  tenant row filter on manifest/schema/snapshot/changes/query, hidden column
  rejection, two tenants, unfiltered provider, filtered consumer sync and
  read-only enforcement;
- `tests/consumer-tools-e2e.sh` and `.ps1` — status before/after sync, feed lag
  after a provider mutation, verify success and failure (missing state, cursor
  ahead of watermark, missing sink column), outbox counts and compact;
- `tests/structured-logs-e2e.sh` and `.ps1` — provider JSON log fields and
  request-id echo, generated ids, operation id, 429 log, consumer success log,
  and consumer error log;
- `tests/offline-status-e2e.sh` and `.ps1` — pending → syncing → confirmed,
  future-deadline pending, provider rejection into `needs_review` (counted in
  `status`, shown by `outbox-show`, preserved by `compact`) and expired rows
  (not sent);
- `tests/alerts-e2e.sh` and `.ps1` — lag/feed-expiry before sync, outbox pending,
  dead (expired), needs_review and provider `/v1/metrics` alerts, each
  triggering and clearing, plus the structured alert log line;
- `tests/local-write-e2e.sh` and `.ps1` — atomic commit, duplicate replay,
  event-id conflict, invalid payload, forced outbox failure rolling back the
  record, update/delete and replay after flush;
- `tests/grant-value-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — per-event
  limit, cumulative limit, missing/invalid value, provider caps, accepted
  values, tampered limit and `used_value` accounting;
- `tests/audit-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — issuance audit and
  `/v1/audit`, `grant.used`, `grant.rejected`, audit log lines, consumer
  start/end markers, active grant status and the audit listing;
- `tests/sql-view-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — valid SELECT
  with literals/order/limit, clamps, anonymous rejection and refusal of
  DELETE, internal tables, multiple statements, functions and joins;
- `tests/oidc-jwks-url-e2e.sh` (SQLite/PostgreSQL/MySQL) and `.ps1` — remote
  JWKS fetch, valid remote key, tampered/other key rejection, unavailable URL
  and 404 URL with the API key still working.

Scenarios: snapshot, incremental feed, update/insert/delete, 401, POST JSON,
confirmed/idempotent/conflicting operation, replication, issued grant,
authorized offline batch, tampered grant rejected, outbox retry, >10 MiB
streaming and per-route limit.

---

## 2. Evidence

### Windows

```text
pwsh -File tests/e2e.ps1                    => ok
pwsh -File tests/cdc-e2e.ps1                => ok
pwsh -File tests/daemon-e2e.ps1             => ok
pwsh -File tests/edge-placement-e2e.ps1     => ok
pwsh -File tests/ed25519-e2e.ps1            => ok
pwsh -File tests/generic-cdc-e2e.ps1        => ok
pwsh -File tests/generic-write-e2e.ps1      => ok
pwsh -File tests/manifest-signature-e2e.ps1 => ok
pwsh -File tests/public-read-e2e.ps1        => ok
pwsh -File tests/checksum-e2e.ps1           => ok
pwsh -File tests/oidc-e2e.ps1               => ok
pwsh -File tests/policy-e2e.ps1             => ok
pwsh -File tests/consumer-tools-e2e.ps1     => ok
pwsh -File tests/structured-logs-e2e.ps1    => ok
pwsh -File tests/offline-status-e2e.ps1     => ok
pwsh -File tests/alerts-e2e.ps1             => ok
pwsh -File tests/local-write-e2e.ps1        => ok
pwsh -File tests/grant-value-e2e.ps1        => ok
pwsh -File tests/audit-e2e.ps1              => ok
pwsh -File tests/sql-view-e2e.ps1           => ok
pwsh -File tests/oidc-jwks-url-e2e.ps1      => ok
```

### Linux

```text
bash tests/e2e.sh
bash tests/cdc-e2e.sh sqlite|postgres|mysql
bash tests/mariadb-e2e.sh
bash tests/generic-dataset-e2e.sh
bash tests/generic-cdc-e2e.sh sqlite|postgres|mysql
bash tests/generic-write-e2e.sh sqlite|postgres|mysql
bash tests/manifest-signature-e2e.sh sqlite|postgres|mysql
bash tests/public-read-e2e.sh sqlite|postgres|mysql
bash tests/checksum-e2e.sh sqlite|postgres|mysql
=> ok
```

### macOS arm64

```text
bash tests/e2e.sh
bash tests/generic-dataset-e2e.sh
bash tests/generic-cdc-e2e.sh sqlite
bash tests/generic-write-e2e.sh sqlite
bash tests/manifest-signature-e2e.sh sqlite
bash tests/public-read-e2e.sh sqlite
=> ok
```

### SQL CRUD (five phases)

```text
bash tests/sql-crud-e2e.sh sqlite   => ok (sqlite sql-crud)
bash tests/sql-crud-e2e.sh postgres => ok (postgres sql-crud)
bash tests/sql-crud-e2e.sh mysql    => ok (mysql sql-crud)
pwsh -File tests/sql-crud-e2e.ps1   => ok
```

Covers /v1/exec (parameters, dialect, CRUD, RETURNING, WHERE guard, dangerous
functions, multiple statements), /v1/batch and /v1/transaction with rollback,
interactive sessions (mid-session visibility, commit, rollback, expiry, SESSION_BUSY),
OpenAPI/docs, pg-api /pg/v1/query, write/read-only and policy
guards, and dataset mounts. Linux (SQLite/PostgreSQL/MySQL), Windows and
macOS arm64 are green. The SQL CRUD block is kept at the end of `main.sd`
because the seed-release macOS backend mislabels a data->code relocation
when it is emitted before the provider handlers.

### Domain handler `item.adjust`

```text
bash tests/item-adjust-e2e.sh sqlite   => ok (sqlite item-adjust)
bash tests/item-adjust-e2e.sh postgres => ok (postgres item-adjust)
bash tests/item-adjust-e2e.sh mysql    => ok (mysql item-adjust)
pwsh -File tests/item-adjust-e2e.ps1   => ok
```

`POST /v1/operations` with `type=item.adjust` applies a signed decimal delta to
the price, under the same idempotency and `expected_version` rules as CRUD. A
negative result is refused, the confirmation writes `operation.adjust`, and the
consumer `local-write` path understands the handler.

### Non-materialized snapshots

```text
bash tests/snapshot-stream-e2e.sh /root/seedlang/.build/seedc
=> ok (snapshot stream)
```

Rows are written as chunks while `sha256_stream_update` folds the body; the
checksum is appended after the closing brace. A test recomputes SHA-256 over the
body independently, checks the >10 MiB page and confirms the consumer syncs it.

### Multi-dataset federation

```text
bash tests/federation-multi-e2e.sh /root/seedlang/.build/seedc
=> ok
```

Three providers are joined on `id`: the inner join keeps only matching keys and
the left join keeps the missing key with a `null` for the third source.
Aggregation runs over the composite rows, and the pushdown reports all three
sources.

### Remote JWKS

```text
bash tests/oidc-jwks-url-e2e.sh sqlite   => ok (sqlite jwks-url)
bash tests/oidc-jwks-url-e2e.sh postgres => ok (postgres jwks-url)
bash tests/oidc-jwks-url-e2e.sh mysql    => ok (mysql jwks-url)
pwsh -File tests/oidc-jwks-url-e2e.ps1   => ok
```

`oidc_jwks_url` is fetched at startup; the RSA key is selected for RS256. A
valid remote key authenticates, a wrong/tampered key is rejected, and an
unavailable or 404 URL leaves JWTs rejected while the API key still works.

### Read-only SQL

```text
bash tests/sql-view-e2e.sh sqlite   => ok (sqlite sql-view)
bash tests/sql-view-e2e.sh postgres => ok (postgres sql-view)
bash tests/sql-view-e2e.sh mysql    => ok (mysql sql-view)
pwsh -File tests/sql-view-e2e.ps1   => ok
```

`POST /v1/sql` accepts one SELECT over the configured published table/view,
with string literals, WHERE/ORDER BY and a clamped limit. Multiple statements,
DDL/DML, comments, functions, joins, subqueries, quoted identifiers and other
tables are refused before execution.

### Contingency audit

```text
bash tests/audit-e2e.sh sqlite   => ok (sqlite audit)
bash tests/audit-e2e.sh postgres => ok (postgres audit)
bash tests/audit-e2e.sh mysql    => ok (mysql audit)
pwsh -File tests/audit-e2e.ps1   => ok
```

The provider records `grant.issued`, `grant.used` and `grant.rejected`; the
consumer records `offline.start`/`offline.end`. `/v1/audit` and `audit` expose
the rows, `audit-status` reports active grants and counts, and every insert
emits a structured audit log line.

### Grant value limits

```text
bash tests/grant-value-e2e.sh sqlite   => ok (sqlite grant-value)
bash tests/grant-value-e2e.sh postgres => ok (postgres grant-value)
bash tests/grant-value-e2e.sh mysql    => ok (mysql grant-value)
pwsh -File tests/grant-value-e2e.ps1   => ok
```

Grants carry `max_value` and `max_total_value` in cents internally. Ingestion
parses the payload `price`/`value`, rejects missing or invalid values when a
limit is set, enforces the per-event cap and accumulates `used_value` for the
cumulative cap. Provider-level caps clamp issued grants, and tampering with a
limit invalidates the grant signature.

### Atomic local write

```text
bash tests/local-write-e2e.sh /root/seedlang/.build/seedc
=> ok (local write)

pwsh -File tests/local-write-e2e.ps1
=> ok
```

`local-write` commits the record change and the outbox row together. A forced
outbox insert failure rolls the record back, replay with the same event id is a
no-op duplicate, and the same id with a different payload fails with
`EVENT_ID_CONFLICT`.

### Alerts

```text
bash tests/alerts-e2e.sh /root/seedlang/.build/seedc
=> ok (alerts)

pwsh -File tests/alerts-e2e.ps1
=> ok
```

Thresholds cover outbox pending/dead/needs_review, feed lag and feed expiry.
`status` and `/v1/metrics` expose the active `alerts` array; each active alert
emits a JSON log line. Alerts clear when the value drops below the threshold or
a new sync refreshes the feed age.

### Offline statuses

```text
bash tests/offline-status-e2e.sh /root/seedlang/.build/seedc
=> ok (offline statuses)

pwsh -File tests/offline-status-e2e.ps1
=> ok
```

`outbox-add` starts as `offline_pending`, `outbox-claim` moves to `syncing`,
`outbox-flush` acks to `confirmed`, provider rejection becomes terminal
`needs_review` (the local record is kept, `compact` skips it), and
`outbox-add-ttl` rows past their deadline become `expired` and are skipped by
flush.

### Structured logs

```text
bash tests/structured-logs-e2e.sh /root/seedlang/.build/seedc
=> ok (structured logs)

pwsh -File tests/structured-logs-e2e.ps1
=> ok
```

Provider and registry log one JSON line per request (`request_id`, `route`,
`status`, `latency_ms`, `dataset`, `operation_id`). The consumer logs one line
per sync with `cursor`, `watermark`, `latency_ms` and an error code on failure.

### Consumer status, verify and compact

```text
bash tests/consumer-tools-e2e.sh /root/seedlang/.build/seedc
=> ok (consumer tools)

pwsh -File tests/consumer-tools-e2e.ps1
=> ok
```

`status` reports cursor, local watermark, provider feed watermark, lag, rows and
outbox counts. `verify` fails on a missing state, a cursor ahead of the
watermark, or a sink missing a published column. `compact` removes acked outbox
rows and leaves pending/inflight/dead entries.

### Row and column policies

```text
bash tests/policy-e2e.sh sqlite   => ok (sqlite policy)
bash tests/policy-e2e.sh postgres => ok (postgres policy)
bash tests/policy-e2e.sh mysql    => ok (mysql policy)
pwsh -File tests/policy-e2e.ps1   => ok
```

A provider with `expose_column`/`tenant_column`/`tenant_value` publishes only
the allowed columns and rows for that tenant. Snapshot, changes and query hide
other tenants and hidden columns; the consumer syncs only the visible subset.
Policy datasets are read-only and must expose `id` and `version`.

### OIDC

```text
bash tests/oidc-e2e.sh sqlite   => ok (sqlite oidc)
bash tests/oidc-e2e.sh postgres => ok (postgres oidc)
bash tests/oidc-e2e.sh mysql    => ok (mysql oidc)
pwsh -File tests/oidc-e2e.ps1   => ok
```

The provider accepts `Authorization: Bearer <API key>` or a JWT signed with
HS256 (shared secret), RS256 (PEM public key) or RS256 (JWKS file). It rejects
expired tokens, wrong issuer/audience and tampered signatures with 401, and
accepts JWT-authenticated writes.

### Batch checksums

```text
bash tests/checksum-e2e.sh sqlite   => ok (sqlite checksum)
bash tests/checksum-e2e.sh postgres => ok (postgres checksum)
bash tests/checksum-e2e.sh mysql    => ok (mysql checksum)
pwsh -File tests/checksum-e2e.ps1   => ok
```

The provider appends `"checksum"` to every snapshot/change body. The consumer
recomputes SHA-256 over the body without that field; a corrupted batch fails
with `BATCH_CHECKSUM_INVALID` before touching the sink. A proxy that mutates a
row or strips the checksum proves both the rejection and the
`require_batch_checksum` path.

### Public reads and discovery

```text
bash tests/public-read-e2e.sh sqlite|postgres|mysql => ok
pwsh -File tests/public-read-e2e.ps1                => ok
```

`/.well-known/dbmesh.json` answers without a token; `access=public` opens
manifest/schema/snapshot/changes/query under rate limit while
operations/metrics stay 401.

### Manifest signatures

```text
bash tests/manifest-signature-e2e.sh sqlite|postgres|mysql => ok
pwsh -File tests/manifest-signature-e2e.ps1                => ok
```

Wrong keys fail with `MANIFEST_SIGNATURE_INVALID`; requiring a signature without
one fails with `MANIFEST_SIGNATURE_REQUIRED`/`UNAVAILABLE`.

### Generic dataset writes

```text
bash tests/generic-write-e2e.sh sqlite|postgres|mysql => ok
pwsh -File tests/generic-write-e2e.ps1                => ok
```

A `catalog` dataset with `write_mode=central-first` accepts
`catalog.create/update/delete`, enforces idempotency and `expected_version`,
writes the matching CDC entry and issues per-operation offline grants.

### PostgreSQL/MySQL/MariaDB

```text
bash tests/postgres-ops-e2e.sh
bash tests/mysql-ops-e2e.sh
bash tests/mariadb-e2e.sh
=> ok
```

---

## 3. Pending

### DBMesh

- additional bespoke domain handlers beyond `item.*`/`<dataset>.*`;

- federation subqueries and arbitrary SQL (joins are an equi-join chain);
- databases beyond SQLite, PostgreSQL, MySQL and MariaDB;

### HTTP(S)

- no pending items in the MVP gates and hardening.

The Phase 0 P0-P5 gates are complete.
