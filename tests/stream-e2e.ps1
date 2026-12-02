param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-stream-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$smallSink = Join-Path $OutDir 'small-sink.db'
$provider = Join-Path $OutDir 'provider.conf'
$sinkConf = Join-Path $OutDir 'sink.conf'
$smallProvider = Join-Path $OutDir 'small-provider.conf'
$smallSinkConf = Join-Path $OutDir 'small-sink.conf'
$providerOut = Join-Path $OutDir 'provider.out'
$smallOut = Join-Path $OutDir 'small.out'
$port = '18640'
$smallPort = '18641'
$p1 = $null
$p2 = $null

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "dbmesh stream e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw "dbmesh stream e2e failed: provider did not listen"
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed-large $src
  Assert-True ($LASTEXITCODE -eq 0 -and (Test-Path $src)) 'seed-large'

  Set-Content -Path $provider -Value @(
    'kind=sqlite',
    "sqlite=$src",
    "port=$port",
    'token=secret',
    'page_max_bytes=16777216'
  )
  Set-Content -Path $sinkConf -Value @(
    'kind=sqlite',
    "sqlite=$sink",
    "port=$port",
    'token=secret',
    'response_max_bytes=33554432'
  )
  $p1 = Start-Process -FilePath $exe `
    -ArgumentList @('serve', $provider) `
    -PassThru -RedirectStandardOutput $providerOut
  Wait-Listening $providerOut $p1

  & $exe sync-config $sinkConf | Out-Null
  Assert-True ($LASTEXITCODE -eq 0) 'large sync'
  $count = (& $exe count $sink) -join "`n"
  Assert-True ($count.Trim() -eq '100|12000000') "large count: $count"

  Set-Content -Path $smallProvider -Value @(
    'kind=sqlite',
    "sqlite=$src",
    "port=$smallPort",
    'token=secret',
    'page_max_bytes=1048576'
  )
  Set-Content -Path $smallSinkConf -Value @(
    'kind=sqlite',
    "sqlite=$smallSink",
    "port=$smallPort",
    'token=secret',
    'response_max_bytes=33554432'
  )
  $p2 = Start-Process -FilePath $exe `
    -ArgumentList @('serve', $smallProvider) `
    -PassThru -RedirectStandardOutput $smallOut
  Wait-Listening $smallOut $p2

  $refused = (& $exe sync-config $smallSinkConf) -join "`n"
  Assert-True ($refused -match 'PAGE_TOO_LARGE') 'route limit refusal'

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
