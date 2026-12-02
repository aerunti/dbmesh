# Uso

Este guia cobre configuração, CLI, API HTTP e os cenários principais. Para
instalar, veja [INSTALL.md](INSTALL.md).

## 1. Configuração

A configuração é um arquivo `chave=valor`, uma por linha; linhas vazias e
linhas iniciadas por `#` são ignoradas. A mesma estrutura serve para provider,
sink, edge, registry e daemon.

### 1.1 Campos

| Chave | Default | Uso |
|---|---|---|
| `kind` | `sqlite` | `sqlite`, `postgres`, `mysql`, `mariadb`, `edge`, `registry` |
| `host` | `127.0.0.1` | host do banco remoto |
| `dbport` | `5432` | porta do banco remoto |
| `user`, `password`, `database` | vazio | credenciais do banco remoto |
| `sqlite` | `source.db` | caminho do SQLite (source, sink, edge ou registry) |
| `port` | `18580` | porta HTTP do provider/registry/edge |
| `token` | vazio | Bearer token; vazio desabilita auth |
| `grant_secret` | vazio | segredo HMAC para grants/eventos |
| `signature_scheme` | `hmac` | `hmac` ou `ed25519` |
| `grant_public_key` | vazio | chave pública Ed25519 (hex, 32 bytes) |
| `grant_private_key` | vazio | chave privada Ed25519 (hex, 32 bytes) |
| `grant_max_events` | `100` | teto de eventos por grant |
| `grant_ttl_seconds` | `86400` | validade do grant |
| `page_max_bytes` | `33554432` | limite de página no snapshot chunked |
| `response_max_bytes` | `33554432` | limite de resposta no consumer |
| `require_event_signature` | `false` | exige assinatura também em lotes online |
| `require_manifest_signature` | `false` | consumer exige manifesto assinado |
| `outbox_max_attempts` | `5` | tentativas antes de dead-letter |
| `outbox_batch_limit` | `100` | eventos por claim |
| `outbox_lease_ms` | `30000` | duração do lease |
| `outbox_base_backoff_ms` | `1000` | backoff inicial |
| `outbox_max_backoff_ms` | `60000` | teto do backoff |
| `dataset` | `items` | nome publicado (rota/estado/manifesto) |
| `table` | vazio | tabela/view de origem; vazio usa `dataset` |
| `primary_key` | `id` | coluna publicada como chave primária |
| `role` | `production` | `production`, `reference` ou `edge` |
| `access` | `authenticated` | `authenticated` ou `public` (leitura anônima) |
| `write_mode` | `central-first` (items) / `none` (genérico) | `central-first` ou `none` |
| `dataset_version` | `1` | versão publicada do dataset |
| `schema_version` | `1` | versão do schema (muda → re-snapshot) |
| `column` | quatro colunas padrão | `nome|tipo`; repetível |
| `provider` | vazio | `id|host:porta|token|trust`; repetível (registry) |
| `sync_interval_ms` | `5000` | intervalo do `sync-daemon` |
| `sync_max_cycles` | `0` | ciclos do daemon; `0` = infinito |
| `tls_cert`, `tls_key`, `client_ca` | vazio | proxy mTLS |
| `rate_limit_per_minute` | `0` | 0 desabilita |
| `rate_limit_window_ms` | `60000` | janela do rate limit |
| `cors_allow_origin` | vazio | `*` ou origem exata |
| `cors_allow_methods` | `GET,POST,OPTIONS` | métodos do preflight |
| `cors_allow_headers` | `Authorization,...` | headers do preflight |
| `cors_max_age` | `600` | cache do preflight |
| `metrics_outbox_db` | vazio | outbox exposto nas métricas do registry |

### 1.2 Provider SQLite

```ini
kind=sqlite
sqlite=/var/lib/dbmesh/source.db
port=18585
token=secret
grant_secret=segredo-hmac
grant_max_events=100
grant_ttl_seconds=86400
page_max_bytes=33554432
rate_limit_per_minute=120
cors_allow_origin=*
```

### 1.3 Provider PostgreSQL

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

### 1.4 Provider MySQL/MariaDB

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

O sink não precisa de `grant_secret` para leitura. Para assinar eventos do
outbox, informe `grant_secret` ou as chaves Ed25519.

### 1.6 Edge

```ini
kind=edge
sqlite=/var/lib/dbmesh/edge.db
port=18610
token=secret
```

O edge lê `items_sync` e `dbmesh_sync_state`; ele não escreve.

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

### 1.8 Dataset genérico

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

O provider publica `/v1/datasets/catalog/{schema,snapshot,changes}` e
`/v1/query`. Com `role=reference`/`write_mode=none` o manifesto sai com
`operations=[]`; cada tabela ganha `<tabela>_change_log` e triggers
`<tabela>_cdc_*`, e o consumer aplica snapshot e mudanças incrementalmente.

Para aceitar escrita central-first, troque `role=production` e
`write_mode=central-first` e configure `grant_secret` (ou chaves Ed25519). Sem
`write_mode`, um dataset genérico é read-only. As
operações são `<dataset>.create/update/delete` e o payload leva todas as colunas
publicadas exceto `version`:

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"operation_id":"c-1","type":"catalog.create",
       "payload":{"id":3,"sku":"C-3","name":"gamma","price":"30.00"}}' \
  http://127.0.0.1:18593/v1/operations
```

O servidor atribui `version`, aplica idempotência por `operation_id` e aceita
`expected_version` no payload. Grants offline usam `allowed_operations` com os
mesmos nomes. A tabela precisa publicar `id` (int64) e `version` (int64).

### 1.9 Ed25519

```ini
signature_scheme=ed25519
grant_public_key=<32 bytes em hex>
grant_private_key=<32 bytes em hex>
```

Gere um par com um seed de 32 bytes e `ed25519-pub`:

```sh
SEED=$(openssl rand -hex 32)
./out/dbmesh ed25519-pub "$SEED"
```

## 2. CLI

```text
serve CONFIG             provider/edge HTTP
registry-serve CONFIG    registry HTTP
registry-crawl CONFIG    crawl único
sync PORT SINK TOKEN     sync para sink SQLite
sync-config CONFIG       sync com config
sync-daemon CONFIG       sync contínuo
dump-config CONFIG       dump do sink
seed DB                  dataset de exemplo
seed-large DB            100 linhas grandes para streaming
mutate DB                update/insert/delete de exemplo
evolve-add DB            adiciona a coluna sku
evolve-rename DB         renomeia price para cost
schema-show SINK         schema version + colunas
schema-row SINK          primeira linha no schema atual
count SINK               contagem e soma de tamanho
post PORT TOKEN BODY     POST /v1/echo
outbox-post PORT TOKEN BODY
operate PORT TOKEN BODY  POST /v1/operations
grant-issue PORT TOKEN GRANT_ID
outbox-add SINK ID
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

Todas as rotas, exceto health/ready, usam `Authorization: Bearer TOKEN` ou
`X-DBMesh-Key: TOKEN`.

### 3.1 Manifesto e schema

```sh
curl -H 'Authorization: Bearer secret' http://127.0.0.1:18585/v1/manifest
curl -H 'Authorization: Bearer secret' \
  http://127.0.0.1:18585/v1/datasets/items/schema
```

O manifesto declara `role`, `write_mode`, colunas, operações e parâmetros de
sync. Um edge publica `role: "edge"` e `write_mode: "none"`.

Quando o provider tem `grant_secret` ou chaves Ed25519, o manifesto inclui
`"signature"` no fim do corpo, cobrindo o JSON sem esse campo. O consumer
verifica automaticamente se tiver a mesma chave; para exigir assinatura use:

```ini
# provider
grant_secret=segredo
# ou
signature_scheme=ed25519
grant_public_key=<hex>
grant_private_key=<hex>

# consumer
grant_secret=segredo
require_manifest_signature=1
```

Sem `require_manifest_signature`, um manifesto não assinado continua aceito
para compatibilidade; com a flag, ausência/invalidade falha o sync
(`MANIFEST_SIGNATURE_REQUIRED`, `MANIFEST_SIGNATURE_INVALID`,
`MANIFEST_SIGNATURE_UNAVAILABLE`).

### 3.1.1 Discovery e leitura pública

```sh
curl http://127.0.0.1:18585/.well-known/dbmesh.json
```

O discovery (`dbmesh/discovery/v1`) é público e informa nome, `access`,
`auth.required`, manifesto e endpoints de schema/snapshot/changes/query.

Com `access=public`, as rotas de leitura aceitam requisições sem token, sempre
sujeitas ao rate limit configurado:

```ini
access=public
rate_limit_per_minute=120
```

Escrita (`/v1/operations`, `/v1/offline-grants`, `/v1/outbox`) e
`/v1/metrics` continuam exigindo `Authorization: Bearer TOKEN`.

### 3.2 Snapshot

```sh
curl -H 'Authorization: Bearer secret' \
  'http://127.0.0.1:18585/v1/datasets/items/snapshot?page=1&limit=100'
```

Resposta:

```json
{"columns":["id","name","price","version"],"rows":[[1,"alpha","10.00",1]],
 "row_count":1,"watermark":2,"next_page":0}
```

Acima do limite, o provider responde `413 PAGE_TOO_LARGE`.

### 3.3 Change feed

```sh
curl -H 'Authorization: Bearer secret' \
  'http://127.0.0.1:18585/v1/datasets/items/changes?cursor=0&limit=100'
```

O cursor é a sequência de `items_change_log`. Upserts trazem `values`; deletes
trazem `key` e `version`.

### 3.4 Query read-only

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"dataset":"items","columns":["id","name"],
       "filters":[{"column":"id","op":"gte","value":1}],"limit":10}' \
  http://127.0.0.1:18585/v1/query
```

Colunas publicadas e operadores `eq`, `ne`, `gt`, `gte`, `lt`, `lte`; não há
SQL arbitrário.

### 3.5 Operations central-first

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"operation_id":"op-1","type":"item.create",
       "payload":{"id":9,"name":"omega","price":"90.00"}}' \
  http://127.0.0.1:18585/v1/operations
```

- mesmo `operation_id` + payload → `duplicate`;
- payload diferente → `409 OPERATION_CONFLICT`;
- `payload.expected_version` → `409 CONFLICT` se divergir.

### 3.6 Grants offline

```sh
curl -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' \
  -d '{"grant_id":"og-1","device_id":"pdv-42",
       "allowed_operations":["item.create"],"max_events":10}' \
  http://127.0.0.1:18585/v1/offline-grants
```

O lote offline envia `"offline": true`, o token completo em `"grant"` e uma
assinatura por evento:

```json
{"offline":true,"grant":{...},
 "events":[{"event_id":"e1","idempotency_key":"e1","type":"item.create",
            "payload":"...","signature":"..."}]}
```

Assinatura de evento (HMAC ou Ed25519):

```text
len(event_id):event_id|len(idempotency_key):idempotency_key|len(type):type|len(payload):payload
```

### 3.7 Outbox local

```sh
./out/dbmesh outbox-add sink.db e1
./out/dbmesh outbox-flush-config outbox.conf
./out/dbmesh outbox-status sink.db
./out/dbmesh outbox-show sink.db
```

Estados: `pending`, `inflight`, `acked`, `dead`.

### 3.8 Registry

```sh
./out/dbmesh registry-crawl registry.conf
curl -H 'Authorization: Bearer regsecret' \
  'http://127.0.0.1:18600/v1/registry/datasets?min_trust=50'
curl -H 'Authorization: Bearer regsecret' \
  'http://127.0.0.1:18600/v1/registry/datasets?q=items'
```

Consulta federada:

```sh
curl -H 'Authorization: Bearer regsecret' -H 'Content-Type: application/json' \
  -d '{"datasets":[{"provider":"p1","dataset":"items","alias":"a"},
                    {"provider":"p2","dataset":"items","alias":"b"}],
       "join":{"left":"a","right":"b","on":"id","type":"inner"},
       "columns":["a.id","a.name","b.name"],"limit":10}' \
  http://127.0.0.1:18600/v1/registry/query
```

### 3.9 Observabilidade

```sh
curl http://127.0.0.1:18585/v1/health
curl http://127.0.0.1:18585/v1/ready
curl -H 'Authorization: Bearer secret' http://127.0.0.1:18585/v1/metrics
```

`/v1/ready` responde `503` quando a fonte falha. `/v1/metrics` traz requests por
rota, latência, watermark, queries, dataset e outbox.

### 3.10 Rate limit e CORS

```ini
rate_limit_per_minute=120
rate_limit_window_ms=60000
cors_allow_origin=https://app.example
```

Excedente: `429 RATE_LIMITED` com `Retry-After` e `X-RateLimit-*`. Preflight
`OPTIONS` responde `204`.

## 4. Cenários completos

### 4.1 Sync único

```sh
./out/dbmesh sync 18585 /var/lib/dbmesh/sink.db secret
./out/dbmesh dump /var/lib/dbmesh/sink.db
```

### 4.2 Sync contínuo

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

### 4.5 Dataset genérico

```sh
./out/dbmesh serve catalog-provider.conf
./out/dbmesh sync-config catalog-sink.conf
./out/dbmesh dump-config catalog-sink.conf
curl -H 'Authorization: Bearer secret' \
  'http://127.0.0.1:18593/v1/datasets/catalog/snapshot?page=1&limit=10'
```

O registry descobre o dataset e a federation consulta pelo nome `catalog`.

### 4.6 Schema evolution

```ini
schema_version=2
column=id|int64
column=name|text
column=price|text
column=version|int64
column=sku|text
```

O consumer adiciona a coluna, refaz o snapshot quando `schema_version` muda e
não remove colunas antigas do sink.

## 5. Troubleshooting

| Sintoma | Causa provável |
|---|---|
| `canonical request failed` / 401 | token incorreto ou ausente |
| `GRANT_EXPIRED` | janela do grant vencida; emita outro |
| `EVENT_SIGNATURE_INVALID` | assinatura de evento ou chave errada |
| `PAGE_TOO_LARGE` | aumente `page_max_bytes`/`response_max_bytes` |
| `sync ok` mas sem linhas | confira `dump-config` e `schema_version` |
| `409 OPERATION_CONFLICT` | mesmo `operation_id` com payload diferente |
| `429 RATE_LIMITED` | reduza a taxa ou aumente `rate_limit_per_minute` |
