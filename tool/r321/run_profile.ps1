#requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Lab,
    [Parameter(Mandatory)][string]$Evidence,
    [ValidateRange(1,50)][int]$Cycles = 10,
    [switch]$AllowPhysicalPreview,
    [switch]$InterruptProbe
)
$ErrorActionPreference = 'Stop'
if (!$AllowPhysicalPreview) { throw 'Preview requires separate owner consent. No recording.' }
if (Test-Path -LiteralPath $Evidence) { throw 'Choose a new evidence directory.' }
$root = (Resolve-Path -LiteralPath $Lab).Path
$out = (New-Item -ItemType Directory -Path $Evidence).FullName
$scratch = (New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('gr321-camera-' + [guid]::NewGuid().ToString('N')))).FullName
$cameraKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam\NonPackaged'
$common = 'D843AC2B2091C8555156CFD99CE2994F5488E8C17B82080C38F1575540F2F07A'
$engine = '6EF56159A88686A05F0A70497C79607882644FCDB477ED9591A3ACB8CB1A5E83'
$plugin = '92F011282E39ED7AAAFCF28F2C944A2B86D356E61FC76DB1551D24DBAA012FF7'
$variants = @{
    base = @('base-runtime', 'C293AD4CB07D3EF3F37DBD3AE56E868AE5579094F94CA4CC45D6D34E27495154', '66BA807A9FF38E47BFF7B25FAB5E868CE219A6370217F81841F0E530136A0A07')
    lease = @('lease-runtime', $plugin, '3F9EFBF40BE8221CF9D1A5D3AEBF79DCEA9358B3AA0F077A671A003C198A376B')
    reopen = @('reopen\lease-runtime', $plugin, '3170F9D77BFB160C238BE20740C752573B545E9A6D6C8BEDF95E6BC9723E00F2')
}
function Get-LabState {
    $file = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Caddy\autosave.json'
    [ordered]@{
        caddy = if (Test-Path -LiteralPath $file) { (Get-FileHash -LiteralPath $file).Hash } else { 'absent' }
        services = @(Get-Process caddy,livekit-server,grchat_client -ErrorAction SilentlyContinue | Select-Object ProcessName,Id)
        ports = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners().Port |
            Where-Object { $_ -in 8443,7880,7881,7443 } | Sort-Object -Unique)
    }
}

function Invoke-CameraSample([string]$Variant,[string]$Tag,[int]$Count,[switch]$Interrupt) {
    $spec = $variants[$Variant]
    $folder = Join-Path $root $spec[0]
    $exe = Join-Path $folder 'grchat_client.exe'
    $expected = @{
        'grchat_client.exe'=$common
        'flutter_windows.dll'=$engine
        'camera_windows_plugin.dll'=$spec[1]
        'data\app.so'=$spec[2]
    }
    foreach ($item in $expected.Keys) {
        if ((Get-FileHash -LiteralPath (Join-Path $folder $item)).Hash -ne $expected[$item]) {
            throw "Probe hash mismatch $Variant $item"
        }
    }
    $before = Get-LabState
    if ($before.services.ProcessName -contains 'grchat_client') { throw 'Another GRChat process is running' }
    $profileDir = (New-Item -ItemType Directory -Path "$scratch\$Tag-profile").FullName
    $temp = if ($Tag -eq 'after-interruption') { "$scratch\interrupted-lease-profile" } else { $profileDir }
    $rows = "$out\$Tag.cycles.jsonl"
    $launch = @{
        FilePath = $exe
        WorkingDirectory = $folder
        WindowStyle = 'Hidden'
        PassThru = $true
        RedirectStandardOutput = "$profileDir\stdout.log"
        RedirectStandardError = "$profileDir\stderr.log"
        Environment = @{
            TEMP=$temp; TMP=$temp; USERPROFILE=$profileDir; APPDATA=$profileDir; LOCALAPPDATA=$profileDir
            GRCHAT_CAMERA_PROBE_RESULT=$rows
            GRCHAT_CAMERA_PROBE_COUNT=[string]$Count
            GRCHAT_ISOLATED_STARTUP_CHECK='1'
        }
    }
    if ($Variant -eq 'reopen') { $launch.ArgumentList='challenge' }
    $resource = [Collections.Generic.List[object]]::new()
    $started = [DateTime]::UtcNow
    $deadline = $started.AddSeconds(35 + ($Count * 8))
    $key = Join-Path $cameraKey ($exe.Replace('\','#'))
    $next = $started
    $scans = 0
    $external = 0
    $killed = $false
    $process = Start-Process @launch
    try {
        while (!$process.WaitForExit(70)) {
            if ([DateTime]::UtcNow -gt $deadline) { throw "Timeout for $Tag" }
            $process.Refresh()
            if ($process.HasExited) { break }
            $resource.Add([ordered]@{
                utc = [DateTime]::UtcNow.ToString('o')
                handles = $process.HandleCount
                threads = $process.Threads.Count
                rss_bytes = $process.WorkingSet64
                private_bytes = $process.PrivateMemorySize64
            })
            if ([DateTime]::UtcNow -ge $next) {
                $scans++
                $ids = @(Get-Process grchat_client -ErrorAction SilentlyContinue |
                    Where-Object Path -EQ $exe | Select-Object -ExpandProperty Id)
                foreach ($line in (& "$env:SystemRoot\System32\netstat.exe" -ano)) {
                    $s = $line.Trim() -split '\s+'
                    if ($s[0] -in 'TCP','UDP' -and [int]$s[-1] -in $ids -and
                        ($s[1] -notmatch '^(127\.|\[::1\])' -or
                        ($s[0] -eq 'TCP' -and $s[2] -notmatch '^(127\.|\[::1\]|0\.0\.0\.0:0|\[::\]:0)'))) {
                        $external++
                    }
                }
                if ($external) { throw 'Unexpected network activity' }
                $next = [DateTime]::UtcNow.AddSeconds(1)
            }
            if ($Interrupt -and (Test-Path -LiteralPath $rows) -and (Get-Item -LiteralPath $rows).Length -gt 0) {
                # Terminate only our own probe during a subsequent cycle.
                Start-Sleep -Milliseconds 310
                if (!$process.HasExited -and $process.Path -eq $exe) {
                    $process.Kill()
                    $process.WaitForExit()
                    $killed = $true
                }
                break
            }
        }
        if ($Interrupt -and !$killed) { throw 'Did not reach interrupt point' }
        if (!$Interrupt -and $process.ExitCode) { throw "Unexpected exit in $Tag" }
    } finally {
        if (!$process.HasExited -and $process.Path -eq $exe) {
            $process.Kill()
            $process.WaitForExit()
        }
        Start-Sleep -Milliseconds 500
        $after = Get-LabState
        $consent = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        [ordered]@{
            variant=$Variant; hashes=$expected; started_utc=$started; pid=$process.Id
            cycles_requested=$Count; exit_code=$process.ExitCode
            status=if ($killed) {'interrupted'} elseif (!$process.ExitCode) {'completed'} else {'failed'}
            before=$before; after=$after; sockets_scans=$scans; non_loopback=$external
            consent=@{
                lastStart=$consent.LastUsedTimeStart; lastStop=$consent.LastUsedTimeStop
                stopped_after_this_start=($consent.LastUsedTimeStart -ge $started.ToFileTimeUtc() -and
                    $consent.LastUsedTimeStop -gt $consent.LastUsedTimeStart)
            }
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath "$out\$Tag.run.json"
        ConvertTo-Json -InputObject $resource.ToArray() -Depth 3 | Set-Content -LiteralPath "$out\$Tag.resources.json"
        $process.Dispose()
    }
    if ($before.caddy -ne $after.caddy) { throw 'Caddy state changed' }
    if (!$Interrupt) {
        $completed = @(Get-Content -LiteralPath $rows | ForEach-Object { $_ | ConvertFrom-Json })
        if ($completed.Count -ne $Count -or $completed.video_frames_seen -contains $false -or
            $completed.content_written -contains $true) { throw 'Incomplete preview' }
    }
    Write-Output "$Tag completed"
}

Invoke-CameraSample 'base' 'abba-1-base' $Cycles
Invoke-CameraSample 'lease' 'abba-2-lease' $Cycles
Invoke-CameraSample 'lease' 'abba-3-lease' $Cycles
Invoke-CameraSample 'base' 'abba-4-base' $Cycles
Invoke-CameraSample 'reopen' 'challenge-lease' 3
if ($InterruptProbe) {
    Invoke-CameraSample 'lease' 'interrupted-lease' 5 -Interrupt
    Invoke-CameraSample 'reopen' 'after-interruption' 1
}
