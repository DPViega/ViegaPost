param(
    [Parameter(Mandatory)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Versao,
    [string]$Notas = '',
    [string]$Rodape = ''   # linhas extras no fim do commit (ex.: Co-Authored-By)
)
# Publica uma versão: testes, versão no código, notas, commit, tag e push.
# O GitHub Actions (.github/workflows/release.yml) gera o instalador e a Release.
$ErrorActionPreference = 'Stop'
$raiz = Split-Path $PSScriptRoot -Parent
Set-Location $raiz
if (git status --porcelain) { throw 'Há alterações sem commit. Faça o commit (ou descarte) antes de publicar.' }
if (git tag --list "v$Versao") { throw "A tag v$Versao já existe." }
$arq = Join-Path $raiz 'ViegaPost.ps1'
$txt = [IO.File]::ReadAllText($arq)
$atual = [regex]::Match($txt, "(?m)^\`$VersaoApp = '([^']+)'").Groups[1].Value
if ([version]$Versao -le [version]$atual) { throw "A versão nova ($Versao) precisa ser maior que a atual ($atual)." }

foreach ($t in 'Test-Manutencao.ps1', 'Test-Atualizador.ps1', 'Test-Checkup.ps1', 'Test-Diagnostico.ps1', 'Test-Medicao.ps1') {
    powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $raiz "tests\$t")
    if ($LASTEXITCODE) { throw "$t falhou; nada foi publicado." }
}

$txt = [regex]::Replace($txt, "(?m)^\`$VersaoApp = '[^']+'", "`$VersaoApp = '$Versao'")
[IO.File]::WriteAllText($arq, $txt, (New-Object Text.UTF8Encoding $true))
$notasArq = Join-Path $raiz "docs\notas\v$Versao.md"
if (-not (Test-Path $notasArq)) {
    if (-not $Notas) { $Notas = "Versão $Versao." }
    [IO.File]::WriteAllText($notasArq, "## O que há de novo`n`n$Notas`n", (New-Object Text.UTF8Encoding $false))
}
git add -A
$msgArq = Join-Path $env:TEMP "vp-commit-$Versao.txt"
[IO.File]::WriteAllText($msgArq, "ViegaPost $Versao" + $(if ($Rodape) { "`n`n$Rodape" } else { '' }) + "`n")
git commit -q -F $msgArq
Remove-Item $msgArq
git tag -a "v$Versao" -m "ViegaPost $Versao"
git push origin HEAD
git push origin "v$Versao"
"Enviado. Acompanhe a geração em: https://github.com/DPViega/ViegaPost/actions"
