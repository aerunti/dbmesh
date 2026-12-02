param(
  [string]$Seedc = 'C:\dev\seed-shared\.build\seedc.exe',
  [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) {
  $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('dbmesh-ed25519-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$exe = Join-Path $OutDir 'dbmesh.exe'
$src = Join-Path $OutDir 'source.db'
$src2 = Join-Path $OutDir 'source2.db'
$sink = Join-Path $OutDir 'sink.db'
$conf = Join-Path $OutDir 'provider.conf'
$conf2 = Join-Path $OutDir 'provider2.conf'
$oconf = Join-Path $OutDir 'outbox.conf'
$out1 = Join-Path $OutDir 'provider1.out'
$out2 = Join-Path $OutDir 'provider2.out'
$p1 = $null
$p2 = $null
$port1 = '18770'
$port2 = '18771'

function Assert-True([bool]$Ok, [string]$Message) {
  if (-not $Ok) { throw "ed25519 e2e failed: $Message" }
}

function Wait-Listening([string]$Log, $Process) {
  $deadline = (Get-Date).AddSeconds(5)
  while ((Get-Date) -lt $deadline) {
    if ((Test-Path $Log) -and ((Get-Content $Log -Raw) -match 'listening')) { return }
    if ($Process.HasExited) { break }
    Start-Sleep -Milliseconds 100
  }
  throw "ed25519 e2e failed: provider did not listen ($Log)"
}

function Canonical([string]$EventId, [string]$Idem, [string]$Type,
                   [string]$Payload) {
  return "$($EventId.Length):$EventId|$($Idem.Length):$Idem|$($Type.Length):$Type|$($Payload.Length):$Payload"
}

function OfflineBody([string]$GrantJson, [string]$EventId,
                     [string]$Signature) {
  return '{"offline":true,"grant":' + $GrantJson +
    ',"events":[{"event_id":"' + $EventId + '","idempotency_key":"' +
    $EventId + '","type":"item.create","payload":"x","signature":"' +
    $Signature + '"}]}'
}

try {
  Push-Location (Join-Path $root 'src')
  & $Seedc main.sd $exe windows
  Assert-True ($LASTEXITCODE -eq 0) 'compile'
  Pop-Location

  & $exe seed $src
  Copy-Item $src $src2

  $seed1 = '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'
  $seed2 = '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb'
  $pub1 = (& $exe ed25519-pub $seed1) -join ''
  $pub2 = (& $exe ed25519-pub $seed2) -join ''
  Assert-True ($pub1 -eq 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a') 'public key 1'
  Assert-True ($pub2 -eq '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c') 'public key 2'

  Set-Content -Path $conf -Value @(
    'kind=sqlite',
    "sqlite=$src",
    "port=$port1",
    'token=secret',
    'grant_ttl_seconds=3600',
    'signature_scheme=ed25519',
    "grant_public_key=$pub1",
    "grant_private_key=$seed1",
    'require_event_signature=1'
  )
  Set-Content -Path $conf2 -Value @(
    'kind=sqlite',
    "sqlite=$src2",
    "port=$port2",
    'token=secret',
    'grant_ttl_seconds=3600',
    'signature_scheme=ed25519',
    "grant_public_key=$pub2",
    "grant_private_key=$seed2",
    'require_event_signature=1'
  )
  $p1 = Start-Process -FilePath $exe -ArgumentList @('serve', $conf) `
    -PassThru -RedirectStandardOutput $out1
  $p2 = Start-Process -FilePath $exe -ArgumentList @('serve', $conf2) `
    -PassThru -RedirectStandardOutput $out2
  Wait-Listening $out1 $p1
  Wait-Listening $out2 $p2

  $grant = (& $exe grant-issue $port1 secret og-ed) -join "`n"
  Assert-True ($grant -match '^200 ') 'grant issue'
  $grantBody = $grant -replace '^200\s+', ''
  $grantObj = $grantBody | ConvertFrom-Json
  Assert-True ($grantObj.signature.Length -eq 128) 'grant signature length'

  $ev1 = Canonical 'ed-1' 'ed-1' 'item.create' 'x'
  $sig1 = ((& $exe ed25519-sign $seed1 $ev1) -join '').Trim()
  $offline = OfflineBody $grantBody 'ed-1' $sig1
  $r = (& $exe outbox-post $port1 secret $offline) -join "`n"
  Assert-True ($r -match '"status":"applied"') "signed offline event: $r"
  Assert-True (((& $exe inbox-count $src) -join '').Trim() -eq '1') 'inbox 1'

  $r = (& $exe outbox-post $port1 secret $offline) -join "`n"
  Assert-True ($r -match '"status":"duplicate"') 'duplicate event'

  $bad = OfflineBody $grantBody 'ed-2' 'deadbeef'
  $r = (& $exe outbox-post $port1 secret $bad) -join "`n"
  Assert-True ($r -match 'EVENT_SIGNATURE_INVALID') 'tampered event'
  Assert-True (((& $exe inbox-count $src) -join '').Trim() -eq '1') 'tampered not stored'

  $ev3 = Canonical 'ed-3' 'ed-3' 'item.create' 'x'
  $sig3 = ((& $exe ed25519-sign $seed2 $ev3) -join '').Trim()
  $wrong = OfflineBody $grantBody 'ed-3' $sig3
  $r = (& $exe outbox-post $port1 secret $wrong) -join "`n"
  Assert-True ($r -match 'EVENT_SIGNATURE_INVALID') 'wrong-key event'
  Assert-True (((& $exe inbox-count $src) -join '').Trim() -eq '1') 'wrong-key not stored'

  $r = (& $exe outbox-post $port2 secret $offline) -join "`n"
  Assert-True ($r -match '^403 ' -and $r -match 'GRANT_SIGNATURE_INVALID') 'wrong provider key'

  $grantObj.valid_until_ms = [int64]$grantObj.valid_until_ms + 1000
  $badGrant = $grantObj | ConvertTo-Json -Compress -Depth 4
  $badToken = OfflineBody $badGrant 'ed-4' $sig1
  $r = (& $exe outbox-post $port1 secret $badToken) -join "`n"
  Assert-True ($r -match '^403 ' -and $r -match 'GRANT_SIGNATURE_INVALID') 'tampered grant'

  Set-Content -Path $oconf -Value @(
    'kind=sqlite',
    "sqlite=$sink",
    "port=$port1",
    'token=secret',
    'grant_ttl_seconds=3600',
    'signature_scheme=ed25519',
    "grant_public_key=$pub1",
    "grant_private_key=$seed1",
    'require_event_signature=1'
  )
  & $exe outbox-add $sink ed-local | Out-Null
  $r = (& $exe outbox-flush-config $oconf) -join "`n"
  Assert-True ($r -match 'outbox flush ok') "consumer signing: $r"
  $status = (& $exe outbox-status $sink) -join ''
  Assert-True ($status -match 'acked=1') "outbox status: $status"
  Assert-True (((& $exe inbox-count $src) -join '').Trim() -eq '2') 'inbox 2'

  Write-Output 'ok'
} finally {
  if ($p1 -ne $null -and -not $p1.HasExited) {
    Stop-Process -Id $p1.Id -Force -ErrorAction SilentlyContinue
  }
  if ($p2 -ne $null -and -not $p2.HasExited) {
    Stop-Process -Id $p2.Id -Force -ErrorAction SilentlyContinue
  }
  if ((Get-Location).Path -eq (Join-Path $root 'src')) { Pop-Location }
}
