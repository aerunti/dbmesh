# DBMesh — HTTP(S) Stack Prerequisites

- **Status:** concluído — P0/P1/P2/P3/P4/P5 implementados e testados
- **Versão:** 0.1
- **Data:** 2026-12-02
- **Relacionado:** `TECHNICAL_SPEC.md`, `PRD.md`, `IMPLEMENTATION_STATUS.md`
- **Pacotes afetados:** `seed-libs/http`, `seed-libs/http_tls`, `seed-libs/net`, `seed-libs/tls`

## Estado de implementação (2026-12-02)

Concluído em `seed-libs/http`:

- P0: `http_response_headers`, `http_response_json`, validação de headers;
- P1: `http_target_path`, `http_target_query`, `http_query_value`,
  `http_url_decode`, loop de conexão implementado no DBMesh;
- P2: `http_request_ipv4`/`http_request_ipv6` com método, headers, body,
  Content-Length e timeout.
- P3: `http_tls_request_ipv4/ipv6[_with_ca]` com método, headers, body e
  Content-Length; `https_conn_client`, `https_conn_server`, `https_conn_write`,
  `https_conn_close`, `https_read_request_with_limits` e
  `https_read_response_limits`; verificação de CA, hostname e SNI mantidas.
- P4: `http_stream_response_headers`, `http_stream_write`,
  `http_stream_write_limited` e `http_stream_end`; cliente com
  `http_request_ipv4/ipv6_response_limits` e parser de resposta com limites
  configuráveis até 64 MiB.
- P5: resolução portátil em `seed-libs/net`:
  - hosts file em `/etc/hosts` e
    `C:\Windows\System32\drivers\etc\hosts`;
  - `net_dns_ipv4_system`/`net_dns_ipv6_system` com fallback portátil;
  - `net_dns_ipv4_servers`/`net_dns_ipv6_servers` e variantes com porta para
    resolvedor explícito em qualquer target;
  - `net_resolve`/`net_resolve6`.

Gates P0-P5 cobertos por `dbmesh/tests/e2e.ps1` (Windows) e `e2e.sh`
(Linux/macOS), `dbmesh/tests/stream-e2e.ps1|sh`,
`libs/http/tests/http_tls.sh`, `http_stream.sh`, `net/tests/net_hostname.sh|ps1`
e `net/tests/net_dns_wire.sh`:

- POST autenticado com `Authorization`, `Content-Type` e
  `Idempotency-Key` sobre TLS;
- CA inválida rejeitada;
- servidor HTTPS construído com as primitivas aceita POST e valida headers;
- cliente e servidor preservam verificação de certificado e hostname;
- snapshot autenticado acima de 10 MiB em HTTP/1.1 chunked;
- limite de corpo por rota aplicado no writer (`page_max_bytes`);
- cliente rejeita resposta acima do limite configurado;
- hostname local resolvido pelo hosts file do sistema e usado em
  listen/connect, equivalente aos caminhos IP/loopback do DBMesh;
- resolvedor explícito testado contra um servidor DNS local.

Correção de runtime encontrada no gate macOS arm64:

- o runtime Darwin arm64 não mapeava `sendto`; `net_try_write` retornava
  `io error` e o provider respondia vazio;
- corrigido em `seed-lang/compiler/macos_arm64.sd` (syscall 44 → Darwin 133,
  com `MSG_NOSIGNAL` 0x80000);
- E2E macOS validado com compilador construído a partir da fonte corrigida.

Pendente:

- nenhum gate da Fase 0; itens de hardening fora do MVP: rate limiting/CORS
  completos e mTLS.

O DBMesh usa os contratos P0-P5; o hardening pendente está documentado em
`IMPLEMENTATION_STATUS.md`.

---

## 1. Decisão

O stack HTTP(S) atual do `seed-libs` é suficiente para páginas estáticas e
clientes GET simples, mas **não** é suficiente para a API do DBMesh.

A API do DBMesh exige:

- rotas dinâmicas;
- POST/PUT/DELETE;
- JSON;
- headers de autenticação, idempotência, rate limit e versão;
- respostas com status/content-type/headers;
- snapshots potencialmente grandes;
- cliente HTTP com body e headers;
- servidor e cliente HTTPS;
- limites e timeouts configuráveis;
- comportamento equivalente em Linux, Windows e macOS.

Portanto, a ordem de implementação passa a ser:

```text
Fase 0: melhorar http/http_tls em seed-libs
   ↓
Fase 1: provider/consumer DBMesh
```

Nenhuma rota de API do DBMesh deve ser implementada antes dos gates da Fase 0.

---

## 2. Estado atual

### 2.1 `http` — servidor

Pontos fortes:

- parser HTTP/1.0/1.1 com limites de header/body;
- `http_read_request_with_limits`;
- `http_write_all_with_timeout`;
- keep-alive;
- pools/workers e shutdown;
- `http_response` e helpers.

Limitações para o DBMesh:

| Limitação | Impacto |
|---|---|
| `HttpRoutes` é uma tabela estática `path -> body` | não serve para `/v1/datasets/{name}/changes` |
| rotas estáticas só aceitam GET | não serve para `POST /v1/query` |
| `http_response` é `text/plain` | não serve para JSON |
| resposta não aceita headers extras | falta `Authorization`, `ETag`, `X-RateLimit-*`, `Idempotency-Key` |
| `HTTP_MAX_BODY` fixo em 1 MiB | snapshots grandes exigem paginação forçada |
| não há writer chunked/streaming | bulk sync exige páginas pequenas |
| não há dispatcher de método/path params | cada produto reimplementa parsing de target |

O parser e o reader de request são reutilizáveis. O que falta é uma camada de
**conexão HTTP genérica** e de **resposta com headers**, sem callbacks (a
linguagem não tem function values).

### 2.2 `http` — cliente

Limitações:

| Limitação | Impacto |
|---|---|
| clientes públicos são `http_get*` | consumer não consegue fazer POST de operations/outbox |
| não aceita headers arbitrários | falta `Authorization`, `Content-Type`, assinatura |
| não aceita body | falta JSON de operação |
| resposta já vem parseada, mas sem helper de headers? | precisa `http_header_value`, que existe, mas falta request builder |
| DNS system é Linux `/etc/resolv.conf` | hostnames não são portáveis para Windows/macOS |
| redirects são GET-only | operations não devem seguir redirect |

### 2.3 `http_tls`

Pontos fortes:

- cliente HTTPS GET com CA;
- servidor HTTPS com certificado/chave;
- handshake, timeouts e limites;
- pools/workers.

Limitações:

- servidor HTTPS também usa rotas estáticas GET;
- cliente HTTPS é GET-only;
- não há POST/headers/body;
- não há primitives de conexão TLS para o dispatcher do DBMesh;
- mTLS/client cert não é uma opção de primeira classe;
- validação de CA é por arquivo, sem política explícita de revogação/rotação.

### 2.4 `tls`

O pacote `tls` puro em Seed cobre TLS 1.3 no modelo de sessão owner do
transporte. Ele é útil como alternativa/fallback, mas o caminho atual de HTTP(S)
usa OpenSSL via `http_tls`. A Fase 0 deve padronizar o caminho usado pelo
DBMesh e documentar a diferença.

---

## 3. Requisitos da Fase 0

### 3.1 Servidor HTTP genérico

O `seed-libs/http` deve expor primitivas de conexão, não um framework com
callbacks:

- `http_read_request_with_limits(ref socket, ...)` — já existe;
- `http_write_all_with_timeout(ref socket, ...)` — já existe;
- `http_response_headers(...)` — novo;
- `http_response_json(...)` — novo;
- `http_response_stream/chunked` — novo;
- `http_target_path(target)` — novo;
- `http_target_query(target)` — novo;
- `http_query_value(query, name)` — novo;
- `http_url_decode(text)` / `http_url_encode(text)` — novo;
- `http_method_is(request, method)` — novo;
- header lookup já existe via `http_header_value`.

O dispatcher do DBMesh fica no DBMesh, não no `http`:

```text
accept → read request → auth → route match → handler → response → write
```

Isso preserva a regra de não adicionar function values/callbacks à linguagem.

### 3.2 Resposta JSON e headers

Novo contrato mínimo:

```text
http_response_headers(status, reason, content_type,
                      headers: List[string], body, keep_alive) -> string
http_response_json(status, reason, json, headers, keep_alive) -> string
```

`headers` usa linhas já validadas (`Name: value`), sem CRLF injection.
Helpers:

- `http_header_add(ref headers, name, value)`;
- `http_response_no_content(status, headers)`;
- `http_response_error_json(status, code, message, headers)`.

Requisitos:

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
- CORS opcional.

Limites:

- header name/value validados;
- sem CR/LF;
- tamanho total de headers limitado;
- status 100..599.

### 3.3 Corpo e streaming

Para snapshots e feeds:

- manter paginação por `limit`/`page`;
- adicionar resposta chunked/streaming para páginas grandes;
- permitir body de resposta acima de 1 MiB de forma controlada;
- impor backpressure e timeout total;
- permitir `Content-Encoding` futuro (gzip), mas não obrigatório no MVP.

MVP aceitável:

- páginas de snapshot < 1 MiB, com `next_page`;
- sem chunked obrigatório.

Fase 0 recomendada:

- writer chunked + testes com 10 MiB;
- limite configurável por rota.

### 3.4 Cliente HTTP genérico

Novo contrato:

```text
http_request(method, host, port, path, headers, body, options)
  -> HttpResponse
```

Opções:

- `timeout_ms`;
- `max_body_bytes`;
- `follow_redirects`;
- `read_only`/no redirect para operações;
- `host_header`;
- IPv4/IPv6.

Resposta:

- status, reason, headers, body;
- corpo bruto e parseado quando aplicável;
- headers acessíveis por `http_header_value`.

O cliente deve permitir:

```http
POST /v1/outbox HTTP/1.1
Host: ...
Authorization: Bearer ...
Content-Type: application/json
Idempotency-Key: ...
```

### 3.5 Cliente e servidor HTTPS genéricos

`http_tls` deve expor primitivas de conexão:

```text
https_conn_open(socket, server_name, ca_file) -> Result[bytes, string]
https_conn_accept(socket, cert_file, key_file) -> Result[bytes, string]
https_conn_read_request_with_limits(ref tls, ...) -> HttpRequest
https_conn_write_all_with_timeout(ref tls, data, timeout_ms) -> Result[int,string]
https_conn_close(ref tls)
```

E um cliente:

```text
https_request(method, host, port, path, headers, body, ca_file, options)
  -> HttpResponse
```

Requisitos:

- TLS 1.2+ (preferir 1.3);
- verificação de CA;
- SNI;
- hostname verification;
- timeout de handshake/leitura/escrita;
- certificado/chave do servidor;
- opcional mTLS/client cert;
- erros distintos de handshake, CA, timeout e protocolo.

### 3.6 DNS portátil

Hoje `http_get_url`/`net_dns_*_system` usam `/etc/resolv.conf`, o que é Linux-only.

Para o DBMesh em Windows/macOS:

- implementar resolução portátil (system resolver) em `seed-libs/net`;
- ou exigir endpoints por IP no MVP e documentar a limitação;
- ou permitir resolver configurado/`resolver` explícito.

Decisão recomendada:

- MVP aceita IP literal + hostname via resolvedor explícito;
- Fase 0 adiciona resolução de sistema portátil;
- URLs públicas com hostname só depois disso.

Sem isso, o product não é “DNS-like” de verdade no Windows/macOS.

### 3.7 Segurança e limites

Obrigatório:

- TLS fora de loopback;
- limite de header/body;
- timeout de request total;
- slowloris protection;
- limite de conexões;
- rate limit;
- validação de header;
- não logar Authorization/body sensível;
- resposta 401/403/429 consistente;
- `Cache-Control: no-store` em dados autenticados;
- `Vary`/CORS quando aplicável.

---

## 4. Gates de aceitação

A Fase 0 só fecha quando:

1. Um servidor HTTP em Seed responde `POST /v1/query` com JSON e headers.
2. Um servidor HTTP em Seed responde 401/403/429 com JSON.
3. Um servidor HTTP em Seed responde path params (`/v1/datasets/{name}/changes`).
4. Um cliente HTTP em Seed envia POST com body, Authorization e
   `Idempotency-Key`.
5. Um cliente HTTPS em Seed envia POST com CA e rejeita CA inválida.
6. Um servidor HTTPS em Seed aceita POST com cert/chave.
7. Snapshot paginado > 10 MiB funciona sem estourar 1 MiB por resposta.
8. Keep-alive, timeout, body limit e slowloris têm testes.
9. O comportamento é equivalente em Linux, Windows e macOS.
10. Nenhum segredo aparece em logs/erros.
11. O DBMesh provider consegue montar as rotas do MVP sem depender de rotas
    estáticas do `http`.
12. O consumer consegue chamar operations/outbox via HTTPS.

---

## 5. Fora de escopo da Fase 0

- HTTP/2;
- HTTP/3/QUIC;
- WebSocket;
- gRPC;
- compressão obrigatória;
- framework MVC;
- callbacks/function values;
- roteamento com regex complexo;
- proxy reverso embutido.

---

## 6. Plano de implementação

### P0 — Resposta com headers/JSON

- `http_response_headers`;
- `http_response_json`;
- helpers de headers;
- testes de injeção/limites.

### P1 — Primitivas de conexão

- target/path/query/url encode/decode;
- documentar o loop accept → read → dispatch → write;
- testes com POST.

### P2 — Cliente HTTP genérico

- request com método/headers/body;
- timeout/limites;
- POST para operations/outbox.

### P3 — HTTPS genérico

- conexão TLS servidor/cliente;
- POST/headers/body;
- CA/hostname/SNI;
- testes de falha TLS.

### P4 — Streaming/paginação

- chunked/streaming;
- limites configuráveis;
- snapshot > 10 MiB.

### P5 — DNS portátil

- resolução de sistema em Windows/macOS;
- testes com hostname local.

### P6 — Integração DBMesh

- provider usa primitivas da Fase 0;
- consumer usa cliente HTTPS;
- testes end-to-end.

---

## 7. Impacto no DBMesh

Bloqueado até P0-P3:

- API HTTP do provider;
- consumer HTTP/HTTPS;
- operations/outbox.

Pode começar antes de P5:

- endpoints por IP/loopback;
- testes locais.

Não iniciar antes de P0-P3:

- `POST /v1/query`;
- `POST /v1/operations`;
- `POST /v1/outbox`;
- autenticação por header;
- respostas JSON com rate limit/idempotência.

---

## 8. Decisões abertas

1. Chunked é obrigatório no MVP ou paginação < 1 MiB basta?
2. Qual biblioteca TLS é o caminho oficial: OpenSSL via `http_tls` ou `tls` puro?
3. mTLS é MVP ou fase 2?
4. DNS portátil entra na Fase 0 ou o MVP exige IP?
5. Limite máximo de body por rota: global ou por dataset?
6. Compressão gzip no MVP?
7. `http_tls` deve expor sessão `bytes` ou um handle opaco `int`?
8. Como representar headers multi-valor (`Set-Cookie`, `Vary`)?
