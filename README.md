# DBMesh

DBMesh é uma **malha federada de datasets SQL**: um provider publica um dataset
(tabela ou view) por HTTP, consumers sincronizam esse dataset para um banco
local e o registry descobre e consulta providers. O caminho normal de escrita é
**central-first**; escrita local offline só existe com um grant assinado e
limites explícitos.

DBMesh **não é** um banco de dados, um ORM ou um proxy SQL genérico. Ele expõe
datasets publicados com schema e operações declaradas.

- **Estado:** alpha executável (`0.1.x`), com E2E em SQLite, PostgreSQL, MySQL e
  MariaDB.
- **Linguagem:** [Seed](https://github.com/aerunti/seed-lang).
- **Bibliotecas:** [seed-libs](https://github.com/aerunti/seed-libs).

## O que já funciona

| Área | Implementação |
|---|---|
| Sources | SQLite, PostgreSQL, MySQL, MariaDB |
| Sinks | SQLite, PostgreSQL, MySQL, MariaDB |
| Transporte | HTTP/1.1, snapshot chunked >10 MiB, HTTPS/mTLS no terminador |
| Autenticação | Bearer token / `X-DBMesh-Key`; `access=public` permite leitura anônima com rate limit |
| Leitura | manifesto assinado, schema, snapshot paginado, change feed CDC, query read-only |
| CDC | change log + triggers por tabela publicada nos quatro sources |
| Datasets | `items` e datasets genéricos com escrita central-first e CDC (`catalog`, ...) |
| Escrita | `POST /v1/operations` central-first, idempotente, `expected_version` |
| Offline | grants HMAC-SHA256 ou Ed25519, allowlist, validade, `max_events` |
| Manifesto | assinatura HMAC-SHA256/Ed25519 e verificação no consumer |
| Outbox | lease, retry com backoff, dead-letter, assinatura por evento |
| Registry | crawl de manifestos, busca, `trust`/`rank`, `min_trust` |
| Federation | query entre providers, pushdown por alias, inner/left join, `count`/`sum`, `group_by` |
| Schema | `schema_version`, endpoint de schema, add/rename/drop propagados |
| Operação | rate limit, CORS, `/ready`, `/metrics`, daemon contínuo, edge placement |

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

- **Provider** lê o banco de origem e publica o dataset.
- **Consumer** mantém um sink local e um outbox transacional.
- **Registry** guarda apenas metadados de manifesto, nunca linhas.
- **Edge** é um consumer terminal que serve o espelho local somente leitura.

## Requisitos

- Compilador Seed **0.1.5-alpha ou posterior** (inclui `clock_epoch_ms` e
  `sleep_ms`).
- Checkout de `seed-libs` como diretório irmão de `dbmesh` (os imports usam
  `../../libs`).
- Bibliotecas de cliente dos bancos usados: SQLite, PostgreSQL (`libpq`) e/ou
  MySQL/MariaDB (`libmysqlclient`/`libmariadb`).
- OpenSSL 3 apenas para o proxy mTLS (`src/tls_proxy.sd`).

Detalhes por sistema em [INSTALL.md](INSTALL.md).

## Início rápido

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

Saída esperada:

```text
1|alpha|10.00|1
2|beta|20.00|2
```

Consulte direto no provider:

```sh
curl -H 'Authorization: Bearer secret' \
  http://127.0.0.1:18585/v1/datasets/items/snapshot?page=1&limit=10
```

Mais exemplos (consumer contínuo, edge, registry, federation, grants, mTLS) em
[USAGE.md](USAGE.md).

## Comandos principais

```text
serve CONFIG            provider/edge HTTP server
sync PORT SINK TOKEN    sync único
sync-config CONFIG      sync via arquivo de configuração
sync-daemon CONFIG      sync contínuo
dump-config CONFIG      dump do sink
seed DB                 cria o dataset de exemplo
operate PORT TOKEN BODY operação central-first
grant-issue ...         emite grant offline
outbox-post ...         envia lote ao provider
outbox-flush ...        drena o outbox local
registry-serve CONFIG   registry HTTP
registry-crawl CONFIG   crawl de manifestos
```

Referência completa em [USAGE.md](USAGE.md).

## Endpoints

Provider/edge:

| Método | Rota |
|---|---|
| GET | `/.well-known/dbmesh.json` |
| GET | `/v1/health` |
| GET | `/v1/ready` |
| GET | `/v1/metrics` |
| GET | `/v1/manifest` |
| GET | `/v1/datasets/<dataset>/schema` |
| GET | `/v1/datasets/<dataset>/snapshot` |
| GET | `/v1/datasets/<dataset>/changes` |
| POST | `/v1/query` |
| POST | `/v1/operations` |
| POST | `/v1/offline-grants` |
| POST | `/v1/outbox` |

Registry:

| Método | Rota |
|---|---|
| GET | `/v1/registry/health` |
| GET | `/v1/registry/ready` |
| GET | `/v1/registry/metrics` |
| GET | `/v1/registry/providers` |
| GET | `/v1/registry/datasets` |
| POST | `/v1/registry/query` |
| POST | `/v1/registry/crawl` |

## Testes

Cada funcionalidade tem um E2E próprio em `tests/`. Os principais:

```sh
bash tests/e2e.sh /caminho/seedc
bash tests/stream-e2e.sh /caminho/seedc
bash tests/cdc-e2e.sh sqlite /caminho/seedc
bash tests/cdc-e2e.sh postgres /caminho/seedc
bash tests/cdc-e2e.sh mysql /caminho/seedc
bash tests/generic-dataset-e2e.sh /caminho/seedc
bash tests/generic-cdc-e2e.sh sqlite /caminho/seedc
bash tests/generic-cdc-e2e.sh postgres /caminho/seedc
bash tests/generic-cdc-e2e.sh mysql /caminho/seedc
bash tests/generic-write-e2e.sh sqlite /caminho/seedc
bash tests/generic-write-e2e.sh postgres /caminho/seedc
bash tests/generic-write-e2e.sh mysql /caminho/seedc
bash tests/manifest-signature-e2e.sh sqlite /caminho/seedc
bash tests/manifest-signature-e2e.sh postgres /caminho/seedc
bash tests/manifest-signature-e2e.sh mysql /caminho/seedc
bash tests/public-read-e2e.sh sqlite /caminho/seedc
bash tests/public-read-e2e.sh postgres /caminho/seedc
bash tests/public-read-e2e.sh mysql /caminho/seedc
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
pwsh -File tests/generic-cdc-e2e.ps1 -Seedc C:\caminho\seedc.exe
pwsh -File tests/generic-write-e2e.ps1 -Seedc C:\caminho\seedc.exe
pwsh -File tests/manifest-signature-e2e.ps1 -Seedc C:\caminho\seedc.exe
pwsh -File tests/public-read-e2e.ps1 -Seedc C:\caminho\seedc.exe
pwsh -File tests/edge-placement-e2e.ps1 -Seedc C:\caminho\seedc.exe
```

Os testes de PostgreSQL/MySQL/MariaDB esperam servidores locais e criam/derrubam
tabelas; veja [INSTALL.md](INSTALL.md).

## Limitações conhecidas

- O dataset `items` tem handlers `item.create/update/delete`; handlers de
  domínio arbitrários ainda não existem.
- Datasets genéricos são read-only por padrão; para aceitar escrita usam
  `write_mode=central-first` e colunas `id` (int64) e `version` (int64), com o
  payload levando as demais colunas.
- O snapshot é construído em memória antes do streaming; há limite por rota.
- mTLS é terminado por um processo separado (`dbmesh-tls-proxy`), não pelo
  binário principal.
- Escrita offline exige `grant` assinado e assinatura por evento quando
  `require_event_signature=1`.
- O provider assina o manifesto quando tem chave configurada; o consumer
  verifica se também tiver chave e pode exigir assinatura com
  `require_manifest_signature=1`.
- `access=public` libera apenas leitura anônima (manifesto, discovery, schema,
  snapshot, changes e query); escrita, grants, outbox e métricas continuam
  exigindo token. OIDC e row/column policies ainda não existem.
- Cursors antigos (baseados em `version`) são migrados com um novo snapshot
  quando ficam à frente da sequência do change log.
- Federation é read-only e não faz sharding/rebalanceamento.

## Documentação

- [INSTALL.md](INSTALL.md) — instalação, dependências e build por plataforma
- [USAGE.md](USAGE.md) — configuração, CLI, API e cenários
- [TECHNICAL_SPEC.md](TECHNICAL_SPEC.md) — especificação técnica
- [PRD.md](PRD.md) — requisitos de produto
- [HTTP_STACK_PREREQUISITES.md](HTTP_STACK_PREREQUISITES.md) — stack HTTP(S)
- [IMPLEMENTATION_STATUS.md](IMPLEMENTATION_STATUS.md) — estado e evidências
- [SCOPE_V0_1.md](SCOPE_V0_1.md) — escopo explícito da versão 0.1
- [CHANGELOG.md](CHANGELOG.md)

## Licença

MIT — veja [LICENSE](LICENSE).
