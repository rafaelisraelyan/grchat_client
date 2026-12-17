#requires -Version 7.5
param([Parameter(Mandatory)][string]$RunRoot)
$ErrorActionPreference = 'Stop'
$client = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../..')).Path
$root = [IO.Path]::GetFullPath($RunRoot)
if (Test-Path -LiteralPath $root) { throw 'Choose a new synthetic run directory' }
New-Item -ItemType Directory -Path $root | Out-Null
Set-Content -LiteralPath "$root/r31-synthetic.marker" -Value 'disposable synthetic fixture'
$flutter = 'C:/src/flutter'
$env:FLUTTER_ROOT = $flutter
$env:FLUTTER_SUPPRESS_ANALYTICS='true'
$env:DART_SUPPRESS_ANALYTICS='true'
$dart = "$flutter/bin/cache/dart-sdk/bin/dart.exe"
$snapshot = "$flutter/bin/cache/flutter_tools.snapshot"

function Start-PendingTest([string]$mode) {
    $args = @('"'+$snapshot+'"', 'test', '--no-pub', 'test/fixtures/r31_pending_process.dart',
              '"--dart-define=GRCHAT_R31_PENDING_ROOT='+$root+'"', "--dart-define=GRCHAT_R31_PENDING_MODE=$mode")
    Start-Process -FilePath $dart -ArgumentList $args -WorkingDirectory $client -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput "$root/$mode.log" -RedirectStandardError "$root/$mode.stderr.log"
}

function Wait-PendingTest($process, [string]$mode) {
    if (!$process.WaitForExit(60000)) { throw "$mode timeout" }
    if ($process.ExitCode -ne 0 -or !(Test-Path -LiteralPath "$root/$mode.ok")) { throw "$mode failed" }
}

$holder = Start-PendingTest 'holder'
$contender = $recover = $null
try {
    $limit = [DateTime]::UtcNow.AddSeconds(55)
    while (!(Test-Path -LiteralPath "$root/holder.pid")) {
        if ($holder.HasExited -or [DateTime]::UtcNow -gt $limit) { throw 'Holder did not reach its write barrier' }
        Start-Sleep -Milliseconds 100
    }
    $holderPid = [int](Get-Content -LiteralPath "$root/holder.pid" -Raw)
    $candidate = Get-Process -Id $holderPid
    $parent = $holderPid
    for ($i=0; $i -lt 5 -and $parent -ne $holder.Id; $i++) {
        $entry = Get-CimInstance Win32_Process -Filter "ProcessId=$parent"
        if (!$entry) { break }
        "$($entry.Name) $($entry.ProcessId) parent=$($entry.ParentProcessId) runner=$($holder.Id)" |
            Add-Content -LiteralPath "$root/lineage.log"
        $parent = $entry.ParentProcessId
    }
    if ($candidate.ProcessName -ne 'flutter_tester' -or $parent -ne $holder.Id -or $holder.HasExited) {
        throw 'Unexpected holder process'
    }
    $engine = $candidate
    $contender = Start-PendingTest 'contender'
    Wait-PendingTest $contender 'contender'
    if ($holder.HasExited) { throw 'Holder exited before the contention check' }
    Stop-Process -InputObject $engine
    if (!$holder.WaitForExit(30000)) { throw 'Stopped holder did not exit' }
    # Advance only the age of this synthetic receipt. Never change the system clock.
    $path = Join-Path $root 'pending-operations/journal.json'
    $journal = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json -AsHashtable -DateKind String
    if ($journal.Count -ne 1) {throw 'Expected one pending operation'}
    $key = @($journal.Keys)[0]
    if ($journal[$key][0] -ne 'new-id-holder') {throw 'Unexpected request ID'}
    $journal[$key][1] = '2000-01-01T00:00:00.000Z'
    $journal | ConvertTo-Json | Set-Content -LiteralPath $path -Encoding utf8NoBOM
    $recover = Start-PendingTest 'recover'
    Wait-PendingTest $recover 'recover'
    [ordered]@{
        holder = $holderPid
        contender = [int](Get-Content -LiteralPath "$root/contender.ok" -Raw)
        recovery = [int](Get-Content -LiteralPath "$root/recover.ok" -Raw)
        result = 'same journal, contender blocked, holder terminated, old receipt (synthetic 2000-01-01) kept its ID'
    } | ConvertTo-Json | Set-Content -LiteralPath "$root/process-result.json" -Encoding utf8NoBOM
    Get-Content -LiteralPath "$root/process-result.json"
} finally {
    foreach ($process in @($engine, $holder, $contender, $recover)) {
        if ($process -and !$process.HasExited) { Stop-Process -InputObject $process }
    }
}
