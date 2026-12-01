<#
.SYNOPSIS
  SPDX-License-Identifier: GPL-3.0-or-later
  Ensures the reproducible Windows x64 libmpv build (mpv v0.42.0 + FFmpeg n9.1,
  compiled from SHA-256-pinned sources by scripts/build-windows-media-deps.sh) is
  present, verifies BUILD-PROVENANCE.json hashes, and generates the MSVC import
  library mpv.lib next to libmpv-2.dll.

.EXAMPLE
  ./scripts/fetch-libmpv-windows.ps1 -Destination deps/mpv
#>
param(
    [string]$Destination = "deps/mpv",
    [string]$FfmpegDestination = "deps/ffmpeg",
    [string]$SourceCacheDir = "deps/media-src"
)
$ErrorActionPreference = "Stop"

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))
$destFull = if ([System.IO.Path]::IsPathRooted($Destination)) { $Destination } else { Join-Path $repoRoot $Destination }
$ffFull = if ([System.IO.Path]::IsPathRooted($FfmpegDestination)) { $FfmpegDestination } else { Join-Path $repoRoot $FfmpegDestination }
$srcFull = if ([System.IO.Path]::IsPathRooted($SourceCacheDir)) { $SourceCacheDir } else { Join-Path $repoRoot $SourceCacheDir }

function Convert-ToWslPath([string]$WinPath) {
    $full = [System.IO.Path]::GetFullPath($WinPath)
    if ($full -match '^([A-Za-z]):\\(.*)$') {
        $drive = $Matches[1].ToLowerInvariant()
        $rest = $Matches[2] -replace '\\','/'
        return "/mnt/$drive/$rest"
    }
    throw "Cannot convert path to WSL path: $WinPath"
}

$dll = Join-Path $destFull "libmpv-2.dll"
$provFile = Join-Path $destFull "BUILD-PROVENANCE.json"

if (-not (Test-Path $dll) -or -not (Test-Path $provFile)) {
    $wslCmd = Get-Command wsl.exe -ErrorAction SilentlyContinue
    if (-not $wslCmd) {
        throw "Reproducible libmpv-2.dll is not pre-staged in $destFull and wsl.exe is unavailable to run scripts/build-windows-media-deps.sh."
    }
    New-Item -ItemType Directory -Force $destFull, $ffFull, $srcFull | Out-Null
    $scriptWsl = Convert-ToWslPath (Join-Path $PSScriptRoot "build-windows-media-deps.sh")
    $srcWsl = Convert-ToWslPath $srcFull
    $mpvWsl = Convert-ToWslPath $destFull
    $ffWsl = Convert-ToWslPath $ffFull
    Write-Host "Building reproducible libmpv-2.dll and FFmpeg via WSL ($scriptWsl)..."
    & wsl.exe -- bash $scriptWsl --source-dir $srcWsl --mpv-out $mpvWsl --ffmpeg-out $ffWsl
    if ($LASTEXITCODE -ne 0) { throw "build-windows-media-deps.sh failed ($LASTEXITCODE)" }
}

$prov = Get-Content -Raw $provFile | ConvertFrom-Json
$actualSha = (Get-FileHash $dll -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualSha -ne $prov.outputs.'libmpv-2.dll'.ToLowerInvariant()) {
    throw "libmpv-2.dll SHA-256 ($actualSha) does not match BUILD-PROVENANCE.json ($($prov.outputs.'libmpv-2.dll'))"
}

$dumpbinCmd = Get-Command dumpbin -ErrorAction SilentlyContinue
$libCmd = Get-Command lib -ErrorAction SilentlyContinue
if (-not $dumpbinCmd -or -not $libCmd) {
    $msvcBin = Get-ChildItem "C:\Program Files\Microsoft Visual Studio" -Recurse -Filter "dumpbin.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match 'Host[xX]64\\x64\\dumpbin\.exe$' } |
        Sort-Object FullName -Descending | Select-Object -First 1
    if (-not $msvcBin) { throw "MSVC dumpbin.exe / lib.exe not found. Run from an x64 Native Tools prompt or install Visual Studio C++ tools." }
    $dumpbinExe = $msvcBin.FullName
    $libExe = Join-Path $msvcBin.DirectoryName "lib.exe"
} else {
    $dumpbinExe = $dumpbinCmd.Source
    $libExe = $libCmd.Source
}

$def = Join-Path $destFull "mpv.def"
$exports = & $dumpbinExe /nologo /exports $dll |
    Select-String '^\s+\d+\s+[0-9A-F]+\s+[0-9A-F]{8}\s+(mpv_\S+)' |
    ForEach-Object { $_.Matches[0].Groups[1].Value }
if (-not $exports) { throw "Could not read mpv_* exports from $dll" }
@("LIBRARY libmpv-2", "EXPORTS") + $exports | Set-Content -Encoding ASCII $def

& $libExe /nologo "/def:$def" /machine:x64 "/out:$(Join-Path $destFull 'mpv.lib')"
if ($LASTEXITCODE -ne 0) { throw "lib.exe failed generating mpv.lib" }
Write-Host "Reproducible libmpv-2.dll (sha256=$actualSha) and mpv.lib ready in $destFull"
