#requires -Version 7.3
# Run in a child pwsh session. Requires a warm local Go/Flutter/NuGet cache.
[CmdletBinding()]
param(
  [string] $GoRoot = $env:GOROOT,
  [string] $ModCache = $env:GOMODCACHE,
  [string] $Flutter = 'flutter.bat',
  [switch] $MutedMedia,
  [string] $LiveKit,
  [ValidatePattern('^[0-9a-f]{40}$')] [string] $ProductCommit
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Windows only' }

function Get-RelayFixtureIPv4 {
  $hosts = @(
    foreach ($adapter in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
      if ($adapter.OperationalStatus -ne 'Up' -or
          $adapter.Name -notlike 'vEthernet (*)' -or
          $adapter.Description -notmatch 'Hyper-V') { continue }
      $ipInfo = $adapter.GetIPProperties()
      if ($ipInfo.GatewayAddresses.Count -or @($ipInfo.DnsAddresses | Where-Object AddressFamily -eq 'InterNetwork').Count) { continue }
      $index = $ipInfo.GetIPv4Properties().Index
      foreach ($unicast in $ipInfo.UnicastAddresses) {
        $ip = $unicast.Address
        if ($ip.AddressFamily -ne 'InterNetwork' -or
            $ip.IPAddressToString -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)') { continue }
        $routes = @(Get-NetRoute -InterfaceIndex $index -AddressFamily IPv4 -ErrorAction Stop)
        $own = @($routes | Where-Object {
          $_.DestinationPrefix -eq "$ip/32" -and $_.NextHop -eq '0.0.0.0' -and $_.Protocol -eq 'Local'
        })
        if ($own.Count -eq 1 -and $routes.DestinationPrefix -notcontains '0.0.0.0/0') { $ip.IPAddressToString }
      }
    }
  )
  if ($hosts.Count -ne 1) { throw 'Require one private Hyper-V interface with no gateway and an on-host /32 route' }
  return $hosts[0]
}

$root = (Resolve-Path "$PSScriptRoot/../../..").Path
$base = Join-Path $root 'build/relay324'
$env:GRCHAT_QA_LOCAL_V4 = Get-RelayFixtureIPv4
if ($MutedMedia) {
  $env:GRCHAT_QA_OBSERVER = (Resolve-Path "$PSScriptRoot/../devices/observe.ps1").Path
  $env:GRCHAT_QA_PWSH = (Get-Process -Id $PID).Path
}
$sfu = 'false'
if ($LiveKit) {
  if (-not $MutedMedia) { throw 'LiveKit requires -MutedMedia' }
  $env:GRCHAT_QA_LIVEKIT_EXE = (Resolve-Path -LiteralPath $LiveKit).Path
  $sfu = 'true'
}
$env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
$env:CI = 'true'
$env:GOPROXY = 'off'
$env:GOWORK = 'off'
$env:GOTOOLCHAIN = 'local'
$env:GOCACHE = Join-Path $base 'gocache'
if ($GoRoot) { $env:GOROOT = $GoRoot }
if ($ModCache) { $env:GOMODCACHE = $ModCache }
$go = if ($GoRoot) { Join-Path $GoRoot 'bin/go.exe' } else { 'go.exe' }
$exe = Join-Path $base 'turn-fixture.exe'
$null = New-Item -Path $base -ItemType Directory -Force
Push-Location $PSScriptRoot
try {
  & $go mod verify
  if ($LASTEXITCODE) { throw 'Modules failed validation' }
  & $go test -p 2 -count=1 -v -mod=readonly -timeout=40s .
  if ($LASTEXITCODE) { throw 'Pion control failed' }
  & $go build -p 2 -mod=readonly -trimpath -o $exe .
  if ($LASTEXITCODE) { throw 'Fixture build failed' }
} finally { Pop-Location }

# Isolate all generated files and run the tracked product at the selected commit
# with the explicit integration test overlaid. No local app data or secrets.
$revision = if ($ProductCommit) { $ProductCommit } else { 'HEAD' }
$sha = & git -C $root rev-parse --verify "$revision^{commit}"
if ($LASTEXITCODE -or $sha -notmatch '^[0-9a-f]{40}$') { throw 'Require a Git commit' }
$app = Join-Path $base $sha.Substring(0, 10)
$zip = "$app.zip"
$archivePaths = @(
  'pubspec.yaml', 'pubspec.lock', '.metadata', 'analysis_options.yaml',
  'windows', 'assets', 'lib', 'third_party', 'design/references/launcher'
)
if (-not (Test-Path -LiteralPath "$app/.ready")) {
  if (Test-Path -LiteralPath $app) { throw 'Incomplete source snapshot' }
  & git -C $root archive --format=zip -o $zip $sha -- @archivePaths
  if ($LASTEXITCODE) { throw 'Cannot archive this commit' }
  [IO.Compression.ZipFile]::ExtractToDirectory($zip, $app)
  $sha | Set-Content -LiteralPath "$app/.ready"
}
if ((Get-Content -LiteralPath "$app/.ready" -Raw).Trim() -ne $sha) { throw 'Wrong app snapshot' }
$test = 'integration_test/r324/relay_test.dart'
$null = New-Item -Path "$app/integration_test/r324" -ItemType Directory -Force
Copy-Item -LiteralPath "$root/$test" -Destination "$app/$test" -Force
Copy-Item -LiteralPath "$root/integration_test/r324/sfu.dart" -Destination "$app/integration_test/r324/sfu.dart" -Force
Write-Output "Product commit $sha"
Push-Location $app
try {
  & $Flutter pub get --offline --enforce-lockfile
  if ($LASTEXITCODE) { throw 'Pinned offline Flutter packages unavailable' }
  $media = $MutedMedia.IsPresent.ToString().ToLowerInvariant()
  # Do not record raw plugin logs, endpoints, credentials or SDP.
  & $Flutter test --no-pub --reporter expanded -d windows "--dart-define=GRCHAT_QA_TURN_EXE=$exe" "--dart-define=GRCHAT_QA_MUTED_MEDIA=$media" "--dart-define=GRCHAT_QA_LIVEKIT=$sfu" $test 2>&1 |
    ForEach-Object {
      $line = "$_"
      if ($line -match 'ICE (loopback|virtual|sfu) (udp|tcp) media=(true|false) ') {
        $line.Substring($line.IndexOf('ICE '))
      } elseif ($line -match 'Building Windows application|All tests passed|Some tests failed|Native relay (loopback|virtual|sfu)|relay_test\.dart:\d+|sfu\.dart:\d+|Bad state: (Local SFU verification|The local TURN|Missing |No fresh ICE|Relay-only|Unexpected acceptance)| (error [A-Z]+\d+|CMake Error)') {
        $line
      }
    }
  if ($LASTEXITCODE) { throw 'Flutter native relay matrix failed' }
} finally { Pop-Location }
