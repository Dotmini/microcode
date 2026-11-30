; MicroCode for Windows - per-user installer (Inno Setup 6, no admin rights).
; Built by installer\package.ps1 (CI) or by hand:
;   iscc /DAppVersion=2.5.47 /DNumericVersion=2.5.47.0 /DSourceDir=..\out-ci /DOutputDir=..\dist installer\MicroCode.iss
; Keep AppId unchanged forever: it is what makes a newer installer upgrade the existing install in place.

#ifndef AppVersion
  #define AppVersion "dev"
#endif
#ifndef NumericVersion
  #define NumericVersion "0.0.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\out"
#endif
#ifndef OutputDir
  #define OutputDir "..\dist"
#endif

[Setup]
AppId={{707F79C6-8265-4E34-99DD-C194259DAE04}
AppName=MicroCode
AppVersion={#AppVersion}
AppVerName=MicroCode {#AppVersion}
AppPublisher=Dotmini Company Limited
AppPublisherURL=https://dotmini.net
AppSupportURL=https://github.com/Dotmini/microcode/issues
AppUpdatesURL=https://github.com/Dotmini/microcode/releases
AppCopyright=Copyright (C) 2024-{#GetDateTimeString('yyyy', '', '')} Dotmini Company Limited
VersionInfoVersion={#NumericVersion}
VersionInfoProductVersion={#NumericVersion}
VersionInfoTextVersion={#AppVersion}
VersionInfoProductTextVersion={#AppVersion}
VersionInfoDescription=MicroCode Setup
; per-user: {autopf} is %LOCALAPPDATA%\Programs when PrivilegesRequired=lowest
PrivilegesRequired=lowest
DefaultDirName={autopf}\MicroCode
DefaultGroupName=MicroCode
DisableProgramGroupPage=yes
DisableDirPage=auto
UsePreviousAppDir=yes
OutputDir={#OutputDir}
OutputBaseFilename=Dotmini_MicroCode_Windows_x64_Setup
SetupIconFile=..\assets\MicroCode.ico
UninstallDisplayIcon={app}\MicroCode.exe
UninstallDisplayName=MicroCode
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
MinVersion=10.0
; close a running MicroCode (Restart Manager) before replacing MicroCode.exe
CloseApplications=yes
RestartApplications=no
ChangesAssociations=yes
#ifdef SIGN
; /Smcsign=... is passed by package.ps1 only when the signing secrets exist
SignTool=mcsign
SignedUninstaller=yes
#endif

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#SourceDir}\MicroCode.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\MicroCode.exe.config"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#SourceDir}\MicroCode.ico"; DestDir: "{app}"; Flags: ignoreversion skipifsourcedoesntexist

[Icons]
Name: "{autoprograms}\MicroCode"; Filename: "{app}\MicroCode.exe"; Comment: "MicroCode - the native AI-powered IDE"
Name: "{autodesktop}\MicroCode"; Filename: "{app}\MicroCode.exe"; Tasks: desktopicon

[Registry]
; microcode:// deep links (sign-in hand-off, collaboration invites). Same key MicroCode.exe writes in DotminiAuth.RegisterUriScheme.
Root: HKA; Subkey: "Software\Classes\microcode"; ValueType: string; ValueName: ""; ValueData: "URL:MicroCode Protocol"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\microcode"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\microcode\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\MicroCode.exe"",0"
Root: HKA; Subkey: "Software\Classes\microcode\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\MicroCode.exe"" ""%1"""
; .mic notebooks (the Mac app owns .mic as "MicroCode Notebook"); MicroCode opens them in Cell Mode
Root: HKA; Subkey: "Software\Classes\.mic"; ValueType: string; ValueName: ""; ValueData: "MicroCode.Notebook"; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\.mic\OpenWithProgids"; ValueType: string; ValueName: "MicroCode.Notebook"; ValueData: ""; Flags: uninsdeletevalue
Root: HKA; Subkey: "Software\Classes\MicroCode.Notebook"; ValueType: string; ValueName: ""; ValueData: "MicroCode Notebook"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\MicroCode.Notebook\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\MicroCode.exe"",0"
Root: HKA; Subkey: "Software\Classes\MicroCode.Notebook\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\MicroCode.exe"" ""%1"""
; Win+R "MicroCode"
Root: HKA; Subkey: "Software\Microsoft\Windows\CurrentVersion\App Paths\MicroCode.exe"; ValueType: string; ValueName: ""; ValueData: "{app}\MicroCode.exe"; Flags: uninsdeletekey

[Run]
Filename: "{app}\MicroCode.exe"; Description: "{cm:LaunchProgram,MicroCode}"; Flags: nowait postinstall skipifsilent
; in-app updates run the installer with /SILENT /update=1: start MicroCode again afterwards
Filename: "{app}\MicroCode.exe"; Flags: nowait; Check: IsInAppUpdate

[Code]
function IsInAppUpdate: Boolean;
begin
  Result := ExpandConstant('{param:update|0}') = '1';
end;
