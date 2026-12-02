param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-offline-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$provider = $null

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "offline status e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'offline status e2e failed: provider did not listen'
}

function Start-Provider([int]$Port, [string[]]$Extra) {
  $conf = Join-Path $OutDir ("provider-$Port.conf")
  Set-Content -Path $conf -Value (@(
    'kind=sqlite', "sqlite=$src", "port=$Port", 'token=secret') + $Extra)
  $log = Join-Path $OutDir ("provider-$Port.out")
  $script:provider = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput $log
  Wait-Listening $log $script:provider
}

function Stop-Provider {
  if ($script:provider -ne $null -and -not $script:provider.HasExited) {
    Stop-Process -Id $script:provider.Id -Force -ErrorAction SilentlyContinue
  }
  $script:provider = $null
}

function Status([string]$Sink) {
  return ((& $exe outbox-status $Sink) -join "`n")
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src

  Start-Provider 18861 @()
  $s1 = Join-Path $OutDir 'sink1.db'
  & $exe outbox-add $s1 e1 | Out-Null
  Assert-True ((Status $s1) -match 'offline_pending=1') 'offline_pending'
  Assert-True ((Status $s1) -match 'syncing=0 confirmed=0 rejected=0 expired=0') 'initial states'

  $claimed = (& $exe outbox-claim $s1 200) -join ''
  Assert-True ($claimed.Trim() -eq '1') "claim: $claimed"
  Assert-True ((Status $s1) -match 'syncing=1') 'syncing'

  Start-Sleep -Milliseconds 400
  $flush = (& $exe outbox-flush 18861 $s1 secret) -join "`n"
  Assert-True ($flush -match 'outbox flush ok') "flush: $flush"
  Assert-True ((Status $s1) -match 'confirmed=1') 'confirmed'
  Assert-True ((Status $s1) -match 'offline_pending=0 syncing=0') 'pending cleared'
  Assert-True ((Status $s1) -match 'rejected=0') 'no rejection'
  Assert-True ((Status $s1) -match 'expired=0') 'no expiry'

  & $exe outbox-add-ttl $s1 e2 600000 | Out-Null
  Assert-True ((Status $s1) -match 'offline_pending=1') 'future ttl pending'
  Assert-True ((Status $s1) -match 'confirmed=1') 'confirmed retained'
  Stop-Provider

  # Rejected: the provider requires signatures and the event has none.
  Start-Provider 18862 @('grant_secret=manifest-secret', 'require_event_signature=1')
  $s2 = Join-Path $OutDir 'sink2.db'
  & $exe outbox-add $s2 r1 | Out-Null
  & $exe outbox-flush 18862 $s2 secret | Out-Null
  Assert-True ((Status $s2) -match 'needs_review=1') 'needs_review'
  Assert-True ((Status $s2) -match 'rejected=0') 'needs_review not rejected'
  Assert-True ((Status $s2) -match 'confirmed=0') 'needs_review not confirmed'
  Assert-True ((Status $s2) -match 'expired=0') 'needs_review not expired'
  $s2conf = Join-Path $OutDir 'sink2.conf'
  Set-Content -Path $s2conf -Value @(
    'kind=sqlite', "sqlite=$s2", 'port=18862', 'token=secret')
  $s2status = ((& $exe status $s2conf) -join "`n") | ConvertFrom-Json
  Assert-True ($s2status.outbox.needs_review -eq 1) 'consumer status needs_review'
  $show = ((& $exe outbox-show $s2) -join "`n")
  Assert-True ($show -match 'r1\|needs_review\|') 'record preserved'
  $compact = ((& $exe compact $s2conf) -join "`n")
  Assert-True ($compact -match 'compacted 0 acked outbox rows') 'compact keeps review'
  Assert-True ((Status $s2) -match 'needs_review=1') 'needs_review retained'
  Stop-Provider

  # Expired: a short offline deadline is turned into the expired state.
  Start-Provider 18863 @()
  $s3 = Join-Path $OutDir 'sink3.db'
  $inboxBefore = ((& $exe inbox-count $src) -join '').Trim()
  & $exe outbox-add-ttl $s3 x1 1200 | Out-Null
  Assert-True ((Status $s3) -match 'offline_pending=1') 'expiring pending'
  Start-Sleep -Milliseconds 1500
  Assert-True ((Status $s3) -match 'expired=1') 'expired'
  Assert-True ((Status $s3) -match 'offline_pending=0 syncing=0') 'expired cleared'
  $flush = (& $exe outbox-flush 18863 $s3 secret) -join "`n"
  Assert-True ($flush -match 'outbox empty') "expired flush: $flush"
  $inboxAfter = ((& $exe inbox-count $src) -join '').Trim()
  Assert-True ($inboxBefore -eq $inboxAfter) 'expired event not sent'
  Stop-Provider

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
