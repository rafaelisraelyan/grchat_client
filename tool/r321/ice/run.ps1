#requires -Version 7.3
param(
  [Parameter(Mandatory)][string]$Report,
  [int]$Seconds=5,
  [string]$Modules='D:\GRN3\voice\node_modules',
  [string]$LiveKit="$env:LOCALAPPDATA\grchat\livekit\bin\livekit-server.exe"
)
$ErrorActionPreference='Stop'
$Report=[IO.Path]::GetFullPath($Report)
if(Test-Path -LiteralPath $Report){throw 'Use a fresh report path'}
function Read-StandState {
    $net=[Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
    $autosave=Join-Path $env:APPDATA 'Caddy/autosave.json'
    [ordered]@{
        udp=@($net.GetActiveUdpListeners().Port | Where-Object {$_ -ge 54111 -and $_ -le 54142})
        services=@(Get-Process -Name livekit-server,caddy,peer -ErrorAction SilentlyContinue | Sort-Object Id | Select-Object -ExpandProperty Id)
        caddy=if(Test-Path $autosave){(Get-FileHash $autosave).Hash}else{'absent'}
    }
}
$before=Read-StandState
if ($before.udp.Count) {throw 'UDP range in use'}
try {
    $monitor=Start-Job -ArgumentList $Report -ScriptBlock {
        param($Report)
        for ($i=0; $i -lt 100; ++$i) {
            if(Test-Path -LiteralPath $Report){break}
            Start-Sleep -Milliseconds 100
        }
        $r=Get-Content $Report -Raw | ConvertFrom-Json
        $ids=@($r.sfu,$r.controller,$r.txPid,$r.rxPid)
        $lines=@()
        while(Get-Process -Id $r.controller -ErrorAction SilentlyContinue) {
            $count=0
            $other=0
            $exceptions=@()
            foreach($line in (& "$env:WINDIR/System32/netstat.exe" -ano)) {
                $parts=$line.Trim() -split '\s+'
                if ($parts.Length -lt 4 -or $parts[-1] -notin $ids) {continue}
                if ($parts[0] -notin 'TCP','UDP'){ continue }
                $count++
                if ($parts[1] -notmatch '^127\.0\.0\.1:' -or
                    ($parts[0] -eq 'TCP' -and $parts[2] -notmatch '^(127\.0\.0\.1:|0\.0\.0\.0:0$)')) {
                    $other++
                    # Identify bind scope and owner without recording addresses.
                    $scope=if($parts[1] -match '^(0\.0\.0\.0|\[::\]):'){'wildcard'}
                        elseif($parts[1] -match '^(127\.0\.0\.1|\[::1\]):'){'loopback'}
                        else{'other'}
                    $peer=if($parts[0] -eq 'UDP'){'unknown'}
                        elseif($parts[2] -match '^(127\.0\.0\.1|\[::1\]):'){'loopback'}
                        elseif($parts[2] -match '^(0\.0\.0\.0|\[::\]):0$'){'none'}
                        else{'other'}
                    $role=if($parts[-1] -eq $r.sfu){'sfu'}
                        elseif($parts[-1] -eq $r.controller){'controller'}
                        elseif($parts[-1] -eq $r.txPid){'tx'}
                        else{'rx'}
                    $exceptions+=[ordered]@{role=$role;protocol=$parts[0];bind=$scope;peer=$peer}
                }
            }
            $lines+=[pscustomobject]@{utc=[DateTime]::UtcNow.ToString('o');sockets=$count;nonLoopback=$other;exceptions=$exceptions}
            Start-Sleep -Milliseconds 650
        }
        $lines | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$Report.network.json"
    }
    & node.exe "$PSScriptRoot/duplex.mjs" (Split-Path -Parent $Modules) $LiveKit $Report $Seconds
    if($LASTEXITCODE){throw 'LiveKit test failed'}
} finally {
    Wait-Job $monitor -Timeout 15 | Out-Null
    Receive-Job $monitor
    Start-Sleep -Milliseconds 500
    $after=Read-StandState
    $same=($before | ConvertTo-Json -Compress) -ceq ($after | ConvertTo-Json -Compress)
    @{before=$before;after=$after;same=$same} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$Report.state.json"
    $samples=Get-Content "$Report.network.json" -Raw | ConvertFrom-Json
    if(($samples.sockets | Measure-Object -Maximum).Maximum -lt 4 -or ($samples.nonLoopback | Measure-Object -Sum).Sum -ne 0){throw 'Check socket sample report'}
    if(!$same){throw 'Fixture environment changed'}
}
