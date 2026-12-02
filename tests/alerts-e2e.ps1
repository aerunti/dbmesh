param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-alerts-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$sconf = Join-Path $OutDir 'sink.conf'
$helper = Join-Path $OutDir 'alerts.py'
$provider = $null

$helperPy = @'
import sqlite3
import sys

path, mode = sys.argv[1], sys.argv[2]
c = sqlite3.connect(path)
if mode == "provider-on":
    c.execute("create table if not exists dbmesh_outbox (event_id text primary key, status text)")
    c.execute("insert into dbmesh_outbox values ('p1', 'pending')")
    c.execute("insert into dbmesh_outbox values ('p2', 'pending')")
    c.execute("insert into dbmesh_outbox values ('r1', 'needs_review')")
elif mode == "provider-off":
    c.execute("delete from dbmesh_outbox")
elif mode == "dead-off":
    c.execute("delete from dbmesh_outbox where status = 'dead'")
else:
    c.execute("update dbmesh_outbox set status = 'acked' where status = 'needs_review'")
c.commit()
c.close()
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "alerts e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'alerts e2e failed: provider did not listen'
}

function Start-Provider([int]$Port, [string[]]$Extra) {
  $conf = Join-Path $OutDir ("provider-$Port.conf")
  Set-Content -Path $conf -Value (@(
    'kind=sqlite', "sqlite=$src", "port=$Port", 'token=secret',
    'alert_outbox_pending=1', 'alert_outbox_dead=1',
    'alert_outbox_needs_review=1') + $Extra)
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

function Alerts {
  $raw = (& $exe status $sconf) -join "`n"
  $docs = @($raw -split "`n" | Where-Object { $_.StartsWith('{') } |
    ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.PSObject.Properties.Name -contains 'alerts' })
  return @($docs[-1].alerts | ForEach-Object { $_.name })
}

function Write-Sink-Conf([int]$Port) {
  Set-Content -Path $sconf -Value @(
    'kind=sqlite', "sqlite=$sink", "port=$Port", 'token=secret',
    'alert_outbox_pending=1', 'alert_outbox_dead=1',
    'alert_outbox_needs_review=1', 'alert_lag=1',
    'alert_feed_expiry_seconds=1')
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  Start-Provider 18871 @()
  Write-Sink-Conf 18871

  $names = Alerts
  Assert-True ($names -contains 'feed_expiry') 'pre feed_expiry'
  Assert-True ($names -contains 'lag') 'pre lag'
  $pre = (& $exe status $sconf) -join "`n"
  Assert-True ($pre -match '"kind":"alert"' -and $pre -match '"alert":"feed_expiry"') 'alert log'

  & $exe sync-config $sconf | Out-Null
  Assert-True ((Alerts).Count -eq 0) 'post-sync clear'

  & $exe outbox-add $sink a1 | Out-Null
  & $exe outbox-add $sink a2 | Out-Null
  Assert-True ((Alerts) -contains 'outbox_pending') 'pending alert'
  & $exe outbox-flush 18871 $sink secret | Out-Null
  Assert-True (-not ((Alerts) -contains 'outbox_pending')) 'pending cleared'

  & $exe outbox-add-ttl $sink d1 1200 | Out-Null
  Start-Sleep -Milliseconds 1600
  Assert-True ((Alerts) -contains 'outbox_dead') 'dead alert'
  & py $helper $sink dead-off
  Assert-True (-not ((Alerts) -contains 'outbox_dead')) 'dead cleared'

  & py $helper $src provider-on
  $metrics = (curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18871/v1/metrics') -join "`n"
  Assert-True ($metrics -match '"name":"outbox_pending","value":2,"threshold":1') 'provider pending alert'
  Assert-True ($metrics -match '"name":"outbox_needs_review","value":1,"threshold":1') 'provider review alert'
  & py $helper $src provider-off
  $metrics = (curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18871/v1/metrics') -join "`n"
  Assert-True ($metrics -match '"alerts":\[\]') 'provider alerts cleared'
  Stop-Provider

  Start-Provider 18872 @('grant_secret=manifest-secret', 'require_event_signature=1')
  Write-Sink-Conf 18872
  & $exe outbox-add $sink r2 | Out-Null
  & $exe outbox-flush 18872 $sink secret | Out-Null
  Assert-True ((Alerts) -contains 'outbox_needs_review') 'needs_review alert'
  & py $helper $sink review-off
  Assert-True (-not ((Alerts) -contains 'outbox_needs_review')) 'needs_review cleared'
  Stop-Provider

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
