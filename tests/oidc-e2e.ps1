param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-oidc-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$provider = $null
$port = 18821

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "oidc e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'oidc e2e failed: provider did not listen'
}

function Start-Provider([string]$Conf, [string]$Log) {
  $script:provider = Start-Process -FilePath $exe -ArgumentList @('serve', $Conf) `
    -PassThru -RedirectStandardOutput $Log
  Wait-Listening $Log $script:provider
}

function Stop-Provider {
  if ($script:provider -ne $null -and -not $script:provider.HasExited) {
    Stop-Process -Id $script:provider.Id -Force -ErrorAction SilentlyContinue
  }
  $script:provider = $null
}

function B64Url([byte[]]$Bytes) {
  return [Convert]::ToBase64String($Bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function New-HsJwt([string]$Secret, [string]$Issuer, [object]$Audience,
                   [long]$Exp, [long]$Iat) {
  $header = B64Url([Text.Encoding]::UTF8.GetBytes('{"alg":"HS256","typ":"JWT"}'))
  $payload = B64Url([Text.Encoding]::UTF8.GetBytes((@{
    iss = $Issuer
    aud = $Audience
    sub = 'device-1'
    exp = $Exp
    iat = $Iat
  } | ConvertTo-Json -Compress)))
  $signing = "$header.$payload"
  $hmac = [Security.Cryptography.HMACSHA256]::new(
    [Text.Encoding]::UTF8.GetBytes($Secret))
  $signature = B64Url($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($signing)))
  return "$signing.$signature"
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
  $conf = Join-Path $OutDir 'provider.conf'
  Set-Content -Path $conf -Value @(
    'kind=sqlite', "sqlite=$src", "port=$port", 'token=secret',
    'oidc_issuer=https://issuer.test', 'oidc_audience=dbmesh',
    'oidc_hmac_secret=oidc-secret'
  )
  Start-Provider $conf (Join-Path $OutDir 'provider.out')

  $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $good = New-HsJwt 'oidc-secret' 'https://issuer.test' 'dbmesh' ($now + 600) $now
  $expired = New-HsJwt 'oidc-secret' 'https://issuer.test' 'dbmesh' ($now - 120) $now
  $wrongIss = New-HsJwt 'oidc-secret' 'https://evil.test' 'dbmesh' ($now + 600) $now
  $wrongAud = New-HsJwt 'oidc-secret' 'https://issuer.test' 'other' ($now + 600) $now
  $arrayAud = New-HsJwt 'oidc-secret' 'https://issuer.test' @('other', 'dbmesh') ($now + 600) $now

  Assert-True ((Snapshot-Status) -eq '401') 'anonymous rejected'
  Assert-True ((Snapshot-Status @('-H', 'Authorization: Bearer secret')) -eq '200') 'API key'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer $good")) -eq '200') 'HS256 token'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer $arrayAud")) -eq '200') 'array audience'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer $expired")) -eq '401') 'expired token'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer $wrongIss")) -eq '401') 'wrong issuer'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer $wrongAud")) -eq '401') 'wrong audience'
  Assert-True ((Snapshot-Status @('-H', "Authorization: Bearer ${good}A")) -eq '401') 'tampered signature'

  $op = (curl.exe -sS -H "Authorization: Bearer $good" `
    -H 'Content-Type: application/json' `
    --data-binary '{"operation_id":"oidc-op","type":"item.create","payload":{"id":7,"name":"oidc","price":"70.00"}}' `
    "http://127.0.0.1:$port/v1/operations") -join "`n"
  Assert-True ($op -match '"status":"confirmed"') "JWT write: $op"

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
