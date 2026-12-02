# DBMesh — Product Requirements Document (PRD)

- **Produto:** DBMesh
- **Versão do documento:** 0.1
- **Status:** draft para revisão
- **Data:** 2026-12-02
- **Nome de trabalho:** DBMesh (verificar marca/domínio antes de lançamento)
- **Escopo:** MVP com SQLite, MySQL e PostgreSQL
- **Fora do MVP:** Ridge e outros bancos

---

## 1. Resumo executivo

DBMesh é uma malha de datasets SQL para empresas e aplicações que precisam
compartilhar, replicar e manter cópias locais de dados entre bancos diferentes.

O produto tem dois lados:

1. **Provider**: roda ao lado do banco de origem e publica datasets (views),
   manifesto, snapshots, feeds de mudança e operações de escrita de domínio.
2. **Consumer**: aplicação, daemon, CLI ou ETL que assina datasets e mantém uma
   réplica, cache ou materialized view em SQLite, MySQL ou PostgreSQL.

O caminho padrão é **central-first**: a escrita acontece no banco de produção da
empresa e o consumidor recebe uma réplica de leitura. A exceção é a
**contingência offline autorizada**: quando a rede falha, operações explicitamente
permitidas (por exemplo, venda em dinheiro no PDV ou marcação de ponto) podem ser
gravadas localmente, com durabilidade e outbox, e sincronizadas depois.

DBMesh não é um banco de dados novo, não é um ORM e não substitui PostgreSQL,
MySQL ou SQLite. Ele é a camada de contrato, descoberta, autorização, federação e
sincronização entre bancos existentes.

---

## 2. Problema

Empresas mantêm os mesmos dados em vários lugares:

- banco central de produção;
- réplicas de relatórios;
- caches locais em aplicações;
- PDVs e dispositivos de campo;
- bases de referência (CNPJ, CEP, empresas, preços públicos);
- parceiros e outras empresas que precisam consumir ou compartilhar dados.

As soluções atuais exigem uma combinação de ETL, CDC, APIs ad hoc, replicação
proprietária e sincronização feita à mão. Isso cria:

- contratos de dados informais e divergentes;
- credenciais de banco expostas;
- dificuldade de separar dados públicos de privados;
- réplicas desatualizadas ou inconsistentes;
- perda de operações offline;
- duplicação de dados em várias ferramentas;
- dificuldade de descobrir quem publica qual dataset e com qual contrato.

---

## 3. Objetivos

### 3.1 Objetivos do produto

- Publicar datasets SQL com contrato explícito (schema, chave, versão, acesso,
  modo de sincronização).
- Permitir que consumidores mantenham réplicas/caches locais atualizados de
  forma incremental, verificável e resiliente.
- Separar claramente dados públicos, autenticados e privados.
- Padronizar o caminho central-first para escrita.
- Permitir contingência offline apenas quando explicitamente autorizada.
- Funcionar com SQLite, MySQL e PostgreSQL no MVP.
- Reduzir o custo operacional de ETL/replicação para casos comuns.

### 3.2 Objetivos de negócio

- Servir dados de referência (CNPJ, CEP) com alta fan-out e leitura local.
- Sincronizar catálogo/preço/estoque para PDVs.
- Alimentar réplicas de relatórios sem sobrecarregar produção.
- Criar uma base para compartilhamento de dados entre empresas.

### 3.3 Não objetivos do MVP

- Substituir bancos de dados existentes.
- Ser um banco distribuído com transações globais.
- Implementar 2PC/XA como modo padrão.
- Implementar sharding/rebalanceamento automático.
- Implementar multi-master genérico.
- Suportar escrita SQL arbitrária em bancos de produção.
- Incluir Ridge ou outros bancos além de SQLite, MySQL e PostgreSQL.
- Ser um ORM.
- Ser um data lake ou warehouse.

---

## 4. Personas

### 4.1 Publisher / administrador de dados

Responsável por expor datasets, definir views públicas, permissões, feeds,
retenção e limites. Quer publicar dados sem abrir o banco inteiro.

### 4.2 Consumidor / aplicação

Aplicação, ETL ou serviço que precisa de uma cópia local atualizada. Quer ler
localmente, tolerar falhas de rede e não implementar sincronização do zero.

### 4.3 Operador de PDV

Precisa vender mesmo com internet instável. Consulta catálogo local; em
contingência autorizada, registra a venda localmente e sincroniza depois.

### 4.4 Analista / relatórios

Precisa de uma réplica atualizada do banco de produção sem consultar produção
diretamente.

### 4.5 Parceiro / empresa externa

Consome datasets públicos ou autenticados de outra empresa, com contrato,
licença e limites claros.

---

## 5. Conceitos e terminologia

| Termo | Definição |
|---|---|
| **Dataset** | Unidade publicada: uma view/tabela com schema, chave, versão, acesso e política de sync |
| **Provider** | Lado servidor que publica datasets a partir do banco de origem |
| **Consumer** | Lado cliente que assina datasets e mantém réplica/cache local |
| **Manifest** | Documento assinado que descreve datasets, schema, auth, feeds e limites |
| **Snapshot** | Cópia completa de um dataset em um watermark |
| **Feed** | Sequência incremental de mudanças a partir de um cursor |
| **Watermark** | Marca de consistência (commit/versão) compartilhada entre snapshot e feed |
| **Central-first** | Escrita no banco central antes de qualquer cache local |
| **Offline-authorized** | Exceção autorizada para gravar localmente sob falha de rede |
| **Reference DB** | Base de referência atualizada por um publisher e read-only para consumidores |
| **Production DB** | Base central da empresa, fonte da verdade |
| **Edge/POS** | Banco local com operações permitidas em contingência |
| **Outbox** | Registro transacional de operações locais pendentes de envio |
| **Grant offline** | Autorização assinada com tipos de operação, limites e validade |

---

## 6. Papéis dos dados e políticas de escrita

### 6.1 Referência (reference)

- Fonte da verdade: publisher do dataset.
- Consumidores externos: somente leitura.
- Atualização: snapshot + feed.
- Escrita de consumidor: proibida.
- Exemplos: CNPJ, CEP, empresas, tabelas públicas.

### 6.2 Produção/central (production)

- Fonte da verdade: banco central da empresa.
- Escrita: via API de domínio central-first.
- Consumidores: leitura via views, réplicas ou feeds.
- SQL de escrita arbitrário: proibido.
- Exemplos: vendas consolidadas, pedidos, cadastro, financeiro.

### 6.3 Edge/PDV (edge)

- Fonte da verdade: banco local para operações explicitamente permitidas.
- Escrita normal: central-first.
- Escrita local: apenas em contingência autorizada.
- Sincronização: outbox at-least-once + idempotência no central.
- Exemplos: venda em dinheiro, marcação de ponto, inspeção offline.

### 6.4 Modos de commit

| Modo | Onde finaliza | Offline | Exemplo |
|---|---|---|---|
| `central-first` | banco central | não | pedido, cadastro, pagamento |
| `online-only` | central/externo | não | cartão, fiscal, cupom único |
| `offline-authorized` | local, com grant | sim, com limites | venda em dinheiro, ponto |
| `owner-final` | nó dono da chave | conforme dono | estoque por loja, ledger particionado |
| `reservation` | central reserva, local confirma | não para reservar | estoque global, assento |
| `reference` | publisher | n/a | CNPJ, CEP |

---

## 7. Arquitetura do produto

```text
                       ┌─────────────────────┐
                       │  Registry/Index     │
                       │  (opcional no MVP)  │
                       └──────────┬──────────┘
                                  │ manifesto
                                  ▼
┌──────────────┐        ┌─────────────────────┐        ┌──────────────────┐
│ Banco de     │        │  DBMesh Provider    │        │ DBMesh Consumer  │
│ origem       │◄──────►│  manifest/query/    │◄──────►│  subscribe/sync  │
│ PG/MySQL/    │        │  snapshot/feed/auth │        │  apply/outbox    │
│ SQLite       │        └─────────────────────┘        └────────┬─────────┘
└──────────────┘                                               │
                                                               ▼
                                                      ┌──────────────────┐
                                                      │ Banco local      │
                                                      │ SQLite/MySQL/PG  │
                                                      └──────────────────┘
```

### 7.1 Provider

Responsabilidades:

- conectar ao banco de origem com usuário read-only, quando possível;
- expor datasets publicados;
- gerar manifesto assinado;
- autenticar e autorizar consumidores;
- aplicar rate limit, timeout e limites de resposta;
- servir snapshots e feeds;
- receber operações de escrita de domínio (central-first);
- receber outbox de contingência autorizada;
- validar idempotência, sequência, grant e regras de negócio;
- emitir métricas de lag, erros e uso.

### 7.2 Consumer

Responsabilidades:

- resolver nome → endpoint + manifesto;
- autenticar;
- baixar snapshot e feed;
- aplicar de forma idempotente no banco local;
- manter cursor/watermark;
- lidar com retries/backoff;
- detectar feed expirado e refazer snapshot;
- manter outbox local para contingência autorizada;
- enviar operações centrais;
- expor métricas e status;
- opcionalmente, fornecer SQL local para a aplicação.

### 7.3 Registry/Index (pós-MVP)

- índice metadata-only de datasets públicos;
- crawl de manifestos;
- busca por nome, descrição, schema, tags;
- ranking/trust;
- nunca indexa dados privados.

No MVP, descoberta pode ser por configuração + `.well-known/dbmesh.json` + DNS.

---

## 8. Requisitos funcionais

### 8.1 Publicação e manifesto

- **FR-01**: o provider deve publicar um manifesto com datasets, schema, tipos,
  chave primária, versão, acesso, feeds e limites.
- **FR-02**: o manifesto deve ser assinado e verificável.
- **FR-03**: o manifesto deve listar apenas datasets públicos/autenticados;
  datasets privados não podem aparecer.
- **FR-04**: o provider deve expor `/.well-known/dbmesh.json` ou endpoint equivalente.
- **FR-05**: o schema deve usar tipos canônicos e mapeamento para SQLite/MySQL/PG.

### 8.2 Acesso

- **FR-06**: datasets públicos devem permitir leitura anônima com rate limit.
- **FR-07**: datasets autenticados devem aceitar OIDC/API key no MVP.
- **FR-08**: dados privados não podem ser consultados nem descobertos.
- **FR-09**: o provider deve aplicar row/column policies e filtros por tenant.
- **FR-10**: erros e estatísticas não podem vazar dados privados.

### 8.3 Consulta

- **FR-11**: o provider deve oferecer consulta SQL read-only sobre views publicadas.
- **FR-12**: consultas públicas devem ter limite de linhas, bytes e timeout.
- **FR-13**: deve existir endpoint público restrito por view, sem SQL arbitrário.
- **FR-14**: o provider deve rejeitar múltiplas statements em uma requisição.
- **FR-15**: o provider deve negar DDL, comandos de sessão e funções perigosas.
- **FR-16**: a resposta deve conter colunas, linhas, contagem e metadados de versão.

### 8.4 Sincronização

- **FR-17**: o consumer deve baixar snapshot em um watermark.
- **FR-18**: o consumer deve continuar do feed a partir do watermark.
- **FR-19**: a aplicação local deve ser idempotente.
- **FR-20**: o feed deve suportar insert/update/delete (tombstone).
- **FR-21**: o consumer deve persistir o cursor de forma durável.
- **FR-22**: o consumer deve refazer snapshot se o feed expirar.
- **FR-23**: o provider deve declarar retenção e política de compactação.
- **FR-24**: o consumer deve verificar assinatura/checksum dos lotes.

### 8.5 Escrita central-first

- **FR-25**: o provider deve oferecer operações de domínio idempotentes.
- **FR-26**: o cliente deve enviar `operation_id`/idempotency key.
- **FR-27**: o central deve confirmar somente após commit durável.
- **FR-28**: o cliente não pode considerar sucesso local antes do ack.
- **FR-29**: operações `online-only` devem falhar ou ficar pendentes sem o central.

### 8.6 Contingência offline autorizada

- **FR-30**: a contingência só pode ser ativada com grant offline válido.
- **FR-31**: o grant deve limitar operações, quantidade, valor e tempo.
- **FR-32**: a ativação e o encerramento da contingência devem ser auditados.
- **FR-33**: venda/registro + outbox devem ser commitados na mesma transação local.
- **FR-34**: o outbox deve ter retry com backoff, lease e dead-letter.
- **FR-35**: o servidor deve deduplicar por idempotency key.
- **FR-36**: operações rejeitadas devem ir para `needs_review`, sem apagar o local.
- **FR-37**: o consumidor deve expor status `offline_pending`, `syncing`,
  `confirmed`, `rejected`, `expired`.
- **FR-38**: ao esgotar limites do grant, novas operações offline devem ser
  bloqueadas ou exigir reconexão.

### 8.7 Operação e observabilidade

- **FR-39**: health/status do provider e do consumer.
- **FR-40**: métricas de lag, cursor, linhas aplicadas, erros, retries e dead-letter.
- **FR-41**: logs estruturados com request/operation IDs.
- **FR-42**: comandos de status/verify/compact no consumer.
- **FR-43**: alertas para outbox crescente, feed expirado e falha persistente.

---

## 9. Requisitos não funcionais

### 9.1 Compatibilidade

- SQLite, MySQL e PostgreSQL como origem e destino.
- Tipos canônicos: null, bool, int64, decimal, text, timestamp, json, bytea, uuid.
- Schema evolution aditiva deve ser compatível; mudanças breaking exigem nova
  versão do dataset.

### 9.2 Desempenho (metas do MVP)

- consulta pública pequena: p95 < 2 s;
- manifesto/schema: p95 < 200 ms;
- lag de sincronização: < 60 s em operação normal;
- ack de operação central-first: p95 < 2 s em rede local;
- snapshot inicial: throughput suficiente para 1M linhas em janela operacional;
- overhead do provider sobre o banco de origem: baixo e mensurável.

### 9.3 Confiabilidade

- commit local durável antes de confirmar operação offline;
- entrega at-least-once;
- efeito exactly-once via idempotência;
- retomada após crash sem perda de cursor/outbox;
- feed expirado força novo snapshot;
- falha do provider não corrompe réplica local.

### 9.4 Segurança

- TLS obrigatório fora de loopback;
- credenciais de banco nunca expostas ao consumidor;
- API keys/OIDC com escopo por dataset;
- assinatura de manifesto e lotes;
- proteção contra replay;
- rate limit e limites de recursos;
- auditoria de acesso e escrita;
- LGPD/licença para dados de referência.

### 9.5 Operação

- provider como binário/sidecar, sem exigir mudança de engine;
- consumer como CLI/daemon/biblioteca;
- configuração declarativa;
- logs/métricas;
- upgrade compatível.

---

## 10. API e protocolo (MVP)

### 10.1 Provider

```text
GET  /.well-known/dbmesh.json
GET  /v1/manifest
GET  /v1/datasets
GET  /v1/datasets/{name}/schema
POST /v1/query
GET  /v1/datasets/{name}/snapshot?watermark=...
GET  /v1/datasets/{name}/changes?cursor=...
POST /v1/operations
POST /v1/outbox
GET  /v1/health
```

### 10.2 Consumer CLI

```bash
dbmesh pull    cnpj.empresas --to local.db
dbmesh follow  cnpj.empresas --to local.db --cursor auto
dbmesh sync    loja.42.catalogo --to pos.db
dbmesh status
dbmesh verify
dbmesh compact
```

### 10.3 Envelope de resposta

```json
{
  "success": true,
  "data": {
    "rows": [],
    "columns": [],
    "row_count": 0,
    "watermark": "...",
    "as_of": "..."
  },
  "error": null,
  "metadata": {
    "request_id": "...",
    "execution_time_ms": 12,
    "source": "dbmesh://acme/catalog",
    "cache": "miss",
    "consistency": "eventual"
  }
}
```

### 10.4 Erros

Códigos estáveis:

- `UNAUTHORIZED`
- `PERMISSION_DENIED`
- `DATASET_NOT_FOUND`
- `RATE_LIMITED`
- `QUERY_ERROR`
- `STATEMENT_TIMEOUT`
- `FEED_EXPIRED`
- `SYNC_TOO_FAR_BEHIND`
- `SCHEMA_INCOMPATIBLE`
- `OFFLINE_NOT_AUTHORIZED`
- `OFFLINE_LIMIT_EXCEEDED`
- `OPERATION_PENDING`
- `OPERATION_REJECTED`
- `NEEDS_REVIEW`

---

## 11. Casos de uso do MVP

### 11.1 Dados públicos de referência (CNPJ/CEP)

- dataset `reference`;
- leitura anônima;
- snapshot + feed;
- consumidor mantém cache local;
- sem escrita externa;
- TTL e licença explícitos.

### 11.2 Catálogo/preço no PDV

- dataset `production`/`reference`;
- leitura local;
- feed de atualização;
- preço com versão;
- estoque por loja ou central, conforme política.

### 11.3 Venda em dinheiro no PDV

- `offline-authorized`;
- grant válido;
- venda + outbox na mesma transação;
- sincronização at-least-once;
- idempotência no central;
- UI marca contingência.

### 11.4 Marcação de ponto

- `offline-authorized`;
- registro append-only assinado;
- sequência por dispositivo;
- relógio local + recebido;
- reconciliação tardia;
- anti-replay.

### 11.5 Relatórios

- dataset `production`;
- réplica PostgreSQL/MySQL;
- snapshot + feed;
- watermark consistente;
- leitura sem carga em produção.

---

## 12. Critérios de aceitação do MVP

1. Um dataset público CNPJ pode ser publicado e consumido por SQLite/MySQL/PG.
2. Um consumidor mantém snapshot + feed sem duplicar linhas.
3. Um feed expirado força novo snapshot automaticamente.
4. Um dataset autenticado rejeita acesso anônimo.
5. Um dataset privado não aparece no manifesto nem na API.
6. Uma venda central-first só é confirmada após commit central.
7. Uma venda offline autorizada sobrevive a crash local e sincroniza depois.
8. Um reenvio de venda não duplica no central.
9. Um grant expirado/esgotado bloqueia novas operações offline.
10. O consumidor reporta lag, cursor, erros e status.
11. O provider e o consumer continuam funcionando após restart.
12. O schema evolution aditivo não quebra consumidores existentes.

---

## 13. Métricas de produto

- número de datasets publicados;
- número de consumidores ativos;
- volume sincronizado;
- lag p50/p95;
- taxa de sucesso de sync;
- taxa de duplicatas deduplicadas;
- operações offline por período;
- tempo de reconciliação;
- erros por código;
- outbox pendente;
- tempo de snapshot inicial;
- satisfação de usuários/pilotos.

---

## 14. Riscos e mitigações

| Risco | Mitigação |
|---|---|
| Dialeto SQL divergente | subconjunto canônico + capability negotiation |
| CDC complexo por banco | MVP com polling/versão; CDC nativo depois |
| Schema drift | versão de dataset + schema manifest + compatibilidade |
| Vazamento de dados privados | views, RLS, allowlist, auditoria, testes de segurança |
| Perda de venda offline | transação local + outbox + fsync + retry |
| Duplicação no central | idempotency keys + unique constraint |
| Outbox crescendo | limites, alertas, backpressure |
| Relógio do dispositivo errado | sequência + received_at + janela de tempo |
| Feed expirado | snapshot automático |
| Conflito de estoque | estoque por loja ou reservation central |
| Dados públicos com licença restrita | metadados de licença/proveniência |
| Operação do provider | sidecar simples, health, métricas, limites |

---

## 15. Fases

### Fase 0 — Especificação

- manifesto;
- tipos canônicos;
- semântica de snapshot/feed;
- outbox/idempotência;
- ameaças e auth.

### Fase 1 — Provider read-only + consumer

- PostgreSQL, MySQL, SQLite;
- datasets públicos/autenticados;
- snapshot + feed;
- consumer SQLite/MySQL/PG;
- CLI/daemon.

### Fase 2 — Central-first writes

- operações de domínio;
- idempotência;
- estados pendentes;
- rate limit/auth.

### Fase 3 — Contingência offline autorizada

- grant offline;
- outbox local;
- retries/dead-letter;
- reconciliação;
- casos PDV/ponto.

### Fase 4 — Registry/index

- crawl de manifestos;
- busca;
- trust/ranking;
- datasets públicos.

### Fase 5 — Expansão

- CDC nativo;
- mais bancos;
- query federation;
- replicação bidirecional específica;
- edge placement.

---

## 16. Questões abertas

1. Auth do MVP: API key, OIDC ou ambos?
2. Formato canônico de schema: JSON próprio ou padrão existente?
3. Snapshot: full table, página, ou Arrow/Parquet?
4. Feed: polling por `updated_at` ou CDC nativo no MVP?
5. Como representar deletes sem soft delete?
6. Qual o limite de retenção/feed no MVP?
7. Qual o primeiro piloto: CNPJ/CEP, PDV ou relatórios?
8. Qual o formato de grant offline e quem assina?
9. Como validar relógio de dispositivo?
10. Qual a política de licença para datasets públicos?
11. Registry centralizado ou descoberta via DNS/manifestos?
12. Qual o modelo de cobrança/limites?

---

## 17. Definição de pronto

O MVP está pronto quando:

- um producer publica um dataset real;
- um consumer mantém réplica local atualizada;
- um dataset público e um autenticado funcionam;
- um cenário de relatório é sincronizado sem carga em produção;
- um cenário de PDV central-first funciona;
- um cenário de contingência offline autorizada funciona com crash/retry;
- não há duplicação de vendas;
- o operador consegue ver lag, erros e status;
- a documentação cobre setup, auth, schema, sync e recuperação.
