param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-gccdc-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$pconf = Join-Path $OutDir 'provider.conf'
$sconf = Join-Path $OutDir 'sink.conf'
$pout = Join-Path $OutDir 'provider.out'
$helper = Join-Path $OutDir 'catalog.py'
$provider = $null

$helperPy = @'
import sqlite3
import sys

path, mode = sys.argv[1], sys.argv[2]
c = sqlite3.connect(path)
if mode == "seed":
    c.execute("create table catalog (id integer primary key, sku text, name text, price text, version integer)")
    c.execute("insert into catalog values (1, 'A-1', 'alpha', '10.00', 1)")
    c.execute("insert into catalog values (2, 'B-2', 'beta', '20.00', 2)")
else:
    c.execute("insert into catalog values (3, 'C-3', 'gamma', '30.00', 3)")
    c.execute("update catalog set price = '22.00', version = 4 where id = 2")
    c.execute("delete from catalog where id = 1")
c.commit()
c.close()
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "generic cdc e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'generic cdc e2e failed: provider did not listen'
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & py $helper $src seed

  Set-Content -Path $pconf -Value @(
    'kind=sqlite', "sqlite=$src", 'port=18795', 'token=secret',
    'dataset=catalog', 'table=catalog', 'role=reference', 'write_mode=none',
    'column=id|int64', 'column=sku|text', 'column=name|text',
    'column=price|text', 'column=version|int64'
  )
  Set-Content -Path $sconf -Value @(
    'kind=sqlite', "sqlite=$sink", 'port=18795', 'token=secret',
    'dataset=catalog'
  )

  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $pconf) `
    -PassThru -RedirectStandardOutput $pout
  Wait-Listening $pout $provider

  $manifest = (curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18795/v1/manifest') -join "`n"
  Assert-True ($manifest -match '"name":"catalog"') "manifest dataset: $manifest"
  Assert-True ($manifest -match '"feed":"poll"') 'feed is poll'

  & py $helper $src mutate

  $changes = (curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18795/v1/datasets/catalog/changes?cursor=0&limit=100') -join "`n"
  Assert-True ($changes -match '"next_cursor":3') "cursor: $changes"
  Assert-True ($changes -match '"watermark":3') "watermark: $changes"
  Assert-True ($changes -match '\[3,"C-3","gamma","30\.00",3\]') 'insert row'
  Assert-True ($changes -match '\[2,"B-2","beta","22\.00",4\]') 'update row'
  Assert-True ($changes -match '"op":"delete","key":\[1\],"version":1') 'delete row'

  $empty = (curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18795/v1/datasets/catalog/changes?cursor=3&limit=100') -join "`n"
  Assert-True ($empty -match '"changes":\[\]') 'no replay after cursor'

  & $exe sync-config $sconf | Out-Null
  $dump = (& $exe dump-config $sconf) -join "`n"
  Assert-True ($dump -match '2\|beta\|22\.00\|4') "sink update: $dump"
  Assert-True ($dump -match '3\|gamma\|30\.00\|3') "sink insert: $dump"
  Assert-True (-not ($dump -match '(?m)^1\|')) 'sink delete'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
