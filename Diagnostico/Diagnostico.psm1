# ViegaPost - Diagnóstico (só leitura): erros de hardware, saúde dos discos e teste de rede.
#
# Adaptado de C# para PowerShell a partir do ResetExplode (OcCheck.cs, DiskHealth.cs, NetworkTest.cs):
# https://github.com/GustavoReset/ResetExplode
#
#   MIT License
#   Copyright (c) 2026 Gustavo (GustavoReset)
#   Permission is hereby granted, free of charge, to any person obtaining a copy of this software and
#   associated documentation files (the "Software"), to deal in the Software without restriction,
#   including without limitation the rights to use, copy, modify, merge, publish, distribute,
#   sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is
#   furnished to do so, subject to the following conditions: The above copyright notice and this
#   permission notice shall be included in all copies or substantial portions of the Software.
#   THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.
#
# Nada aqui muda o sistema. O teste de rede baixa e envia dados de speed.cloudflare.com por ~15 s.

Set-StrictMode -Version Latest

# ---------------------------------------------------------------------------
# Cartão de resultado (o mesmo formato para os três diagnósticos)
# ---------------------------------------------------------------------------
$SelosPadrao = @{ ok = 'SAUDÁVEL'; aviso = 'ATENÇÃO'; critico = 'CRÍTICO'; semdados = 'SEM DADOS' }

function New-VDGCard([string]$Titulo, [string]$Meta, [string]$Veredito, [string]$Selo, [string]$Motivos, $Metricas) {
    if (-not $Selo) { $Selo = $SelosPadrao[$Veredito] }
    $lista = New-Object System.Collections.Generic.List[object]
    if ($Metricas) { foreach ($m in $Metricas) { $lista.Add($m) } }
    [pscustomobject]@{ Titulo = $Titulo; Meta = $Meta; Veredito = $Veredito; Selo = $Selo; Motivos = $Motivos; Metricas = $lista }
}
function New-VDGMetric([string]$Nome, [string]$Valor) { [pscustomobject]@{ Nome = $Nome; Valor = $Valor } }

function ConvertTo-VDGNumber($Valor) {
    if ($null -eq $Valor) { return $null }
    try { $d = [double]$Valor } catch { return $null }
    # 0xFFFF... e valores absurdos = "não suportado" em vários drivers
    if ($d -lt 0 -or $d -gt 1e12) { return $null }
    return $d
}

function Format-VDGTamanho([double]$Bytes) {
    if ($Bytes -le 0) { return '' }
    $u = 'B', 'KB', 'MB', 'GB', 'TB'; $i = 0; $v = $Bytes
    while ($v -ge 1000 -and $i -lt $u.Count - 1) { $v /= 1000; $i++ }
    return ('{0:0.#} {1}' -f $v, $u[$i])
}

function ConvertTo-VDGTexto([string]$Titulo, $Cards) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("ViegaPost · $Titulo · $((Get-Date).ToString('dd/MM/yyyy HH:mm'))")
    foreach ($c in $Cards) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine("[$($c.Selo)] $($c.Titulo)")
        if ($c.Meta) { [void]$sb.AppendLine($c.Meta) }
        if ($c.Motivos) { [void]$sb.AppendLine($c.Motivos) }
        foreach ($m in $c.Metricas) { [void]$sb.AppendLine("  $($m.Nome): $($m.Valor)") }
    }
    return $sb.ToString()
}

# ---------------------------------------------------------------------------
# Erros de hardware (WHEA) e reinícios do driver de vídeo
# ---------------------------------------------------------------------------
$RotulosHw = @{
    'WHEA-Logger 1'  = @('Erro de hardware fatal (WHEA 1)', 'fatal')
    'WHEA-Logger 18' = @('Processador: erro fatal (WHEA 18)', 'fatal')
    'WHEA-Logger 19' = @('Processador: erro corrigido (WHEA 19)', 'corrigido')
    'WHEA-Logger 47' = @('Memória: erro corrigido (WHEA 47)', 'corrigido')
    'WHEA-Logger 17' = @('PCI Express: erro corrigido (WHEA 17)', 'pcie')
    'nvlddmkm 13'    = @('Driver NVIDIA: erro (nvlddmkm 13)', 'video')
    'nvlddmkm 153'   = @('Driver NVIDIA reiniciado (nvlddmkm 153)', 'video')
    'Display 4101'   = @('Driver de vídeo reiniciado (Display 4101)', 'video')
}

function Get-VDGHardwareEvents([int]$Dias = 7) {
    $desde = (Get-Date).AddDays(-$Dias).ToUniversalTime().ToString('o')
    $xpath = "*[System[(Provider[@Name='Microsoft-Windows-WHEA-Logger'] or (Provider[@Name='nvlddmkm'] and (EventID=13 or EventID=153)) or (Provider[@Name='Display'] and EventID=4101) or (Provider[@Name='amdkmdag'] and (Level=1 or Level=2 or Level=3))) and TimeCreated[@SystemTime>='$desde']]]"
    try {
        $evs = @(Get-WinEvent -LogName System -FilterXPath $xpath -MaxEvents 500 -ErrorAction Stop)
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return @() }
        throw
    }
    foreach ($e in $evs) {
        $txt = ''
        try { if ($e.Message) { $txt = ($e.Message -split "`r?`n")[0].Trim() } } catch {}
        [pscustomobject]@{ Fonte = [string]$e.ProviderName; Id = [int]$e.Id; Quando = $e.TimeCreated; Texto = $txt }
    }
}

function New-VDGHardwareCard($Eventos, [int]$Dias, [string]$Erro = '') {
    $titulo = 'Erros de hardware'
    $meta = "Últimos $Dias dias · registro do Windows"
    if ($Erro) {
        return New-VDGCard $titulo $meta 'semdados' '' "Não foi possível ler o registro de eventos: $Erro" @()
    }
    $lista = @($Eventos | Where-Object { $_ })
    if (-not $lista.Count) {
        return New-VDGCard $titulo $meta 'ok' 'NENHUM ERRO' "Nenhum erro de hardware nem reinício do driver de vídeo nos últimos $Dias dias." @((New-VDGMetric 'Período' "últimos $Dias dias"))
    }
    $contagem = [ordered]@{}; $tipos = @{}
    foreach ($e in $lista) {
        $curta = ($e.Fonte -replace '^Microsoft-Windows-', '') + ' ' + $e.Id
        $info = $RotulosHw[$curta]
        if (-not $info) {
            if ($e.Fonte -like '*WHEA*') { $info = @("Outro erro de hardware (WHEA $($e.Id))", 'corrigido') }
            else { $info = @("Driver de vídeo AMD: erro ($curta)", 'video') }
        }
        if (-not $contagem.Contains($info[0])) { $contagem[$info[0]] = 0 }
        $contagem[$info[0]]++
        $tipos[$info[1]] = 1 + [int]$tipos[$info[1]]
    }
    $motivos = New-Object System.Collections.Generic.List[string]
    if ($tipos['fatal']) { $motivos.Add('O Windows registrou erro de hardware fatal. Causas comuns: overclock ou undervolt, perfil XMP/EXPO/DOCP da memória, temperatura alta ou fonte. Desfaça overclock e XMP e teste de novo.') }
    if ($tipos['corrigido']) { $motivos.Add("O hardware corrigiu sozinho $($tipos['corrigido']) erro(s), mas isso não acontece num PC estável: é sinal de overclock, undervolt ou XMP no limite, ou de temperatura alta.") }
    if ($tipos['video']) { $motivos.Add("O driver de vídeo travou ou reiniciou $($tipos['video']) vez(es) (a tela pisca preta e volta). Causas comuns: overclock da placa de vídeo, driver, temperatura ou fonte.") }
    if ($tipos['pcie']) { $motivos.Add('Erros corrigidos de PCI Express (WHEA 17) costumam vir da economia de energia do PCIe (ASPM) ou de uma placa mal encaixada. Sem travamentos, em geral são inofensivos.') }
    $veredito = if ($tipos['fatal']) { 'critico' } else { 'aviso' }
    $m = New-Object System.Collections.Generic.List[object]
    foreach ($k in $contagem.Keys) { $m.Add((New-VDGMetric $k ([string]$contagem[$k]))) }
    $ult = @($lista | Sort-Object Quando -Descending)[0]
    $det = "$($ult.Quando.ToString('dd/MM HH:mm')) · $($ult.Fonte -replace '^Microsoft-Windows-', '') $($ult.Id)"
    if ($ult.Texto) { $det += " · $($ult.Texto)" }
    $m.Add((New-VDGMetric 'Último' $det))
    $m.Add((New-VDGMetric 'Período' "últimos $Dias dias"))
    return New-VDGCard $titulo $meta $veredito '' ($motivos -join ' ') $m
}

function Invoke-VDGHardwareCheck([int]$Dias = 7) {
    try { $ev = @(Get-VDGHardwareEvents $Dias) } catch { return @(New-VDGHardwareCard $null $Dias $_.Exception.Message) }
    return @(New-VDGHardwareCard $ev $Dias)
}

# ---------------------------------------------------------------------------
# Saúde dos discos (API de armazenamento do Windows + S.M.A.R.T.)
# ---------------------------------------------------------------------------
function New-VDGDiskCard([hashtable]$R) {
    $ssd = ($R.Midia -eq 'SSD') -or ($R.Barramento -eq 'NVMe')
    $usb = $R.Barramento -eq 'USB'
    $temp = $R.Temp; if ($null -ne $temp -and $temp -le 0) { $temp = $null }
    $crit = New-Object System.Collections.Generic.List[string]
    $warn = New-Object System.Collections.Generic.List[string]
    $saude = 5; if ($null -ne $R.Saude) { $saude = [int]$R.Saude }
    $temDados = ($saude -ne 5) -or ($null -ne $R.FalhaPrevista) -or ($null -ne $R.Desgaste) -or ($null -ne $temp) -or ($null -ne $R.HorasLigado)

    if ($R.FalhaPrevista -eq $true) { $crit.Add('O próprio disco avisa (S.M.A.R.T.) que deve falhar em breve. Faça backup agora.') }
    if ($saude -eq 2) { $crit.Add('O Windows classifica o disco como NÃO saudável.') }
    elseif ($saude -eq 1) { $warn.Add('O Windows classifica a saúde do disco como "atenção".') }
    if ($null -ne $R.Desgaste) {
        $w = [double]$R.Desgaste
        if ($w -ge 95) { $crit.Add(('Desgaste de {0:0}%: o SSD está no fim da vida útil. Troque e faça backup.' -f $w)) }
        elseif ($w -ge 80) { $warn.Add(('Desgaste de {0:0}%: o SSD já gastou boa parte da vida útil. Planeje a troca.' -f $w)) }
    }
    if ($null -ne $temp) {
        if ($ssd) { $okMax = 70; $critMax = 85 } else { $okMax = 55; $critMax = 65 }
        if ($temp -ge $critMax) { $crit.Add(('Temperatura de {0:0} °C é muito alta para este disco.' -f $temp)) }
        elseif ($temp -ge $okMax) { $warn.Add(('Temperatura de {0:0} °C está alta. Melhore a ventilação.' -f $temp)) }
    }
    $lnc = [double]$(if ($null -ne $R.LeituraNaoCorrigida) { $R.LeituraNaoCorrigida } else { 0 })
    $enc = [double]$(if ($null -ne $R.EscritaNaoCorrigida) { $R.EscritaNaoCorrigida } else { 0 })
    if ($lnc -gt 0 -or $enc -gt 0) { $warn.Add(('Erros não corrigidos: {0:N0} de leitura e {1:N0} de escrita.' -f $lnc, $enc)) }

    if ($crit.Count) { $v = 'critico' } elseif ($warn.Count) { $v = 'aviso' } elseif ($temDados) { $v = 'ok' } else { $v = 'semdados' }
    if ($usb -and -not $temDados) { $v = 'semdados' }
    $motivos = @($crit) + @($warn)
    if (-not $motivos.Count) {
        if ($v -eq 'ok') { $motivos = @('Nenhum problema encontrado nas leituras disponíveis.') }
        else { $motivos = @('Este disco não informa dados de saúde (comum em pendrives e alguns HDs externos).') }
    }

    $tipo = $R.Midia; if (-not $tipo -and $ssd) { $tipo = 'SSD' }
    $partes = @($tipo, $R.Barramento, (Format-VDGTamanho ([double]$R.Tamanho)))
    if ($R.Letras) { $partes += "Unidades: $($R.Letras)" }
    $meta = (@($partes | Where-Object { $_ }) -join ' · ')

    $m = New-Object System.Collections.Generic.List[object]
    if ($null -ne $temp) {
        $t = '{0:0} °C' -f $temp
        if ($null -ne $R.TempMax -and $R.TempMax -gt 0) { $t += (' (máx. registrado {0:0})' -f $R.TempMax) }
        $m.Add((New-VDGMetric 'Temperatura' $t))
    }
    if ($null -ne $R.Desgaste) {
        $m.Add((New-VDGMetric 'Desgaste' ('{0:0}%' -f $R.Desgaste)))
        $m.Add((New-VDGMetric 'Vida útil restante' ('{0:0}%' -f [Math]::Max(0, 100 - [double]$R.Desgaste))))
    }
    if ($null -ne $R.HorasLigado) { $m.Add((New-VDGMetric 'Horas ligado' ('{0:N0} h ({1:N0} dias)' -f [double]$R.HorasLigado, ([double]$R.HorasLigado / 24)))) }
    if ($null -ne $R.Ciclos) { $m.Add((New-VDGMetric 'Ciclos liga/desliga' ('{0:N0}' -f [double]$R.Ciclos))) }
    if ($null -ne $R.ErrosLeitura) {
        $t = '{0:N0}' -f [double]$R.ErrosLeitura; if ($lnc -gt 0) { $t += (' ({0:N0} não corrigidos)' -f $lnc) }
        $m.Add((New-VDGMetric 'Erros de leitura' $t))
    }
    if ($null -ne $R.ErrosEscrita) {
        $t = '{0:N0}' -f [double]$R.ErrosEscrita; if ($enc -gt 0) { $t += (' ({0:N0} não corrigidos)' -f $enc) }
        $m.Add((New-VDGMetric 'Erros de escrita' $t))
    }
    if ($null -ne $R.FalhaPrevista) { $m.Add((New-VDGMetric 'Falha prevista (S.M.A.R.T.)' $(if ($R.FalhaPrevista) { 'SIM' } else { 'Não' }))) }
    $nomeSaude = @{ 0 = 'Saudável'; 1 = 'Atenção'; 2 = 'Não saudável' }[$saude]
    if ($nomeSaude) { $m.Add((New-VDGMetric 'Saúde segundo o Windows' $nomeSaude)) }
    if ($R.Firmware) { $m.Add((New-VDGMetric 'Firmware' $R.Firmware)) }

    return New-VDGCard $R.Modelo $meta $v '' ($motivos -join ' ') $m
}

function Get-VDGCimRaw($Obj, [string]$Nome) {
    # Valor bruto da instância CIM. O módulo Storage do Windows, quando carregado, troca a exibição de
    # MediaType/BusType/HealthStatus por texto ("SSD", "NVMe"); por isso não dá para ler $obj.MediaType.
    try { $p = $Obj.CimInstanceProperties[$Nome]; if ($p) { return $p.Value } } catch {}
    return $null
}

function Get-VDGDiskRaw {
    $raws = @{}
    foreach ($d in @(Get-CimInstance Win32_DiskDrive -ErrorAction Stop)) {
        $idx = [int]$d.Index
        $pnp = [string]$d.PNPDeviceID
        $bus = [string]$d.InterfaceType; if ($pnp -like 'USBSTOR*') { $bus = 'USB' }
        $raws[$idx] = @{ Indice = $idx; Modelo = ([string]$d.Model).Trim(); Serial = ([string]$d.SerialNumber).Trim(); Firmware = ([string]$d.FirmwareRevision).Trim()
            Barramento = $bus; Midia = ''; Tamanho = [double]$d.Size; Pnp = $pnp; Saude = 5; FalhaPrevista = $null
            Temp = $null; TempMax = $null; Desgaste = $null; HorasLigado = $null; ErrosLeitura = $null; ErrosEscrita = $null
            LeituraNaoCorrigida = $null; EscritaNaoCorrigida = $null; Ciclos = $null; Letras = '' }
        if (-not $raws[$idx].Modelo) { $raws[$idx].Modelo = "Disco $idx" }
    }
    $ns = 'root/Microsoft/Windows/Storage'
    try {
        foreach ($pd in @(Get-CimInstance -Namespace $ns -ClassName MSFT_PhysicalDisk -ErrorAction Stop)) {
            $idx = 0
            if (-not [int]::TryParse([string](Get-VDGCimRaw $pd 'DeviceId'), [ref]$idx) -or -not $raws.ContainsKey($idx)) { continue }
            $r = $raws[$idx]
            $hs = Get-VDGCimRaw $pd 'HealthStatus'; if ($null -ne $hs) { $r.Saude = [int]$hs }
            $r.Midia = @{ 3 = 'HDD'; 4 = 'SSD'; 5 = 'SCM' }[[int](Get-VDGCimRaw $pd 'MediaType')]; if (-not $r.Midia) { $r.Midia = '' }
            $b = @{ 17 = 'NVMe'; 11 = 'SATA'; 7 = 'USB'; 10 = 'SAS'; 8 = 'RAID' }[[int](Get-VDGCimRaw $pd 'BusType')]; if ($b) { $r.Barramento = $b }
            try {
                $c = Get-CimAssociatedInstance -InputObject $pd -ResultClassName MSFT_StorageReliabilityCounter -ErrorAction Stop | Select-Object -First 1
                if ($c) {
                    $r.Temp = ConvertTo-VDGNumber $c.Temperature
                    $r.TempMax = ConvertTo-VDGNumber $c.TemperatureMax
                    $r.Desgaste = ConvertTo-VDGNumber $c.Wear
                    $r.HorasLigado = ConvertTo-VDGNumber $c.PowerOnHours
                    $r.ErrosLeitura = ConvertTo-VDGNumber $c.ReadErrorsTotal
                    $r.ErrosEscrita = ConvertTo-VDGNumber $c.WriteErrorsTotal
                    $r.LeituraNaoCorrigida = ConvertTo-VDGNumber $c.ReadErrorsUncorrected
                    $r.EscritaNaoCorrigida = ConvertTo-VDGNumber $c.WriteErrorsUncorrected
                    $r.Ciclos = ConvertTo-VDGNumber $c.StartStopCycleCount
                }
            } catch {}
        }
    } catch {}
    try {
        foreach ($p in @(Get-CimInstance -Namespace 'root/wmi' -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction Stop)) {
            foreach ($r in $raws.Values) {
                if ($r.Pnp -and ([string]$p.InstanceName).StartsWith($r.Pnp, [StringComparison]::OrdinalIgnoreCase)) {
                    $r.FalhaPrevista = ($r.FalhaPrevista -eq $true) -or [bool]$p.PredictFailure
                }
            }
        }
    } catch {}
    try {
        $letras = @{}
        foreach ($pt in @(Get-CimInstance -Namespace $ns -ClassName MSFT_Partition -ErrorAction Stop)) {
            $l = [int][char](Get-VDGCimRaw $pt 'DriveLetter')
            if ($l -le 0) { continue }
            $n = [int](Get-VDGCimRaw $pt 'DiskNumber')
            if (-not $letras.ContainsKey($n)) { $letras[$n] = New-Object System.Collections.Generic.List[string] }
            $letras[$n].Add(([string][char]$l) + ':')
        }
        foreach ($n in $letras.Keys) { if ($raws.ContainsKey($n)) { $raws[$n].Letras = (@($letras[$n] | Sort-Object -Unique) -join ' ') } }
    } catch {}
    return @($raws.Keys | Sort-Object | ForEach-Object { $raws[$_] })
}

function Invoke-VDGDiskCheck {
    try { $raws = @(Get-VDGDiskRaw) } catch { return @(New-VDGCard 'Não foi possível ler os discos' '' 'semdados' '' $_.Exception.Message @()) }
    if (-not $raws.Count) { return @(New-VDGCard 'Nenhum disco encontrado' '' 'semdados' '' 'O Windows não listou discos físicos.' @()) }
    return @($raws | ForEach-Object { New-VDGDiskCard $_ })
}

# ---------------------------------------------------------------------------
# Teste de rede: latência, jitter, perda, DNS, velocidade e bufferbloat
# ---------------------------------------------------------------------------
function Get-VDGPingStat([string]$Nome, [string]$Endereco, [double[]]$Rtts, [int]$Enviados) {
    $rs = @($Rtts | Where-Object { $null -ne $_ })
    $perda = if ($Enviados -gt 0) { 100.0 * ($Enviados - $rs.Count) / $Enviados } else { 0 }
    if (-not $rs.Count) {
        return [pscustomobject]@{ Nome = $Nome; Endereco = $Endereco; Enviados = $Enviados; Perda = 100.0; Min = 0; Media = 0; Max = 0; Jitter = 0; Respondeu = $false; Texto = 'não responde' }
    }
    $jit = 0.0
    for ($i = 1; $i -lt $rs.Count; $i++) { $jit += [Math]::Abs($rs[$i] - $rs[$i - 1]) }
    if ($rs.Count -gt 1) { $jit = $jit / ($rs.Count - 1) }
    $st = $rs | Measure-Object -Minimum -Maximum -Average
    $texto = 'média {0:0.#} ms · mín {1:0.#} · máx {2:0.#} · jitter {3:0.#} ms · perda {4:0.#}%' -f $st.Average, $st.Minimum, $st.Maximum, $jit, $perda
    [pscustomobject]@{ Nome = $Nome; Endereco = $Endereco; Enviados = $Enviados; Perda = $perda; Min = $st.Minimum; Media = $st.Average; Max = $st.Maximum; Jitter = $jit; Respondeu = $true; Texto = $texto }
}

function New-VDGNetworkCard([hashtable]$Med) {
    $gw = $Med.Roteador
    $net = @($Med.Internet | Where-Object { $_.Respondeu })
    $todos = @($Med.Internet)
    $netAvg = 0; $netJit = 0; $netMin = 0
    if ($net.Count) {
        $netAvg = ($net | Measure-Object Media -Average).Average
        $netJit = ($net | Measure-Object Jitter -Maximum).Maximum
        $netMin = ($net | Measure-Object Media -Minimum).Minimum
    }
    $netLoss = if ($todos.Count) { ($todos | Measure-Object Perda -Average).Average } else { 100 }
    $warn = New-Object System.Collections.Generic.List[string]
    $infoRoteador = $false; $ruim = $false

    $lanRuim = $gw.Respondeu -and ($gw.Perda -gt 2 -or $gw.Media -gt 30 -or $gw.Jitter -gt 15)
    if ($lanRuim) { $warn.Add(('A rede local está instável (roteador: {0:0} ms, perda {1:0.#}%, jitter {2:0} ms). Se for Wi-Fi, aproxime-se do roteador ou use cabo.' -f $gw.Media, $gw.Perda, $gw.Jitter)) }
    if (-not $gw.Respondeu) { $infoRoteador = $true }
    if (-not $net.Count) {
        $ruim = $true
        $warn.Add('Nenhum dos servidores da internet respondeu: sem acesso à internet ou ping bloqueado pela rede.')
    } else {
        if ($netLoss -gt 5 -or $netAvg -gt 150) { $ruim = $true }
        if ($netLoss -gt 1) {
            $onde = if ($lanRuim) { 'Provavelmente vem da rede local.' } else { 'Como o roteador está bem, o problema deve estar na linha ou no provedor.' }
            $warn.Add(('Há perda de pacotes até a internet ({0:0.#}%). {1}' -f $netLoss, $onde))
        }
        if ($netAvg -gt 80) {
            $t = 'Latência alta até a internet ({0:0} ms).' -f $netAvg
            if (-not $lanRuim) { $t += ' O roteador responde bem, então o atraso vem do provedor ou da distância até o servidor.' }
            $warn.Add($t)
        }
        if ($netJit -gt 20) { $warn.Add(('O jitter está alto ({0:0} ms): a latência oscila, o que causa engasgos em jogos online.' -f $netJit)) }
    }
    if ($null -ne $Med.SobCargaMs -and $net.Count -and ($Med.SobCargaMs - $netMin) -gt 100) {
        $warn.Add(('A latência sobe para {0:0} ms quando a conexão está cheia (bufferbloat). Ative SQM/QoS no roteador ou limite a velocidade a ~90% do contratado.' -f $Med.SobCargaMs))
    }
    if ($null -ne $Med.DnsMs -and $Med.DnsMs -gt 150) { $warn.Add(('O DNS demorou {0:0} ms. Trocar para 1.1.1.1 ou 8.8.8.8 pode acelerar a abertura de sites.' -f $Med.DnsMs)) }
    if ($null -ne $Med.Download -and $Med.Download -lt 10) { $warn.Add(('Download baixo ({0:0.#} Mbps) para jogos, streaming e atualizações.' -f $Med.Download)) }
    if ($null -eq $Med.Download -and $Med.ErroVelocidade) { $warn.Add('Não foi possível medir a velocidade (speed.cloudflare.com inacessível ou bloqueado).') }

    if ($ruim) { $v = 'critico'; $selo = 'RUIM' } elseif ($warn.Count) { $v = 'aviso'; $selo = 'ATENÇÃO' } else { $v = 'ok'; $selo = 'ESTÁVEL' }
    $textos = @($warn)
    if ($infoRoteador) { $textos += 'O roteador não responde a ping (alguns modelos bloqueiam); isso sozinho não é problema.' }
    if (-not $warn.Count) { $textos = @('Latência baixa, sem perda de pacotes e sem sinais de bufferbloat. Se o jogo ainda engasga, o problema provavelmente não é a conexão.') + @($textos | Where-Object { $_ -like 'O roteador*' }) }

    $m = New-Object System.Collections.Generic.List[object]
    foreach ($p in @($gw) + $todos) { $m.Add((New-VDGMetric "$($p.Nome) ($($p.Endereco))" $p.Texto)) }
    if ($null -ne $Med.DnsMs) { $m.Add((New-VDGMetric 'Resolução de DNS' ('{0:0} ms' -f $Med.DnsMs))) }
    $m.Add((New-VDGMetric 'Download' $(if ($null -ne $Med.Download) { '{0:0.#} Mbps' -f $Med.Download } else { '—' })))
    $m.Add((New-VDGMetric 'Upload' $(if ($null -ne $Med.Upload) { '{0:0.#} Mbps' -f $Med.Upload } else { '—' })))
    if ($null -ne $Med.SobCargaMs) { $m.Add((New-VDGMetric 'Latência sob carga' ('{0:0} ms (durante o download)' -f $Med.SobCargaMs))) }
    if ($Med.Adaptador) { $m.Add((New-VDGMetric 'Adaptador' $Med.Adaptador)) }
    if ($Med.Enderecos) { $m.Add((New-VDGMetric 'IP / Gateway / DNS' $Med.Enderecos)) }
    $meta = "$($Med.Adaptador) · testado às $((Get-Date).ToString('HH:mm:ss'))"
    return New-VDGCard 'Diagnóstico de rede' $meta $v $selo ($textos -join ' ') $m
}

function Set-VDGProgress($P, [string]$Texto, [double]$Pct) {
    if ($P) { $P.Texto = $Texto; $P.Pct = $Pct }
}

function Invoke-VDGPingRound([object[]]$Alvos, [int]$Vezes, [int]$IntervaloMs) {
    $rtts = @{}; $pings = @{}
    foreach ($a in $Alvos) { $rtts[$a.Nome] = New-Object System.Collections.Generic.List[double]; $pings[$a.Nome] = New-Object System.Net.NetworkInformation.Ping }
    try {
        for ($i = 0; $i -lt $Vezes; $i++) {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $tarefas = @{}
            foreach ($a in $Alvos) { $tarefas[$a.Nome] = $pings[$a.Nome].SendPingAsync($a.Endereco, 1500) }
            try { [void][Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($tarefas.Values), 2000) } catch {}
            foreach ($a in $Alvos) {
                $t = $tarefas[$a.Nome]
                if ($t.Status -eq 'RanToCompletion' -and $t.Result.Status -eq 'Success') { $rtts[$a.Nome].Add([Math]::Max(1, [double]$t.Result.RoundtripTime)) }
            }
            $resto = $IntervaloMs - [int]$sw.ElapsedMilliseconds
            if ($resto -gt 0) { Start-Sleep -Milliseconds $resto }
        }
    } finally { foreach ($p in $pings.Values) { $p.Dispose() } }
    $out = @()
    foreach ($a in $Alvos) { $out += Get-VDGPingStat $a.Nome $a.Endereco $rtts[$a.Nome].ToArray() $Vezes }
    return $out
}

function Invoke-VDGNetworkTest($Progresso = $null) {
    Set-VDGProgress $Progresso 'Procurando a conexão ativa…' 0.02
    $nic = $null
    try {
        $nic = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() | Where-Object {
            $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -notin 'Loopback', 'Tunnel' -and
            @($_.GetIPProperties().GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0' }).Count
        } | Sort-Object Speed -Descending | Select-Object -First 1
    } catch {}
    if (-not $nic) {
        return @(New-VDGCard 'Sem conexão' 'Nenhum adaptador conectado com gateway' 'critico' 'SEM REDE' 'O Windows não encontrou uma conexão ativa com acesso ao roteador. Verifique o cabo, o Wi-Fi ou o adaptador.' @())
    }
    $props = $nic.GetIPProperties()
    $gw = @($props.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and $_.Address.ToString() -ne '0.0.0.0' })[0].Address
    $ip = @($props.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.Address.ToString() }) + @('—')
    $dns = @($props.DnsAddresses | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.ToString() }) + @('—')
    $tipo = switch ([string]$nic.NetworkInterfaceType) { 'Wireless80211' { 'Wi-Fi' } { $_ -in 'Ethernet', 'GigabitEthernet', 'FastEthernetT' } { 'Ethernet (cabo)' } default { [string]$nic.NetworkInterfaceType } }
    $link = if ($nic.Speed -gt 0) { '{0:0} Mbps' -f ($nic.Speed / 1e6) } else { '—' }
    $m = @{ Adaptador = "$($nic.Name) · $tipo · link $link"; Enderecos = "$($ip[0]) / $gw / $($dns[0])"; DnsMs = $null; Download = $null; Upload = $null; SobCargaMs = $null; ErroVelocidade = $null }

    Set-VDGProgress $Progresso 'Medindo latência e perda de pacotes (≈ 7 s)…' 0.08
    $alvos = @(
        [pscustomobject]@{ Nome = 'Roteador'; Endereco = $gw.ToString() }
        [pscustomobject]@{ Nome = 'Internet · Cloudflare'; Endereco = '1.1.1.1' }
        [pscustomobject]@{ Nome = 'Internet · Google'; Endereco = '8.8.8.8' }
    )
    $pings = @(Invoke-VDGPingRound $alvos 30 200)
    $m.Roteador = $pings[0]; $m.Internet = @($pings[1], $pings[2])

    Set-VDGProgress $Progresso 'Testando o DNS…' 0.30
    try { $sw = [Diagnostics.Stopwatch]::StartNew(); [void][Net.Dns]::GetHostAddresses('www.cloudflare.com'); $m.DnsMs = $sw.Elapsed.TotalMilliseconds } catch {}

    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
    # .NET Framework limita a 2 conexões por servidor; os 4 fluxos do download ficariam esperando até estourar o tempo.
    try { if ([Net.ServicePointManager]::DefaultConnectionLimit -lt 16) { [Net.ServicePointManager]::DefaultConnectionLimit = 16 } } catch {}
    Add-Type -AssemblyName System.Net.Http
    $http = New-Object System.Net.Http.HttpClient
    $http.Timeout = [TimeSpan]::FromSeconds(30)
    try {
        Set-VDGProgress $Progresso 'Medindo a velocidade de download (≈ 8 s)…' 0.36
        try {
            $r = Measure-VDGDownload $http 8
            $m.Download = $r.Mbps; $m.SobCargaMs = $r.SobCargaMs
        } catch { $m.ErroVelocidade = $_.Exception.Message }
        Set-VDGProgress $Progresso 'Medindo a velocidade de upload (≈ 6 s)…' 0.66
        try { $m.Upload = Measure-VDGUpload $http 6 } catch { if (-not $m.ErroVelocidade) { $m.ErroVelocidade = $_.Exception.Message } }
    } finally { $http.Dispose() }

    Set-VDGProgress $Progresso 'Analisando…' 0.95
    $card = New-VDGNetworkCard $m
    Set-VDGProgress $Progresso 'Concluído' 1
    return @($card)
}

function Measure-VDGDownload($Http, [int]$Segundos) {
    try { if ([Net.ServicePointManager]::DefaultConnectionLimit -lt 16) { [Net.ServicePointManager]::DefaultConnectionLimit = 16 } } catch {}
    $url = 'https://speed.cloudflare.com/__down?bytes=25000000'
    $total = [long]0
    $vagas = @(1..4 | ForEach-Object { @{ Fluxo = $null; Buf = New-Object byte[] 65536; Tarefa = $null } })
    $pingsCarga = New-Object System.Collections.Generic.List[object]
    $rtts = New-Object System.Collections.Generic.List[double]
    $proxPing = [Diagnostics.Stopwatch]::StartNew()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        foreach ($v in $vagas) {
            $v.Fluxo = $Http.GetStreamAsync($url).GetAwaiter().GetResult()
            $v.Tarefa = $v.Fluxo.ReadAsync($v.Buf, 0, $v.Buf.Length)
        }
        while ($sw.Elapsed.TotalSeconds -lt $Segundos) {
            $i = [Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($vagas | ForEach-Object { $_.Tarefa }), 100)
            # ping durante o download (latência sob carga), um a cada 200 ms
            if ($proxPing.ElapsedMilliseconds -ge 200) {
                $proxPing.Restart()
                $pg = New-Object System.Net.NetworkInformation.Ping
                $pingsCarga.Add(@{ P = $pg; T = $pg.SendPingAsync('1.1.1.1', 1500) })
            }
            if ($i -lt 0) { continue }
            $v = $vagas[$i]
            if ($v.Tarefa.Status -eq 'RanToCompletion' -and $v.Tarefa.Result -gt 0) {
                $total += $v.Tarefa.Result
                $v.Tarefa = $v.Fluxo.ReadAsync($v.Buf, 0, $v.Buf.Length)
            } else {
                try { $v.Fluxo.Dispose() } catch {}
                $v.Fluxo = $Http.GetStreamAsync($url).GetAwaiter().GetResult()
                $v.Tarefa = $v.Fluxo.ReadAsync($v.Buf, 0, $v.Buf.Length)
            }
        }
        $secs = $sw.Elapsed.TotalSeconds
    } finally {
        foreach ($v in $vagas) { if ($v.Fluxo) { try { $v.Fluxo.Dispose() } catch {} } }
        foreach ($pc in $pingsCarga) {
            try { [void]$pc.T.Wait(1600) } catch {}
            if ($pc.T.Status -eq 'RanToCompletion' -and $pc.T.Result.Status -eq 'Success') { $rtts.Add([Math]::Max(1, [double]$pc.T.Result.RoundtripTime)) }
            $pc.P.Dispose()
        }
    }
    $mbps = $null; if ($total -gt 0 -and $secs -gt 0) { $mbps = $total * 8 / 1e6 / $secs }
    $carga = $null; if ($rtts.Count -ge 5) { $carga = ($rtts | Measure-Object -Average).Average }
    return [pscustomobject]@{ Mbps = $mbps; SobCargaMs = $carga }
}

function Measure-VDGUpload($Http, [int]$Segundos) {
    $url = 'https://speed.cloudflare.com/__up'
    $dados = New-Object byte[] 1000000
    (New-Object Random 1).NextBytes($dados)
    $total = [long]0
    $cts = New-Object Threading.CancellationTokenSource
    $novo = { $Http.PostAsync($url, (New-Object System.Net.Http.ByteArrayContent(, $dados)), $cts.Token) }
    $tarefas = @(1..3 | ForEach-Object { & $novo })
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        while ($sw.Elapsed.TotalSeconds -lt $Segundos) {
            $i = [Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]$tarefas, 200)
            if ($i -lt 0) { continue }
            $t = $tarefas[$i]
            if ($t.Status -eq 'RanToCompletion') {
                if ($t.Result.IsSuccessStatusCode) { $total += $dados.Length }
                $t.Result.Dispose()
            } elseif ($t.IsFaulted -and -not $total) {
                throw $t.Exception.GetBaseException()
            }
            $tarefas[$i] = & $novo
        }
        $secs = $sw.Elapsed.TotalSeconds
    } finally { $cts.Cancel() }
    if ($total -gt 0 -and $secs -gt 0) { return $total * 8 / 1e6 / $secs }
    return $null
}

Export-ModuleMember -Function New-VDGCard, New-VDGMetric, ConvertTo-VDGNumber, Format-VDGTamanho, ConvertTo-VDGTexto,
    Get-VDGHardwareEvents, New-VDGHardwareCard, Invoke-VDGHardwareCheck,
    New-VDGDiskCard, Get-VDGDiskRaw, Invoke-VDGDiskCheck,
    Get-VDGPingStat, New-VDGNetworkCard, Invoke-VDGNetworkTest, Measure-VDGDownload, Measure-VDGUpload
