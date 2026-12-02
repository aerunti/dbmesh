param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-ctools-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$helper = Join-Path $OutDir 'state.py'
$port = 18841
$provider = $null

$helperPy = @'
import sqlite3
import sys

path, mode = sys.argv[1], sys.argv[2]
c = sqlite3.connect(path)
if mode == "corrupt":
    c.execute("update dbmesh_sync_state set cursor_pos = watermark_pos + 10 where dataset = 'items'")
else:
    c.execute("create table items_sync (id bigint primary key, name text)")
    c.execute("create table dbmesh_sync_state (dataset varchar(128) primary key, cursor_pos bigint, watermark_pos bigint, schema_version integer default 0)")
    c.execute("insert into dbmesh_sync_state values ('items', 2, 2, 1)")
c.commit()
c.close()
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "consumer tools e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'consumer tools e2e failed: provider did not listen'
}

function Status {
  $raw = (& $exe status (Join-Path $OutDir 'sink.conf')) -join "`n"
  $docs = @($raw -split "`n" | Where-Object { $_.StartsWith('{') } |
    ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.PSObject.Properties.Name -contains 'alerts' })
  return $docs[-1]
}

function Verify([string]$Conf) {
  $out = (& $exe verify $Conf 2>&1) -join "`n"
  return @{ Code = $LASTEXITCODE; Out = $out }
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  Set-Content -Path (Join-Path $OutDir 'provider.conf') -Value @(
    'kind=sqlite', "sqlite=$src", "port=$port", 'token=secret')
  Set-Content -Path (Join-Path $OutDir 'sink.conf') -Value @(
    'kind=sqlite', "sqlite=$sink", "port=$port", 'token=secret')

  $provider = Start-Process -FilePath $exe -ArgumentList @(
    'serve', (Join-Path $OutDir 'provider.conf')) -PassThru `
    -RedirectStandardOutput (Join-Path $OutDir 'provider.out')
  Wait-Listening (Join-Path $OutDir 'provider.out') $provider

  $st = Status
  Assert-True ($st.cursor -eq 0) 'pre cursor'
  Assert-True ($st.provider_watermark -eq 2) 'pre provider watermark'
  Assert-True ($st.lag -eq 2) 'pre lag'
  Assert-True ($st.rows -eq 0) 'pre rows'
  $v = Verify (Join-Path $OutDir 'sink.conf')
  Assert-True ($v.Code -eq 1 -and $v.Out -match '"ok":false') "pre verify: $($v.Out)"
  Assert-True ($v.Out -match 'missing sync state') 'pre verify reason'

  & $exe sync-config (Join-Path $OutDir 'sink.conf') | Out-Null
  $st = Status
  Assert-True ($st.cursor -eq 2 -and $st.watermark -eq 2) 'synced state'
  Assert-True ($st.lag -eq 0 -and $st.rows -eq 2) 'synced lag/rows'
  $v = Verify (Join-Path $OutDir 'sink.conf')
  Assert-True ($v.Code -eq 0 -and $v.Out -match '"ok":true') "verify: $($v.Out)"

  & $exe mutate $src | Out-Null
  $st = Status
  Assert-True ($st.provider_watermark -eq 5) 'mutated watermark'
  Assert-True ($st.cursor -eq 2 -and $st.lag -eq 3) 'lag after mutate'
  $v = Verify (Join-Path $OutDir 'sink.conf')
  Assert-True ($v.Code -eq 0) 'verify before resync'

  & $exe sync-config (Join-Path $OutDir 'sink.conf') | Out-Null
  $st = Status
  Assert-True ($st.cursor -eq 5 -and $st.lag -eq 0) 'resynced state'

  & $exe outbox-add $sink e1 | Out-Null
  & $exe outbox-add $sink e2 | Out-Null
  Assert-True ((Status).outbox.pending -eq 2) 'outbox pending'
  & $exe outbox-flush $port $sink secret | Out-Null
  Assert-True ((Status).outbox.acked -eq 2) 'outbox acked'
  $compact = (& $exe compact (Join-Path $OutDir 'sink.conf')) -join "`n"
  Assert-True ($compact -match 'compacted 2 acked outbox rows') "compact: $compact"
  Assert-True ((Status).outbox.acked -eq 0) 'outbox compacted'
  $v = Verify (Join-Path $OutDir 'sink.conf')
  Assert-True ($v.Code -eq 0) 'verify after compact'

  & py $helper $sink corrupt
  $v = Verify (Join-Path $OutDir 'sink.conf')
  Assert-True ($v.Code -eq 1 -and $v.Out -match 'cursor is ahead of watermark') 'corrupt cursor'

  $bad = Join-Path $OutDir 'bad.db'
  & py $helper $bad bad
  Set-Content -Path (Join-Path $OutDir 'bad.conf') -Value @(
    'kind=sqlite', "sqlite=$bad", "port=$port", 'token=secret')
  $v = Verify (Join-Path $OutDir 'bad.conf')
  Assert-True ($v.Code -eq 1) 'bad schema exit'
  Assert-True ($v.Out -match 'missing sink column: price') 'bad schema price'
  Assert-True ($v.Out -match 'missing sink column: version') 'bad schema version'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
