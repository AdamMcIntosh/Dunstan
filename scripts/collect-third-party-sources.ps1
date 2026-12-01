<#
.SYNOPSIS
  SPDX-License-Identifier: GPL-3.0-or-later
  Assembles Dustan's complete, SHA-256-verified Corresponding Source archive
  (Dustan-<version>-third-party-sources.zip), containing:
    - Dustan's complete matching repository source tree (dustan-<version>-src.tar.gz)
    - Offline reproducible build instructions (BUILD-FROM-SOURCE.md)
    - All 47 SHA-256-pinned direct and transitive static dependency source archives
      defined in scripts/dependencies-windows.json
    - Full GPL/LGPL/MIT/OFL license texts and third-party notices
    - SHA256SUMS.txt covering every packaged source artifact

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
New-Item -ItemType Directory -Force $srcSubdir, $licSubdir | Out-Null

$cacheFull = if ($CacheDir) { [System.IO.Path]::GetFullPath($CacheDir) } else { "" }
if ($cacheFull) { New-Item -ItemType Directory -Force $cacheFull | Out-Null }

$checksumLines = [System.Collections.Generic.List[string]]::new()

# ---- 1. Package Dustan's exact matching source tree --------------------------
$dustanStageParent = Join-Path $outFull "_dustan-src-stage-$Version"
$dustanStage = Join-Path $dustanStageParent "dustan-$Version"
if (Test-Path $dustanStageParent) { Remove-Item -Recurse -Force $dustanStageParent }
New-Item -ItemType Directory -Force $dustanStage | Out-Null

$tempRawTar = Join-Path $dustanStageParent "raw.tar"
& tar.exe -cf $tempRawTar `
    --exclude=".git" `
    --exclude=".vs" `
    --exclude=".idea" `
    --exclude="artifacts" `
    --exclude="deps" `
    --exclude="bin" `
    --exclude="obj" `
    --exclude="build" `
    -C $repoRoot .
if ($LASTEXITCODE -ne 0) { throw "Failed archiving Dustan source tree" }
& tar.exe -xf $tempRawTar -C $dustanStage
Remove-Item -Force $tempRawTar

$dustanTarGz = Join-Path $workDir "dustan-$Version-src.tar.gz"
& tar.exe -czf $dustanTarGz -C $dustanStageParent "dustan-$Version"
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $dustanTarGz)) {
    throw "Failed creating Dustan matching source archive $dustanTarGz"
}
Remove-Item -Recurse -Force $dustanStageParent
$dustanSrcSha = (Get-FileHash $dustanTarGz -Algorithm SHA256).Hash.ToLowerInvariant()
$checksumLines.Add("$dustanSrcSha  dustan-$Version-src.tar.gz")
Write-Host "Packaged matching Dustan source: dustan-$Version-src.tar.gz (sha256=$dustanSrcSha)"

# ---- 2. Collect & SHA-256-verify all 45 pinned third-party source tarballs ---
$seenArchives = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
foreach ($prop in $manifest.PSObject.Properties) {
    $entry = $prop.Value
    if (-not $entry.sources) { continue }
    foreach ($src in $entry.sources) {
        if (-not $seenArchives.Add($src.name)) { continue }
        $dest = Join-Path $srcSubdir $src.name
        $expected = $src.sha256.ToLowerInvariant()
        if (-not $expected) {
            throw "Source entry $($src.name) in dependencies-windows.json is missing a pinned sha256."
        }

        $cachedFile = if ($cacheFull) { Join-Path $cacheFull $src.name } else { "" }
        if ($cachedFile -and (Test-Path $cachedFile)) {
            $cachedSha = (Get-FileHash $cachedFile -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($cachedSha -eq $expected) {
                Copy-Item -Force $cachedFile $dest
            } else {
                Write-Warning "Cached $($src.name) SHA-256 mismatch ($cachedSha != $expected); re-downloading."
                Invoke-WebRequest -Uri $src.url -OutFile $dest -MaximumRedirection 10
                Copy-Item -Force $dest $cachedFile
            }
        } else {
            Write-Host "Fetching source archive $($src.name) from $($src.url)"
            Invoke-WebRequest -Uri $src.url -OutFile $dest -MaximumRedirection 10
            if ($cachedFile) { Copy-Item -Force $dest $cachedFile }
        }

        $actual = (Get-FileHash $dest -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) {
            throw "SHA-256 mismatch for $($src.name): expected $expected, got $actual"
        }
        $checksumLines.Add("$actual  upstream-sources/$($src.name)")
    }
}
Write-Host "Verified all $($seenArchives.Count) upstream source archives against pinned SHA-256 digests."

# ---- 3. Bundle license texts, provenance manifests, and build instructions ---
Copy-Item -Force $ManifestPath (Join-Path $workDir "dependencies-windows.json")
Copy-Item -Force (Join-Path $repoRoot "LICENSE") (Join-Path $workDir "LICENSE.txt")

foreach ($provPath in @(
    (Join-Path $repoRoot "deps\mpv\BUILD-PROVENANCE.json"),
    (Join-Path $repoRoot "deps\mpv-repro\BUILD-PROVENANCE.json")
)) {
    if (Test-Path $provPath) {
        Copy-Item -Force $provPath (Join-Path $workDir "MEDIA-BUILD-PROVENANCE.json")
        break
    }
}

$noticesDir = Join-Path $repoRoot "Dustan.Qt\packaging\licenses"
if (Test-Path $noticesDir) {
    Copy-Item -Force "$noticesDir\*" $licSubdir
}
$interLic = Join-Path $repoRoot "Dustan.Qt\fonts\Inter-LICENSE.txt"
if (Test-Path $interLic) {
    Copy-Item -Force $interLic $licSubdir
}

@"
# Reproducing Dustan $Version from Complete Corresponding Source

This archive contains Dustan's exact source tree (``dustan-$Version-src.tar.gz``)
and all $($seenArchives.Count) SHA-256-pinned third-party source tarballs under ``upstream-sources/``.

## 1. Verify Archive Integrity

``````bash
sha256sum -c SHA256SUMS.txt
``````

## 2. Offline Cross-Compilation of ``libmpv-2.dll``, ``ffmpeg.exe``, and ``ffprobe.exe``

On Ubuntu 24.04 LTS (or WSL2 Ubuntu 24.04) with ``gcc-mingw-w64-x86-64-posix``,
``g++-mingw-w64-x86-64-posix``, ``meson``, ``ninja-build``, ``cmake``, ``nasm``,
``pkg-config``, ``python3-jinja2``, ``python3-packaging``, ``gperf``, ``bison``, and ``flex``:

``````bash
tar -xzf dustan-$Version-src.tar.gz
cd dustan-$Version
./scripts/build-windows-media-deps.sh \
  --offline \
  --source-dir ../upstream-sources \
  --mpv-out deps/mpv \
  --ffmpeg-out deps/ffmpeg
``````

## 3. Build ``Dustan.exe``, ``Dustan.Bridge.exe``, and ``Dustan-$Version-Setup.exe``

On Windows x64 with Visual Studio 2022+ (Desktop development with C++), .NET 8 SDK,
Qt 6.8.3 (``msvc2022_64`` + ``qtimageformats``), and Inno Setup 6:

``````powershell
./scripts/package-windows.ps1 -Version $Version -MpvDir deps/mpv -FfmpegDir deps/ffmpeg
./scripts/verify-windows-package.ps1 -StageDir artifacts/stage-win-x64/Dustan -SetupExe artifacts/Dustan-$Version-Setup.exe
``````

## 4. Relinking / Replacing Dynamically Linked LGPL Libraries

- **Qt 6.8.3 (`LGPL-3.0-only`)**: Dynamically linked ``Qt6*.dll`` and ``plugins/*`` in the
  application directory may be replaced in-place with interface-compatible Qt 6.8 builds
  compiled from ``upstream-sources/qt*-everywhere-src-6.8.3.tar.xz``.
- **LibVLC 3.0.21 (`LGPL-2.1-or-later`)**: ``bridge/libvlc/win-x64/libvlc.dll``,
  ``libvlccore.dll``, and ``plugins/*`` may be replaced with compatible 64-bit builds from
  ``upstream-sources/vlc-3.0.21.tar.xz`` (using contrib sources in ``upstream-sources/``);
  run ``bridge\Dustan.Bridge.exe --generate-vlc-cache`` afterward to refresh ``plugins.dat``.
"@ | Set-Content -Encoding UTF8 (Join-Path $workDir "BUILD-FROM-SOURCE.md")

$checksumLines | Set-Content -Encoding ASCII (Join-Path $workDir "SHA256SUMS.txt")

$zipPath = Join-Path $outFull "Dustan-$Version-third-party-sources.zip"
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory(
    $workDir,
    $zipPath,
    [System.IO.Compression.CompressionLevel]::NoCompression,
    $false
)
Remove-Item -Recurse -Force $workDir

if (-not (Test-Path $zipPath) -or (Get-Item $zipPath).Length -lt 1024) {
    throw "Failed to create non-empty $zipPath"
}
$zipSha = (Get-FileHash $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
Write-Host "Created $zipPath ($((Get-Item $zipPath).Length) bytes, sha256=$zipSha)"
