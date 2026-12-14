# ViegaPost - Checkup do PC (só leitura): o que mais pesa no hardware, na BIOS e no Windows.
# Get-VCKDados lê o sistema; Get-VCKAchados decide (função pura, testada em tests/Test-Checkup.ps1).
Set-StrictMode -Version Latest

$PlanoEquilibrado = '381b4222-f694-41f0-9685-ff5bb260df2e'

function Test-VCKX3DDoisCCDs([string]$Cpu) { return ($Cpu -match '\b(7900|7950|9900|9950)X3D\b') }

function Test-VCKIntelAfetado([string]$Cpu) {
    # Core i 13ª/14ª geração de desktop (Raptor Lake). Os móveis (H, HX, U, P) a Intel diz que não são afetados.
    $m = [regex]::Match($Cpu, '\bi[3579]-1[34]\d{3}([A-Z]*)\b')
    if (-not $m.Success) { return $false }
    return ($m.Groups[1].Value -notmatch '^(H|HX|U|P|HK)$')
}

function Test-VCKBloqueio($Condicoes, [string]$Cpu) {
    # Devolve o motivo do primeiro bloqueio que vale para este PC, ou $null.
    foreach ($c in @($Condicoes)) {
        if (-not $c) { continue }
        $cond = [string]$c.cpu
        if ($cond -eq 'x3d2ccd' -and (Test-VCKX3DDoisCCDs $Cpu)) { return [string]$c.motivo }
        if ($cond -eq 'intel1314' -and (Test-VCKIntelAfetado $Cpu)) { return [string]$c.motivo }
    }
    return $null
}

function New-VCKAchado([string]$Id, [string]$Nivel, [string]$Titulo, [string]$Texto, [string]$Acao = '') {
    [pscustomobject]@{ Id = $Id; Nivel = $Nivel; Titulo = $Titulo; Texto = $Texto; Acao = $Acao }
}

function Get-VCKAchados($D) {
    $out = New-Object System.Collections.Generic.List[object]
    $cpu = [string]$D.Cpu
    $amd = $cpu -match 'AMD|Ryzen'
    $mods = @($D.Memorias | Where-Object { $_ })

    # Memória
    if ($mods.Count) {
        $lentos = @($mods | Where-Object { $_.Nominal -gt 0 -and $_.Atual -gt 0 -and $_.Atual -lt ($_.Nominal - 50) })
        if ($lentos.Count) {
            $m = $lentos[0]
            $out.Add((New-VCKAchado 'ram-xmp' 'alerta' "Memória rodando a $($m.Atual) MT/s (o pente aceita $($m.Nominal))" 'Ligue o perfil XMP, EXPO ou DOCP na BIOS. Em jogos sensíveis à memória isso rende dois dígitos de ganho nos 1% lows. Depois teste a estabilidade.' 'bios'))
        }
        if ($mods.Count -eq 1 -and -not $D.Notebook) {
            $out.Add((New-VCKAchado 'ram-canal' 'aviso' 'Só um pente de memória (single channel)' 'Com um pente só, a memória trabalha com metade da banda. Pesa muito em vídeo integrado e em jogos que dependem do processador. Dois pentes iguais resolvem.' ''))
        }
        $fabs = @($mods | ForEach-Object { ([string]$_.Fabricante).Trim() } | Where-Object { $_ -and $_ -notmatch '^(Undefined|Unknown|0+)$' } | Sort-Object -Unique)
        $semFab = @($mods | Where-Object { -not ([string]$_.Fabricante).Trim() -or ([string]$_.Fabricante) -match '^(Undefined|Unknown|0+)$' }).Count
        if ($mods.Count -gt 1 -and ($fabs.Count -gt 1 -or ($fabs.Count -ge 1 -and $semFab -gt 0))) {
            $out.Add((New-VCKAchado 'ram-mista' 'info' 'Pentes de memória de fabricantes diferentes' 'Costuma funcionar, mas é a primeira suspeita se aparecerem telas azuis ou erros de hardware com o XMP ligado.' ''))
        }
    }

    # BIOS
    if ($D.BiosData -is [datetime]) {
        $meses = [int](((Get-Date) - $D.BiosData).TotalDays / 30.4)
        if ($meses -ge 18) {
            $out.Add((New-VCKAchado 'bios' 'aviso' "BIOS de $($D.BiosData.ToString('MM/yyyy')) ($meses meses)" "Veja no site da $($D.PlacaFabricante) se há versão nova para a $($D.PlacaModelo). Atualizações trazem correções de memória, microcode e estabilidade. Siga o guia do fabricante e não desligue o PC no meio." 'bios'))
        }
    }

    # Intel 13ª/14ª
    if (Test-VCKIntelAfetado $cpu) {
        if ($null -ne $D.Microcode -and $D.Microcode -lt 0x12B) {
            $out.Add((New-VCKAchado 'intel-ucode' 'alerta' ("Microcode 0x{0:X} neste {1}" -f $D.Microcode, $cpu) 'A Intel liga a instabilidade dos Core 13ª e 14ª geração a tensões altas que degradam o processador. A correção é o microcode 0x12B, que vem pela atualização de BIOS, junto com as Intel Default Settings. Atualize a BIOS antes de qualquer overclock.' 'bios'))
        } else {
            $out.Add((New-VCKAchado 'intel-ok' 'info' 'Processador Intel 13ª/14ª geração' 'Mantenha as Intel Default Settings na BIOS e não faça overclock de tensão.' ''))
        }
    }

    # AMD
    if ($amd -and -not $D.ChipsetAMD) {
        $out.Add((New-VCKAchado 'chipset' 'alerta' 'Driver de chipset AMD não encontrado' 'É o driver mais importante de um Ryzen: plano de energia, gerenciamento de núcleos e, nos X3D de dois CCDs, o que manda o jogo para os núcleos com cache. Instale pela aba Apps > Processador.' 'chipset'))
    }
    if (Test-VCKX3DDoisCCDs $cpu) {
        if (-not $D.GameBar) { $out.Add((New-VCKAchado 'x3d-gamebar' 'alerta' 'X3D de dois CCDs sem a Xbox Game Bar' 'A AMD usa a Game Bar para reconhecer o jogo e estacionar os núcleos sem cache. Reinstale a Xbox Game Bar pela Microsoft Store.' 'gamebar')) }
        if ($D.PlanoAtivo -and $D.PlanoAtivo -ne $PlanoEquilibrado) { $out.Add((New-VCKAchado 'x3d-plano' 'alerta' 'X3D de dois CCDs fora do plano Equilibrado' 'A AMD orienta o plano Equilibrado do Windows nesses processadores; outros planos podem impedir o estacionamento de núcleos.' 'energia')) }
    }

    # Windows
    if ($D.HVCI) {
        $out.Add((New-VCKAchado 'vbs' 'info' 'Integridade de Memória (VBS) ligada' 'A própria Microsoft diz que ela pode pesar em jogos; testes mediram de 5% a 10% em alguns títulos. É proteção real: meça antes e depois e só desligue se o ganho aparecer.' 'ajuste:IntegridadeMemoria'))
    }
    if ($D.GameMode -eq $false) {
        $out.Add((New-VCKAchado 'gamemode' 'aviso' 'Modo de Jogo desligado' 'O Modo de Jogo segura tarefas de fundo durante o jogo e melhora os 1% lows quando há coisa rodando junto. Ligue em Configurações > Jogos.' 'gamemode'))
    }
    if ($D.Notebook) {
        $out.Add((New-VCKAchado 'mux' 'info' 'Notebook: confira o MUX / Advanced Optimus' 'Se o notebook tiver chave MUX (modo "só placa dedicada"), ligar para jogar na tomada pode render de 0% a mais de 10%, dependendo do modelo. Fica no software do fabricante (Armoury Crate, Vantage, NitroSense etc.).' ''))
    }
    return $out.ToArray()
}

function ConvertTo-VCKCard($A) {
    $vd = @{ alerta = 'critico'; aviso = 'aviso'; info = 'ok' }[$A.Nivel]
    $selo = @{ alerta = 'CORRIGIR'; aviso = 'ATENÇÃO'; info = 'SABER' }[$A.Nivel]
    [pscustomobject]@{ Titulo = $A.Titulo; Meta = ''; Veredito = $vd; Selo = $selo; Motivos = $A.Texto; Metricas = (New-Object System.Collections.Generic.List[object]) }
}

function Get-VCKDados {
    $d = @{ Cpu = ''; Memorias = @(); BiosData = $null; PlacaFabricante = ''; PlacaModelo = ''; Microcode = $null
            ChipsetAMD = $false; GameBar = $true; PlanoAtivo = ''; HVCI = $false; GameMode = $null; Notebook = $false }
    try { $d.Cpu = ([string](Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1).Name).Trim() } catch {}
    try {
        $d.Memorias = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop | ForEach-Object {
            [pscustomobject]@{ Nominal = [int]$_.Speed; Atual = [int]$_.ConfiguredClockSpeed; Fabricante = [string]$_.Manufacturer; Slot = [string]$_.DeviceLocator } })
    } catch {}
    try {
        $b = Get-CimInstance Win32_BIOS -ErrorAction Stop; if ($b.ReleaseDate) { $d.BiosData = [datetime]$b.ReleaseDate }
        $bb = Get-CimInstance Win32_BaseBoard -ErrorAction Stop; $d.PlacaFabricante = ([string]$bb.Manufacturer).Trim(); $d.PlacaModelo = ([string]$bb.Product).Trim()
    } catch {}
    try {
        $rev = (Get-ItemProperty 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -ErrorAction Stop).'Update Revision'
        if ($rev -is [byte[]] -and $rev.Length -ge 8) { $d.Microcode = [BitConverter]::ToUInt32($rev, 4) }
    } catch {}
    try {
        $chaves = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        $d.ChipsetAMD = [bool](@(Get-ItemProperty $chaves -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -match 'AMD Chipset' }).Count)
    } catch {}
    try { $d.GameBar = [bool](Get-AppxPackage -Name Microsoft.XboxGamingOverlay -ErrorAction SilentlyContinue) } catch {}
    try { $m = [regex]::Match((powercfg /getactivescheme | Out-String), '[0-9a-fA-F-]{36}'); if ($m.Success) { $d.PlanoAtivo = $m.Value.ToLower() } } catch {}
    try {
        $dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
        $d.HVCI = (@($dg.SecurityServicesRunning) -contains 2)
    } catch {}
    try {
        $gm = Get-ItemProperty 'HKCU:\Software\Microsoft\GameBar' -ErrorAction SilentlyContinue
        if ($gm -and $gm.PSObject.Properties['AutoGameModeEnabled']) { $d.GameMode = ([int]$gm.AutoGameModeEnabled -ne 0) } else { $d.GameMode = $true }
    } catch {}
    try { $d.Notebook = [bool](Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue) } catch {}
    return $d
}

Export-ModuleMember -Function Test-VCKX3DDoisCCDs, Test-VCKIntelAfetado, Test-VCKBloqueio, Get-VCKAchados, ConvertTo-VCKCard, Get-VCKDados, New-VCKAchado
