#requires -Version 7.3
[CmdletBinding()]
param([Parameter(Mandatory)][string] $Report)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ((Split-Path -Leaf $Report) -notmatch '^run-[0-9a-f]{32}$') { throw 'Unexpected report' }
$rows = @{}
foreach ($line in (Get-Content -LiteralPath "$Report/notes.jsonl")) {
  $row = $line | ConvertFrom-Json
  if ($rows.ContainsKey($row.phase)) { throw 'Duplicate observation' }
  $rows[$row.phase] = $row
}
foreach ($phase in 'start','devices','done') {
  if (!$rows.ContainsKey($phase)) { throw "Missing $phase" }
}
$observedAudio = $rows['start'].os.captureSessions -ge 0
$observedCamera = $rows['done'].os.sensor.PSObject.Properties['status'] -and $rows['done'].os.sensor.starts -gt 0
$checked = 0
$videoCount = 0
if ($rows['devices'].mics -gt 0) {
  foreach ($kind in 'voice','video') {
    if ($kind -eq 'video' -and !$rows['devices'].physical) { continue }
    foreach ($action in 'stop','cancel','failure') {
      $label = "$kind-$action"
      $last = $rows["$label-end"]
      if (!$last -or !$last.cameraFree -or $last.sinks -ne 1) { throw "$label incomplete cleanup" }
      if ($observedAudio -and $last.os.captureSessions -ne 0) { throw "$label audio release not confirmed" }
      if ($action -eq 'failure') {
        if (!$last.rejected -or $last.discardedBytes -ne 0) { throw "$label output failure not exercised" }
      } else {
        $open = $rows["$label-open"]
        if (!$open -or $last.rejected) { throw "$label missing observation" }
        if ($observedAudio -and $open.os.captureSessions -lt 1) { throw "$label missing WASAPI session" }
        if ($kind -eq 'video' -and $observedCamera -and $open.os.sensor.status -ne 'streaming') {
          throw "$label missing streaming event"
        }
      }
      if ($action -eq 'stop' -and (!$last.stopped -or $last.discardedBytes -le 0)) { throw "$label no encoder output" }
      if ($label -eq 'voice-stop' -and !$last.paused) { throw "$label pause not confirmed" }
      if ($kind -eq 'video' -and $observedCamera) {
        $sensor = $last.os.sensor
        if ($sensor.starts -le $videoCount -or $sensor.starts -ne $sensor.stops -or $sensor.errors -ne 0) {
          throw "$label no matched streaming transitions"
        }
        $videoCount = $sensor.starts
      }
      $checked++
    }
  }
}
$media = @(Get-ChildItem -LiteralPath $Report -File -Recurse |
  Where-Object Extension -in '.aac','.wav','.m4a','.mp4','.mov','.webm','.jpg','.png')
if ($media.Count) { throw 'Unexpected media in test output' }
Write-Output "Validated notes lifecycle. cases=$checked audioObserved=$observedAudio cameraObserved=$observedCamera"
