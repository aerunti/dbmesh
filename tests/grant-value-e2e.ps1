param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-gvalue-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$helper = Join-Path $OutDir 'query.py'
$provider = $null
$port = 18891

$helperPy = @'
import sqlite3
import sys

c = sqlite3.connect(sys.argv[1])
print(c.execute(sys.argv[2]).fetchone()[0])
c.close()
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "grant value e2e failed: $Message" }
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

function Offline-Body($Grant, [string]$EventId, [string]$Type,
                      [string]$Payload, [string]$Signature) {
  $body = @{
    offline = $true
    grant = $Grant
    events = @(@{
      event_id = $EventId
      idempotency_key = $EventId
      type = $Type
      payload = $Payload
      signature = $Signature
    })
  }
  return ($body | ConvertTo-Json -Compress -Depth 6)
}

function Post-Event($Grant, [string]$EventId, [string]$Payload) {
  $sig = Sign-Event 'grantsig' $EventId 'item.create' $Payload
  $body = Offline-Body $Grant $EventId 'item.create' $Payload $sig
  return ((& $exe outbox-post $port secret $body) -join "`n")
}

function Inbox {
  return [int](((& $exe inbox-count $src) -join '').Trim())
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
    'grant_secret=grantsig', 'grant_ttl_seconds=3600',
    'grant_max_value=200.00', 'grant_max_total_value=300.00')
  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput (Join-Path $OutDir 'provider.out')
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path (Join-Path $OutDir 'provider.out')) -and
        ((Get-Content (Join-Path $OutDir 'provider.out') -Raw) -match 'listening')) { break }
    Start-Sleep -Milliseconds 100
  }

  $grantRaw = (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' `
    --data-binary '{"grant_id":"gv1","device_id":"pdv","allowed_operations":["item.create"],"max_events":10,"max_value":"100.00","max_total_value":"150.00"}' `
    "http://127.0.0.1:$port/v1/offline-grants") -join "`n"
  Assert-True ($grantRaw -match '"max_value":"100.00"') 'grant max_value'
  Assert-True ($grantRaw -match '"max_total_value":"150.00"') 'grant max_total_value'
  $grant = $grantRaw | ConvertFrom-Json

  $r = Post-Event $grant 'gv-e1' '{"id":1,"price":"50.00"}'
  Assert-True ($r -match '"status":"applied"') "e1: $r"
  Assert-True ((Inbox) -eq 1) 'inbox 1'

  $r = Post-Event $grant 'gv-e2' '{"id":2,"price":"120.00"}'
  Assert-True ($r -match 'GRANT_VALUE_EXCEEDED') "e2: $r"
  Assert-True ((Inbox) -eq 1) 'per-event rejected'

  $r = Post-Event $grant 'gv-e4' '{"id":4,"price":"90.00"}'
  Assert-True ($r -match '"status":"applied"') "e4: $r"
  Assert-True ((Inbox) -eq 2) 'inbox 2'

  $r = Post-Event $grant 'gv-e5' '{"id":5,"price":"20.00"}'
  Assert-True ($r -match 'GRANT_TOTAL_VALUE_EXCEEDED') "e5: $r"
  Assert-True ((Inbox) -eq 2) 'total rejected'

  $r = Post-Event $grant 'gv-e6' '{"id":6,"name":"no-price"}'
  Assert-True ($r -match 'GRANT_VALUE_REQUIRED') "e6: $r"
  $r = Post-Event $grant 'gv-e7' '{"id":7,"price":"abc"}'
  Assert-True ($r -match 'GRANT_VALUE_REQUIRED') "e7: $r"
  Assert-True ((Inbox) -eq 2) 'invalid values rejected'

  $used = ((& py $helper $src "select used_value from dbmesh_grants where grant_id = 'gv1'") -join '').Trim()
  Assert-True ($used -eq '14000') "used_value: $used"

  $cappedRaw = (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' `
    --data-binary '{"grant_id":"gv3","device_id":"pdv","allowed_operations":["item.create"],"max_events":10,"max_value":"500.00","max_total_value":"600.00"}' `
    "http://127.0.0.1:$port/v1/offline-grants") -join "`n"
  Assert-True ($cappedRaw -match '"max_value":"200.00"') 'cap max_value'
  Assert-True ($cappedRaw -match '"max_total_value":"300.00"') 'cap max_total_value'

  $tampered = $grantRaw | ConvertFrom-Json
  $tampered.max_value = '999.00'
  $body = Offline-Body $tampered 'gv-e9' 'item.create' '{"id":9,"price":"1.00"}' `
    (Sign-Event 'grantsig' 'gv-e9' 'item.create' '{"id":9,"price":"1.00"}')
  $r = ((& $exe outbox-post $port secret $body) -join "`n")
  Assert-True ($r -match '^403 ' -and $r -match 'GRANT_SIGNATURE_INVALID') "tampered: $r"
  Assert-True ((Inbox) -eq 2) 'tampered not stored'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
