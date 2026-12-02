# DBMesh

DBMesh Ã© uma **malha federada de datasets SQL**: um provider publica um dataset
(tabela ou view) por HTTP, consumers sincronizam esse dataset para um banco
local e o registry descobre e consulta providers. O caminho normal de escrita Ã©
**central-first**; escrita local offline sÃ³ existe com um grant assinado e
limites explÃ­citos.

DBMesh **nÃ£o Ã©** um banco de dados, um ORM ou um proxy SQL genÃ©rico. Ele expÃµe
datasets publicados com schema e operaÃ§Ãµes declaradas.

- **Estado:** alpha executÃ¡vel (`0.1.x`), com E2E em SQLite, PostgreSQL, MySQL e
  MariaDB.
- **Linguagem:** [Seed](https://github.com/aerunti/seed-lang).
- **Bibliotecas:** [seed-libs](https://github.com/aerunti/seed-libs).

## O que jÃ¡ funciona

| Ãrea | ImplementaÃ§Ã£o |
|---|---|
| Sources | SQLite, PostgreSQL, MySQL, MariaDB |
| Sinks | SQLite, PostgreSQL, MySQL, MariaDB |
| Transporte | HTTP/1.1, snapshot chunked >10 MiB, HTTPS/mTLS no terminador |
| AutenticaÃ§Ã£o | Bearer token / `X-DBMesh-Key` |
| Leitura | manifesto, schema, snapshot paginado, change feed CDC, query read-only |
| CDC | change log + triggers por tabela publicada nos quatro sources |
| Escrita | `POST /v1/operations` central-first, idempotente, `expected_version` |
| Offline | grants HMAC-SHA256 ou Ed25519, allowlist, validade, `max_events` |
| Outbox | lease, retry com backoff, dead-letter, assinatura por evento |
| Registry | crawl de manifestos, busca, `trust`/`rank`, `min_trust` |
| Federation | query entre providers, pushdown por alias, inner/left join, `count`/`sum`, `group_by` |
| Schema | `schema_version`, endpoint de schema, add/rename/drop propagados |
| OperaÃ§Ã£o | rate limit, CORS, `/ready`, `/metrics`, daemon contÃ­nuo, edge placement |

## Arquitetura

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

- **Provider** lÃª o banco de origem e publica o dataset.
- **Consumer** mantÃ©m um sink local e um outbox transacional.
- **Registry** guarda apenas metadados de manifesto, nunca linhas.
- **Edge** Ã© um consumer terminal que serve o espelho local somente leitura.

## Requisitos

- Compilador Seed **0.1.5-alpha ou posterior** (inclui `clock_epoch_ms` e
  `sleep_ms`).
- Checkout de `seed-libs` como diretÃ³rio irmÃ£o de `dbmesh` (os imports usam
  `../../libs`).
- Bibliotecas de cliente dos bancos usados: SQLite, PostgreSQL (`libpq`) e/ou
  MySQL/MariaDB (`libmysqlclient`/`libmariadb`).
- OpenSSL 3 apenas para o proxy mTLS (`src/tls_proxy.sd`).

Detalhes por sistema em [INSTALL.md](INSTALL.md).

## InÃ­cio rÃ¡pido

Layout de trabalho:

```text
workspace/
  dbmesh/
  libs/        # seed-libs
```

Build e primeiro sync com SQLite:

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

Em outro terminal:

```sh
./out/dbmesh sync 18585 /tmp/sink.db secret
./out/dbmesh dump /tmp/sink.db
```

SaÃ­da esperada:

```text
1|alpha|10.00|1
2|beta|20.00|2
```

Consulte direto no provider:

```sh
curl -H 'Authorization: Bearer secret' \
  http://127.0.0.1:18585/v1/datasets/items/snapshot?page=1&limit=10
```

Mais exemplos (consumer contÃ­nuo, edge, registry, federation, grants, mTLS) em
[USAGE.md](USAGE.md).

## Comandos principais

```text
serve CONFIG            provider/edge HTTP server
sync PORT SINK TOKEN    sync Ãºnico
sync-config CONFIG      sync via arquivo de configuraÃ§Ã£o
sync-daemon CONFIG      sync contÃ­nuo
dump-config CONFIG      dump do sink
seed DB                 cria o dataset de exemplo
operate PORT TOKEN BODY operaÃ§Ã£o central-first
grant-issue ...         emite grant offline
outbox-post ...         envia lote ao provider
outbox-flush ...        drena o outbox local
registry-serve CONFIG   registry HTTP
registry-crawl CONFIG   crawl de manifestos
```

ReferÃªncia completa em [USAGE.md](USAGE.md).

## Endpoints

Provider/edge:

| MÃ©todo | Rota |
|---|---|
| GET | `/v1/health` |
| GET | `/v1/ready` |
| GET | `/v1/metrics` |
| GET | `/v1/manifest` |
| GET | `/v1/datasets/items/schema` |
| GET | `/v1/datasets/items/snapshot` |
| GET | `/v1/datasets/items/changes` |
| POST | `/v1/query` |
| POST | `/v1/operations` |
| POST | `/v1/offline-grants` |
| POST | `/v1/outbox` |

Registry:

| MÃ©todo | Rota |
|---|---|
| GET | `/v1/registry/health` |
| GET | `/v1/registry/ready` |
| GET | `/v1/registry/metrics` |
| GET | `/v1/registry/providers` |
| GET | `/v1/registry/datasets` |
| POST | `/v1/registry/query` |
| POST | `/v1/registry/crawl` |

## Testes

Cada funcionalidade tem um E2E prÃ³prio em `tests/`. Os principais:

```sh
bash tests/e2e.sh /caminho/seedc
bash tests/stream-e2e.sh /caminho/seedc
bash tests/cdc-e2e.sh sqlite /caminho/seedc
bash tests/cdc-e2e.sh postgres /caminho/seedc
bash tests/cdc-e2e.sh mysql /caminho/seedc
bash tests/mariadb-e2e.sh /caminho/seedc
bash tests/outbox-lease-e2e.sh sqlite /caminho/seedc
bash tests/registry-e2e.sh /caminho/seedc
bash tests/query-federation-e2e.sh /caminho/seedc
bash tests/federation-join-e2e.sh /caminho/seedc
bash tests/schema-evolution-e2e.sh /caminho/seedc
bash tests/mtls-e2e.sh /caminho/seedc
bash tests/observability-e2e.sh /caminho/seedc
bash tests/rate-limit-cors-e2e.sh /caminho/seedc
bash tests/daemon-e2e.sh /caminho/seedc
bash tests/edge-placement-e2e.sh /caminho/seedc
bash tests/ed25519-e2e.sh /caminho/seedc
```

Windows:

```powershell
pwsh -File tests/e2e.ps1 -Seedc C:\caminho\seedc.exe
pwsh -File tests/cdc-e2e.ps1 -Seedc C:\caminho\seedc.exe
pwsh -File tests/edge-placement-e2e.ps1 -Seedc C:\caminho\seedc.exe
```

Os testes de PostgreSQL/MySQL/MariaDB esperam servidores locais e criam/derrubam
tabelas; veja [INSTALL.md](INSTALL.md).

## LimitaÃ§Ãµes conhecidas

- O dataset publicado no slice Ã© `items`; handlers de domÃ­nio arbitrÃ¡rios ainda
  nÃ£o existem.
- O snapshot Ã© construÃ­do em memÃ³ria antes do streaming; hÃ¡ limite por rota.
- mTLS Ã© terminado por um processo separado (`dbmesh-tls-proxy`), nÃ£o pelo
  binÃ¡rio principal.
- Escrita offline exige `grant` assinado e assinatura por evento quando
  `require_event_signature=1`.
- Cursors antigos (baseados em `version`) sÃ£o migrados com um novo snapshot
  quando ficam Ã  frente da sequÃªncia do change log.
- Federation Ã© read-only e nÃ£o faz sharding/rebalanceamento.

## DocumentaÃ§Ã£o

- [INSTALL.md](INSTALL.md) â€” instalaÃ§Ã£o, dependÃªncias e build por plataforma
- [USAGE.md](USAGE.md) â€” configuraÃ§Ã£o, CLI, API e cenÃ¡rios
- [TECHNICAL_SPEC.md](TECHNICAL_SPEC.md) â€” especificaÃ§Ã£o tÃ©cnica
- [PRD.md](PRD.md) â€” requisitos de produto
- [HTTP_STACK_PREREQUISITES.md](HTTP_STACK_PREREQUISITES.md) â€” stack HTTP(S)
- [IMPLEMENTATION_STATUS.md](IMPLEMENTATION_STATUS.md) â€” estado e evidÃªncias
- [SCOPE_V0_1.md](SCOPE_V0_1.md) — escopo explícito da versão 0.1
- [CHANGELOG.md](CHANGELOG.md)

## LicenÃ§a

MIT â€” veja [LICENSE](LICENSE).
