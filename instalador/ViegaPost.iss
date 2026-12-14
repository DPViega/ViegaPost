; Instalador do ViegaPost (Inno Setup 6). Gerado pelo GitHub Actions a cada versão (tag vX.Y.Z).
; Compilar à mão:  ISCC.exe /DAppVersion=2.4.0 /DStageDir=..\stage instalador\ViegaPost.iss

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef StageDir
  #define StageDir "..\stage"
#endif
#define PS "{sys}\WindowsPowerShell\v1.0\powershell.exe"
; Aspas simples no #define: o "" de dentro chega ao [Icons]/[Run] como aspas escapadas.
#define PSArgs '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File ""{app}\ViegaPost.ps1""'

[Setup]
AppId={{7BB88DBE-42AB-4786-BA2D-DA4AB84756C2}
AppName=ViegaPost
AppVersion={#AppVersion}
AppVerName=ViegaPost {#AppVersion}
AppPublisher=Viega
AppPublisherURL=https://github.com/DPViega/ViegaPost
AppSupportURL=https://github.com/DPViega/ViegaPost/issues
AppUpdatesURL=https://github.com/DPViega/ViegaPost/releases
DefaultDirName={autopf}\ViegaPost
DisableProgramGroupPage=yes
DisableDirPage=auto
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
OutputDir=..\dist
OutputBaseFilename=ViegaPost-Setup-{#AppVersion}
SetupIconFile=..\assets\viega-post.ico
UninstallDisplayIcon={app}\assets\viega-post.ico
UninstallDisplayName=ViegaPost
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=no
VersionInfoVersion={#AppVersion}
VersionInfoProductName=ViegaPost
VersionInfoDescription=ViegaPost - pós-formatação do Windows

[Languages]
Name: "ptbr"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"

[Tasks]
Name: "desktopicon"; Description: "Criar atalho na Área de Trabalho"; GroupDescription: "Atalhos:"

[InstallDelete]
; Código antigo sai antes de copiar o novo (logs e dados ficam).
Type: filesandordirs; Name: "{app}\Manutencao"
Type: filesandordirs; Name: "{app}\Atualizacao"
Type: filesandordirs; Name: "{app}\Checkup"
Type: filesandordirs; Name: "{app}\Diagnostico"
Type: filesandordirs; Name: "{app}\Medicao"
Type: files; Name: "{app}\ViegaPost.ps1"

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

[Dirs]
Name: "{app}\logs"

[Icons]
Name: "{autoprograms}\ViegaPost"; Filename: "{#PS}"; Parameters: "{#PSArgs}"; WorkingDir: "{app}"; IconFilename: "{app}\assets\viega-post.ico"; Comment: "Pós-formatação do Windows"
Name: "{autodesktop}\ViegaPost"; Filename: "{#PS}"; Parameters: "{#PSArgs}"; WorkingDir: "{app}"; IconFilename: "{app}\assets\viega-post.ico"; Tasks: desktopicon

[Run]
Filename: "{#PS}"; Parameters: "{#PSArgs}"; WorkingDir: "{app}"; Description: "Abrir o ViegaPost"; Flags: postinstall nowait skipifsilent
Filename: "{#PS}"; Parameters: "{#PSArgs}"; WorkingDir: "{app}"; Flags: nowait; Check: Relancar

[UninstallRun]
; Remove as tarefas da Manutenção automática, se existirem.
Filename: "{sys}\schtasks.exe"; Parameters: "/Delete /TN ""\ViegaPost\Manutencao"" /F"; Flags: runhidden; RunOnceId: "TarefaManutencao"
Filename: "{sys}\schtasks.exe"; Parameters: "/Delete /TN ""\ViegaPost\Rapida"" /F"; Flags: runhidden; RunOnceId: "TarefaRapida"
Filename: "{sys}\schtasks.exe"; Parameters: "/Delete /TN ""\ViegaPost\Checagem"" /F"; Flags: runhidden; RunOnceId: "TarefaChecagem"

[Code]
function Relancar: Boolean;
begin
  Result := WizardSilent and (ExpandConstant('{param:RELAUNCH|0}') = '1');
end;
