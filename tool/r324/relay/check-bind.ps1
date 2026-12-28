#requires -Version 7.3
# Send one byte to ourselves with the sender bound to the exact interface,
# as opposed to relying on the OS to select a source address.
$ErrorActionPreference = 'Stop'
foreach ($adapter in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
  if ($adapter.OperationalStatus -ne 'Up') { continue }
  $ips = $adapter.GetIPProperties().UnicastAddresses.Address |
    Where-Object AddressFamily -eq 'InterNetwork'
  foreach ($ip in $ips) {
    $udp = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([Net.IPAddress]::Loopback, 0))
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $sender = $tcp = $null
    $arrived = $connected = $false
    $udpError = $tcpError = 0
    try {
      $listener.Start()
      try {
        $sender = [Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new($ip, 0))
        $null = $sender.Send([byte[]](42), 1, $udp.Client.LocalEndPoint)
        $arrived = $udp.Client.Poll(200000, [Net.Sockets.SelectMode]::SelectRead)
      } catch { $udpError = $_.Exception.GetBaseException().NativeErrorCode }
      try {
        $tcp = [Net.Sockets.TcpClient]::new([Net.IPEndPoint]::new($ip, 0))
        $null = $tcp.ConnectAsync([Net.IPAddress]::Loopback, $listener.LocalEndpoint.Port).Wait(750)
        $connected = $tcp.Connected
      } catch { $tcpError = $_.Exception.GetBaseException().NativeErrorCode }
      [pscustomobject]@{
        AdapterType = $adapter.NetworkInterfaceType
        UdpArrived = $arrived
        UdpError = $udpError
        TcpConnected = $connected
        TcpError = $tcpError
      }
    } finally {
      if ($tcp) { $tcp.Dispose() }
      if ($sender) { $sender.Dispose() }
      $udp.Dispose()
      $listener.Stop()
    }
  }
}
