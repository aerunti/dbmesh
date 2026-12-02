# Usage

This guide covers configuration, the CLI, the HTTP API and the main scenarios.
For installation see [INSTALL.md](INSTALL.md).

## 1. Configuration

Configuration is a `key=value` file, one entry per line; blank lines and lines
starting with `#` are ignored. The same structure serves provider, sink, edge,
registry and daemon.

### 1.1 Fields

| Key | Default | Purpose |
|---|---|---|
| `kind` | `sqlite` | `sqlite`, `postgres`, `mysql`, `mariadb`, `edge`, `registry` |
| `host` | `127.0.0.1` | remote database host |
| `dbport` | `5432` | remote database port |
| `user`, `password`, `database` | empty | remote database credentials |
| `sqlite` | `source.db` | SQLite path (source, sink, edge or registry) |
| `port` | `18580` | provider/registry/edge HTTP port |
| `token` | empty | Bearer token; empty disables auth |
| `grant_secret` | empty | HMAC secret for grants/events/manifest |
| `signature_scheme` | `hmac` | `hmac` or `ed25519` |
| `grant_public_key` | empty | Ed25519 public key (32 bytes hex) |
| `grant_private_key` | empty | Ed25519 private key (32 bytes hex) |
| `grant_max_events` | `100` | events per grant cap |
| `grant_ttl_seconds` | `86400` | grant validity |
| `grant_max_value` | `0` | provider cap for a grant's per-event value (decimal) |
| `grant_max_total_value` | `0` | provider cap for a grant's cumulative value (decimal) |
| `page_max_bytes` | `33554432` | chunked snapshot page limit |
| `response_max_bytes` | `33554432` | consumer response limit |
| `require_event_signature` | `false` | require signatures on online batches too |
| `require_manifest_signature` | `false` | consumer requires a signed manifest |
| `require_batch_checksum` | `false` | consumer requires snapshot/change checksums |
| `oidc_issuer` | empty | expected JWT `iss` |
| `oidc_audience` | empty | expected JWT `aud` (string or array member) |
| `oidc_public_key_file` | empty | RS256 public key PEM |
| `oidc_jwks_file` | empty | JWKS JSON file with an RSA key |
| `oidc_jwks_url` | empty | HTTP JWKS URL fetched at serve startup |
| `oidc_hmac_secret` | empty | HS256 shared secret |
| `oidc_clock_skew_seconds` | `60` | leeway for `exp`/`nbf`/`iat` |
| `alert_outbox_pending` | `0` | alert when pending events reach this count |
| `alert_outbox_dead` | `0` | alert when dead events reach this count |
| `alert_outbox_needs_review` | `0` | alert when needs-review events reach this count |
| `alert_lag` | `0` | alert when feed lag exceeds this value |
| `alert_feed_expiry_seconds` | `0` | alert when the last sync is older than this |
| `sql_max_rows` | `1000` | row cap for `/v1/sql` |
| `sql_allow_write` | `0` | enable writes in `/v1/exec` and batch |
| `sql_dialect` | `auto` | expected dialect (`auto`/`postgres`/`mysql`/`sqlite`) |
| `sql_max_affected` | `1000` | rollback a single statement above this |
| `sql_require_where` | `1` | reject UPDATE/DELETE without `WHERE` |
| `sql_bypass_policies` | `0` | allow SQL when row/column policies are set |
| `sql_session_ttl_ms` | `900000` | interactive-session lifetime |
| `sql_max_batch` | `50` | statements per batch/session |
| `sql_tables` | empty | optional best-effort table allowlist |
| `mount` | empty | `dataset|kind|dsn[|table]`; repeatable |
| `expose_column` | empty | published column allowlist; repeatable |
| `tenant_column` | empty | row-filter column |
| `tenant_value` | empty | row-filter value for this provider |
| `outbox_max_attempts` | `5` | attempts before dead-letter |
| `outbox_batch_limit` | `100` | events per claim |
| `outbox_lease_ms` | `30000` | lease duration |
| `outbox_base_backoff_ms` | `1000` | initial backoff |
| `outbox_max_backoff_ms` | `60000` | backoff ceiling |
| `dataset` | `items` | published name (route/state/manifest) |
| `table` | empty | source table/view; empty uses `dataset` |
| `primary_key` | `id` | published primary key column |
| `role` | `production` | `production`, `reference` or `edge` |
| `access` | `authenticated` | `authenticated` or `public` (anonymous reads) |
| `write_mode` | `central-first` (items) / `none` (generic) | `central-first` or `none` |
| `dataset_version` | `1` | published dataset version |
| `schema_version` | `1` | schema version (change triggers re-snapshot) |
| `column` | four default columns | `name|type`; repeatable |
| `provider` | empty | `id|host:port|token|trust`; repeatable (registry) |
| `sync_interval_ms` | `5000` | `sync-daemon` interval |
| `sync_max_cycles` | `0` | daemon cycles; `0` = forever |
| `tls_cert`, `tls_key`, `client_ca` | empty | mTLS proxy |
| `rate_limit_per_minute` | `0` | 0 disables |
| `rate_limit_window_ms` | `60000` | rate-limit window |
| `cors_allow_origin` | empty | `*` or an exact origin |
| `cors_allow_methods` | `GET,POST,OPTIONS` | preflight methods |
| `cors_allow_headers` | `Authorization,...` | preflight headers |
| `cors_max_age` | `600` | preflight cache |
| `metrics_outbox_db` | empty | outbox exposed in registry metrics |

### 1.2 SQLite provider

```ini
kind=sqlite
sqlite=/var/lib/dbmesh/source.db
port=18585
token=secret
grant_secret=hmac-secret
grant_max_events=100
grant_ttl_seconds=86400
page_max_bytes=33554432
rate_limit_per_minute=120
cors_allow_origin=*
```

### 1.3 PostgreSQL provider

```ini
kind=postgres
host=127.0.0.1
dbport=5432
user=seed
password=seed
database=seed
port=18590
token=secret
```

### 1.4 MySQL/MariaDB provider

```ini
kind=mysql
host=127.0.0.1
dbport=3307
user=seed
password=seed
database=seed
port=18591
token=secret
```

```ini
kind=mariadb
host=127.0.0.1
dbport=3308
user=seed
password=seed
database=seed
port=18592
token=secret
```

### 1.5 Consumer/sink

```ini
kind=postgres
host=127.0.0.1
dbport=5432
user=seed
password=seed
database=seed
port=18590
token=secret
response_max_bytes=33554432
```

The sink needs no `grant_secret` for reading. To sign outbox events, set
`grant_secret` or Ed25519 keys.

### 1.6 Edge

```ini
kind=edge
sqlite=/var/lib/dbmesh/edge.db
port=18610
token=secret
```

The edge reads `items_sync` and `dbmesh_sync_state`; it never writes.

### 1.7 Registry

```ini
kind=registry
sqlite=/var/lib/dbmesh/registry.db
port=18600
token=regsecret
provider=p1|127.0.0.1:18585|secret|90
provider=p2|127.0.0.1:18590|secret|10
metrics_outbox_db=/var/lib/dbmesh/sink.db
```

### 1.8 Generic dataset

```ini
kind=sqlite
sqlite=/var/lib/dbmesh/source.db
port=18593
token=secret
dataset=catalog
table=catalog
role=reference
access=authenticated
write_mode=none
schema_version=1
column=id|int64
column=sku|text
column=name|text
column=price|text
column=version|int64
```

The provider publishes `/v1/datasets/catalog/{schema,snapshot,changes}` and
`/v1/query`. With `role=reference`/`write_mode=none` the manifest has
`operations=[]`; each table gets `<table>_change_log` and `<table>_cdc_*`
triggers, and the consumer applies snapshots and incremental changes.

To accept central-first writes, switch to `role=production` and
`write_mode=central-first` and configure `grant_secret` (or Ed25519 keys).
Operations are `<dataset>.create/update/delete`; the payload carries every
published column except `version`:

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"operation_id":"c-1","type":"catalog.create",
       "payload":{"id":3,"sku":"C-3","name":"gamma","price":"30.00"}}' \
  http://127.0.0.1:18593/v1/operations
```

The server assigns `version`, enforces `operation_id` idempotency and accepts
`expected_version`. Offline grants use the same operation names in
`allowed_operations`. The table must publish `id` (int64) and `version`
(int64). Without `write_mode`, a generic dataset is read-only.

### 1.9 Ed25519

```ini
signature_scheme=ed25519
grant_public_key=<32 bytes hex>
grant_private_key=<32 bytes hex>
```

Generate a pair from a 32-byte seed and `ed25519-pub`:

```sh
SEED=$(openssl rand -hex 32)
./out/dbmesh ed25519-pub "$SEED"
```

### 1.10 OIDC

The provider accepts the API key or a bearer JWT. OIDC is active when
`oidc_issuer`, `oidc_audience` and one key source are configured:

```ini
# HS256
oidc_issuer=https://issuer.example
oidc_audience=dbmesh
oidc_hmac_secret=shared-secret

# or RS256 with a PEM public key
oidc_public_key_file=/etc/dbmesh/oidc.pem

# or RS256 with a JWKS document mounted locally
oidc_jwks_file=/etc/dbmesh/jwks.json

# or fetch an HTTP JWKS at startup
oidc_jwks_url=http://127.0.0.1:9000/jwks.json
```

`oidc_jwks_url` is fetched once at `serve` startup with the portable HTTP
client (redirects allowed). Only `http://` URLs are fetched by the main binary;
for an HTTPS issuer, download the JWKS to a file and use `oidc_jwks_file` (the
portable binary does not link OpenSSL). A failed fetch logs `JWKS fetch failed`
and leaves OIDC tokens rejected while the API key still works.

The JWT must have the configured `iss`, an `aud` that matches (string or array
member), a future `exp`, and a valid `nbf`/`iat` when present. `HS256` uses the
shared secret; `RS256` uses the PEM key or the first RSA key in the JWKS file.
The same bearer value is also accepted from `X-DBMesh-Key`.

### 1.11 Row and column policies

```ini
dataset=items
write_mode=none
expose_column=id
expose_column=name
expose_column=version
tenant_column=tenant_id
tenant_value=acme
```

- the manifest and `/schema` expose only the `expose_column` entries;
- snapshot, changes and `/v1/query` select only those columns and add
  `tenant_column = tenant_value`;
- query filters/columns outside the allowlist return `400 INVALID_COLUMN`;
- the allowlist must include `id` and `version`;
- policy datasets are read-only (`write_mode=central-first` is refused at
  startup);
- change events for rows outside the tenant are skipped, including physical
  deletes (the change log does not store the tenant).

## 2. CLI

```text
serve CONFIG             provider/edge HTTP
registry-serve CONFIG    registry HTTP
registry-crawl CONFIG    one-shot crawl
sync PORT SINK TOKEN     sync into a SQLite sink
sync-config CONFIG       sync from a config file
sync-daemon CONFIG       continuous sync
status CONFIG            consumer cursor/lag/rows/outbox
verify CONFIG            check schema, cursor and provider consistency
compact CONFIG           prune acked outbox rows
dump-config CONFIG       dump the sink
seed DB                  sample dataset
seed-large DB            100 large rows for streaming
mutate DB                sample update/insert/delete
evolve-add DB            add the sku column
evolve-rename DB         rename price to cost
schema-show SINK         schema version + columns
schema-row SINK          first row under the current schema
count SINK               row count and total size
post PORT TOKEN BODY     POST /v1/echo
outbox-post PORT TOKEN BODY
operate PORT TOKEN BODY  POST /v1/operations
grant-issue PORT TOKEN GRANT_ID
outbox-add SINK ID
outbox-add-ttl SINK ID TTL_MS
local-write SINK BODY
offline-start SINK GRANT_ID
offline-end SINK GRANT_ID
audit SINK [LIMIT]
audit-status SINK
outbox-pending SINK
outbox-status SINK
outbox-show SINK
outbox-claim SINK LEASE_MS
outbox-flush PORT SINK TOKEN
outbox-flush-config CONF
inbox-count DB
ed25519-pub SEED
ed25519-sign SEED MESSAGE
```

## 3. API

Every route except health/ready (and public reads) uses
`Authorization: Bearer TOKEN` or `X-DBMesh-Key: TOKEN`.

### 3.1 Manifest and schema

```sh
curl -H 'Authorization: Bearer secret' http://127.0.0.1:18585/v1/manifest
curl -H 'Authorization: Bearer secret' \
  http://127.0.0.1:18585/v1/datasets/items/schema
```

The manifest declares `role`, `write_mode`, columns, operations and sync
parameters. An edge publishes `role: "edge"` and `write_mode: "none"`.

When the provider has `grant_secret` or Ed25519 keys, the manifest includes a
trailing `"signature"` covering the JSON without that field. The consumer
verifies it automatically if it has the same key; to require a signature:

```ini
# provider
grant_secret=secret
# or
signature_scheme=ed25519
grant_public_key=<hex>
grant_private_key=<hex>

# consumer
grant_secret=secret
require_manifest_signature=1
```

Without `require_manifest_signature`, an unsigned manifest is still accepted for
compatibility; with the flag, absence or an invalid signature fails the sync
(`MANIFEST_SIGNATURE_REQUIRED`, `MANIFEST_SIGNATURE_INVALID`,
`MANIFEST_SIGNATURE_UNAVAILABLE`).

### 3.1.1 Discovery and public reads

```sh
curl http://127.0.0.1:18585/.well-known/dbmesh.json
```

Discovery (`dbmesh/discovery/v1`) is public and reports the name, `access`,
`auth.required`, manifest and schema/snapshot/changes/query endpoints.

With `access=public`, read routes accept requests without a token, always under
the configured rate limit:

```ini
access=public
rate_limit_per_minute=120
```

Writes (`/v1/operations`, `/v1/offline-grants`, `/v1/outbox`) and `/v1/metrics`
still require `Authorization: Bearer TOKEN`.

### 3.2 Snapshot

```sh
curl -H 'Authorization: Bearer secret' \
  'http://127.0.0.1:18585/v1/datasets/items/snapshot?page=1&limit=100'
```

Response:

```json
{"columns":["id","name","price","version"],"rows":[[1,"alpha","10.00",1]],
 "row_count":1,"watermark":2,"next_page":0,"checksum":"<sha256 hex>"}
```

The page is written as HTTP/1.1 chunked: each row is serialized and streamed as
it is produced, and a streaming SHA-256 folds the body while it is written. The
`checksum` field is appended after the closing brace, over exactly the bytes
that precede it. Above the limit the provider answers `413 PAGE_TOO_LARGE`
before sending any body bytes.

### 3.3 Change feed

```sh
curl -H 'Authorization: Bearer secret' \
  'http://127.0.0.1:18585/v1/datasets/items/changes?cursor=0&limit=100'
```

The cursor is the `items_change_log` sequence. Upserts carry `values`; deletes
carry `key` and `version`. Change batches also carry a trailing `checksum`.

The consumer recomputes the SHA-256 of the body without `checksum`. A mismatch
fails the sync with `BATCH_CHECKSUM_INVALID`; with `require_batch_checksum=1` a
missing checksum fails with `BATCH_CHECKSUM_REQUIRED`. Without the flag, batches
without a checksum are still accepted for compatibility.

### 3.4 Read-only query

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"dataset":"items","columns":["id","name"],
       "filters":[{"column":"id","op":"gte","value":1}],"limit":10}' \
  http://127.0.0.1:18585/v1/query
```

Published columns and the operators `eq`, `ne`, `gt`, `gte`, `lt`, `lte`; there
is no arbitrary SQL.

### 3.4.1 Read-only SQL over the published view

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"sql":"select id, name from items where id >= 1 order by id","limit":10}' \
  http://127.0.0.1:18585/v1/sql
```

The endpoint accepts one `SELECT` statement over the published table/view only:

- no multiple statements, comments, joins, unions, subqueries or functions
  (parentheses are refused);
- exactly one `FROM`, and its table must be the configured `table`/`dataset`;
- quoted identifiers are refused; single-quoted string literals are allowed;
- `limit` is clamped to `sql_max_rows` (default 1000);
- errors: `SQL_ONLY_SELECT`, `SQL_MULTIPLE_STATEMENTS`,
  `SQL_FUNCTIONS_NOT_ALLOWED`, `SQL_STATEMENT_NOT_ALLOWED`,
  `SQL_TABLE_NOT_ALLOWED`, `SQL_ONE_FROM_REQUIRED`.

### 3.4.2 SQL CRUD (pg-api-shaped)

Opt-in with `sql_allow_write=1`. Everything runs on the base table, is audited as
`sql.exec`/`sql.batch`, and is bounded by `sql_max_affected`.

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"sql":"update items set price = $1 where id = $2","params":["12.00",1]}' \
  http://127.0.0.1:18585/v1/exec
```

```json
{"success":true,"data":{"columns":[],"rows":[],"row_count":0,
 "affected":1,"last_id":0,"dialect":"postgres"}}
```

Rules:

- one statement; `SELECT/INSERT/UPDATE/DELETE/WITH/SHOW/EXPLAIN` only; no `;` and
  no comments;
- `?` and `$n` placeholders are both accepted;
- UPDATE/DELETE require `WHERE` unless `sql_require_where=0`;
- writes require `sql_allow_write=1`; `sql_max_affected` rolls back an oversized
  write;
- SQL bypasses row/column policies: a provider with `tenant_column` or
  `expose_column` refuses it unless `sql_bypass_policies=1`;
- `RETURNING` works on SQLite/PostgreSQL; MySQL returns `affected`/`last_id`;
- `sql_tables` (optional) is a best-effort table allowlist.

`sql_dialect=auto` (default) uses the backend dialect. An explicit dialect that
differs from the backend fails with `DIALECT_MISMATCH`; the SQL is passed through
in the backend dialect, not translated.

Batch and transactions:

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"transaction":true,"statements":[{"sql":"...","params":[]}, ...]}' \
  http://127.0.0.1:18585/v1/batch
curl ... /v1/transaction   # always one transaction
```

Interactive sessions:

```sh
curl -X POST http://127.0.0.1:18585/v1/transaction/sessions
curl -X POST .../v1/transaction/sessions/<id>/query -d '{"sql":"...","params":[]}'
curl -X POST .../v1/transaction/sessions/<id>/commit
curl -X DELETE .../v1/transaction/sessions/<id>
```

The session holds a backend connection and an open transaction for its whole
life: `/query` executes immediately and sees the session's own uncommitted
writes. `/commit` commits; `DELETE` rolls back. One interactive session is
active per provider (a second open returns `409 SESSION_BUSY`); idle sessions
expire after `sql_session_ttl_ms` (default 15 minutes) and are rolled back.

OpenAPI and pg-api compatibility:

```sh
curl http://127.0.0.1:18585/openapi.json
curl http://127.0.0.1:18585/docs
curl -X POST -H 'X-API-Key: secret' -d '{"database":"seed","query":"select ...","params":[]}' \
  http://127.0.0.1:18585/pg/v1/query
```

Mounted datasets (phase 5):

```ini
mount=catalog|sqlite|/var/lib/dbmesh/catalog.db|items
mount=warehouse|postgres|127.0.0.1|5432|seed|seed|warehouse|items
```

```sh
curl -X POST .../v1/datasets/catalog/sql -d '{"sql":"select ... from items"}'
curl -X POST .../v1/exec -d '{"dataset":"catalog","sql":"select ... from items"}'
curl .../v1/datasets
```

Mounts route only the SQL CRUD surface; snapshot/operations/registry stay on the
primary dataset.

### 3.5 Central-first operations

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"operation_id":"op-1","type":"item.create",
       "payload":{"id":9,"name":"omega","price":"90.00"}}' \
  http://127.0.0.1:18585/v1/operations
```

- same `operation_id` + payload → `duplicate`;
- different payload → `409 OPERATION_CONFLICT`;
- `payload.expected_version` → `409 CONFLICT` on mismatch.

Besides create/update/delete, the `items` dataset exposes the domain handler
`item.adjust`, which applies a signed decimal delta to the price:

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"operation_id":"adj-1","type":"item.adjust",
       "payload":{"id":1,"delta":"+5.50","expected_version":1}}' \
  http://127.0.0.1:18585/v1/operations
```

It returns `{"status":"confirmed","result":{"id":1,"price":"15.50","version":3}}`.
A result below zero fails with `409 NEGATIVE_PRICE`, a missing row with
`404 NOT_FOUND`, and a malformed delta with `400 BAD_REQUEST`; the confirmation
also writes an `operation.adjust` audit row. Offline grants may list
`item.adjust` in `allowed_operations`, and `local-write` understands
`item.adjust` on the consumer side.

### 3.6 Offline grants

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"grant_id":"og-1","device_id":"pos-42",
       "allowed_operations":["item.create"],"max_events":10}' \
  http://127.0.0.1:18585/v1/offline-grants
```

Value limits can be set per grant (decimal strings, in the dataset's currency):

```json
{"grant_id":"og-1","device_id":"pos-42",
 "allowed_operations":["item.create"],"max_events":10,
 "max_value":"100.00","max_total_value":"150.00"}
```

The provider stores the limits in cents and enforces them against the event
payload's `price` (or `value`) field:

- `GRANT_VALUE_REQUIRED` – a limit is set and the event has no parseable value;
- `GRANT_VALUE_EXCEEDED` – the event value is above `max_value`;
- `GRANT_TOTAL_VALUE_EXCEEDED` – accepted values plus this event exceed
  `max_total_value`.

The provider-level `grant_max_value`/`grant_max_total_value` cap every issued
grant, including grants that omit the fields. A tampered limit changes the
grant signature and fails with `GRANT_SIGNATURE_INVALID`.

An offline batch sends `"offline": true`, the full token in `"grant"` and one
signature per event:

```json
{"offline":true,"grant":{...},
 "events":[{"event_id":"e1","idempotency_key":"e1","type":"item.create",
            "payload":"...","signature":"..."}]}
```

Event signature (HMAC or Ed25519):

```text
len(event_id):event_id|len(idempotency_key):idempotency_key|len(type):type|len(payload):payload
```

### 3.7 Local outbox

```sh
./out/dbmesh outbox-add sink.db e1
./out/dbmesh outbox-flush-config outbox.conf
./out/dbmesh outbox-status sink.db
./out/dbmesh outbox-show sink.db
```

Internal states are `pending`, `inflight`, `acked` and `dead`. The consumer
exposes the offline statuses required by the spec:

| Offline status | Meaning |
|---|---|
| `offline_pending` | queued locally, not yet sent |
| `syncing` | claimed by a flush/lease |
| `confirmed` | acknowledged by the provider |
| `rejected` | dead-letter after retry exhaustion (transport/system failure) |
| `expired` | the offline deadline passed before delivery |
| `needs_review` | provider rejected the event; the local record is preserved for manual review |

`outbox-add-ttl SINK ID TTL_MS` records a deadline; `outbox-status SINK` first
expires overdue rows, then prints both internal and offline counts:

```text
pending=1 inflight=0 acked=3 dead=1 offline_pending=1 syncing=0 confirmed=3 rejected=0 expired=1 needs_review=0
```

Expired rows are terminal (`dead` + `GRANT_EXPIRED`) and are not sent by
`outbox-flush`. Provider-rejected events become `needs_review` (not `dead`) and
are never removed by `compact`, so the local record survives for review;
`outbox-status` and `status` both include a `needs_review` count.

### 3.7.1 Atomic local write

`local-write` applies a local record change and enqueues the matching outbox
event in the same SQLite transaction:

```sh
./out/dbmesh local-write sink.db '{
  "event_id":"e1","type":"item.create",
  "payload":"{\"id\":1,\"name\":\"alpha\",\"price\":\"10.00\"}"}'
```

- `payload` is a JSON **string** in the same canonical form used by the outbox;
- `item.create`/`item.update` upsert `items_sync`; `item.delete` removes it;
- the event and the local row commit together or not at all;
- replaying the same `event_id` with the same payload returns
  `{"status":"duplicate"}` and changes nothing;
- the same `event_id` with a different payload fails with
  `EVENT_ID_CONFLICT` and rolls back;
- a local write or outbox insert failure returns
  `{"status":"error","error":"LOCAL_WRITE|OUTBOX|..."}` and exits `1`,
  leaving neither the row nor the outbox entry.

### 3.7.2 Audit

Contingency events are written to `dbmesh_audit`:

| Action | Where |
|---|---|
| `grant.issued` | provider, when a grant is issued |
| `grant.used` | provider, when an offline event is accepted |
| `grant.rejected` | provider, when an offline event is rejected |
| `offline.start` / `offline.end` | consumer markers |

Provider log:

```sh
curl -H 'Authorization: Bearer secret' \
  'http://127.0.0.1:18585/v1/audit?limit=100'
```

Consumer:

```sh
./out/dbmesh offline-start sink.db g1
./out/dbmesh offline-end sink.db g1
./out/dbmesh audit sink.db 20
./out/dbmesh audit-status sink.db
```

`audit-status` returns the active grants (start without a later end) and the
counts per action. Every audit row also emits a structured log line:

```json
{"ts_ms":...,"role":"provider","kind":"audit","action":"grant.used",
 "grant_id":"g1","device_id":"","event_id":"ev-1","detail":"1000"}
```

### 3.8 Registry

```sh
./out/dbmesh registry-crawl registry.conf
curl -H 'Authorization: Bearer regsecret' \
  'http://127.0.0.1:18600/v1/registry/datasets?min_trust=50'
curl -H 'Authorization: Bearer regsecret' \
  'http://127.0.0.1:18600/v1/registry/datasets?q=items'
```

Federated query:

```sh
curl -H 'Authorization: Bearer regsecret' -H 'Content-Type: application/json' \
  -d '{"datasets":[{"provider":"p1","dataset":"items","alias":"a"},
                    {"provider":"p2","dataset":"items","alias":"b"}],
       "join":{"left":"a","right":"b","on":"id","type":"inner"},
       "columns":["a.id","a.name","b.name"],"limit":10}' \
  http://127.0.0.1:18600/v1/registry/query
```

Joins can span more than two datasets. Each dataset after the first is joined on
the same `join.on` column, producing a composite row:

```sh
curl -H 'Authorization: Bearer regsecret' -H 'Content-Type: application/json' \
  -d '{"datasets":[{"provider":"p1","dataset":"items","alias":"a"},
                    {"provider":"p2","dataset":"items","alias":"b"},
                    {"provider":"p3","dataset":"items","alias":"c"}],
       "join":{"on":"id","type":"left"},
       "columns":["a.id","a.name","b.name","c.name"],"limit":10}' \
  http://127.0.0.1:18600/v1/registry/query
```

A `left` join keeps rows that miss a later dataset and returns `null` for that
alias. Subqueries and arbitrary SQL are still out of scope.

### 3.8.1 Consumer status, verify and compact

The three commands take the sink config (the same file used by `sync-config`):

```sh
./out/dbmesh status sink.conf
./out/dbmesh verify sink.conf
./out/dbmesh compact sink.conf
```

`status` prints JSON:

```json
{"dataset":"items","cursor":5,"watermark":5,"provider_watermark":5,
 "lag":0,"last_sync_ms":1796215000000,"feed_age_seconds":3,
 "schema_version":1,"rows":2,
 "outbox":{"pending":0,"inflight":0,"acked":2,"dead":0,"needs_review":0},
 "alerts":[]}
```

`lag` is `provider_watermark - cursor`, where the provider watermark is the
change-feed sequence from `/v1/metrics` (`feed_watermark`). A provider that is
unreachable reports `provider_watermark:-1` and `lag:-1`.

`verify` checks the sync state, the cursor/watermark order, the sink columns
against the provider schema and provider reachability. It prints
`{"ok":true|false,...,"errors":[...]}` and exits `1` when a check fails.

`compact` deletes `acked` outbox rows and prints the count. Pending, inflight
and dead entries are kept.

### 3.8.2 Structured logs

The provider and the consumer write one JSON object per line to stdout. The
provider line is emitted for every request, including bad requests, preflight
and rate-limited calls:

```json
{"ts_ms":1796213008449,"role":"provider","request_id":"log-schema-1",
 "method":"GET","path":"/v1/datasets/items/schema","route":"schema",
 "status":200,"latency_ms":2,"dataset":"items","operation_id":""}
```

- `X-Request-ID` is echoed when present; otherwise the provider generates
  `dm-<monotonic>-<seq>`;
- `operation_id` is filled for `POST /v1/operations`;
- the registry emits the same shape with `role:"registry"`.

The consumer emits one line per sync attempt:

```json
{"ts_ms":1796213008449,"role":"consumer","request_id":"cons-1250722366-1",
 "operation":"sync","dataset":"items","status":"ok","cursor":5,
 "watermark":5,"latency_ms":3,"error":""}
```

A failed sync has `status:"error"` and an `error` code (`sink`, `manifest`,
`manifest_signature`, `schema`, `snapshot`, `snapshot_checksum`, `changes`,
`changes_checksum`, `state`).

### 3.8.3 Alerts

Thresholds are disabled at `0`:

```ini
alert_outbox_pending=10
alert_outbox_dead=1
alert_outbox_needs_review=1
alert_lag=100
alert_feed_expiry_seconds=300
```

Active alerts appear in the consumer `status` JSON:

```json
{"alerts":[{"name":"outbox_pending","value":12,"threshold":10}]}
```

and in the provider/registry `/v1/metrics` JSON (`alerts` array for their
outbox). Count alerts fire when the value is **at or above** the threshold;
lag and feed age fire when the value is **above** the threshold. Feed age is
based on the last successful sync recorded in the sink state.

Each active alert also emits a structured log line:

```json
{"ts_ms":...,"role":"consumer","kind":"alert","alert":"outbox_pending",
 "value":12,"threshold":10,"status":"active"}
```

Alerts clear as soon as the value drops below the threshold (or a newer sync
updates the feed age).

### 3.9 Observability

```sh
curl http://127.0.0.1:18585/v1/health
curl http://127.0.0.1:18585/v1/ready
curl -H 'Authorization: Bearer secret' http://127.0.0.1:18585/v1/metrics
```

`/v1/ready` answers `503` when the source fails. `/v1/metrics` reports requests
per route, latency, dataset watermark (`watermark` for the row version and
`feed_watermark` for the change-feed sequence), queries and outbox.

### 3.10 Rate limit and CORS

```ini
rate_limit_per_minute=120
rate_limit_window_ms=60000
cors_allow_origin=https://app.example
```

Excess traffic gets `429 RATE_LIMITED` with `Retry-After` and `X-RateLimit-*`.
`OPTIONS` preflight answers `204`.

## 4. Full scenarios

### 4.1 One-shot sync

```sh
./out/dbmesh sync 18585 /var/lib/dbmesh/sink.db secret
./out/dbmesh dump /var/lib/dbmesh/sink.db
```

### 4.2 Continuous sync

```ini
kind=sqlite
sqlite=/var/lib/dbmesh/sink.db
port=18585
token=secret
sync_interval_ms=5000
sync_max_cycles=0
```

```sh
./out/dbmesh sync-daemon sink.conf
```

The interval uses `sleep_ms` (portable: `nanosleep` on Linux/macOS, `Sleep` on
Windows).

### 4.3 Edge

```sh
./out/dbmesh sync-config sink.conf
./out/dbmesh serve edge.conf
curl -H 'Authorization: Bearer secret' \
  http://127.0.0.1:18610/v1/datasets/items/snapshot?page=1&limit=10
```

### 4.4 mTLS

```ini
listen_port=18620
backend_port=18585
backend_host=127.0.0.1
tls_cert=/etc/dbmesh/server.pem
tls_key=/etc/dbmesh/server.key
client_ca=/etc/dbmesh/ca.pem
```

```sh
./out/dbmesh-tls-proxy proxy.conf
curl --cacert ca.pem --cert client.pem --key client.key \
  https://localhost:18620/v1/health
```

### 4.5 Generic dataset

```sh
./out/dbmesh serve catalog-provider.conf
./out/dbmesh sync-config catalog-sink.conf
./out/dbmesh dump-config catalog-sink.conf
curl -H 'Authorization: Bearer secret' \
  'http://127.0.0.1:18593/v1/datasets/catalog/snapshot?page=1&limit=10'
```

The registry discovers the dataset and federation queries it by name.

### 4.6 Schema evolution

```ini
schema_version=2
column=id|int64
column=name|text
column=price|text
column=version|int64
column=sku|text
```

The consumer adds the column, re-snapshots when `schema_version` changes and
does not drop old sink columns.

## 5. Troubleshooting

| Symptom | Likely cause |
|---|---|
| `canonical request failed` / 401 | wrong or missing token |
| `GRANT_EXPIRED` | grant window expired; issue another |
| `EVENT_SIGNATURE_INVALID` | wrong event signature or key |
| `MANIFEST_SIGNATURE_INVALID` | wrong manifest key or tampered manifest |
| 401 with a JWT | wrong issuer/audience, expired token or signature mismatch |
| `INVALID_COLUMN` | query column outside the published allowlist |
| `BATCH_CHECKSUM_INVALID` | corrupted snapshot/change body |
| `PAGE_TOO_LARGE` | raise `page_max_bytes`/`response_max_bytes` |
| `sync ok` but no rows | check `dump-config` and `schema_version` |
| `409 OPERATION_CONFLICT` | same `operation_id` with a different payload |
| `429 RATE_LIMITED` | lower the rate or raise `rate_limit_per_minute` |
