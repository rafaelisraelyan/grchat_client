#requires -Version 7.3
param(
  [string]$GoRoot='D:\GRN3\private\go',
  [string]$ModCache='D:\GRN3\private\mods',
  [string]$GoCache='D:\GRN3\private\gocache',
  [string]$NodeModules='D:\GRN3\voice\node_modules'
)
$ErrorActionPreference='Stop'
$env:GOPROXY='off'
$env:GOTOOLCHAIN='local'
$env:GOMODCACHE=$ModCache
$env:GOCACHE=$GoCache
$env:GOROOT=$GoRoot
$env:GOWORK='off'
$go=Join-Path $GoRoot 'bin\go.exe'
$root=(Resolve-Path "$PSScriptRoot/../../..").Path
$dir=Join-Path $root 'build/ice'
New-Item -ItemType Directory -Force $dir | Out-Null
Push-Location $PSScriptRoot
try {
    & $go mod verify
    if ($LASTEXITCODE) {throw 'Module verification failed'}
    # The pinned Go SDK has no ConnectOption for local IP filters. Overlay only
    # a temporary module copy. Leave the SDK cache, server and GRChat untouched.
    $sdk=Join-Path $ModCache 'github.com/livekit/server-sdk-go/v2@v2.20.1'
    $src=Join-Path $sdk 'transport.go'
    if ((Get-FileHash $src).Hash -cne 'D380E2A2C1D170B6A3D4A2494EE7B2D12CBCFB82E95600991C53DBCDDF8B12F2') {
        throw 'Unexpected SDK transport'
    }
    $copy=Join-Path $dir ('sdk-'+[guid]::NewGuid().ToString('N'))
    Copy-Item -LiteralPath $sdk -Destination $copy -Recurse
    $needle='se := webrtc.SettingEngine{}'
    $overlay=@'
se := webrtc.SettingEngine{}
loop := func(ip net.IP) bool { return ip.Equal(net.IPv4(127,0,0,1)) }
se.SetIncludeLoopbackCandidate(true)
se.SetIPFilter(loop)
se.SetRemoteIPFilter(loop)
se.SetNetworkTypes([]webrtc.NetworkType{webrtc.NetworkTypeUDP4})
params.Configuration.ICEServers = nil
'@
    $text=[IO.File]::ReadAllText($src)
    if ($text.Split($needle).Length -ne 2) {throw 'Unexpected transport source layout'}
    $file=Join-Path $copy 'transport.go'
    (Get-Item $file).IsReadOnly=$false
    [IO.File]::WriteAllText($file,$text.Replace($needle,$overlay))
    $mod=Join-Path $dir 'ice.mod'
    Copy-Item -LiteralPath go.mod -Destination $mod
    Copy-Item -LiteralPath go.sum -Destination "$dir/ice.sum"
    & $go mod edit "-modfile=$mod" "-replace=github.com/livekit/server-sdk-go/v2=$copy"
    if ($LASTEXITCODE) {throw 'Failed to prepare fixture module'}
    & $go build "-modfile=$mod" -mod=readonly -o "$dir/peer.exe" .
    if ($LASTEXITCODE) {throw 'Build failed'}
    foreach ($pkg in 'opusscript','livekit-server-sdk','jose','@livekit/protocol','@bufbuild/protobuf') {
        $lock=(Get-Content 'package-lock.json' -Raw | ConvertFrom-Json -AsHashtable).packages["node_modules/$pkg"].version
        if ((Get-Content "$NodeModules/$pkg/package.json" -Raw | ConvertFrom-Json).version -ne $lock) {throw "Unexpected version of $pkg"}
    }
    Get-FileHash "$dir/peer.exe"
} finally {Pop-Location}
