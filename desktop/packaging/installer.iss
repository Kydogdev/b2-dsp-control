; Inno Setup script for SixTen DSP Control. build.bat passes /DAppVersion=x.y.z.
; Installs per user by default (no admin rights needed); the user can choose all users.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#define AppName "SixTen DSP Control"
#define AppExe "SixTen DSP.exe"

[Setup]
AppId={{6F3D2B8E-5A41-4C7B-9E2D-51A0C6E0B610}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher=SixTen DSP Control contributors
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
LicenseFile=..\LICENSE.txt
OutputDir=..\dist
OutputBaseFilename=SixTen-DSP-Control-{#AppVersion}-setup
SetupIconFile=build\sixten.ico
UninstallDisplayIcon={app}\{#AppExe}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\dist\SixTen\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExe}"
Name: "{group}\Quick start"; Filename: "{app}\QUICKSTART.txt"
Name: "{group}\Uninstall {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Run]
Filename: "{app}\QUICKSTART.txt"; Description: "Read the quick start"; Flags: postinstall shellexec skipifsilent unchecked
Filename: "{app}\{#AppExe}"; Description: "Start {#AppName}"; Flags: postinstall nowait skipifsilent
