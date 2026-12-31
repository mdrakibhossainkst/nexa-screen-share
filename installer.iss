; Nexa Screen Share Windows installer (Inno Setup)
#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif

[Setup]
AppId={{575B6F28-9A1E-4D3A-BACE-BC42F6F864DE}
AppName=Nexa Screen Share
AppVersion={#AppVersion}
AppPublisher=Md. Rakib Hossain / Nexa Software Hub
AppPublisherURL=https://nexasoftwarehub.pages.dev/
DefaultDirName={autopf}\Nexa Screen Share
DefaultGroupName=Nexa Screen Share
DisableProgramGroupPage=yes
OutputDir=.
OutputBaseFilename=Nexa-Screen-Share-{#AppVersion}-Setup
SetupIconFile=windows\runner\resources\app_icon.ico
WizardSmallImageFile=installer-wizard-small.bmp
WizardImageFile=installer-wizard.bmp
UninstallDisplayIcon={app}\Nexa Screen Share.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Create a desktop shortcut"; GroupDescription: "Additional shortcuts:"
Name: "autostart"; Description: "Start with Windows (runs in background)"; GroupDescription: "Startup:"

[Files]
Source: "build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Nexa Screen Share"; Filename: "{app}\Nexa Screen Share.exe"
Name: "{autodesktop}\Nexa Screen Share"; Filename: "{app}\Nexa Screen Share.exe"; Tasks: desktopicon
Name: "{userstartup}\Nexa Screen Share"; Filename: "{app}\Nexa Screen Share.exe"; Tasks: autostart

[Run]
Filename: "{app}\Nexa Screen Share.exe"; Description: "Launch Nexa Screen Share"; Flags: nowait postinstall skipifsilent
