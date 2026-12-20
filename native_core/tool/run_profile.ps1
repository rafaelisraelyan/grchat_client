# Separate command so qualification can wait for an idle build machine.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Stage,
  [Parameter(Mandatory)][string]$Fixture,
  [ValidateRange(1,10)][int]$Pairs = 3,
  [switch]$Calibration
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { throw 'Windows PowerShell 7 is required' }
$stage = (Resolve-Path -LiteralPath $Stage).Path
$descriptor = (Resolve-Path -LiteralPath $Fixture).Path
$fixtureDir = Split-Path -Parent $descriptor
$public = Get-Content -Raw -LiteralPath $descriptor | ConvertFrom-Json
if ($public.serverSha -cnotmatch '^[0-9a-f]{40}$' -or
    (Test-Path -LiteralPath (Join-Path $fixtureDir 'stopped.txt'))) { throw 'Inactive fixture' }
$bundle = Join-Path $stage 'build\windows\x64\runner\Profile'
$exe = Join-Path $bundle 'grchat_client.exe'
$manifest = Join-Path $stage 'profile-inputs.json'
$inputs = Get-Content -Raw -LiteralPath $manifest | ConvertFrom-Json -AsHashtable
if ((Get-FileHash -LiteralPath (Join-Path $bundle 'grchat_bridge.dll')).Hash -cne $inputs.sha256['lab/grchat_bridge.dll'] -or
    (Get-FileHash -LiteralPath (Join-Path $bundle 'data\app.so')).Hash -cne $inputs.sha256['profile/app.so']) {
  throw 'Profile inputs no longer match their manifest'
}
$tag = if ($Calibration) { 'calibration-' } else { 'measure-' }
$run = Join-Path $stage ($tag + [Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $run
Write-Output "PROFILE_RESULT=$run"

function Get-ProfileDistribution([long[]]$Values) {
  $values = @($Values | Sort-Object)
  if ($values.Count -eq 0) { throw 'Empty sample' }
  return [ordered]@{
    n = $values.Count
    p50 = $values[[Math]::Ceiling($values.Count * 0.50) - 1]
    p95 = $values[[Math]::Ceiling($values.Count * 0.95) - 1]
    p99 = $values[[Math]::Ceiling($values.Count * 0.99) - 1]
    max = $values[-1]
  }
}

function Test-ProfileBuild {
  # MSBuild retains idle node-reuse processes for minutes after a build.
  # Count actual compilers and test workers. Avoid process argument lists.
  [bool](@(Get-Process -Name cargo,rustc,link,cl,cmake,flutter_tester,gen_snapshot -ErrorAction SilentlyContinue).Count)
}

$results = @()
$start = [DateTime]::UtcNow
$overlap = 0
for ($index = 1; $index -le $Pairs; $index++) {
  $order = if ($index % 2 -eq 1) { 'dart','rust' } else { 'rust','dart' }
  foreach ($mode in $order) {
    if (!$Calibration -and (Test-ProfileBuild)) { throw 'Concurrent build or tests detected. Run again after they stop.' }
    $output = Join-Path $run "$index-$mode.json"
    $process = Start-Process -FilePath $exe -WorkingDirectory $bundle -WindowStyle Hidden -PassThru -ArgumentList @(
      $mode, ('"' + $fixtureDir + '"'), ('"' + $output + '"')) -RedirectStandardOutput (Join-Path $run "$index-$mode.out") -RedirectStandardError (Join-Path $run "$index-$mode.err")
    try {
      $until = [DateTime]::UtcNow.AddSeconds(90)
      while (!$process.WaitForExit(500)) {
        if (Test-ProfileBuild) { $overlap++ }
        if ([DateTime]::UtcNow -gt $until) {
          Stop-Process -InputObject $process
          throw "Profile timeout for $index / $mode"
        }
      }
      if ($process.ExitCode -ne 0) { throw "Profile failed for $index / $mode. See local phase in $output" }
      $result = Get-Content -Raw -LiteralPath $output | ConvertFrom-Json
      if ($result.server -cne $public.serverSha -or $result.mode -cne $mode -or $result.ui_errors -ne 0 -or
        $result.errors -ne 0 -or $result.verified_files -ne 2 -or $result.cancel_after_bytes -ne 393216 -or
        $result.connections -ne 2) { throw "Invalid profile output for $index / $mode" }
      $results += $result
      Write-Output "PROFILE_PASS=$index/$mode frames=$($result.ui_us.Count)"
    } finally { $process.Dispose() }
  }
}

$summary = [ordered]@{
  base = $inputs.base
  inputs_sha256 = (Get-FileHash -LiteralPath $manifest).Hash
  server = $public.serverSha
  start_utc = $start.ToString('O')
  end_utc = [DateTime]::UtcNow.ToString('O')
  overlap_samples = $overlap
  calibration = [bool]$Calibration
  pairs = $Pairs
}
foreach ($mode in 'dart','rust') {
  $subset = @($results | Where-Object mode -eq $mode)
  $group = [ordered]@{}
  foreach ($metric in 'ui_us','raster_us','span_us','ping_us','page_us','push_us','download_us','recovery_us','process_cpu_us','duration_us','network_us','rss_samples_bytes','tls_client_rx_bytes','tls_client_tx_bytes','download_callbacks') {
    $values = @($subset | ForEach-Object { $_.$metric })
    $stats = Get-ProfileDistribution $values
    if ($metric -in 'ui_us','raster_us','span_us') {
      $stats.over_16_67_ms = @($values | Where-Object { $_ -gt 16667 }).Count
    }
    $group[$metric] = $stats
  }
  $group.miB_per_sec = [Math]::Round((($subset.download_bytes | Measure-Object -Sum).Sum / 1MB) /
    (($subset.download_us | Measure-Object -Sum).Sum / 1000000), 3)
  $group.generation_10000_calls_median_us = Get-ProfileDistribution @($subset | ForEach-Object { $_.socket_generation_batch_us.p50 })
  $summary[$mode] = $group
}
$summary | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $run 'summary.json') -Encoding utf8NoBOM
if (!$Calibration -and $overlap -ne 0) { throw 'Overlapping compilation detected, samples are diagnostic only' }
Write-Output "PROFILE_SUMMARY=$run\summary.json"
