# Disposable Windows Profile workspace. Never stage a lab DLL into the
# regular client executable directory. Offline applies to Cargo and Pub.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Destination,
  [switch]$Offline
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { throw 'Windows PowerShell 7 is required' }
$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
$stage = [IO.Path]::GetFullPath($Destination)
if (Test-Path -LiteralPath $stage) { throw 'Use an empty, new profile directory' }
$null = New-Item -ItemType Directory -Path $stage
$target = if ($env:CARGO_TARGET_DIR) {
  [IO.Path]::GetFullPath($env:CARGO_TARGET_DIR)
} else {
  Join-Path $root 'native_core\target'
}
$base = & git -C $root rev-parse HEAD
if ($LASTEXITCODE -ne 0) { throw 'Missing client checkout' }
$paths = & git -C $root -c core.quotepath=false ls-files --cached --others --exclude-standard -- pubspec.yaml pubspec.lock .metadata analysis_options.yaml lib windows assets design/references/launcher 'tool/*.dart' native_core/test
if ($LASTEXITCODE -ne 0) { throw 'Unable to select Flutter sources' }

$inputs = [ordered]@{}
foreach ($relative in $paths) {
  $source = Join-Path $root $relative
  if (!(Test-Path -LiteralPath $source -PathType Leaf)) { continue }
  $destinationPath = Join-Path $stage $relative
  $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($destinationPath))
  [IO.File]::Copy($source, $destinationPath, $false)
  $inputs[$relative] = (Get-FileHash -LiteralPath $destinationPath -Algorithm SHA256).Hash
}

Push-Location -LiteralPath (Join-Path $root 'native_core')
try {
  $build = @('build', '--profile','lab','--locked','--features','fixture-ca','-p','grchat-bridge')
  if ($Offline) { $build += '--offline' }
  & cargo @build
  if ($LASTEXITCODE -ne 0) { throw 'Native profile build failed' }
} finally { Pop-Location }

Push-Location -LiteralPath $stage
try {
  $get = @('pub','get','--enforce-lockfile')
  if ($Offline) { $get += '--offline' }
  & flutter.bat @get
  if ($LASTEXITCODE -ne 0) { throw 'Flutter package resolution failed' }
  & flutter.bat build windows --profile --no-pub --dart-define=GRCHAT_ATLAS31_DEMO=true --target=native_core/test/windows_profile.dart
  if ($LASTEXITCODE -ne 0) { throw 'Profile build failed' }
  $bundle = Join-Path $stage 'build\windows\x64\runner\Profile'
  $exe = Join-Path $bundle 'grchat_client.exe'
  if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'Windows Profile executable missing' }
  $dll = Join-Path $bundle 'grchat_bridge.dll'
  [IO.File]::Copy((Join-Path $target 'lab\grchat_bridge.dll'), $dll, $false)
  $inputs['lab/grchat_bridge.dll'] = (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash
  $inputs['profile/app.so'] = (Get-FileHash -LiteralPath (Join-Path $bundle 'data\app.so') -Algorithm SHA256).Hash
  [ordered]@{
    base = $base
    sha256 = $inputs
  } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $stage 'profile-inputs.json') -Encoding utf8NoBOM
  Write-Output "GRCHAT_PROFILE_EXE=$exe"
} finally { Pop-Location }
