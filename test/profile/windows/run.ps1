[CmdletBinding()]
param(
  [Parameter(Mandatory)] [string] $Out,
  [Parameter(Mandatory)] [string[]] $Cases,
  [ValidateRange(-1,900)] [int] $Cycles=4,
  [switch] $Warm,
  [switch] $ResizeOnly,
  [switch] $Trace,
  [switch] $Diagnostic
)
$ErrorActionPreference='Stop'
if(!('GRChatHostLoad' -as [type])){
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class GRChatHostLoad {
 [DllImport("kernel32.dll")]
 public static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
 public static long[] Read() {
   long i,k,u;
   if(!GetSystemTimes(out i,out k,out u)) return new long[2];
   return new long[]{i,k+u};
 }
}
'@
}
$root=(Resolve-Path .).Path
$outRoot=[IO.Directory]::CreateDirectory($Out).FullName
if($Warm){$Cycles=0}
if($ResizeOnly){$Cycles=-1}
$builders=@('cl','link','cargo','rustc','MSBuild','cmake','javac','mvn','flutter_tester','ninja')
foreach($case in $Cases){
  if ($case -notmatch '^[a-z0-9]+-[a-z0-9-]+$') {throw 'Expected version-label sequence'}
  $version=$case.Split('-')[0]
  if(!(Test-Path -LiteralPath (Join-Path $root "$version\.grchat-profile-snapshot"))){throw 'Use snapshot.ps1 to prepare a private copy'}
  $app=Join-Path $root "$version\build\windows\x64\runner\Profile"
  $exe=Join-Path $app 'grchat_client.exe'
  if(!(Test-Path -LiteralPath $exe)){throw "No profile build $version"}
  $d=Join-Path $outRoot $case
  if(Test-Path -LiteralPath "$d.json"){throw "Existing result $case"}
  $temp=[IO.Directory]::CreateDirectory((Join-Path $root "temp-$case-$([Guid]::NewGuid().ToString('N'))")).FullName
  $builds=Get-Process -Name $builders -ErrorAction SilentlyContinue
  if(!$Diagnostic -and $builds){$builds | Group-Object Name | Select-Object Name,Count | Out-Host;throw 'Build processes are running'}
  $sha=(Get-FileHash -LiteralPath (Join-Path $app 'data\app.so') -Algorithm SHA256).Hash
  $bin=(Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
  $other=Get-Process -Name grchat_client -ErrorAction SilentlyContinue
  $oldCpu=($other|Measure-Object -Property CPU -Sum).Sum
  $oldCount=@($other).Count
  $idleStart=[GRChatHostLoad]::Read()
  $cpuLoads=[Collections.Generic.List[double]]::new()
  $lastTime=$idleStart
  $begin=[datetime]::UtcNow
  # Profile prints an authenticated loopback VM Service URI on stdout. Drain
  # both pipes privately without saving or forwarding their contents.
  $start=[Diagnostics.ProcessStartInfo]::new($exe)
  $start.WorkingDirectory=$app
  $start.Environment['TEMP']=$temp
  $start.Environment['TMP']=$temp
  $start.Environment['GRCHAT_METRICS_FILE']="$d.native.json"
  $start.UseShellExecute=$false
  $start.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
  $start.CreateNoWindow=$true
  $start.RedirectStandardOutput=$true
  $start.RedirectStandardError=$true
  $start.ArgumentList.Add("$d.json")
  $start.ArgumentList.Add([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds().ToString())
  $start.ArgumentList.Add($Cycles.ToString())
  if($Trace){$start.ArgumentList.Add('etw')}
  $p=[Diagnostics.Process]::Start($start)
  $outPipe=$p.StandardOutput.BaseStream.CopyToAsync([IO.Stream]::Null)
  $errPipe=$p.StandardError.BaseStream.CopyToAsync([IO.Stream]::Null)
  $overlap=0
  [double]$otherCpu=0
  $otherChanged=$false
  while(!$p.WaitForExit(1500)){
    if(([datetime]::UtcNow-$begin).TotalSeconds -gt (120 + 3*$Cycles)){
      # This handle refers only to the fixture we just started.
      [void]$p.CloseMainWindow()
      if(!$p.WaitForExit(5000)){$p.Kill(); $p.WaitForExit()}
      if($Trace){& logman.exe stop "GRChatProfile_$($p.Id)" -ets *> $null}
      $p.Dispose()
      throw "Timeout $case"
    }
    $times=[GRChatHostLoad]::Read()
    $interval=$times[1]-$lastTime[1]
    if($interval -gt 0){$cpuLoads.Add([math]::Round(100*(1-($times[0]-$lastTime[0])/$interval),2))}
    $lastTime=$times
    $others=Get-Process $builders -ErrorAction SilentlyContinue
    if($others){$overlap++}
    $other=Get-Process -Name grchat_client -ErrorAction SilentlyContinue | Where-Object Id -ne $p.Id
    if(@($other).Count -ne $oldCount){$otherChanged=$true}
    $current=($other|Measure-Object CPU -Sum).Sum
    $otherCpu=[math]::Max($otherCpu,$current-$oldCpu)
  }
  $end=[datetime]::UtcNow
  $idleEnd=[GRChatHostLoad]::Read()
  $cpuMean=[math]::Round(100*(1-($idleEnd[0]-$idleStart[0])/($idleEnd[1]-$idleStart[1])),2)
  [void]$outPipe.GetAwaiter().GetResult()
  [void]$errPipe.GetAwaiter().GetResult()
  $meta=[ordered]@{name=$case;startedUtc=$begin.ToString('o');endedUtc=$end.ToString('o');seconds=($end-$begin).TotalSeconds;hostMeanCpuPercent=$cpuMean;hostCpuSeries=$cpuLoads.ToArray();appSha256=$sha;exeSha256=$bin;buildOverlap=$overlap;otherCpu=$otherCpu;otherChanged=$otherChanged;cycles=$Cycles;diagnostic=[bool]$Diagnostic;trace=[bool]$Trace;exitCode=$p.ExitCode}
  $meta | ConvertTo-Json | Set-Content -LiteralPath "$d.meta.json" -Encoding utf8NoBOM
  if($p.ExitCode -ne 0 -or !(Test-Path "$d.json") -or !(Test-Path "$d.native.json")){throw "Failed run $case ($($p.ExitCode))"}
  $p.Dispose()
  $r=Get-Content "$d.json" -Raw | ConvertFrom-Json
  $n=Get-Content "$d.native.json" -Raw | ConvertFrom-Json
  if($r.errors.Count -or ($Cycles -ne 0 -and $r.details.nativeWidths -lt 20)){throw "Invalid result $case"}
  if($Cycles -gt 1 -and ($r.details.'c:routes' -ne 1000 -or $r.details.'history distance' -lt 15900 -or $r.rss.Count -ne $Cycles)){throw "Incomplete workload $case"}
  Write-Output "$case $($meta.seconds) sec, $($r.frames.Count) frames, $($r.metrics.Count) resize events, $($n.events.Count) native events, $($r.memory.Count) samples, overlap $overlap, external CPU $otherCpu, host CPU $cpuMean%"
}
