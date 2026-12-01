<#
.SYNOPSIS
  Downloads the pinned Windows x64 libmpv build and Khronos Vulkan Loader runtime
  defined in scripts/dependencies-windows.json, verifies their SHA-256 digests,
  and generates the MSVC import library mpv.lib next to libmpv-2.dll.

.EXAMPLE
  ./scripts/fetch-libmpv-windows.ps1 -Destination deps/mpv
#>
param(
    [string]$Destination = "deps/mpv",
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

function Fetch-VerifiedArchive([psobject]$Spec, [string]$DownloadDir) {
    New-Item -ItemType Directory -Force $DownloadDir | Out-Null
    $archive = Join-Path $DownloadDir $Spec.fileName
    $expected = $Spec.sha256.ToLowerInvariant()
    if (Test-Path $archive) {
        $existing = (Get-FileHash $archive -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($existing -eq $expected) {
            Write-Host "Using cached $($Spec.fileName) (SHA-256 verified)"
            return $archive
        }
        Write-Warning "Cached $($Spec.fileName) hash mismatch ($existing != $expected); re-downloading."
        Remove-Item -Force $archive
    }
    Write-Host "Downloading $($Spec.fileName) from $($Spec.url)"
    Invoke-WebRequest -Uri $Spec.url -OutFile $archive
    $actual = (Get-FileHash $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -ne $expected) {
        Remove-Item -Force $archive -ErrorAction SilentlyContinue
        throw "SHA-256 verification failed for $($Spec.fileName): expected $expected, got $actual"
    }
    return $archive
}

function Extract-Archive([string]$ArchivePath, [string]$OutDir, [string]$CMakeExe) {
    New-Item -ItemType Directory -Force $OutDir | Out-Null
    $sevenZip = Get-Command 7z -ErrorAction SilentlyContinue
    if ($sevenZip) {
        & $sevenZip.Source x $ArchivePath "-o$OutDir" -y | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "7z failed extracting $ArchivePath" }
    } else {
        & $CMakeExe -E chdir $OutDir $CMakeExe -E tar xf $ArchivePath
        if ($LASTEXITCODE -ne 0) { throw "cmake -E tar failed extracting $ArchivePath" }
    }
}

$manifest = Get-Content -Raw $ManifestPath | ConvertFrom-Json
$cmakeExe = Resolve-CMake
$destFull = [System.IO.Path]::GetFullPath($Destination)
$dlDir = if ($CacheDir) { [System.IO.Path]::GetFullPath($CacheDir) } else { $destFull }

$mpvArchive = Fetch-VerifiedArchive -Spec $manifest.libmpv -DownloadDir $dlDir
Extract-Archive -ArchivePath $mpvArchive -OutDir $destFull -CMakeExe $cmakeExe

$dll = Join-Path $destFull "libmpv-2.dll"
if (-not (Test-Path $dll)) { throw "libmpv-2.dll not found after extracting $($manifest.libmpv.fileName)" }

# libmpv-2.dll hard-imports vulkan-1.dll; stage the official Khronos/LunarG loader alongside it
# so Dustan starts cleanly on Windows installations without third-party GPU drivers.
$vkArchive = Fetch-VerifiedArchive -Spec $manifest.vulkanLoader -DownloadDir $dlDir
$vkTemp = Join-Path $destFull "_vulkan_extract"
if (Test-Path $vkTemp) { Remove-Item -Recurse -Force $vkTemp }
Extract-Archive -ArchivePath $vkArchive -OutDir $vkTemp -CMakeExe $cmakeExe
$vkDll = Join-Path $vkTemp "$($manifest.vulkanLoader.extractedSubdir)\x64\vulkan-1.dll"
if (-not (Test-Path $vkDll)) { throw "vulkan-1.dll not found in $($manifest.vulkanLoader.fileName)" }
Copy-Item -Force $vkDll (Join-Path $destFull "vulkan-1.dll")
Remove-Item -Recurse -Force $vkTemp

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
Write-Host "libmpv ($($manifest.libmpv.version)) and vulkan-1.dll ($($manifest.vulkanLoader.version)) ready in $destFull"
