<#
.SYNOPSIS
  SPDX-License-Identifier: GPL-3.0-or-later
  Builds the self-contained Dustan Windows stage from reproducible media binaries,
  prunes LibVLC to the source-archived LGPLv2.1+ audio/container plugin subset,
  generates the LibVLC plugin cache, runs exhaustive file and PE import audits,
  compiles Dustan-<Version>-Setup.exe with Inno Setup, and produces the secondary
  portable Dustan-<Version>-win-x64.zip from the same verified payload.

.EXAMPLE
  ./scripts/package-windows.ps1 -Version 2.0.0 -MpvDir deps/mpv -FfmpegDir deps/ffmpeg
#>
param(
    [Parameter(Mandatory = $true)][string]$Version,
    [string]$MpvDir = "deps/mpv",
    [string]$FfmpegDir = "deps/ffmpeg",
    [string]$QtPrefix = "",
    [string]$BuildDir = "Dustan.Qt/build/package-win-x64",
    [string]$OutputDir = "artifacts",
    [string]$IsccPath = "",
    [string]$SignCommand = "",
    [switch]$SkipPortableZip
)
$ErrorActionPreference = "Stop"

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot ".."))

function Resolve-Tool([string]$CommandName, [string[]]$FallbackGlobPaths) {
    $cmd = Get-Command $CommandName -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($pattern in $FallbackGlobPaths) {
        $hit = Get-ChildItem $pattern -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
        if ($hit) { return $hit.FullName }
    }
    return $null
}

$cmakeExe = Resolve-Tool "cmake" @(
    "C:\Program Files\Microsoft Visual Studio\*\*\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe"
)
if (-not $cmakeExe) { throw "cmake.exe not found." }

$ninjaExe = Resolve-Tool "ninja" @(
    "C:\Program Files\Microsoft Visual Studio\*\*\Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe"
)

if (-not $IsccPath) {
    $IsccPath = Resolve-Tool "ISCC" @(
        "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
        "C:\Program Files\Inno Setup 6\ISCC.exe",
        "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
    )
}
if (-not $IsccPath -or -not (Test-Path $IsccPath)) {
    throw "Inno Setup compiler (ISCC.exe) not found. Install Inno Setup 6 or pass -IsccPath."
}

$mpvFull = if ([System.IO.Path]::IsPathRooted($MpvDir)) { $MpvDir } else { Join-Path $repoRoot $MpvDir }
$ffmpegFull = if ([System.IO.Path]::IsPathRooted($FfmpegDir)) { $FfmpegDir } else { Join-Path $repoRoot $FfmpegDir }
$buildFull = if ([System.IO.Path]::IsPathRooted($BuildDir)) { $BuildDir } else { Join-Path $repoRoot $BuildDir }
$outFull = if ([System.IO.Path]::IsPathRooted($OutputDir)) { $OutputDir } else { Join-Path $repoRoot $OutputDir }

# Verify reproducible media binaries & generate MSVC mpv.lib import library
& (Join-Path $PSScriptRoot "fetch-libmpv-windows.ps1") -Destination $mpvFull -FfmpegDestination $ffmpegFull
& (Join-Path $PSScriptRoot "fetch-ffmpeg-windows.ps1") -Destination $ffmpegFull -MpvDestination $mpvFull

$vulkanDll = Join-Path $mpvFull "vulkan-1.dll"
$vulkanArg = if (Test-Path $vulkanDll) { ($vulkanDll -replace '\\','/') } else { "" }

$cmakeArgs = @(
    "-S", (Join-Path $repoRoot "Dustan.Qt"),
    "-B", $buildFull,
    "-G", "Ninja",
    "-DCMAKE_BUILD_TYPE=Release",
    "-DDUSTAN_DEPLOY_QT=ON",
    "-DDUSTAN_VERSION=$Version",
    "-DDUSTAN_RID=win-x64",
    "-DMPV_DIR=$($mpvFull -replace '\\','/')",
    "-DMPV_RUNTIME=$(Join-Path $mpvFull 'libmpv-2.dll' | ForEach-Object { $_ -replace '\\','/' })",
    "-DVULKAN_RUNTIME=$vulkanArg",
    "-DFFMPEG_RUNTIME=$(Join-Path $ffmpegFull 'ffmpeg.exe' | ForEach-Object { $_ -replace '\\','/' })",
    "-DFFPROBE_RUNTIME=$(Join-Path $ffmpegFull 'ffprobe.exe' | ForEach-Object { $_ -replace '\\','/' })"
)
if ($ninjaExe) {
    $cmakeArgs += "-DCMAKE_MAKE_PROGRAM=$($ninjaExe -replace '\\','/')"
}
if ($QtPrefix) {
    $cmakeArgs += "-DCMAKE_PREFIX_PATH=$($QtPrefix -replace '\\','/')"
}

Write-Host "Configuring Dustan.Qt ($Version)..."
& $cmakeExe @cmakeArgs
if ($LASTEXITCODE -ne 0) { throw "CMake configure failed ($LASTEXITCODE)" }

Write-Host "Building Dustan.Qt and Dustan.Bridge..."
& $cmakeExe --build $buildFull
if ($LASTEXITCODE -ne 0) { throw "CMake build failed ($LASTEXITCODE)" }

$payloadRoot = Join-Path $outFull "stage-win-x64"
$payloadDir = Join-Path $payloadRoot "Dustan"
if (Test-Path $payloadRoot) { Remove-Item -Recurse -Force $payloadRoot }
New-Item -ItemType Directory -Force $outFull | Out-Null

Write-Host "Installing and deploying Qt runtime..."
& $cmakeExe --install $buildFull --prefix $payloadDir
if ($LASTEXITCODE -ne 0) { throw "CMake install/deploy failed ($LASTEXITCODE)" }

# Remove debug symbols or standalone redistributable installers if any tool dropped them.
Get-ChildItem $payloadDir -Recurse -Include "*.pdb","*.ilk","vc_redist*.exe" -ErrorAction SilentlyContinue | Remove-Item -Force

# Prune LibVLC plugins to the exact 79 LGPLv2.1+ audio/container/access/output plugins
# used by Dustan.Bridge (--no-video audio playback) whose static contrib sources are
# archived in Dustan-<Version>-third-party-sources.zip.
$vlcPluginsDir = Join-Path $payloadDir "bridge\libvlc\win-x64\plugins"
$allowedVlcPlugins = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
@(
    "access\libfilesystem_plugin.dll",
    "access\libsmb_plugin.dll",
    "access\libidummy_plugin.dll",
    "access\libimem_plugin.dll",
    "access\libaccess_imem_plugin.dll",
    "access\libaccess_concat_plugin.dll",
    "audio_output\libadummy_plugin.dll",
    "audio_output\libafile_plugin.dll",
    "audio_output\libamem_plugin.dll",
    "audio_output\libdirectsound_plugin.dll",
    "audio_output\libmmdevice_plugin.dll",
    "audio_output\libwasapi_plugin.dll",
    "audio_output\libwaveout_plugin.dll",
    "audio_mixer\libfloat_mixer_plugin.dll",
    "audio_mixer\libinteger_mixer_plugin.dll",
    "audio_filter\libaudio_format_plugin.dll",
    "audio_filter\libequalizer_plugin.dll",
    "audio_filter\libgain_plugin.dll",
    "audio_filter\libnormvol_plugin.dll",
    "audio_filter\libparam_eq_plugin.dll",
    "audio_filter\libremap_plugin.dll",
    "audio_filter\libscaletempo_plugin.dll",
    "audio_filter\libscaletempo_pitch_plugin.dll",
    "audio_filter\libsimple_channel_mixer_plugin.dll",
    "audio_filter\libspeex_resampler_plugin.dll",
    "audio_filter\libtrivial_channel_mixer_plugin.dll",
    "audio_filter\libugly_resampler_plugin.dll",
    "codec\libadpcm_plugin.dll",
    "codec\libaes3_plugin.dll",
    "codec\libaraw_plugin.dll",
    "codec\libavcodec_plugin.dll",
    "codec\libddummy_plugin.dll",
    "codec\libdmo_plugin.dll",
    "codec\libedummy_plugin.dll",
    "codec\libflac_plugin.dll",
    "codec\libg711_plugin.dll",
    "codec\liblpcm_plugin.dll",
    "codec\libmft_plugin.dll",
    "codec\libmpg123_plugin.dll",
    "codec\libopus_plugin.dll",
    "codec\libspdif_plugin.dll",
    "codec\libspeex_plugin.dll",
    "codec\libuleaddvaudio_plugin.dll",
    "codec\libvorbis_plugin.dll",
    "demux\libaiff_plugin.dll",
    "demux\libasf_plugin.dll",
    "demux\libau_plugin.dll",
    "demux\libcaf_plugin.dll",
    "demux\libdirectory_demux_plugin.dll",
    "demux\libes_plugin.dll",
    "demux\libflacsys_plugin.dll",
    "demux\libmkv_plugin.dll",
    "demux\libmp4_plugin.dll",
    "demux\libnoseek_plugin.dll",
    "demux\libogg_plugin.dll",
    "demux\libplaylist_plugin.dll",
    "demux\librawaud_plugin.dll",
    "demux\libtta_plugin.dll",
    "demux\libvoc_plugin.dll",
    "demux\libwav_plugin.dll",
    "demux\libxa_plugin.dll",
    "keystore\libfile_keystore_plugin.dll",
    "keystore\libmemory_keystore_plugin.dll",
    "logger\libconsole_logger_plugin.dll",
    "meta_engine\libfolder_plugin.dll",
    "meta_engine\libtaglib_plugin.dll",
    "packetizer\libpacketizer_copy_plugin.dll",
    "packetizer\libpacketizer_dts_plugin.dll",
    "packetizer\libpacketizer_flac_plugin.dll",
    "packetizer\libpacketizer_mlp_plugin.dll",
    "packetizer\libpacketizer_mpeg4audio_plugin.dll",
    "packetizer\libpacketizer_mpegaudio_plugin.dll",
    "stream_filter\libcache_block_plugin.dll",
    "stream_filter\libcache_read_plugin.dll",
    "stream_filter\libinflate_plugin.dll",
    "stream_filter\libprefetch_plugin.dll",
    "stream_filter\librecord_plugin.dll",
    "stream_filter\libskiptags_plugin.dll",
    "video_output\libvdummy_plugin.dll"
) | ForEach-Object { [void]$allowedVlcPlugins.Add($_) }

foreach ($file in Get-ChildItem $vlcPluginsDir -Recurse -File) {
    $rel = $file.FullName.Substring($vlcPluginsDir.Length + 1)
    if (-not $allowedVlcPlugins.Contains($rel)) {
        Remove-Item -Force $file.FullName
    }
}
Get-ChildItem $vlcPluginsDir -Directory | Where-Object { (Get-ChildItem $_.FullName -Recurse -File).Count -eq 0 } |
    Remove-Item -Recurse -Force

# Remove unused 32-bit win-x86 LibVLC payload, unused VLC lua/hrtfs folders, and SDK .lib files
foreach ($unusedVlcPath in @(
    (Join-Path $payloadDir "bridge\libvlc\win-x86"),
    (Join-Path $payloadDir "bridge\libvlc\win-x64\lua"),
    (Join-Path $payloadDir "bridge\libvlc\win-x64\hrtfs"),
    (Join-Path $payloadDir "bridge\libvlc\win-x64\libvlc.lib"),
    (Join-Path $payloadDir "bridge\libvlc\win-x64\libvlccore.lib")
)) {
    if (Test-Path $unusedVlcPath) { Remove-Item -Recurse -Force $unusedVlcPath }
}

Write-Host "Generating LibVLC plugin cache (plugins.dat)..."
$bridgeExe = Join-Path $payloadDir "bridge\Dustan.Bridge.exe"
& $bridgeExe --generate-vlc-cache
if ($LASTEXITCODE -ne 0) { throw "Dustan.Bridge.exe --generate-vlc-cache failed ($LASTEXITCODE)" }
$vlcCache = Join-Path $payloadDir "bridge\libvlc\win-x64\plugins\plugins.dat"
if (-not (Test-Path $vlcCache) -or (Get-Item $vlcCache).Length -lt 256) {
    throw "LibVLC plugins.dat was not generated at $vlcCache"
}

function Invoke-SignFile([string]$FilePath) {
    if (-not $SignCommand) { return }
    $expanded = $SignCommand.Replace('$f', "`"$FilePath`"")
    Write-Host "Signing $FilePath"
    Invoke-Expression $expanded
    if ($LASTEXITCODE -ne 0) { throw "Code signing failed for $FilePath ($LASTEXITCODE)" }
}

if ($SignCommand) {
    foreach ($rel in @("Dustan.exe", "bridge\Dustan.Bridge.exe", "bridge\Dustan.Bridge.dll", "bridge\Dustan.Core.dll")) {
        Invoke-SignFile (Join-Path $payloadDir $rel)
    }
}

Write-Host "Auditing staged Windows payload before compiling installer..."
& (Join-Path $PSScriptRoot "verify-windows-package.ps1") -StageDir $payloadDir -StageOnly

# Compute 4-part numeric version for Win32 PE metadata (e.g. 2.0.1-rc.1 -> 2.0.1.0).
if ($Version -match '^(\d+)\.(\d+)\.(\d+)') {
    $numericVersion = "$($Matches[1]).$($Matches[2]).$($Matches[3]).0"
} else {
    $numericVersion = "2.0.0.0"
}

$issPath = Join-Path $repoRoot "Dustan.Qt\packaging\dustan.iss"
$isccArgs = @(
    "/Q",
    "/DAppVersion=$Version",
    "/DNumericVersion=$numericVersion",
    "/DStageDir=$payloadDir",
    "/DOutputDir=$outFull"
)
if ($SignCommand) {
    $isccArgs += "/S`"custom=$SignCommand`""
    $isccArgs += "/DSignToolCommand=`"$SignCommand`""
}
$isccArgs += $issPath

Write-Host "Compiling Dustan-$Version-Setup.exe with Inno Setup..."
& $IsccPath @isccArgs
if ($LASTEXITCODE -ne 0) { throw "ISCC.exe failed ($LASTEXITCODE)" }

$setupExe = Join-Path $outFull "Dustan-$Version-Setup.exe"
if (-not (Test-Path $setupExe)) { throw "Expected installer not found: $setupExe" }

$produced = @($setupExe)

if (-not $SkipPortableZip) {
    $zipPath = Join-Path $outFull "Dustan-$Version-win-x64.zip"
    if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
    Write-Host "Creating secondary portable archive $zipPath..."
    & $cmakeExe -E chdir $payloadRoot $cmakeExe -E tar cf $zipPath --format=zip Dustan
    if ($LASTEXITCODE -ne 0) { throw "Failed creating portable zip $zipPath" }
    $produced += $zipPath
}

$checksumFile = Join-Path $outFull "Dustan-$Version-win-x64.sha256"
$checksumLines = foreach ($file in $produced) {
    $hash = (Get-FileHash $file -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $([System.IO.Path]::GetFileName($file))"
}
$checksumLines | Set-Content -Encoding ASCII $checksumFile

Write-Host "Windows packaging complete:"
foreach ($f in ($produced + $checksumFile)) {
    $item = Get-Item $f
    Write-Host ("  {0} ({1:N2} MB)" -f $item.FullName, ($item.Length / 1MB))
}
