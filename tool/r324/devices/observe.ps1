#requires -Version 7.3
# Private pipe monitor. Report only capture state of the isolated Flutter PID.
param([Parameter(Mandatory)][int] $TargetPid)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows -or -not [Console]::IsInputRedirected -or -not [Console]::IsOutputRedirected) {
  throw 'Windows and private pipes required'
}
$process = Get-Process -Id $TargetPid
$path = $process.Path
if ($path -notmatch '\\build\\(relay324|devices324|notes324)\\[0-9a-f]{10}\\build\\windows\\x64\\runner\\Debug\\grchat_client\.exe$') {
  throw 'Unknown test executable'
}
$regName = $path.Replace('\', '#')
$threshold = $process.StartTime.ToUniversalTime().ToFileTimeUtc()
$consent = 'Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore'
function Get-CaptureUse([string] $device) {
  $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$consent\$device\NonPackaged\$regName")
  if (-not $key) { return 'absent' }
  try {
    $start = [long] $key.GetValue('LastUsedTimeStart', 0)
    $stop = [long] $key.GetValue('LastUsedTimeStop', 0)
    if ($start -lt $threshold) { return 'prior' }
    if ($stop -ge $start) { return 'stopped' }
    if ($stop -eq 0) { return 'active' }
    return 'unknown'
  } finally { $key.Dispose() }
}

Add-Type -Path "$PSScriptRoot/CaptureSessions.cs"
$monitorCamera = $path -match '\\(devices324|notes324)\\'
$sensor = $null
$sensorFailure = $null
if ($monitorCamera) {
  try {
    Add-Type -Path "$PSScriptRoot/SensorActivity.cs"
    $sensor = [GrChat.Lab.SensorActivity]::new($TargetPid)
  } catch {
    $sensorFailure = $_.Exception.GetBaseException().HResult
  }
}
$filter = "*[System[Execution[@ProcessID='$TargetPid'] and (EventID=3 or EventID=7)]]"
try {
  while (-not $process.HasExited) {
    $active = -1
    try { $active = [GrChat.Lab.CaptureSessions]::Active($TargetPid) } catch { $active = -1 }
    $row = [ordered]@{
      captureSessions = $active
      microphone = Get-CaptureUse 'microphone'
      webcam = Get-CaptureUse 'webcam'
    }
    if ($monitorCamera) {
      $row.sensor = if ($sensor) { $sensor.Snapshot() } else { @{ unsupported = $sensorFailure } }
      $events = @(Get-WinEvent -LogName 'Microsoft-Windows-MF-FrameServer/Camera_FrameServer' -FilterXPath $filter -ErrorAction SilentlyContinue |
        Where-Object { $_.TimeCreated.ToUniversalTime().ToFileTimeUtc() -ge $threshold })
      $row.cameraProxyInit = @($events | Where-Object Id -eq 7).Count
      $row.cameraSetOutput = @($events | Where-Object Id -eq 3).Count
    }
    [Console]::Out.WriteLine(($row | ConvertTo-Json -Depth 4 -Compress))
    $command = [Console]::ReadLine()
    if ($command -ne 'sample') { break }
  }
} finally {
  if ($sensor) { $sensor.Dispose() }
}
