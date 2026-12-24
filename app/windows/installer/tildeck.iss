; Built by scripts/windows.ps1 package, which passes Version, SourceDir, and OutputDir.
; AppId identifies the installed app to every later version: never change it.
[Setup]
AppId={{6A1D0C7E-3B52-4E0B-9C57-5C9B6F2E8D41}
AppName=Tildeck
AppVersion={#Version}
AppPublisher=Tildeck
AppPublisherURL=https://github.com/Tildeck/tildeck
AppUpdatesURL=https://github.com/Tildeck/tildeck/releases
DefaultDirName={autopf}\Tildeck
DisableDirPage=yes
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#OutputDir}
OutputBaseFilename=tildeck-{#Version}-windows-x64-setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\tildeck.exe
UninstallDisplayName=Tildeck
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "he"; MessagesFile: "compiler:Languages\Hebrew.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Tildeck"; Filename: "{app}\tildeck.exe"
Name: "{autodesktop}\Tildeck"; Filename: "{app}\tildeck.exe"; Tasks: desktopicon

[Registry]
Root: HKCU; Subkey: "Software\Tildeck"; Flags: dontcreatekey uninsdeletekey

[Run]
Filename: "{app}\tildeck.exe"; Description: "{cm:LaunchProgram,Tildeck}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\tildeck.exe"; Flags: nowait; Check: StartedByTheUpdate

[Code]
function StartedByTheUpdate: Boolean;
begin
  Result := ExpandConstant('{param:TILDECKUPDATE|no}') = 'yes';
end;
