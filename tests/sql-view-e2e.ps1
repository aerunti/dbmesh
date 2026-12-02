param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-sql-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$provider = $null
$port = 18896

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "sql view e2e failed: $Message" }
}

function Post-Sql([string]$Body) {
  return (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' --data-binary $Body `
    "http://127.0.0.1:$port/v1/sql") -join "`n"
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  $conf = Join-Path $OutDir 'provider.conf'
  Set-Content -Path $conf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$port", 'token=secret',
    'sql_max_rows=5')
  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput (Join-Path $OutDir 'provider.out')
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path (Join-Path $OutDir 'provider.out')) -and
        ((Get-Content (Join-Path $OutDir 'provider.out') -Raw) -match 'listening')) { break }
    Start-Sleep -Milliseconds 100
  }

  $status = (curl.exe -sS -o NUL -w '%{http_code}' -H 'Content-Type: application/json' `
    --data-binary '{"sql":"select id from items"}' `
    "http://127.0.0.1:$port/v1/sql") -join ''
  Assert-True ($status -eq '401') 'anonymous rejected'

  $r = Post-Sql '{"sql":"select id, name from items where id >= 1 order by id"}'
  Assert-True ($r -match '"columns":\["id","name"\]') "columns: $r"
  Assert-True ($r -match '"row_count":2') 'rows'
  Assert-True ($r -match '\[1,"alpha"\]') 'alpha'
  Assert-True ($r -match '\[2,"beta"\]') 'beta'

  $r = Post-Sql '{"sql":"select name from items where name = ''alpha''","limit":1}'
  Assert-True ($r -match '"row_count":1' -and $r -match '"alpha"') 'literal filter'

  $r = Post-Sql '{"sql":"select * from items","limit":100}'
  Assert-True ($r -match '"limit":5') 'limit clamp'
  Assert-True ($r -match '"row_count":2') 'clamped rows'

  $r = Post-Sql '{"sql":"delete from items"}'
  Assert-True ($r -match 'SQL_ONLY_SELECT') 'delete rejected'
  $r = Post-Sql '{"sql":"select * from dbmesh_grants"}'
  Assert-True ($r -match 'SQL_TABLE_NOT_ALLOWED') 'table rejected'
  $r = Post-Sql '{"sql":"select * from items; drop table items"}'
  Assert-True ($r -match 'SQL_MULTIPLE_STATEMENTS') 'multi statement'
  $r = Post-Sql '{"sql":"select count(*) from items"}'
  Assert-True ($r -match 'SQL_FUNCTIONS_NOT_ALLOWED') 'functions rejected'
  $r = Post-Sql '{"sql":"select * from items join items"}'
  Assert-True ($r -match 'SQL_STATEMENT_NOT_ALLOWED') 'join rejected'

  $snap = (curl.exe -sS -H 'Authorization: Bearer secret' `
    "http://127.0.0.1:$port/v1/datasets/items/snapshot?page=1&limit=10") -join "`n"
  Assert-True ($snap -match '"row_count":2') 'dataset unchanged'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
