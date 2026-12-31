# DBMesh — Technical Specification

- **Product:** DBMesh
- **Document:** Technical Specification
- **Version:** 0.1
- **Status:** draft for review
- **Date:** 2026-12-02
- **PRD:** `PRD.md`
- **Blocking prerequisite:** `HTTP_STACK_PREREQUISITES.md`
- **MVP scope:** SQLite, MySQL and PostgreSQL
- **Out of MVP:** Ridge and other databases

---

## 1. Objective

Define the architecture, protocol, data models, APIs, security rules and
implementation plan for DBMesh in Seed.

DBMesh has two sides:

- **Provider**: publishes datasets from a source database.
- **Consumer**: subscribes to datasets and keeps a local replica/cache.

The default path is **central-first**. Writing locally before the central
database exists only as **authorized offline contingency**.

---

## 2. Design principles

1. **Do not replace the source database.** DBMesh is a contract, access
   and synchronization layer.
2. **Central-first by default.** The central database is the source of truth.
3. **Reference read-only.** Reference data does not accept writes from
   external consumers.
4. **Offline is the exception.** Only with grant, allowlist, limits and auditing.
5. **Common SQL, not proprietary SQL.** A canonical subset is the contract.
6. **Snapshot + feed.** Every replica is built from a consistent base and
   ordered increments.
7. **Idempotency in everything.** The network is at-least-once; the effect is exactly-once.
8. **No 2PC by default.** Central coordination or ownership by key.
9. **No global sharding in the MVP.** The “shard” is the dataset/owner.
10. **Reusable libs go to `seed-libs`.** DBMesh does not duplicate
    generic primitives.

---

## 3. Seed implementation constraints

The specification assumes the current subset of the language and the
`seed-libs` ecosystem.

### 3.1 Relevant limitations

- No traits, generics or first-class functions.
- No conditional imports per platform.
- Structs do not accept a `bytes` or `f64` field in the current compiler.
- Nested lists (`List[List[T]]`) are not supported; use a flat list.
- Functions do not return `bytes` freely; return a local variable or a call.
- FFI: up to 6 arguments, types `int`/`bool`/`ptr T`; no callbacks, varargs,
  structs by value or floats.
- Windows does not offer `peek8`/`poke8`.
- There is no portable `sleep`; continuous scheduling must use the operating
  system or a future timer.

### 3.2 Architectural consequences

- The provider and the consumer will be **per-adapter binaries** in the MVP, for example:
  - `dbmesh-provider-sqlite`
  - `dbmesh-provider-mysql`
  - `dbmesh-provider-postgres`
  - `dbmesh-consumer-sqlite`
  - `dbmesh-consumer-mysql`
  - `dbmesh-consumer-postgres`
- All protocol, manifest, sync and outbox live in shared libs.
- There will be no polymorphic runtime dispatch; the adapter is chosen at
  build/entry time.
- `sync` will be one-shot; `follow` will be the same command scheduled by
  cron/systemd/Task Scheduler in the MVP. A continuous daemon is left for after a
  portable timer.
- Blobs use hexadecimal in the MVP, aligned with the `db` package; base64 can be
  negotiated later.
- Floats and decimals use exact text, aligned with `DbValue`.
- The current HTTP(S) stack is static and GET-only; the DBMesh API depends on
  improvements in `seed-libs/http`, `http_tls`, `net` and `tls`, described in
  `HTTP_STACK_PREREQUISITES.md`.

---

## 4. Architecture

```text
                    ┌──────────────────────────┐
                    │ Registry/Index (phase 4) │
                    │  metadata-only crawl     │
                    └────────────┬─────────────┘
                                 │ manifest
                                 ▼
┌──────────────────┐    ┌──────────────────────┐    ┌──────────────────────┐
│ Source database  │    │ DBMesh Provider      │    │ DBMesh Consumer      │
│ SQLite/MySQL/PG  │◄──►│ manifest/query/      │◄──►│ resolve/subscribe/   │
│                  │    │ snapshot/feed/auth   │    │ apply/outbox/status  │
└──────────────────┘    └──────────────────────┘    └──────────┬───────────┘
                                                               │
                                                               ▼
                                                    ┌──────────────────────┐
                                                    │ Local database       │
                                                    │ SQLite/MySQL/PG      │
                                                    └──────────────────────┘
```

### 4.1 Provider

- runs alongside the source database (sidecar, systemd, Windows service or
  local process);
- uses a read-only credential to read datasets;
- uses a separate, scoped credential for central operations;
- exposes manifest, query, snapshot, changes, operations, outbox, grants and health;
- applies auth, rate limit, resource limits and SQL gate;
- does not expose database credentials to the consumer.

### 4.2 Consumer

- resolves `dbmesh://...` to endpoint + manifest;
- verifies the signature;
- downloads snapshot and feed;
- applies to the local database;
- keeps cursor/watermark;
- keeps a local outbox for authorized contingency;
- sends central operations;
- exposes status/errors;
- can be a CLI, daemon, library or ETL job.

### 4.3 Registry/Index

- optional in the MVP;
- reads public manifests;
- indexes metadata only: name, description, public schema, tags, endpoint,
  license and version;
- never indexes private data.

---

## 5. Data roles and write modes

### 5.1 `reference`

```json
{
  "role": "reference",
  "source_of_truth": "publisher",
  "write_mode": "none",
  "access": "public | authenticated"
}
```

- updated only by the publisher;
- the consumer only reads/replicates;
- the provider does not expose a write endpoint for the dataset;
- the source database must use a read-only user.

### 5.2 `production`

```json
{
  "role": "production",
  "source_of_truth": "central",
  "write_mode": "central-first",
  "access": "authenticated"
}
```

- write via domain operation;
- central commit before confirmation;
- consumers receive a replica/cache via feed;
- no arbitrary write SQL.

### 5.3 `edge`

```json
{
  "role": "edge",
  "source_of_truth": "local-for-authorized-ops",
  "write_mode": "central-first",
  "offline": {
    "mode": "authorized-fallback",
    "requires_grant": true
  }
}
```

- normal: central-first;
- exception: authorized local contingency;
- unauthorized operations fail or remain pending.

### 5.4 Commit modes

| Mode | Finalization | Offline | Use |
|---|---|---|---|
| `central-first` | central | no | default |
| `online-only` | central/external | no | card, fiscal, uniqueness |
| `offline-authorized` | local with grant | yes | cash sale, POS |
| `owner-final` | key owner node | per owner | stock per store |
| `reservation` | central reserves | no for reserving | global stock |
| `reference` | publisher | n/a | CNPJ/CEP |

---

## 6. Repositories, packages and reuse

### 6.1 `seed-libs` — reusable

Already existing and in use:

- `db` — `DbValue`, `DbResult`, accessors;
- `sqlite`, `mysql`, `postgres` — drivers;
- `http` — HTTP server/client;
- `json` — parser/serializer;
- `net` — TCP/IP, limited DNS;
- `crypto` — SHA-256, HMAC-SHA256;
- `text` — base64, hex, splits, int parse;
- `cli`, `fs`, `log`, `tls`.

Blocking prerequisite — improvements to `http`/`http_tls`:

- responses with headers/JSON;
- connection primitives (target/path/query/url);
- HTTP client with method/headers/body;
- generic HTTPS client and server;
- configurable limits, streaming/pagination;
- portable DNS resolution (or an explicit IP-only decision in the MVP).

Details and gates: `HTTP_STACK_PREREQUISITES.md`.

Proposed new packages:

| Package | Responsibility | Reusable by |
|---|---|---|
| `sqlcore` | conservative tokenizer/SQL gate, read-only classification, referenced tables, parameters | DBMesh, SQL tools, HTTP gateways |
| `dbschema` | canonical types, dataset schema, PG/MySQL/SQLite mapping | drivers, migrators, ETL |
| `dbfeed` | `Cursor`, `Watermark`, `Change`, `SnapshotPage`, encode/decode | any replicator/CDC |
| `dboutbox` | record, states, retry/backoff, lease, idempotency key | DBMesh, offline apps, ETL |
| `auth` | API key hash/compare, Bearer, HMAC request, scopes | HTTP gateways, services |
| `ids` | UUIDv7/ULID, generation and parse | DBMesh, apps |
| `time` | epoch ms, RFC3339 UTC, parse/format | DBMesh, logs, APIs |

MVP priority:

1. `sqlcore`
2. `dbschema`
3. `dbfeed`
4. `dboutbox`
5. `auth`
6. `ids` + `time`

`retry/backoff` can start inside `dboutbox` and be extracted later.

### 6.2 `dbmesh` — product

Suggested structure:

```text
dbmesh/
  seed.toml
  PRD.md
  TECHNICAL_SPEC.md
  libs/
    protocol/        # models, routes, manifest, errors
    manifest/        # signing, verification, schema
    provider/        # dispatcher, auth, rate limit, SQL gate
    consumer/        # resolver, sync, apply, outbox
    registry/        # metadata-only index
  apps/
    provider-sqlite/
    provider-mysql/
    provider-postgres/
    consumer-sqlite/
    consumer-mysql/
    consumer-postgres/
    cli/
  tests/
    unit/
    integration/
    fixtures/
```

The DBMesh protocol is product-specific. Generic primitives live in
`seed-libs`; DBMesh does not create internal copies of `http`, `json`, `crypto`,
`db` or the drivers.

### 6.3 Build dependencies

Each binary declares its local dependencies in `seed.toml`:

```toml
[dependencies]
db = "../../seed-libs/db"
sqlcore = "../../seed-libs/sqlcore"
dbschema = "../../seed-libs/dbschema"
dbfeed = "../../seed-libs/dbfeed"
dboutbox = "../../seed-libs/dboutbox"
auth = "../../seed-libs/auth"
http = "../../seed-libs/http"
json = "../../seed-libs/json"
postgres = "../../seed-libs/postgres"
```

In the installed project, `seed-libs` is a pinned git dependency (`v0.1.1`):
`seed pkg resolve` fetches it into `src/deps/seedlibs` and `seed.lock` pins
every file hash (`src/deps/` is ignored by git; `seed.lock` is committed).

---

## 7. Canonical model

### 7.1 Types

| Canonical type | Semantics | JSON representation |
|---|---|---|
| `null` | absence | `null` |
| `bool` | boolean | `true/false` |
| `int64` | 64-bit integer | number |
| `decimal` | exact decimal | string |
| `float64` | IEEE-754 | string |
| `text` | UTF-8 | string |
| `timestamp` | UTC RFC3339 | string |
| `date` | civil date | string `YYYY-MM-DD` |
| `uuid` | UUID | string |
| `json` | canonical JSON | object/array/value |
| `bytea` | bytes | lowercase hex in the MVP |

### 7.2 Mapping per database

| Canonical | PostgreSQL | MySQL | SQLite |
|---|---|---|---|
| int64 | int2/int4/int8 | tiny/small/int/bigint | INTEGER |
| decimal | numeric | decimal | NUMERIC/TEXT |
| float64 | float4/float8 | float/double | REAL |
| bool | bool | tinyint(1) | INTEGER 0/1 |
| text | text/varchar/char | char/varchar/text | TEXT |
| timestamp | timestamp/timestamptz | datetime/timestamp | TEXT ISO |
| date | date | date | TEXT ISO |
| uuid | uuid | char(36) | TEXT |
| json | json/jsonb | json | TEXT |
| bytea | bytea | blob/binary | BLOB |

Rules:

- `decimal`, `float64`, `timestamp`, `date`, `uuid` and `json` travel as text;
- `bytea` travels as hex in the MVP;
- `DbValue` keeps kinds `0 null / 1 int / 2 float / 3 text / 4 blob`;
- `dbschema` is separate from `DbValue`: schema is contract, value is cell.

---

## 8. Manifest and discovery

### 8.1 Discovery

```text
GET /.well-known/dbmesh.json
```

```json
{
  "dbmesh": "0.1",
  "name": "acme.example/catalog",
  "api": "https://db.acme.example/v1",
  "manifest": "https://db.acme.example/v1/manifest",
  "manifest_sha256": "...",
  "key_id": "k1"
}
```

Optional fallback: a DNS `TXT`/`SVCB` record `_dbmesh.acme.example` pointing to
the `.well-known` or directly to endpoint + hash.

### 8.2 Manifest

```json
{
  "schema": "dbmesh/manifest/v1",
  "name": "acme.example/catalog",
  "version": "2026-12-02T00:00:00Z",
  "datasets": [
    {
      "name": "cnpj.empresas",
      "version": 1,
      "role": "reference",
      "access": "public",
      "write_mode": "none",
      "primary_key": ["cnpj"],
      "columns": [
        {"name": "cnpj", "type": "text", "nullable": false},
        {"name": "razao_social", "type": "text", "nullable": true},
        {"name": "atualizado_em", "type": "timestamp", "nullable": true}
      ],
      "sync": {
        "snapshot": true,
        "feed": "poll",
        "retention_seconds": 2592000,
        "page_size": 1000
      },
      "limits": {
        "max_rows": 1000,
        "max_bytes": 1048576,
        "timeout_ms": 5000
      }
    }
  ]
}
```

### 8.3 Signature

MVP:

- `manifest.json` is served as exact bytes;
- `manifest.sig` contains HMAC-SHA256 in hex or base64;
- shared key over a secure channel;
- `key_id` identifies the key;
- the consumer verifies the bytes before parsing.

Phase 2:

- ECDSA P-256 or Ed25519 for public verification without a shared secret;
- key rotation and `kid`;
- manifest transparency.

Explicit MVP limitation: HMAC is not verifiable by untrusted third parties;
for multi-company public datasets, this is insufficient in the long term.

---

## 9. Authentication and authorization

### 9.1 MVP

- `Authorization: Bearer <api-key>` or `X-DBMesh-Key`.
- API key stored as SHA-256 in the provider; constant comparison.
- Scopes:
  - `dataset:read:<name>`
  - `dataset:write:<name>`
  - `offline:grant`
  - `admin`
- Account/tenant with allowed datasets, rate limit and max connections.
- TLS required outside loopback.

### 9.2 Batch signing

- `X-DBMesh-Key`, `X-DBMesh-Timestamp`, `X-DBMesh-Signature`;
- HMAC-SHA256 over method + path + timestamp + exact body;
- replay window (e.g. 5 min);
- outbox events can also be signed individually.

### 9.3 Phase 2

- OIDC/OAuth2;
- DPoP/mTLS;
- DID/Verifiable Credentials;
- per-device credentials;
- rotation and revocation.

### 9.4 Rules

- private datasets do not appear in the manifest;
- auth is applied at the provider, not at the client;
- tenant filters are server-side;
- errors do not distinguish “does not exist” from “no permission” when that would leak
  information;
- access logs do not include secrets or sensitive payload.

---

## 10. HTTP API

### 10.1 Provider

```text
GET  /.well-known/dbmesh.json
GET  /v1/manifest
GET  /v1/manifest.sig
GET  /v1/datasets
GET  /v1/datasets/{name}/schema
POST /v1/query
POST /v1/public/{name}/query
GET  /v1/datasets/{name}/snapshot
GET  /v1/datasets/{name}/changes
POST /v1/operations
POST /v1/outbox
POST /v1/offline-grants
GET  /v1/health
GET  /v1/status
```

### 10.2 Authenticated query

```json
{
  "dataset": "loja.42.catalogo",
  "sql": "select sku, nome, preco from catalogo where sku = ?",
  "params": ["ABC"],
  "options": {
    "max_rows": 100,
    "timeout_ms": 5000,
    "read_only": true
  }
}
```

Response:

```json
{
  "success": true,
  "data": {
    "columns": ["sku", "nome", "preco"],
    "rows": [["ABC", "Produto", "19.90"]],
    "row_count": 1,
    "watermark": "c:123",
    "as_of": "2026-12-02T00:00:00Z"
  },
  "error": null,
  "metadata": {
    "request_id": "...",
    "execution_time_ms": 4,
    "source": "dbmesh://loja.42/catalogo",
    "cache": "miss"
  }
}
```

### 10.3 Public query

No arbitrary SQL:

```json
{
  "columns": ["cnpj", "razao_social"],
  "filters": [
    {"column": "municipio", "op": "eq", "value": "SAO PAULO"}
  ],
  "order": [{"column": "razao_social", "dir": "asc"}],
  "limit": 100
}
```

The provider builds and executes the query internally against the published view.

### 10.4 Snapshot

```text
GET /v1/datasets/{name}/snapshot?watermark=...
```

The first call without `watermark` returns the current watermark and the first page.
Response:

```json
{
  "dataset": "cnpj.empresas",
  "watermark": "c:1000",
  "page": 1,
  "next_page": 2,
  "columns": [...],
  "rows": [...],
  "row_count": 1000,
  "checksum": "sha256:..."
}
```

- `page_size` limited by the manifest/config;
- the whole snapshot must be paginated;
- checksum per page and/or global.

### 10.5 Changes

```text
GET /v1/datasets/{name}/changes?cursor=...&limit=...
```

```json
{
  "dataset": "cnpj.empresas",
  "watermark": "c:1000",
  "retention_floor": "c:800",
  "next_cursor": "c:950",
  "has_more": true,
  "changes": [
    {
      "op": "upsert",
      "version": "v:950",
      "key": {"cnpj": "..."},
      "row": {"cnpj": "...", "razao_social": "..."}
    },
    {
      "op": "delete",
      "version": "v:951",
      "key": {"cnpj": "..."}
    }
  ]
}
```

- `SYNC_TOO_FAR_BEHIND` if cursor < retention_floor;
- `next_cursor` is opaque;
- `has_more` avoids an infinite loop;
- changes ordered by version/commit.

### 10.6 Central-first operations

```json
{
  "operation_id": "op-uuid",
  "dataset": "loja.42.pedidos",
  "type": "order.create",
  "expected_version": null,
  "payload": { "...": "..." }
}
```

Response:

```json
{
  "status": "confirmed",
  "operation_id": "op-uuid",
  "server_id": "...",
  "result": { "...": "..." }
}
```

Status: `confirmed`, `rejected`, `pending`, `duplicate`.

### 10.7 Outbox

```json
{
  "channel": "loja.42.sales",
  "device_id": "pdv-42",
  "grant_id": "og-123",
  "batch_id": "batch-uuid",
  "events": [
    {
      "event_id": "sale-uuid",
      "type": "sale.created",
      "sequence": 1042,
      "idempotency_key": "pdv-42:sale-uuid",
      "occurred_at": "2026-12-02T12:00:00Z",
      "payload": { "...": "..." },
      "signature": "..."
    }
  ]
}
```

Response per item:

```json
{
  "results": [
    {"event_id": "sale-uuid", "status": "applied", "server_id": "..."},
    {"event_id": "sale-2", "status": "duplicate", "server_id": "..."},
    {"event_id": "sale-3", "status": "rejected", "code": "PRICE_STALE",
     "retryable": false}
  ]
}
```

---

## 11. Provider — components

### 11.1 HTTP dispatch

The current `http` has static routes. DBMesh will implement its own dispatcher:

1. `http_read_request_with_limits`;
2. path/method parse;
3. auth;
4. rate limit;
5. route;
6. JSON response;
7. logging/metrics.

Do not add names to the language; use only `http`, `json`, `text`, etc.

### 11.2 Source adapter

Logical contract per adapter:

```text
source_open(config) -> handle
source_describe(dataset) -> Schema
source_query(dataset, sql, params, options) -> DbResult
source_snapshot(dataset, watermark, page, limit) -> SnapshotPage
source_changes(dataset, cursor, limit) -> ChangePage
source_watermark(dataset) -> string
source_health() -> Health
```

Since Seed has no traits, each adapter is a separate module/binary.

### 11.3 Read-only

- PostgreSQL: read-only user; `default_transaction_read_only=on`.
- MySQL: read-only user; `SET SESSION TRANSACTION READ ONLY`.
- SQLite: open with read-only flags; add `sqlite_open_readonly` to
  `seed-libs/sqlite` if necessary.

### 11.4 SQL gate

Responsibilities:

- strip comments;
- ensure a single statement;
- classify `SELECT`/`WITH`/DDL/DML;
- extract referenced tables/views;
- allow only published views;
- reject dangerous functions;
- impose `LIMIT` when absent;
- limit parameters, rows and bytes;
- deny `BEGIN/COMMIT/ROLLBACK`, `SET`, `COPY`, `VACUUM`, `ATTACH`, dangerous
  `PRAGMA` and equivalents per dialect.

MVP implementation in `seed-libs/sqlcore`:

- conservative tokenizer;
- no full SQL parser;
- if it cannot recognize safely, it rejects;
- bypass tests with comments, quotes, `;`, Unicode, `WITH`.

### 11.5 Rate limit and concurrency

- key: account + dataset + IP;
- fixed window or token bucket;
- connection and concurrent request limits;
- headers `X-RateLimit-Limit`, `Remaining`, `Reset`;
- 429 with `Retry-After`.

### 11.6 Limits

- max body;
- statement timeout;
- max rows/bytes;
- outbox batch;
- snapshot page size;
- number of parameters;
- JSON depth/size.

---

## 12. Consumer — components

### 12.1 Resolver

```text
resolve("dbmesh://acme.example/catalog")
  → GET https://acme.example/.well-known/dbmesh.json
  → GET manifest
  → verifies hash/signature
  → returns datasets + endpoint
```

Local manifest cache with TTL/ETag.

### 12.2 Sync

```text
sync(dataset):
  if cursor empty:
    snapshot()
  changes(cursor)
  apply()
  save_cursor()
```

### 12.3 Apply

Per page/batch:

1. `BEGIN`;
2. for each change:
   - `upsert` by key;
   - `delete` by key;
   - record the applied version;
3. update cursor/watermark;
4. `COMMIT`.

Idempotency:

- `upsert` by PK;
- idempotent `delete`;
- `_dbmesh_applied` table for versions;
- reapplication does not duplicate.

### 12.4 Sink adapter

Logical contract:

```text
sink_open(config)
sink_ensure_schema(dataset)
sink_begin()/commit()/rollback()
sink_upsert(dataset, row)
sink_delete(dataset, key)
sink_get_cursor(dataset)
sink_set_cursor(dataset, cursor)
sink_status(dataset)
```

Each sink is a separate binary/module in the MVP.

### 12.5 Local outbox

- `dbmesh_outbox` in the same local database;
- sale/record + outbox in the same transaction;
- send worker;
- lease and retry;
- status per event;
- dead-letter.

### 12.6 Follow

MVP:

- `dbmesh sync` one-shot;
- scheduling via cron/systemd/Task Scheduler;
- `follow` can be a repetition wrapper on the host.

Phase 2:

- continuous daemon with a portable timer.

---

## 13. Synchronization

### 13.1 Snapshot

- watermark `W` is captured at the start;
- pages are consistent with `W`;
- the consumer only starts the feed after applying the complete snapshot;
- on mid-way failure, it restarts or resumes per page (if page checkpointing is
  implemented).

### 13.2 Feed

- starts at `W`;
- advances via `next_cursor`;
- `has_more` controls pagination;
- cursor is persisted after local commit;
- expired feed → snapshot.

### 13.3 Watermark and cursor

- `watermark`: consistency position of the dataset;
- `cursor`: opaque consumer position;
- both are strings; the format belongs to the adapter/provider;
- the client does not interpret them, only persists and sends them.

### 13.4 Deletes

- prefer an explicit tombstone;
- `op=delete` with PK;
- if the dataset has no tombstones, document that deletes are not propagated
  or require soft delete.

### 13.5 Retention

- provider declares `retention_seconds`;
- `retention_floor`;
- if cursor < floor → `SYNC_TOO_FAR_BEHIND` (HTTP 410);
- consumer deletes the cursor and redoes the snapshot.

### 13.6 Checksums

- page and/or batch with SHA-256;
- verification before applying;
- checksum failure → retry; if persistent, alert.

---

## 14. Change capture

### 14.1 MVP: poll

Dataset contract:

- monotonic column (`version`, `updated_at`, `commit_id`);
- stable PK;
- tombstones for delete;
- index on the version column.

Typical query:

```sql
SELECT ... FROM view
WHERE version > ? AND version <= ?
ORDER BY version
LIMIT ?
```

Advantages: portable, read-only, simple.
Limitations: latency, scan load, deletes require a tombstone.

### 14.2 Phase 2: log/CDC

- PostgreSQL: logical replication/`pgoutput`;
- MySQL: binlog/CDC;
- SQLite: triggers/outbox or specific WAL tooling.

The `dbfeed` interface isolates the adapter; the consumer does not change.

### 14.3 Outbox as a feed source

For central datasets where the producer controls writes, a transactional outbox
is the most precise way to generate the feed.

---

## 15. Central-first writes

### 15.1 Flow

```text
client → POST /v1/operations
provider → validates auth/business
provider → BEGIN on the central database
provider → applies the operation
provider → records idempotency
provider → COMMIT
provider → confirmed response
```

### 15.2 Rules

- `operation_id` required and idempotent;
- response only after a durable commit;
- `online-only` operations are never accepted offline;
- business operations are implemented by handlers per dataset/type;
- no arbitrary write SQL;
- version conflict returns `CONFLICT` with the current state;
- central failure returns `pending` or an error, never local success.

### 15.3 Central idempotency

Table/concept:

```text
operation_id (PK)
account_id
type
request_hash
status
result
created_at
```

Resending with the same `operation_id` and the same payload → returns the previous result.
Different payload → conflict.

---

## 16. Authorized offline contingency

### 16.1 Grant

```json
{
  "grant_id": "og-123",
  "device_id": "pdv-42",
  "store_id": "loja-17",
  "allowed_operations": ["sale.cash", "time.punch"],
  "max_events": 500,
  "max_amount": 200000,
  "valid_from": "2026-12-02T00:00:00Z",
  "valid_until": "2026-12-03T00:00:00Z",
  "max_offline_seconds": 86400,
  "signature": "..."
}
```

### 16.2 Activation

- network/central failure;
- valid grant;
- operation in the allowlist;
- available limits;
- operator/manager authorization when required;
- record `contingency.started`.

### 16.3 Local transaction

```sql
BEGIN;
INSERT INTO sale (...);
INSERT INTO sale_item (...);
INSERT INTO dbmesh_outbox (...);
COMMIT;
```

### 16.4 Sending

- worker picks a `pending` batch;
- lease;
- signs;
- `POST /v1/outbox`;
- status per item;
- `acked`/retry/dead-letter;
- `contingency.ended` when drained.

### 16.5 Limits

- `max_events`;
- `max_amount`;
- `max_offline_seconds`;
- outbox size;
- when exhausted: block or require reconnection.

---

## 17. Local consumer metadata

Minimum tables/concepts:

```sql
_dbmesh_datasets(
  dataset TEXT PRIMARY KEY,
  version INTEGER,
  watermark TEXT,
  cursor TEXT,
  last_sync_at TEXT,
  status TEXT,
  error TEXT
)

_dbmesh_schema(
  dataset TEXT,
  column_name TEXT,
  type TEXT,
  nullable INTEGER,
  ordinal INTEGER
)

_dbmesh_applied(
  dataset TEXT,
  version TEXT,
  applied_at TEXT,
  PRIMARY KEY (dataset, version)
)

_dbmesh_outbox(
  event_id TEXT PRIMARY KEY,
  channel TEXT,
  device_id TEXT,
  grant_id TEXT,
  sequence INTEGER,
  idempotency_key TEXT,
  payload TEXT,
  status TEXT,
  attempts INTEGER,
  next_retry_at TEXT,
  last_error TEXT,
  created_at TEXT,
  acked_at TEXT,
  server_id TEXT
)

_dbmesh_grants(
  grant_id TEXT PRIMARY KEY,
  device_id TEXT,
  payload TEXT,
  valid_until TEXT,
  used_events INTEGER,
  used_amount INTEGER
)
```

Concrete DDL belongs to the adapter (SQLite/MySQL/PG), but the logical model is common.

---

## 18. Idempotency, ordering and retry

- `idempotency_key` unique per operation/event;
- `sequence` monotonic per device;
- server detects duplicates and gaps;
- retry with exponential backoff + jitter;
- attempt limit;
- dead-letter for unrecoverable errors;
- lease with expiry to recover a dead worker;
- ordering per device; parallelism between devices;
- business timestamps do not define order; the sequence does.

---

## 19. Schema evolution

- the manifest has a version;
- additive changes (new nullable/default column) are compatible;
- removal/renaming/type change requires a new dataset version;
- the consumer validates the schema before applying;
- if incompatible: `SCHEMA_INCOMPATIBLE`, does not corrupt data;
- explicit and recorded local migration;
- the provider may keep old versions during the transition.

---

## 20. Errors

Stable codes:

```text
UNAUTHORIZED
PERMISSION_DENIED
DATASET_NOT_FOUND
RATE_LIMITED
QUERY_ERROR
STATEMENT_TIMEOUT
FEED_EXPIRED
SYNC_TOO_FAR_BEHIND
SCHEMA_INCOMPATIBLE
OFFLINE_NOT_AUTHORIZED
OFFLINE_LIMIT_EXCEEDED
OPERATION_PENDING
OPERATION_REJECTED
CONFLICT
NEEDS_REVIEW
INTERNAL_ERROR
```

HTTP:

- 400 query/schema;
- 401 auth;
- 403 permission;
- 404 dataset;
- 408 timeout;
- 409 conflict;
- 410 expired feed;
- 429 rate limit;
- 500 internal.

Standard response:

```json
{
  "success": false,
  "data": null,
  "error": {
    "code": "SYNC_TOO_FAR_BEHIND",
    "message": "cursor is older than retention floor",
    "retryable": false
  },
  "metadata": {"request_id": "..."}
}
```

---

## 21. Configuration

### 21.1 Provider

```json
{
  "listen": "127.0.0.1:8580",
  "source": {
    "kind": "postgres",
    "dsn": "postgres://...",
    "read_only": true
  },
  "manifest": {
    "name": "acme.example/catalog",
    "key_id": "k1",
    "key_file": "/etc/dbmesh/manifest.key"
  },
  "accounts_file": "/etc/dbmesh/accounts.json",
  "limits": {
    "max_body_bytes": 1048576,
    "max_rows": 1000,
    "timeout_ms": 5000
  }
}
```

### 21.2 Consumer

```json
{
  "datasets": [
    {
      "name": "cnpj.empresas",
      "source": "dbmesh://cnpj.example/empresas",
      "sink": "sqlite:///var/lib/app/cnpj.db",
      "mode": "snapshot+changes",
      "auth_key_file": "/etc/dbmesh/cnpj.key"
    }
  ],
  "limits": {
    "batch_rows": 1000,
    "max_bytes": 8388608
  }
}
```

Secrets in `0600` files in the MVP; keychain/env/HSM later.

---

## 22. CLI

```text
dbmesh resolve NAME
dbmesh manifest NAME
dbmesh pull DATASET --to SINK
dbmesh sync DATASET --to SINK
dbmesh status
dbmesh verify
dbmesh compact
dbmesh outbox list
dbmesh outbox flush
dbmesh grant show
```

`follow` in the MVP is external scheduling; a continuous daemon comes after a portable
timer.

---

## 23. Observability

Provider:

- `GET /v1/status`: uptime, datasets, requests, errors, rate limits;
- JSON logs with `request_id`, dataset, account, status, duration;
- snapshot/feed/outbox metrics.

Consumer:

- `dbmesh status`: cursor, watermark, lag, last sync, errors;
- pending/retry/dead-letter outbox;
- checksum/last verification;
- JSON logs.

Minimum metrics:

- lag per dataset;
- rows/bytes applied;
- failures by code;
- retries;
- deduplicated duplicates;
- snapshot time;
- outbox size.

---

## 24. Limits and performance

MVP targets (not guarantees):

- manifest: p95 < 200 ms;
- small query: p95 < 2 s;
- normal lag: < 60 s;
- 1M-row snapshot within an operational window;
- outbox ack: p95 < 2 s on a local network;
- provider overhead measurable and documented.

Limits:

- body size;
- rows/bytes;
- timeout;
- batch;
- page size;
- parameters;
- concurrency;
- connections.

---

## 25. Testing

### 25.1 Unit tests

- `sqlcore`: statements, comments, quotes, `;`, `WITH`, bypass;
- `dbschema`: types and mappings;
- `dbfeed`: cursor/watermark/change encode/decode;
- `dboutbox`: states, retry, lease, idempotency;
- `auth`: hash, comparison, scopes, signature;
- `time`/`ids`: format/parse.

### 25.2 Integration

Source × sink matrix:

- SQLite, MySQL, PostgreSQL as source and destination;
- snapshot;
- feed;
- deletes/tombstones;
- expired feed;
- schema evolution;
- restart mid-way;
- duplicate delivery;
- rate limit/auth;
- attempt to leak a private dataset.

### 25.3 End-to-end

- public CNPJ/CEP;
- catalog/price at the POS;
- authorized offline cash sale;
- time clock punch;
- report replication.

### 25.4 Platforms

- Linux x86-64;
- Windows x86-64;
- macOS arm64.

---

## 26. Deploy

Provider:

- sidecar on the database host, or a separate host with restricted access;
- systemd/Windows Service/launchd;
- TLS via reverse proxy or `tls`;
- read-only database user;
- config and keys with restricted permissions.

Consumer:

- scheduled CLI (cron/systemd timer/Task Scheduler);
- daemon in the future;
- local database with backup;
- monitored outbox.

---

## 27. Implementation phases

### Phase 0 — HTTP(S) stack in `seed-libs` (partial)

Completed:

- P0: response with headers and JSON;
- P1: target/path/query/url and connection primitives;
- P2: HTTP client with method/headers/body;
- P3: generic HTTPS client/server and TLS connection primitives;
- P4: chunked/streaming writer with per-route limit and client with response
  limit up to 64 MiB;
- P5: portable DNS (system hosts file and explicit resolver in any
  target).

Pending:

- no gate; hardening outside the MVP: full rate limiting/CORS and mTLS.

Gates and detailed state in `HTTP_STACK_PREREQUISITES.md` and
`IMPLEMENTATION_STATUS.md`.

### Phase 1 — Foundations in `seed-libs`

- `sqlcore`;
- `dbschema`;
- `dbfeed`;
- `dboutbox`;
- `auth`;
- `ids`/`time`;
- read-only/schema improvements in the drivers.

### Phase 2 — Read-only provider + consumer

- PostgreSQL/MySQL/SQLite;
- manifest;
- snapshot;
- poll feed;
- local sink;
- CLI sync;
- cross tests.

### Phase 3 — Central-first writes

- operations API;
- idempotency;
- auth/rate limit;
- pending states.

Slice status: `POST /v1/operations` with `item.create/update/delete`,
central transaction, `expected_version`, idempotency by hash and `duplicate`.
Sources: SQLite, PostgreSQL and MySQL, with transactional idempotency tables.
Full rate limit still pending.

### Phase 4 — Authorized offline

- grants;
- local outbox;
- retry/lease/dead-letter;
- reconciliation;
- POS/time clock.

Slice status: `POST /v1/offline-grants` with HMAC-SHA256, a signed token
presented in the batch, signature/window/allowlist/limit verification and
`max_events` consumption; per-event HMAC-SHA256 signature with canonicalization
by size, verification in the three sources and rejection of a tampered or
unsigned event; outbox with lease, exponential retry, `next_attempt_ms`,
`outbox_max_attempts` and dead-letter with `last_error`.

### Phase 5 — Registry/Index

- manifest crawl;
- search;
- trust/ranking.

Slice status: metadata-only registry with `registry-serve`, `registry-crawl`,
provider/dataset endpoints and search by name; trust/ranking pending.

### Phase 6 — Expansion

- native CDC;
- more databases;
- query federation;
- asymmetric signing;
- continuous daemon;
- edge placement.

MariaDB adapter (`kind=mariadb`) implemented on top of the MySQL protocol, with
provider and sink tested against MariaDB 11. Edge placement implemented with `kind=edge`: synchronized mirror serving
read-only snapshot/query, `role=edge` manifest and writes refused.
Native CDC implemented per published table (`<table>_change_log` and triggers
`<table>_cdc_*`) in SQLite, PostgreSQL and MySQL/MariaDB; the feed follows `seq` and the
snapshot uses the same watermark. Generic datasets are configured with
`dataset`, `table`, `role`, `access`, `write_mode`, `primary_key` and `column`;
they publish manifest, schema, snapshot, query, registry and federation with the same
CDC feed. With `write_mode=central-first` they accept idempotent
`<dataset>.create/update/delete` operations, `expected_version` and offline grants;
the table must publish `id` and `version` int64.
Continuous daemon implemented with `sync-daemon CONFIG`, configurable interval and cycle limit. Slice status: read-only query federation implemented with `POST /v1/query`
in the provider and `POST /v1/registry/query` in the registry (column/operator
whitelist, merge and global limit). Schema evolution implemented with
`schema_version`, `GET /v1/datasets/items/schema`, configurable columns and
propagation to consumer/registry. mTLS implemented with `dbmesh-tls-proxy`,
`https_conn_client_mtls` and client certificate verification. Full rate limiting
and CORS with 429, `Retry-After`, `X-RateLimit-*` and preflight.
Observability implemented with `/v1/ready`, `/v1/metrics`, readiness and
metrics for requests, watermark, queries, providers/lag, datasets and outbox.
Asymmetric Ed25519 signatures (RFC 8032) implemented in
`seed-libs/ed25519`, used in grants, outbox events and the manifest.
The manifest is signed with HMAC-SHA256 or Ed25519 when the provider has a key;
the consumer verifies the signature in `sync-config` and can require a signature with
`require_manifest_signature`. Public discovery at
`/.well-known/dbmesh.json`. `access=public` allows anonymous read of
manifest/schema/snapshot/changes/query under rate limit; writes, grants and
metrics remain authenticated. Snapshot and change batches carry a SHA-256
checksum covering the body; the consumer verifies it and can require it with
`require_batch_checksum`. OIDC bearer JWTs are accepted alongside the API key:
HS256 with a shared secret, RS256 with a PEM public key or a JWKS RSA key, with
`iss`, `aud`, `exp` and signature validation. Per-dataset row/column policies
(`expose_column`, `tenant_column`/`tenant_value`) are enforced on schema,
snapshot, changes and query; policy datasets are read-only. The consumer CLI
provides `status` (cursor, provider lag, rows, outbox), `verify` (state, schema
and provider consistency) and `compact` (prune acked outbox rows). Provider,
registry and consumer emit one JSON log line per request/sync with request id,
route, status, latency, dataset and operation id. Outbox rows expose
`offline_pending`, `syncing`, `confirmed`, `rejected`, `expired` and
`needs_review`; a deadline set by `outbox-add-ttl` turns overdue rows into
`expired` before flush, while provider-rejected events become terminal
`needs_review` rows that `compact` preserves. Configurable thresholds alert on
outbox backlog/dead/needs-review, feed lag and feed expiry; active alerts are
reported in `/v1/metrics` and `status` and logged as JSON lines. The
`local-write` command commits the local record change and the outbox enqueue in
one SQLite transaction; replay is idempotent and failures roll both back.
Offline grants carry `max_value` and `max_total_value`; ingestion enforces them
against the event payload value, with provider-level caps on issued grants.
Contingency audit records `grant.issued`, `grant.used`, `grant.rejected` and the
consumer `offline.start`/`offline.end` markers in `dbmesh_audit`, exposed by
`GET /v1/audit`, `audit` and `audit-status`, with structured audit log lines.
`POST /v1/sql` executes one read-only SELECT over the published view only,
refusing multiple statements, DDL/DML, comments, joins, subqueries, functions
and quoted identifiers, and clamps rows to `sql_max_rows`. JWKS keys can be
loaded from a file or fetched from an HTTP `oidc_jwks_url` at serve startup;
HTTPS issuers use a downloaded JWKS file because the portable binary does not
link OpenSSL. Federated joins accept two or more datasets: each dataset after
the first is equi-joined on the configured `on` column, with `inner`/`left`
semantics and per-alias pushdown. Snapshot pages are not assembled in one
string: each row is serialized and streamed while an incremental SHA-256 folds
the body, and the batch checksum is appended after the closing brace. The
`items` dataset exposes a domain handler `item.adjust` that applies a signed
price delta per id under the same idempotency and `expected_version` rules, and
records an `operation.adjust` audit entry. A pg-api-shaped SQL surface is
available opt-in: `POST /v1/exec` runs one parameterized statement
(`SELECT/INSERT/UPDATE/DELETE`), `/v1/batch` and `/v1/transaction` run several
statements on one connection/transaction, and interactive sessions hold one
backend connection and transaction open so `/query` sees its own uncommitted
writes until commit or rollback. `/openapi.json`, `/docs`, `/pg/v1/query` and
`mount=` dataset routing complete the surface. SQL is passed through in the
backend dialect (an explicit `sql_dialect` must match it) and bypasses row/
column policies unless `sql_bypass_policies=1`. Registry trust/ranking implemented (`trust`, `rank`, `min_trust`). Federation
with pushdown, inner/left join, count/sum and group_by implemented. Portable wall
clock (`clock_epoch_ms`/`time_now_ms`) used for grants and
timestamps; `clock_monotonic_ms` remains for deadlines/backoff.

---

## 28. Open decisions

1. HMAC vs ECDSA/Ed25519 for the manifest in the MVP.
2. Polling vs native CDC in the first pilot.
3. Cursor/watermark format.
4. Snapshot in pure JSON vs columnar format.
5. Delete strategy (tombstone/soft delete).
6. Feed retention limit.
7. MVP auth: API key only or OIDC as well.
8. Exact structure of offline grants.
9. How to validate the device clock.
10. One binary per adapter or one binary with multiple entry points.
11. Centralized registry vs discovery via DNS/manifests.
12. License policy for public datasets.

---

## 29. Technical acceptance criteria

1. Provider publishes a signed manifest and public/authenticated datasets.
2. Consumer resolves, verifies and performs snapshot + feed in SQLite/MySQL/PG.
3. Feed reapplication is idempotent.
4. Expired feed forces a new snapshot.
5. Private dataset neither appears nor responds.
6. Central-first only confirms after a central commit.
7. Offline outbox survives a crash and resends without duplicating.
8. Expired/exhausted grant blocks contingency.
9. Provider and consumer survive a restart.
10. Additive schema evolution does not break the consumer.
11. Logs/status show lag, cursor, errors and outbox.
12. Tests pass on Linux, Windows and macOS arm64.
