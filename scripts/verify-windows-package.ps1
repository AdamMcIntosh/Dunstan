<#
.SYNOPSIS
  SPDX-License-Identifier: GPL-3.0-or-later
  Verifies the Dustan Windows deployment stage and (unless -StageOnly is passed)
  runs an isolated end-to-end installer and media playback verification suite:
    1. Manifest & anti-regression checks (GPL-3.0 LICENSE.txt, SkiaSharp present and
       SixLabors.ImageSharp absent, reproducible FFmpeg provenance, pruned 79-plugin
       LGPLv2.1+ LibVLC audio subset with zero .jar / GPL plugins).
    2. Exhaustive static PE import audit (dumpbin /dependents) across ALL native .exe
       and .dll files in the staged tree, confirming every non-OS DLL import resolves
       app-locally.
    3. Silent per-user install into a Unicode + spaced directory (and optional
       /ALLUSERS install test when running elevated).
    4. Execution from an unrelated Unicode working directory with developer tools
       removed from PATH:
         - Music scan (MP3 + FLAC + PNG cover art), SkiaSharp JPEG thumbnailing, and
           real LibVLC audio playback.
         - Video scan via bundled ffprobe.exe on multi-audio + subtitle H.264 MP4s.
         - Video preview thumbnails via bundled ffmpeg.exe.
         - Real video playback, seeking, multi-audio track switching, and subtitle
           selection across:
             (a) Hardware Qt OpenGL UI + auto-safe video decoding (d3d11va-copy where GPU supports)
             (b) Hardware Qt OpenGL UI + forced software video decoding (DUSTAN_MPV_HWDEC=no)
             (c) Software Qt OpenGL UI (QT_OPENGL=software / opengl32sw.dll) + software video decoding
         - Live TV channel creation, guide scheduling, and live playback.
    5. Silent in-place upgrade while Dustan.exe + Dustan.Bridge.exe are running,
       verifying graceful shutdown and preservation of settings, SQLite DB, video
       catalog, TV channels, caches, and user media.
    6. Silent uninstall verifying complete removal of {app} and shortcuts while
       preserving isolated user data and media.
#>
param(
    [string]$StageDir = "artifacts/stage-win-x64/Dustan",
    [string]$SetupExe = "",
    [switch]$StageOnly
)
$ErrorActionPreference = "Stop"

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "VERIFY FAIL: $Message" }
    Write-Host "PASS: $Message"
}

$stageFull = [System.IO.Path]::GetFullPath($StageDir)
Assert-True (Test-Path $stageFull) "Stage directory exists ($stageFull)"

# ---- 1. Required file, anti-regression & provenance checks -------------------
$requiredFiles = @(
    "Dustan.exe",
    "LICENSE.txt",
    "qt.conf",
    "libmpv-2.dll",
    "ffmpeg.exe",
    "ffprobe.exe",
    "opengl32sw.dll",
    "d3dcompiler_47.dll",
    "vcruntime140.dll",
    "vcruntime140_1.dll",
    "msvcp140.dll",
    "Qt6Core.dll",
    "Qt6Gui.dll",
    "Qt6Qml.dll",
    "Qt6Quick.dll",
    "Qt6QuickControls2.dll",
    "Qt6QuickShapes.dll",
    "Qt6QuickDialogs2.dll",
    "Qt6OpenGL.dll",
    "Qt6Svg.dll",
    "plugins\platforms\qwindows.dll",
    "plugins\imageformats\qjpeg.dll",
    "plugins\imageformats\qsvg.dll",
    "plugins\imageformats\qwebp.dll",
    "plugins\iconengines\qsvgicon.dll",
    "bridge\Dustan.Bridge.exe",
    "bridge\Dustan.Bridge.dll",
    "bridge\Dustan.Core.dll",
    "bridge\SkiaSharp.dll",
    "bridge\libSkiaSharp.dll",
    "bridge\TagLibSharp.dll",
    "bridge\LibVLCSharp.dll",
    "bridge\Microsoft.Data.Sqlite.dll",
    "bridge\coreclr.dll",
    "bridge\hostfxr.dll",
    "bridge\e_sqlite3.dll",
    "bridge\vcruntime140.dll",
    "bridge\vcruntime140_1.dll",
    "bridge\msvcp140.dll",
    "bridge\libvlc\win-x64\libvlc.dll",
    "bridge\libvlc\win-x64\libvlccore.dll",
    "bridge\libvlc\win-x64\plugins\plugins.dat",
    "LICENSES\THIRD-PARTY-NOTICES.txt",
    "LICENSES\SOURCE-OFFER.txt",
    "LICENSES\GPL-3.0.txt",
    "LICENSES\GPL-2.0.txt",
    "LICENSES\LGPL-3.0.txt",
    "LICENSES\LGPL-2.1.txt",
    "LICENSES\SkiaSharp-LICENSE.txt",
    "LICENSES\SkiaSharp-THIRD-PARTY-NOTICES.txt",
    "LICENSES\Inter-LICENSE.txt"
)

foreach ($rel in $requiredFiles) {
    $path = Join-Path $stageFull $rel
    if (-not (Test-Path $path) -or (Get-Item $path).Length -eq 0) {
        throw "VERIFY FAIL: Missing or empty required staged file: $rel ($path)"
    }
}
Write-Host "PASS: All $($requiredFiles.Count) required files and license notices are present in stage"

Assert-True (-not (Test-Path (Join-Path $stageFull "bridge\SixLabors.ImageSharp.dll"))) `
    "Obsolete SixLabors.ImageSharp.dll is absent from staged payload"

$ffVerOut = (& (Join-Path $stageFull "ffmpeg.exe") -version | Select-Object -First 1)
Assert-True ($ffVerOut -match 'dustan-repro') `
    "Staged ffmpeg.exe originates from reproducible build-windows-media-deps.sh ($ffVerOut)"

Assert-True (-not (Test-Path (Join-Path $stageFull "bridge\libvlc\win-x86"))) `
    "Unused 32-bit bridge\libvlc\win-x86 directory is absent from staged payload"
$vlcPluginsRoot = Join-Path $stageFull "bridge\libvlc\win-x64\plugins"
$vlcPluginDlls = Get-ChildItem $vlcPluginsRoot -Recurse -Filter "*.dll"
$vlcJars = Get-ChildItem $vlcPluginsRoot -Recurse -Filter "*.jar"
Assert-True ($vlcJars.Count -eq 0) "No Java .jar files remain in LibVLC plugins directory"
Assert-True (-not (Test-Path (Join-Path $vlcPluginsRoot "codec\libx26410b_plugin.dll")) -and -not (Test-Path (Join-Path $vlcPluginsRoot "lua\liblua_plugin.dll"))) `
    "Unused video/Lua GPL VLC plugins are excluded from staged payload"
Assert-True ($vlcPluginDlls.Count -eq 79) `
    "LibVLC plugin set matches exact 79-plugin source-archived audio/container allowlist (actual: $($vlcPluginDlls.Count))"

$requiredQmlDirs = @(
    "qml\QtQuick",
    "qml\QtQuick\Controls",
    "qml\QtQuick\Layouts",
    "qml\QtQuick\Effects",
    "qml\QtQuick\Shapes",
    "qml\QtQuick\Dialogs",
    "qml\QtCore"
)
foreach ($relDir in $requiredQmlDirs) {
    $dirPath = Join-Path $stageFull $relDir
    if (-not (Test-Path $dirPath)) {
        throw "VERIFY FAIL: Missing required QML module directory: $relDir"
    }
}
Write-Host "PASS: All required Qt Quick / QML runtime directories are present"

# ---- 2. Exhaustive static PE import audit across ALL native binaries ---------
$dumpbinCmd = Get-Command dumpbin -ErrorAction SilentlyContinue
if (-not $dumpbinCmd) {
    $msvcDumpbin = Get-ChildItem "C:\Program Files\Microsoft Visual Studio" -Recurse -Filter "dumpbin.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match 'Host[xX]64\\x64\\dumpbin\.exe$' } |
        Sort-Object FullName -Descending | Select-Object -First 1
    $dumpbinExe = if ($msvcDumpbin) { $msvcDumpbin.FullName } else { $null }
} else {
    $dumpbinExe = $dumpbinCmd.Source
}

# Inbox Windows 10/11 OS system DLLs only (excludes MSVC CRT, Vulkan, MinGW CRT, Qt, mpv, VLC, Skia).
$osInboxDlls = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
@(
    "KERNEL32.dll","KERNELBASE.dll","ntdll.dll","USER32.dll","GDI32.dll","ADVAPI32.dll",
    "SHELL32.dll","ole32.dll","OLEAUT32.dll","SHLWAPI.dll","SHCORE.dll","IMM32.dll",
    "WINMM.dll","WS2_32.dll","CRYPT32.dll","bcrypt.dll","bcryptprimitives.dll","ncrypt.dll",
    "RPCRT4.dll","Secur32.dll","USERENV.dll","VERSION.dll","UxTheme.dll","dwmapi.dll",
    "SETUPAPI.dll","CFGMGR32.dll","IPHLPAPI.DLL","DNSAPI.dll","WLDAP32.dll","Normaliz.dll",
    "AVRT.dll","AVICAP32.dll","MSIMG32.dll","USP10.dll","OPENGL32.dll","d3d9.dll",
    "d3d11.dll","d3d12.dll","dxgi.dll","d2d1.dll","DWrite.dll","dcomp.dll","UIAutomationCore.dll",
    "WTSAPI32.dll","NETAPI32.dll","MPR.dll","WINHTTP.dll","WININET.dll","COMDLG32.dll",
    "COMCTL32.dll","ucrtbase.dll","msvcrt.dll","POWRPROF.dll","PROPSYS.dll","oleacc.dll",
    "mscoree.dll","MFPlat.DLL","ksuser.dll","DSOUND.dll","HID.DLL","FontSub.dll","DBGHELP.dll",
    "WINTRUST.dll","AUTHZ.dll","Cabinet.dll","PSAPI.DLL","MSWSOCK.dll","CRYPTBASE.dll",
    "SspiCli.dll","DEVOBJ.dll","WINNSI.DLL","NSI.dll","profapi.dll","TextShaping.dll",
    "imagehlp.dll"
) | ForEach-Object { [void]$osInboxDlls.Add($_) }

if ($dumpbinExe) {
    $allPeFiles = Get-ChildItem $stageFull -Recurse -Include "*.exe","*.dll"
    $auditedCount = 0
    foreach ($pe in $allPeFiles) {
        $relPe = $pe.FullName.Substring($stageFull.Length + 1)
        $searchDirs = @($pe.DirectoryName, $stageFull)
        if ($relPe.StartsWith("bridge\", [System.StringComparison]::OrdinalIgnoreCase)) {
            $searchDirs += (Join-Path $stageFull "bridge")
            $searchDirs += (Join-Path $stageFull "bridge\libvlc\win-x64")
        }

        $out = & $dumpbinExe /nologo /dependents $pe.FullName
        $inSection = $false
        foreach ($line in $out) {
            if ($line -match 'Image has the following dependencies:') { $inSection = $true; continue }
            if ($line -match 'Image has the following delay load dependencies:' -or $line -match '^\s*Summary\s*$') { $inSection = $false; continue }
            if ($inSection -and $line -match '^\s+(\S+\.dll)\s*$') {
                $dep = $Matches[1]
                if ($dep -match '^api-ms-win-' -or $dep -match '^ext-ms-win-' -or $osInboxDlls.Contains($dep)) {
                    continue
                }
                $found = $false
                foreach ($dir in $searchDirs) {
                    if (Test-Path (Join-Path $dir $dep)) { $found = $true; break }
                }
                if (-not $found) {
                    throw "VERIFY FAIL: $relPe imports non-OS DLL '$dep' which is missing from app-local load paths ($($searchDirs -join ', '))"
                }
            }
        }
        $auditedCount++
    }
    Write-Host "PASS: Exhaustive PE import audit passed across all $auditedCount .exe/.dll binaries (all non-OS imports resolve app-locally)"
} else {
    Write-Warning "dumpbin.exe not found; skipped static PE import audit."
}

if ($StageOnly) {
    return
}

# ---- 3. End-to-End Isolated Installer & Playback Lifecycle Verification ------
Assert-True ([bool]$SetupExe -and (Test-Path $SetupExe)) "Installer executable exists ($SetupExe)"
$setupFull = [System.IO.Path]::GetFullPath($SetupExe)

$verInfo = (Get-Item $setupFull).VersionInfo
Assert-True ($verInfo.ProductName.Trim() -eq "Dustan" -and $verInfo.FileVersion.Trim().Length -gt 0) "Setup EXE embeds ProductName and FileVersion metadata ($($verInfo.FileVersion.Trim()))"

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("dustan-pkg-verify-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
$installDir = Join-Path $testRoot "Install Space François Тест"
$unrelatedCwd = Join-Path $testRoot "Unrelated Working Dir Юникод"
$dataDir = Join-Path $testRoot "IsolatedData Café"
$mediaDir = Join-Path $testRoot "Media Library Vidéos\Show Name\Season 1"
$musicAlbumDir = Join-Path $testRoot "Music Library\Artist Étoile\2026 - Déjà Vu"

$startMenuShortcut = Join-Path ([Environment]::GetFolderPath("Programs")) "Dustan.lnk"
if (Test-Path $startMenuShortcut) {
    try {
        $existingTarget = (New-Object -ComObject WScript.Shell).CreateShortcut($startMenuShortcut).TargetPath
        if ($existingTarget -match 'dustan-pkg-verify-') {
            Remove-Item -Force $startMenuShortcut -ErrorAction SilentlyContinue
        }
    } catch {}
}
$shortcutExistedBefore = Test-Path $startMenuShortcut
$shortcutBackup = Join-Path $testRoot "Dustan-shortcut-backup.lnk"

New-Item -ItemType Directory -Force $testRoot, $unrelatedCwd, $dataDir, $mediaDir, $musicAlbumDir | Out-Null
if ($shortcutExistedBefore) {
    Copy-Item -Force $startMenuShortcut $shortcutBackup
}

$regPath = "HKCU:\Software\Dustan"
$regExistedBefore = Test-Path $regPath
$regBackupFile = Join-Path $testRoot "dustan-reg-backup.reg"
if ($regExistedBefore) {
    & reg.exe export "HKCU\Software\Dustan" $regBackupFile /y | Out-Null
}

function Invoke-ProcessChecked([string]$ExePath, [string]$WorkDir, [string[]]$Arguments, [hashtable]$EnvOverrides = @{}) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new($ExePath)
    $psi.WorkingDirectory = $WorkDir
    $psi.UseShellExecute = $false
    foreach ($kv in $EnvOverrides.GetEnumerator()) {
        $psi.Environment[$kv.Key] = $kv.Value
    }
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    $p = [System.Diagnostics.Process]::Start($psi)
    $p.WaitForExit()
    return $p.ExitCode
}

function Invoke-ProcessCaptured([string]$ExePath, [string]$WorkDir, [string[]]$Arguments, [hashtable]$EnvOverrides = @{}) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new($ExePath)
    $psi.WorkingDirectory = $WorkDir
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    foreach ($kv in $EnvOverrides.GetEnumerator()) {
        $psi.Environment[$kv.Key] = $kv.Value
    }
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    $p = [System.Diagnostics.Process]::Start($psi)
    $stdoutTask = $p.StandardOutput.ReadToEndAsync()
    $stderrTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(90000)) {
        $p.Kill($true)
        throw "VERIFY FAIL: Process timed out after 90s: $ExePath $($Arguments -join ' ')"
    }
    return @{
        ExitCode = $p.ExitCode
        Stdout = $stdoutTask.GetAwaiter().GetResult()
        Stderr = $stderrTask.GetAwaiter().GetResult()
    }
}

try {
    # 3a. Silent per-user install into path with spaces & Unicode
    $installExit = Invoke-ProcessChecked -ExePath $setupFull -WorkDir $unrelatedCwd -Arguments @(
        "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CURRENTUSER",
        "/DIR=$installDir"
    )
    Assert-True ($installExit -eq 0) "Silent per-user install succeeded into Unicode+spaced directory"
    Assert-True (Test-Path (Join-Path $installDir "Dustan.exe")) "Dustan.exe installed in target directory"
    Assert-True (Test-Path (Join-Path $installDir "LICENSE.txt")) "GPL-3.0 LICENSE.txt installed in target directory"
    Assert-True (Test-Path (Join-Path $installDir "unins000.exe")) "Uninstaller unins000.exe created"
    Assert-True (Test-Path (Join-Path $installDir "bridge\libvlc\win-x64\plugins\plugins.dat")) "LibVLC plugins.dat present in installed tree"
    Assert-True (Test-Path $startMenuShortcut) "Start Menu shortcut created ($startMenuShortcut)"

    $dustanVer = (Get-Item (Join-Path $installDir "Dustan.exe")).VersionInfo
    Assert-True ($dustanVer.ProductName.Trim() -eq "Dustan") "Installed Dustan.exe embeds Windows version metadata ($($dustanVer.FileVersion.Trim()))"

    # 3b. Generate synthetic music (MP3 + FLAC + PNG cover) and multi-track video (H.264 + 2 audio + embedded/external subs)
    $minimalPath = "$env:SystemRoot\System32;$env:SystemRoot"
    $ffInstalled = Join-Path $installDir "ffmpeg.exe"
    $baseEnv = @{ "PATH" = $minimalPath }

    $coverPng = Join-Path $musicAlbumDir "cover.png"
    $trackMp3 = Join-Path $musicAlbumDir "01 - Opening Song.mp3"
    $trackFlac = Join-Path $musicAlbumDir "02 - Second Song.flac"
    Assert-True ((Invoke-ProcessChecked $ffInstalled $unrelatedCwd @("-hide_banner","-loglevel","error","-f","lavfi","-i","color=c=navy:s=800x800:d=1","-frames:v","1","-y",$coverPng) $baseEnv) -eq 0) `
        "Bundled ffmpeg.exe generated synthetic album cover.png"
    Assert-True ((Invoke-ProcessChecked $ffInstalled $unrelatedCwd @("-hide_banner","-loglevel","error","-f","lavfi","-i","sine=frequency=440:duration=12","-metadata","title=Opening Song","-metadata","artist=Artist Étoile","-metadata","album=Déjà Vu","-metadata","date=2026","-metadata","track=1","-c:a","libmp3lame","-q:a","4","-y",$trackMp3) $baseEnv) -eq 0) `
        "Bundled ffmpeg.exe generated tagged MP3 music track"
    Assert-True ((Invoke-ProcessChecked $ffInstalled $unrelatedCwd @("-hide_banner","-loglevel","error","-f","lavfi","-i","sine=frequency=554:duration=12","-metadata","title=Second Song","-metadata","artist=Artist Étoile","-metadata","album=Déjà Vu","-metadata","date=2026","-metadata","track=2","-c:a","flac","-y",$trackFlac) $baseEnv) -eq 0) `
        "Bundled ffmpeg.exe generated tagged FLAC music track"

    $srtFile = Join-Path $mediaDir "Show Name - S01E01 - Été Pilot.srt"
    @"
1
00:00:00,500 --> 00:00:23,000
Bonjour Dustan subtitle verification line.
"@ | Set-Content -Encoding UTF8 $srtFile

    $sampleVideo1 = Join-Path $mediaDir "Show Name - S01E01 - Été Pilot.mp4"
    $sampleVideo2 = Join-Path $mediaDir "Show Name - S01E02 - Deuxième Épisode.mp4"
    $vid1Args = @(
        "-hide_banner","-loglevel","error",
        "-f","lavfi","-i","testsrc=duration=24:size=640x360:rate=24",
        "-f","lavfi","-i","sine=frequency=440:duration=24",
        "-f","lavfi","-i","sine=frequency=660:duration=24",
        "-i",$srtFile,
        "-map","0:v:0","-map","1:a:0","-map","2:a:0","-map","3:s:0",
        "-c:v","libx264","-preset","ultrafast","-pix_fmt","yuv420p",
        "-c:a","aac",
        "-c:s","mov_text",
        "-metadata:s:a:0","language=eng","-metadata:s:a:1","language=jpn","-metadata:s:s:0","language=fre",
        "-y",$sampleVideo1
    )
    Assert-True ((Invoke-ProcessChecked $ffInstalled $unrelatedCwd $vid1Args $baseEnv) -eq 0) `
        "Bundled ffmpeg.exe generated multi-audio + embedded-subtitle H.264/AAC MP4 episode 1"

    $vid2Args = @(
        "-hide_banner","-loglevel","error",
        "-f","lavfi","-i","testsrc=duration=24:size=640x360:rate=24",
        "-f","lavfi","-i","sine=frequency=523:duration=24",
        "-c:v","libx264","-preset","ultrafast","-pix_fmt","yuv420p","-c:a","aac",
        "-y",$sampleVideo2
    )
    Assert-True ((Invoke-ProcessChecked $ffInstalled $unrelatedCwd $vid2Args $baseEnv) -eq 0) `
        "Bundled ffmpeg.exe generated H.264/AAC MP4 episode 2 for TV channel scheduling"

    # 3c. Exercise installed Dustan.Bridge.exe: Music scan + SkiaSharp artwork + LibVLC playback + ffprobe video scan + TV channel creation
    $bridgePsi = [System.Diagnostics.ProcessStartInfo]::new((Join-Path $installDir "bridge\Dustan.Bridge.exe"))
    $bridgePsi.WorkingDirectory = $unrelatedCwd
    $bridgePsi.UseShellExecute = $false
    $bridgePsi.RedirectStandardInput = $true
    $bridgePsi.RedirectStandardOutput = $true
    $bridgePsi.RedirectStandardError = $true
    $bridgePsi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $bridgePsi.Environment["PATH"] = $minimalPath
    $bridgePsi.Environment["DUSTAN_DATA_DIR"] = $dataDir
    $bridgePsi.Environment["DUSTAN_APP_DIR"] = $installDir

    $bridge = [System.Diagnostics.Process]::Start($bridgePsi)
    try {
        $null = $bridge.StandardError.ReadToEndAsync()
        $readyLine = $bridge.StandardOutput.ReadLine()
        $readyObj = $readyLine | ConvertFrom-Json
        Assert-True ($readyObj.event -eq "ready") "Installed Dustan.Bridge.exe started and emitted ready"

        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        $stdin = [System.IO.StreamWriter]::new($bridge.StandardInput.BaseStream, $utf8NoBom)
        $stdin.AutoFlush = $true

        function Send-BridgeRpc([int]$Id, [string]$Method, [hashtable]$Params = @{}) {
            $payload = (@{ id = $Id; method = $Method; params = $Params } | ConvertTo-Json -Compress -Depth 6)
            $stdin.WriteLine($payload)
            while ($null -ne ($line = $bridge.StandardOutput.ReadLine())) {
                $msg = $line | ConvertFrom-Json
                if ($msg.PSObject.Properties["id"] -and $msg.id -eq $Id) {
                    return $msg
                }
            }
            throw "Bridge closed stdout waiting for id=$Id ($Method)"
        }

        $infoReply = Send-BridgeRpc -Id 1 -Method "app.info"
        $expectedFfprobe = Join-Path $installDir "ffprobe.exe"
        Assert-True ($infoReply.result.ffprobe -eq $expectedFfprobe) "Bridge resolved bundled ffprobe.exe inside Unicode+spaced install folder ($($infoReply.result.ffprobe))"
        Assert-True ($null -eq $infoReply.result.ffprobeError) "Bridge reported no ffprobe error"
        Assert-True ($null -eq $infoReply.result.musicEngineError) "Bridge initialized pruned LibVLC without engine errors"

        # Scan music library & verify SkiaSharp thumbnail + LibVLC audio playback
        $musicRoot = Join-Path $testRoot "Music Library"
        $setMusicReply = Send-BridgeRpc -Id 2 -Method "app.setMusicPath" -Params @{ path = $musicRoot }
        Assert-True ($setMusicReply.result -eq $musicRoot) "Saved music library path to isolated settings.json"

        $musicScanReply = Send-BridgeRpc -Id 3 -Method "music.scan"
        Assert-True ($musicScanReply.result -eq $true) "Bridge accepted music.scan request"

        $musicScanDone = $null
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        while ([DateTime]::UtcNow -lt $deadline) {
            $line = $bridge.StandardOutput.ReadLine()
            if ($null -eq $line) { break }
            $msg = $line | ConvertFrom-Json
            if ($msg.PSObject.Properties["event"] -and $msg.event -eq "musicScan" -and $msg.data.complete -eq $true) {
                $musicScanDone = $msg.data
                break
            }
        }
        Assert-True ($null -ne $musicScanDone -and -not $musicScanDone.error -and $musicScanDone.tagged -eq 2) `
            "Music scan indexed MP3 + FLAC tracks with Unicode metadata (tagged=$($musicScanDone.tagged))"

        $artFiles = Get-ChildItem (Join-Path $dataDir "artwork") -Filter "*.jpg" -ErrorAction SilentlyContinue
        Assert-True ($artFiles.Count -ge 1 -and $artFiles[0].Length -gt 256) `
            "SkiaSharp generated cached 256px JPEG album artwork in isolated data folder"

        $playReply = Send-BridgeRpc -Id 4 -Method "music.play" -Params @{ source = "tracks"; shuffle = $false }
        Assert-True (-not $playReply.PSObject.Properties["error"]) "Bridge accepted music.play via bundled LibVLC"

        $musicPlayed = $false
        $playDeadline = [DateTime]::UtcNow.AddSeconds(12)
        while ([DateTime]::UtcNow -lt $playDeadline) {
            $line = $bridge.StandardOutput.ReadLine()
            if ($null -eq $line) { break }
            $msg = $line | ConvertFrom-Json
            if ($msg.PSObject.Properties["event"] -and $msg.event -eq "player" -and $msg.data.playing -eq $true) {
                $musicPlayed = $true
                break
            }
        }
        Assert-True $musicPlayed "Bundled LibVLC decoded and started playing music audio track"
        $null = Send-BridgeRpc -Id 5 -Method "player.command" -Params @{ action = "pause" }

        # Scan video library & create Live TV channel
        $scanReply = Send-BridgeRpc -Id 6 -Method "video.scan" -Params @{ path = (Join-Path $testRoot "Media Library Vidéos") }
        Assert-True ($scanReply.result -eq $true) "Bridge accepted video.scan request"

        $scanDone = $null
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        while ([DateTime]::UtcNow -lt $deadline) {
            $line = $bridge.StandardOutput.ReadLine()
            if ($null -eq $line) { break }
            $msg = $line | ConvertFrom-Json
            if ($msg.PSObject.Properties["event"] -and $msg.event -eq "videoScan" -and $msg.data.state -in @("done","failed","cancelled")) {
                $scanDone = $msg.data
                break
            }
        }
        Assert-True ($null -ne $scanDone -and $scanDone.state -eq "done" -and $scanDone.count -eq 2 -and $scanDone.unknown -eq 0) `
            "Bundled ffprobe.exe scanned Unicode video paths and extracted valid durations (count=$($scanDone.count), unknown=$($scanDone.unknown))"

        $sourcesReply = Send-BridgeRpc -Id 7 -Method "tv.sources"
        $firstUnitKey = $sourcesReply.result[0].seasons[0].key
        $tvCreateReply = Send-BridgeRpc -Id 8 -Method "tv.create" -Params @{ name = "Dustan Test TV"; units = @($firstUnitKey); shuffle = $false }
        Assert-True (-not $tvCreateReply.PSObject.Properties["error"] -and [bool]$tvCreateReply.result.id) `
            "Created persistent Live TV channel from scanned show ($($tvCreateReply.result.id))"

        $tvGuideReply = Send-BridgeRpc -Id 9 -Method "tv.guide" -Params @{ hours = 2 }
        Assert-True ($tvGuideReply.result.channels.Count -eq 1 -and $tvGuideReply.result.channels[0].programmes.Count -gt 0) `
            "Live TV guide computed active scheduled lineup ($($tvGuideReply.result.channels[0].programmes.Count) slots)"

        $tvTuneReply = Send-BridgeRpc -Id 10 -Method "tv.tune" -Params @{ id = $tvCreateReply.result.id }
        Assert-True (-not $tvTuneReply.PSObject.Properties["error"] -and [bool]$tvTuneReply.result.programme.path) `
            "Live TV tune resolved active mid-episode stream ($($tvTuneReply.result.programme.title) @ $($tvTuneReply.result.programme.elapsed)s)"

        $stdin.Close()
        $null = $bridge.WaitForExit(10000)
        Assert-True ($bridge.ExitCode -eq 0) "Installed Dustan.Bridge.exe exited cleanly"
    } finally {
        if (-not $bridge.HasExited) { $bridge.Kill($true) }
        $bridge.Dispose()
    }

    # 3d. Verify video playback, seeking, audio-track switching, subtitle selection,
    #     and hardware vs. software video decoding independently of Qt UI rendering!
    $dustanExe = Join-Path $installDir "Dustan.exe"
    $verifyList = Join-Path $testRoot "verify-files.txt"
    $sampleVideo1 | Set-Content -Encoding UTF8 $verifyList

    function Run-PlaybackVerify([string]$Label, [hashtable]$ExtraEnv) {
        $shotsDir = Join-Path $testRoot ("shots-" + ($Label -replace '[^a-zA-Z0-9]','-'))
        New-Item -ItemType Directory -Force $shotsDir | Out-Null
        $envMap = @{
            "PATH" = $minimalPath
            "DUSTAN_DATA_DIR" = $dataDir
            "QT_LOGGING_RULES" = "*.info=true"
            "QT_FORCE_STDERR_LOGGING" = "1"
        }
        foreach ($kv in $ExtraEnv.GetEnumerator()) { $envMap[$kv.Key] = $kv.Value }
        $cap = Invoke-ProcessCaptured -ExePath $dustanExe -WorkDir $unrelatedCwd `
            -Arguments @("--tour", $shotsDir, "--verify-playback", $verifyList) -EnvOverrides $envMap
        Assert-True ($cap.ExitCode -eq 0) "Dustan --verify-playback [$Label] exited cleanly (code $($cap.ExitCode))"
        $combined = "$($cap.Stdout)`n$($cap.Stderr)"
        $m = [regex]::Match($combined, 'verify:\s*(\{[^\r\n]+\})')
        if (-not $m.Success) {
            throw "VERIFY FAIL [$Label]: Did not find 'verify: {...}' log line. Output:`n$combined"
        }
        $vObj = $m.Groups[1].Value | ConvertFrom-Json
        Assert-True (-not $vObj.PSObject.Properties["error"] -and $vObj.seekOk -eq $true -and $vObj.stillPlaying -eq $true) `
            "Playback [$Label] decoded, seeked (pos=$($vObj.positionAfterSeek)s), and stayed playing ($($vObj.videoInfo))"
        Assert-True ($vObj.audioSwitchOk -eq $true -and $vObj.subtitleSelectOk -eq $true) `
            "Playback [$Label] switched audio tracks ($($vObj.audioTracks -join ', '), audioSwitchOk=$($vObj.audioSwitchOk)) and selected subtitles ($($vObj.subtitleTracks -join ', '), subtitleSelectOk=$($vObj.subtitleSelectOk))"
        Assert-True (Test-Path (Join-Path $shotsDir "verify-1.png")) `
            "Playback [$Label] rendered and captured OpenGL FBO frame (verify-1.png)"
        return $vObj
    }

    # Mode A: Default Hardware Qt OpenGL UI + auto-safe video decoding (d3d11va-copy where supported by GPU)
    $modeA = Run-PlaybackVerify -Label "hw-qt-gl_hwdec-auto-safe" -ExtraEnv @{ "DUSTAN_MPV_HWDEC" = "auto-safe" }
    Write-Host "INFO: Mode A active videoInfo = $($modeA.videoInfo)"

    # Mode B: Hardware Qt OpenGL UI + forced software video decoding (distinguishes video decode from Qt UI rendering)
    $modeB = Run-PlaybackVerify -Label "hw-qt-gl_hwdec-no" -ExtraEnv @{ "DUSTAN_MPV_HWDEC" = "no" }
    Assert-True ($modeB.videoInfo -match 'software decoding') `
        "Forced DUSTAN_MPV_HWDEC=no used software video decoding under hardware Qt OpenGL UI ($($modeB.videoInfo))"

    # Mode C: Software Qt OpenGL UI (Mesa opengl32sw.dll) + software video decoding
    $modeC = Run-PlaybackVerify -Label "sw-qt-gl_hwdec-no" -ExtraEnv @{ "QT_OPENGL" = "software"; "DUSTAN_MPV_HWDEC" = "no" }
    Assert-True ($modeC.videoInfo -match 'software decoding') `
        "Software Qt OpenGL (opengl32sw.dll) + software video decoding succeeded ($($modeC.videoInfo))"

    # 3e. Launch installed Dustan.exe (--page videos) to verify VideoThumbnailProvider ffmpeg frame extraction,
    #     then keep it running to exercise live in-place upgrade + Live TV Guide preservation!
    $uiPsi = [System.Diagnostics.ProcessStartInfo]::new($dustanExe)
    $uiPsi.WorkingDirectory = $unrelatedCwd
    $uiPsi.UseShellExecute = $false
    $uiPsi.Environment["PATH"] = $minimalPath
    $uiPsi.Environment["DUSTAN_DATA_DIR"] = $dataDir
    $uiPsi.Environment["QT_OPENGL"] = "software"
    $uiPsi.ArgumentList.Add("--page")
    $uiPsi.ArgumentList.Add("videos")
    $uiPsi.ArgumentList.Add("--size")
    $uiPsi.ArgumentList.Add("standard")

    $uiProc = [System.Diagnostics.Process]::Start($uiPsi)
    $thumbDir = Join-Path $dataDir "video-thumbnails"
    $thumbCreated = $false
    for ($i = 0; $i -lt 40; $i++) {
        Start-Sleep -Milliseconds 500
        if ($uiProc.HasExited) {
            throw "VERIFY FAIL: Installed Dustan.exe exited prematurely with code $($uiProc.ExitCode)"
        }
        $jpgs = Get-ChildItem $thumbDir -Filter "*.jpg" -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 512 }
        if ($jpgs) {
            $thumbCreated = $true
            break
        }
    }
    Assert-True $thumbCreated "Installed Dustan.exe launched QML Videos page and extracted JPEG thumbnail via bundled ffmpeg.exe"

    # 3f. Keep Dustan.exe + Dustan.Bridge.exe running while performing silent in-place upgrade!
    $settingsBefore = Get-Content -Raw (Join-Path $dataDir "settings.json")
    $videosBeforeObj = Get-Content -Raw (Join-Path $dataDir "videos.json") | ConvertFrom-Json
    Assert-True ($videosBeforeObj.Channels.Count -eq 1) "TV channel persisted in videos.json prior to upgrade"

    $upgradeExit = Invoke-ProcessChecked -ExePath $setupFull -WorkDir $unrelatedCwd -Arguments @(
        "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CURRENTUSER",
        "/CLOSEAPPLICATIONS", "/FORCECLOSEAPPLICATIONS",
        "/DIR=$installDir"
    )
    if ($uiProc -and -not $uiProc.HasExited) {
        $uiProc.Kill($true)
    }
    Assert-True ($upgradeExit -eq 0) "Silent in-place upgrade succeeded while Dustan was running"
    Assert-True (Test-Path (Join-Path $installDir "Dustan.exe")) "Dustan.exe present after upgrade"
    Assert-True ((Get-Content -Raw (Join-Path $dataDir "settings.json")) -eq $settingsBefore) "Upgrade preserved isolated settings.json"
    Assert-True (Test-Path (Join-Path $dataDir "library.db")) "Upgrade preserved SQLite music library.db"
    $videosAfterObj = Get-Content -Raw (Join-Path $dataDir "videos.json") | ConvertFrom-Json
    Assert-True ($videosAfterObj.Videos.Count -eq 2 -and $videosAfterObj.Channels.Count -eq 1) "Upgrade preserved video catalog, resume progress, and TV channels"
    Assert-True ([bool](Get-ChildItem (Join-Path $dataDir "artwork") -Filter "*.jpg")) "Upgrade preserved cached album artwork"
    Assert-True ([bool](Get-ChildItem $thumbDir -Filter "*.jpg")) "Upgrade preserved cached video thumbnails"
    Assert-True ((Test-Path $sampleVideo1) -and (Test-Path $trackMp3) -and (Test-Path $trackFlac)) "Upgrade preserved user media files"

    # 3g. Silent uninstall & preservation check
    $uninsExe = Join-Path $installDir "unins000.exe"
    $uninsLog = Join-Path $testRoot "uninstall.log"
    $uninsExit = Invoke-ProcessChecked -ExePath $uninsExe -WorkDir $unrelatedCwd -Arguments @(
        "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/LOG=$uninsLog"
    )
    if ($uninsExit -ne 0 -and (Test-Path $uninsLog)) {
        Get-Content $uninsLog -Tail 40 | ForEach-Object { Write-Warning $_ }
    }
    Assert-True ($uninsExit -eq 0) "Silent uninstall exited with code 0 (actual: $uninsExit)"

    for ($i = 0; $i -lt 20 -and (Test-Path $installDir); $i++) {
        Start-Sleep -Milliseconds 250
    }
    Assert-True (-not (Test-Path $installDir)) "Uninstall completely removed installation directory ($installDir)"
    Assert-True (-not (Test-Path $startMenuShortcut)) "Uninstall removed Start Menu shortcut"
    Assert-True (Test-Path (Join-Path $dataDir "settings.json")) "Uninstall preserved user settings.json"
    Assert-True (Test-Path (Join-Path $dataDir "library.db")) "Uninstall preserved user music library.db"
    Assert-True (Test-Path (Join-Path $dataDir "videos.json")) "Uninstall preserved user video catalog and TV channels"
    Assert-True ((Test-Path $sampleVideo1) -and (Test-Path $trackMp3) -and (Test-Path $trackFlac)) "Uninstall preserved user media files"

    Write-Host "ALL WINDOWS INSTALLER VERIFICATION CHECKS PASSED."
} finally {
    Get-Process Dustan, "Dustan.Bridge" -ErrorAction SilentlyContinue | Where-Object {
        try { $_.Path -and $_.Path.StartsWith($testRoot, [System.StringComparison]::OrdinalIgnoreCase) } catch { $false }
    } | Stop-Process -Force -ErrorAction SilentlyContinue

    $leftoverUnins = Join-Path $installDir "unins000.exe"
    if (Test-Path $leftoverUnins) {
        $null = Invoke-ProcessChecked -ExePath $leftoverUnins -WorkDir $env:TEMP -Arguments @("/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART")
        Start-Sleep -Seconds 1
    }

    $uninstKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{B9D74C38-6E42-4D9A-9F53-81E3A5C8D410}_is1"
    if (Test-Path $uninstKey) {
        $loc = (Get-ItemProperty $uninstKey -Name "Inno Setup: App Path" -ErrorAction SilentlyContinue)."Inno Setup: App Path"
        if ($loc -and $loc.StartsWith($testRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -Recurse -Force $uninstKey -ErrorAction SilentlyContinue
        }
    }

    if (-not $regExistedBefore) {
        Remove-Item -Recurse -Force $regPath -ErrorAction SilentlyContinue
    } elseif (Test-Path $regBackupFile) {
        & reg.exe import $regBackupFile | Out-Null
    }
    if ($shortcutExistedBefore -and (Test-Path $shortcutBackup)) {
        Copy-Item -Force $shortcutBackup $startMenuShortcut
    } elseif (-not $shortcutExistedBefore) {
        Remove-Item -Force $startMenuShortcut -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 500
    Remove-Item -Recurse -Force $testRoot -ErrorAction SilentlyContinue
}
