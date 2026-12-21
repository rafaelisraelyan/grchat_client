# Fresh processes with ordinary synthetic rows, no server or account.
# Use local, trusted Profile bundles built from the same probe.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Baseline,
  [Parameter(Mandatory)][string]$Candidate,
  [Parameter(Mandatory)][string]$RustTests,
  [Parameter(Mandatory)][string]$Output,
  [ValidateRange(1,10)][int]$Pairs = 3,
  [switch]$Calibration
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { throw 'Windows with PowerShell 7 is required' }
$roots = @{
  baseline = (Resolve-Path -LiteralPath $Baseline).Path
  candidate = (Resolve-Path -LiteralPath $Candidate).Path
}
$rust = (Resolve-Path -LiteralPath $RustTests).Path
if ([IO.Path]::GetFileName($rust) -notmatch '^grchat_core-[a-f0-9]+\.exe$') { throw 'Use the grchat-core unit test executable' }
$hash = @{ rust = (Get-FileHash -LiteralPath $rust).Hash }
foreach ($label in $roots.Keys) {
  $hash[$label] = (Get-FileHash -LiteralPath (Join-Path $roots[$label] 'data\app.so')).Hash
  $hash["$label-runner"] = (Get-FileHash -LiteralPath (Join-Path $roots[$label] 'grchat_client.exe')).Hash
}
if ($hash.baseline -eq $hash.candidate) { throw 'Identical profiles are not a comparison' }
$folder = [IO.Path]::GetFullPath($Output)
if (Test-Path -LiteralPath $folder) { throw 'Use a new report directory' }
$null = New-Item -ItemType Directory -Path $folder
$summary = Join-Path $folder 'samples.jsonl'

function Test-StorageOverlap {
  return [bool](Get-Process -Name cargo,rustc,MSBuild,cl,link,cmake,flutter_tester,gen_snapshot -ErrorAction SilentlyContinue)
}

function Invoke-StorageProcess([string]$Label,[int]$Pair) {
  $prefix = Join-Path $folder "$Pair-$Label"
  if ($Label -eq 'rust') {
    $exe = $rust
    $arguments = @('--ignored','--exact','protocol::storage_probe::measure_handoff','--nocapture')
    $bundle = Split-Path -Parent $exe
    if ((Get-FileHash -LiteralPath $exe).Hash -ne $hash.rust) { throw 'Test executable changed' }
  } else {
    $bundle = $roots[$Label]
    $exe = Join-Path $bundle 'grchat_client.exe'
    $arguments = @(('"' + $prefix + '.json"'))
    if ((Get-FileHash -LiteralPath (Join-Path $bundle 'data\app.so')).Hash -ne $hash[$Label] -or
        (Get-FileHash -LiteralPath $exe).Hash -ne $hash["$Label-runner"]) { throw 'Profile changed' }
  }
  $overlap = [int](Test-StorageOverlap)
  if (!$Calibration -and $overlap) { throw 'Pause other builds before measuring' }
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $process = Start-Process -FilePath $exe -WorkingDirectory $bundle -WindowStyle Hidden -PassThru -ArgumentList $arguments -RedirectStandardOutput "$prefix.out" -RedirectStandardError "$prefix.err"
  try {
    $cpuUs = 0L
    $rss = 0L
    while (!$process.WaitForExit(200)) {
      if (Test-StorageOverlap) { $overlap++ }
      if ($watch.Elapsed.TotalSeconds -gt 120) {
        Stop-Process -InputObject $process
        throw "Probe timeout for $Label"
      }
      $process.Refresh()
      if (!$process.HasExited) {
        try {
          $cpuUs = [Math]::Max($cpuUs, [long]($process.TotalProcessorTime.Ticks / 10))
          $rss = [Math]::Max($rss, [long]$process.WorkingSet64)
        } catch {
          if (!$process.HasExited) { throw }
        }
      }
    }
    $elapsed = $watch.ElapsedMilliseconds
    if ($process.ExitCode -ne 0) { throw "Probe failed for $Label" }
    if (!$Calibration -and $overlap) { throw 'Overlapping builds detected, repeat the run' }
    if ($Label -eq 'rust') {
      $items = @(Get-Content -LiteralPath "$prefix.out" | Where-Object { $_ -match '^\{"case":"rust-page"' } | ForEach-Object { $_ | ConvertFrom-Json })
      if ($items.Count -ne 10 -or ($items | Where-Object { $_.signed_receive_ns.n -ne 100 })) { throw 'Incomplete Rust sample' }
    } else {
      $items = Get-Content -Raw -LiteralPath "$prefix.json" | ConvertFrom-Json
      if ($items.Count -ne 4 -or $items[0].latency_us.decode.n -ne 40 -or
          ($items[1..3] | Where-Object { $_.latency_us.one_reaction.n -ne 40 })) { throw 'Incomplete Flutter sample' }
    }
    $sample = [ordered]@{
      pair=$Pair
      mode=$Label
      sha256=$hash[$Label]
      calibration=$Calibration.IsPresent
      observed_overlap=$overlap
      wall_ms=$elapsed
      sampled_cpu_us=$cpuUs
      peak_sampled_rss_bytes=$rss
      results=$items
    }
    $sample | ConvertTo-Json -Depth 10 -Compress | Add-Content -LiteralPath $summary -Encoding utf8NoBOM
    Write-Output "pair=$Pair mode=$Label wall_ms=$elapsed overlap=$overlap"
  } finally { $process.Dispose() }
}

for ($pair = 1; $pair -le $Pairs; $pair++) {
  $order = if ($pair % 2 -eq 1) { 'baseline','candidate' } else { 'candidate','baseline' }
  foreach ($label in $order) { Invoke-StorageProcess $label $pair }
  Invoke-StorageProcess 'rust' $pair
}
