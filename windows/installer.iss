; Installs for the current user only, so no administrator is needed.
[Setup]
AppId={{6E5B1C0B-6B0C-4B8E-9F0E-3A1D7C2F8A41}
AppName=Aditok
AppVersion=0.4.0
AppPublisher=Aditok
DefaultDirName={localappdata}\Programs\Aditok
DefaultGroupName=Aditok
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputBaseFilename=Aditok-Setup
SetupIconFile=..\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\aditok.exe
Compression=lzma2/normal
SolidCompression=yes
CloseApplications=yes

[Tasks]
Name: desktopicon; Description: "Put Aditok on the desktop"

; Versions up to 0.2 brought a backend of their own.
[InstallDelete]
Type: filesandordirs; Name: "{app}\server"
Type: filesandordirs; Name: "{app}\data"

[Files]
Source: "{#App}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Icons]
Name: "{group}\Aditok"; Filename: "{app}\aditok.exe"
Name: "{userdesktop}\Aditok"; Filename: "{app}\aditok.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\aditok.exe"; Description: "Open Aditok"; Flags: nowait postinstall skipifsilent
