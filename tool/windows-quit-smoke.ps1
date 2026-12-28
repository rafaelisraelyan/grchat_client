# Start only a dedicated test bundle. WM_QUIT should exit normally even
# when the child view and the top-level window are still alive.
param([Parameter(Mandatory)][string]$Bundle,[ValidateRange(1,10)][int]$Count=1)
$ErrorActionPreference='Stop'
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class GrchatQuitProbe {
 delegate bool Callback(IntPtr hwnd,IntPtr data);
 [DllImport("user32.dll")] static extern bool EnumWindows(Callback callback,IntPtr data);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd,System.Text.StringBuilder sb,int size);
 public static IntPtr Find(uint id) {
  IntPtr window=IntPtr.Zero;
  EnumWindows((h,d)=>{uint p;GetWindowThreadProcessId(h,out p); if(p!=id)return true;
   var b=new System.Text.StringBuilder(100);GetClassName(h,b,100);
   if(b.ToString()!="FLUTTER_RUNNER_WIN32_WINDOW")return true;
   window=h;return false;},IntPtr.Zero);
  return window;
 }
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr handle, out uint pid);
 [DllImport("user32.dll")] public static extern bool PostThreadMessageW(uint thread, uint message, UIntPtr wp, IntPtr lp);
}
"@
$dir=(Resolve-Path -LiteralPath $Bundle).Path
for($i=0;$i -lt $Count;$i++){
  $p=Start-Process -FilePath "$dir\grchat_client.exe" -WorkingDirectory $dir -WindowStyle Hidden -Environment @{GRCHAT_ISOLATED_STARTUP_CHECK='1'} -PassThru
  try {
    for($n=0;$n -lt 150 -and !$p.HasExited;$n++){
      $p.Refresh()
      $hw=[GrchatQuitProbe]::Find($p.Id)
      if($hw -ne [IntPtr]::Zero){break}
      Start-Sleep -Milliseconds 200
    }
    if ($p.HasExited -or $hw -eq [IntPtr]::Zero) {throw "Window not ready. Exit $($p.ExitCode)"}
    Start-Sleep -Milliseconds 1200
    [uint32]$ownerId=0
    $tid=[GrchatQuitProbe]::GetWindowThreadProcessId($hw,[ref]$ownerId)
    if($ownerId -ne $p.Id -or !$tid -or $p.HasExited){throw "Unexpected window owner"}
    if(![GrchatQuitProbe]::PostThreadMessageW($tid,0x12,[UIntPtr]::Zero,[IntPtr]::Zero)){throw "Unable to send WM_QUIT"}
    if(!$p.WaitForExit(30000)){throw "Shutdown timed out"}
    "WM_QUIT pid=$($p.Id) exit=0x$($p.ExitCode.ToString('X8'))"
    if($p.ExitCode -ne 0){throw "Unexpected exit code"}
  } finally {if(!$p.HasExited){Stop-Process -InputObject $p}}
}
