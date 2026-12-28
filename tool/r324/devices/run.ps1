#requires -Version 7.3
# Pass -TestHardware only for an intentional, local, non-recording device check.
[CmdletBinding()]
param(
  [string] $Flutter = 'flutter.bat',
  [ValidatePattern('^[0-9a-f]{40}$')] [string] $ProductCommit,
  [switch] $TestHardware
)
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Windows only' }
$root = (Resolve-Path "$PSScriptRoot/../../..").Path
$base = Join-Path $root 'build/devices324'
$revision = if ($ProductCommit) { $ProductCommit } else { 'HEAD' }
$sha = & git -C $root rev-parse --verify "$revision^{commit}"
if ($LASTEXITCODE -or $sha -notmatch '^[0-9a-f]{40}$') { throw 'Expected a product commit' }
$app = Join-Path $base $sha.Substring(0,10)
$zip = "$app.zip"
$null = New-Item -ItemType Directory -Path $base -Force
$state = 'lib/src/call/call_state.dart'
if (-not (Test-Path -LiteralPath "$app/.ready")) {
  if (Test-Path -LiteralPath $app) { throw 'Incomplete source snapshot' }
  $paths = @('pubspec.yaml','pubspec.lock','.metadata','analysis_options.yaml',
    'windows','assets','lib','third_party','design/references/launcher')
  & git -C $root archive --format=zip -o $zip $sha -- @paths
  if ($LASTEXITCODE) { throw 'Snapshot export failed' }
  [IO.Compression.ZipFile]::ExtractToDirectory($zip, $app)
  $null = New-Item -ItemType Directory -Path "$app/integration_test" -Force
  Copy-Item -LiteralPath "$app/$state" -Destination "$app/.base.dart"
  $sha | Set-Content -LiteralPath "$app/.ready"
}
if ((Get-Content -LiteralPath "$app/.ready" -Raw).Trim() -ne $sha) { throw 'Wrong snapshot' }
$src = [IO.File]::ReadAllText("$app/.base.dart")
$extra = [IO.File]::ReadAllText("$PSScriptRoot/call_probe.inc")
[IO.File]::WriteAllText("$app/$state", $src + [Environment]::NewLine + $extra)
Copy-Item -LiteralPath "$PSScriptRoot/probe_main.inc" -Destination "$app/integration_test/devices.dart" -Force
Write-Output "Product commit $sha"
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$env:CI = 'true'
Push-Location $app
try {
  & $Flutter pub get --offline --enforce-lockfile
  if ($LASTEXITCODE) { throw 'Pinned local packages unavailable' }
  & $Flutter analyze --no-pub $state integration_test/devices.dart
  if ($LASTEXITCODE) { throw 'Device probe analysis failed' }
  & $Flutter build windows --no-pub --debug -t integration_test/devices.dart
  if ($LASTEXITCODE) { throw 'Device probe build failed' }
} finally { Pop-Location }

if (-not $TestHardware) { return }
$run = Join-Path $base ('run-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $run
$bundle = Join-Path $app 'build/windows/x64/runner/Debug'
$exe = Join-Path $bundle 'grchat_client.exe'
$instances = @()
Write-Output "Report directory $run"
try {
  foreach ($role in 'a','b') {
    $values = @{
      GRCHAT_QA_BARRIER = $run
      GRCHAT_QA_ROLE = $role
      GRCHAT_QA_OBSERVER = "$PSScriptRoot/observe.ps1"
      GRCHAT_QA_PWSH = (Get-Process -Id $PID).Path
      GRCHAT_ISOLATED_STARTUP_CHECK = '1'
      TEMP = $run
      TMP = $run
    }
    $instances += Start-Process -FilePath $exe -WorkingDirectory $bundle -WindowStyle Hidden -Environment $values -PassThru
  }
  $end = [DateTime]::UtcNow.AddMinutes(4)
  while (@($instances | Where-Object { !$_.HasExited }).Count -gt 0) {
    if ([DateTime]::UtcNow -gt $end) { throw 'Device probe timed out' }
    Start-Sleep -Milliseconds 300
  }
  foreach ($role in 'a','b') {
    if (Test-Path -LiteralPath "$run/$role.jsonl") { Get-Content -LiteralPath "$run/$role.jsonl" }
    if (Test-Path -LiteralPath "$run/$role.failed") { Get-Content -LiteralPath "$run/$role.failed" }
    if (!(Test-Path -LiteralPath "$run/$role.complete")) { throw 'Device probe incomplete' }
  }
  if (@($instances | Where-Object ExitCode -ne 0).Count) { throw 'Device probe failed' }
} finally {
  foreach ($proc in $instances) {
    if (!$proc.HasExited) { Stop-Process -InputObject $proc }
  }
}
& "$PSScriptRoot/verify.ps1" -Report $run
