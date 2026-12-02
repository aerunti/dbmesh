param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-msig-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$provider = $null

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "manifest signature e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw 'manifest signature e2e failed: provider did not listen'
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

function Sync-Result([string]$Sink, [int]$Port, [string[]]$Extra) {
  $conf = Join-Path $OutDir ('sink-' + [guid]::NewGuid().ToString('N') + '.conf')
  Set-Content -Path $conf -Value (@(
    'kind=sqlite', "sqlite=$Sink", "port=$Port", 'token=secret') + $Extra)
  $out = (& $exe sync-config $conf 2>&1) -join "`n"
  return @{ Code = $LASTEXITCODE; Out = $out; Conf = $conf }
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src

  # HMAC
  $hconf = Join-Path $OutDir 'hmac.conf'
  Set-Content -Path $hconf -Value @(
    'kind=sqlite', "sqlite=$src", 'port=18797', 'token=secret',
    'grant_secret=manifest-secret'
  )
  Start-Provider $hconf (Join-Path $OutDir 'hmac.out')
  $manifest = (curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18797/v1/manifest') -join "`n"
  $obj = $manifest | ConvertFrom-Json
  Assert-True ($obj.signature.Length -eq 64) 'HMAC signature length'

  $good = Sync-Result (Join-Path $OutDir 'good.db') 18797 @('grant_secret=manifest-secret')
  Assert-True ($good.Code -eq 0 -and $good.Out -match 'sync ok') "good sync: $($good.Out)"
  $dump = (& $exe dump-config $good.Conf) -join "`n"
  Assert-True ($dump -match '1\|alpha\|10\.00\|1') 'rows synced'

  $bad = Sync-Result (Join-Path $OutDir 'bad.db') 18797 @('grant_secret=wrong-secret')
  Assert-True ($bad.Out -match 'MANIFEST_SIGNATURE_INVALID') "wrong key: $($bad.Out)"

  $req = Sync-Result (Join-Path $OutDir 'req.db') 18797 @('require_manifest_signature=1')
  Assert-True ($req.Out -match 'MANIFEST_SIGNATURE_UNAVAILABLE') "no verifier: $($req.Out)"
  Stop-Provider

  # Unsigned provider
  $pconf = Join-Path $OutDir 'plain.conf'
  Set-Content -Path $pconf -Value @(
    'kind=sqlite', "sqlite=$src", 'port=18798', 'token=secret'
  )
  Start-Provider $pconf (Join-Path $OutDir 'plain.out')
  $plain = (curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18798/v1/manifest') -join "`n"
  Assert-True (-not ($plain -match '"signature"')) 'unsigned manifest'

  $unsigned = Sync-Result (Join-Path $OutDir 'unsigned.db') 18798 @(
    'grant_secret=manifest-secret', 'require_manifest_signature=1')
  Assert-True ($unsigned.Out -match 'MANIFEST_SIGNATURE_REQUIRED') "unsigned required: $($unsigned.Out)"
  Stop-Provider

  # Ed25519
  $seed1 = '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'
  $seed2 = '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb'
  $pub1 = ((& $exe ed25519-pub $seed1) -join '').Trim()
  $pub2 = ((& $exe ed25519-pub $seed2) -join '').Trim()
  $econf = Join-Path $OutDir 'ed.conf'
  Set-Content -Path $econf -Value @(
    'kind=sqlite', "sqlite=$src", 'port=18799', 'token=secret',
    'signature_scheme=ed25519', "grant_public_key=$pub1",
    "grant_private_key=$seed1"
  )
  Start-Provider $econf (Join-Path $OutDir 'ed.out')
  $edManifest = (curl.exe -sS -H 'Authorization: Bearer secret' `
    'http://127.0.0.1:18799/v1/manifest') -join "`n"
  $edObj = $edManifest | ConvertFrom-Json
  Assert-True ($edObj.signature.Length -eq 128) 'Ed25519 signature length'

  $edGood = Sync-Result (Join-Path $OutDir 'ed-good.db') 18799 @(
    'signature_scheme=ed25519', "grant_public_key=$pub1")
  Assert-True ($edGood.Code -eq 0 -and $edGood.Out -match 'sync ok') "ed good: $($edGood.Out)"

  $edBad = Sync-Result (Join-Path $OutDir 'ed-bad.db') 18799 @(
    'signature_scheme=ed25519', "grant_public_key=$pub2")
  Assert-True ($edBad.Out -match 'MANIFEST_SIGNATURE_INVALID') "ed wrong key: $($edBad.Out)"
  Stop-Provider

  Write-Output 'ok'
} finally {
  Stop-Provider
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
