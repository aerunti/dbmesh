# Changelog

## [0.1.0] - 2026-12-02

Primeira versão executável do DBMesh.

### Adicionado

- provider e consumer para SQLite, PostgreSQL, MySQL e MariaDB;
- manifesto, Bearer auth, snapshot chunked e change feed CDC com triggers;
- operations central-first idempotentes com `expected_version`;
- grants offline HMAC-SHA256 e Ed25519 com allowlist, validade e `max_events`;
- assinatura por evento de outbox nos três drivers;
- outbox com lease, retry exponencial, backoff e dead-letter;
- registry/index metadata-only com crawl, busca, `trust`/`rank` e `min_trust`;
- query federation read-only com pushdown, inner/left join, `count`/`sum` e
  `group_by`;
- schema evolution com `schema_version`, endpoint de schema e propagação para
  consumer e registry;
- mTLS no provider/registry via `dbmesh-tls-proxy`;
- rate limiting, CORS, `/ready` e `/metrics`;
- daemon de sincronização contínua;
- edge placement com espelho local read-only;
- `sleep_ms` portátil no compilador Seed (nanosleep/Sleep);
- publicação de datasets genéricos read-only (`dataset`/`table`/`columns`/
  `role`/`write_mode`), com manifesto, schema, snapshot, query, registry e
  federation próprios;
- CDC por tabela publicada (`<tabela>_change_log` + triggers
  `<tabela>_cdc_*`) em SQLite, PostgreSQL e MySQL/MariaDB;
- escrita central-first para datasets genéricos (`<dataset>.create/update/delete`),
  com idempotência, `expected_version` e CDC;
- grants offline e ingestão de outbox para datasets genéricos;
- manifesto assinado com HMAC-SHA256 ou Ed25519 e verificação no consumer,
  com `require_manifest_signature` para exigir assinatura;
- discovery público em `/.well-known/dbmesh.json`;
- `access=public` com leitura anônima de manifesto/schema/snapshot/changes/query
  sob rate limit, mantendo escrita e métricas autenticadas;
- `SCOPE_V0_1.md` com o escopo explícito da versão;
- E2E Linux, Windows e macOS arm64 para as funcionalidades acima.
