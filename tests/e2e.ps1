param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-e2e-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$providerOut = Join-Path $OutDir 'provider.out'
$providerErr = Join-Path $OutDir 'provider.err'
$providerConf = Join-Path $OutDir 'provider.conf'
$port = '18585'
$provider = $null

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "dbmesh e2e failed: $Message" }
}

function Get-EventSignature([string]$Secret, [string]$EventId,
                            [string]$Idem, [string]$Type,
                            [string]$Payload) {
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

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  Assert-True ($LASTEXITCODE -eq 0 -and (Test-Path $src)) 'seed source'
  Set-Content -Path $providerConf -Value @(
    'kind=sqlite',
    "sqlite=$src",
    "port=$port",
    'token=secret',
    'grant_secret=test-grant-secret'
  )

  $provider = Start-Process -FilePath $exe `
    -ArgumentList @('serve', $providerConf) `
    -PassThru -RedirectStandardOutput $providerOut -RedirectStandardError $providerErr
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $providerOut) -and ((Get-Content $providerOut -Raw) -match 'listening')) { break }
    if ($provider.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  Assert-True (-not $provider.HasExited) 'provider did not stay running'

  & $exe sync $port $sink secret
  Assert-True ($LASTEXITCODE -eq 0) 'first sync'
  $dump1 = (& $exe dump $sink) -join "`n"
  Assert-True ($dump1 -match '1\|alpha\|10\.00\|1') 'initial row 1'
  Assert-True ($dump1 -match '2\|beta\|20\.00\|2') 'initial row 2'

  & $exe mutate $src
  Assert-True ($LASTEXITCODE -eq 0) 'mutate source'
  & $exe sync $port $sink secret
  Assert-True ($LASTEXITCODE -eq 0) 'second sync'
  $dump2 = (& $exe dump $sink) -join "`n"
  Assert-True ($dump2 -match '2\|beta-v2\|22\.00\|3') 'updated row 2'
  Assert-True ($dump2 -match '3\|gamma\|30\.00\|4') 'inserted row 3'
  Assert-True ($dump2 -notmatch '(^|\n)1\|') 'deleted row 1'

  $post = (& $exe post $port secret abc) -join "`n"
  Assert-True ($post -match '^200 ') 'authenticated POST'
  $bad = (& $exe post $port wrong abc) -join "`n"
  Assert-True ($bad -match '^401 ') 'unauthorized POST'

  & $exe outbox-add $sink local-event-1 | Out-Null
  $pending = (& $exe outbox-pending $sink) -join "`n"
  Assert-True ($pending.Trim() -eq '1') 'outbox pending'
  & $exe outbox-flush $port $sink secret | Out-Null
  $pending = (& $exe outbox-pending $sink) -join "`n"
  Assert-True ($pending.Trim() -eq '0') 'outbox drained'
  $inbox = (& $exe inbox-count $src) -join "`n"
  Assert-True ($inbox.Trim() -eq '1') 'central inbox applied'

  $opBody = '{"operation_id":"op-1","type":"item.create","payload":{"id":9,"name":"omega","price":"90.00"}}'
  $op = (& $exe operate $port secret $opBody) -join "`n"
  Assert-True ($op -match '^200 ' -and $op -match '"status":"confirmed"') 'central-first operation'
  $opDuplicate = (& $exe operate $port secret $opBody) -join "`n"
  Assert-True ($opDuplicate -match '"status":"duplicate"') 'idempotent operation'
  $conflictBody = '{"operation_id":"op-1","type":"item.delete","payload":{"id":9}}'
  $opConflict = (& $exe operate $port secret $conflictBody) -join "`n"
  Assert-True ($opConflict -match '^409 ') 'operation payload conflict'

  & $exe sync $port $sink secret | Out-Null
  $dumpOp = (& $exe dump $sink) -join "`n"
  Assert-True ($dumpOp -match '9\|omega\|90\.00\|6') 'operation replicated'

  $grant = (& $exe grant-issue $port secret og-1) -join "`n"
  Assert-True ($grant -match '^200 ' -and $grant -match '"signature":"[0-9a-f]+"') 'offline grant issued'
  $grantBody = $grant -replace '^200\s+', ''
  $offSig = Get-EventSignature 'test-grant-secret' 'off-1' 'off-1' 'item.create' 'x'
  $offlineBody = '{"offline":true,"grant":' + $grantBody + ',"events":[{"event_id":"off-1","idempotency_key":"off-1","type":"item.create","payload":"x","signature":"' + $offSig + '"}]}'
  $offline = (& $exe outbox-post $port secret $offlineBody) -join "`n"
  Assert-True ($offline -match '^200 ' -and $offline -match '"status":"applied"') 'authorized offline batch'
  $tamperedBody = '{"offline":true,"grant":' + $grantBody + ',"events":[{"event_id":"off-2","idempotency_key":"off-2","type":"item.create","payload":"x","signature":"deadbeef"}]}'
  $tampered = (& $exe outbox-post $port secret $tamperedBody) -join "`n"
  Assert-True ($tampered -match '"status":"rejected"' -and $tampered -match 'EVENT_SIGNATURE_INVALID') 'tampered event rejected'
  $missingBody = '{"offline":true,"grant":' + $grantBody + ',"events":[{"event_id":"off-3","idempotency_key":"off-3","type":"item.create","payload":"x"}]}'
  $missing = (& $exe outbox-post $port secret $missingBody) -join "`n"
  Assert-True ($missing -match 'EVENT_SIGNATURE_REQUIRED') 'missing event signature rejected'
  $inboxAfter = (& $exe inbox-count $src) -join "`n"
  Assert-True ($inboxAfter.Trim() -eq '2') 'tampered events were not stored'
  $badGrant = $grantBody.Replace('"grant_id":"og-1"', '"grant_id":"og-missing"')
  $badBody = '{"offline":true,"grant":' + $badGrant + ',"events":[{"event_id":"off-2","idempotency_key":"off-2","type":"item.create","payload":"x"}]}'
  $badOffline = (& $exe outbox-post $port secret $badBody) -join "`n"
  Assert-True ($badOffline -match '^403 ' -and $badOffline -match 'GRANT_SIGNATURE_INVALID') 'tampered grant rejected'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
