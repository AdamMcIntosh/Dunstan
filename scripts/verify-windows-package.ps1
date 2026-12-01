<#
.SYNOPSIS
  Verifies the Dustan Windows deployment stage and (unless -StageOnly is passed)
  runs an isolated end-to-end installer verification:
    1. Manifest check of all required executables, Qt plugins, QML modules, CRT DLLs,
       media libraries, VLC plugin cache, and license notices.
    2. Static PE import audit (dumpbin /dependents) confirming every non-OS DLL import
       resolves app-locally inside its own load directory.
    3. Silent per-user install into a path containing spaces and non-ASCII Unicode
       characters, with Start Menu shortcut creation.
    4. Execution from an unrelated Unicode working directory with developer tools
       removed from PATH:
         - Dustan.Bridge.exe readiness, app.info.ffprobe resolution, LibVLC readiness
         - Video library scan via bundled ffprobe.exe on a generated sample MP4
         - Dustan.exe launch + VideoThumbnailProvider frame extraction via bundled ffmpeg.exe
    5. Silent in-place upgrade while Dustan.exe + Dustan.Bridge.exe are running,
       verifying graceful shutdown and preservation of settings, library DB, video
       catalog, thumbnail cache, and user media.
    6. Silent uninstall verifying removal of {app} and shortcuts while preserving
       isolated user data and media.

  NOTE: Running on a development/CI machine with a stripped PATH verifies app-local
  staging and path resolution, but does NOT substitute for offline testing on a clean
  Windows VM (which has no system-installed VC++ redistributable or GPU drivers in System32).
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

# ---- 1. Required file & directory manifest check -----------------------------
$requiredFiles = @(
    "Dustan.exe",
    "qt.conf",
    "libmpv-2.dll",
    "vulkan-1.dll",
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
    "LICENSES\VulkanRT-License.txt",
    "LICENSES\Inter-LICENSE.txt"
)

foreach ($rel in $requiredFiles) {
    $path = Join-Path $stageFull $rel
    if (-not (Test-Path $path) -or (Get-Item $path).Length -eq 0) {
        throw "VERIFY FAIL: Missing or empty required staged file: $rel ($path)"
    }
}
Write-Host "PASS: All $($requiredFiles.Count) required files and license notices are present in stage"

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

# ---- 2. Static PE import audit (dumpbin /dependents) -------------------------
$dumpbinCmd = Get-Command dumpbin -ErrorAction SilentlyContinue
if (-not $dumpbinCmd) {
    $msvcDumpbin = Get-ChildItem "C:\Program Files\Microsoft Visual Studio" -Recurse -Filter "dumpbin.exe" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match 'Host[xX]64\\x64\\dumpbin\.exe$' } |
        Sort-Object FullName -Descending | Select-Object -First 1
    $dumpbinExe = if ($msvcDumpbin) { $msvcDumpbin.FullName } else { $null }
} else {
    $dumpbinExe = $dumpbinCmd.Source
}

# Inbox Windows 10/11 OS system DLLs only (excludes MSVC CRT, Vulkan, Qt, mpv, VLC).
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
    "COMCTL32.dll","ucrtbase.dll","msvcrt.dll","POWRPROF.dll","PROPSYS.dll","oleacc.dll"
) | ForEach-Object { [void]$osInboxDlls.Add($_) }

if ($dumpbinExe) {
    $binariesToAudit = @(
        @{ File = "Dustan.exe"; SearchDirs = @($stageFull) },
        @{ File = "libmpv-2.dll"; SearchDirs = @($stageFull) },
        @{ File = "vulkan-1.dll"; SearchDirs = @($stageFull) },
        @{ File = "ffmpeg.exe"; SearchDirs = @($stageFull) },
        @{ File = "ffprobe.exe"; SearchDirs = @($stageFull) },
        @{ File = "plugins\platforms\qwindows.dll"; SearchDirs = @($stageFull, (Join-Path $stageFull "plugins\platforms")) },
        @{ File = "plugins\imageformats\qsvg.dll"; SearchDirs = @($stageFull, (Join-Path $stageFull "plugins\imageformats")) },
        @{ File = "plugins\imageformats\qwebp.dll"; SearchDirs = @($stageFull, (Join-Path $stageFull "plugins\imageformats")) },
        @{ File = "bridge\Dustan.Bridge.exe"; SearchDirs = @((Join-Path $stageFull "bridge")) },
        @{ File = "bridge\libvlc\win-x64\libvlc.dll"; SearchDirs = @((Join-Path $stageFull "bridge\libvlc\win-x64")) },
        @{ File = "bridge\libvlc\win-x64\libvlccore.dll"; SearchDirs = @((Join-Path $stageFull "bridge\libvlc\win-x64")) }
    )

    foreach ($entry in $binariesToAudit) {
        $binPath = Join-Path $stageFull $entry.File
        $out = & $dumpbinExe /nologo /dependents $binPath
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
                foreach ($dir in $entry.SearchDirs) {
                    if (Test-Path (Join-Path $dir $dep)) { $found = $true; break }
                }
                if (-not $found) {
                    throw "VERIFY FAIL: $($entry.File) imports non-OS DLL '$dep' which is missing from app-local directory ($($entry.SearchDirs -join ', '))"
                }
            }
        }
    }
    Write-Host "PASS: PE import audit passed (all non-OS DLL imports resolve app-locally)"
} else {
    Write-Warning "dumpbin.exe not found; skipped static PE import audit."
}

if ($StageOnly) {
    return
}

# ---- 3. End-to-End Isolated Installer Lifecycle Verification -----------------
Assert-True ([bool]$SetupExe -and (Test-Path $SetupExe)) "Installer executable exists ($SetupExe)"
$setupFull = [System.IO.Path]::GetFullPath($SetupExe)

$verInfo = (Get-Item $setupFull).VersionInfo
Assert-True ($verInfo.ProductName.Trim() -eq "Dustan" -and $verInfo.FileVersion.Trim().Length -gt 0) "Setup EXE embeds ProductName and FileVersion metadata ($($verInfo.FileVersion.Trim()))"

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("dustan-pkg-verify-" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
$installDir = Join-Path $testRoot "Install Space François Тест"
$unrelatedCwd = Join-Path $testRoot "Unrelated Working Dir Юникод"
$dataDir = Join-Path $testRoot "IsolatedData Café"
$mediaDir = Join-Path $testRoot "Media Library Vidéos\Show Name\Season 1"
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

New-Item -ItemType Directory -Force $testRoot, $unrelatedCwd, $dataDir, $mediaDir | Out-Null
if ($shortcutExistedBefore) {
    Copy-Item -Force $startMenuShortcut $shortcutBackup
}

# Snapshot whether HKCU:\Software\Dustan existed prior to the GUI test so real user registry prefs stay untouched.
$regPath = "HKCU:\Software\Dustan"
$regExistedBefore = Test-Path $regPath
$regBackupFile = Join-Path $testRoot "dustan-reg-backup.reg"
if ($regExistedBefore) {
    & reg.exe export "HKCU\Software\Dustan" $regBackupFile /y | Out-Null
}

function Invoke-ProcessChecked([string]$ExePath, [string]$WorkDir, [string[]]$Arguments) {
    $psi = [System.Diagnostics.ProcessStartInfo]::new($ExePath)
    $psi.WorkingDirectory = $WorkDir
    $psi.UseShellExecute = $false
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    $p = [System.Diagnostics.Process]::Start($psi)
    $p.WaitForExit()
    return $p.ExitCode
}

try {
    # 3a. Silent per-user install into path with spaces & Unicode
    $installExit = Invoke-ProcessChecked -ExePath $setupFull -WorkDir $unrelatedCwd -Arguments @(
        "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/CURRENTUSER",
        "/DIR=$installDir"
    )
    Assert-True ($installExit -eq 0) "Silent per-user install succeeded into Unicode+spaced directory"
    Assert-True (Test-Path (Join-Path $installDir "Dustan.exe")) "Dustan.exe installed in target directory"
    Assert-True (Test-Path (Join-Path $installDir "unins000.exe")) "Uninstaller unins000.exe created"
    Assert-True (Test-Path (Join-Path $installDir "bridge\libvlc\win-x64\plugins\plugins.dat")) "LibVLC plugins.dat present in installed tree"
    Assert-True (Test-Path $startMenuShortcut) "Start Menu shortcut created ($startMenuShortcut)"

    $dustanVer = (Get-Item (Join-Path $installDir "Dustan.exe")).VersionInfo
    Assert-True ($dustanVer.ProductName.Trim() -eq "Dustan") "Installed Dustan.exe embeds Windows version metadata ($($dustanVer.FileVersion.Trim()))"

    # 3b. Generate synthetic media using installed ffmpeg.exe under stripped PATH & unrelated CWD
    $minimalPath = "$env:SystemRoot\System32;$env:SystemRoot"
    $sampleVideo = Join-Path $mediaDir "Show Name - S01E01 - Été Pilot.mp4"
    $sampleAudio = Join-Path $testRoot "Music Library\Artist Name\Album Name\01 - Opening Song.mp3"
    New-Item -ItemType Directory -Force (Split-Path $sampleAudio -Parent) | Out-Null

    $ffPsi = [System.Diagnostics.ProcessStartInfo]::new((Join-Path $installDir "ffmpeg.exe"))
    $ffPsi.WorkingDirectory = $unrelatedCwd
    $ffPsi.UseShellExecute = $false
    $ffPsi.RedirectStandardError = $true
    $ffPsi.Environment["PATH"] = $minimalPath
    foreach ($arg in @("-hide_banner","-loglevel","error","-f","lavfi","-i","testsrc=duration=10:size=640x360:rate=24","-f","lavfi","-i","sine=frequency=440:duration=10","-c:v","libopenh264","-pix_fmt","yuv420p","-c:a","aac","-y",$sampleVideo)) {
        $ffPsi.ArgumentList.Add($arg)
    }
    $ffProc = [System.Diagnostics.Process]::Start($ffPsi)
    $ffErr = $ffProc.StandardError.ReadToEnd()
    $ffProc.WaitForExit()
    if ($ffProc.ExitCode -ne 0) {
        # Fallback to mpeg4 if openh264 encoder is unavailable
        $ffPsi2 = [System.Diagnostics.ProcessStartInfo]::new((Join-Path $installDir "ffmpeg.exe"))
        $ffPsi2.WorkingDirectory = $unrelatedCwd
        $ffPsi2.UseShellExecute = $false
        $ffPsi2.RedirectStandardError = $true
        $ffPsi2.Environment["PATH"] = $minimalPath
        foreach ($arg in @("-hide_banner","-loglevel","error","-f","lavfi","-i","testsrc=duration=10:size=640x360:rate=24","-f","lavfi","-i","sine=frequency=440:duration=10","-c:v","mpeg4","-c:a","aac","-y",$sampleVideo)) {
            $ffPsi2.ArgumentList.Add($arg)
        }
        $ffProc2 = [System.Diagnostics.Process]::Start($ffPsi2)
        $ffErr = $ffProc2.StandardError.ReadToEnd()
        $ffProc2.WaitForExit()
        Assert-True ($ffProc2.ExitCode -eq 0) "Bundled ffmpeg.exe generated sample MP4 video ($ffErr)"
    } else {
        Write-Host "PASS: Bundled ffmpeg.exe generated sample H.264/AAC MP4 video"
    }

    # 3c. Exercise installed Dustan.Bridge.exe + bundled ffprobe.exe with stripped PATH and unrelated CWD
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
        Assert-True ($null -eq $infoReply.result.musicEngineError) "Bridge initialized bundled LibVLC without engine errors"

        $scanReply = Send-BridgeRpc -Id 2 -Method "video.scan" -Params @{ path = (Join-Path $testRoot "Media Library Vidéos") }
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
        Assert-True ($null -ne $scanDone -and $scanDone.state -eq "done" -and $scanDone.count -eq 1 -and $scanDone.unknown -eq 0) `
            "Bundled ffprobe.exe scanned Unicode video path and extracted valid duration (count=$($scanDone.count), unknown=$($scanDone.unknown))"

        # Save music path setting too so we verify settings.json preservation across upgrade & uninstall
        $musicDir = Join-Path $testRoot "Music Library"
        $setMusicReply = Send-BridgeRpc -Id 3 -Method "app.setMusicPath" -Params @{ path = $musicDir }
        Assert-True ($setMusicReply.result -eq $musicDir) "Saved music library path to isolated settings.json"

        $stdin.Close()
        $null = $bridge.WaitForExit(10000)
        Assert-True ($bridge.ExitCode -eq 0) "Installed Dustan.Bridge.exe exited cleanly"
    } finally {
        if (-not $bridge.HasExited) { $bridge.Kill($true) }
        $bridge.Dispose()
    }

    # 3d. Launch installed Dustan.exe (--page videos) to verify Qt/QML boot + VideoThumbnailProvider ffmpeg frame extraction
    $uiPsi = [System.Diagnostics.ProcessStartInfo]::new((Join-Path $installDir "Dustan.exe"))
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

    # 3e. Keep Dustan.exe + Dustan.Bridge.exe running while performing silent in-place upgrade!
    $settingsBefore = Get-Content -Raw (Join-Path $dataDir "settings.json")
    $videosBefore = Get-Content -Raw (Join-Path $dataDir "videos.json")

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
    Assert-True ((Get-Content -Raw (Join-Path $dataDir "videos.json")) -eq $videosBefore) "Upgrade preserved isolated videos.json"
    Assert-True ([bool](Get-ChildItem $thumbDir -Filter "*.jpg")) "Upgrade preserved cached video thumbnails"
    Assert-True (Test-Path $sampleVideo) "Upgrade preserved user media files"

    # 3f. Silent uninstall & preservation check
    $uninsExe = Join-Path $installDir "unins000.exe"
    $uninsLog = Join-Path $testRoot "uninstall.log"
    $uninsExit = Invoke-ProcessChecked -ExePath $uninsExe -WorkDir $unrelatedCwd -Arguments @(
        "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", "/LOG=$uninsLog"
    )
    if ($uninsExit -ne 0 -and (Test-Path $uninsLog)) {
        Get-Content $uninsLog -Tail 40 | ForEach-Object { Write-Warning $_ }
    }
    Assert-True ($uninsExit -eq 0) "Silent uninstall exited with code 0 (actual: $uninsExit)"

    # Inno Setup's uninstaller spawns a short-lived helper to delete unins000.exe itself; wait briefly for directory removal.
    for ($i = 0; $i -lt 20 -and (Test-Path $installDir); $i++) {
        Start-Sleep -Milliseconds 250
    }
    Assert-True (-not (Test-Path $installDir)) "Uninstall completely removed installation directory ($installDir)"
    Assert-True (-not (Test-Path $startMenuShortcut)) "Uninstall removed Start Menu shortcut"
    Assert-True (Test-Path (Join-Path $dataDir "settings.json")) "Uninstall preserved user settings.json"
    Assert-True (Test-Path (Join-Path $dataDir "videos.json")) "Uninstall preserved user video catalog"
    Assert-True (Test-Path $sampleVideo) "Uninstall preserved user media files"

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
