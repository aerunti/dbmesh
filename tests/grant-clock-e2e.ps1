param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc-epoch.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-clock-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$conf = Join-Path $OutDir 'provider.conf'
$out1 = Join-Path $OutDir 'provider1.out'
$out2 = Join-Path $OutDir 'provider2.out'
$p1 = $null
$p2 = $null
$port1 = '18740'
$port2 = '18741'

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "grant clock e2e failed: $Message" }
}

function Get-EventSignature([string]$Secret, [string]$EventId,
                            [string]$Idem, [string]$Type, [string]$Payload) {
  $canonical = "$($EventId.Length):$EventId|$($Idem.Length):$Idem|$($Type.Length):$Type|$($Payload.Length):$Payload"
  $hmac = [System.Security.Cryptography.HMACSHA256]::new(
    [Text.Encoding]::UTF8.GetBytes($Secret))
  try {
    $bytes = $hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($canonical))
  } finally {
    $hmac.Dispose()
  }
  return (-join ($bytes | ForEach-Object { $_.ToString('x2') }))
}

function Write-Provider([string]$Port) {
  Set-Content -Path $conf -Value @(
    'kind=sqlite',
    "sqlite=$src",
    "port=$Port",
    'token=secret',
    'grant_secret=clock-secret',
    'grant_ttl_seconds=2',
    'require_event_signature=1'
  )
}

function Start-Provider([string]$Log) {
  $proc = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput $Log
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return $proc }
    if ($proc.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'provider did not listen'
}

function OfflineBody([string]$GrantJson, [string]$EventId,
                     [string]$Type, [string]$Payload) {
  $sig = Get-EventSignature 'clock-secret' $EventId $EventId $Type $Payload
  return '{"offline":true,"grant":' + $GrantJson + ',"events":[{"event_id":"' +
    $EventId + '","idempotency_key":"' + $EventId + '","type":"' + $Type +
    '","payload":"' + $Payload + '","signature":"' + $sig + '"}]}'
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  Write-Provider $port1
  $p1 = Start-Provider $out1

  $grantExp = (& $exe grant-issue $port1 secret og-exp) -join "`n"
  Assert-True ($grantExp -match '^200 ') 'short grant issue'
  $expBody = $grantExp -replace '^200\s+', ''
  $expObj = $expBody | ConvertFrom-Json
  Assert-True ([int64]$expObj.valid_from_ms -gt 1600000000000) 'valid_from is epoch milliseconds'

  Stop-Process -Id $p1.Id -Force
  $p1 = $null
  Start-Sleep -Seconds 3
  Write-Provider $port2
  $p2 = Start-Provider $out2

  $expired = (& $exe outbox-post $port2 secret (OfflineBody $expBody 'exp-1' 'item.create' 'x')) -join "`n"
  Assert-True ($expired -match '"status":"rejected"') 'expired grant rejected after restart'
  Assert-True ($expired -match 'GRANT_EXPIRED') 'expired grant error code'
  $inbox = (& $exe inbox-count $src) -join "`n"
  Assert-True ($inbox.Trim() -eq '0') 'expired event was not stored'

  $grantOk = (& $exe grant-issue $port2 secret og-ok) -join "`n"
  $okBody = $grantOk -replace '^200\s+', ''
  $ok = (& $exe outbox-post $port2 secret (OfflineBody $okBody 'ok-1' 'item.create' 'x')) -join "`n"
  Assert-True ($ok -match '"status":"applied"') 'valid grant accepted after restart'
  $inbox = (& $exe inbox-count $src) -join "`n"
  Assert-True ($inbox.Trim() -eq '1') 'valid event stored'

  Write-Output 'ok'
} finally {
  if ($p1 -ne $null -and -not $p1.HasExited) {
    Stop-Process -Id $p1.Id -Force -ErrorAction SilentlyContinue
  }
  if ($p2 -ne $null -and -not $p2.HasExited) {
    Stop-Process -Id $p2.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
