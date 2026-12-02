param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-logs-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$provider = $null

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "structured logs e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'structured logs e2e failed: provider did not listen'
}

function Start-Provider([int]$Port, [string[]]$Extra, [string]$Log) {
  $conf = Join-Path $OutDir ("provider-$Port.conf")
  Set-Content -Path $conf -Value (@(
    'kind=sqlite', "sqlite=$src", "port=$Port", 'token=secret') + $Extra)
  $script:provider = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput $Log
  Wait-Listening $Log $script:provider
}

function Stop-Provider {
  if ($script:provider -ne $null -and -not $script:provider.HasExited) {
    Stop-Process -Id $script:provider.Id -Force -ErrorAction SilentlyContinue
  }
  $script:provider = $null
}

function Json-Lines([string]$Path) {
  return @(Get-Content $Path | Where-Object { $_.StartsWith('{') } |
    ForEach-Object { $_ | ConvertFrom-Json })
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src

  $log = Join-Path $OutDir 'provider.log'
  Start-Provider 18851 @() $log
  $auth = @('-H', 'Authorization: Bearer secret')

  curl.exe -sS @auth -H 'X-Request-ID: log-schema-1' `
    'http://127.0.0.1:18851/v1/datasets/items/schema' | Out-Null
  curl.exe -sS @auth -H 'X-Request-ID: log-op-1' -H 'Content-Type: application/json' `
    --data-binary '{"operation_id":"op-log-1","type":"item.create","payload":{"id":9,"name":"logged","price":"9.00"}}' `
    'http://127.0.0.1:18851/v1/operations' | Out-Null
  curl.exe -sS @auth 'http://127.0.0.1:18851/v1/metrics' | Out-Null

  $entries = Json-Lines $log
  $schema = $entries | Where-Object { $_.request_id -eq 'log-schema-1' }
  Assert-True ($schema -ne $null) 'schema log'
  Assert-True ($schema.role -eq 'provider') 'schema role'
  Assert-True ($schema.route -eq 'schema' -and $schema.status -eq 200) 'schema route/status'
  Assert-True ($schema.dataset -eq 'items' -and $schema.latency_ms -ge 0) 'schema fields'

  $op = $entries | Where-Object { $_.request_id -eq 'log-op-1' }
  Assert-True ($op -ne $null) 'operation log'
  Assert-True ($op.route -eq 'operations' -and $op.status -eq 200) 'operation route'
  Assert-True ($op.operation_id -eq 'op-log-1') 'operation_id field'

  $generated = $entries | Where-Object {
    $_.route -eq 'metrics' -and $_.request_id.StartsWith('dm-') }
  Assert-True ($generated.Count -eq 1) 'generated request id'
  Stop-Provider

  Start-Provider 18852 @('rate_limit_per_minute=1') (Join-Path $OutDir 'limited.log')
  curl.exe -sS @auth 'http://127.0.0.1:18852/v1/datasets/items/schema' | Out-Null
  curl.exe -sS @auth -H 'X-Request-ID: log-429-1' `
    'http://127.0.0.1:18852/v1/datasets/items/schema' | Out-Null
  $limited = Json-Lines (Join-Path $OutDir 'limited.log') |
    Where-Object { $_.request_id -eq 'log-429-1' }
  Assert-True ($limited.status -eq 429 -and $limited.route -eq 'schema') '429 log'
  Stop-Provider

  Start-Provider 18853 @() (Join-Path $OutDir 'consumer-provider.log')
  $sinkConf = Join-Path $OutDir 'sink.conf'
  Set-Content -Path $sinkConf -Value @(
    'kind=sqlite', "sqlite=$(Join-Path $OutDir 'sink.db')",
    'port=18853', 'token=secret')
  $out = (& $exe sync-config $sinkConf 2>&1) -join "`n"
  $consumer = @($out -split "`n" | Where-Object { $_.StartsWith('{') } |
    ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.role -eq 'consumer' })
  Assert-True ($consumer.Count -eq 1) 'consumer log count'
  $sync = $consumer[0]
  Assert-True ($sync.status -eq 'ok' -and $sync.dataset -eq 'items') 'consumer status'
  Assert-True ($sync.cursor -eq $sync.watermark -and $sync.cursor -ge 2) 'consumer cursor'
  Assert-True ($sync.request_id.StartsWith('cons-') -and $sync.latency_ms -ge 0) 'consumer id'

  $badPort = 18859
  $badConf = Join-Path $OutDir 'bad.conf'
  Set-Content -Path $badConf -Value @(
    'kind=sqlite', "sqlite=$(Join-Path $OutDir 'bad.db')",
    "port=$badPort", 'token=secret')
  $badOut = (& $exe sync-config $badConf 2>&1) -join "`n"
  $badLogs = @($badOut -split "`n" | Where-Object { $_.StartsWith('{') } |
    ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.role -eq 'consumer' -and $_.status -eq 'error' })
  Assert-True ($badLogs.Count -eq 1 -and $badLogs[0].error -eq 'manifest') 'consumer error log'
  Stop-Provider

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
