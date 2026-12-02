param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-cdc-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$sink = Join-Path $OutDir 'sink.db'
$pconf = Join-Path $OutDir 'provider.conf'
$sconf = Join-Path $OutDir 'sink.conf'
$pout = Join-Path $OutDir 'provider.out'
$provider = $null

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "cdc e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'cdc e2e failed: provider did not listen'
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  Set-Content -Path $pconf -Value @(
    'kind=sqlite', "sqlite=$src", 'port=18790', 'token=secret'
  )
  Set-Content -Path $sconf -Value @(
    'kind=sqlite', "sqlite=$sink", 'port=18790', 'token=secret'
  )
  $provider = Start-Process -FilePath $exe -ArgumentList @('serve', $pconf) `
    -PassThru -RedirectStandardOutput $pout
  Wait-Listening $pout $provider

  $before = curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18790/v1/datasets/items/changes?cursor=0&limit=100'
  Assert-True ($before -match '"next_cursor":2') "seed log cursor: $before"

  & $exe mutate $src
  $after = curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18790/v1/datasets/items/changes?cursor=2&limit=100'
  Assert-True ($after -match '"next_cursor":5') "mutate cursor: $after"
  Assert-True ($after -match '"watermark":5') "mutate watermark: $after"
  Assert-True ($after -match '\[2,"beta-v2","22\.00",3\]') 'updated row'
  Assert-True ($after -match '\[3,"gamma","30\.00",4\]') 'inserted row'
  Assert-True ($after -match '"op":"delete","key":\[1\],"version":5') 'delete row'

  $empty = curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18790/v1/datasets/items/changes?cursor=5&limit=100'
  Assert-True ($empty -match '"changes":\[\]') 'no replay after cursor'

  & $exe sync-config $sconf | Out-Null
  $dump = (& $exe dump-config $sconf) -join "`n"
  Assert-True ($dump -match '2\|beta-v2\|22\.00\|3') 'sink update'
  Assert-True ($dump -match '3\|gamma\|30\.00\|4') 'sink insert'
  Assert-True (-not ($dump -match '(?m)^1\|')) 'sink delete'

  Write-Output 'ok'
} finally {
  if ($provider -ne $null -and -not $provider.HasExited) {
    Stop-Process -Id $provider.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
