param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-public-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$provider = $null

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "public read e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'public read e2e failed: provider did not listen'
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

function Get-Body([string]$Url, [string[]]$Headers = @()) {
  return (curl.exe -sS @Headers $Url) -join "`n"
}

function Get-Status([string]$Url, [string[]]$CurlArgs = @()) {
  return (curl.exe -sS -o NUL -w '%{http_code}' @CurlArgs $Url) -join ''
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src

  Start-Provider 18801 @('access=public')
  $disc = Get-Body 'http://127.0.0.1:18801/.well-known/dbmesh.json'
  Assert-True ($disc -match '"schema":"dbmesh/discovery/v1"') 'discovery schema'
  Assert-True ($disc -match '"access":"public"') 'discovery access'
  Assert-True ($disc -match '"required":false') 'discovery auth'
  Assert-True ($disc -match '"/v1/datasets/items/snapshot"') 'discovery endpoints'

  $manifest = Get-Body 'http://127.0.0.1:18801/v1/manifest'
  Assert-True ($manifest -match '"access":"public"') 'manifest access'
  $schema = Get-Body 'http://127.0.0.1:18801/v1/datasets/items/schema'
  Assert-True ($schema -match '"name":"id"') 'anonymous schema'
  $snap = Get-Body 'http://127.0.0.1:18801/v1/datasets/items/snapshot?page=1&limit=10'
  Assert-True ($snap -match '"row_count":2') 'anonymous snapshot'
  $changes = Get-Body 'http://127.0.0.1:18801/v1/datasets/items/changes?cursor=0&limit=10'
  Assert-True ($changes -match '"changes":') 'anonymous changes'
  $query = (curl.exe -sS -H 'Content-Type: application/json' `
    --data-binary '{"dataset":"items","columns":["id","name"],"limit":5}' `
    'http://127.0.0.1:18801/v1/query') -join "`n"
  Assert-True ($query -match '"row_count":2') 'anonymous query'
  Assert-True ($query -match '\[1,"alpha"\]') 'anonymous query row'

  $write = Get-Status 'http://127.0.0.1:18801/v1/operations' @(
    '-X', 'POST', '-H', 'Content-Type: application/json', '--data-binary',
    '{"operation_id":"anon","type":"item.create","payload":{"id":9,"name":"x","price":"1"}}')
  Assert-True ($write -eq '401') "anonymous write: $write"
  Assert-True ((Get-Status 'http://127.0.0.1:18801/v1/metrics') -eq '401') 'anonymous metrics'
  Stop-Provider

  Start-Provider 18802 @('access=public', 'rate_limit_per_minute=2',
                         'rate_limit_window_ms=60000')
  Assert-True ((Get-Status 'http://127.0.0.1:18802/v1/datasets/items/schema') -eq '200') 'rate 1'
  Assert-True ((Get-Status 'http://127.0.0.1:18802/v1/datasets/items/snapshot?page=1&limit=10') -eq '200') 'rate 2'
  $headers = Join-Path $OutDir 'limited.headers'
  $body = Join-Path $OutDir 'limited.body'
  $limited = (curl.exe -sS -D $headers -o $body -w '%{http_code}' `
    'http://127.0.0.1:18802/v1/datasets/items/changes?cursor=0&limit=10') -join ''
  Assert-True ($limited -eq '429') "rate limited: $limited"
  Assert-True ((Get-Content $headers -Raw) -match '(?im)^Retry-After:') 'retry-after'
  Assert-True ((Get-Content $body -Raw) -match 'RATE_LIMITED') 'rate body'
  Stop-Provider

  Start-Provider 18803 @('access=authenticated')
  Assert-True ((Get-Status 'http://127.0.0.1:18803/v1/datasets/items/snapshot?page=1&limit=10') -eq '401') 'auth required'
  Assert-True ((Get-Status 'http://127.0.0.1:18803/v1/datasets/items/snapshot?page=1&limit=10' @(
    '-H', 'Authorization: Bearer secret')) -eq '200') 'auth accepted'
  $disc = Get-Body 'http://127.0.0.1:18803/.well-known/dbmesh.json'
  Assert-True ($disc -match '"required":true') 'discovery required'
  Stop-Provider

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
