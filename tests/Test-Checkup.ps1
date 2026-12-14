# Testes do Checkup: só a parte que decide (dados de mentira). Nada é lido do sistema.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '..\Checkup\Checkup.psm1') -Force
$script:ok = 0
function Check([string]$n, [bool]$c) { if (-not $c) { throw "FALHOU: $n" }; $script:ok++ }
function Pc([hashtable]$h) {
    $d = @{ Cpu = 'AMD Ryzen 5 4600G with Radeon Graphics'; Memorias = @(
            [pscustomobject]@{ Nominal = 3200; Atual = 3200; Fabricante = 'A-DATA'; Slot = 'DIMM_A2' },
            [pscustomobject]@{ Nominal = 3200; Atual = 3200; Fabricante = 'A-DATA'; Slot = 'DIMM_B2' })
        BiosData = (Get-Date).AddMonths(-3); PlacaFabricante = 'ASUS'; PlacaModelo = 'X'; Microcode = $null
        ChipsetAMD = $true; GameBar = $true; PlanoAtivo = '381b4222-f694-41f0-9685-ff5bb260df2e'; HVCI = $false; GameMode = $true; Notebook = $false }
    foreach ($k in $h.Keys) { $d[$k] = $h[$k] }
    return ,@(Get-VCKAchados $d)
}
function Ids($a) { return @($a | ForEach-Object { $_.Id }) }

Check 'PC certinho não tem achados' ((Pc @{}).Count -eq 0)
Check 'memória abaixo do nominal' ((Ids (Pc @{ Memorias = @([pscustomobject]@{ Nominal = 3200; Atual = 2133; Fabricante = 'X'; Slot = 'A' }, [pscustomobject]@{ Nominal = 3200; Atual = 2133; Fabricante = 'X'; Slot = 'B' }) })) -contains 'ram-xmp')
Check 'um pente só' ((Ids (Pc @{ Memorias = @([pscustomobject]@{ Nominal = 3200; Atual = 3200; Fabricante = 'X'; Slot = 'A' }) })) -contains 'ram-canal')
Check 'notebook com um pente não avisa canal' (-not ((Ids (Pc @{ Notebook = $true; Memorias = @([pscustomobject]@{ Nominal = 3200; Atual = 3200; Fabricante = 'X'; Slot = 'A' }) })) -contains 'ram-canal'))
Check 'pentes mistos' ((Ids (Pc @{ Memorias = @([pscustomobject]@{ Nominal = 3200; Atual = 3200; Fabricante = 'A-DATA'; Slot = 'A' }, [pscustomobject]@{ Nominal = 3200; Atual = 3200; Fabricante = 'Undefined'; Slot = 'B' }) })) -contains 'ram-mista')
Check 'BIOS antiga' ((Ids (Pc @{ BiosData = (Get-Date).AddMonths(-23) })) -contains 'bios')
Check 'BIOS recente não avisa' (-not ((Ids (Pc @{ BiosData = (Get-Date).AddMonths(-5) })) -contains 'bios'))
Check 'sem chipset AMD' ((Ids (Pc @{ ChipsetAMD = $false })) -contains 'chipset')
Check 'Intel não pede chipset AMD' (-not ((Ids (Pc @{ Cpu = 'Intel(R) Core(TM) i5-12400F'; ChipsetAMD = $false })) -contains 'chipset'))
Check 'X3D dois CCDs sem Game Bar' ((Ids (Pc @{ Cpu = 'AMD Ryzen 9 7950X3D 16-Core Processor'; GameBar = $false })) -contains 'x3d-gamebar')
Check 'X3D dois CCDs fora do Equilibrado' ((Ids (Pc @{ Cpu = 'AMD Ryzen 9 9950X3D'; PlanoAtivo = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' })) -contains 'x3d-plano')
Check '7800X3D (um CCD) sem Game Bar não alerta' (-not ((Ids (Pc @{ Cpu = 'AMD Ryzen 7 7800X3D'; GameBar = $false })) -contains 'x3d-gamebar'))
Check 'Intel 14ª com microcode velho' ((Ids (Pc @{ Cpu = 'Intel(R) Core(TM) i9-14900K'; Microcode = 0x129 })) -contains 'intel-ucode')
Check 'Intel 14ª com 0x12B ok' ((Ids (Pc @{ Cpu = 'Intel(R) Core(TM) i7-13700KF'; Microcode = 0x12B })) -contains 'intel-ok')
Check 'Intel móvel não é afetado' (-not (Test-VCKIntelAfetado '13th Gen Intel(R) Core(TM) i7-13700H'))
Check 'Intel 12ª não é afetado' (-not (Test-VCKIntelAfetado 'Intel(R) Core(TM) i5-12600K'))
Check 'VBS ligado vira informação' ((Pc @{ HVCI = $true })[0].Nivel -eq 'info')
Check 'Modo de Jogo desligado' ((Ids (Pc @{ GameMode = $false })) -contains 'gamemode')
Check 'bloqueio X3D' ($null -ne (Test-VCKBloqueio @([pscustomobject]@{ cpu = 'x3d2ccd'; motivo = 'm' }) 'AMD Ryzen 9 7900X3D'))
Check 'sem bloqueio no 4600G' ($null -eq (Test-VCKBloqueio @([pscustomobject]@{ cpu = 'x3d2ccd'; motivo = 'm' }) 'AMD Ryzen 5 4600G'))
Check 'sem condição, sem bloqueio' ($null -eq (Test-VCKBloqueio $null 'x'))
Check 'achado vira card' ((ConvertTo-VCKCard (New-VCKAchado 'a' 'alerta' 't' 'x')).Veredito -eq 'critico')
"Checkup: $script:ok verificações passaram; nada foi lido do sistema."
