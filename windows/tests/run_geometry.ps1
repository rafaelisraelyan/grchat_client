# Run in a PowerShell 7 process on Windows, with Visual Studio C++ tools.
[CmdletBinding()]
param([switch]$TitleBar)
$ErrorActionPreference = 'Stop'
if (!(Get-Command cl.exe -ErrorAction SilentlyContinue)) {
  $vswhere = Join-Path ([Environment]::GetFolderPath('ProgramFilesX86')) 'Microsoft Visual Studio\Installer\vswhere.exe'
  $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
  if (!$vs) { throw 'MSVC x64 tools not found' }
  & "$vs\Common7\Tools\Launch-VsDevShell.ps1" -Arch amd64 -HostArch amd64 -SkipAutomaticLocation
}
$build = [IO.Directory]::CreateDirectory((Join-Path $PSScriptRoot '..\..\build\geometry-test')).FullName
Push-Location $build
try {
  $sources = @(
    (Join-Path $PSScriptRoot '..\runner\window_geometry.cpp')
    (Join-Path $PSScriptRoot 'window_geometry_test.cpp')
  )
  & cl.exe /nologo /std:c++17 /EHsc /W4 /WX /DNOMINMAX /D_UNICODE /DUNICODE /D_HAS_EXCEPTIONS=0 @sources /Fe:window_geometry_test.exe user32.lib advapi32.lib
  if ($LASTEXITCODE) { throw 'Window geometry test build failed' }
  & .\window_geometry_test.exe
  if ($LASTEXITCODE) { throw 'Window geometry test failed' }
  if ($TitleBar) {
    # Requires an interactive Windows desktop with DWM. The synthetic window
    # is owned, off every monitor and shown without taking focus.
    $sources = @(
      (Join-Path $PSScriptRoot '..\runner\window_geometry.cpp')
      (Join-Path $PSScriptRoot '..\runner\window_title_bar.cpp')
      (Join-Path $PSScriptRoot 'window_title_bar_test.cpp')
    )
    $libs = @('user32.lib', 'advapi32.lib', 'comctl32.lib', 'dwmapi.lib',
              'gdi32.lib', 'ole32.lib', 'oleaut32.lib')
    & cl.exe /nologo /std:c++17 /EHsc /W4 /WX /DNOMINMAX /D_UNICODE /DUNICODE /D_HAS_EXCEPTIONS=0 @sources /Fe:window_title_bar_test.exe @libs
    if ($LASTEXITCODE) { throw 'Window title bar test build failed' }
    & .\window_title_bar_test.exe
    if ($LASTEXITCODE) { throw 'Window title bar test failed' }
  }
} finally {
  Pop-Location
}
