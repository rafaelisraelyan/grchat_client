# Run the normal hermetic checks first. Explicitly providing a descriptor
# adds a mandatory end-to-end pass with a matching ephemeral TLS peer.
[CmdletBinding()]
param(
  [string]$Fixture,
  [switch]$Offline,
  [switch]$Regenerate,
  [switch]$CheckLibraries,
  [switch]$HandshakeProbe,
  [switch]$CancellableTls,
  [switch]$HistoryProbe,
  [switch]$ReconnectProbe,
  [switch]$Bench
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { throw 'Windows PowerShell 7 is required' }
$workspace = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).Path
$root = Split-Path -Parent $workspace
$target = if ($env:CARGO_TARGET_DIR) {
  [IO.Path]::GetFullPath($env:CARGO_TARGET_DIR)
} else {
  Join-Path $workspace 'target'
}
if ($Fixture) { $Fixture = (Resolve-Path -LiteralPath $Fixture).Path }
if ($HistoryProbe -and !$Fixture) { throw 'HistoryProbe requires an isolated TLS fixture' }
if ($ReconnectProbe -and !$Fixture) { throw 'ReconnectProbe requires an isolated TLS fixture' }

function Invoke-VerifiedTool([string]$Tool, [string[]]$Arguments) {
  & $Tool @Arguments
  if ($LASTEXITCODE -ne 0) { throw "$Tool failed with code $LASTEXITCODE" }
}

$previousOffline = $env:CARGO_NET_OFFLINE
Push-Location -LiteralPath $workspace
try {
  if ($Offline) { $env:CARGO_NET_OFFLINE = 'true' }
  if ($Regenerate) {
    $generator = & flutter_rust_bridge_codegen --version
    if ($LASTEXITCODE -ne 0 -or $generator -notmatch '\b2\.13\.0\b') { throw 'Install FRB generator 2.13.0' }
    Invoke-VerifiedTool cargo @('fetch','--locked')
    Invoke-VerifiedTool flutter_rust_bridge_codegen @('generate','--config-file','flutter_rust_bridge.yaml')
    Invoke-VerifiedTool cargo @('fmt','--all')
  }
  Invoke-VerifiedTool cargo @('fmt','--all','--','--check')
  Invoke-VerifiedTool cargo @('test','--workspace','--locked')
  Invoke-VerifiedTool cargo @('test','--workspace','--locked','--all-features')
  Invoke-VerifiedTool cargo @('clippy','--workspace','--locked','--all-targets','--all-features','--','-D','warnings')
  if ($Bench) {
    Invoke-VerifiedTool cargo @('bench','--locked','-p','grchat-core','--bench','protocol')
  }
  if ($Fixture) {
    Invoke-VerifiedTool cargo @('build','--locked','-p','grchat-bridge','--features','fixture-ca')
  } elseif ($CheckLibraries -or $HandshakeProbe) {
    Invoke-VerifiedTool cargo @('build','--locked','-p','grchat-bridge')
  }
} finally {
  $env:CARGO_NET_OFFLINE = $previousOffline
  Pop-Location
}

Push-Location -LiteralPath $root
try {
  Invoke-VerifiedTool dart.bat @('analyze','--fatal-infos','lib','test','native_core/test')
  Invoke-VerifiedTool flutter.bat @('test','--no-pub','test/native_core','test/media_file_api_test.dart')
  if ($CheckLibraries -or $HandshakeProbe -or $Fixture) {
    $dll = (Resolve-Path -LiteralPath (Join-Path $target 'debug\grchat_bridge.dll')).Path
  }
  if ($CheckLibraries) {
    foreach ($first in @('false','true')) {
      Invoke-VerifiedTool flutter.bat @(
        'test','--no-pub','-r','expanded',
        '--dart-define=GRCHAT_NATIVE_CORE=true',
        "--dart-define=GRCHAT_NATIVE_TEST_DLL=$dll",
        "--dart-define=GRCHAT_RESEARCH_FIRST=$first",
        'native_core/test/library_pair_test.dart')
    }
    Invoke-VerifiedTool flutter.bat @(
      'test','--no-pub','-r','expanded',
      '--dart-define=GRCHAT_NATIVE_CORE=true',
      "--dart-define=GRCHAT_NATIVE_TEST_DLL=$dll",
      'native_core/test/ffi_lifecycle_test.dart')
  }
  if ($HandshakeProbe) {
    foreach ($native in @('false','true')) {
      Invoke-VerifiedTool flutter.bat @(
        'test','--no-pub','-r','expanded',
        '--dart-define=GRCHAT_REQUIRE_SIGNED=true',
        "--dart-define=GRCHAT_NATIVE_TEST_DLL=$dll",
        "--dart-define=GRCHAT_NATIVE_CORE=$native",
        'native_core/test/handshake_probe_test.dart')
    }
  }
  if ($CancellableTls) {
    # Keep the ordinary tests above and run the Windows prototype in fresh
    # processes. Do not select the prototype for the Rust handshake control.
    Invoke-VerifiedTool flutter.bat @(
      'test','--no-pub','-r','expanded',
      '--dart-define=GRCHAT_EXPERIMENTAL_TLS_CANCEL=true',
      'test/cancellable_tls_test.dart','test/connection_test.dart',
      'test/connection_ordered_test.dart','test/request_budget_test.dart',
      'test/native_core')
    Invoke-VerifiedTool flutter.bat @(
      'test','--no-pub','-r','expanded',
      '--dart-define=GRCHAT_EXPERIMENTAL_TLS_CANCEL=true',
      '--dart-define=GRCHAT_REQUIRE_SIGNED=true',
      'native_core/test/handshake_probe_test.dart')
  }
  if ($Fixture) {
    $f = Get-Content -Raw -LiteralPath $Fixture | ConvertFrom-Json
    $base = Split-Path -Parent $Fixture
    if ($f.signer -cnotmatch '^[a-f0-9]{64}$' -or
        $f.serverSha -cnotmatch '^[a-f0-9]{40}$' -or
        $f.serverPort -lt 1024 -or $f.serverPort -gt 65535 -or
        $f.ca -ne (Join-Path $base 'peer.pem') -or
        $f.mail -ne (Join-Path $base 'mail.tsv') -or
        (Test-Path -LiteralPath (Join-Path $base 'stopped.txt'))) {
      throw 'Invalid or inactive local fixture'
    }
    $liveArgs = @(
      'test','--no-pub','-r','expanded',
      '--dart-define=GRCHAT_NATIVE_CORE=true','--dart-define=GRCHAT_REQUIRE_SIGNED=true',
      "--dart-define=GRCHAT_HISTORY_PROBE=$($HistoryProbe.IsPresent.ToString().ToLowerInvariant())",
      "--dart-define=GRCHAT_RECONNECT_PROBE=$($ReconnectProbe.IsPresent.ToString().ToLowerInvariant())",
      "--dart-define=GRCHAT_NATIVE_TEST_DLL=$dll",
      "--dart-define=GRCHAT_SERVER_PUBKEY=$($f.signer)",
      "--dart-define=GRCHAT_DEV_CA=$($f.ca)",
      "--dart-define=GRCHAT_STAGE2B_PORT=$($f.serverPort)",
      "--dart-define=GRCHAT_STAGE2B_MAIL_FIXTURE=$($f.mail)",
      "--dart-define=GRCHAT_FIXTURE_SHA=$($f.serverSha)")
    Invoke-VerifiedTool flutter.bat ($liveArgs + @(
      'test/native_core','native_core/test/java_fixture_test.dart'))
    if ($CancellableTls) {
      Invoke-VerifiedTool flutter.bat ($liveArgs + @(
        '--dart-define=GRCHAT_EXPERIMENTAL_TLS_CANCEL=true',
        'native_core/test/java_fixture_test.dart'))
    }
  }
} finally { Pop-Location }
