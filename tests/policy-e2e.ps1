param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-policy-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$helper = Join-Path $OutDir 'items.py'
$provider = $null
$port = 18831

$helperPy = @'
import sqlite3
import sys

path, mode = sys.argv[1], sys.argv[2]
c = sqlite3.connect(path)
if mode == "seed":
    c.execute("create table items (id integer primary key, name text, price text, version integer, deleted integer, tenant_id text)")
    c.execute("insert into items values (1,'alpha-acme','10.00',1,0,'acme')")
    c.execute("insert into items values (2,'beta-acme','20.00',2,0,'acme')")
    c.execute("insert into items values (3,'gamma-beta','30.00',3,0,'beta')")
else:
    c.execute("update items set name = 'beta-acme-v2', version = 4 where id = 2")
    c.execute("update items set name = 'gamma-beta-v2', version = 5 where id = 3")
    c.execute("update items set deleted = 1, version = 6 where id = 1")
    c.execute("insert into items values (4,'delta-acme','40.00',7,0,'acme')")
c.commit()
c.close()
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "policy e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'policy e2e failed: provider did not listen'
}

function Start-Provider([string]$Conf, [string]$Log) {
  $script:provider = Start-Process -FilePath $exe -ArgumentList @('serve', $Conf) `
    -PassThru -RedirectStandardOutput $Log
  Wait-Listening $Log $script:provider
}

function Stop-Provider {
  if ($script:provider -ne $null -and -not $script:provider.HasExited) {
    Stop-Process -Id $script:provider.Id -Force -ErrorAction SilentlyContinue
  }
  $script:provider = $null
}

function Get-Post([string]$Url) {
  return (curl.exe -sS -H 'Authorization: Bearer secret' $Url) -join "`n"
}

function Policy-Conf([string]$Name, [int]$PortNo, [string]$Tenant) {
  $conf = Join-Path $OutDir $Name
  Set-Content -Path $conf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$PortNo", 'token=secret',
    'dataset=items', 'access=authenticated', 'write_mode=none',
    'column=id|int64', 'column=name|text', 'column=price|text',
    'column=version|int64', 'column=tenant_id|text',
    'expose_column=id', 'expose_column=name', 'expose_column=version',
    "tenant_column=tenant_id", "tenant_value=$Tenant"
  )
  return $conf
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & py $helper $src seed

  $conf = Policy-Conf 'acme.conf' $port 'acme'
  Start-Provider $conf (Join-Path $OutDir 'acme.out')

  $manifest = Get-Post "http://127.0.0.1:$port/v1/manifest"
  Assert-True ($manifest -match '"name":"id".*"name":"name".*"name":"version"') 'manifest columns'
  Assert-True (-not ($manifest -match '"name":"tenant_id"|"name":"price"')) 'manifest hides columns'

  $snap = Get-Post "http://127.0.0.1:$port/v1/datasets/items/snapshot?page=1&limit=10"
  Assert-True ($snap -match '"columns":\["id","name","version"\]') 'snapshot columns'
  Assert-True ($snap -match '"row_count":2') 'snapshot rows'
  Assert-True ($snap -match '\[1,"alpha-acme",1\]') 'snapshot acme row'
  Assert-True (-not ($snap -match 'gamma-beta')) 'snapshot hides beta'

  $query = (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' `
    --data-binary '{"dataset":"items","columns":["id","name"],"limit":10}' `
    "http://127.0.0.1:$port/v1/query") -join "`n"
  Assert-True ($query -match '"row_count":2') 'query rows'
  Assert-True (-not ($query -match 'gamma-beta')) 'query hides beta'

  $hidden = (curl.exe -sS -o NUL -w '%{http_code}' -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' `
    --data-binary '{"dataset":"items","columns":["tenant_id"],"limit":10}' `
    "http://127.0.0.1:$port/v1/query") -join ''
  Assert-True ($hidden -eq '400') "hidden column: $hidden"

  & py $helper $src mutate
  $changes = Get-Post "http://127.0.0.1:$port/v1/datasets/items/changes?cursor=0&limit=100"
  Assert-True ($changes -match '"next_cursor":4') 'changes cursor'
  Assert-True ($changes -match '\[2,"beta-acme-v2",4\]') 'acme update'
  Assert-True ($changes -match '\[4,"delta-acme",7\]') 'acme insert'
  Assert-True ($changes -match '"op":"delete","key":\[1\]') 'acme delete'
  Assert-True (-not ($changes -match 'gamma-beta')) 'changes hide beta'
  Stop-Provider

  $port = 18832
  $conf = Policy-Conf 'beta.conf' $port 'beta'
  Start-Provider $conf (Join-Path $OutDir 'beta.out')
  $snap = Get-Post "http://127.0.0.1:$port/v1/datasets/items/snapshot?page=1&limit=10"
  Assert-True ($snap -match '"row_count":1') 'beta rows'
  Assert-True ($snap -match '\[3,"gamma-beta-v2",5\]') 'beta row'
  $changes = Get-Post "http://127.0.0.1:$port/v1/datasets/items/changes?cursor=0&limit=100"
  Assert-True ($changes -match '\[3,"gamma-beta-v2",5\]') 'beta change'
  Assert-True (-not ($changes -match 'acme')) 'beta hides acme'
  Stop-Provider

  # Writable policy dataset is refused at startup.
  $neg = Join-Path $OutDir 'neg.conf'
  Set-Content -Path $neg -Value @(
    'kind=sqlite', "sqlite=$src", 'port=18833', 'token=secret',
    'dataset=items', 'write_mode=central-first',
    'column=id|int64', 'column=name|text', 'column=price|text',
    'column=version|int64', 'column=tenant_id|text',
    'expose_column=id', 'expose_column=name', 'expose_column=version',
    'tenant_column=tenant_id', 'tenant_value=acme'
  )
  $out = (& $exe serve $neg 2>&1) -join "`n"
  Assert-True ($out -match 'policy datasets are read-only') "writable policy: $out"

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
