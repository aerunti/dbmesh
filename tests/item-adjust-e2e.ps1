param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-adjust-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$helper = Join-Path $OutDir 'scalar.py'
$provider = $null
$port = 18893

$helperPy = @'
import sqlite3
import sys

c = sqlite3.connect(sys.argv[1])
row = c.execute(sys.argv[2]).fetchone()
print(row[0] if row else "")
c.close()
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "item adjust e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'item adjust e2e failed: provider did not listen'
}

function Scalar([string]$Sql) {
  return ((& py $helper $src $Sql) -join '').Trim()
}

function Post-Op([string]$Body) {
  return (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' --data-binary $Body `
    "http://127.0.0.1:$port/v1/operations") -join "`n"
}

function Sign-Event([string]$Secret, [string]$EventId, [string]$Type,
                    [string]$Payload) {
  $canonical = "$($EventId.Length):$EventId|$($EventId.Length):$EventId|" +
    "$($Type.Length):$Type|$($Payload.Length):$Payload"
  $hmac = [Security.Cryptography.HMACSHA256]::new(
    [Text.Encoding]::UTF8.GetBytes($Secret))
  $hash = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonical))
  return (([BitConverter]::ToString($hash)) -replace '-', '').ToLower()
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  $conf = Join-Path $OutDir 'provider.conf'
  Set-Content -Path $conf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$port", 'token=secret',
    'grant_secret=grantsig', 'grant_ttl_seconds=3600')
  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput (Join-Path $OutDir 'provider.out')
  Wait-Listening (Join-Path $OutDir 'provider.out') $provider

  $manifest = (curl.exe -sS -H 'Authorization: Bearer secret' `
    "http://127.0.0.1:$port/v1/manifest") -join "`n"
  Assert-True ($manifest -match '"type":"item.adjust"') 'manifest'

  $r = Post-Op '{"operation_id":"adj-1","type":"item.adjust","payload":{"id":1,"delta":"+5.50","expected_version":1}}'
  Assert-True ($r -match '"status":"confirmed"' -and $r -match '"price":"15.50"') "adjust: $r"
  Assert-True ((Scalar 'select price from items where id = 1') -eq '15.50') 'price'
  Assert-True ((Scalar 'select version from items where id = 1') -eq '3') 'version'

  $r = Post-Op '{"operation_id":"adj-1","type":"item.adjust","payload":{"id":1,"delta":"+5.50","expected_version":1}}'
  Assert-True ($r -match '"status":"duplicate"') 'replay'

  $r = Post-Op '{"operation_id":"adj-1","type":"item.adjust","payload":{"id":1,"delta":"+1.00"}}'
  Assert-True ($r -match 'OPERATION_CONFLICT') 'conflict'

  $r = Post-Op '{"operation_id":"adj-2","type":"item.adjust","payload":{"id":1,"delta":"+1.00","expected_version":1}}'
  Assert-True ($r -match '"code":"CONFLICT"') 'stale version'

  $r = Post-Op '{"operation_id":"adj-3","type":"item.adjust","payload":{"id":2,"delta":"-100.00"}}'
  Assert-True ($r -match 'NEGATIVE_PRICE') 'negative'
  Assert-True ((Scalar 'select price from items where id = 2') -eq '20.00') 'unchanged'

  $r = Post-Op '{"operation_id":"adj-4","type":"item.adjust","payload":{"id":99,"delta":"+1.00"}}'
  Assert-True ($r -match 'NOT_FOUND') 'missing'
  $r = Post-Op '{"operation_id":"adj-5","type":"item.adjust","payload":{"id":1,"delta":"abc"}}'
  Assert-True ($r -match 'BAD_REQUEST') 'bad delta'

  $audit = (curl.exe -sS -H 'Authorization: Bearer secret' `
    "http://127.0.0.1:$port/v1/audit?limit=20") -join "`n"
  Assert-True ($audit -match '"action":"operation.adjust"' -and $audit -match '"event_id":"adj-1"') 'audit'

  $grantRaw = (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' `
    --data-binary '{"grant_id":"ag-1","device_id":"pdv","allowed_operations":["item.adjust"],"max_events":2}' `
    "http://127.0.0.1:$port/v1/offline-grants") -join "`n"
  Assert-True ($grantRaw -match '"item.adjust"') 'grant'
  $grant = $grantRaw | ConvertFrom-Json

  $payload = '{"id":2,"delta":"1.50"}'
  $sig = Sign-Event 'grantsig' 'ag-e1' 'item.adjust' $payload
  $body = @{
    offline = $true
    grant = $grant
    events = @(@{
      event_id = 'ag-e1'
      idempotency_key = 'ag-e1'
      type = 'item.adjust'
      payload = $payload
      signature = $sig
    })
  } | ConvertTo-Json -Compress -Depth 6
  $before = [int](((& $exe inbox-count $src) -join '').Trim())
  $r = ((& $exe outbox-post $port secret $body) -join "`n")
  Assert-True ($r -match '"status":"applied"') "offline: $r"
  Assert-True ([int](((& $exe inbox-count $src) -join '').Trim()) -eq ($before + 1)) 'inbox'
  Assert-True ((Scalar "select used_events from dbmesh_grants where grant_id = 'ag-1'") -eq '1') 'used'

  $sinkConf = Join-Path $OutDir 'sink.conf'
  Set-Content -Path $sinkConf -Value @(
    'kind=sqlite', "sqlite=$sink", "port=$port", 'token=secret')
  & $exe sync-config $sinkConf | Out-Null
  Assert-True (((& $exe dump $sink) | Where-Object { $_ -like '1|*' }) -eq '1|alpha|15.50|3') 'synced row'
  $lw = ((& $exe local-write $sink '{"event_id":"lw-adjust","type":"item.adjust","payload":"{\"id\":1,\"delta\":\"2.00\"}"}') -join "`n")
  Assert-True ($lw -match '"status":"applied"') "local write: $lw"
  Assert-True (((& $exe dump $sink) | Where-Object { $_ -like '1|*' }) -eq '1|alpha|17.50|4') 'local adjusted'
  Assert-True (((& $exe outbox-status $sink) -join "`n") -match 'offline_pending=1') 'outbox'
  $neg = ((& $exe local-write $sink '{"event_id":"lw-neg","type":"item.adjust","payload":"{\"id\":2,\"delta\":\"-50.00\"}"}' 2>&1) -join "`n")
  Assert-True ($neg -match 'NEGATIVE_PRICE') 'local negative'
  Assert-True (((& $exe dump $sink) | Where-Object { $_ -like '2|*' }) -eq '2|beta|20.00|2') 'local unchanged'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
