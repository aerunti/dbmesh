param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-gwrite-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$pconf = Join-Path $OutDir 'provider.conf'
$pout = Join-Path $OutDir 'provider.out'
$helper = Join-Path $OutDir 'catalog.py'
$port = '18796'
$provider = $null

$helperPy = @'
import sqlite3
import sys

path, mode, arg = sys.argv[1], sys.argv[2], (sys.argv[3] if len(sys.argv) > 3 else "")
c = sqlite3.connect(path)
if mode == "seed":
    c.execute("create table catalog (id integer primary key, sku text, name text, price text, version integer)")
    c.execute("insert into catalog values (1, 'A-1', 'alpha', '10.00', 1)")
    c.execute("insert into catalog values (2, 'B-2', 'beta', '20.00', 2)")
    c.commit()
else:
    print(c.execute(arg).fetchone()[0])
c.close()
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "generic write e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'generic write e2e failed: provider did not listen'
}

function Scalar([string]$Sql) {
  return ((& py $helper $src scalar $Sql) -join '').Trim()
}

function Sign-Event([string]$Secret, [string]$EventId, [string]$Type,
                    [string]$Payload) {
  $canonical = "$($EventId.Length):$EventId|$($EventId.Length):$EventId|" +
    "$($Type.Length):$Type|$($Payload.Length):$Payload"
  $hmac = [System.Security.Cryptography.HMACSHA256]::new(
    [Text.Encoding]::UTF8.GetBytes($Secret))
  $hash = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonical))
  return (([BitConverter]::ToString($hash)) -replace '-', '').ToLower()
}

function Offline-Body([string]$GrantJson, [string]$EventId, [string]$Type,
                      [string]$Payload, [string]$Signature) {
  $obj = @{
    offline = $true
    grant = ($GrantJson | ConvertFrom-Json)
    events = @(@{
      event_id = $EventId
      idempotency_key = $EventId
      type = $Type
      payload = $Payload
      signature = $Signature
    })
  }
  return ($obj | ConvertTo-Json -Compress -Depth 6)
}

function Get-Post([string]$Url) {
  return (curl.exe -sS -H 'Authorization: Bearer secret' $Url) -join "`n"
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & py $helper $src seed

  Set-Content -Path $pconf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$port", 'token=secret',
    'dataset=catalog', 'table=catalog', 'role=production',
    'write_mode=central-first', 'grant_secret=grantsig',
    'grant_ttl_seconds=3600',
    'column=id|int64', 'column=sku|text', 'column=name|text',
    'column=price|text', 'column=version|int64'
  )
  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $pconf) `
    -PassThru -RedirectStandardOutput $pout
  Wait-Listening $pout $provider

  $manifest = Get-Post "http://127.0.0.1:$port/v1/manifest"
  Assert-True ($manifest -match '"write_mode":"central-first"') 'manifest write mode'
  Assert-True ($manifest -match '"type":"catalog.create"') 'manifest operation'

  $opCreate = '{"operation_id":"c-create","type":"catalog.create","payload":{"id":3,"sku":"C-3","name":"gamma","price":"30.00"}}'
  $r = (& $exe operate $port secret $opCreate) -join "`n"
  Assert-True ($r -match '"status":"confirmed"') "create: $r"
  Assert-True ($r -match '"version":3') "create version: $r"
  Assert-True ((Scalar 'select name from catalog where id = 3') -eq 'gamma') 'row created'

  $r = (& $exe operate $port secret $opCreate) -join "`n"
  Assert-True ($r -match '"status":"duplicate"') 'duplicate operation'

  $conflict = '{"operation_id":"c-create","type":"catalog.update","payload":{"id":3,"sku":"C-3","name":"other","price":"30.00"}}'
  $r = (& $exe operate $port secret $conflict) -join "`n"
  Assert-True ($r -match '^409 ' -and $r -match 'OPERATION_CONFLICT') "conflict: $r"

  $opUpdate = '{"operation_id":"c-update","type":"catalog.update","payload":{"id":2,"sku":"B-2","name":"beta","price":"22.00","expected_version":2}}'
  $r = (& $exe operate $port secret $opUpdate) -join "`n"
  Assert-True ($r -match '"status":"confirmed"') "update: $r"
  Assert-True ($r -match '"version":4') "update version: $r"
  Assert-True ((Scalar 'select price from catalog where id = 2') -eq '22.00') 'row updated'

  $stale = '{"operation_id":"c-stale","type":"catalog.update","payload":{"id":2,"sku":"B-2","name":"beta","price":"99.00","expected_version":99}}'
  $r = (& $exe operate $port secret $stale) -join "`n"
  Assert-True ($r -match '^409 ' -and $r -match 'CONFLICT') 'stale version'

  $r = (& $exe operate $port secret '{"operation_id":"c-delete","type":"catalog.delete","payload":{"id":1}}') -join "`n"
  Assert-True ($r -match '"status":"confirmed"') "delete: $r"
  Assert-True ((Scalar 'select count(*) from catalog where id = 1') -eq '0') 'row deleted'

  $changes = Get-Post "http://127.0.0.1:$port/v1/datasets/catalog/changes?cursor=0&limit=100"
  Assert-True ($changes -match '\[3,"C-3","gamma","30\.00",3\]') 'cdc insert'
  Assert-True ($changes -match '\[2,"B-2","beta","22\.00",4\]') 'cdc update'
  Assert-True ($changes -match '"op":"delete","key":\[1\]') 'cdc delete'

  $grant = (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' `
    --data-binary '{"grant_id":"g-cat","device_id":"pdv","allowed_operations":["catalog.create"],"max_events":5}' `
    "http://127.0.0.1:$port/v1/offline-grants") -join "`n"
  Assert-True ($grant -match '"grant_id":"g-cat"') "grant: $grant"

  $payload = '{"id":99,"sku":"X-9","name":"x","price":"1.00"}'
  $sig = Sign-Event 'grantsig' 'e-cat-1' 'catalog.create' $payload
  $body = Offline-Body $grant 'e-cat-1' 'catalog.create' $payload $sig
  $r = (& $exe outbox-post $port secret $body) -join "`n"
  Assert-True ($r -match '"status":"applied"') "offline apply: $r"
  Assert-True ((Scalar 'select count(*) from dbmesh_inbox') -eq '1') 'inbox 1'

  $r = (& $exe outbox-post $port secret $body) -join "`n"
  Assert-True ($r -match '"status":"duplicate"') 'offline duplicate'

  $badSig = Sign-Event 'grantsig' 'e-cat-2' 'catalog.update' $payload
  $badBody = Offline-Body $grant 'e-cat-2' 'catalog.update' $payload $badSig
  $r = (& $exe outbox-post $port secret $badBody) -join "`n"
  Assert-True ($r -match 'OFFLINE_NOT_AUTHORIZED') 'operation not in grant'
  Assert-True ((Scalar 'select count(*) from dbmesh_inbox') -eq '1') 'rejected not stored'

  $grant1 = (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' `
    --data-binary '{"grant_id":"g-one","device_id":"pdv","allowed_operations":["catalog.create"],"max_events":1}' `
    "http://127.0.0.1:$port/v1/offline-grants") -join "`n"
  foreach ($id in @('o-one', 'o-two')) {
    $sig = Sign-Event 'grantsig' $id 'catalog.create' $payload
    $body = Offline-Body $grant1 $id 'catalog.create' $payload $sig
    $r = (& $exe outbox-post $port secret $body) -join "`n"
    if ($id -eq 'o-one') {
      Assert-True ($r -match '"status":"applied"') "limit first: $r"
    } else {
      Assert-True ($r -match 'OFFLINE_LIMIT_EXCEEDED') "limit second: $r"
    }
  }

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
