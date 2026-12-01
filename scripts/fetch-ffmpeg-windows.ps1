<#
.SYNOPSIS
  SPDX-License-Identifier: GPL-3.0-or-later
  Verifies that the reproducible Windows x64 ffmpeg.exe and ffprobe.exe binaries
  (built from SHA-256-pinned FFmpeg n9.1 sources by scripts/build-windows-media-deps.sh)
  are present and match BUILD-PROVENANCE.json.

.EXAMPLE
  ./scripts/fetch-ffmpeg-windows.ps1 -Destination deps/ffmpeg
#>
param(
    [string]$Destination = "deps/ffmpeg",
    [string]$MpvDestination = "deps/mpv",
    [string]$SourceCacheDir = "deps/media-src"
)
$ErrorActionPreference = "Stop"

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$destFull = if ([System.IO.Path]::IsPathRooted($Destination)) { $Destination } else { Join-Path $repoRoot $Destination }
$mpvFull = if ([System.IO.Path]::IsPathRooted($MpvDestination)) { $MpvDestination } else { Join-Path $repoRoot $MpvDestination }

$ffmpegExe = Join-Path $destFull "ffmpeg.exe"
$ffprobeExe = Join-Path $destFull "ffprobe.exe"
$provFile = Join-Path $destFull "BUILD-PROVENANCE.json"

if (-not (Test-Path $ffmpegExe) -or -not (Test-Path $ffprobeExe) -or -not (Test-Path $provFile)) {
    & (Join-Path $PSScriptRoot "fetch-libmpv-windows.ps1") -Destination $mpvFull -FfmpegDestination $destFull -SourceCacheDir $SourceCacheDir
}

$prov = Get-Content -Raw $provFile | ConvertFrom-Json
foreach ($bin in @("ffmpeg.exe", "ffprobe.exe")) {
    $p = Join-Path $destFull $bin
    $actual = (Get-FileHash $p -Algorithm SHA256).Hash.ToLowerInvariant()
    $expected = $prov.outputs.$bin.ToLowerInvariant()
    if ($actual -ne $expected) {
        throw "$bin SHA-256 ($actual) does not match BUILD-PROVENANCE.json ($expected)"
    }
}
Write-Host "Reproducible ffmpeg.exe and ffprobe.exe verified in $destFull"
