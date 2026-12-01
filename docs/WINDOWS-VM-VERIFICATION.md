# Clean Offline Windows VM Verification Checklist

Automated packaging verification (`scripts/verify-windows-package.ps1`) audits PE imports (`dumpbin /dependents`) across every staged `.exe`/`.dll` against an inbox Windows DLL allowlist and exercises silent install, music scan + `SkiaSharp` artwork + `LibVLC` playback, `ffprobe` video scanning, `ffmpeg` thumbnail extraction, hardware vs. software video decoding (`DUSTAN_MPV_HWDEC`), hardware vs. software Qt OpenGL UI rendering (`QT_OPENGL`), multi-audio/subtitle switching, Live TV channel creation, live upgrade, and uninstall under a stripped `PATH`. However, clearing `PATH` on a developer workstation or GitHub Actions runner **does not** remove Microsoft Visual C++ runtimes, DirectX components, or GPU drivers already installed in `C:\Windows\System32`.

Before publishing a public Windows release, run this checklist on a **clean, offline Windows 10 (1809+) or Windows 11 x64 VM** (Hyper-V, VMware, QEMU/KVM, or Windows Sandbox).

---

## 1. Host Preparation (Before Disconnecting VM Network)

On the build host, stage a folder to copy into the VM containing:
1. Primary installer under test: `artifacts\Dustan-<version>-Setup.exe`
2. Higher-version upgrade test installer (built from the same tree with `-Version 2.0.99`): `artifacts\Dustan-2.0.99-Setup.exe`
3. Sample media folder containing Unicode and spaced paths (`Test Media Café\Music` and `Test Media Café\Videos`). You can generate self-contained test media (including dual audio tracks and soft subtitles) with bundled `ffmpeg.exe` on the host:

```powershell
$ff = "artifacts\stage-win-x64\Dustan\ffmpeg.exe"
$media = "artifacts\vm-test-bundle\Test Media Café"
New-Item -ItemType Directory -Force "$media\Music\Artist Étoile\2026 - Déjà Vu", "$media\Videos\Show Space Тест\Season 1" | Out-Null

# Generate a 15s MP3 track with folder cover art
& $ff -hide_banner -loglevel error -f lavfi -i "color=c=navy:s=800x800:d=1" -frames:v 1 -y "$media\Music\Artist Étoile\2026 - Déjà Vu\cover.jpg"
& $ff -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:duration=15" `
    -metadata title="Track One (Ümlaut)" -metadata artist="Artist Étoile" -metadata album="Déjà Vu" -metadata date="2026" -metadata track="1" `
    -c:a libmp3lame -q:a 4 -y "$media\Music\Artist Étoile\2026 - Déjà Vu\01 - Track One.mp3"

# Generate subtitle file and two 20s H.264 + dual-AAC + mov_text MP4 episodes for playback & TV Guide scheduling
@"
1
00:00:00,500 --> 00:00:19,500
Clean VM subtitle verification line
"@ | Set-Content -Encoding UTF8 "$media\Videos\Show Space Тест\Season 1\subs.srt"

& $ff -hide_banner -loglevel error -f lavfi -i "testsrc=duration=20:size=1280x720:rate=24" `
    -f lavfi -i "sine=frequency=523:duration=20" -f lavfi -i "sine=frequency=784:duration=20" `
    -i "$media\Videos\Show Space Тест\Season 1\subs.srt" `
    -map 0:v:0 -map 1:a:0 -map 2:a:0 -map 3:s:0 `
    -c:v libx264 -pix_fmt yuv420p -c:a aac -c:s mov_text `
    -metadata:s:a:0 language=eng -metadata:s:a:1 language=fra -metadata:s:s:0 language=eng `
    -y "$media\Videos\Show Space Тест\Season 1\Show Space - S01E01 - Première.mp4"
Remove-Item "$media\Videos\Show Space Тест\Season 1\subs.srt"

& $ff -hide_banner -loglevel error -f lavfi -i "testsrc=duration=20:size=1280x720:rate=24" -f lavfi -i "sine=frequency=659:duration=20" `
    -c:v libx264 -pix_fmt yuv420p -c:a aac -y "$media\Videos\Show Space Тест\Season 1\Show Space - S01E02 - Deuxième.mp4"
```

---

## 2. Clean VM Baseline Verification

Boot a fresh Windows 10/11 x64 installation snapshot and copy the test bundle to `C:\Users\<user>\Desktop\vm-test-bundle`.

- [ ] **Confirm clean system state** in PowerShell before installing:
  ```powershell
  Get-Package "*Visual C++*","*.NET*","*Qt*","*VLC*" -ErrorAction SilentlyContinue
  where.exe ffmpeg ffprobe mpv vlc dotnet
  Test-Path "$env:SystemRoot\System32\vcruntime140.dll"
  ```
  Record whether inbox or OEM drivers pre-populated `vcruntime140.dll`; neither Visual Studio, .NET Desktop Runtime, Qt, nor FFmpeg should be installed.
- [ ] **Disconnect network**: Disable the VM network adapter (or set Hyper-V switch to *Not connected*) and verify `Test-NetConnection 1.1.1.1` fails. Keep the VM offline for all remaining steps.

---

## 3. Offline Per-User & All-Users Installation

- [ ] Double-click `Dustan-<version>-Setup.exe` as a standard (non-admin) user or without approving UAC.
- [ ] Verify the installer defaults to **Install for me only** (`%LOCALAPPDATA%\Programs\Dustan`) without prompting for UAC elevation.
- [ ] Change the target folder to include spaces and non-ASCII characters:
  `%LOCALAPPDATA%\Programs\Dustan François Тест`
- [ ] Enable **Create a desktop shortcut** and complete installation offline.
- [ ] Verify installed files and metadata:
  - `Dustan.exe`, `ffmpeg.exe`, `ffprobe.exe`, `libmpv-2.dll`, `opengl32sw.dll`, `vcruntime140.dll`, `msvcp140.dll`, `LICENSE.txt` exist in `{app}`.
  - `bridge\libvlc\win-x64\plugins\plugins.dat` exists and has a current timestamp.
  - `LICENSES\THIRD-PARTY-NOTICES.txt`, `LICENSES\GPL-3.0.txt`, and `LICENSES\SOURCE-OFFER.txt` are present.
  - Start Menu (`Dustan`) and Desktop (`Dustan`) shortcuts exist.
  - Windows **Settings → Apps → Installed apps** lists `Dustan` with the expected version and icon.
  - User `PATH` (`[Environment]::GetEnvironmentVariable("PATH", "User")`) was **not** modified.

*(All-Users Check)*: On a clean snapshot, run `Dustan-<version>-Setup.exe /ALLUSERS`, approve UAC, and verify installation into `C:\Program Files\Dustan` including `plugins.dat` creation and clean launch as a standard user.

---

## 4. Launch & Dependency Health Check

- [ ] Launch Dustan from the Desktop shortcut.
- [ ] Also close Dustan and launch from an unrelated directory in `cmd.exe` with a minimal `PATH`:
  ```cmd
  cd /d "%USERPROFILE%\Documents"
  set PATH=C:\Windows\System32;C:\Windows
  "%LOCALAPPDATA%\Programs\Dustan François Тест\Dustan.exe"
  ```
- [ ] Open **Settings** inside Dustan:
  - Confirm **no** "ffprobe was not found" or music-engine startup banner appears.
  - Confirm **About Dustan** displays `GNU GPL v3.0 or later`.

---

## 5. Music Library Scan, Artwork Resizing & Playback (`LibVLC` + `SkiaSharp` + `TagLibSharp`)

- [ ] In **Settings → Music library**, select `C:\Users\<user>\Desktop\vm-test-bundle\Test Media Café\Music` and click **Save & scan**.
- [ ] Open **Music**:
  - Verify album `Déjà Vu` (`2026`) and artist `Artist Étoile` appear with square cover artwork (`%LOCALAPPDATA%\Dustan\artwork\*.jpg` generated).
  - Open the artist detail page and confirm albums render in the vertical grid.
  - Play `01 - Track One.mp3`; verify audible output, seek bar progression, pause/resume, volume control, and **Now Playing** high-resolution cover art (`%LOCALAPPDATA%\Dustan\artwork-large\*.jpg`).

---

## 6. Video Scanning (`ffprobe.exe`) & Preview Thumbnails (`ffmpeg.exe`)

- [ ] In **Settings → Video library**, select `C:\Users\<user>\Desktop\vm-test-bundle\Test Media Café\Videos` and click **Save & scan**.
- [ ] Verify scan completes with **2 videos** and **0 unknown durations** (proving bundled `ffprobe.exe` executed cleanly across spaced + Unicode paths without console pop-up windows).
- [ ] Navigate to **Videos**:
  - Verify `Show Space` appears with extracted preview thumbnails (`%LOCALAPPDATA%\Dustan\video-thumbnails\*.jpg` > 0 bytes) and no flashing `ffmpeg.exe` console windows.

---

## 7. Hardware vs. Software Video Decoding & Software OpenGL UI Fallback (`libmpv` + `OpenGL` + TV Guide)

- [ ] **Hardware video decode path (`DUSTAN_MPV_HWDEC=auto-safe`, default)**:
  - On a VM or host with GPU/vGPU Direct3D 11 video acceleration, start playing `S01E01` while music is playing; verify music automatically pauses.
  - Verify smooth video + audio playback, seek (`←`/`→`), volume (`↑`/`↓`), fullscreen (`F`), audio track switching (`eng` ↔ `fra`), and subtitle selection (`eng` vs. `Off`).
  - Inspect the player codec badge and confirm hardware decode (`d3d11va-copy` when GPU video acceleration is available).
  - Play past 12 seconds and close the player (`Esc`); verify `S01E01` appears under **Continue watching** (`videos.json` updated).
- [ ] **Software video decode path (`DUSTAN_MPV_HWDEC=no`)** *(distinct from Qt UI rendering)*:
  - Close Dustan and launch with FFmpeg software video decoding forced while keeping hardware OpenGL UI rendering:
    ```powershell
    $env:DUSTAN_MPV_HWDEC = "no"
    & "$env:LOCALAPPDATA\Programs\Dustan François Тест\Dustan.exe"
    ```
  - Play `S01E01`, confirm the codec badge omits `(hw)` / `d3d11va-copy`, and verify seek, audio switching, and subtitle rendering work via CPU video decode.
  - Clear `$env:DUSTAN_MPV_HWDEC = $null`.
- [ ] **Software OpenGL UI fallback path (`QT_OPENGL=software`)** *(required on Hyper-V Basic Display Adapter / VMs without OpenGL 3.3)*:
  - Close Dustan and launch with Mesa software OpenGL rasterization (`opengl32sw.dll`) and software video decoding:
    ```powershell
    $env:QT_OPENGL = "software"
    $env:DUSTAN_MPV_HWDEC = "no"
    & "$env:LOCALAPPDATA\Programs\Dustan François Тест\Dustan.exe"
    ```
  - Play `S01E01` and verify QML scene-graph rendering + `libmpv` video frame rendering work with zero GPU drivers.
- [ ] **Live TV / TV Guide**:
  - Open **TV Guide → New channel**, create channel `Test TV` from `Show Space`, click **Watch live**, and confirm scheduled playback joins mid-episode and transitions across the 20-second episode boundary.

---

## 8. Live In-Place Upgrade & Data Preservation

- [ ] Leave `Dustan.exe` **running** (with `Dustan.Bridge.exe` active in Task Manager).
- [ ] Run `Dustan-2.0.99-Setup.exe` offline.
- [ ] Verify:
  - Installer gracefully closes the running Dustan window and bridge without file-lock errors or requiring a reboot.
  - Installed `Dustan.exe` and Windows *Installed apps* now report `2.0.99`.
  - Launch Dustan and confirm **Music** library (`library.db`, `artwork/`), **Videos** catalog and resume position (`videos.json`, `video-thumbnails/`), **TV Guide** channel `Test TV`, **Settings** paths (`settings.json`, `HKCU\Software\Dustan`), and all files under `Test Media Café\` are **100% intact**.

---

## 9. Uninstall & User Data Safety

- [ ] Close Dustan and uninstall `Dustan` from **Settings → Apps → Installed apps** (or `unins000.exe`).
- [ ] Verify:
  - Installation directory (`%LOCALAPPDATA%\Programs\Dustan François Тест`) is **completely deleted** (no leftover `plugins.dat` or empty directories).
  - Start Menu and Desktop shortcuts are removed.
  - `%LOCALAPPDATA%\Dustan` (`settings.json`, `library.db`, `videos.json`, `artwork\`, `video-thumbnails\`) is **preserved**.
  - User media directory (`C:\Users\<user>\Desktop\vm-test-bundle\Test Media Café`) is **untouched**.
