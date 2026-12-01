<#
.SYNOPSIS
  Builds the self-contained Dustan Windows stage, generates the LibVLC plugin cache,
  audits bundled runtime files and PE imports, compiles Dustan-<Version>-Setup.exe
  with Inno Setup, and produces the secondary portable Dustan-<Version>-win-x64.zip
  from the same verified payload.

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

if (-not (Test-Path (Join-Path $mpvFull "libmpv-2.dll")) -or -not (Test-Path (Join-Path $mpvFull "vulkan-1.dll")) -or -not (Test-Path (Join-Path $mpvFull "mpv.lib"))) {
    & (Join-Path $PSScriptRoot "fetch-libmpv-windows.ps1") -Destination $mpvFull
}
if (-not (Test-Path (Join-Path $ffmpegFull "ffmpeg.exe")) -or -not (Test-Path (Join-Path $ffmpegFull "ffprobe.exe"))) {
    & (Join-Path $PSScriptRoot "fetch-ffmpeg-windows.ps1") -Destination $ffmpegFull
}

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
    "-DVULKAN_RUNTIME=$(Join-Path $mpvFull 'vulkan-1.dll' | ForEach-Object { $_ -replace '\\','/' })",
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

Write-Host "Generating LibVLC plugin cache (plugins.dat)..."
$bridgeExe = Join-Path $payloadDir "bridge\Dustan.Bridge.exe"
& $bridgeExe --generate-vlc-cache
if ($LASTEXITCODE -ne 0) { throw "Dustan.Bridge.exe --generate-vlc-cache failed ($LASTEXITCODE)" }
$vlcCache = Join-Path $payloadDir "bridge\libvlc\win-x64\plugins\plugins.dat"
if (-not (Test-Path $vlcCache) -or (Get-Item $vlcCache).Length -lt 1024) {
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
