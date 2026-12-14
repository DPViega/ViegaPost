# Testes do módulo Diagnostico: só a parte que decide os vereditos (dados de mentira).
# Nada é lido do sistema e nada vai para a internet.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('pt-BR')
Import-Module (Join-Path $PSScriptRoot '..\Diagnostico\Diagnostico.psm1') -Force

$script:ok = 0
function Check([string]$nome, [bool]$cond) {
    if (-not $cond) { throw "FALHOU: $nome" }
    $script:ok++
}
function Metrica($card, [string]$chave) {
    foreach ($m in $card.Metricas) { if ($m.Nome -eq $chave) { return $m.Valor } }
    return $null
}
function Disco([hashtable]$h) {
    $base = @{ Indice = 0; Modelo = 'Disco X'; Serial = ''; Firmware = ''; Barramento = 'NVMe'; Midia = 'SSD'; Tamanho = 1000204886016
        Saude = 0; FalhaPrevista = $null; Temp = $null; TempMax = $null; Desgaste = $null; HorasLigado = $null
        ErrosLeitura = $null; ErrosEscrita = $null; LeituraNaoCorrigida = $null; EscritaNaoCorrigida = $null; Ciclos = $null; Letras = 'C:' }
    foreach ($k in $h.Keys) { $base[$k] = $h[$k] }
    return New-VDGDiskCard $base
}

# --- números vindos do WMI ---
Check 'número normal' ((ConvertTo-VDGNumber 42) -eq 42)
Check 'nulo continua nulo' ($null -eq (ConvertTo-VDGNumber $null))
Check 'negativo = sem suporte' ($null -eq (ConvertTo-VDGNumber -1))
Check 'valor gigante = sem suporte' ($null -eq (ConvertTo-VDGNumber ([uint64]::MaxValue)))
Check 'texto não numérico' ($null -eq (ConvertTo-VDGNumber 'abc'))
Check 'tamanho em GB/TB' ((Format-VDGTamanho 1000204886016) -eq '1 TB' -and (Format-VDGTamanho 512110190592) -eq '512,1 GB' -and (Format-VDGTamanho 0) -eq '')

# --- discos ---
$c = Disco @{ Temp = 41; Desgaste = 3; HorasLigado = 2400 }
Check 'SSD saudável' ($c.Veredito -eq 'ok' -and $c.Selo -eq 'SAUDÁVEL')
Check 'desgaste e vida útil' ((Metrica $c 'Desgaste') -eq '3%' -and (Metrica $c 'Vida útil restante') -eq '97%')
Check 'horas em dias' ((Metrica $c 'Horas ligado') -eq '2.400 h (100 dias)')
Check 'meta com tipo, barramento, tamanho e letra' ($c.Meta -eq 'SSD · NVMe · 1 TB · Unidades: C:')
Check 'falha prevista é crítico' ((Disco @{ FalhaPrevista = $true }).Veredito -eq 'critico')
Check 'Windows diz não saudável' ((Disco @{ Saude = 2 }).Veredito -eq 'critico')
Check 'Windows diz atenção' ((Disco @{ Saude = 1 }).Veredito -eq 'aviso')
Check 'desgaste 85% avisa' ((Disco @{ Desgaste = 85 }).Veredito -eq 'aviso')
Check 'desgaste 96% é crítico' ((Disco @{ Desgaste = 96 }).Veredito -eq 'critico')
Check 'NVMe a 72 °C avisa' ((Disco @{ Temp = 72 }).Veredito -eq 'aviso')
Check 'NVMe a 60 °C está ok' ((Disco @{ Temp = 60 }).Veredito -eq 'ok')
Check 'HD a 60 °C avisa' ((Disco @{ Midia = 'HDD'; Barramento = 'SATA'; Temp = 60 }).Veredito -eq 'aviso')
Check 'HD a 66 °C é crítico' ((Disco @{ Midia = 'HDD'; Barramento = 'SATA'; Temp = 66 }).Veredito -eq 'critico')
Check 'temperatura zero é ignorada' ($null -eq (Metrica (Disco @{ Temp = 0 }) 'Temperatura'))
Check 'erro não corrigido avisa' ((Disco @{ LeituraNaoCorrigida = 3 }).Veredito -eq 'aviso')
$u = Disco @{ Barramento = 'USB'; Midia = ''; Saude = 5 }
Check 'pendrive sem dados' ($u.Veredito -eq 'semdados' -and $u.Selo -eq 'SEM DADOS' -and $u.Motivos -like '*não informa*')
Check 'crítico vem antes do aviso no texto' ((Disco @{ FalhaPrevista = $true; Temp = 72 }).Motivos -like 'O próprio disco*')

# --- estatística de ping ---
$p = Get-VDGPingStat 'Roteador' '192.168.0.1' @(10, 13, 10, 13) 5
Check 'ping média/mín/máx' ($p.Media -eq 11.5 -and $p.Min -eq 10 -and $p.Max -eq 13)
Check 'jitter = média das diferenças' ($p.Jitter -eq 3)
Check 'perda 1 de 5' ($p.Perda -eq 20 -and $p.Respondeu)
$p0 = Get-VDGPingStat 'X' '1.1.1.1' @() 30
Check 'sem resposta' (-not $p0.Respondeu -and $p0.Perda -eq 100 -and $p0.Texto -eq 'não responde')

# --- rede ---
function Rede([hashtable]$h) {
    $m = @{
        Roteador = Get-VDGPingStat 'Roteador' '192.168.0.1' @(2, 2, 3, 2) 4
        Internet = @((Get-VDGPingStat 'Internet · Cloudflare' '1.1.1.1' @(12, 13, 12, 12) 4), (Get-VDGPingStat 'Internet · Google' '8.8.8.8' @(15, 15, 16, 15) 4))
        DnsMs = 20; Download = 300; Upload = 100; SobCargaMs = 30; ErroVelocidade = $null
        Adaptador = 'Ethernet · Cabo · link 1000 Mbps'; Enderecos = '192.168.0.10 / 192.168.0.1 / 192.168.0.1'
    }
    foreach ($k in $h.Keys) { $m[$k] = $h[$k] }
    return New-VDGNetworkCard $m
}
$r = Rede @{}
Check 'rede boa = estável' ($r.Veredito -eq 'ok' -and $r.Selo -eq 'ESTÁVEL')
Check 'mostra download' ((Metrica $r 'Download') -eq '300 Mbps')
$r = Rede @{ Internet = @((Get-VDGPingStat 'a' '1.1.1.1' @() 4), (Get-VDGPingStat 'b' '8.8.8.8' @() 4)) }
Check 'sem internet = ruim' ($r.Veredito -eq 'critico' -and $r.Selo -eq 'RUIM')
$r = Rede @{ Roteador = (Get-VDGPingStat 'Roteador' '192.168.0.1' @(5, 60, 4, 70) 5) }
Check 'rede local instável avisa' ($r.Veredito -eq 'aviso' -and $r.Motivos -like '*rede local*')
$r = Rede @{ SobCargaMs = 200 }
Check 'bufferbloat avisa' ($r.Veredito -eq 'aviso' -and $r.Motivos -like '*bufferbloat*')
$r = Rede @{ Roteador = (Get-VDGPingStat 'Roteador' '192.168.0.1' @() 4) }
Check 'roteador que bloqueia ping não piora o veredito' ($r.Veredito -eq 'ok')
$r = Rede @{ Download = $null; ErroVelocidade = 'bloqueado' }
Check 'velocidade não medida avisa' ($r.Veredito -eq 'aviso' -and (Metrica $r 'Download') -eq '—')
$r = Rede @{ Internet = @((Get-VDGPingStat 'a' '1.1.1.1' @(200, 210, 205) 3), (Get-VDGPingStat 'b' '8.8.8.8' @(220, 230, 225) 3)) }
Check 'latência acima de 150 ms = ruim' ($r.Veredito -eq 'critico')

# --- erros de hardware ---
$agora = Get-Date
function Ev([string]$fonte, [int]$id, [int]$horas = 1) { [pscustomobject]@{ Fonte = $fonte; Id = $id; Quando = $agora.AddHours(-$horas); Texto = "evento $id" } }
$h = New-VDGHardwareCard @() 7
Check 'sem eventos = ok' ($h.Veredito -eq 'ok' -and $h.Selo -eq 'NENHUM ERRO')
$h = New-VDGHardwareCard @((Ev 'Microsoft-Windows-WHEA-Logger' 19), (Ev 'Microsoft-Windows-WHEA-Logger' 19 5)) 7
Check 'WHEA corrigido avisa' ($h.Veredito -eq 'aviso' -and (Metrica $h 'Processador: erro corrigido (WHEA 19)') -eq '2')
$h = New-VDGHardwareCard @((Ev 'Microsoft-Windows-WHEA-Logger' 18)) 7
Check 'WHEA fatal é crítico' ($h.Veredito -eq 'critico')
$h = New-VDGHardwareCard @((Ev 'nvlddmkm' 153), (Ev 'Display' 4101)) 7
Check 'driver de vídeo reiniciou avisa' ($h.Veredito -eq 'aviso' -and $h.Motivos -like '*driver de vídeo*')
$h = New-VDGHardwareCard @((Ev 'Microsoft-Windows-WHEA-Logger' 17)) 7
Check 'PCIe corrigido sozinho só informa' ($h.Veredito -eq 'aviso' -and $h.Motivos -like '*PCI Express*')
$h = New-VDGHardwareCard @((Ev 'Microsoft-Windows-WHEA-Logger' 47 3), (Ev 'nvlddmkm' 13 30)) 7
Check 'último evento é o mais recente' ((Metrica $h 'Último') -like '*WHEA-Logger 47*')
$h = New-VDGHardwareCard $null 7 'Acesso negado'
Check 'erro de leitura = sem dados' ($h.Veredito -eq 'semdados' -and $h.Motivos -like '*Acesso negado*')

# --- texto do relatório (copiar) ---
$t = ConvertTo-VDGTexto 'Saúde dos discos' @((Disco @{ Temp = 41 }))
Check 'relatório em texto' ($t -like '*Saúde dos discos*' -and $t.Contains('[SAUDÁVEL] Disco X') -and $t -like '*Temperatura: 41 °C*')

# --- o módulo não pode mudar nada: nenhum comando de escrita ---
$fonte = Get-Content (Join-Path $PSScriptRoot '..\Diagnostico\Diagnostico.psm1') -Raw
Check 'só lê o sistema' ($fonte -notmatch '(?i)\b(Set-ItemProperty|New-ItemProperty|Remove-Item|Set-Service|Stop-Service|Clear-EventLog|Set-Content|Out-File|Optimize-Volume|Repair-Volume)\b')
Check 'aviso de licença do ResetExplode no código' ($fonte -like '*Copyright (c) 2026 Gustavo (GustavoReset)*')

"Diagnóstico: $script:ok verificações passaram; nada foi lido do sistema nem enviado à internet."
