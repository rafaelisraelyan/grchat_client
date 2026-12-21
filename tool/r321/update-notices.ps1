#requires -Version 7.3
param([Parameter(Mandatory)][string]$Destination,
      [Parameter(Mandatory)][string]$Inventory,
      [Parameter(Mandatory)][string]$MavenCache,
      [Parameter(Mandatory)][string]$LgplText)
$ErrorActionPreference='Stop'
if(Test-Path -LiteralPath $Destination){throw 'Use a fresh destination'}
$root=(New-Item -ItemType Directory -Path $Destination).FullName
function Copy-LicenseEntry([string]$source,[string]$entry,[string]$target) {
  $archive=[IO.Compression.ZipFile]::OpenRead($source)
  try {
    $file=$archive.GetEntry($entry)
    if(!$file -or $file.Length -gt 2MB){throw 'Missing or invalid license entry'}
    [IO.Compression.ZipFileExtensions]::ExtractToFile($file,$target)
  }finally{$archive.Dispose()}
}
# Supply standard texts separately. Never manufacture an upstream NOTICE or
# label a generic license as a copyright notice for a specific dependency.
Copy-LicenseEntry "$MavenCache/com/fasterxml/jackson/core/jackson-databind/2.21.7/jackson-databind-2.21.7.jar" 'META-INF/LICENSE' "$root/Apache-2.0.txt"
Copy-LicenseEntry "$MavenCache/org/junit/jupiter/junit-jupiter/5.10.3/junit-jupiter-5.10.3.jar" 'META-INF/LICENSE.md' "$root/EPL-2.0.md"
Copy-Item -LiteralPath $LgplText -Destination "$root/LGPL-2.1-only.txt"
foreach($pair in @(@('Apache-2.0.txt','Apache License\s+Version 2\.0'),@('EPL-2.0.md','Eclipse Public License - v 2\.0'),@('LGPL-2.1-only.txt','GNU LESSER GENERAL PUBLIC LICENSE\s+Version 2\.1'))){
  if((Get-Content -LiteralPath "$root/$($pair[0])" -Raw) -notmatch $pair[1]){throw 'Wrong license text'}
}
$index=foreach($pkg in (Get-Content -LiteralPath $Inventory -Raw | ConvertFrom-Json)) {
  foreach($label in @($pkg.group,$pkg.artifact,$pkg.version)){
    if($label -cnotmatch '^[A-Za-z0-9][A-Za-z0-9_.-]*$' -or $label.Contains('..')){throw 'Invalid Maven coordinates'}
  }
  $name="$($pkg.artifact)-$($pkg.version)"
  $jar="$MavenCache/$($pkg.group.Replace('.','/'))/$($pkg.artifact)/$($pkg.version)/$name.jar"
  if((Get-FileHash -LiteralPath $jar).Hash -ne $pkg.sha256){throw "Unexpected archive $name"}
  $files=@()
  foreach($entry in $pkg.notice_hashes.PSObject.Properties){
    if($entry.Name -cnotmatch '^META-INF/(LICENSE|NOTICE)(\.[A-Za-z]+)?$'){throw 'Invalid notice path'}
    $path="$name-$([IO.Path]::GetFileName($entry.Name))"
    Copy-LicenseEntry $jar $entry.Name "$root/$path"
    if((Get-FileHash -LiteralPath "$root/$path").Hash -ne $entry.Value){throw 'Changed notice'}
    $files+=$path
  }
  $source='upstream entries'
  if(!$files.Count){
    $source='POM reference and standard text only'
    foreach($license in $pkg.pom_license_names){
      $files+=switch -Regex ($license) {
        '^.*Apache.*(2\.0|Version 2\.0).*$' {'Apache-2.0.txt'}
        '^EPL-2\.0$' {'EPL-2.0.md'}
        '^LGPL-2\.1-only$' {'LGPL-2.1-only.txt'}
        default {throw "Unknown declaration $license"}
      }
    }
  }
  if(!$files.Count){throw "No license reference for $name"}
  [ordered]@{package=$name;source=$source;texts=$files;declarations=$pkg.pom_license_names;jar=$pkg.sha256}
}
$index | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath "$root/index.json"
$index | Group-Object { $_.source } | Select-Object Name,Count
