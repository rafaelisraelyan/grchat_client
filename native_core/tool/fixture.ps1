# Ephemeral loopback-only Java peer. All test users and keys are disposable.
# PowerShell 7. Start in a separate terminal, use ready.json, then create
# stop.request in the printed directory. The script owns process teardown.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Server,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Commit,
  [string]$JavaHome = $env:JAVA_HOME,
  [string]$Maven = 'mvn.cmd',
  [string]$PostgresBin = 'C:\Program Files\PostgreSQL\18\bin',
  [string]$OpenSsl = 'C:\Program Files\Git\usr\bin\openssl.exe',
  [ValidateRange(1,180)][int]$Minutes = 30,
  [switch]$Offline
)

$ErrorActionPreference = 'Stop'
if (!$IsWindows -or $PSVersionTable.PSVersion.Major -lt 7) { throw 'Windows PowerShell 7 is required' }
$Server = (Resolve-Path -LiteralPath $Server).Path
$java = Join-Path $JavaHome 'bin\java.exe'
$keytool = Join-Path $JavaHome 'bin\keytool.exe'
$pg = Join-Path $PostgresBin 'pg_ctl.exe'
foreach ($exe in @($java, $keytool, $Maven, $pg, $OpenSsl)) {
  $null = Get-Command $exe -CommandType Application -ErrorAction Stop
}
$resolved = & git -C $Server rev-parse --verify "$Commit^{commit}"
if ($LASTEXITCODE -ne 0 -or $resolved -cne $Commit) { throw 'Unknown server revision' }

function Get-FixturePort {
  $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
  $listener.Start()
  try { return $listener.LocalEndpoint.Port } finally { $listener.Stop() }
}

function Invoke-FixtureCommand([string]$Program, [string[]]$Arguments, [string]$Name) {
  & $Program @Arguments *> (Join-Path $run "$Name.log")
  if ($LASTEXITCODE -ne 0) { throw "$Name failed with exit code $LASTEXITCODE" }
}

# OpenSSL handles the keypair in pipes. Nothing private enters the argument
# vector, the fixture descriptor or the filesystem.
function Invoke-OpenSslBytes([string[]]$Arguments, [byte[]]$Bytes) {
  $info = [Diagnostics.ProcessStartInfo]::new($OpenSsl)
  $info.UseShellExecute = $false
  $info.CreateNoWindow = $true
  $info.RedirectStandardInput = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError = $true
  foreach ($value in $Arguments) { $info.ArgumentList.Add($value) }
  $proc = [Diagnostics.Process]::Start($info)
  $stream = [IO.MemoryStream]::new()
  try {
    if ($Bytes) { $proc.StandardInput.BaseStream.Write($Bytes, 0, $Bytes.Length) }
    $proc.StandardInput.Close()
    $proc.StandardOutput.BaseStream.CopyTo($stream)
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) { throw 'Fixture signing key setup failed' }
    return ,$stream.ToArray()
  } finally {
    [Array]::Clear($stream.GetBuffer(), 0, [int]$stream.Length)
    $stream.Dispose()
    $proc.Dispose()
  }
}

$base = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\build\native-fixture'))
$run = Join-Path $base ([Guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $run
$acl = Get-Acl -LiteralPath $run
$acl.SetAccessRuleProtection($true, $false)
$owner = [Security.Principal.WindowsIdentity]::GetCurrent().User
$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
    $owner, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
Set-Acl -LiteralPath $run -AclObject $acl
Write-Output "GRCHAT_NATIVE_FIXTURE=$run"

$source = Join-Path $run 'server'
$archive = Join-Path $run 'source.zip'
$data = Join-Path $run 'pg'
$passFile = Join-Path $run 'pg-password'
$store = Join-Path $run 'tls.p12'
$pem = Join-Path $run 'peer.pem'
$mail = Join-Path $run 'mail.tsv'
$pgStarted = $false
$process = $null
$original = @{}
foreach ($entry in Get-ChildItem Env: | Where-Object Name -Match '^(GRCHAT_|LIVEKIT_|PG|JAVA_HOME$)') {
  $original[$entry.Name] = $entry.Value
  Remove-Item -LiteralPath "Env:$($entry.Name)"
}

try {
  & git -C $Server archive --format=zip --output=$archive $Commit
  if ($LASTEXITCODE -ne 0) { throw 'Server archive failed' }
  [IO.Compression.ZipFile]::ExtractToDirectory($archive, $source)
  $env:JAVA_HOME = $JavaHome
  Push-Location -LiteralPath $source
  try {
    $mavenArgs = @('-B', 'test', '-Dtest=BoundedJsonlReaderTest')
    if ($Offline) { $mavenArgs = @('-o') + $mavenArgs }
    Invoke-FixtureCommand $Maven $mavenArgs 'compile'
    [xml]$xml = Get-Content -LiteralPath 'target/surefire-reports/TEST-com.grchat.server.BoundedJsonlReaderTest.xml'
    $classpath = ($xml.testsuite.properties.property | Where-Object name -eq 'java.class.path').value
    if (!$classpath -or !$classpath.Contains($source)) { throw 'Unexpected fixture class path' }
  } finally {
    Pop-Location
  }

  $port = Get-FixturePort
  $dbPassword = [Guid]::NewGuid().ToString('N')
  Set-Content -LiteralPath $passFile -Value $dbPassword -Encoding ascii
  try {
    Invoke-FixtureCommand (Join-Path $PostgresBin 'initdb.exe') @(
      '-D', $data, '-A', 'scram-sha-256', '-U', 'grchat', '--pwfile', $passFile,
      '--no-locale', '-E', 'UTF8') 'initdb'
  } finally {
    Remove-Item -LiteralPath $passFile -Force
  }
  $launcher = Start-Process -FilePath $pg -WindowStyle Hidden -PassThru -ArgumentList @(
    '-D', ('"' + $data + '"'), '-l', ('"' + (Join-Path $run 'postgres.log') + '"'),
    '-o', ('"-h 127.0.0.1 -p ' + $port + '"'), '-w', 'start')
  if (!$launcher.WaitForExit(60000) -or $launcher.ExitCode -ne 0) {
    throw 'PostgreSQL startup failed'
  }
  $pgStarted = $true
  $env:PGPASSWORD = $dbPassword
  Invoke-FixtureCommand (Join-Path $PostgresBin 'createdb.exe') @(
    '-h', '127.0.0.1', '-p', "$port", '-U', 'grchat', '-w', 'grchat_test') 'createdb'
  $env:PGPASSWORD = $null

  $env:GRCHAT_TLS_PASS = [Guid]::NewGuid().ToString('N')
  Invoke-FixtureCommand $keytool @(
    '-genkeypair','-alias','fixture','-keyalg','RSA','-keysize','2048','-storetype','PKCS12',
    '-keystore',$store,'-storepass:env','GRCHAT_TLS_PASS','-dname','CN=127.0.0.1',
    '-ext','SAN=IP:127.0.0.1','-validity','1') 'keygen'
  Invoke-FixtureCommand $keytool @(
    '-exportcert','-rfc','-alias','fixture','-keystore',$store,'-storepass:env','GRCHAT_TLS_PASS',
    '-file',$pem) 'certificate'

  $private = Invoke-OpenSslBytes @('genpkey','-algorithm','ED25519','-outform','DER') $null
  try {
    $public = Invoke-OpenSslBytes @('pkey','-inform','DER','-pubout','-outform','DER') $private
    if ($private.Length -ne 48 -or $public.Length -ne 44) { throw 'Unexpected Ed25519 encoding' }
    $signer = [Convert]::ToHexString($public, 12, 32).ToLowerInvariant()
    $env:GRCHAT_SIGN_SEED = [Convert]::ToHexString($private, 16, 32).ToLowerInvariant()
  } finally {
    [Array]::Clear($private, 0, $private.Length)
  }

  $tlsPort = Get-FixturePort
  $env:GRCHAT_PORT = '0'
  $env:GRCHAT_TLS_PORT = "$tlsPort"
  $env:GRCHAT_TLS_BIND = '127.0.0.1'
  $env:GRCHAT_TLS_KEYSTORE = $store
  $env:GRCHAT_JDBC = "jdbc:postgresql://127.0.0.1:$port/grchat_test"
  $env:GRCHAT_DB_USER = 'grchat'
  $env:GRCHAT_DB_PASS = $dbPassword
  $env:GRCHAT_FILE_DIR = Join-Path $run 'filestore'
  $env:GRCHAT_STAGE2B_MAIL_FIXTURE = $mail
  $env:LIVEKIT_PUBLIC_URL = 'wss://localhost:7443'
  $env:LIVEKIT_API_KEY = 'native-test-only'
  $env:LIVEKIT_API_SECRET = [Guid]::NewGuid().ToString('N')
  $log = Join-Path $run 'server.log'
  $process = Start-Process -FilePath $java -WindowStyle Hidden -PassThru -WorkingDirectory $source -ArgumentList @(
    '-cp', ('"' + $classpath + '"'), 'com.grchat.server.Stage2TlsFixture') -RedirectStandardOutput $log -RedirectStandardError (Join-Path $run 'server.err')
  foreach ($var in @('GRCHAT_SIGN_SEED','GRCHAT_DB_PASS','GRCHAT_TLS_PASS','LIVEKIT_API_SECRET')) {
    Remove-Item -LiteralPath "Env:$var"
  }
  $dbPassword = $null
  $until = [DateTime]::UtcNow.AddSeconds(50)
  while (!(Select-String -Quiet -LiteralPath $log -Pattern 'listening \(tls\)')) {
    if ($process.HasExited -or [DateTime]::UtcNow -gt $until) { throw 'Java TLS startup failed' }
    Start-Sleep -Milliseconds 200
  }
  $ready = Join-Path $run 'ready.json'
  [ordered]@{
    serverSha = $Commit
    serverPort = $tlsPort
    ca = $pem
    signer = $signer
    mail = $mail
  } | ConvertTo-Json | Set-Content -LiteralPath $ready -Encoding utf8NoBOM
  Write-Output "READY=$ready"
  $until = [DateTime]::UtcNow.AddMinutes($Minutes)
  while ([DateTime]::UtcNow -lt $until -and !(Test-Path -LiteralPath (Join-Path $run 'stop.request'))) {
    if ($process.HasExited) { throw 'Java TLS fixture ended early' }
    Start-Sleep -Milliseconds 500
  }
} finally {
  if ($process -and !$process.HasExited) {
    Stop-Process -InputObject $process
    $null = $process.WaitForExit(10000)
  }
  if ($pgStarted) {
    Invoke-FixtureCommand $pg @('-D', $data, '-m', 'fast', '-w', 'stop') 'pg-stop'
  }
  foreach ($path in @($store, $mail, $passFile)) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
  }
  foreach ($entry in Get-ChildItem Env: | Where-Object Name -Match '^(GRCHAT_|LIVEKIT_|PG|JAVA_HOME$)') {
    Remove-Item -LiteralPath "Env:$($entry.Name)"
  }
  foreach ($key in $original.Keys) { Set-Item -LiteralPath "Env:$key" -Value $original[$key] }
  Set-Content -LiteralPath (Join-Path $run 'stopped.txt') -Value 'stopped'
}
