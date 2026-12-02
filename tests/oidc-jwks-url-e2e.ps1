param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-jwks-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$provider = $null
$server = $null
$port = 18897
$jport = 18898

$token = 'eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCIsImtpZCI6InRlc3QifQ.eyJpc3MiOiJodHRwczovL2lzc3Vlci50ZXN0IiwiYXVkIjoiZGJtZXNoIiwic3ViIjoiZGV2aWNlLTEiLCJleHAiOjIwMDAwMDAwMDAsImlhdCI6MTcwMDAwMDAwMH0.hQmWOaupSwu6eXwDtR8e_tKj94xaeUnlpfCEoUs4LuZ1Uh3NRAXuqfsuVNWn_hxbBBz5rv1R-1gVNYKhSPZpre2Y1vOtfiY1JpxS0zYrwpr0lk__bNdVSk0-czOY7buSn70mh5CRThEOwR-O2aI-zHoSIbtBUh5mzTrHlU6R2vAIQtzgMyYFTlk9lJfjQ7Vlb2hg6AejVn9swigZU9eWJ4oBfROQ1Tyt81NnevompgMjMReZ1rNGDOS4Phgc0bVh6Q5neauVAtiUIELAiHooyPGgNY50cVNO1dsN9AH5Kr-oG14pIfM5eUMC6M_2TOJSFn_8QgbsYzv8NVsPLsrgdw'
$jwkN = 'pMbYFNjB0GZN7N49gp63f2mLKfvZg35LdXgye0JGSS2J79ERdez1qknXNaNDuy-gYJ6DYPKAnKyCcxLaAxqebWaQVHSjaY5k4qJd977uu5Z1YC7y7CMzaFDFVKBVaC5EgSjemQv7g5NxvCmXW6Mc-gfA2BG1_QJAHsuqH-Hkgs1eYSfj7C0kpie4igC1Fb51Y92RiquCL099yw4jGOC4CCbGWl7YMIVtVx3yjw0G1f-Y67HyI22mBN1xoi2DwEGQU5ltiUxPmoRoQWYnRSSo2p5vV7fEhXK300iNjPFlqxDBhdsPxrUqpR8KyzrxYZ_m7Dk62iFStJsIwnYuHBRqew'

$jwks = @{
  keys = @(@{
    kty = 'RSA'
    kid = 'test'
    alg = 'RS256'
    n = $jwkN
    e = 'AQAB'
  })
} | ConvertTo-Json -Compress -Depth 5
Set-Content -Path (Join-Path $OutDir 'jwks.json') -Value $jwks

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "jwks url e2e failed: $Message" }
}

function Wait-Provider([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'jwks url e2e failed: provider did not listen'
}

function Start-Provider([string]$Extra, [string]$Log) {
  $conf = Join-Path $OutDir 'provider.conf'
  Set-Content -Path $conf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$port", 'token=secret',
    'oidc_issuer=https://issuer.test', 'oidc_audience=dbmesh', $Extra)
  $script:provider = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput $Log
  Wait-Provider $Log $script:provider
}

function Stop-Provider {
  if ($script:provider -ne $null -and -not $script:provider.HasExited) {
    Stop-Process -Id $script:provider.Id -Force -ErrorAction SilentlyContinue
  }
  $script:provider = $null
}

function Snapshot-Status([string[]]$Headers = @()) {
  return (curl.exe -sS -o NUL -w '%{http_code}' @Headers `
    "http://127.0.0.1:$port/v1/datasets/items/snapshot?page=1&limit=10") -join ''
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src

  $server = Start-Process -FilePath 'py' -ArgumentList @(
    '-m', 'http.server', "$jport", '--bind', '127.0.0.1',
    '--directory', $OutDir) -PassThru `
    -RedirectStandardOutput (Join-Path $OutDir 'http.out') `
    -RedirectStandardError (Join-Path $OutDir 'http.err')
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    $code = (curl.exe -s -o NUL -w '%{http_code}' "http://127.0.0.1:$jport/jwks.json" 2>$null) -join ''
    if ($code -eq '200') { break }
    Start-Sleep -Milliseconds 100
  }

  Start-Provider "oidc_jwks_url=http://127.0.0.1:$jport/jwks.json" (Join-Path $OutDir 'provider.log')
  $log = Get-Content (Join-Path $OutDir 'provider.log') -Raw
  Assert-True ($log -match 'fetched JWKS') 'fetch log'
  Assert-True ((Snapshot-Status) -eq '401') 'anonymous'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer $token")) -eq '200') 'valid remote key'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer ${token}A")) -eq '401') 'tampered token'
  Assert-True ((Snapshot-Status @('-H', 'Authorization: Bearer secret')) -eq '200') 'api key'
  Stop-Provider

  Start-Provider "oidc_jwks_url=http://127.0.0.1:18899/jwks.json" (Join-Path $OutDir 'provider-dead.log')
  Assert-True ((Get-Content (Join-Path $OutDir 'provider-dead.log') -Raw) -match 'JWKS fetch failed') 'dead log'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer $token")) -eq '401') 'dead jwt'
  Assert-True ((Snapshot-Status @('-H', 'Authorization: Bearer secret')) -eq '200') 'dead api key'
  Stop-Provider

  Start-Provider "oidc_jwks_url=http://127.0.0.1:$jport/missing.json" (Join-Path $OutDir 'provider-404.log')
  Assert-True ((Get-Content (Join-Path $OutDir 'provider-404.log') -Raw) -match 'JWKS fetch failed') '404 log'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer $token")) -eq '401') '404 jwt'
  Stop-Provider

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ($server -ne $null -and -not $server.HasExited) {
    Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
