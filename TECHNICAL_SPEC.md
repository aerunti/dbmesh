# DBMesh — Especificação Técnica

- **Produto:** DBMesh
- **Documento:** Technical Specification
- **Versão:** 0.1
- **Status:** draft para revisão
- **Data:** 2026-12-02
- **PRD:** `PRD.md`
- **Pré-requisito bloqueante:** `HTTP_STACK_PREREQUISITES.md`
- **Escopo do MVP:** SQLite, MySQL e PostgreSQL
- **Fora do MVP:** Ridge e outros bancos

---

## 1. Objetivo

Definir a arquitetura, o protocolo, os modelos de dados, as APIs, as regras de
segurança e o plano de implementação do DBMesh em Seed.

O DBMesh tem dois lados:

- **Provider**: publica datasets de um banco de origem.
- **Consumer**: assina datasets e mantém réplica/cache local.

O caminho padrão é **central-first**. A gravação local antes do central existe
somente como **contingência offline autorizada**.

---

## 2. Princípios de projeto

1. **Não substituir o banco de origem.** O DBMesh é uma camada de contrato,
   acesso e sincronização.
2. **Central-first por padrão.** O banco central é a fonte da verdade.
3. **Reference read-only.** Dados de referência não aceitam escrita de
   consumidores externos.
4. **Offline é exceção.** Só com grant, allowlist, limites e auditoria.
5. **SQL comum, não SQL proprietário.** Um subconjunto canônico é o contrato.
6. **Snapshot + feed.** Toda réplica é construída por uma base consistente e
   incrementos ordenados.
7. **Idempotência em tudo.** Rede é at-least-once; o efeito é exactly-once.
8. **Sem 2PC por padrão.** Coordenação central ou ownership por chave.
9. **Sem sharding global no MVP.** O “shard” é o dataset/proprietário.
10. **Libs reutilizáveis vão para `seed-libs`.** O DBMesh não duplica
    primitivas genéricas.

---

## 3. Restrições da implementação em Seed

A especificação assume o subconjunto atual da linguagem e o ecossistema
`seed-libs`.

### 3.1 Limitações relevantes

- Sem traits, generics ou funções de primeira classe.
- Sem imports condicionais por plataforma.
- Structs não aceitam campo `bytes` nem `f64` no compilador atual.
- Listas aninhadas (`List[List[T]]`) não são suportadas; usar lista plana.
- Funções não retornam `bytes` livremente; retornar variável local ou chamada.
- FFI: até 6 argumentos, tipos `int`/`bool`/`ptr T`; sem callbacks, varargs,
  structs por valor ou floats.
- Windows não oferece `peek8`/`poke8`.
- Não há `sleep` portátil; agendamento contínuo deve usar sistema operacional
  ou um timer futuro.

### 3.2 Consequências arquiteturais

- O provider e o consumer serão **binários por adapter** no MVP, por exemplo:
  - `dbmesh-provider-sqlite`
  - `dbmesh-provider-mysql`
  - `dbmesh-provider-postgres`
  - `dbmesh-consumer-sqlite`
  - `dbmesh-consumer-mysql`
  - `dbmesh-consumer-postgres`
- Todo o protocolo, manifesto, sync e outbox fica em libs compartilhadas.
- Não haverá despacho polimórfico em runtime; o adapter é escolhido em tempo de
  build/entrada.
- `sync` será one-shot; `follow` será o mesmo comando agendado por
  cron/systemd/Task Scheduler no MVP. Um daemon contínuo fica para depois de um
  timer portátil.
- Blobs usam hexadecimal no MVP, alinhado ao pacote `db`; base64 pode ser
  negociado depois.
- Floats e decimals usam texto exato, alinhado ao `DbValue`.
- O stack HTTP(S) atual é estático e GET-only; a API do DBMesh depende de
  melhorias em `seed-libs/http`, `http_tls`, `net` e `tls`, descritas em
  `HTTP_STACK_PREREQUISITES.md`.

---

## 4. Arquitetura

```text
                    ┌──────────────────────────┐
                    │  Registry/Index (fase 4) │
                    │  metadata-only crawl     │
                    └────────────┬─────────────┘
                                 │ manifest
                                 ▼
┌──────────────────┐    ┌──────────────────────┐    ┌──────────────────────┐
│ Banco de origem  │    │ DBMesh Provider      │    │ DBMesh Consumer      │
│ SQLite/MySQL/PG  │◄──►│ manifest/query/      │◄──►│ resolve/subscribe/   │
│                  │    │ snapshot/feed/auth   │    │ apply/outbox/status  │
└──────────────────┘    └──────────────────────┘    └──────────┬───────────┘
                                                               │
                                                               ▼
                                                    ┌──────────────────────┐
                                                    │ Banco local          │
                                                    │ SQLite/MySQL/PG      │
                                                    └──────────────────────┘
```

### 4.1 Provider

- roda ao lado do banco de origem (sidecar, systemd, serviço Windows ou processo
  local);
- usa credencial read-only para leitura de datasets;
- usa credencial separada e escopada para operações centrais;
- expõe manifesto, query, snapshot, changes, operations, outbox, grants e health;
- aplica auth, rate limit, limites de recursos e SQL gate;
- não expõe credenciais do banco ao consumidor.

### 4.2 Consumer

- resolve `dbmesh://...` para endpoint + manifesto;
- verifica assinatura;
- baixa snapshot e feed;
- aplica no banco local;
- mantém cursor/watermark;
- mantém outbox local para contingência autorizada;
- envia operações centrais;
- expõe status/erros;
- pode ser CLI, daemon, biblioteca ou job ETL.

### 4.3 Registry/Index

- opcional no MVP;
- lê manifestos públicos;
- indexa apenas metadados: nome, descrição, schema público, tags, endpoint,
  licença e versão;
- nunca indexa dados privados.

---

## 5. Papéis de dados e modos de escrita

### 5.1 `reference`

```json
{
  "role": "reference",
  "source_of_truth": "publisher",
  "write_mode": "none",
  "access": "public | authenticated"
}
```

- atualizado apenas pelo publisher;
- consumidor apenas lê/replica;
- provider não expõe endpoint de escrita para o dataset;
- banco de origem deve usar usuário read-only.

### 5.2 `production`

```json
{
  "role": "production",
  "source_of_truth": "central",
  "write_mode": "central-first",
  "access": "authenticated"
}
```

- escrita via operação de domínio;
- commit central antes de confirmação;
- consumidores recebem réplica/cache via feed;
- sem SQL de escrita arbitrário.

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
- exceção: contingência local autorizada;
- operações não autorizadas falham ou ficam pendentes.

### 5.4 Modos de commit

| Modo | Finalização | Offline | Uso |
|---|---|---|---|
| `central-first` | central | não | padrão |
| `online-only` | central/externo | não | cartão, fiscal, unicidade |
| `offline-authorized` | local com grant | sim | venda em dinheiro, ponto |
| `owner-final` | nó dono da chave | conforme dono | estoque por loja |
| `reservation` | central reserva | não para reservar | estoque global |
| `reference` | publisher | n/a | CNPJ/CEP |

---

## 6. Repositórios, pacotes e reutilização

### 6.1 `seed-libs` — reutilizável

Já existentes e usados:

- `db` — `DbValue`, `DbResult`, acessores;
- `sqlite`, `mysql`, `postgres` — drivers;
- `http` — servidor/cliente HTTP;
- `json` — parser/serializer;
- `net` — TCP/IP, DNS limitado;
- `crypto` — SHA-256, HMAC-SHA256;
- `text` — base64, hex, splits, int parse;
- `cli`, `fs`, `log`, `tls`.

Pré-requisito bloqueante — melhorias em `http`/`http_tls`:

- respostas com headers/JSON;
- primitivas de conexão (target/path/query/url);
- cliente HTTP com método/headers/body;
- cliente e servidor HTTPS genéricos;
- limites configuráveis, streaming/paginação;
- resolução DNS portátil (ou decisão explícita de IP-only no MVP).

Detalhes e gates: `HTTP_STACK_PREREQUISITES.md`.

Novos pacotes propostos:

| Pacote | Responsabilidade | Reutilizável por |
|---|---|---|
| `sqlcore` | tokenizer/SQL gate conservador, classificação read-only, tabelas referenciadas, parâmetros | DBMesh, ferramentas SQL, HTTP gateways |
| `dbschema` | tipos canônicos, schema de dataset, mapeamento PG/MySQL/SQLite | drivers, migradores, ETL |
| `dbfeed` | `Cursor`, `Watermark`, `Change`, `SnapshotPage`, encode/decode | qualquer replicador/CDC |
| `dboutbox` | registro, estados, retry/backoff, lease, idempotency key | DBMesh, apps offline, ETL |
| `auth` | API key hash/compare, Bearer, HMAC request, escopos | gateways HTTP, serviços |
| `ids` | UUIDv7/ULID, geração e parse | DBMesh, apps |
| `time` | epoch ms, RFC3339 UTC, parse/format | DBMesh, logs, APIs |

Prioridade no MVP:

1. `sqlcore`
2. `dbschema`
3. `dbfeed`
4. `dboutbox`
5. `auth`
6. `ids` + `time`

`retry/backoff` pode começar dentro de `dboutbox` e ser extraído depois.

### 6.2 `dbmesh` — produto

Estrutura sugerida:

```text
dbmesh/
  seed.toml
  PRD.md
  TECHNICAL_SPEC.md
  libs/
    protocol/        # modelos, rotas, manifesto, erros
    manifest/        # assinatura, verificação, schema
    provider/        # dispatcher, auth, rate limit, SQL gate
    consumer/        # resolver, sync, apply, outbox
    registry/        # índice metadata-only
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

O protocolo DBMesh é específico do produto. As primitivas genéricas ficam em
`seed-libs`; o DBMesh não cria cópias internas de `http`, `json`, `crypto`,
`db` ou dos drivers.

### 6.3 Dependências de build

Cada binário declara em `seed.toml` as dependências locais:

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

No projeto instalado, as libs são vendorizadas sob `src/deps`.

---

## 7. Modelo canônico

### 7.1 Tipos

| Tipo canônico | Semântica | Representação JSON |
|---|---|---|
| `null` | ausência | `null` |
| `bool` | booleano | `true/false` |
| `int64` | inteiro 64-bit | número |
| `decimal` | decimal exato | string |
| `float64` | IEEE-754 | string |
| `text` | UTF-8 | string |
| `timestamp` | UTC RFC3339 | string |
| `date` | data civil | string `YYYY-MM-DD` |
| `uuid` | UUID | string |
| `json` | JSON canônico | objeto/array/valor |
| `bytea` | bytes | hex minúsculo no MVP |

### 7.2 Mapeamento por banco

| Canônico | PostgreSQL | MySQL | SQLite |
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

Regras:

- `decimal`, `float64`, `timestamp`, `date`, `uuid` e `json` viajam como texto;
- `bytea` viaja como hex no MVP;
- `DbValue` continua com kinds `0 null / 1 int / 2 float / 3 text / 4 blob`;
- `dbschema` é separado do `DbValue`: schema é contrato, valor é célula.

---

## 8. Manifesto e descoberta

### 8.1 Descoberta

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

Fallback opcional: registro DNS `TXT`/`SVCB` `_dbmesh.acme.example` apontando para
o `.well-known` ou diretamente para endpoint + hash.

### 8.2 Manifesto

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

### 8.3 Assinatura

MVP:

- `manifest.json` é servido como bytes exatos;
- `manifest.sig` contém HMAC-SHA256 em hex ou base64;
- chave compartilhada por canal seguro;
- `key_id` identifica a chave;
- o consumidor verifica os bytes antes de parsear.

Fase 2:

- ECDSA P-256 ou Ed25519 para verificação pública sem segredo compartilhado;
- rotação de chave e `kid`;
- transparência de manifestos.

Limitação explícita do MVP: HMAC não é verificável por terceiros não confiáveis;
para datasets públicos multiempresa, isso é insuficiente a longo prazo.

---

## 9. Autenticação e autorização

### 9.1 MVP

- `Authorization: Bearer <api-key>` ou `X-DBMesh-Key`.
- API key armazenada como SHA-256 no provider; comparação constante.
- Escopos:
  - `dataset:read:<name>`
  - `dataset:write:<name>`
  - `offline:grant`
  - `admin`
- Conta/tenant com datasets permitidos, rate limit e max connections.
- TLS obrigatório fora de loopback.

### 9.2 Assinatura de lotes

- `X-DBMesh-Key`, `X-DBMesh-Timestamp`, `X-DBMesh-Signature`;
- HMAC-SHA256 sobre método + path + timestamp + corpo exato;
- janela de replay (ex. 5 min);
- outbox events também podem ser assinados individualmente.

### 9.3 Fase 2

- OIDC/OAuth2;
- DPoP/mTLS;
- DID/Verifiable Credentials;
- per-device credentials;
- rotação e revogação.

### 9.4 Regras

- datasets privados não aparecem no manifesto;
- auth é aplicada no provider, não no cliente;
- filtros de tenant são server-side;
- erros não diferenciam “não existe” de “sem permissão” quando isso vazar
  informação;
- logs de acesso não incluem segredos nem payload sensível.

---

## 10. API HTTP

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

### 10.2 Query autenticada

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

Resposta:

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

### 10.3 Query pública

Sem SQL arbitrário:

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

O provider monta e executa a consulta internamente sobre a view publicada.

### 10.4 Snapshot

```text
GET /v1/datasets/{name}/snapshot?watermark=...
```

Primeira chamada sem `watermark` retorna o watermark atual e a primeira página.
Resposta:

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

- `page_size` limitado pelo manifesto/config;
- snapshot inteiro deve ser paginado;
- checksum por página e/ou global.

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

- `SYNC_TOO_FAR_BEHIND` se cursor < retention_floor;
- `next_cursor` é opaco;
- `has_more` evita loop infinito;
- mudanças ordenadas por versão/commit.

### 10.6 Operations central-first

```json
{
  "operation_id": "op-uuid",
  "dataset": "loja.42.pedidos",
  "type": "order.create",
  "expected_version": null,
  "payload": { "...": "..." }
}
```

Resposta:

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

Resposta por item:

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

## 11. Provider — componentes

### 11.1 Dispatch HTTP

O `http` atual tem rotas estáticas. O DBMesh implementará um dispatcher próprio:

1. `http_read_request_with_limits`;
2. parse do path/método;
3. auth;
4. rate limit;
5. rota;
6. resposta JSON;
7. logging/métricas.

Não adicionar nomes à linguagem; usar apenas `http`, `json`, `text`, etc.

### 11.2 Source adapter

Contrato lógico por adapter:

```text
source_open(config) -> handle
source_describe(dataset) -> Schema
source_query(dataset, sql, params, options) -> DbResult
source_snapshot(dataset, watermark, page, limit) -> SnapshotPage
source_changes(dataset, cursor, limit) -> ChangePage
source_watermark(dataset) -> string
source_health() -> Health
```

Como Seed não tem traits, cada adapter é um módulo/binário separado.

### 11.3 Read-only

- PostgreSQL: usuário read-only; `default_transaction_read_only=on`.
- MySQL: usuário read-only; `SET SESSION TRANSACTION READ ONLY`.
- SQLite: abrir com flags read-only; adicionar `sqlite_open_readonly` ao
  `seed-libs/sqlite` se necessário.

### 11.4 SQL gate

Responsabilidades:

- remover comentários;
- garantir uma única statement;
- classificar `SELECT`/`WITH`/DDL/DML;
- extrair tabelas/views referenciadas;
- permitir apenas views publicadas;
- rejeitar funções perigosas;
- impor `LIMIT` quando ausente;
- limitar parâmetros, linhas e bytes;
- negar `BEGIN/COMMIT/ROLLBACK`, `SET`, `COPY`, `VACUUM`, `ATTACH`, `PRAGMA`
  perigoso e equivalentes por dialeto.

Implementação MVP em `seed-libs/sqlcore`:

- tokenizer conservador;
- sem parser SQL completo;
- se não reconhecer com segurança, rejeita;
- testes de bypass com comentários, aspas, `;`, Unicode, `WITH`.

### 11.5 Rate limit e concorrência

- chave: conta + dataset + IP;
- janela fixa ou token bucket;
- limite de conexões e requisições simultâneas;
- headers `X-RateLimit-Limit`, `Remaining`, `Reset`;
- 429 com `Retry-After`.

### 11.6 Limites

- corpo máximo;
- timeout de statement;
- máximo de linhas/bytes;
- batch de outbox;
- page size de snapshot;
- número de parâmetros;
- profundidade/tamanho de JSON.

---

## 12. Consumer — componentes

### 12.1 Resolver

```text
resolve("dbmesh://acme.example/catalog")
  → GET https://acme.example/.well-known/dbmesh.json
  → GET manifest
  → verifica hash/assinatura
  → retorna datasets + endpoint
```

Cache local do manifesto com TTL/ETag.

### 12.2 Sync

```text
sync(dataset):
  if cursor vazio:
    snapshot()
  changes(cursor)
  apply()
  save_cursor()
```

### 12.3 Apply

Por página/lote:

1. `BEGIN`;
2. para cada mudança:
   - `upsert` por chave;
   - `delete` por chave;
   - registrar versão aplicada;
3. atualizar cursor/watermark;
4. `COMMIT`.

Idempotência:

- `upsert` por PK;
- `delete` idempotente;
- tabela `_dbmesh_applied` para versões;
- reaplicação não duplica.

### 12.4 Sink adapter

Contrato lógico:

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

Cada sink é um binário/módulo separado no MVP.

### 12.5 Outbox local

- `dbmesh_outbox` no mesmo banco local;
- venda/registro + outbox na mesma transação;
- worker de envio;
- lease e retry;
- status por evento;
- dead-letter.

### 12.6 Follow

MVP:

- `dbmesh sync` one-shot;
- agendamento por cron/systemd/Task Scheduler;
- `follow` pode ser um wrapper de repetição no host.

Fase 2:

- daemon contínuo com timer portátil.

---

## 13. Sincronização

### 13.1 Snapshot

- watermark `W` é capturado no início;
- páginas são consistentes com `W`;
- o consumer só inicia o feed depois de aplicar o snapshot completo;
- se falhar no meio, reinicia ou retoma por página (se checkpoint de página for
  implementado).

### 13.2 Feed

- começa em `W`;
- avança por `next_cursor`;
- `has_more` controla paginação;
- cursor é persistido após commit local;
- feed expirado → snapshot.

### 13.3 Watermark e cursor

- `watermark`: posição de consistência do dataset;
- `cursor`: posição opaca do consumidor;
- ambos são strings; o formato é do adapter/provider;
- o cliente não interpreta, apenas persiste e envia.

### 13.4 Deletes

- preferir tombstone explícito;
- `op=delete` com PK;
- se o dataset não tiver tombstones, documentar que deletes não são propagados
  ou exigir soft delete.

### 13.5 Retenção

- provider declara `retention_seconds`;
- `retention_floor`;
- se cursor < floor → `SYNC_TOO_FAR_BEHIND` (HTTP 410);
- consumer apaga cursor e refaz snapshot.

### 13.6 Checksums

- página e/ou lote com SHA-256;
- verificação antes de aplicar;
- falha de checksum → retry; persistindo, alerta.

---

## 14. Captura de mudanças

### 14.1 MVP: poll

Contrato do dataset:

- coluna monotônica (`version`, `updated_at`, `commit_id`);
- PK estável;
- tombstones para delete;
- índice na coluna de versão.

Query típica:

```sql
SELECT ... FROM view
WHERE version > ? AND version <= ?
ORDER BY version
LIMIT ?
```

Vantagens: portátil, read-only, simples.
Limitações: latência, carga de scan, deletes exigem tombstone.

### 14.2 Fase 2: log/CDC

- PostgreSQL: logical replication/`pgoutput`;
- MySQL: binlog/CDC;
- SQLite: triggers/outbox ou WAL tooling específico.

A interface `dbfeed` isola o adapter; o consumidor não muda.

### 14.3 Outbox como fonte de feed

Para datasets centrais onde o produtor controla a escrita, um outbox
transacional é a forma mais precisa de gerar o feed.

---

## 15. Escrita central-first

### 15.1 Fluxo

```text
client → POST /v1/operations
provider → valida auth/negócio
provider → BEGIN no banco central
provider → aplica operação
provider → registra idempotência
provider → COMMIT
provider → resposta confirmed
```

### 15.2 Regras

- `operation_id` obrigatório e idempotente;
- resposta só após commit durável;
- operações `online-only` nunca são aceitas offline;
- operações de negócio são implementadas por handlers por dataset/type;
- sem SQL arbitrário de escrita;
- conflito de versão retorna `CONFLICT` com estado atual;
- falha central retorna `pending` ou erro, nunca sucesso local.

### 15.3 Idempotência central

Tabela/conceito:

```text
operation_id (PK)
account_id
type
request_hash
status
result
created_at
```

Reenvio com mesmo `operation_id` e mesmo payload → retorna resultado anterior.
Payload diferente → conflito.

---

## 16. Contingência offline autorizada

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

### 16.2 Ativação

- falha de rede/central;
- grant válido;
- operação na allowlist;
- limites disponíveis;
- autorização de operador/gerente quando exigido;
- registrar `contingency.started`.

### 16.3 Transação local

```sql
BEGIN;
INSERT INTO sale (...);
INSERT INTO sale_item (...);
INSERT INTO dbmesh_outbox (...);
COMMIT;
```

### 16.4 Envio

- worker pega lote `pending`;
- lease;
- assina;
- `POST /v1/outbox`;
- status por item;
- `acked`/retry/dead-letter;
- `contingency.ended` ao drenar.

### 16.5 Limites

- `max_events`;
- `max_amount`;
- `max_offline_seconds`;
- tamanho do outbox;
- ao esgotar: bloquear ou exigir reconexão.

---

## 17. Metadados locais do consumer

Tabelas/conceitos mínimos:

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

DDL concreta é do adapter (SQLite/MySQL/PG), mas o modelo lógico é comum.

---

## 18. Idempotência, ordem e retry

- `idempotency_key` único por operação/evento;
- `sequence` monotônica por dispositivo;
- servidor detecta duplicata e gap;
- retry com backoff exponencial + jitter;
- limite de tentativas;
- dead-letter para erros não recuperáveis;
- lease com expiração para recuperar worker morto;
- ordem por dispositivo; paralelismo entre dispositivos;
- timestamps de negócio não definem ordem; sequência define.

---

## 19. Evolução de schema

- manifesto tem versão;
- mudanças aditivas (nova coluna nullable/default) são compatíveis;
- remoção/renomeação/troca de tipo exige nova versão de dataset;
- consumer valida schema antes de aplicar;
- se incompatível: `SCHEMA_INCOMPATIBLE`, não corrompe dados;
- migração local explícita e registrada;
- provider pode manter versões antigas durante transição.

---

## 20. Erros

Códigos estáveis:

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
- 403 permissão;
- 404 dataset;
- 408 timeout;
- 409 conflito;
- 410 feed expirado;
- 429 rate limit;
- 500 interno.

Resposta padrão:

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

## 21. Configuração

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

Segredos em arquivos `0600` no MVP; keychain/env/HSM depois.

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

`follow` no MVP é agendamento externo; um daemon contínuo entra depois de timer
portátil.

---

## 23. Observabilidade

Provider:

- `GET /v1/status`: uptime, datasets, requisições, erros, rate limits;
- logs JSON com `request_id`, dataset, conta, status, duração;
- métricas de snapshot/feed/outbox.

Consumer:

- `dbmesh status`: cursor, watermark, lag, última sync, erros;
- outbox pendente/retry/dead-letter;
- checksum/última verificação;
- logs JSON.

Métricas mínimas:

- lag por dataset;
- linhas/bytes aplicados;
- falhas por código;
- retries;
- duplicatas deduplicadas;
- tempo de snapshot;
- tamanho do outbox.

---

## 24. Limites e desempenho

Metas do MVP (não garantias):

- manifesto: p95 < 200 ms;
- query pequena: p95 < 2 s;
- lag normal: < 60 s;
- snapshot 1M linhas em janela operacional;
- outbox ack: p95 < 2 s em rede local;
- overhead do provider mensurável e documentado.

Limites:

- body size;
- rows/bytes;
- timeout;
- batch;
- page size;
- parâmetros;
- concorrência;
- conexões.

---

## 25. Testes

### 25.1 Unitários

- `sqlcore`: statements, comentários, aspas, `;`, `WITH`, bypass;
- `dbschema`: tipos e mapeamentos;
- `dbfeed`: cursor/watermark/change encode/decode;
- `dboutbox`: estados, retry, lease, idempotência;
- `auth`: hash, comparação, escopos, assinatura;
- `time`/`ids`: format/parse.

### 25.2 Integração

Matriz source × sink:

- SQLite, MySQL, PostgreSQL como origem e destino;
- snapshot;
- feed;
- deletes/tombstones;
- feed expirado;
- schema evolution;
- restart no meio;
- duplicação de entrega;
- rate limit/auth;
- tentativa de vazamento de dataset privado.

### 25.3 End-to-end

- CNPJ/CEP público;
- catálogo/preço no PDV;
- venda em dinheiro offline autorizada;
- marcação de ponto;
- réplica de relatórios.

### 25.4 Plataformas

- Linux x86-64;
- Windows x86-64;
- macOS arm64.

---

## 26. Deploy

Provider:

- sidecar no host do banco, ou host separado com acesso restrito;
- systemd/Windows Service/launchd;
- TLS via reverse proxy ou `tls`;
- usuário de banco read-only;
- config e chaves com permissão restrita.

Consumer:

- CLI agendada (cron/systemd timer/Task Scheduler);
- daemon no futuro;
- banco local com backup;
- outbox monitorado.

---

## 27. Fases de implementação

### Fase 0 — Stack HTTP(S) em `seed-libs` (parcial)

Concluído:

- P0: resposta com headers e JSON;
- P1: target/path/query/url e primitivas de conexão;
- P2: cliente HTTP com método/headers/body;
- P3: cliente/servidor HTTPS genéricos e primitivas de conexão TLS;
- P4: writer chunked/streaming com limite por rota e cliente com limite de
  resposta até 64 MiB;
- P5: DNS portátil (hosts file do sistema e resolvedor explícito em qualquer
  target).

Pendente:

- nenhum gate; hardening fora do MVP: rate limiting/CORS completos e mTLS.

Gates e estado detalhado em `HTTP_STACK_PREREQUISITES.md` e
`IMPLEMENTATION_STATUS.md`.

### Fase 1 — Fundações em `seed-libs`

- `sqlcore`;
- `dbschema`;
- `dbfeed`;
- `dboutbox`;
- `auth`;
- `ids`/`time`;
- melhorias de read-only/schema nos drivers.

### Fase 2 — Provider read-only + consumer

- PostgreSQL/MySQL/SQLite;
- manifest;
- snapshot;
- poll feed;
- sink local;
- CLI sync;
- testes crosses.

### Fase 3 — Central-first writes

- operations API;
- idempotência;
- auth/rate limit;
- estados pendentes.

Status do slice: `POST /v1/operations` com `item.create/update/delete`,
transação central, `expected_version`, idempotência por hash e `duplicate`.
Fontes: SQLite, PostgreSQL e MySQL, com tabelas de idempotência transacionais.
Rate limit completo ainda pendente.

### Fase 4 — Offline autorizado

- grants;
- outbox local;
- retry/lease/dead-letter;
- reconciliação;
- PDV/ponto.

Status do slice: `POST /v1/offline-grants` com HMAC-SHA256, token assinado
apresentado no lote, verificação de assinatura/janela/allowlist/limite e
consumo de `max_events`; assinatura HMAC-SHA256 por evento com canonicalização
por tamanho, verificação nos três sources e rejeição de evento adulterado ou
sem assinatura; outbox com lease, retry exponencial, `next_attempt_ms`,
`outbox_max_attempts` e dead-letter com `last_error`.

### Fase 5 — Registry/Index

- crawl de manifestos;
- busca;
- trust/ranking.

Status do slice: registry metadata-only com `registry-serve`, `registry-crawl`,
endpoints de providers/datasets e busca por nome; trust/ranking pendente.

### Fase 6 — Expansão

- CDC nativo;
- mais bancos;
- query federation;
- assinatura assimétrica;
- daemon contínuo;
- edge placement.

Adapter MariaDB (`kind=mariadb`) implementado sobre o protocolo MySQL, com
provider e sink testados contra MariaDB 11. Edge placement implementado com `kind=edge`: espelho sincronizado servindo
snapshot/query read-only, manifesto `role=edge` e escrita recusada.
CDC nativo implementado por tabela publicada (`<tabela>_change_log` e triggers
`<tabela>_cdc_*`) em SQLite, PostgreSQL e MySQL/MariaDB; o feed segue `seq` e o
snapshot usa o mesmo watermark. Datasets genéricos são configurados com
`dataset`, `table`, `role`, `access`, `write_mode`, `primary_key` e `column`;
publicam manifesto, schema, snapshot, query, registry e federation com o mesmo
feed CDC. Com `write_mode=central-first` aceitam operações
`<dataset>.create/update/delete` idempotentes, `expected_version` e grants
offline; a tabela precisa publicar `id` e `version` int64.
Daemon contínuo implementado com `sync-daemon CONFIG`, intervalo e limite de ciclos configuráveis. Status do slice: query federation read-only implementada com `POST /v1/query`
no provider e `POST /v1/registry/query` no registry (whitelist de
colunas/operadores, merge e limite global). Schema evolution implementado com
`schema_version`, `GET /v1/datasets/items/schema`, colunas configuráveis e
propagação para consumer/registry. mTLS implementado com `dbmesh-tls-proxy`,
`https_conn_client_mtls` e verificação de certificado de cliente. Rate limiting
e CORS completos com 429, `Retry-After`, `X-RateLimit-*` e preflight.
Observabilidade implementada com `/v1/ready`, `/v1/metrics`, readiness e
métricas de requests, watermark, queries, providers/lag, datasets e outbox.
Assinaturas assimétricas Ed25519 (RFC 8032) implementadas em
`seed-libs/ed25519`, usadas em grants, eventos de outbox e no manifesto.
O manifesto é assinado com HMAC-SHA256 ou Ed25519 quando o provider tem chave;
o consumer verifica a assinatura no `sync-config` e pode exigir assinatura com
`require_manifest_signature`. Discovery público em
`/.well-known/dbmesh.json`. `access=public` libera leitura anônima de
manifesto/schema/snapshot/changes/query sob rate limit; escrita, grants e
métricas continuam autenticados. Registry trust/ranking implementado (`trust`, `rank`, `min_trust`). Federation
com pushdown, inner/left join, count/sum e group_by implementada. Relógio de
parede portátil (`clock_epoch_ms`/`time_now_ms`) usado para grants e
timestamps; `clock_monotonic_ms` permanece para deadlines/backoff.

---

## 28. Decisões abertas

1. HMAC vs ECDSA/Ed25519 para manifesto no MVP.
2. Polling vs CDC nativo no primeiro piloto.
3. Formato do cursor/watermark.
4. Snapshot em JSON puro vs formato columnar.
5. Estratégia de deletes (tombstone/soft delete).
6. Limite de retenção do feed.
7. Auth MVP: API key apenas ou OIDC também.
8. Estrutura exata dos grants offline.
9. Como validar relógio de dispositivo.
10. Um binário por adapter ou um binário com múltiplas entradas.
11. Registry centralizado vs descoberta via DNS/manifestos.
12. Política de licença dos datasets públicos.

---

## 29. Critérios de aceitação técnica

1. Provider publica manifesto assinado e datasets públicos/autenticados.
2. Consumer resolve, verifica e faz snapshot + feed em SQLite/MySQL/PG.
3. Reaplicação de feed é idempotente.
4. Feed expirado força novo snapshot.
5. Dataset privado não aparece nem responde.
6. Central-first só confirma após commit central.
7. Outbox offline sobrevive a crash e reenvia sem duplicar.
8. Grant expirado/esgotado bloqueia contingência.
9. Provider e consumer sobrevivem a restart.
10. Schema evolution aditivo não quebra consumidor.
11. Logs/status mostram lag, cursor, erros e outbox.
12. Testes passam em Linux, Windows e macOS arm64.
