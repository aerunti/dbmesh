param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-chk-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$proxyScript = Join-Path $PSScriptRoot 'checksum-proxy.py'
$provider = $null
$proxies = @()

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "checksum e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'checksum e2e failed: process did not listen'
}

function Start-Provider([string]$Conf, [string]$Log) {
  $script:provider = Start-Process -FilePath $exe -ArgumentList @('serve', $Conf) `
    -PassThru -RedirectStandardOutput $Log
  Wait-Listening $Log $script:provider
}

function Start-Proxy([int]$Port, [string]$Mode, [int]$Target) {
  $log = Join-Path $OutDir ("proxy-$Port.out")
  $elog = Join-Path $OutDir ("proxy-$Port.err")
  $p = Start-Process -FilePath 'py' -ArgumentList @(
    $proxyScript, "http://127.0.0.1:$Target", "$Port", $Mode) `
    -PassThru -RedirectStandardOutput $log -RedirectStandardError $elog
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    $code = (curl.exe -s -o NUL -w '%{http_code}' "http://127.0.0.1:$Port/v1/health" 2>$null) -join ''
    if ($code -eq '200') { $script:proxies += $p; return }
    if ($p.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw "checksum e2e failed: proxy $Mode did not start"
}

function Stop-All {
  foreach ($p in @($script:proxies)) {
    if ($p -ne $null -and -not $p.HasExited) {
      Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    }
  }
  $script:proxies = @()
  if ($script:provider -ne $null -and -not $script:provider.HasExited) {
    Stop-Process -Id $script:provider.Id -Force -ErrorAction SilentlyContinue
  }
  $script:provider = $null
}

function Sync-Result([string]$Sink, [int]$Port, [string[]]$Extra) {
  $conf = Join-Path $OutDir ('sink-' + [guid]::NewGuid().ToString('N') + '.conf')
  Set-Content -Path $conf -Value (@(
    'kind=sqlite', "sqlite=$Sink", "port=$Port", 'token=secret') + $Extra)
  $out = (& $exe sync-config $conf 2>&1) -join "`n"
  return @{ Out = $out; Conf = $conf }
}

function Dump([string]$Conf) {
  return ((& $exe dump-config $Conf) -join "`n")
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src

  $pconf = Join-Path $OutDir 'provider.conf'
  Set-Content -Path $pconf -Value @(
    'kind=sqlite', "sqlite=$src", 'port=18811', 'token=secret'
  )
  Start-Provider $pconf (Join-Path $OutDir 'provider.out')

  $auth = @('-H', 'Authorization: Bearer secret')
  $snap = (curl.exe -sS @auth 'http://127.0.0.1:18811/v1/datasets/items/snapshot?page=1&limit=10') -join "`n"
  $obj = $snap | ConvertFrom-Json
  $idx = $snap.LastIndexOf(',"checksum":"')
  Assert-True ($idx -gt 0) 'snapshot checksum field'
  $unsigned = $snap.Substring(0, $idx) + '}'
  $sha = [Security.Cryptography.SHA256]::Create()
  $digest = ([BitConverter]::ToString(
    $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($unsigned))) -replace '-', '').ToLower()
  Assert-True ($obj.checksum -eq $digest) 'snapshot checksum covers the body'

  $changes = (curl.exe -sS @auth 'http://127.0.0.1:18811/v1/datasets/items/changes?cursor=0&limit=10') -join "`n"
  Assert-True ($changes -match '"checksum":"[0-9a-f]{64}"') 'changes checksum'

  $clean = Sync-Result (Join-Path $OutDir 'clean.db') 18811 @()
  Assert-True ($clean.Out -match 'sync ok') "clean sync: $($clean.Out)"
  Assert-True ((Dump $clean.Conf) -match '1\|alpha\|10\.00\|1') 'clean rows'

  Start-Proxy 18812 'corrupt' 18811
  $corrupt = Sync-Result (Join-Path $OutDir 'corrupt.db') 18812 @()
  Assert-True ($corrupt.Out -match 'BATCH_CHECKSUM_INVALID') "corrupt: $($corrupt.Out)"
  Assert-True (-not ((Dump $corrupt.Conf) -match '\|')) 'corrupt rows rejected'

  Start-Proxy 18813 'strip' 18811
  $required = Sync-Result (Join-Path $OutDir 'required.db') 18813 @('require_batch_checksum=1')
  Assert-True ($required.Out -match 'BATCH_CHECKSUM_REQUIRED') "required: $($required.Out)"
  $compat = Sync-Result (Join-Path $OutDir 'compat.db') 18813 @()
  Assert-True ($compat.Out -match 'sync ok') "compat: $($compat.Out)"
  Assert-True ((Dump $compat.Conf) -match '2\|beta\|20\.00\|2') 'compat rows'

  Write-Output 'ok'
} finally {
  Stop-All
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
