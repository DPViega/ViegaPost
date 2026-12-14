param([string]$Saida = (Join-Path $PSScriptRoot 'capturas'))
# Monta a interface sem mostrar a janela e salva PNGs de algumas telas. Não executa nenhuma otimização.
$ErrorActionPreference = 'Stop'
$Base = Split-Path $PSScriptRoot -Parent; $Assets = Join-Path $Base 'assets'
$NomeApp = 'VIEGA POST'; $VersaoApp = [regex]::Match(((Get-Content (Join-Path $Base 'ViegaPost.ps1') -TotalCount 15 -Encoding UTF8) -join ' '), "VersaoApp = '([^']+)'").Groups[1].Value
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$source = Get-Content (Join-Path $Base 'ViegaPost.ps1') -Raw -Encoding UTF8
$source = $source.Substring($source.IndexOf('$CaminhoCatalogo ='))
$source = $source.Replace('$env:ProgramData', ("'" + (Join-Path $PSScriptRoot 'ui-fixture') + "'"))
$source = $source.Replace('try { [void]$janela.ShowDialog() } finally { $script:MutexApp.ReleaseMutex(); $script:MutexApp.Dispose() }', '')
. ([scriptblock]::Create($source))
[void][IO.Directory]::CreateDirectory($Saida)
$root = $janela.Content
$janela.Content = $null
$holder = New-Object System.Windows.Controls.Border
$holder.Resources = $janela.Resources
$holder.Background = $janela.Background
[System.Windows.Documents.TextElement]::SetFontFamily($holder, $janela.FontFamily)
[System.Windows.Documents.TextElement]::SetFontSize($holder, 13)
[System.Windows.Documents.TextElement]::SetForeground($holder, $janela.Foreground)
$holder.Child = $root
function Capturar([string]$nome, [int]$w = 1280, [int]$h = 820) {
    $holder.Measure((New-Object System.Windows.Size($w, $h)))
    $holder.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
    $holder.UpdateLayout()
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
    $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($holder)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $fs = [IO.File]::Create((Join-Path $Saida "$nome.png")); try { $enc.Save($fs) } finally { $fs.Dispose() }
}
MostrarCategoria $NomeInicio; Capturar '1-inicio'
MostrarCategoria 'Windows'; Capturar '2-otimizacao-windows'
$cb = @($Caixas['Windows'])[1]; if ($cb) { $cb.IsChecked = $true; $cb2 = @($Caixas['Windows'])[3]; if ($cb2) { $cb2.IsChecked = $true }; AtualizarContagem }
Capturar '3-otimizacao-selecao'
foreach ($c in (TodasAsCaixas)) { $c.IsChecked = $false }; AtualizarContagem
MostrarCategoria $NomeAuto; Capturar '4-recomendada'
MostrarCategoria 'Essenciais'; Capturar '5-apps'
MostrarCategoria $NomeManut; Capturar '6-manutencao'
MostrarCategoria 'Ferramentas'; Capturar '7-ferramentas'
MostrarConsole $true; AdicionarLinha '===== teste do console ====='; AdicionarLinha '    OK linha de exemplo'; Capturar '8-console'
"Capturas em $Saida"
