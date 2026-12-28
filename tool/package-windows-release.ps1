#requires -Version 7.3
param(
    [Parameter(Mandatory)][string]$Destination,
    [string]$Flutter = 'flutter.bat',
    [ValidateSet('Standard', 'Demo', 'Research')][string[]]$Flavor = @('Standard', 'Demo'),
    [switch]$Offline
)

$ErrorActionPreference = 'Stop'
$source = Split-Path -Parent $PSScriptRoot
$output = [IO.Path]::GetFullPath($Destination)
if (Test-Path -LiteralPath $output) { throw 'Choose a new package directory' }
if ($output.StartsWith($source + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Package outside the source checkout'
}
New-Item -ItemType Directory -Path $output | Out-Null

Push-Location -LiteralPath $source
try {
    $head = git rev-parse HEAD
    if ($LASTEXITCODE -ne 0) { throw 'Unable to resolve source revision' }
    $changed = @(git status --porcelain --untracked-files=normal)
    if ($LASTEXITCODE -ne 0 -or $changed.Count) { throw 'Use an exact, clean Git checkout' }
    $versionLine = Select-String -LiteralPath 'pubspec.yaml' -Pattern '^version: ((\d+)\.(\d+)\.(\d+)(?:-[0-9A-Za-z.-]+)?\+(\d+))$'
    if (!$versionLine) { throw 'Windows packaging requires a version with a numeric build suffix' }
    $parts = $versionLine.Matches[0].Groups
    $version = $parts[1].Value
    $expectedPe = @($parts[2].Value, $parts[3].Value, $parts[4].Value, $parts[5].Value)
    $pub = @('pub', 'get', '--enforce-lockfile')
    if ($Offline) { $pub += '--offline' }
    & $Flutter @pub *> (Join-Path $output 'pub.log')
    if ($LASTEXITCODE -ne 0) { throw 'Unable to resolve the locked Flutter dependencies' }

    foreach ($name in $Flavor) {
        $demo = $name -eq 'Demo'
        $target = if ($demo) { 'tool/redesign_demo.dart' } else { 'lib/main.dart' }
        $options = @('build', 'windows', '--release', '--no-pub', '-t', $target)
        if ($demo) { $options += '--dart-define=GRCHAT_ATLAS31_DEMO=true' }
        if ($name -eq 'Research') { $options += '--dart-define=GRCHAT_EXPERIMENTAL_MLS=true' }
        & $Flutter @options *> (Join-Path $output "windows-$name.log")
        if ($LASTEXITCODE -ne 0) { throw "Windows $name Release build failed" }

        $bundle = Join-Path $output $name
        New-Item -ItemType Directory -Path $bundle | Out-Null
        Get-ChildItem -LiteralPath 'build/windows/x64/runner/Release' -File -Recurse |
            Where-Object Extension -NotIn '.exp', '.lib', '.pdb' |
            ForEach-Object {
                $relative = [IO.Path]::GetRelativePath((Join-Path $source 'build/windows/x64/runner/Release'), $_.FullName)
                $file = Join-Path $bundle $relative
                New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file) | Out-Null
                Copy-Item -LiteralPath $_.FullName -Destination $file
            }
        if ($demo) {
            Copy-Item -LiteralPath 'tool/redesign_media' -Destination (Join-Path $bundle 'demo-media') -Recurse
        }
        Copy-Item -Path 'third_party/openmls/OPENMLS_*' -Destination $bundle
        $required = @(
            'grchat_client.exe', 'flutter_windows.dll', 'camera_windows_plugin.dll',
            'flutter_webrtc_plugin.dll', 'libwebrtc.dll', 'livekit_client_plugin.dll',
            'openmls_frb.dll', 'data/app.so', 'data/icudtl.dat',
            'data/flutter_assets/AssetManifest.bin', 'data/flutter_assets/NOTICES.Z',
            'OPENMLS_LICENSE.txt', 'OPENMLS_THIRD_PARTY_NOTICES.txt', 'OPENMLS_SOURCES.md'
        )
        $nativeManifest = Get-Content -LiteralPath (Join-Path $bundle 'data/flutter_assets/NativeAssetsManifest.json') -Raw | ConvertFrom-Json
        $assets = $nativeManifest.'native-assets'.windows_x64.PSObject.Properties
        foreach ($asset in $assets) {
            $location = $asset.Value
            if ($location[0] -eq 'absolute') {
                $dll = $location[1]
                if (!$dll -or [IO.Path]::GetFileName($dll) -ne $dll) {
                    throw "Unexpected Windows native asset location for $($asset.Name)"
                }
                $required += $dll
            }
        }
        if ($demo) { $required += @('demo-media/route.mp4', 'demo-media/radio.m4a') }
        foreach ($path in $required) {
            $item = Get-Item -LiteralPath (Join-Path $bundle $path)
            if ($item.PSIsContainer -or $item.Length -eq 0) { throw "Missing release file: $path" }
        }
        $pe = (Get-Item -LiteralPath (Join-Path $bundle 'grchat_client.exe')).VersionInfo
        $actualPe = @($pe.FileMajorPart, $pe.FileMinorPart, $pe.FileBuildPart, $pe.FilePrivatePart)
        if ($pe.ProductVersion -cne $version -or ($actualPe -join '.') -ne ($expectedPe -join '.')) {
            throw "PE ProductVersion mismatch: $($pe.ProductVersion), expected $version"
        }

        $files = @(Get-ChildItem -LiteralPath $bundle -File -Recurse | Sort-Object FullName | ForEach-Object {
            [ordered]@{
                path = [IO.Path]::GetRelativePath($bundle, $_.FullName).Replace('\', '/')
                bytes = $_.Length
                sha256 = (Get-FileHash -LiteralPath $_.FullName).Hash.ToLowerInvariant()
            }
        })
        [ordered]@{
            git_sha = $head
            mode = 'Release'
            flavor = $name
            experimental_mls = ($name -eq 'Research')
            target = $target
            version = $version
            pe_version = $actualPe -join '.'
            files = $files
        } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $bundle 'build-manifest.json') -Encoding utf8NoBOM
        $zip = Join-Path $output "GRChat-$version-Windows-$name.zip"
        [IO.Compression.ZipFile]::CreateFromDirectory($bundle, $zip, [IO.Compression.CompressionLevel]::Optimal, $false)
        $archive = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            if ($archive.Entries.Count -ne ($files.Count + 1)) { throw 'ZIP entry count mismatch' }
            foreach ($file in $files) {
                $entry = $archive.GetEntry($file.path)
                if ($null -eq $entry -or $entry.Length -ne $file.bytes) { throw "ZIP mismatch: $($file.path)" }
                $stream = $entry.Open()
                try { $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($stream)) }
                finally { $stream.Dispose() }
                if ($hash -ne $file.sha256) { throw "ZIP checksum mismatch: $($file.path)" }
            }
        } finally { $archive.Dispose() }
        $sha = (Get-FileHash -LiteralPath $zip).Hash.ToLowerInvariant()
        "$sha  $(Split-Path -Leaf $zip)" | Set-Content -LiteralPath "$zip.sha256" -Encoding ascii
    }
} finally {
    Pop-Location
}
