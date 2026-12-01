; Inno Setup 6+ installer script for Dustan (Windows x64)
; Defaults to per-user installation (%LOCALAPPDATA%\Programs\Dustan) without UAC elevation,
; with optional all-users installation (C:\Program Files\Dustan) via dialog or /ALLUSERS.

#ifndef AppVersion
  #define AppVersion "2.0.0"
#endif
#ifndef NumericVersion
  #define NumericVersion "2.0.0.0"
#endif
#ifndef StageDir
  #define StageDir "..\..\artifacts\stage-win-x64\Dustan"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\artifacts"
#endif

[Setup]
AppId={{B9D74C38-6E42-4D9A-9F53-81E3A5C8D410}
AppName=Dustan
AppVersion={#AppVersion}
AppVerName=Dustan {#AppVersion}
AppPublisher=Dustan
AppPublisherURL=https://github.com/AdamMcIntosh/Dunstan
AppSupportURL=https://github.com/AdamMcIntosh/Dunstan/issues
AppUpdatesURL=https://github.com/AdamMcIntosh/Dunstan/releases
DefaultDirName={autopf}\Dustan
DefaultGroupName=Dustan
DisableProgramGroupPage=yes
AllowNoIcons=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog commandline
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=Dustan-{#AppVersion}-Setup
SetupIconFile={#SourcePath}dustan.ico
UninstallDisplayIcon={app}\Dustan.exe
UninstallDisplayName=Dustan
WizardStyle=modern
Compression=lzma2/max
SolidCompression=yes
LZMANumBlockThreads=4
TimeStampRounding=0
VersionInfoVersion={#NumericVersion}
VersionInfoTextVersion={#AppVersion}
VersionInfoDescription=Dustan Setup
VersionInfoProductName=Dustan
VersionInfoProductVersion={#NumericVersion}
CloseApplications=yes
CloseApplicationsFilter=*.exe,*.dll
RestartApplications=no
UsePreviousAppDir=yes
UsePreviousTasks=yes
#ifdef SignToolCommand
SignTool=custom {#SignToolCommand}
SignedUninstaller=yes
#endif

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; Clean installer-owned runtime subdirectories before upgrading so renamed Qt/.NET plugins
; from older Dustan versions never linger. User libraries and settings live outside {app}
; in %LOCALAPPDATA%\Dustan and HKCU\Software\Dustan and are never touched.
Type: filesandordirs; Name: "{app}\bridge"
Type: filesandordirs; Name: "{app}\plugins"
Type: filesandordirs; Name: "{app}\qml"
Type: filesandordirs; Name: "{app}\translations"
Type: filesandordirs; Name: "{app}\LICENSES"

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Excludes: "*.pdb,*.ilk"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Dustan"; Filename: "{app}\Dustan.exe"; WorkingDir: "{app}"; Comment: "Music, videos and TV channels from your NAS"
Name: "{autodesktop}\Dustan"; Filename: "{app}\Dustan.exe"; WorkingDir: "{app}"; Comment: "Music, videos and TV channels from your NAS"; Tasks: desktopicon

[Run]
; Refresh LibVLC's plugin cache against the installed file timestamps (using installer privileges
; when installing to Program Files) without touching user settings or %LOCALAPPDATA%\Dustan.
Filename: "{app}\bridge\Dustan.Bridge.exe"; Parameters: "--generate-vlc-cache"; WorkingDir: "{app}\bridge"; Flags: runhidden waituntilterminated; StatusMsg: "Preparing audio playback components..."
Filename: "{app}\Dustan.exe"; WorkingDir: "{app}"; Description: "Launch Dustan"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
; Remove only the VLC plugin cache refreshed during installation; never touch user data or media.
Type: files; Name: "{app}\bridge\libvlc\win-x64\plugins\plugins.dat"
Type: dirifempty; Name: "{app}\bridge\libvlc\win-x64\plugins"
Type: dirifempty; Name: "{app}\bridge\libvlc\win-x64"
Type: dirifempty; Name: "{app}\bridge\libvlc"
Type: dirifempty; Name: "{app}\bridge"
Type: dirifempty; Name: "{app}"

[Code]
const
  WM_CLOSE = $0010;

function IsSilentMode(): Boolean;
begin
  if IsUninstaller() then
    Result := UninstallSilent()
  else
    Result := WizardSilent();
end;

procedure WaitForGracefulShutdown();
var
  Wnd: HWND;
  Elapsed: Integer;
  BridgeExe: String;
  ResultCode: Integer;
begin
  if CheckForMutexes('DustanAppInstanceMutex') then
  begin
    Wnd := FindWindowByWindowName('Dustan');
    if Wnd <> 0 then
      PostMessage(Wnd, WM_CLOSE, 0, 0);

    Elapsed := 0;
    while CheckForMutexes('DustanAppInstanceMutex') and (Elapsed < 6000) do
    begin
      Sleep(200);
      Elapsed := Elapsed + 200;
    end;
  end;

  { Give Dustan.Bridge.exe a brief window after UI exit to finish flushing SQLite and release DLL locks. }
  BridgeExe := ExpandConstant('{app}\bridge\Dustan.Bridge.exe');
  if FileExists(BridgeExe) then
  begin
    Elapsed := 0;
    while (Elapsed < 3000) and not RenameFile(BridgeExe, BridgeExe) do
    begin
      Sleep(200);
      Elapsed := Elapsed + 200;
    end;
    if IsSilentMode() and not RenameFile(BridgeExe, BridgeExe) then
      Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM Dustan.exe /IM Dustan.Bridge.exe', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if WizardSilent() then
    WaitForGracefulShutdown();
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then
    WaitForGracefulShutdown();
end;

function InitializeUninstall(): Boolean;
begin
  Result := True;
  if UninstallSilent() then
    WaitForGracefulShutdown();
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
    WaitForGracefulShutdown();
end;

