<#
.SYNOPSIS
  Downloads the pinned Windows x64 FFmpeg/ffprobe archive defined in
  scripts/dependencies-windows.json, verifies its SHA-256 digest, and stages
  ffmpeg.exe, ffprobe.exe, and LICENSE.txt into the destination folder.

.EXAMPLE
  ./scripts/fetch-ffmpeg-windows.ps1 -Destination deps/ffmpeg
#>
param(
    [string]$Destination = "deps/ffmpeg",
    [string]$CacheDir = "",
    [string]$ManifestPath = (Join-Path $PSScriptRoot "dependencies-windows.json")
)
$ErrorActionPreference = "Stop"

function Resolve-CMake {
    $cmd = Get-Command cmake -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $vsCmake = Get-ChildItem "C:\Program Files\Microsoft Visual Studio" -Recurse -Filter "cmake.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($vsCmake) { return $vsCmake.FullName }
    throw "cmake.exe not found. Install CMake or Visual Studio CMake tools."
}

$manifest = Get-Content -Raw $ManifestPath | ConvertFrom-Json
$spec = $manifest.ffmpeg
$expected = $spec.sha256.ToLowerInvariant()
$destFull = [System.IO.Path]::GetFullPath($Destination)
$dlDir = if ($CacheDir) { [System.IO.Path]::GetFullPath($CacheDir) } else { $destFull }
New-Item -ItemType Directory -Force $destFull, $dlDir | Out-Null

$archive = Join-Path $dlDir $spec.fileName
if (Test-Path $archive) {
    $existing = (Get-FileHash $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($existing -eq $expected) {
        Write-Host "Using cached $($spec.fileName) (SHA-256 verified)"
    } else {
        Write-Warning "Cached $($spec.fileName) hash mismatch ($existing != $expected); re-downloading."
        Remove-Item -Force $archive
    }
}

if (-not (Test-Path $archive)) {
    Write-Host "Downloading $($spec.fileName) from $($spec.url)"
    Invoke-WebRequest -Uri $spec.url -OutFile $archive
    $actual = (Get-FileHash $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) {
        Remove-Item -Force $archive -ErrorAction SilentlyContinue
        throw "SHA-256 verification failed for $($spec.fileName): expected $expected, got $actual"
    }
}

$extractTemp = Join-Path $destFull "_extract"
if (Test-Path $extractTemp) { Remove-Item -Recurse -Force $extractTemp }
New-Item -ItemType Directory -Force $extractTemp | Out-Null

$cmakeExe = Resolve-CMake
& $cmakeExe -E chdir $extractTemp $cmakeExe -E tar xf $archive
if ($LASTEXITCODE -ne 0) { throw "Failed to extract $archive" }

$inner = Join-Path $extractTemp $spec.extractedSubdir
foreach ($bin in @("ffmpeg.exe", "ffprobe.exe")) {
    $src = Join-Path $inner "bin\$bin"
    if (-not (Test-Path $src)) { throw "$bin not found inside $($spec.fileName)" }
    Copy-Item -Force $src (Join-Path $destFull $bin)
}
$licenseFile = Join-Path $inner "LICENSE.txt"
if (Test-Path $licenseFile) {
    Copy-Item -Force $licenseFile (Join-Path $destFull "FFmpeg-LICENSE.txt")
}
Remove-Item -Recurse -Force $extractTemp
Write-Host "ffmpeg.exe and ffprobe.exe ($($spec.version)) ready in $destFull"
