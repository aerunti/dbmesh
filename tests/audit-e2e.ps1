param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-audit-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$provider = $null
$port = 18895

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "audit e2e failed: $Message" }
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

function Offline-Body($Grant, [string]$EventId, [string]$Payload,
                      [string]$Signature) {
  $body = @{
    offline = $true
    grant = $Grant
    events = @(@{
      event_id = $EventId
      idempotency_key = $EventId
      type = 'item.create'
      payload = $Payload
      signature = $Signature
    })
  }
  return ($body | ConvertTo-Json -Compress -Depth 6)
}

function Post-Event($Grant, [string]$EventId, [string]$Payload) {
  $sig = Sign-Event 'grantsig' $EventId 'item.create' $Payload
  $body = Offline-Body $Grant $EventId $Payload $sig
  return ((& $exe outbox-post $port secret $body) -join "`n")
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
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path (Join-Path $OutDir 'provider.out')) -and
        ((Get-Content (Join-Path $OutDir 'provider.out') -Raw) -match 'listening')) { break }
    Start-Sleep -Milliseconds 100
  }

  $grantRaw = (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' `
    --data-binary '{"grant_id":"g1","device_id":"pdv","allowed_operations":["item.create"],"max_events":10,"max_value":"100.00"}' `
    "http://127.0.0.1:$port/v1/offline-grants") -join "`n"
  $grant = $grantRaw | ConvertFrom-Json

  $audit = (curl.exe -sS -H 'Authorization: Bearer secret' `
    "http://127.0.0.1:$port/v1/audit?limit=10") -join "`n"
  Assert-True ($audit -match '"action":"grant.issued"') 'grant.issued'
  Assert-True ($audit -match '"grant_id":"g1"') 'issuance grant'
  Assert-True ($audit -match '"device_id":"pdv"') 'issuance device'
  $code = (curl.exe -sS -o NUL -w '%{http_code}' "http://127.0.0.1:$port/v1/audit") -join ''
  Assert-True ($code -eq '401') 'audit auth'
  $log = Get-Content (Join-Path $OutDir 'provider.out') -Raw
  Assert-True ($log -match '"kind":"audit","action":"grant.issued"') 'audit log line'

  $r = Post-Event $grant 'ev-1' '{"id":1,"price":"10.00"}'
  Assert-True ($r -match '"status":"applied"') "ev-1: $r"
  $r = Post-Event $grant 'ev-2' '{"id":2,"price":"150.00"}'
  Assert-True ($r -match 'GRANT_VALUE_EXCEEDED') "ev-2: $r"

  $audit = (curl.exe -sS -H 'Authorization: Bearer secret' `
    "http://127.0.0.1:$port/v1/audit?limit=10") -join "`n"
  Assert-True ($audit -match '"action":"grant.used"' -and $audit -match '"event_id":"ev-1"') 'grant.used'
  Assert-True ($audit -match '"action":"grant.rejected"' -and $audit -match '"event_id":"ev-2"') 'grant.rejected'

  $start = ((& $exe offline-start $sink g1) -join "`n")
  Assert-True ($start -match '"action":"offline.start"' -and $start -match '"kind":"audit"') 'offline start'
  $status = ((& $exe audit-status $sink) -join "`n")
  Assert-True ($status -match '"active":\["g1"\]') 'active grant'
  Assert-True ($status -match '"offline.start":1') 'start count'
  Assert-True ($status -match '"entries":1') 'entries 1'

  $end = ((& $exe offline-end $sink g1) -join "`n")
  Assert-True ($end -match '"action":"offline.end"' -and $end -match '"kind":"audit"') 'offline end'
  $status = ((& $exe audit-status $sink) -join "`n")
  Assert-True ($status -match '"active":\[\]') 'closed grant'
  Assert-True ($status -match '"offline.end":1') 'end count'
  Assert-True ($status -match '"entries":2') 'entries 2'

  $show = ((& $exe audit $sink 10) -join "`n")
  Assert-True ($show -match '"action":"offline.start"' -and $show -match '"action":"offline.end"') 'audit show'
  Assert-True ($show -match '"grant_id":"g1"') 'audit show grant'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
