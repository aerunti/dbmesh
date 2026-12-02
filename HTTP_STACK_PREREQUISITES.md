# DBMesh — HTTP(S) Stack Prerequisites

- **Status:** done — P0/P1/P2/P3/P4/P5 implemented and tested
- **Version:** 0.1
- **Date:** 2026-12-02
- **Related:** `TECHNICAL_SPEC.md`, `PRD.md`, `IMPLEMENTATION_STATUS.md`
- **Affected packages:** `seed-libs/http`, `seed-libs/http_tls`, `seed-libs/net`, `seed-libs/tls`

## Implementation status (2026-12-02)

Completed in `seed-libs/http`:

- P0: `http_response_headers`, `http_response_json`, header validation;
- P1: `http_target_path`, `http_target_query`, `http_query_value`,
  `http_url_decode`, connection loop implemented in DBMesh;
- P2: `http_request_ipv4`/`http_request_ipv6` with method, headers, body,
  Content-Length and timeout.
- P3: `http_tls_request_ipv4/ipv6[_with_ca]` with method, headers, body and
  Content-Length; `https_conn_client`, `https_conn_server`, `https_conn_write`,
  `https_conn_close`, `https_read_request_with_limits` and
  `https_read_response_limits`; CA, hostname and SNI verification preserved.
- P4: `http_stream_response_headers`, `http_stream_write`,
  `http_stream_write_limited` and `http_stream_end`; client with
  `http_request_ipv4/ipv6_response_limits` and response parser with
  configurable limits up to 64 MiB.
- P5: portable resolution in `seed-libs/net`:
  - hosts file at `/etc/hosts` and
    `C:\Windows\System32\drivers\etc\hosts`;
  - `net_dns_ipv4_system`/`net_dns_ipv6_system` with portable fallback;
  - `net_dns_ipv4_servers`/`net_dns_ipv6_servers` and port variants for an
    explicit resolver on any target;
  - `net_resolve`/`net_resolve6`.

P0-P5 gates covered by `dbmesh/tests/e2e.ps1` (Windows) and `e2e.sh`
(Linux/macOS), `dbmesh/tests/stream-e2e.ps1|sh`,
`libs/http/tests/http_tls.sh`, `http_stream.sh`, `net/tests/net_hostname.sh|ps1`
and `net/tests/net_dns_wire.sh`:

- authenticated POST with `Authorization`, `Content-Type` and
  `Idempotency-Key` over TLS;
- invalid CA rejected;
- HTTPS server built with the primitives accepts POST and validates headers;
- client and server preserve certificate and hostname verification;
- authenticated snapshot above 10 MiB over HTTP/1.1 chunked;
- per-route body limit enforced in the writer (`page_max_bytes`);
- client rejects a response above the configured limit;
- local hostname resolved by the system hosts file and used in
  listen/connect, equivalent to the DBMesh IP/loopback paths;
- explicit resolver tested against a local DNS server.

Runtime fix found in the macOS arm64 gate:

- the Darwin arm64 runtime did not map `sendto`; `net_try_write` returned
  `io error` and the provider responded empty;
- fixed in `seed-lang/compiler/macos_arm64.sd` (syscall 44 → Darwin 133,
  with `MSG_NOSIGNAL` 0x80000);
- macOS E2E validated with a compiler built from the fixed source.

Pending:

- no Phase 0 gate; hardening items outside the MVP: full rate limiting/CORS
  and mTLS.

The DBMesh uses the P0-P5 contracts; pending hardening is documented in
`IMPLEMENTATION_STATUS.md`.

---

## 1. Decision

The current HTTP(S) stack in `seed-libs` is sufficient for static pages and
simple GET clients, but **not** sufficient for the DBMesh API.

The DBMesh API requires:

- dynamic routes;
- POST/PUT/DELETE;
- JSON;
- authentication, idempotency, rate limit and version headers;
- responses with status/content-type/headers;
- potentially large snapshots;
- HTTP client with body and headers;
- HTTPS server and client;
- configurable limits and timeouts;
- equivalent behavior on Linux, Windows and macOS.

Therefore, the implementation order becomes:

```text
Fase 0: melhorar http/http_tls em seed-libs
   ↓
Fase 1: provider/consumer DBMesh
```

No DBMesh API route should be implemented before the Phase 0 gates.

---

## 2. Current state

### 2.1 `http` — server

Strengths:

- HTTP/1.0/1.1 parser with header/body limits;
- `http_read_request_with_limits`;
- `http_write_all_with_timeout`;
- keep-alive;
- pools/workers and shutdown;
- `http_response` and helpers.

Limitations for DBMesh:

| Limitation | Impact |
|---|---|
| `HttpRoutes` is a static `path -> body` table | does not work for `/v1/datasets/{name}/changes` |
| static routes only accept GET | does not work for `POST /v1/query` |
| `http_response` is `text/plain` | does not work for JSON |
| response does not accept extra headers | missing `Authorization`, `ETag`, `X-RateLimit-*`, `Idempotency-Key` |
| `HTTP_MAX_BODY` fixed at 1 MiB | large snapshots require forced pagination |
| no chunked/streaming writer | bulk sync requires small pages |
| no method/path params dispatcher | each product reimplements target parsing |

The request parser and reader are reusable. What is missing is a **generic
HTTP connection** layer and a **response with headers** layer, without
callbacks (the language has no function values).

### 2.2 `http` — client

Limitations:

| Limitation | Impact |
|---|---|
| public clients are `http_get*` | consumer cannot POST operations/outbox |
| does not accept arbitrary headers | missing `Authorization`, `Content-Type`, signature |
| does not accept body | missing operation JSON |
| response is already parsed, but without a headers helper? | needs `http_header_value`, which exists, but the request builder is missing |
| system DNS is Linux `/etc/resolv.conf` | hostnames are not portable to Windows/macOS |
| redirects are GET-only | operations must not follow redirects |

### 2.3 `http_tls`

Strengths:

- HTTPS GET client with CA;
- HTTPS server with certificate/key;
- handshake, timeouts and limits;
- pools/workers.

Limitations:

- HTTPS server also uses static GET routes;
- HTTPS client is GET-only;
- no POST/headers/body;
- no TLS connection primitives for the DBMesh dispatcher;
- mTLS/client cert is not a first-class option;
- CA validation is per file, without an explicit revocation/rotation policy.

### 2.4 `tls`

The pure Seed `tls` package covers TLS 1.3 in the transport owner session
model. It is useful as an alternative/fallback, but the current HTTP(S) path
uses OpenSSL via `http_tls`. Phase 0 must standardize the path used by
DBMesh and document the difference.

---

## 3. Phase 0 requirements

### 3.1 Generic HTTP server

`seed-libs/http` should expose connection primitives, not a framework with
callbacks:

- `http_read_request_with_limits(ref socket, ...)` — already exists;
- `http_write_all_with_timeout(ref socket, ...)` — already exists;
- `http_response_headers(...)` — new;
- `http_response_json(...)` — new;
- `http_response_stream/chunked` — new;
- `http_target_path(target)` — new;
- `http_target_query(target)` — new;
- `http_query_value(query, name)` — new;
- `http_url_decode(text)` / `http_url_encode(text)` — new;
- `http_method_is(request, method)` — new;
- header lookup already exists via `http_header_value`.

The DBMesh dispatcher stays in DBMesh, not in `http`:

```text
accept → read request → auth → route match → handler → response → write
```

This preserves the rule of not adding function values/callbacks to the
language.

### 3.2 JSON response and headers

New minimal contract:

```text
http_response_headers(status, reason, content_type,
                      headers: List[string], body, keep_alive) -> string
http_response_json(status, reason, json, headers, keep_alive) -> string
```

`headers` uses already validated lines (`Name: value`), without CRLF injection.
Helpers:

- `http_header_add(ref headers, name, value)`;
- `http_response_no_content(status, headers)`;
- `http_response_error_json(status, code, message, headers)`.

Requirements:

- `Content-Type: application/json; charset=utf-8`;
- `Content-Length`;
- `Connection`;
- `Cache-Control`;
- `ETag`;
- `X-Request-Id`;
- `X-RateLimit-*`;
- `Retry-After`;
- `WWW-Authenticate`;
- `Idempotency-Key` (request);
- optional CORS.

Limits:

- header name/value validated;
- no CR/LF;
- total header size limited;
- status 100..599.

### 3.3 Body and streaming

For snapshots and feeds:

- keep pagination by `limit`/`page`;
- add chunked/streaming response for large pages;
- allow a response body above 1 MiB in a controlled way;
- enforce backpressure and a total timeout;
- allow future `Content-Encoding` (gzip), but not mandatory in the MVP.

Acceptable MVP:

- snapshot pages < 1 MiB, with `next_page`;
- no mandatory chunked.

Recommended Phase 0:

- chunked writer + tests with 10 MiB;
- configurable limit per route.

### 3.4 Generic HTTP client

New contract:

```text
http_request(method, host, port, path, headers, body, options)
  -> HttpResponse
```

Options:

- `timeout_ms`;
- `max_body_bytes`;
- `follow_redirects`;
- `read_only`/no redirect for operations;
- `host_header`;
- IPv4/IPv6.

Response:

- status, reason, headers, body;
- raw and parsed body when applicable;
- headers accessible via `http_header_value`.

The client must allow:

```http
POST /v1/outbox HTTP/1.1
Host: ...
Authorization: Bearer ...
Content-Type: application/json
Idempotency-Key: ...
```

### 3.5 Generic HTTPS client and server

`http_tls` should expose connection primitives:

```text
https_conn_open(socket, server_name, ca_file) -> Result[bytes, string]
https_conn_accept(socket, cert_file, key_file) -> Result[bytes, string]
https_conn_read_request_with_limits(ref tls, ...) -> HttpRequest
https_conn_write_all_with_timeout(ref tls, data, timeout_ms) -> Result[int,string]
https_conn_close(ref tls)
```

And a client:

```text
https_request(method, host, port, path, headers, body, ca_file, options)
  -> HttpResponse
```

Requirements:

- TLS 1.2+ (prefer 1.3);
- CA verification;
- SNI;
- hostname verification;
- handshake/read/write timeout;
- server certificate/key;
- optional mTLS/client cert;
- distinct errors for handshake, CA, timeout and protocol.

### 3.6 Portable DNS

Today `http_get_url`/`net_dns_*_system` use `/etc/resolv.conf`, which is Linux-only.

For DBMesh on Windows/macOS:

- implement portable resolution (system resolver) in `seed-libs/net`;
- or require IP endpoints in the MVP and document the limitation;
- or allow a configured resolver/explicit `resolver`.

Recommended decision:

- MVP accepts literal IP + hostname via explicit resolver;
- Phase 0 adds portable system resolution;
- public URLs with hostname only after that.

Without this, the product is not truly "DNS-like" on Windows/macOS.

### 3.7 Security and limits

Mandatory:

- TLS outside loopback;
- header/body limit;
- total request timeout;
- slowloris protection;
- connection limit;
- rate limit;
- header validation;
- do not log Authorization/sensitive body;
- consistent 401/403/429 response;
- `Cache-Control: no-store` on authenticated data;
- `Vary`/CORS when applicable.

---

## 4. Acceptance gates

Phase 0 only closes when:

1. A Seed HTTP server responds to `POST /v1/query` with JSON and headers.
2. A Seed HTTP server responds 401/403/429 with JSON.
3. A Seed HTTP server responds to path params (`/v1/datasets/{name}/changes`).
4. A Seed HTTP client sends POST with body, Authorization and
   `Idempotency-Key`.
5. A Seed HTTPS client sends POST with CA and rejects an invalid CA.
6. A Seed HTTPS server accepts POST with cert/key.
7. A paginated snapshot > 10 MiB works without exceeding 1 MiB per response.
8. Keep-alive, timeout, body limit and slowloris have tests.
9. Behavior is equivalent on Linux, Windows and macOS.
10. No secret appears in logs/errors.
11. The DBMesh provider can build the MVP routes without depending on static
    `http` routes.
12. The consumer can call operations/outbox over HTTPS.

---

## 5. Out of scope for Phase 0

- HTTP/2;
- HTTP/3/QUIC;
- WebSocket;
- gRPC;
- mandatory compression;
- MVC framework;
- callbacks/function values;
- routing with complex regex;
- embedded reverse proxy.

---

## 6. Implementation plan

### P0 — Response with headers/JSON

- `http_response_headers`;
- `http_response_json`;
- header helpers;
- injection/limit tests.

### P1 — Connection primitives

- target/path/query/url encode/decode;
- document the accept → read → dispatch → write loop;
- tests with POST.

### P2 — Generic HTTP client

- request with method/headers/body;
- timeout/limits;
- POST to operations/outbox.

### P3 — Generic HTTPS

- server/client TLS connection;
- POST/headers/body;
- CA/hostname/SNI;
- TLS failure tests.

### P4 — Streaming/pagination

- chunked/streaming;
- configurable limits;
- snapshot > 10 MiB.

### P5 — Portable DNS

- system resolution on Windows/macOS;
- tests with a local hostname.

### P6 — DBMesh integration

- provider uses Phase 0 primitives;
- consumer uses the HTTPS client;
- end-to-end tests.

---

## 7. Impact on DBMesh

Blocked until P0-P3:

- provider HTTP API;
- consumer HTTP/HTTPS;
- operations/outbox.

Can start before P5:

- endpoints by IP/loopback;
- local tests.

Do not start before P0-P3:

- `POST /v1/query`;
- `POST /v1/operations`;
- `POST /v1/outbox`;
- header authentication;
- JSON responses with rate limit/idempotency.

---

## 8. Open decisions

1. Is chunked mandatory in the MVP, or is pagination < 1 MiB enough?
2. Which TLS library is the official path: OpenSSL via `http_tls` or pure `tls`?
3. Is mTLS MVP or phase 2?
4. Does portable DNS go into Phase 0, or does the MVP require IP?
5. Maximum body limit per route: global or per dataset?
6. gzip compression in the MVP?
7. Should `http_tls` expose a `bytes` session or an opaque `int` handle?
8. How to represent multi-value headers (`Set-Cookie`, `Vary`)?
