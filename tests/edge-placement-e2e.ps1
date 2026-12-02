param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-edge-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$mirror = Join-Path $OutDir 'edge.db'
$pconf = Join-Path $OutDir 'provider.conf'
$sconf = Join-Path $OutDir 'sink.conf'
$econf = Join-Path $OutDir 'edge.conf'
$pout = Join-Path $OutDir 'provider.out'
$eout = Join-Path $OutDir 'edge.out'
$provider = $null
$edge = $null
$pport = '18800'
$eport = '18801'

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "edge e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw "edge e2e failed: did not listen ($Log)"
}

function Get-Url([string]$Url) {
  return (curl.exe -sS -H 'Authorization: Bearer secret' $Url) -join "`n"
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  Set-Content -Path $pconf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$pport", 'token=secret'
  )
  Set-Content -Path $sconf -Value @(
    'kind=sqlite', "sqlite=$mirror", "port=$pport", 'token=secret'
  )
  Set-Content -Path $econf -Value @(
    'kind=edge', "sqlite=$mirror", "port=$eport", 'token=secret'
  )

  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $pconf) `
    -PassThru -RedirectStandardOutput $pout
  Wait-Listening $pout $provider
  & $exe sync-config $sconf | Out-Null

  $edge = Start-Process -FilePath $exe -ArgumentList @('serve', $econf) `
    -PassThru -RedirectStandardOutput $eout
  Wait-Listening $eout $edge

  $health = Get-Url "http://127.0.0.1:$eport/v1/health"
  Assert-True ($health -match '"role":"edge"') "health role: $health"

  $manifest = Get-Url "http://127.0.0.1:$eport/v1/manifest"
  Assert-True ($manifest -match '"role":"edge"') "manifest role: $manifest"
  Assert-True ($manifest -match '"write_mode":"none"') "write mode: $manifest"
  Assert-True ($manifest -match '"operations":\[\]') 'edge publishes no operations'

  $schema = Get-Url "http://127.0.0.1:$eport/v1/datasets/items/schema"
  Assert-True ($schema -match '"name":"id"') "schema: $schema"

  $snapshot = Get-Url "http://127.0.0.1:$eport/v1/datasets/items/snapshot?page=1&limit=10"
  Assert-True ($snapshot -match '"row_count":2') "snapshot: $snapshot"
  Assert-True ($snapshot -match '\[1,"alpha","10.00",1\]') 'snapshot alpha'

  $queryBody = '{"dataset":"items","columns":["id","name"],"filters":[{"column":"id","op":"eq","value":2}],"limit":5}'
  $query = (curl.exe -sS -H 'Authorization: Bearer secret' -H 'Content-Type: application/json' `
    --data-binary $queryBody "http://127.0.0.1:$eport/v1/query") -join "`n"
  Assert-True ($query -match '"row_count":1') "edge query: $query"
  Assert-True ($query -match '\[2,"beta"\]') "edge query row: $query"

  $changes = Get-Url "http://127.0.0.1:$eport/v1/datasets/items/changes?cursor=0&limit=10"
  Assert-True ($changes -match '"changes":\[\]') "edge terminal feed: $changes"

  $opBody = '{"operation_id":"edge-op","type":"item.create","payload":{"id":9,"name":"x","price":"1"}}'
  $opStatus = (curl.exe -sS -o NUL -w '%{http_code}' -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' --data-binary $opBody `
    "http://127.0.0.1:$eport/v1/operations") -join ''
  Assert-True ($opStatus -eq '501') "edge write status: $opStatus"

  & $exe mutate $src
  & $exe sync-config $sconf | Out-Null
  $updated = Get-Url "http://127.0.0.1:$eport/v1/datasets/items/snapshot?page=1&limit=10"
  Assert-True ($updated -match '\[2,"beta-v2","22.00",3\]') "edge refresh: $updated"
  Assert-True ($updated -match '"row_count":2') 'edge delete applied'

  Write-Output 'ok'
} finally {
  foreach ($proc in @($edge, $provider)) {
    if ($proc -ne $null -and -not $proc.HasExited) {
      Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
