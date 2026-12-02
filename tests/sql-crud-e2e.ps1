param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-sqlcrud-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$catalog = Join-Path $OutDir 'catalog.db'
$procs = @()
$port = 18894
$roPort = 18895
$polPort = 18896
$dialPort = 18897

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "sql crud e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'sql crud e2e failed: provider did not listen'
}

function Start-Provider([string]$Conf, [string]$Log) {
  $p = Start-Process -FilePath $exe -ArgumentList @('serve', $Conf) `
    -PassThru -RedirectStandardOutput $Log
  Wait-Listening $Log $p
  $script:procs += $p
  return $p
}

function Post([string]$Path, [string]$Body, [int]$PortNo = $port) {
  $tmp = Join-Path $OutDir ('req-' + [guid]::NewGuid().ToString('N') + '.json')
  [IO.File]::WriteAllText($tmp, $Body, [Text.UTF8Encoding]::new($false))
  $out = (curl.exe -sS -H 'Authorization: Bearer secret' `
    -H 'Content-Type: application/json' --data-binary "@$tmp" `
    "http://127.0.0.1:$PortNo$Path") -join "`n"
  Remove-Item $tmp -Force -ErrorAction SilentlyContinue
  return $out
}

function J([string]$Text) { return $Text | ConvertFrom-Json }

function Scalar([string]$Sql, [int]$PortNo = $port) {
  $r = J (Post '/v1/exec' ("{""sql"":""" + $Sql + """}") $PortNo)
  if ($r.data.rows.Count -eq 0) { return '' }
  return [string]$r.data.rows[0][0]
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src | Out-Null
  & $exe seed $catalog | Out-Null

  $mainConf = Join-Path $OutDir 'main.conf'
  Set-Content -Path $mainConf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$port", 'token=secret',
    'grant_secret=grantsig', 'sql_allow_write=1', 'sql_require_where=1',
    'sql_max_affected=100', 'sql_max_batch=10',
    "mount=catalog|sqlite|$catalog|items")
  Start-Provider $mainConf (Join-Path $OutDir 'main.out') | Out-Null

  # ------------------------------------------------------------ phase 1/2
  $r = Post '/v1/exec' '{"sql":"select id, name from items where id = $1","params":[1]}'
  Assert-True ((J $r).data.row_count -eq 1 -and $r -match 'alpha') 'exec select $1'
  $r = Post '/v1/exec' '{"sql":"select id from items where id = ?","params":[2]}'
  Assert-True ((J $r).data.row_count -eq 1) 'exec select ?'

  $r = Post '/v1/exec' '{"sql":"update items set price = ? where id = ?","params":["11.00",1]}'
  Assert-True ((J $r).data.affected -eq 1) 'exec update'
  Assert-True ((Scalar 'select price from items where id = 1') -eq '11.00') 'updated price'
  $r = Post '/v1/exec' '{"sql":"insert into items (id,name,price,version,deleted) values ($1,$2,$3,$4,0)","params":[50,"zeta","50.00",50]}'
  Assert-True ((J $r).data.affected -eq 1) 'exec insert'
  Assert-True ((Scalar 'select count(*) from items where id = 50') -eq '1') 'inserted'
  $r = Post '/v1/exec' '{"sql":"delete from items where id = ?","params":[50]}'
  Assert-True ((J $r).data.affected -eq 1) 'exec delete'
  Assert-True ((Scalar 'select count(*) from items where id = 50') -eq '0') 'deleted'

  $r = Post '/v1/exec' '{"sql":"update items set price = ?","params":["1.00"]}'
  Assert-True ($r -match 'SQL_WHERE_REQUIRED') 'require where'
  $r = Post '/v1/exec' '{"sql":"drop table items"}'
  Assert-True ($r -match 'SQL_STATEMENT_NOT_ALLOWED') 'ddl refused'
  $r = Post '/v1/exec' '{"sql":"select id from items; drop table items"}'
  Assert-True ($r -match 'SQL_MULTIPLE_STATEMENTS') 'multi refused'
  $r = Post '/v1/exec' '{"sql":"select pg_read_file(''x'')"}'
  Assert-True ($r -match 'SQL_FUNCTION_NOT_ALLOWED') 'dangerous refused'
  $r = Post '/v1/exec' '{"sql":"insert into items (id,name,price,version,deleted) values ($1,$2,$3,$4,0) returning id","params":[51,"ret","1.00",51]}'
  Assert-True ((J $r).data.row_count -eq 1) 'returning'
  Assert-True ((Scalar 'select count(*) from items where id = 51') -eq '1') 'returned row'

  $audit = (curl.exe -sS -H 'Authorization: Bearer secret' "http://127.0.0.1:$port/v1/audit?limit=50") -join "`n"
  Assert-True ($audit -match '"action":"sql.exec"') 'audit'

  # ------------------------------------------------------------ phase 3
  $r = Post '/v1/batch' '{"transaction":true,"statements":[{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[60,"b1","1.00",60]},{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[61,"b2","1.00",61]}]}'
  Assert-True ((J $r).transaction -eq $true) 'batch commit'
  Assert-True ((Scalar 'select count(*) from items where id in (60,61)') -eq '2') 'batch rows'
  $r = Post '/v1/batch' '{"transaction":true,"statements":[{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[62,"b3","1.00",62]},{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[60,"dup","1.00",60]}]}'
  Assert-True ($r -match 'BATCH_FAILED') 'batch rollback'
  Assert-True ((Scalar 'select count(*) from items where id = 62') -eq '0') 'rolled back'

  $r = Post '/v1/transaction' '{"statements":[{"sql":"update items set price = ? where id = ?","params":["12.00",1]},{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[63,"b4","1.00",63]}]}'
  Assert-True ((J $r).success -eq $true) 'transaction'
  Assert-True ((Scalar 'select price from items where id = 1') -eq '12.00') 'tx update'
  Assert-True ((Scalar 'select count(*) from items where id = 63') -eq '1') 'tx insert'

  $sid = (J (Post '/v1/transaction/sessions' '{}')).session_id
Assert-True ($sid -ne $null) 'session open'
$r = Post "/v1/transaction/sessions/$sid/query" '{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[70,"s1","1.00",70]}'
Assert-True ((J $r).mode -eq 'interactive' -and (J $r).data.affected -eq 1) 'session insert'
$r = Post "/v1/transaction/sessions/$sid/query" '{"sql":"select count(*) from items where id = 70"}'
Assert-True ((J $r).data.rows[0][0] -eq 1) 'mid-session visibility'
$busy = (curl.exe -sS -X POST -H 'Authorization: Bearer secret' "http://127.0.0.1:$port/v1/transaction/sessions") -join "`n"
Assert-True ($busy -match 'SESSION_BUSY') 'session busy'
$r = Post "/v1/transaction/sessions/$sid/query" '{"sql":"update items set price = ? where id = ?","params":["13.00",1]}'
Assert-True ((J $r).data.affected -eq 1) 'session update'
$r = Post "/v1/transaction/sessions/$sid/commit" '{}'
Assert-True ((J $r).committed -eq $true) 'session commit'
Assert-True ((Scalar 'select count(*) from items where id = 70') -eq '1') 'session row'
Assert-True ((Scalar 'select price from items where id = 1') -eq '13.00') 'session price'

$sid2 = (J (Post '/v1/transaction/sessions' '{}')).session_id
Post "/v1/transaction/sessions/$sid2/query" '{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[71,"s2","1.00",71]}' | Out-Null
curl.exe -sS -X DELETE -H 'Authorization: Bearer secret' "http://127.0.0.1:$port/v1/transaction/sessions/$sid2" | Out-Null
Assert-True ((Scalar 'select count(*) from items where id = 71') -eq '0') 'rollback row'

$sid3 = (J (Post '/v1/transaction/sessions' '{}')).session_id
Post "/v1/transaction/sessions/$sid3/query" '{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[72,"s3","1.00",72]}' | Out-Null
$r = Post "/v1/transaction/sessions/$sid3/query" '{"sql":"insert into items (id,name,price,version,deleted) values (?,?,?,?,0)","params":[70,"dup","1.00",70]}'
Assert-True ((J $r).success -eq $false) 'session failure'
curl.exe -sS -X DELETE -H 'Authorization: Bearer secret' "http://127.0.0.1:$port/v1/transaction/sessions/$sid3" | Out-Null
Assert-True ((Scalar 'select count(*) from items where id = 72') -eq '0') 'failed session rollback'

$r = Post '/v1/transaction/sessions/nope/commit' '{}'
Assert-True ($r -match 'SESSION_NOT_FOUND') 'unknown session'

$expPort = 18898
$expConf = Join-Path $OutDir 'exp.conf'
Set-Content -Path $expConf -Value @('kind=sqlite', "sqlite=$src", "port=$expPort",
  'token=secret', 'sql_allow_write=1', 'sql_session_ttl_ms=200')
Start-Provider $expConf (Join-Path $OutDir 'exp.out') | Out-Null
$sid4 = (J (Post '/v1/transaction/sessions' '{}' $expPort)).session_id
Post "/v1/transaction/sessions/$sid4/query" '{"sql":"select 1"}' $expPort | Out-Null
Start-Sleep -Milliseconds 400
$r = Post "/v1/transaction/sessions/$sid4/query" '{"sql":"select 1"}' $expPort
Assert-True ($r -match 'SESSION_NOT_FOUND') 'expired session'

# ------------------------------------------------------------ phase 4
  $spec = (curl.exe -sS "http://127.0.0.1:$port/openapi.json") -join "`n"
  Assert-True ($spec -match '"openapi":"3.0.0"' -and $spec -match '/v1/exec') 'openapi'
  $docs = (curl.exe -sS "http://127.0.0.1:$port/docs") -join "`n"
  Assert-True ($docs -match 'DBMesh API') 'docs'
  $r = Post '/pg/v1/query' '{"database":"seed","query":"select id from items where id = $1","params":[1]}'
  Assert-True ((J $r).data.row_count -eq 1) 'pg compat'
  Assert-True ((curl.exe -sS -o NUL -w '%{http_code}' "http://127.0.0.1:$port/pg/health") -eq '200') 'pg health'
  $dbs = (curl.exe -sS -H 'Authorization: Bearer secret' "http://127.0.0.1:$port/v1/databases") -join "`n"
  Assert-True ($dbs -match '"name":"items"' -and $dbs -match '"name":"catalog"') 'databases'

  $roConf = Join-Path $OutDir 'ro.conf'
  Set-Content -Path $roConf -Value @('kind=sqlite', "sqlite=$src", "port=$roPort", 'token=secret', 'sql_allow_write=0')
  Start-Provider $roConf (Join-Path $OutDir 'ro.out') | Out-Null
  $r = Post '/v1/exec' '{"sql":"update items set price = ? where id = 1","params":["1.00"]}' $roPort
  Assert-True ($r -match 'SQL_WRITE_DISABLED') 'write disabled'

  $polConf = Join-Path $OutDir 'pol.conf'
  Set-Content -Path $polConf -Value @('kind=sqlite', "sqlite=$src", "port=$polPort", 'token=secret',
    'write_mode=none', 'sql_allow_write=1', 'tenant_column=tenant_id', 'tenant_value=acme')
  Start-Provider $polConf (Join-Path $OutDir 'pol.out') | Out-Null
  $r = Post '/v1/exec' '{"sql":"select 1"}' $polPort
  Assert-True ($r -match 'SQL_POLICY_CONFLICT') 'policy conflict'

  $dialConf = Join-Path $OutDir 'dial.conf'
  Set-Content -Path $dialConf -Value @('kind=sqlite', "sqlite=$src", "port=$dialPort", 'token=secret',
    'sql_allow_write=1', 'sql_dialect=postgres')
  Start-Provider $dialConf (Join-Path $OutDir 'dial.out') | Out-Null
  $r = Post '/v1/exec' '{"sql":"select 1"}' $dialPort
  Assert-True ($r -match 'DIALECT_MISMATCH') 'dialect mismatch'

  # ------------------------------------------------------------ phase 5
  $r = Post '/v1/datasets/catalog/sql' '{"sql":"select id, name from items where id = 1"}'
  Assert-True ($r -match 'alpha') 'dataset scoped sql'
  $r = Post '/v1/exec' '{"dataset":"catalog","sql":"select id, name from items where id = 2"}'
  Assert-True ($r -match 'beta') 'exec dataset field'
  $r = Post '/v1/exec' '{"dataset":"missing","sql":"select 1"}'
  Assert-True ($r -match 'DATASET_NOT_FOUND') 'unknown dataset'
  $r = Post '/v1/batch' '{"dataset":"catalog","statements":[{"sql":"select id from items where id = 1"}]}'
  Assert-True ((J $r).success -eq $true) 'batch dataset'

  Write-Output 'ok'
} finally {
  foreach ($p in $procs) {
    if ($p -ne $null -and -not $p.HasExited) {
      Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    }
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
