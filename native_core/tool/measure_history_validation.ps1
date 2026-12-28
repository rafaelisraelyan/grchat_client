# Windows PowerShell 7.4+. Use a trusted lab-profile unit test executable.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$RustTests,
  [Parameter(Mandatory)][string]$Output,
  [ValidateRange(1,10)][int]$Pairs = 3,
  [switch]$Calibration
)
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $PSVersionTable.PSVersion -lt [version]'7.4') { throw 'Windows with PowerShell 7.4+ is required' }
$exe = (Resolve-Path -LiteralPath $RustTests).Path
if ([IO.Path]::GetFileName($exe) -notmatch '^grchat_core-[a-f0-9]+\.exe$') { throw 'Use the grchat-core unit tests' }
$hash = (Get-FileHash -LiteralPath $exe).Hash
$folder = [IO.Path]::GetFullPath($Output)
if (Test-Path -LiteralPath $folder) { throw 'Choose a new report directory' }
$null = New-Item -ItemType Directory -Path $folder
$summary = Join-Path $folder 'samples.jsonl'

function Test-ValidationOverlap {
  return [bool](Get-Process -Name cargo,rustc,MSBuild,cl,link,cmake,flutter_tester,gen_snapshot,javac -ErrorAction SilentlyContinue)
}

function Invoke-ValidationSample([int]$Pair, [string]$Group, [string]$Mode) {
  $prefix = Join-Path $folder "$Pair-$Group-$Mode"
  $arguments = @('--ignored','--exact','sync::history::probe::measure_validation','--nocapture')
  $environment = @{ GRCHAT_HISTORY_SAMPLE=$Mode; GRCHAT_HISTORY_GROUP=$Group }
  $overlap = [int](Test-ValidationOverlap)
  if (!$Calibration -and $overlap) { throw 'A concurrent build is active' }
  $watch = [Diagnostics.Stopwatch]::StartNew()
  $process = Start-Process -FilePath $exe -ArgumentList $arguments -WindowStyle Hidden -PassThru -Environment $environment -RedirectStandardOutput "$prefix.out" -RedirectStandardError "$prefix.err"
  try {
    $rss = 0L
    $cpuUs = 0L
    while (!$process.WaitForExit(20)) {
      if ($watch.Elapsed.TotalSeconds -gt 90) {
        Stop-Process -InputObject $process
        throw 'Probe timeout'
      }
      if (Test-ValidationOverlap) { $overlap++ }
      try {
        $process.Refresh()
        $cpuUs = [Math]::Max($cpuUs, [long]($process.TotalProcessorTime.Ticks / 10))
        $rss = [Math]::Max($rss, [long]$process.WorkingSet64)
      } catch {
        if (!$process.HasExited) { throw }
      }
    }
    $process.WaitForExit()
    $elapsed = $watch.ElapsedMilliseconds
    if ($process.ExitCode -ne 0) { throw 'Rust validation probe failed' }
    if (!$Calibration -and $overlap) { throw 'Concurrent build detected' }
    $rows = @(Get-Content -LiteralPath "$prefix.out" | Where-Object { $_ -match '^\{"' } | ForEach-Object { $_ | ConvertFrom-Json })
    $expected = if ($Group -eq 'valid') { 5 } else { 3 }
    if ($rows.Count -ne $expected -or ($rows | Where-Object { $_.mode -ne $Mode -or $_.n -ne 4000 -or $_.case -ne 'history-validation' })) {
      throw 'Invalid sample set'
    }
    $sample = [ordered]@{
      pair=$Pair
      group=$Group
      mode=$Mode
      sha256=$hash
      calibration=$Calibration.IsPresent
      observed_overlap=$overlap
      wall_ms=$elapsed
      sampled_cpu_us=$cpuUs
      peak_sampled_rss_bytes=$rss
      results=$rows
    }
    $sample | ConvertTo-Json -Depth 8 -Compress | Add-Content -LiteralPath $summary -Encoding utf8NoBOM
    Write-Output "pair=$Pair group=$Group mode=$Mode wall_ms=$elapsed cpu_us=$cpuUs rss=$rss overlap=$overlap"
  } finally { $process.Dispose() }
}

for ($pair = 1; $pair -le $Pairs; $pair++) {
  $order = if ($pair % 2 -eq 1) { 'legacy','bounded' } else { 'bounded','legacy' }
  foreach ($group in @('valid','excess')) {
    foreach ($mode in $order) { Invoke-ValidationSample $pair $group $mode }
  }
}
