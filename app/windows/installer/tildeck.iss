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
ChangesAssociations=yes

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
; Offered for ssh:// and telnet:// links in Windows' default apps; the choice stays with the user.
Root: HKCU; Subkey: "Software\Classes\Tildeck.Url"; ValueType: string; ValueData: "Tildeck"; Flags: uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\Tildeck.Url"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKCU; Subkey: "Software\Classes\Tildeck.Url\DefaultIcon"; ValueType: string; ValueData: "{app}\tildeck.exe,0"
Root: HKCU; Subkey: "Software\Classes\Tildeck.Url\shell\open\command"; ValueType: string; ValueData: """{app}\tildeck.exe"" ""%1"""
Root: HKCU; Subkey: "Software\Tildeck\Capabilities"; ValueType: string; ValueName: "ApplicationName"; ValueData: "Tildeck"
Root: HKCU; Subkey: "Software\Tildeck\Capabilities"; ValueType: string; ValueName: "ApplicationDescription"; ValueData: "SSH client"
Root: HKCU; Subkey: "Software\Tildeck\Capabilities\URLAssociations"; ValueType: string; ValueName: "ssh"; ValueData: "Tildeck.Url"
Root: HKCU; Subkey: "Software\Tildeck\Capabilities\URLAssociations"; ValueType: string; ValueName: "telnet"; ValueData: "Tildeck.Url"
Root: HKCU; Subkey: "Software\RegisteredApplications"; ValueType: string; ValueName: "Tildeck"; ValueData: "Software\Tildeck\Capabilities"; Flags: uninsdeletevalue

[Run]
Filename: "{app}\tildeck.exe"; Description: "{cm:LaunchProgram,Tildeck}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\tildeck.exe"; Flags: nowait; Check: StartedByTheUpdate

[Code]
function StartedByTheUpdate: Boolean;
begin
  Result := ExpandConstant('{param:TILDECKUPDATE|no}') = 'yes';
end;
