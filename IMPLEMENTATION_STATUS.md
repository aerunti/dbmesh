# DBMesh — Implementation Status

- **Data:** 2026-12-02
- **Versão do slice:** 0.3
- **Estado:** vertical slice executável em Windows, Linux e macOS arm64;
  especificação completa ainda parcial

---

## 1. Entregue

### 1.1 `seed-libs/http` — Fase 0 P0-P5

- `http_response_headers` e `http_response_json`;
- validação de headers de resposta/request;
- `http_target_path`, `http_target_query`, `http_query_value`,
  `http_url_decode`;
- `http_request_ipv4`/`http_request_ipv6` — cliente HTTP com método, headers,
  body, timeout e Content-Length;
- `http_tls_request_ipv4/ipv6[_with_ca]` — POST/headers/body sobre TLS com CA,
  hostname e SNI;
- `https_conn_client`, `https_conn_server`, `https_conn_write`,
  `https_conn_close`, `https_read_request_with_limits`,
  `https_read_response_limits` — primitivas TLS;
- `http_stream_response_headers`, `http_stream_write`,
  `http_stream_write_limited`, `http_stream_end` — resposta chunked com limite
  por rota;
- `http_request_ipv4/ipv6_response_limits` e parser de resposta com limite
  configurável até 64 MiB;
- testes: `http_test.sd`, `http_tls.sh`, `https_generic_test.sd`,
  `https_generic_server_test.sd`, `http_stream.sh`, `http_stream_test.sd`.

### 1.2 `seed-libs/net` — P5 DNS portátil

- hosts file do sistema em `/etc/hosts` e
  `C:\Windows\System32\drivers\etc\hosts`;
- `net_dns_ipv4_system`/`net_dns_ipv6_system` com fallback portátil;
- `net_dns_ipv4_servers`/`net_dns_ipv6_servers` e variantes `_port` para
  resolvedor explícito em qualquer target;
- `net_resolve`/`net_resolve6`;
- testes: `net/tests/net_hostname.sh|ps1`, `net_hostname_test.sd`,
  `net_dns_wire.sh` (lista de resolvedores explícita).

### 1.3 `seed-libs/sqlite`

- `sqlite_open_readonly` — abre arquivo existente sem create/write.

### 1.4 DBMesh

- provider com dispatcher HTTP próprio;
- datasets genéricos read-only: `dataset`, `table`, `role`, `access`,
  `write_mode`, `primary_key` e `column` configuráveis, com manifesto, schema,
  snapshot, query, registry e federation próprios; o dataset `items` mantém
  escrita/grants;
- CDC por tabela publicada: `<tabela>_change_log` e triggers `<tabela>_cdc_*`
  em SQLite, PostgreSQL e MySQL/MariaDB, com cursor em `seq`;
- escrita central-first em datasets genéricos: `<dataset>.create/update/delete`,
  idempotência, `expected_version`, versão atribuída pelo servidor e CDC;
- grants offline e outbox para datasets genéricos, com allowlist por operação;
- manifesto assinado com HMAC-SHA256/Ed25519 quando o provider tem chave e
  verificação no consumer (`require_manifest_signature` opcional para exigir);
- discovery público em `/.well-known/dbmesh.json` com auth, manifesto e
  endpoints por dataset;
- `access=public` com leitura anônima de manifesto/schema/snapshot/changes/query
  e rate limit; escrita/grants/outbox/métricas continuam autenticados;

- consumer CLI;
- manifesto `dbmesh/manifest/v1` com dataset `items`;
- auth Bearer/API key;
- snapshot chunked e change feed incremental;
- provider sources SQLite, PostgreSQL e MySQL;
- consumer sinks SQLite, PostgreSQL e MySQL;
- central-first operations com idempotência (`POST /v1/operations`) nos
  sources SQLite, PostgreSQL e MySQL, com tabela de idempotência transacional;
- grants offline assinados com HMAC-SHA256 ou Ed25519 (`POST /v1/offline-grants`) e
  ingestão de outbox nos três sources;
- assinatura HMAC-SHA256 ou Ed25519 por evento com canonicalização por tamanho,
  verificação nos três sources e rejeição de evento adulterado/ausente;
- `require_event_signature` exige assinatura também em lotes online;
- outbox com lease (`inflight`), retry exponencial, `next_attempt_ms`,
  `outbox_max_attempts` e dead-letter com `last_error`;
- registry/index metadata-only: crawl de manifestos, providers, datasets,
  busca e consulta por dataset;
- query federation read-only: `POST /v1/query` no provider e
  `POST /v1/registry/query` no registry, com whitelist de colunas/operadores,
  merge de linhas, limite global, `sources` e `errors`;
- schema evolution: `GET /v1/datasets/items/schema`, `schema_version` no
  manifesto/registry, colunas configuráveis, add/rename/drop propagados ao
  consumer e registry, com migração não destrutiva no sink;
- mTLS no provider/registry via `dbmesh-tls-proxy`: certificado de servidor,
  CA de cliente e exigência de certificado de cliente;
- rate limiting por identidade com janela configurável, 429, `Retry-After` e
  `X-RateLimit-*`; CORS com preflight, origem `*`/exata e headers permitidos;
- observabilidade: `/v1/ready` e `/v1/registry/ready` com status da dependência;
  `/v1/metrics` e `/v1/registry/metrics` com requests/rotas/latência, watermark,
  queries, providers/lag, datasets e contadores de outbox;
- relógio de parede portátil em `seed-libs/time` (`time_now_ms`), com
  `clock_epoch_ms` no compilador; grants e timestamps usam epoch real em
  Windows/Linux/macOS e sobrevivem a restart;
- registry trust/ranking: `trust` por provider, `rank`, filtro `min_trust` e
  ordenação por confiança;
- federation pushdown/join/agregação: filtros/colunas/limite por alias,
  `inner`/`left` join, `count`/`sum` com `group_by` e metadados `pushdown`;
- outbox local com retry e ingestão idempotente;
- `page_max_bytes` por rota e `response_max_bytes` no consumer;
- comandos:
  - `serve CONFIG`
  - `sync PORT SINK TOKEN`
  - `sync-config CONFIG`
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

### 1.5 Testes executáveis

- `tests/e2e.ps1` — Windows;
- `tests/e2e.sh` — Linux e macOS;
- `tests/stream-e2e.ps1`/`stream-e2e.sh` — snapshot autenticado >10 MiB e
  recusa por `page_max_bytes`;
- `tests/postgres-e2e.sh`, `tests/mysql-e2e.sh`;
- `tests/postgres-ops-e2e.sh`, `tests/mysql-ops-e2e.sh` - operations,
  idempotência transacional, grants assinados, assinatura por evento e outbox;
- `tests/outbox-lease-e2e.sh` - lease, retry/backoff e dead-letter contra
  SQLite, PostgreSQL e MySQL;
- `tests/registry-e2e.sh` - registro, atualização e consulta de datasets no
  registry metadata-only;
- `tests/query-federation-e2e.sh` - query federada read-only, filtros entre
  providers, limite e autenticação;
- `tests/schema-evolution-e2e.sh` - add, rename e drop de colunas via provider,
  consumer e registry;
- `tests/mtls-e2e.sh` - CA, certificado de servidor, cliente aceito, sem
  certificado e certificado de outra CA rejeitados;
- `tests/rate-limit-cors-e2e.sh` - 429, headers de limite, preflight e CORS
  restrito;
- `tests/federation-join-e2e.sh` - trust/rank, min_trust, inner/left join,
  pushdown, count/sum e group_by;
- `tests/grant-clock-e2e.ps1` - epoch wall clock e grant expirado após restart
  do provider no Windows;
- `tests/mariadb-e2e.sh` - provider e consumer MariaDB 11, operação
  central-first, CDC e sink;
- `tests/edge-placement-e2e.sh` / `tests/edge-placement-e2e.ps1` - espelho
  sincronizado servindo manifesto `edge`, snapshot/query read-only, feed vazio
  e escrita `501`;
- `tests/generic-dataset-e2e.sh` - dataset `catalog` configurado, manifesto
  `reference`/`write_mode=none`, snapshot/query, feed, registry e federation;
- `tests/generic-cdc-e2e.sh` (SQLite/PostgreSQL/MySQL) e
  `tests/generic-cdc-e2e.ps1` - change log/triggers por tabela, insert/update/
  delete e ausência de replay para um dataset genérico;
- `tests/generic-write-e2e.sh` (SQLite/PostgreSQL/MySQL) e
  `tests/generic-write-e2e.ps1` - operações central-first em dataset genérico,
  idempotência, `expected_version`, delete, CDC, grant offline, allowlist e
  limite de eventos;
- `tests/manifest-signature-e2e.sh` (SQLite/PostgreSQL/MySQL) e
  `tests/manifest-signature-e2e.ps1` - assinatura HMAC/Ed25519 do manifesto,
  sync com a chave correta, chave errada, manifesto ausente e
  `require_manifest_signature`;
- `tests/public-read-e2e.sh` (SQLite/PostgreSQL/MySQL) e
  `tests/public-read-e2e.ps1` - discovery público, leitura anônima com
  `access=public`, 429 com `Retry-After`, escrita/métricas 401 e dataset
  autenticado fechado;
- `tests/cdc-e2e.sh` (SQLite/PostgreSQL/MySQL) e `tests/cdc-e2e.ps1` -
  triggers, sequência do change log, upsert/update/delete e ausência de replay;
- `tests/daemon-e2e.sh` / `tests/daemon-e2e.ps1` - daemon com ciclos
  repetidos, mutação durante a execução e aplicação incremental;
- `tests/ed25519-e2e.sh` / `tests/ed25519-e2e.ps1` - grants e eventos assinados
  com Ed25519, chave errada, grant adulterado e outbox assinado pelo consumer;
- `tests/observability-e2e.sh` - métricas de requests/rotas/latência, readiness
  com fonte indisponível, watermark/queries, providers/lag e outbox;
- `tests/postgres-sink-e2e.sh`, `tests/mysql-sink-e2e.sh`.

Cenários: snapshot, feed incremental, update/insert/delete, 401, POST JSON,
operação confirmada/idempotente/conflito, replicação, grant emitido, lote
offline autorizado, grant adulterado rejeitado, outbox com retry, streaming
>10 MiB e limite por rota.

---

## 2. Evidência

### Windows

```text
pwsh -File C:\dev\seed\dbmesh\tests\e2e.ps1
=> ok

pwsh -File C:\dev\seed\dbmesh\tests\stream-e2e.ps1
=> ok

pwsh -File C:\dev\seed\libs\run-tests.ps1 -Package net
=> ok net, ok net-hostname
```

### Linux

```text
bash /opt/sandbox/dbmesh/tests/e2e.sh /root/seedlang/.build/seedc
=> ok

bash /opt/sandbox/dbmesh/tests/stream-e2e.sh /root/seedlang/.build/seedc
=> ok

bash /opt/sandbox/libs/http/tests/http_tls.sh ...
=> http-tls: ok

bash /opt/sandbox/libs/http/tests/http_stream.sh ...
=> http-stream: ok

bash /opt/sandbox/libs/net/tests/net_hostname.sh ...
=> net-hostname: ok

bash /opt/sandbox/libs/net/tests/net_dns_wire.sh ...
=> net-dns-wire: ... ok
```

### macOS arm64

```text
tests/e2e.sh => ok
tests/stream-e2e.sh => ok
net_hostname server/client (localhost resolvido) => ready, ok
```

O compilador macOS arm64 da release 0.1.4-alpha não mapeava `sendto`; o fix está
em `seed-lang/compiler/macos_arm64.sd` (commit `1b39ba1`) e o E2E usa um
compilador construído a partir dessa fonte.

### Assinaturas Ed25519

```text
Windows:
pwsh -File tests/ed25519-e2e.ps1
=> ok

Linux:
bash tests/ed25519-e2e.sh /root/seedlang/.build/seedc
=> ok

macOS arm64:
bash tests/ed25519-e2e.sh /Users/x/fake-seedc.sh
=> ok

seed-libs:
ok ed25519
```

Os testes usam os vetores RFC 8032, assinam grants e eventos com a chave
privada, rejeitam evento adulterado, chave errada e grant adulterado, e fazem o
consumer assinar o próprio outbox antes do flush.

### Wall clock e grants

```text
Windows:
pwsh -File tests/grant-clock-e2e.ps1
=> ok

Linux/macOS:
seed-libs time/time_test.sd
=> ok
```

Cobre `valid_from_ms` em epoch (> 1.6e12), grant curto expirado após
parar/sleep 3s/reiniciar o provider e `GRANT_EXPIRED`, evento não gravado,
e grant longo aceito após o restart. `clock_monotonic_ms` continua sendo usado
para outbox/backoff.

### Trust/ranking e federation avançada

```text
bash tests/federation-join-e2e.sh /root/seedlang/.build/seedc
=> ok

macOS arm64:
bash tests/federation-join-e2e.sh /Users/x/fake-seedc.sh
=> ok
```

Cobre trust 90/10 com rank 1/2, filtro `min_trust=50`, inner join
(`beta` + `beta-v2`), left join com `null`, pushdown de filtros/colunas,
count total, group_by por nome e sum de `version`.

### Observabilidade

```text
bash tests/observability-e2e.sh /root/seedlang/.build/seedc
=> ok

macOS arm64:
bash tests/observability-e2e.sh /Users/x/fake-seedc.sh
=> ok
```

Cobre `/v1/ready` (`source:ok`), `/v1/metrics` com requests/rotas/latência,
watermark, queries/rows/snapshot_pages e outbox; `/v1/registry/ready`,
`/v1/registry/metrics` com providers, `max_lag_ms`, datasets e outbox pending;
401 sem token; e 503 `not_ready` após remover a fonte SQLite.

### Rate limiting e CORS

```text
bash tests/rate-limit-cors-e2e.sh /root/seedlang/.build/seedc
=> ok

macOS arm64:
bash tests/rate-limit-cors-e2e.sh /Users/x/fake-seedc.sh
=> ok
```

Cobre provider com limite 3/janela, 4ª requisição `429 RATE_LIMITED`,
`Retry-After` e `X-RateLimit-*`; CORS `*`; registry com origem exata, origem
não permitida sem header, preflight `204` e limite 2.

### mTLS

```text
bash tests/mtls-e2e.sh /root/seedlang/.build/seedc
=> ok

macOS arm64:
bash tests/mtls-e2e.sh /Users/x/fake-seedc-mtls.sh
=> ok
```

Cobre provider e registry atrás de `dbmesh-tls-proxy`: curl/Seed client com
certificado aceito; cliente sem certificado rejeitado; cliente de outra CA
rejeitado; schema e registry autenticados via TLS; primitiva
`https_conn_client_mtls` no cliente Seed.

### Schema evolution

```text
bash tests/schema-evolution-e2e.sh /root/seedlang/.build/seedc
=> ok

macOS arm64:
bash tests/schema-evolution-e2e.sh /Users/x/fake-seedc.sh
=> ok
```

Cobre `schema_version` 1 → 2 (add `sku`), 2 → 3 (rename `price` para `cost`) e
3 → 4 (drop de `sku`), com consumer refazendo snapshot, colunas novas no sink,
`/v1/datasets/items/schema` e registry refletindo cada versão. Os sinks
PostgreSQL e MySQL também recebem coluna nova nos respectivos testes.

### Query federation

```text
bash tests/query-federation-e2e.sh /root/seedlang/.build/seedc
=> ok

macOS arm64:
bash tests/query-federation-e2e.sh /Users/x/fake-seedc.sh
=> ok
```

Cobre dois providers distintos, merge de 4 linhas, filtro `id = 2`, limite
global 3, 401 sem token, 400 em coluna não publicada e 502 para provider não
registrado. `POST /v1/query` também é exercitado em PostgreSQL e MySQL nos
testes de operations.

### Registry/index

```text
bash tests/registry-e2e.sh /root/seedlang/.build/seedc
=> ok
```

Cobre crawl do manifesto, autenticação, listagem, consulta por
`?dataset=items`, busca por `?q=ite`, atualização de versão 1 para 2 via novo
crawl e ausência de linhas de dados na resposta metadata-only.

### Outbox lease/dead-letter

```text
bash tests/outbox-lease-e2e.sh sqlite /root/seedlang/.build/seedc
=> ok (sqlite)

bash tests/outbox-lease-e2e.sh postgres /root/seedlang/.build/seedc
=> ok (postgres)

bash tests/outbox-lease-e2e.sh mysql /root/seedlang/.build/seedc
=> ok (mysql)

macOS arm64:
bash tests/outbox-lease-e2e.sh sqlite /Users/x/fake-seedc.sh
=> ok (sqlite)
```

Cobre lease ativo, expiração de lease, retry com backoff, dead-letter por 401,
recuperação após o provider voltar e contagem final `acked=3 dead=1`.

### Datasets genéricos e CDC por tabela

```text
Linux:
bash tests/generic-dataset-e2e.sh /root/seedlang/.build/seedc
=> ok

bash tests/generic-cdc-e2e.sh sqlite /root/seedlang/.build/seedc
=> ok (sqlite generic-cdc)

bash tests/generic-cdc-e2e.sh postgres /root/seedlang/.build/seedc
=> ok (postgres generic-cdc)

bash tests/generic-cdc-e2e.sh mysql /root/seedlang/.build/seedc
=> ok (mysql generic-cdc)

macOS arm64:
bash tests/generic-cdc-e2e.sh sqlite /Users/x/fake-seedc.sh
=> ok (sqlite generic-cdc)

Windows:
pwsh -File tests/generic-cdc-e2e.ps1
=> ok

pwsh -File tests/generic-write-e2e.ps1
=> ok
```

### Discovery e leitura pública

```text
Linux:
bash tests/public-read-e2e.sh sqlite /root/seedlang/.build/seedc
=> ok (sqlite public-read)

bash tests/public-read-e2e.sh postgres /root/seedlang/.build/seedc
=> ok (postgres public-read)

bash tests/public-read-e2e.sh mysql /root/seedlang/.build/seedc
=> ok (mysql public-read)

Windows:
pwsh -File tests/public-read-e2e.ps1
=> ok
```

`/.well-known/dbmesh.json` responde sem token com `dbmesh/discovery/v1`.
`access=public` permite manifesto/schema/snapshot/changes/query anônimos sob
rate limit; `POST /v1/operations` e `/v1/metrics` sem token continuam 401.

### Manifesto assinado

```text
Linux:
bash tests/manifest-signature-e2e.sh sqlite /root/seedlang/.build/seedc
=> ok (sqlite manifest-signature)

bash tests/manifest-signature-e2e.sh postgres /root/seedlang/.build/seedc
=> ok (postgres manifest-signature)

bash tests/manifest-signature-e2e.sh mysql /root/seedlang/.build/seedc
=> ok (mysql manifest-signature)

Windows:
pwsh -File tests/manifest-signature-e2e.ps1
=> ok
```

O provider assina o corpo do manifesto (HMAC de 64 hex ou Ed25519 de 128 hex)
quando tem chave. O consumer verifica no `sync-config`; chave errada falha com
`MANIFEST_SIGNATURE_INVALID`, manifesto ausente com `require_manifest_signature`
falha com `MANIFEST_SIGNATURE_REQUIRED` e falta de chave no consumer falha com
`MANIFEST_SIGNATURE_UNAVAILABLE`.

### Escrita central-first em dataset genérico

```text
Linux:
bash tests/generic-write-e2e.sh sqlite /root/seedlang/.build/seedc
=> ok (sqlite generic-write)

bash tests/generic-write-e2e.sh postgres /root/seedlang/.build/seedc
=> ok (postgres generic-write)

bash tests/generic-write-e2e.sh mysql /root/seedlang/.build/seedc
=> ok (mysql generic-write)
```

Um dataset `catalog` com `write_mode=central-first` aceita
`catalog.create/update/delete`, aplica idempotência e `expected_version`, grava
o CDC correspondente e emite grants offline restritos por operação.

Um dataset genérico publica `role=reference`, `write_mode=none`, feed `poll` e
recebe seu próprio change log; escritas/grants continuam restritos a `items`.
### PostgreSQL/MySQL

Sources e sinks: `ok` após snapshot, update, insert e delete.

```text
bash tests/postgres-ops-e2e.sh ...
=> ok

bash tests/mysql-ops-e2e.sh ...
=> ok
```

Os testes verificam `dbmesh_operations`, `items`, `dbmesh_inbox` e
`dbmesh_grants` diretamente no banco central, incluindo `expected_version`,
`duplicate`, `409 OPERATION_CONFLICT`, grant adulterado, assinatura por evento
adulada/ausente e consumo de `max_events`.

---

## 3. Pendências

### DBMesh

- itens de expansão da Fase 6: expansão para outros bancos além de
  MariaDB.
- handlers de domínio além de `item.create/update/delete`.

### HTTP(S)

- nenhum item pendente nos gates e hardening do MVP.

Os gates P0-P5 da Fase 0 estão concluídos.
