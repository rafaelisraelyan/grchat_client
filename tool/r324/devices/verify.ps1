#requires -Version 7.3
# Validate only the two reports created by run.ps1. Missing hardware is explicit.
[CmdletBinding()]
param([Parameter(Mandatory)][string] $Report)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ((Split-Path -Leaf $Report) -notmatch '^run-[0-9a-f]{32}$') { throw 'Unexpected report' }
$rows = @{}
foreach ($role in 'a','b') {
  foreach ($line in (Get-Content -LiteralPath "$Report/$role.jsonl")) {
    $row = $line | ConvertFrom-Json
    if ($row.role -ne $role) { throw 'Mismatched process role' }
    $key = "$role/$($row.phase)"
    if ($rows.ContainsKey($key)) { throw "Duplicate observation $key" }
    $rows[$key] = $row
  }
}
$failures = [Collections.Generic.List[string]]::new()
function Confirm-Point([string] $key, [hashtable] $fields) {
  if (!$rows.ContainsKey($key)) { $failures.Add("$key missing"); return }
  foreach ($name in $fields.Keys) {
    $field = $rows[$key].PSObject.Properties[$name]
    if ($null -eq $field -or $field.Value -ne $fields[$name]) {
      $failures.Add("$key.$name")
    }
  }
}

foreach ($role in 'a','b') {
  Confirm-Point "$role/start" @{ videoTracks = 0; audioTracks = 0 }
  Confirm-Point "$role/devices" @{}
  Confirm-Point "$role/done" @{ videoTracks = 0; audioTracks = 0 }
}
if ($failures.Count) { throw "Incomplete run $($failures -join ', ')" }
$mic = 'unavailable'
$camera = 'unavailable'
$twoCameras = 'unavailable'
$sensor = 'unobserved'
if ($rows['a/devices'].mics -gt 0) {
  $mic = 'checked'
  Confirm-Point 'a/muted-switch' @{ ok = $true; muted = $true; sawEnabled = $false; allDisabled = $true }
  Confirm-Point 'a/mic-unmuted' @{ muted = $false; enabled = $true }
  Confirm-Point 'a/mic-missing' @{ ok = $false; replaced = 0; allDisabled = $true }
  Confirm-Point 'a/mic-rollback' @{ ok = $false; held = $true; restored = $true; muted = $false }
  Confirm-Point 'a/mic-refusal' @{ ok = $false; allDisabled = $true }
  Confirm-Point 'a/mic-muted-during-replace' @{ ok = $true; muted = $true; sawEnabled = $false; allDisabled = $true }
  Confirm-Point 'a/mic-stale-epoch' @{ ok = $false }
}
if ($rows['a/devices'].physicalCameras -gt 0) {
  $camera = 'checked'
  Confirm-Point 'a/off-selection' @{ ok = $true; off = $true; videoTracks = 0; replaced = 0 }
  Confirm-Point 'a/camera-on' @{ off = $false; videoTracks = 1 }
  Confirm-Point 'b/second-window' @{ cameraFree = $false }
  Confirm-Point 'a/camera-invalid' @{ ok = $false; off = $false; restored = $true; videoTracks = 1 }
  Confirm-Point 'a/camera-off' @{ off = $true; videoTracks = 0 }
  Confirm-Point 'b/after-first' @{ cameraFree = $true }
  Confirm-Point 'b/second-camera-on' @{ off = $false; videoTracks = 1; enabled = $true; sawEnabled = $false }
  Confirm-Point 'b/second-camera-end' @{ videoTracks = 0 }
  Confirm-Point 'a/camera-restore-refusal' @{ ok = $false; off = $true; rejected = $true; videoTracks = 0 }
  Confirm-Point 'a/camera-stale-epoch' @{ off = $true; otherReplacements = 0; videoTracks = 0 }
  Confirm-Point 'a/deferred-camera-missing' @{ accepted = $true; off = $true; videoTracks = 0; attached = $false }
  Confirm-Point 'b/after-deferred-missing' @{ cameraFree = $true }
  Confirm-Point 'a/camera-add-refusal' @{ off = $true; videoTracks = 0 }
  Confirm-Point 'a/camera-replace-refusal' @{ off = $true; rejected = $true; videoTracks = 0 }
  foreach ($phase in 'restore-refusal', 'stale-epoch', 'add-refusal', 'replace-refusal') {
    Confirm-Point "b/after-$phase" @{ cameraFree = $true }
  }
  if ($rows['a/devices'].mics -gt 0) {
    Confirm-Point 'a/closed-before-replace' @{ videoTracks = 0; audioTracks = 0 }
    Confirm-Point 'b/after-pending-close' @{ cameraFree = $true }
    Confirm-Point 'a/replacement-next-call' @{ overlapping = $false; applied = $true; allDisabled = $true; videoTracks = 0 }
  }
  if ($rows['a/devices'].physicalCameras -gt 1) {
    $twoCameras = 'checked'
    Confirm-Point 'a/camera-switch' @{ ok = $true; matched = $true }
  }
  if ($rows.ContainsKey('a/off-selection') -and $rows['a/off-selection'].os.cameraSetOutput -gt 0) {
    $failures.Add('off-selection opened a camera')
  }
}
foreach ($key in 'a/done','b/done') {
  $os = $rows[$key].os
  if ($os.captureSessions -gt 0) { $failures.Add("$key.WASAPI active") }
  if ($os.PSObject.Properties['sensor'] -and $os.sensor.PSObject.Properties['status']) {
    if ($os.sensor.status -eq 'streaming') { $failures.Add("$key.camera streaming") }
    if ($os.sensor.starts -gt 0) {
      $sensor = 'observed'
      if ($os.sensor.errors -gt 0) { $failures.Add("$key.sensor callback error") }
      if ($os.sensor.starts -ne $os.sensor.stops) { $failures.Add("$key.unpaired sensor transitions") }
    }
  }
}
if ($sensor -eq 'observed') {
  if ($rows.ContainsKey('a/deferred-camera-missing') -and $rows.ContainsKey('a/camera-stale-epoch') -and
      $rows['a/deferred-camera-missing'].os.sensor.starts -ne $rows['a/camera-stale-epoch'].os.sensor.starts) {
    $failures.Add('absent named input opened a different camera')
  }
  foreach ($key in 'a/camera-on','a/camera-invalid','a/replace-in-flight','b/second-camera-on') {
    if ($rows.ContainsKey($key) -and $rows[$key].os.sensor.status -ne 'streaming') {
      $failures.Add("$key.no active camera observed")
    }
  }
  foreach ($key in 'a/off-selection','a/camera-off','a/camera-restore-refusal','a/camera-stale-epoch',
                   'a/deferred-camera-missing','a/camera-add-refusal','a/closed-before-replace',
                   'a/camera-replace-refusal','b/second-camera-end') {
    if (!$rows.ContainsKey($key)) { continue }
    $activity = $rows[$key].os.sensor
    if ($activity.status -eq 'streaming' -or $activity.starts -ne $activity.stops) {
      $failures.Add("$key.camera not explicitly stopped")
    }
  }
}
if ($failures.Count) { throw "Capture invariants failed $($failures -join ', ')" }
Write-Output "Validated device lifecycle. mic=$mic camera=$camera secondPhysical=$twoCameras sensor=$sensor"
