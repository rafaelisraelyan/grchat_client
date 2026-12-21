#requires -Version 7.5
param(
  [Parameter(Mandatory)][string]$Work,
  [Parameter(Mandatory)][string]$LegacyDirectory,
  [Parameter(Mandatory)][string]$Demo111,
  [Parameter(Mandatory)][string]$Synthetic112,
  [Parameter(Mandatory)][string]$SyntheticDigest
)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath($Work)
if(Test-Path -LiteralPath $root){ throw 'Use an empty, new path' }
if($SyntheticDigest -notmatch '^[a-fA-F0-9]{64}$' -or
   (Get-FileHash -LiteralPath $Synthetic112).Hash -ne $SyntheticDigest){throw 'Mismatch in locally built Demo'}
$repo=(Resolve-Path "$PSScriptRoot/../..").Path
$dest="$root\Тест GRChat"
$entry="$dest\grchat_client.exe"
$env:FLUTTER_ROOT='C:\src\flutter'
$env:DART_SUPPRESS_ANALYTICS='true'
$env:FLUTTER_SUPPRESS_ANALYTICS='true'
New-Item -ItemType Directory -Path $root,"$root/temp","$root/profile","$root/first","$root/interrupted","$root/second" | Out-Null
[IO.File]::WriteAllText("$root/disposable.marker",'GRCHAT-DEMO')
$exe="$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
$profilePath="$root/profile/prefs.json"
[IO.File]::WriteAllText($profilePath,'{"synthetic":"r321","draft":"preserve","theme":"dark"}')
$profileHash=(Get-FileHash -LiteralPath $profilePath).Hash
$overrides=@{TEMP="$root/temp";TMP="$root/temp";APPDATA="$root/profile";LOCALAPPDATA="$root/profile";USERPROFILE="$root/profile"}
function Get-LabProcesses {
  Get-Process -Name grchat_client -ErrorAction SilentlyContinue | Where-Object {$_.Path -eq $entry}
}
function Save-LabState([string]$name) {
  $cfg=Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Caddy\autosave.json'
  $ports=[Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners()
  [ordered]@{
    utc=[DateTime]::UtcNow
    caddy=if(Test-Path -LiteralPath $cfg){(Get-FileHash -LiteralPath $cfg).Hash}else{'absent'}
    ports=@($ports.Port | Where-Object {$_ -in @(7443,7880,7881,8443,5432)}|Sort-Object -Unique)
    testProcesses=@(Get-LabProcesses | Select-Object -ExpandProperty Id)
    profile=(Get-FileHash -LiteralPath $profilePath).Hash
  } | ConvertTo-Json | Set-Content -LiteralPath "$root/$name.json"
}
function Stop-LabWindows {
  foreach($window in Get-LabProcesses) {
    if (!$window.CloseMainWindow() -or !$window.WaitForExit(6000)) {
      if(!$window.HasExited -and $window.Path -eq $entry){Stop-Process -InputObject $window; $window.WaitForExit()}
    }
  }
}
function Confirm-Installed([string]$version,[switch]$Window) {
  $file=Get-Item -LiteralPath $entry
  if ($file.VersionInfo.ProductVersion -cne $version){throw "Wrong active version, expected $version"}
  if ((Get-FileHash -LiteralPath $profilePath).Hash -ne $profileHash){throw 'Synthetic profile was changed'}
  $app=@(Get-LabProcesses)
  if($Window -and ($app.Count -ne 1 -or $app[0].MainWindowHandle -eq 0)){throw "No Demo window for $version"}
  [ordered]@{utc=[DateTime]::UtcNow;PE=$version;sha256=(Get-FileHash -LiteralPath $entry).Hash;window=[bool]$Window;profile=$profileHash} |
    ConvertTo-Json -Compress | Add-Content -LiteralPath "$root/sequence.jsonl"
}
function Invoke-LabUpdater([string]$id,[string]$mode) {
  $launch=@{FilePath=$exe;WorkingDirectory="$root/$id";PassThru=$true;WindowStyle='Hidden';Environment=$overrides}
  $script=if($mode -eq 'interrupt'){'pause.ps1'}else{'apply.ps1'}
  $argv=@('-NoProfile','-ExecutionPolicy','RemoteSigned','-File',$script)
  if($mode -in @('StageOnly','Recover')){$argv+="-$mode"}
  if ($mode -in @('Activate','interrupt')) {
    # Model the app's one-shot approval after staging the isolated lab bundle.
    $approval = [IO.File]::Open("$root/$id/activation.ok",'CreateNew','Write','None')
    $approval.Dispose()
  }
  Save-LabState "$id-$mode-before"
  try{
    $job=Start-Process @launch -ArgumentList $argv
    if($mode -eq 'interrupt'){
      $timer=[Diagnostics.Stopwatch]::StartNew()
      while(!(Test-Path -LiteralPath "$root/$id/paused")){
        if($job.HasExited -or $timer.Elapsed.TotalSeconds -gt 50){throw 'No interruption barrier'}
        Start-Sleep -Milliseconds 80
      }
      if((Test-Path -LiteralPath $dest) -or !(Test-Path -LiteralPath "$dest.grchat-backup-$id\grchat_client.exe")){throw 'Wrong phase at interruption'}
      Stop-Process -InputObject $job
      if(!$job.WaitForExit(10000)){throw 'Updater did not exit'}
      "Interrupted PID $($job.Id) after move to backup" | Set-Content -LiteralPath "$root/interruption.log"
      return
    }
    if(!$job.WaitForExit(85000) -or $job.ExitCode){throw "Update failed: $id/$mode"}
  } finally {Save-LabState "$id-$mode-after"}
}
Save-LabState 'before'
try {
  Copy-Item -LiteralPath "$LegacyDirectory/grchat_client-windows.zip" -Destination "$root/legacy.zip"
  Copy-Item -LiteralPath "$LegacyDirectory/grchat_client-windows.zip.sig" -Destination "$root/legacy.sig"
  Copy-Item -LiteralPath "$LegacyDirectory/grchat_client-windows.zip.sha256" -Destination "$root/legacy.sha256"
  Copy-Item -LiteralPath $Demo111 -Destination "$root/first/update.zip"
  foreach($id in 'interrupted','second'){Copy-Item -LiteralPath $Synthetic112 -Destination "$root/$id/update.zip"}
  Push-Location $repo
  try {
    & "$env:FLUTTER_ROOT/bin/cache/dart-sdk/bin/dart.exe" "$env:FLUTTER_ROOT/bin/cache/flutter_tools.snapshot" test --no-pub -r expanded test/fixtures/update_chain.dart "--dart-define=GRCHAT_CHAIN_ROOT=$root" *> "$root/signatures.log"
    if($LASTEXITCODE){throw 'Signature test failed'}
  } finally {Pop-Location}
  [IO.Compression.ZipFile]::ExtractToDirectory("$root/legacy.zip",$dest)
  Confirm-Installed '1.5.7+1'
  Invoke-LabUpdater first StageOnly
  Invoke-LabUpdater first Activate
  Confirm-Installed '1.5.11+1' -Window
  Stop-LabWindows
  Invoke-LabUpdater interrupted StageOnly
  Invoke-LabUpdater interrupted interrupt
  Invoke-LabUpdater interrupted Recover
  Confirm-Installed '1.5.11+1'
  Start-Sleep -Seconds 3
  Stop-LabWindows
  Invoke-LabUpdater second StageOnly
  Invoke-LabUpdater second Activate
  Confirm-Installed '1.5.12+2' -Window
  'PASS Demo upgrade sequence, interruption, recovery, profile'
} finally {
  Stop-LabWindows
  Save-LabState 'after'
}
