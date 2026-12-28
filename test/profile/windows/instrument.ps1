# Run from a private workspace containing the extracted snapshots.
[CmdletBinding()]
param([Parameter(Mandatory)][string[]]$Variants)
$ErrorActionPreference='Stop'
$root=(Resolve-Path .).Path
foreach($version in $Variants) {
  if($version -notmatch '^[a-z0-9]+$'){throw 'Use a single snapshot directory name'}
  $dest=Join-Path $root $version
  if (!(Test-Path -LiteralPath "$dest\.grchat-profile-snapshot")){throw 'Use snapshot.ps1 to prepare a private copy'}
  if ((Get-Item -LiteralPath $dest).LinkType){throw 'Use a local directory for the profile'}
  if (!(Test-Path -LiteralPath "$dest\pubspec.yaml")){throw 'Missing private snapshot'}
  if (Test-Path -LiteralPath "$dest\.git"){throw 'Refusing git workspace'}
  Copy-Item -LiteralPath "$PSScriptRoot\window_metrics.h" -Destination "$dest\windows\runner\window_metrics.h" -Force
  Copy-Item -LiteralPath "$PSScriptRoot\window_profile.dart.in" -Destination "$dest\tool\window_profile.dart" -Force
  $cpp="$dest\windows\runner\flutter_window.cpp"
  $t=[IO.File]::ReadAllText($cpp)
  if(!$t.Contains('grmeasure::WindowEvent')){
    $t=$t.Replace('#include "flutter_window.h"',"#include `"flutter_window.h`"`n#include `"window_metrics.h`"")
    $t=$t.Replace('  // Give Flutter, including plugins, an opportunity to handle window messages.',"  grmeasure::WindowEvent profileEvent(hwnd, message);`n  // Give Flutter, including plugins, an opportunity to handle window messages.")
    if(!$t.Contains('grmeasure::WindowEvent')){throw 'No native instrumentation'}
    [IO.File]::WriteAllText($cpp,$t)
  }
  $dart="$dest\tool\redesign_demo_data.dart"
  $t=[IO.File]::ReadAllText($dart)
  if(!$t.Contains('void seedHistoryPerf(')){
    $add=@'
  void seedHistoryPerf({required bool single}){
    _messages['routes']=[for(int i=0;i<5000;i++)
      _message('history-$i',(single||i.isEven)?'lena':selfId,
        'Запись $i. Сверяем карту маршрута и место встречи перед выездом.',
        'routes',9,i)];
  }
'@
    $page=@'
      case 'history':
        if (key=='routes') {
          final beforePerf=fields['before_id'];
          final end=beforePerf==null ? messages.length : messages.indexWhere((m)=>m['message_id']==beforePerf);
          final count=fields['limit'] as int;
          return {'messages': messages.sublist((end-count).clamp(0,end),end)};
        }
'@
    $t=$t.Replace('  void extendPublicationFixture()',"$add`n  void extendPublicationFixture()")
    $t=$t.Replace("      case 'history':",$page)
    if(!$t.Contains('void seedHistoryPerf(') -or !$t.Contains('final beforePerf=')){throw 'No fixture history'}
    [IO.File]::WriteAllText($dart,$t)
  }
  Write-Output "Instrumented $version"
}
