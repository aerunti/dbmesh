param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-local-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$sink = Join-Path $OutDir 'sink.db'
$src = Join-Path $OutDir 'source.db'
$helper = Join-Path $OutDir 'trigger.py'
$provider = $null
$port = 18881

$helperPy = @'
import sqlite3
import sys

path, mode = sys.argv[1], sys.argv[2]
c = sqlite3.connect(path)
if mode == "on":
    c.execute("create trigger force_outbox_fail before insert on dbmesh_outbox begin select raise(abort, 'forced'); end")
else:
    c.execute("drop trigger force_outbox_fail")
c.commit()
c.close()
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "local write e2e failed: $Message" }
}

function Make-Body([string]$EventId, [string]$Type, [hashtable]$Payload) {
  $obj = @{
    event_id = $EventId
    type = $Type
    payload = ($Payload | ConvertTo-Json -Compress)
  }
  return ($obj | ConvertTo-Json -Compress)
}

function Local-Write([string]$Body) {
  $out = (& $exe local-write $sink $Body 2>&1) -join "`n"
  return @{ Code = $LASTEXITCODE; Out = $out }
}

function Rows {
  return ((& $exe dump $sink) -join "`n")
}

function Pending {
  $text = ((& $exe outbox-status $sink) -join "`n")
  return [int]([regex]::Match($text, 'pending=(\d+)').Groups[1].Value)
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  $body1 = Make-Body 'e1' 'item.create' @{ id = 1; name = 'alpha'; price = '10.00' }
  $r = Local-Write $body1
  Assert-True ($r.Code -eq 0 -and $r.Out -match '"status":"applied"') "create: $($r.Out)"
  Assert-True ((Rows) -eq '1|alpha|10.00|1') 'row created'
  Assert-True ((Pending) -eq 1) 'outbox queued'

  $r = Local-Write $body1
  Assert-True ($r.Code -eq 0 -and $r.Out -match '"status":"duplicate"') 'replay duplicate'
  Assert-True ((Rows) -eq '1|alpha|10.00|1') 'replay leaves row'
  Assert-True ((Pending) -eq 1) 'replay leaves outbox'

  $conflict = Make-Body 'e1' 'item.create' @{ id = 1; name = 'beta'; price = '20.00' }
  $r = Local-Write $conflict
  Assert-True ($r.Code -eq 1 -and $r.Out -match 'EVENT_ID_CONFLICT') "conflict: $($r.Out)"
  Assert-True ((Rows) -eq '1|alpha|10.00|1') 'conflict leaves row'

  $invalid = Make-Body 'e9' 'item.create' @{ id = 9; name = 'missing-price' }
  $r = Local-Write $invalid
  Assert-True ($r.Code -eq 1 -and $r.Out -match 'BAD_REQUEST') "invalid: $($r.Out)"
  Assert-True ((Pending) -eq 1) 'invalid leaves outbox'

  & py $helper $sink on
  $rollback = Make-Body 'e2' 'item.create' @{ id = 2; name = 'two'; price = '2.00' }
  $r = Local-Write $rollback
  Assert-True ($r.Code -eq 1 -and $r.Out -match '"error":"OUTBOX"') "rollback: $($r.Out)"
  Assert-True ((Rows) -eq '1|alpha|10.00|1') 'rollback removes row'
  Assert-True ((Pending) -eq 1) 'rollback removes outbox'
  & py $helper $sink off

  $update = Make-Body 'e3' 'item.update' @{ id = 1; name = 'alpha2'; price = '11.00' }
  $r = Local-Write $update
  Assert-True ($r.Code -eq 0 -and $r.Out -match '"status":"applied"') 'update'
  Assert-True ((Rows) -eq '1|alpha2|11.00|2') 'row updated'
  Assert-True ((Pending) -eq 2) 'update queued'

  $missing = Make-Body 'e6' 'item.delete' @{ id = 99 }
  $r = Local-Write $missing
  Assert-True ($r.Code -eq 1 -and $r.Out -match 'NOT_FOUND') 'delete missing'
  Assert-True ((Pending) -eq 2) 'delete missing leaves outbox'

  $delete = Make-Body 'e4' 'item.delete' @{ id = 1 }
  $r = Local-Write $delete
  Assert-True ($r.Code -eq 0 -and $r.Out -match '"status":"applied"') 'delete'
  Assert-True ((Rows) -eq '') 'row deleted'
  Assert-True ((Pending) -eq 3) 'delete queued'

  & $exe seed $src | Out-Null
  $conf = Join-Path $OutDir 'provider.conf'
  Set-Content -Path $conf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$port", 'token=secret')
  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput (Join-Path $OutDir 'provider.out')
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path (Join-Path $OutDir 'provider.out')) -and
        ((Get-Content (Join-Path $OutDir 'provider.out') -Raw) -match 'listening')) { break }
    Start-Sleep -Milliseconds 100
  }
  & $exe outbox-flush $port $sink secret | Out-Null
  Assert-True (((& $exe inbox-count $src) -join '').Trim() -eq '3') 'flush inbox'
  $r = Local-Write $body1
  Assert-True ($r.Code -eq 0 -and $r.Out -match '"status":"duplicate"') 'replay after flush'
  Assert-True (((& $exe inbox-count $src) -join '').Trim() -eq '3') 'no duplicate inbox'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
