# Instalação

DBMesh é um binário Seed. A instalação tem três partes: o compilador, o checkout
de `seed-libs` e as bibliotecas de cliente dos bancos que você vai usar.

## 1. Compilador Seed

Use a release **0.1.5-alpha ou posterior**, que inclui `clock_epoch_ms` e
`sleep_ms`.

```sh
seedc --help
```

Se estiver compilando o compilador a partir do fonte:

```sh
cd seed-lang
./tools/seedbuild.sh build compiler/seedc.sd --out .build/seedc
```

No macOS arm64, use `seed0` + a fonte do compilador se a release local não
mapear `sendto` (corrigido a partir de 0.1.5-alpha):

```sh
./bootstrap/seed0 compiler/seedc.sd -- compiler/seedc.sd .build/seedc macos-arm64
```

## 2. Layout do workspace

Os imports do DBMesh apontam para `../../libs`:

```text
workspace/
  dbmesh/
    src/main.sd
    src/tls_proxy.sd
    tests/
  libs/
    http/
    net/
    sqlite/
    postgres/
    mysql/
    time/
    ed25519/
    ...
```

```sh
git clone https://github.com/aerunti/seed-libs.git libs
git clone https://github.com/aerunti/dbmesh.git dbmesh
```

## 3. Dependências por plataforma

### Linux

```sh
sudo apt-get install -y build-essential libsqlite3-dev libpq-dev \
  libmysqlclient-dev openssl python3
```

O binário principal carrega `libsqlite3.so.0`, `libpq.so.5` e a biblioteca do
MySQL/MariaDB em runtime. O proxy mTLS usa OpenSSL 3 (`libssl.so.3`).

### macOS (arm64)

```sh
brew install sqlite libpq mysql-client openssl@3
```

O compilador mapeia:

- SQLite para `/usr/lib/libsqlite3.dylib`;
- libpq para `/opt/homebrew/opt/libpq/lib/libpq.5.dylib`;
- OpenSSL para `/opt/homebrew/opt/openssl@3/lib/libssl.dylib`.

### Windows (x86-64)

- SQLite vem com o sistema como `winsqlite3.dll`.
- PostgreSQL: instale o cliente e deixe `libpq.dll` no `PATH`.
- MySQL/MariaDB: instale o cliente e deixe a DLL correspondente no `PATH`.
- O proxy mTLS não é validado no Windows; o binário principal continua
  portátil e usa apenas HTTP local.

## 4. Build

### Linux/macOS

```sh
cd dbmesh
seedc src/main.sd out/dbmesh
chmod +x out/dbmesh
```

Proxy mTLS:

```sh
seedc src/tls_proxy.sd out/dbmesh-tls-proxy
```

### Windows

```powershell
cd dbmesh
seedc.exe src\main.sd out\dbmesh.exe windows
```

Se você usa o compilador de uma release, o terceiro argumento `windows` já é o
padrão no executável Windows; em builds cruzados ele é obrigatório.

## 5. Verificação

```sh
./out/dbmesh seed /tmp/source.db
```

O smoke test completo (provider, sync e snapshot) está no E2E:

```sh
bash tests/e2e.sh "$(command -v seedc)"
```

Windows:

```powershell
pwsh -File tests/e2e.ps1 -Seedc (Get-Command seedc.exe).Source
```

## 6. Bancos para os testes de integração

Os E2E assumem servidores locais:

| Teste | Servidor |
|---|---|
| `postgres-e2e.sh`, `postgres-ops-e2e.sh`, `postgres-sink-e2e.sh` | PostgreSQL em `127.0.0.1:5432`, usuário `seed`, senha `seed`, banco `seed` |
| `mysql-e2e.sh`, `mysql-ops-e2e.sh`, `mysql-sink-e2e.sh` | MySQL em `127.0.0.1:3307` |
| `mariadb-e2e.sh` | MariaDB 11 em `127.0.0.1:3308` |
| `cdc-e2e.sh postgres|mysql` | mesmos servidores acima |
| `generic-cdc-e2e.sh`, `generic-write-e2e.sh`, `manifest-signature-e2e.sh` e `public-read-e2e.sh` (postgres/mysql) | mesmos servidores acima |

Exemplo com containers:

```sh
podman run -d --name seed-mysql -e MYSQL_ROOT_PASSWORD=root \
  -e MYSQL_DATABASE=seed -e MYSQL_USER=seed -e MYSQL_PASSWORD=seed \
  -p 127.0.0.1:3307:3306 mysql:5.7

podman run -d --name seed-mariadb -e MARIADB_ROOT_PASSWORD=root \
  -e MARIADB_DATABASE=seed -e MARIADB_USER=seed -e MARIADB_PASSWORD=seed \
  -p 127.0.0.1:3308:3306 mariadb:11
```

## 7. Instalação como serviço

O binário é um processo de longa duração sem daemonização própria. Use o
gerenciador do sistema. Exemplo systemd para um provider:

```ini
[Unit]
Description=DBMesh provider
After=network-online.target

[Service]
WorkingDirectory=/opt/dbmesh
ExecStart=/opt/dbmesh/out/dbmesh serve /etc/dbmesh/provider.conf
Restart=on-failure
User=dbmesh

[Install]
WantedBy=multi-user.target
```

Para sync contínuo, troque `serve` por `sync-daemon` e aponte para a config do
sink.

## 8. Atualização

1. pare o serviço;
2. substitua o binário;
3. rode `sync-config` ou deixe o daemon refazer o ciclo;
4. se `schema_version` mudou, o consumer refaz o snapshot automaticamente;
5. se o cursor antigo for de uma versão anterior ao CDC, o consumer detecta e
   refaz o snapshot uma vez.

## Problemas comuns

- **`cannot open writer`**: outro processo mantém o SQLite aberto ou o caminho
  não existe; use um arquivo por provider.
- **`libpq` não encontrada (macOS)**: instale `libpq` via Homebrew; o caminho
  absoluto já está no compilador 0.1.5+.
- **`cannot open source` no MySQL/MariaDB**: confira porta, usuário, banco e se
  o driver foi carregado (`ldd out/dbmesh`).
- **`PAGE_TOO_LARGE`**: aumente `page_max_bytes` no provider e
  `response_max_bytes` no consumer.
- **mTLS rejeitado**: confira `client_ca`, o SAN do certificado de servidor e a
  CA usada pelo cliente.
