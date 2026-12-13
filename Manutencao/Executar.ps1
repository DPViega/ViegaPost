param([ValidateSet('limpeza','rapida','checagem')][string]$Modo = 'checagem')
# Executor das tarefas agendadas do ViegaPost. Roda a partir de %ProgramData%\ViegaPost\manutencao\bin.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Manutencao.psm1') -Force
$cfg = $null
try { $cfg = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
$app = if ($cfg) { [string]$cfg.appDir } else { '' }
try {
    if ($Modo -eq 'limpeza') { [void](Invoke-VMNScheduled $app) }
    elseif ($Modo -eq 'rapida') { [void](Invoke-VMNQuick -Config $cfg) }
    else { [void](Invoke-VMNDailyCheck (Join-Path $PSScriptRoot 'catalogo.json')) }
} catch {
    try { Add-Content -LiteralPath (Join-Path (Get-VMNHome) ('execucao_' + (Get-Date -Format 'yyyy-MM') + '.txt')) -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + "  [$Modo] erro: " + $_.Exception.Message) -Encoding UTF8 } catch { }
    exit 1
}
