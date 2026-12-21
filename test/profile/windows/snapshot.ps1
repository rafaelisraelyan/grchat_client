# Extract the exact production sources used for a private Windows Profile run.
[CmdletBinding()]
param(
  [Parameter(Mandatory)][string]$Repository,
  [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Revision,
  [Parameter(Mandatory)][ValidatePattern('^[a-z0-9]+$')][string]$Name,
  [switch]$WorkingTree
)
$ErrorActionPreference='Stop'
$root=(Resolve-Path .).Path
$repo=(Resolve-Path -LiteralPath $Repository).Path
$head=git -C $repo rev-parse --verify "$Revision^{commit}"
if($LASTEXITCODE -or $head -cne $Revision){throw 'Unknown commit'}
$dest=Join-Path $root $Name
$archive=Join-Path $root "$Name-source.zip"
$manifestFile=Join-Path $root "$Name-source.json"
foreach($p in @($dest,$archive,$manifestFile)){
  if(Test-Path -LiteralPath $p){throw 'Choose a new snapshot name'}
}
$include=@('lib','windows','tool','pubspec.yaml','pubspec.lock','analysis_options.yaml','third_party','design','assets','l10n.yaml','.metadata')
$paths=@(git -C $repo ls-tree --name-only $Revision | Where-Object { $_ -in $include })
if($LASTEXITCODE -or 'lib' -notin $paths -or 'windows' -notin $paths){throw 'Not a Flutter Windows project'}
git -C $repo archive --format=zip --output=$archive $Revision -- @paths
if($LASTEXITCODE){throw 'Archive failed'}
[IO.Compression.ZipFile]::ExtractToDirectory($archive,$dest)
if($WorkingTree){
  $removed=@(git -C $repo diff --name-only --diff-filter=D $Revision -- lib windows tool pubspec.yaml pubspec.lock)
  if($LASTEXITCODE -or $removed.Count){throw 'Use a committed snapshot for deletions'}
  $changed=@(git -C $repo diff --name-only --diff-filter=AM $Revision -- lib windows tool pubspec.yaml pubspec.lock)
  if($LASTEXITCODE){throw 'Working source list failed'}
  $changed+=@(git -C $repo ls-files --others --exclude-standard -- lib windows/runner tool | Where-Object {$_ -match '\.(dart|cpp|h|cmake)$'})
  if($LASTEXITCODE){throw 'New source list failed'}
  foreach($path in $changed){
    $src=(Resolve-Path -LiteralPath (Join-Path $repo $path)).Path
    $target=[IO.Path]::GetFullPath((Join-Path $dest $path))
    if(!$src.StartsWith("$repo\") -or !$target.StartsWith("$dest\") -or (Get-Item -LiteralPath $src).LinkType){throw 'Unsafe path'}
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    Copy-Item -LiteralPath $src -Destination $target -Force
  }
}
$manifest=[ordered]@{}
foreach($d in @('lib','windows/runner','tool/redesign_demo.dart','tool/redesign_demo_data.dart','pubspec.yaml','pubspec.lock')){
  $dir=Join-Path $dest $d
  foreach($file in Get-ChildItem -LiteralPath $dir -File -Recurse | Sort-Object FullName){
    $fileName=[IO.Path]::GetRelativePath($dest,$file.FullName).Replace('\','/')
    $manifest[$fileName]=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
  }
}
[ordered]@{head=$Revision;files=$manifest} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $manifestFile -Encoding utf8NoBOM
Set-Content -LiteralPath (Join-Path $dest '.grchat-profile-snapshot') -Value $Revision -Encoding ascii
& "$PSScriptRoot\instrument.ps1" -Variants $Name
Write-Output "$Name $Revision $($manifest.Count) source files $((Get-FileHash -LiteralPath $manifestFile).Hash)"
