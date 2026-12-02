param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-snapstream-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$bigSrc = Join-Path $OutDir 'big.db'
$sink = Join-Path $OutDir 'sink.db'
$bigSink = Join-Path $OutDir 'big-sink.db'
$bodyFile = Join-Path $OutDir 'body.json'
$bigBody = Join-Path $OutDir 'big.json'
$headers = Join-Path $OutDir 'headers.txt'
$helper = Join-Path $OutDir 'checksum.py'
$smallPort = 18644
$bigPort = 18645
$p1 = $null
$p2 = $null

$helperPy = @'
import hashlib
import sys

data = open(sys.argv[1], "rb").read()
marker = b',"checksum":"'
at = data.rfind(marker)
if at < 0:
    print("missing checksum")
    sys.exit(2)
unsigned = data[:at] + b'}'
digest = hashlib.sha256(unsigned).hexdigest()
claimed = data[at + len(marker):].split(b'"', 1)[0].decode()
if digest != claimed:
    print("checksum mismatch")
    sys.exit(2)
print("checksum-ok")
'@
Set-Content -Path $helper -Value $helperPy -Encoding utf8

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "snapshot stream e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'snapshot stream e2e failed: provider did not listen'
}

function Start-Provider([string]$Conf, [string]$Log) {
  $script:current = Start-Process -FilePath $exe -ArgumentList @('serve', $Conf) `
    -PassThru -RedirectStandardOutput $Log
  Wait-Listening $Log $script:current
}

function Stop-Provider {
  if ($script:current -ne $null -and -not $script:current.HasExited) {
    Stop-Process -Id $script:current.Id -Force -ErrorAction SilentlyContinue
  }
  $script:current = $null
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  # ------------------------------------------------------- small streamed page
  & $exe seed $src | Out-Null
  Set-Content -Path (Join-Path $OutDir 'provider.conf') -Value @(
    'kind=sqlite', "sqlite=$src", "port=$smallPort", 'token=secret')
  Set-Content -Path (Join-Path $OutDir 'sink.conf') -Value @(
    'kind=sqlite', "sqlite=$sink", "port=$smallPort", 'token=secret')
  Start-Provider (Join-Path $OutDir 'provider.conf') (Join-Path $OutDir 'provider.out')

  curl.exe -sS -D $headers -o $bodyFile -H 'Authorization: Bearer secret' `
    "http://127.0.0.1:$smallPort/v1/datasets/items/snapshot?page=1&limit=10"
  Assert-True ($LASTEXITCODE -eq 0) 'small curl'
  Assert-True ((Get-Content $headers -Raw) -match '(?i)transfer-encoding:\s*chunked') 'chunked'
  $check = ((& py $helper $bodyFile) -join '')
  Assert-True ($LASTEXITCODE -eq 0 -and $check -eq 'checksum-ok') "small checksum: $check"
  $doc = Get-Content $bodyFile -Raw | ConvertFrom-Json
  Assert-True ($doc.row_count -eq 2) 'small rows'
  Assert-True (($doc.checksum).Length -eq 64) 'small checksum length'

  & $exe sync-config (Join-Path $OutDir 'sink.conf') | Out-Null
  Assert-True ((& $exe dump $sink) -join "`n" -eq "1|alpha|10.00|1`n2|beta|20.00|2") 'small dump'
  & $exe mutate $src | Out-Null
  & $exe sync-config (Join-Path $OutDir 'sink.conf') | Out-Null
  $dump = (& $exe dump $sink) -join "`n"
  Assert-True ($dump -match '2\|beta-v2\|22.00\|3') 'updated row'
  Assert-True ($dump -match '3\|gamma\|30.00\|4') 'inserted row'
  Stop-Provider

  # ----------------------------------------------------- >10 MiB streamed page
  & $exe seed-large $bigSrc | Out-Null
  Set-Content -Path (Join-Path $OutDir 'big-provider.conf') -Value @(
    'kind=sqlite', "sqlite=$bigSrc", "port=$bigPort", 'token=secret',
    'page_max_bytes=16777216')
  Set-Content -Path (Join-Path $OutDir 'big-sink.conf') -Value @(
    'kind=sqlite', "sqlite=$bigSink", "port=$bigPort", 'token=secret',
    'response_max_bytes=33554432')
  Start-Provider (Join-Path $OutDir 'big-provider.conf') (Join-Path $OutDir 'big.out')

  curl.exe -sS -o $bigBody -H 'Authorization: Bearer secret' `
    "http://127.0.0.1:$bigPort/v1/datasets/items/snapshot?page=1&limit=100"
  Assert-True ($LASTEXITCODE -eq 0) 'big curl'
  Assert-True ((Get-Item $bigBody).Length -gt 10000000) 'big body size'
  $check = ((& py $helper $bigBody) -join '')
  Assert-True ($LASTEXITCODE -eq 0 -and $check -eq 'checksum-ok') "big checksum: $check"
  & $exe sync-config (Join-Path $OutDir 'big-sink.conf') | Out-Null
  Assert-True (((& $exe count $bigSink) -join '') -eq '100|12000000') 'big count'
  Stop-Provider

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
