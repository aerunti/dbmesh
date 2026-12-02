# Escopo da versão 0.1

Este documento fixa o que a versão **0.1.x** entrega em relação a
[TECHNICAL_SPEC.md](TECHNICAL_SPEC.md) e [PRD.md](PRD.md), e o que fica
explicitamente fora do escopo.

## Entregue

| Área da especificação | Estado |
|---|---|
| Provider de leitura (SQLite/PostgreSQL/MySQL/MariaDB) | entregue |
| Consumer/sink (SQLite/PostgreSQL/MySQL/MariaDB) | entregue |
| Manifesto, auth Bearer, snapshot paginado | entregue |
| Snapshot chunked acima de 10 MiB, limite por rota | entregue |
| Change feed CDC com triggers nativos | entregue por tabela publicada (`items` e datasets genéricos) |
| Operations central-first, idempotência e `expected_version` | entregue para `items` |
| Grants offline HMAC-SHA256/Ed25519, allowlist, validade e limite | entregue para `items` |
| Outbox com lease, retry, backoff e dead-letter | entregue |
| Assinatura por evento | entregue |
| Registry/index metadata-only, busca, `trust`/`rank`/`min_trust` | entregue |
| Federation read-only, pushdown, inner/left join, `count`/`sum`, `group_by` | entregue entre dois datasets |
| Schema evolution (`schema_version`, add/rename/drop) | entregue para `items` |
| mTLS via terminador | entregue em Linux/macOS |
| Rate limit, CORS, `/ready`, `/metrics` | entregue |
| Daemon contínuo e edge placement | entregue |
| `sleep_ms` portátil no compilador | entregue em 0.1.5-alpha |
| Publicação de datasets genéricos read-only | entregue (0.1.x) |

### Datasets genéricos (0.1.x)

O provider pode publicar uma tabela/view configurada, com nome, colunas,
`role`, `access`, `write_mode` e `primary_key` próprios:

```ini
dataset=catalog
table=catalog
role=reference
access=authenticated
write_mode=none
column=id|int64
column=sku|text
column=name|text
column=price|text
column=version|int64
```

Rotas: `/v1/datasets/catalog/schema`, `/snapshot`, `/changes`, `/v1/query`,
manifesto e registry/federation. Cada tabela publicada ganha
`<tabela>_change_log` e triggers `<tabela>_cdc_*`; o feed é `poll` e o consumer
aplica mudanças incrementalmente. Escritas e grants continuam restritos ao
dataset `items`.

## Fora do escopo da 0.1

- Handlers de domínio arbitrários (ex.: `order.create`, `invoice.pay`); a 0.1
  mantém `item.create/update/delete`.
- Escrita offline/central-first em datasets genéricos.
- Sharding, rebalanceamento e 2PC global.
- Bancos além de SQLite, PostgreSQL, MySQL e MariaDB.
- Federation com mais de dois datasets em um join, subqueries ou SQL
  arbitrário.
- Snapshot sem materializar a página em memória.
- Publicação de datasets sem autenticação; `access=public` ainda não é uma
  política aplicada.

## Critérios de aceite da 0.1

- `tests/e2e.sh`/`e2e.ps1` verdes em Linux, Windows e macOS arm64.
- `tests/generic-dataset-e2e.sh` e `generic-cdc-e2e.sh` verdes em Linux
  (SQLite/PostgreSQL/MySQL) e macOS; `generic-cdc-e2e.ps1` no Windows.
- `tests/cdc-e2e.sh` verde em SQLite, PostgreSQL e MySQL.
- `tests/mariadb-e2e.sh` verde.
- Release `0.1.5-alpha` publicada com `clock_epoch_ms` e `sleep_ms`.

Itens fora do escopo acima exigem uma decisão de produto e um novo documento de
escopo antes de entrarem em uma release.
