param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-daemon-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$pconf = Join-Path $OutDir 'provider.conf'
$sconf = Join-Path $OutDir 'sink.conf'
$dconf = Join-Path $OutDir 'daemon.conf'
$pout = Join-Path $OutDir 'provider.out'
$dout = Join-Path $OutDir 'daemon.out'
$provider = $null
$daemon = $null

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "daemon e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'daemon e2e failed: provider did not listen'
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  Set-Content -Path $pconf -Value @(
    'kind=sqlite', "sqlite=$src", 'port=18780', 'token=secret'
  )
  Set-Content -Path $sconf -Value @(
    'kind=sqlite', "sqlite=$sink", 'port=18780', 'token=secret',
    'sync_interval_ms=400', 'sync_max_cycles=6'
  )
  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $pconf) `
    -PassThru -RedirectStandardOutput $pout
  Wait-Listening $pout $provider

  $daemon = Start-Process -FilePath $exe -ArgumentList @('sync-daemon', $sconf) `
    -PassThru -RedirectStandardOutput $dout
  Start-Sleep -Milliseconds 700
  & $exe mutate $src
  if (-not $daemon.WaitForExit(15000)) { throw 'daemon e2e failed: daemon did not stop' }
  $daemon = $null

  $log = Get-Content $dout -Raw
  Assert-True (($log -split "`n" | Where-Object { $_ -match 'daemon cycle \d+ ok' }).Count -ge 3) 'multiple cycles'
  Assert-True ($log -match 'daemon stopped after 6 cycles') 'stop message'

  $dump = (& $exe dump-config $sconf) -join "`n"
  Assert-True ($dump -match '2\|beta-v2\|22\.00\|3') 'incremental update applied'
  Assert-True ($dump -match '3\|gamma\|30\.00\|4') 'incremental insert applied'
  Assert-True (-not ($dump -match '(?m)^1\|')) 'delete applied'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ($daemon -ne $null -and -not $daemon.HasExited) {
    Stop-Process -Id $daemon.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
