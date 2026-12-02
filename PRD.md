# DBMesh — Product Requirements Document (PRD)

- **Product:** DBMesh
- **Document version:** 0.1
- **Status:** draft for review
- **Date:** 2026-12-02
- **Working name:** DBMesh (verify trademark/domain before launch)
- **Scope:** MVP with SQLite, MySQL and PostgreSQL
- **Out of MVP scope:** Ridge and other databases

---

## 1. Executive summary

DBMesh is a mesh of SQL datasets for companies and applications that need to
share, replicate and keep local copies of data across different databases.

The product has two sides:

1. **Provider**: runs alongside the source database and publishes datasets
   (views), manifest, snapshots, change feeds and domain write operations.
2. **Consumer**: application, daemon, CLI or ETL that subscribes to datasets and
   keeps a replica, cache or materialized view in SQLite, MySQL or PostgreSQL.

The default path is **central-first**: writes happen in the company's production
database and the consumer receives a read replica. The exception is the
**authorized offline contingency**: when the network fails, explicitly permitted
operations (for example, cash sales at the POS or time clock punches) can be
written locally, with durability and an outbox, and synchronized later.

DBMesh is not a new database, is not an ORM and does not replace PostgreSQL,
MySQL or SQLite. It is the contract, discovery, authorization, federation and
synchronization layer between existing databases.

---

## 2. Problem

Companies keep the same data in several places:

- central production database;
- reporting replicas;
- local caches in applications;
- POS terminals and field devices;
- reference databases (CNPJ, CEP, companies, public prices);
- partners and other companies that need to consume or share data.

Current solutions require a combination of ETL, CDC, ad hoc APIs, proprietary
replication and hand-made synchronization. This creates:

- informal and divergent data contracts;
- exposed database credentials;
- difficulty separating public from private data;
- outdated or inconsistent replicas;
- loss of offline operations;
- duplication of data across several tools;
- difficulty discovering who publishes which dataset and under which contract.

---

## 3. Objectives

### 3.1 Product objectives

- Publish SQL datasets with an explicit contract (schema, key, version, access,
  synchronization mode).
- Allow consumers to keep local replicas/caches up to date incrementally,
  verifiably and resiliently.
- Clearly separate public, authenticated and private data.
- Standardize the central-first path for writes.
- Allow offline contingency only when explicitly authorized.
- Work with SQLite, MySQL and PostgreSQL in the MVP.
- Reduce the operational cost of ETL/replication for common cases.

### 3.2 Business objectives

- Serve reference data (CNPJ, CEP) with high fan-out and local reads.
- Synchronize catalog/price/inventory to POS terminals.
- Feed reporting replicas without overloading production.
- Create a foundation for data sharing between companies.

### 3.3 MVP non-goals

- Replace existing databases.
- Be a distributed database with global transactions.
- Implement 2PC/XA as the default mode.
- Implement sharding/automatic rebalancing.
- Implement generic multi-master.
- Support arbitrary SQL writes on production databases.
- Include Ridge or databases other than SQLite, MySQL and PostgreSQL.
- Be an ORM.
- Be a data lake or warehouse.

---

## 4. Personas

### 4.1 Publisher / data administrator

Responsible for exposing datasets and defining public views, permissions, feeds,
retention and limits. Wants to publish data without opening the entire database.

### 4.2 Consumer / application

Application, ETL or service that needs an up-to-date local copy. Wants to read
locally, tolerate network failures and avoid implementing synchronization from
scratch.

### 4.3 POS operator

Needs to sell even with an unstable internet connection. Queries the local
catalog; under authorized contingency, records the sale locally and synchronizes
it later.

### 4.4 Analyst / reporting

Needs an up-to-date replica of the production database without querying
production directly.

### 4.5 Partner / external company

Consumes public or authenticated datasets from another company, with a clear
contract, license and limits.

---

## 5. Concepts and terminology

| Term | Definition |
|---|---|
| **Dataset** | Published unit: a view/table with schema, key, version, access and sync policy |
| **Provider** | Server side that publishes datasets from the source database |
| **Consumer** | Client side that subscribes to datasets and maintains a local replica/cache |
| **Manifest** | Signed document that describes datasets, schema, auth, feeds and limits |
| **Snapshot** | Full copy of a dataset at a watermark |
| **Feed** | Incremental sequence of changes starting from a cursor |
| **Watermark** | Consistency mark (commit/version) shared between snapshot and feed |
| **Central-first** | Write to the central database before any local cache |
| **Offline-authorized** | Authorized exception to write locally during a network failure |
| **Reference DB** | Reference database updated by a publisher and read-only for consumers |
| **Production DB** | Company's central database, source of truth |
| **Edge/POS** | Local database with operations permitted during contingency |
| **Outbox** | Transactional record of local operations pending submission |
| **Offline grant** | Signed authorization with operation types, limits and validity |

---

## 6. Data roles and write policies

### 6.1 Reference (reference)

- Source of truth: the dataset publisher.
- External consumers: read-only.
- Update: snapshot + feed.
- Consumer writes: prohibited.
- Examples: CNPJ, CEP, companies, public tables.

### 6.2 Production/central (production)

- Source of truth: the company's central database.
- Writes: via central-first domain API.
- Consumers: read via views, replicas or feeds.
- Arbitrary write SQL: prohibited.
- Examples: consolidated sales, orders, registration, financial.

### 6.3 Edge/POS (edge)

- Source of truth: local database for explicitly permitted operations.
- Normal writes: central-first.
- Local writes: only during authorized contingency.
- Synchronization: at-least-once outbox + idempotency at the central.
- Examples: cash sales, time clock punches, offline inspection.

### 6.4 Commit modes

| Mode | Finalizes at | Offline | Example |
|---|---|---|---|
| `central-first` | central database | no | order, registration, payment |
| `online-only` | central/external | no | card, fiscal, single coupon |
| `offline-authorized` | local, with grant | yes, within limits | cash sale, time clock |
| `owner-final` | key owner node | per owner | per-store inventory, partitioned ledger |
| `reservation` | central reserves, local confirms | no for reserving | global inventory, seat |
| `reference` | publisher | n/a | CNPJ, CEP |

---

## 7. Product architecture

```text
                       ┌─────────────────────┐
                       │  Registry/Index     │
                       │  (optional in MVP)  │
                       └──────────┬──────────┘
                                  │ manifest
                                  ▼
┌──────────────┐        ┌─────────────────────┐        ┌──────────────────┐
│ Source       │        │  DBMesh Provider    │        │ DBMesh Consumer  │
│ database     │◄──────►│  manifest/query/    │◄──────►│  subscribe/sync  │
│ PG/MySQL/    │        │  snapshot/feed/auth │        │  apply/outbox    │
│ SQLite       │        └─────────────────────┘        └────────┬─────────┘
└──────────────┘                                               │
                                                               ▼
                                                      ┌──────────────────┐
                                                      │ Local DB          │
                                                      │ SQLite/MySQL/PG  │
                                                      └──────────────────┘
```

### 7.1 Provider

Responsibilities:

- connect to the source database with a read-only user, when possible;
- expose published datasets;
- generate a signed manifest;
- authenticate and authorize consumers;
- apply rate limits, timeouts and response limits;
- serve snapshots and feeds;
- receive domain write operations (central-first);
- receive outbox from authorized contingency;
- validate idempotency, sequence, grant and business rules;
- emit lag, error and usage metrics.

### 7.2 Consumer

Responsibilities:

- resolve name → endpoint + manifest;
- authenticate;
- download snapshot and feed;
- apply idempotently to the local database;
- maintain cursor/watermark;
- handle retries/backoff;
- detect an expired feed and redo the snapshot;
- maintain a local outbox for authorized contingency;
- send central operations;
- expose metrics and status;
- optionally, provide local SQL to the application.

### 7.3 Registry/Index (post-MVP)

- metadata-only index of public datasets;
- manifest crawling;
- search by name, description, schema, tags;
- ranking/trust;
- never indexes private data.

In the MVP, discovery can be via configuration + `.well-known/dbmesh.json` + DNS.

---

## 8. Functional requirements

### 8.1 Publication and manifest

- **FR-01**: the provider must publish a manifest with datasets, schema, types,
  primary key, version, access, feeds and limits.
- **FR-02**: the manifest must be signed and verifiable.
- **FR-03**: the manifest must list only public/authenticated datasets; private
  datasets must not appear.
- **FR-04**: the provider must expose `/.well-known/dbmesh.json` or an
  equivalent endpoint.
- **FR-05**: the schema must use canonical types and mapping to SQLite/MySQL/PG.

### 8.2 Access

- **FR-06**: public datasets must allow anonymous reads with rate limiting.
- **FR-07**: authenticated datasets must accept OIDC/API key in the MVP.
- **FR-08**: private data must not be queried or discovered.
- **FR-09**: the provider must enforce row/column policies and per-tenant
  filters.
- **FR-10**: errors and statistics must not leak private data.

### 8.3 Query

- **FR-11**: the provider must offer read-only SQL queries over published views.
- **FR-12**: public queries must have row, byte and timeout limits.
- **FR-13**: there must be a public endpoint restricted per view, without
  arbitrary SQL.
- **FR-14**: the provider must reject multiple statements in a single request.
- **FR-15**: the provider must deny DDL, session commands and dangerous
  functions.
- **FR-16**: the response must contain columns, rows, count and version
  metadata.

### 8.4 Synchronization

- **FR-17**: the consumer must download a snapshot at a watermark.
- **FR-18**: the consumer must continue from the feed starting at the watermark.
- **FR-19**: the local application must be idempotent.
- **FR-20**: the feed must support insert/update/delete (tombstone).
- **FR-21**: the consumer must persist the cursor durably.
- **FR-22**: the consumer must redo the snapshot if the feed expires.
- **FR-23**: the provider must declare retention and compaction policy.
- **FR-24**: the consumer must verify the signature/checksum of batches.

### 8.5 Central-first writes

- **FR-25**: the provider must offer idempotent domain operations.
- **FR-26**: the client must send an `operation_id`/idempotency key.
- **FR-27**: the central must confirm only after a durable commit.
- **FR-28**: the client must not consider an operation locally successful before
  the ack.
- **FR-29**: `online-only` operations must fail or remain pending without the
  central.

### 8.6 Authorized offline contingency

- **FR-30**: contingency can only be activated with a valid offline grant.
- **FR-31**: the grant must limit operations, quantity, value and time.
- **FR-32**: activation and termination of contingency must be audited.
- **FR-33**: sale/record + outbox must be committed in the same local
  transaction.
- **FR-34**: the outbox must have retries with backoff, lease and dead-letter.
- **FR-35**: the server must deduplicate by idempotency key.
- **FR-36**: rejected operations must go to `needs_review`, without deleting the
  local record.
- **FR-37**: the consumer must expose the statuses `offline_pending`, `syncing`,
  `confirmed`, `rejected`, `expired`.
- **FR-38**: once the grant limits are exhausted, new offline operations must be
  blocked or require reconnection.

### 8.7 Operations and observability

- **FR-39**: provider and consumer health/status.
- **FR-40**: metrics for lag, cursor, applied rows, errors, retries and
  dead-letter.
- **FR-41**: structured logs with request/operation IDs.
- **FR-42**: status/verify/compact commands in the consumer.
- **FR-43**: alerts for a growing outbox, expired feed and persistent failure.

---

## 9. Non-functional requirements

### 9.1 Compatibility

- SQLite, MySQL and PostgreSQL as source and destination.
- Canonical types: null, bool, int64, decimal, text, timestamp, json, bytea, uuid.
- Additive schema evolution must be compatible; breaking changes require a new
  dataset version.

### 9.2 Performance (MVP targets)

- small public query: p95 < 2 s;
- manifest/schema: p95 < 200 ms;
- synchronization lag: < 60 s in normal operation;
- central-first operation ack: p95 < 2 s on a local network;
- initial snapshot: throughput sufficient for 1M rows within an operational
  window;
- provider overhead on the source database: low and measurable.

### 9.3 Reliability

- durable local commit before confirming an offline operation;
- at-least-once delivery;
- exactly-once effect via idempotency;
- recovery after a crash without losing cursor/outbox;
- an expired feed forces a new snapshot;
- provider failure does not corrupt the local replica.

### 9.4 Security

- TLS required outside loopback;
- database credentials never exposed to the consumer;
- API keys/OIDC scoped per dataset;
- manifest and batch signatures;
- replay protection;
- rate limiting and resource limits;
- access and write auditing;
- LGPD/license for reference data.

### 9.5 Operations

- provider as a binary/sidecar, without requiring engine changes;
- consumer as a CLI/daemon/library;
- declarative configuration;
- logs/metrics;
- compatible upgrades.

---

## 10. API and protocol (MVP)

### 10.1 Provider

```text
GET  /.well-known/dbmesh.json
GET  /v1/manifest
GET  /v1/datasets
GET  /v1/datasets/{name}/schema
POST /v1/query
GET  /v1/datasets/{name}/snapshot?watermark=...
GET  /v1/datasets/{name}/changes?cursor=...
POST /v1/operations
POST /v1/outbox
GET  /v1/health
```

### 10.2 Consumer CLI

```bash
dbmesh pull    cnpj.empresas --to local.db
dbmesh follow  cnpj.empresas --to local.db --cursor auto
dbmesh sync    loja.42.catalogo --to pos.db
dbmesh status
dbmesh verify
dbmesh compact
```

### 10.3 Response envelope

```json
{
  "success": true,
  "data": {
    "rows": [],
    "columns": [],
    "row_count": 0,
    "watermark": "...",
    "as_of": "..."
  },
  "error": null,
  "metadata": {
    "request_id": "...",
    "execution_time_ms": 12,
    "source": "dbmesh://acme/catalog",
    "cache": "miss",
    "consistency": "eventual"
  }
}
```

### 10.4 Errors

Stable codes:

- `UNAUTHORIZED`
- `PERMISSION_DENIED`
- `DATASET_NOT_FOUND`
- `RATE_LIMITED`
- `QUERY_ERROR`
- `STATEMENT_TIMEOUT`
- `FEED_EXPIRED`
- `SYNC_TOO_FAR_BEHIND`
- `SCHEMA_INCOMPATIBLE`
- `OFFLINE_NOT_AUTHORIZED`
- `OFFLINE_LIMIT_EXCEEDED`
- `OPERATION_PENDING`
- `OPERATION_REJECTED`
- `NEEDS_REVIEW`

---

## 11. MVP use cases

### 11.1 Public reference data (CNPJ/CEP)

- `reference` dataset;
- anonymous reads;
- snapshot + feed;
- consumer keeps a local cache;
- no external writes;
- explicit TTL and license.

### 11.2 Catalog/price at the POS

- `production`/`reference` dataset;
- local reads;
- update feed;
- versioned price;
- inventory per store or central, according to policy.

### 11.3 Cash sale at the POS

- `offline-authorized`;
- valid grant;
- sale + outbox in the same transaction;
- at-least-once synchronization;
- idempotency at the central;
- UI flags contingency.

### 11.4 Time clock punches

- `offline-authorized`;
- signed append-only record;
- per-device sequence;
- local clock + received timestamp;
- late reconciliation;
- anti-replay.

### 11.5 Reporting

- `production` dataset;
- PostgreSQL/MySQL replica;
- snapshot + feed;
- consistent watermark;
- reads without load on production.

---

## 12. MVP acceptance criteria

1. A public CNPJ dataset can be published and consumed by SQLite/MySQL/PG.
2. A consumer maintains snapshot + feed without duplicating rows.
3. An expired feed automatically forces a new snapshot.
4. An authenticated dataset rejects anonymous access.
5. A private dataset appears neither in the manifest nor in the API.
6. A central-first sale is only confirmed after the central commit.
7. An authorized offline sale survives a local crash and synchronizes later.
8. Resending a sale does not duplicate it at the central.
9. An expired/exhausted grant blocks new offline operations.
10. The consumer reports lag, cursor, errors and status.
11. The provider and consumer keep working after a restart.
12. Additive schema evolution does not break existing consumers.

---

## 13. Product metrics

- number of published datasets;
- number of active consumers;
- synchronized volume;
- lag p50/p95;
- sync success rate;
- rate of duplicates deduplicated;
- offline operations per period;
- reconciliation time;
- errors by code;
- pending outbox;
- initial snapshot time;
- user/pilot satisfaction.

---

## 14. Risks and mitigations

| Risk | Mitigation |
|---|---|
| Divergent SQL dialect | canonical subset + capability negotiation |
| Complex per-database CDC | MVP with polling/versioning; native CDC later |
| Schema drift | dataset version + schema manifest + compatibility |
| Private data leakage | views, RLS, allowlist, auditing, security tests |
| Loss of offline sale | local transaction + outbox + fsync + retry |
| Duplication at the central | idempotency keys + unique constraint |
| Growing outbox | limits, alerts, backpressure |
| Wrong device clock | sequence + received_at + time window |
| Expired feed | automatic snapshot |
| Inventory conflict | per-store inventory or central reservation |
| Public data with restricted license | license/provenance metadata |
| Provider operation | simple sidecar, health, metrics, limits |

---

## 15. Phases

### Phase 0 — Specification

- manifest;
- canonical types;
- snapshot/feed semantics;
- outbox/idempotency;
- threats and auth.

### Phase 1 — Read-only provider + consumer

- PostgreSQL, MySQL, SQLite;
- public/authenticated datasets;
- snapshot + feed;
- consumer SQLite/MySQL/PG;
- CLI/daemon.

### Phase 2 — Central-first writes

- domain operations;
- idempotency;
- pending states;
- rate limiting/auth.

### Phase 3 — Authorized offline contingency

- offline grant;
- local outbox;
- retries/dead-letter;
- reconciliation;
- POS/time clock cases.

### Phase 4 — Registry/index

- manifest crawling;
- search;
- trust/ranking;
- public datasets.

### Phase 5 — Expansion

- native CDC;
- more databases;
- query federation;
- targeted bidirectional replication;
- edge placement.

---

## 16. Open questions

1. MVP auth: API key, OIDC or both?
2. Canonical schema format: custom JSON or an existing standard?
3. Snapshot: full table, paged, or Arrow/Parquet?
4. Feed: polling by `updated_at` or native CDC in the MVP?
5. How to represent deletes without soft delete?
6. What is the retention/feed limit in the MVP?
7. What is the first pilot: CNPJ/CEP, POS or reporting?
8. What is the offline grant format and who signs it?
9. How to validate the device clock?
10. What is the license policy for public datasets?
11. Centralized registry or discovery via DNS/manifests?
12. What is the billing/limits model?

---

## 17. Definition of done

The MVP is done when:

- a producer publishes a real dataset;
- a consumer keeps an updated local replica;
- one public and one authenticated dataset work;
- a reporting scenario is synchronized without load on production;
- a central-first POS scenario works;
- an authorized offline contingency scenario works with crash/retry;
- there is no duplication of sales;
- the operator can see lag, errors and status;
- the documentation covers setup, auth, schema, sync and recovery.
