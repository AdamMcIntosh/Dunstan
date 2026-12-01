<#
.SYNOPSIS
  Collects exact corresponding upstream source archives, build/patch definitions,
  Dustan Windows packaging/relinking scripts, and license notices referenced in
  scripts/dependencies-windows.json into a SHA-256-verified archive
  (Dustan-<version>-third-party-sources.zip) to accompany binary releases.

.EXAMPLE
  ./scripts/collect-third-party-sources.ps1 -Version 2.0.0 -OutputDir artifacts
#>
param(
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$OutputDir = "artifacts",
    [string]$CacheDir = "",
    [string]$ManifestPath = (Join-Path $PSScriptRoot "dependencies-windows.json")
)
$ErrorActionPreference = "Stop"

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$manifest = Get-Content -Raw $ManifestPath | ConvertFrom-Json
$outFull = [System.IO.Path]::GetFullPath($OutputDir)
$workDir = Join-Path $outFull "third-party-sources-$Version"
if (Test-Path $workDir) { Remove-Item -Recurse -Force $workDir }
New-Item -ItemType Directory -Force $workDir | Out-Null

$srcSubdir = Join-Path $workDir "upstream-sources"
$licSubdir = Join-Path $workDir "licenses"
$pkgSubdir = Join-Path $workDir "dustan-packaging"
New-Item -ItemType Directory -Force $srcSubdir, $licSubdir, $pkgSubdir | Out-Null

$cacheFull = if ($CacheDir) { [System.IO.Path]::GetFullPath($CacheDir) } else { "" }
if ($cacheFull) { New-Item -ItemType Directory -Force $cacheFull | Out-Null }

$checksumLines = [System.Collections.Generic.List[string]]::new()

foreach ($prop in $manifest.PSObject.Properties) {
    $entry = $prop.Value
    if (-not $entry.sources) { continue }
    foreach ($src in $entry.sources) {
        $dest = Join-Path $srcSubdir $src.name
        $expected = if ($src.PSObject.Properties["sha256"] -and $src.sha256) { $src.sha256.ToLowerInvariant() } else { "" }

        $cachedFile = if ($cacheFull) { Join-Path $cacheFull $src.name } else { "" }
        if ($cachedFile -and (Test-Path $cachedFile)) {
            Copy-Item -Force $cachedFile $dest
            Write-Host "Using cached source archive $($src.name)"
        } else {
            Write-Host "Fetching source archive $($src.name) from $($src.url)"
            Invoke-WebRequest -Uri $src.url -OutFile $dest
            if ($cachedFile) { Copy-Item -Force $dest $cachedFile }
        }

        if ((Get-Item $dest).Length -lt 1024) {
            throw "Source archive $($src.name) appears truncated ($((Get-Item $dest).Length) bytes)."
        }

        $actual = (Get-FileHash $dest -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($expected -and $actual -ne $expected) {
            throw "SHA-256 mismatch for source archive $($src.name): expected $expected, got $actual"
        }
        $checksumLines.Add("$actual  upstream-sources/$($src.name)")
    }
}

Copy-Item -Force $ManifestPath (Join-Path $workDir "dependencies-windows.json")

# Bundle full license texts and notices
$noticesDir = Join-Path $repoRoot "Dustan.Qt\packaging\licenses"
if (Test-Path $noticesDir) {
    Copy-Item -Force "$noticesDir\*" $licSubdir
}
$interLic = Join-Path $repoRoot "Dustan.Qt\fonts\Inter-LICENSE.txt"
if (Test-Path $interLic) {
    Copy-Item -Force $interLic $licSubdir
}

# Bundle Dustan's Windows build/deployment/relinking scripts (LGPL Section 4d/4e & GPL Section 6 scripts)
foreach ($relFile in @(
    "Dustan.Qt\CMakeLists.txt",
    "Dustan.Qt\packaging\dustan.iss",
    "Dustan.Qt\packaging\dustan.rc.in",
    "scripts\package-windows.ps1",
    "scripts\fetch-libmpv-windows.ps1",
    "scripts\fetch-ffmpeg-windows.ps1",
    "scripts\verify-windows-package.ps1",
    "scripts\collect-third-party-sources.ps1"
)) {
    $full = Join-Path $repoRoot $relFile
    if (Test-Path $full) {
        Copy-Item -Force $full (Join-Path $pkgSubdir ([System.IO.Path]::GetFileName($full)))
    }
}

$checksumLines | Set-Content -Encoding ASCII (Join-Path $workDir "SHA256SUMS.txt")

$zipPath = Join-Path $outFull "Dustan-$Version-third-party-sources.zip"
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
Compress-Archive -Path "$workDir\*" -DestinationPath $zipPath
Remove-Item -Recurse -Force $workDir

if (-not (Test-Path $zipPath) -or (Get-Item $zipPath).Length -lt 1024) {
    throw "Failed to create non-empty $zipPath"
}
$zipSha = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "Created $zipPath ($((Get-Item $zipPath).Length) bytes, sha256=$zipSha)"
