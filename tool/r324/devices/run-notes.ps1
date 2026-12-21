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
$base = Join-Path $root 'build/notes324'
$revision = if ($ProductCommit) { $ProductCommit } else { 'HEAD' }
$sha = & git -C $root rev-parse --verify "$revision^{commit}"
if ($LASTEXITCODE -or $sha -notmatch '^[0-9a-f]{40}$') { throw 'Expected a product commit' }
$app = Join-Path $base $sha.Substring(0,10)
$zip = "$app.zip"
$null = New-Item -ItemType Directory -Path $base -Force
if (-not (Test-Path -LiteralPath "$app/.ready")) {
  if (Test-Path -LiteralPath $app) { throw 'Incomplete source snapshot' }
  $paths = @('pubspec.yaml','pubspec.lock','.metadata','analysis_options.yaml',
    'windows','assets','lib','third_party','design/references/launcher')
  & git -C $root archive --format=zip -o $zip $sha -- @paths
  if ($LASTEXITCODE) { throw 'Snapshot export failed' }
  [IO.Compression.ZipFile]::ExtractToDirectory($zip, $app)
  $null = New-Item -ItemType Directory -Path "$app/integration_test" -Force
  $sha | Set-Content -LiteralPath "$app/.ready"
}
if ((Get-Content -LiteralPath "$app/.ready" -Raw).Trim() -ne $sha) { throw 'Wrong snapshot' }
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$env:CI = 'true'
$plugins = Join-Path $app 'windows/private_plugins'
Copy-Item -LiteralPath "$PSScriptRoot/notes/main.inc" -Destination "$app/integration_test/notes.dart" -Force
Write-Output "Product commit $sha"
Push-Location $app
try {
  & $Flutter pub get --offline --enforce-lockfile
  if ($LASTEXITCODE) { throw 'Pinned local packages unavailable' }
  $config = Get-Content -LiteralPath '.dart_tool/package_config.json' -Raw | ConvertFrom-Json
  if (Test-Path -LiteralPath $plugins) {
    $links = @(Get-Item -LiteralPath $plugins -Force | Where-Object LinkType)
    $links += @(Get-ChildItem -LiteralPath $plugins -Recurse -Attributes ReparsePoint -Force)
    if ($links.Count) { throw 'Expected private source copies' }
  }
  foreach ($name in 'record_windows', 'camera_windows') {
    $uri = [uri] ($config.packages | Where-Object name -eq $name).rootUri
    if (!$uri.IsFile -or $uri.IsUnc) { throw 'Only the locked local plugin cache is supported' }
    $source = Join-Path $uri.LocalPath 'windows'
    $copy = Join-Path $plugins $name
    if (!(Test-Path -LiteralPath $copy)) {
      if (@(Get-ChildItem -LiteralPath $source -Recurse -Attributes ReparsePoint -Force).Count) {
        throw 'Unexpected plugin source links'
      }
      $null = New-Item -ItemType Directory -Path $plugins -Force
      Copy-Item -LiteralPath $source -Destination $copy -Recurse
    }
    # Keep all writes inside the throwaway copy. Never edit plugin symlinks.
    if (!(Resolve-Path -LiteralPath $copy).Path.StartsWith("$app\windows\private_plugins\")) {
      throw 'Invalid source copy'
    }
    if ($name -eq 'camera_windows') {
      $relative = 'record_handler.cpp'
      $expected = 'E2DA1EB4D2FF3B937678222DFC8E243A9CF378E1D5E8E1ACE20B00E1D68FAA84'
    } else {
      $relative = 'record/sink/file_sink.cpp'
      $expected = '30992996129483F3E3054176B98EB6BAB847C2A9D272515D634AD908F21F05F9'
    }
    $original = Join-Path $source $relative
    if ((Get-FileHash -LiteralPath $original -Algorithm SHA256).Hash -ne $expected) {
      throw "Unsupported $name source. Review the output adapter before testing."
    }
    $dst = Join-Path $copy $relative
    Copy-Item -LiteralPath "$PSScriptRoot/notes/discard.h" -Destination (Split-Path -Parent $dst) -Force
    $src = [IO.File]::ReadAllText($original)
    if ($name -eq 'camera_windows') {
      $src = $src.Replace('record_sink_->SetOutputFileName(Utf16FromUtf8(file_path_).c_str())',
                          'discard_lab::BindCamera(record_sink_.Get())')
      if ($src.Contains('SetOutputFileName') -or ([regex]::Matches($src, '::BindCamera')).Count -ne 2) {
        throw 'Unrecognized capture sink'
      }
    } else {
      $src = $src.Replace('MFCreateSinkWriterFromURL(m_path.c_str(), NULL, NULL, &pSinkWriter)',
                          'discard_lab::VoiceWriter(&pSinkWriter)')
      $src = $src.Replace('DeleteFile(m_path.c_str());', '(void)0;')
      $src = $src.Replace('MediaType::FillWavHeader(m_path);', 'return E_NOTIMPL;')
      if ($src -match 'DeleteFile|FillWavHeader|MFCreateSinkWriterFromURL' -or
          ([regex]::Matches($src, '::VoiceWriter')).Count -ne 1) {
        throw 'Unrecognized audio sink'
      }
    }
    [IO.File]::WriteAllText($dst, '#include "discard.h"' + [Environment]::NewLine + $src)
  }

  $rules = [IO.File]::ReadAllText("$app/windows/flutter/generated_plugins.cmake")
  $normal = 'add_subdirectory(flutter/ephemeral/.plugin_symlinks/${plugin}/windows plugins/${plugin})'
  if (!$rules.Contains($normal)) { throw 'Unrecognized plugin selection' }
  $isolated = @'
if(plugin STREQUAL "camera_windows" OR plugin STREQUAL "record_windows")
    add_subdirectory(private_plugins/${plugin} plugins/${plugin})
  else()
    add_subdirectory(flutter/ephemeral/.plugin_symlinks/${plugin}/windows plugins/${plugin})
  endif()
'@
  [IO.File]::WriteAllText("$app/windows/lab_plugins.cmake", $rules.Replace($normal, $isolated))
  $cmake = [IO.File]::ReadAllText("$app/windows/CMakeLists.txt")
  $cmake = $cmake.Replace('include(flutter/generated_plugins.cmake)', 'include(lab_plugins.cmake)')
  if (!$cmake.Contains('include(lab_plugins.cmake)')) { throw 'Missing private plugin wiring' }
  [IO.File]::WriteAllText("$app/windows/CMakeLists.txt", $cmake)
  & $Flutter analyze --no-pub integration_test/notes.dart
  if ($LASTEXITCODE) { throw 'Notes probe analysis failed' }
  & $Flutter build windows --no-pub --debug -t integration_test/notes.dart
  if ($LASTEXITCODE) { throw 'Notes probe build failed' }
} finally { Pop-Location }

if (!$TestHardware) { return }
$run = Join-Path $base ('run-' + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $run
$bundle = Join-Path $app 'build/windows/x64/runner/Debug'
$exe = Join-Path $bundle 'grchat_client.exe'
$values = @{
  GRCHAT_QA_BARRIER = $run
  GRCHAT_QA_OBSERVER = "$PSScriptRoot/observe.ps1"
  GRCHAT_QA_PWSH = (Get-Process -Id $PID).Path
  GRCHAT_ISOLATED_STARTUP_CHECK = '1'
  TEMP = $run
  TMP = $run
}
Write-Output "Report directory $run"
$process = Start-Process -FilePath $exe -WorkingDirectory $bundle -WindowStyle Hidden -Environment $values -PassThru
try {
  if (!$process.WaitForExit(150000)) { throw 'Notes test timed out' }
  if (Test-Path -LiteralPath "$run/notes.jsonl") { Get-Content -LiteralPath "$run/notes.jsonl" }
  if ($process.ExitCode -ne 0 -or !(Test-Path -LiteralPath "$run/done")) { throw 'Notes test failed' }
} finally {
  if (!$process.HasExited) { Stop-Process -InputObject $process }
}
& "$PSScriptRoot/verify-notes.ps1" -Report $run
