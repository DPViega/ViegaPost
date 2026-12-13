$ErrorActionPreference='Stop'
$Base=Split-Path $PSScriptRoot -Parent; $Assets=Join-Path $Base 'assets'
$NomeApp='VIEGA POST'; $VersaoApp='2.1.0'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$source=Get-Content (Join-Path $Base 'ViegaPost.ps1') -Raw -Encoding UTF8
$source=$source.Substring($source.IndexOf('$CaminhoCatalogo ='))
$source=$source.Replace('$env:ProgramData',("'"+(Join-Path $PSScriptRoot 'ui-fixture')+"'"))
$source=$source.Replace('try { [void]$janela.ShowDialog() } finally { $script:MutexApp.ReleaseMutex(); $script:MutexApp.Dispose() }','')
# No elevation, no top-level native calls, no window shown, no event actions invoked.
. ([scriptblock]::Create($source))
if(-not $janela){throw 'No WPF window constructed'}
if(@($script:CaixasAuto | Where-Object IsChecked).Count){throw 'Auto choice preselected'}
"WPF construction OK; auto choices: $(@($script:CaixasAuto).Count); unchecked; no optimization executed."
