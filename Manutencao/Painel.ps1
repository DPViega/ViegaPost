# ---------------------------------------------------------------------------
# Aba MANUTENÇÃO (dot-sourced pelo ViegaPost.ps1). Usa os componentes visuais do app.
# ---------------------------------------------------------------------------
Import-Module (Join-Path $Base 'Manutencao\Manutencao.psm1') -Force
$NomeManut = 'Manutenção'
$script:VMN = @{ Busy = $false; PS = $null; Handle = $null; Op = ''; Checks = @{} }

function VMNTexto([string]$t, [double]$tam = 12.5, $cor = $null) { $x = NovoTexto $t $tam $(if ($cor) { $cor } else { Cor '#C9CDD3' }); $x.TextWrapping = 'Wrap'; $x.LineHeight = 18; return $x }
function VMNRotulo([string]$t) { $x = NovoTexto $t 10.5 (Pincel 'Slate'); $x.FontFamily = $FonteMono; return $x }
function VMNBotao([string]$t, [string]$estilo = 'BtnFantasma') {
    $b = New-Object System.Windows.Controls.Button; $b.Style = $janela.FindResource($estilo); $b.Content = $t
    $b.Height = 38; $b.Margin = Esp 0 12 10 0; if ($estilo -eq 'BtnPrimario') { $b.Padding = Esp 22 0 22 0 }
    [void]$BotoesAcao.Add($b); return $b
}
function VMNLinha { $p = New-Object System.Windows.Controls.WrapPanel; return $p }
function VMNTamanho([int64]$b) { if ($b -ge 1GB) { '{0:N1} GB' -f ($b / 1GB) } elseif ($b -ge 1MB) { '{0:N0} MB' -f ($b / 1MB) } elseif ($b -gt 0) { '{0:N0} KB' -f ($b / 1KB) } else { '0' } }
function VMNData([string]$iso) { if (-not $iso) { return 'nunca' }; try { return ([datetime]::Parse($iso, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)).ToString('dd/MM HH:mm') } catch { return $iso } }

function VMNStart([string]$op, [scriptblock]$code, [object[]]$args2) {
    $v = $script:VMN
    if ($v.Busy -or $script:Rodando) { return }
    $v.PS = [powershell]::Create()
    [void]$v.PS.AddScript($code)
    foreach ($a in $args2) { [void]$v.PS.AddArgument($a) }
    $v.Op = $op; $v.Busy = $true; $v.Handle = $v.PS.BeginInvoke()
    foreach ($b in $v.Botoes) { $b.IsEnabled = $false }
    $v.Status.Text = 'Trabalhando… você pode continuar usando o app.'
    $v.Timer.Start()
}
function VMNDone {
    $v = $script:VMN
    if (-not $v.Handle -or -not $v.Handle.IsCompleted) { return }
    $v.Timer.Stop()
    try {
        $out = @($v.PS.EndInvoke($v.Handle))
        if ($v.PS.HadErrors) { throw $v.PS.Streams.Error[-1].Exception }
        switch ($v.Op) {
            'analisar' { VMNShowAnalysis $out }
            'limpar' { VMNShowCleanup $out }
            'checar' { VMNShowCheck $out[-1] }
            'shader' { $r = $out[-1]; $v.Status.Text = "Cache de shaders: $(VMNTamanho $r.Bytes) apagados ($($r.Arquivos) arquivos, $($r.Pulados) em uso). Os jogos vão recompilar nas próximas partidas."; AdicionarLinha ('    Manutenção: ' + $v.Status.Text) }
        }
    } catch {
        $ex = $_.Exception; while ($ex.InnerException) { $ex = $ex.InnerException }
        $v.Status.Text = 'Não concluído: ' + $ex.Message
    } finally {
        try { $v.PS.Dispose() } catch { }
        $v.PS = $null; $v.Handle = $null; $v.Busy = $false
        foreach ($b in $v.Botoes) { $b.IsEnabled = $true }
        VMNRefreshStatus
    }
}

function VMNRefreshStatus {
    $v = $script:VMN
    $t = Get-VMNTasks
    $on = [bool]$t.Limpeza -and [bool]$t.Rapida -and [bool]$t.Checagem
    $cfg = Get-VMNConfig
    if ($cfg -and $v.ChkRam) { $v.ChkRam.IsChecked = [bool](Get-VMNProp $cfg 'ramCache' $false) }
    $v.AutoTitulo.Text = if ($on) { 'LIGADA' } else { 'DESLIGADA' }
    $v.AutoTitulo.Foreground = if ($on) { Pincel 'Success' } else { Pincel 'Slate' }
    $v.BtnAuto.Content = if ($on) { 'Desligar automático' } else { 'Ligar automático' }
    $s = Get-VMNState
    $total = Get-VMNSum @($s.historico) 'bytes'
    $ult = @(@($s.historico) | Where-Object { $_ })
    $q = Get-VMNProp $s 'rapida'
    $v.AutoInfo.Text = "Rápida (30 min): última em $(VMNData ([string](Get-VMNProp $q 'ultima' ''))); $(VMNTamanho ([int64](Get-VMNProp $q 'bytes' 0))) de temporários; RAM liberada $([int](Get-VMNProp $q 'purgas' 0)) vez(es).`nCompleta (7 dias): última tentativa $(VMNData ([string]$s.ultimaTentativa)) — $(if ($s.ultimoMotivo) { $s.ultimoMotivo } else { 'ainda não rodou' }). Última limpeza: $(if ($ult.Count) { VMNData ([string]$ult[-1].data) } else { 'nunca' }). Total liberado: $(VMNTamanho $total)."
    $ss = Get-VMNStorageSense
    $v.SensorInfo.Text = if ($ss.Gerenciado) { 'Controlado por política da empresa/escola; o app não altera.' }
        elseif ($ss.Configurado) { 'Configurado pelo ViegaPost: roda todo dia, apaga temporários que os apps não usam e itens da Lixeira com mais de 30 dias. Downloads: nunca.' }
        elseif ($ss.Ligado) { "Ligado com outra configuração (frequência: $(if ($null -eq $ss.Frequencia) { 'padrão' } elseif ($ss.Frequencia -eq 0) { 'só com disco cheio' } else { "a cada $($ss.Frequencia) dia(s)" }); Downloads: $(if ($ss.Downloads) { 'APAGA arquivos antigos' } else { 'nunca' }))." }
        else { 'Desligado. O Windows não limpa temporários nem a Lixeira sozinho.' }
    $v.BtnSensor.IsEnabled = -not $ss.Gerenciado
    $v.BtnSensorVoltar.Visibility = if (Test-Path -LiteralPath (Join-Path (Get-VMNUserHome) 'sensor-original.json')) { 'Visible' } else { 'Collapsed' }
    $v.Disco.Text = "Disco $($env:SystemDrive) com $(Get-VMNFreePercent)% livre ($(VMNTamanho (Get-VMNFreeBytes)))."
}

function VMNShowAnalysis($rows) {
    $v = $script:VMN; $v.Lista.Children.Clear(); $v.Checks = @{}
    $total = [int64]0
    foreach ($r in $rows) {
        $cb = New-Object System.Windows.Controls.CheckBox; $cb.Foreground = Pincel 'OffWhite'; $cb.Margin = Esp 0 8 0 0; $cb.IsChecked = $false; $cb.Tag = $r.id
        $sp = New-Object System.Windows.Controls.StackPanel
        $tam = if ($r.Estado -ne 'ok') { $r.Nota } elseif ($r.id -eq 'winsxs') { 'tamanho medido depois' } else { "$(VMNTamanho $r.Bytes) em $($r.Arquivos) arquivo(s)" }
        $n = NovoTexto "$($r.nome) — $tam" 13 (Pincel 'OffWhite'); $n.TextWrapping = 'Wrap'; $n.FontWeight = 'SemiBold'
        [void]$sp.Children.Add($n)
        $item = @(Get-VMNItems $Base | Where-Object id -eq $r.id)[0]
        [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Slate') 'O que é: ' $item.desc))
        [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Slate') 'Evite se: ' $item.evitar))
        $cb.Content = $sp
        $cb.IsEnabled = ($r.Estado -eq 'ok') -and ($r.Bytes -gt 0 -or $r.id -eq 'winsxs' -or $r.id -eq 'do_cache')
        $v.Checks[$r.id] = $cb; [void]$v.Lista.Children.Add($cb)
        $total += $r.Bytes
    }
    $v.BtnLimpar.Visibility = 'Visible'
    $v.Status.Text = "Análise concluída: até $(VMNTamanho $total) podem ser liberados (sem contar WinSxS). Nada foi apagado. Marque o que quer limpar."
}
function VMNShowCleanup($rows) {
    $v = $script:VMN
    $soma = Get-VMNSum $rows 'Bytes'
    $txt = ($rows | ForEach-Object { "$($_.nome): $(VMNTamanho $_.Bytes)$(if ($_.Estado -ne 'ok') { ' (' + $_.Nota + ')' })" }) -join "`n"
    $v.Lista.Children.Clear(); $v.BtnLimpar.Visibility = 'Collapsed'
    [void]$v.Lista.Children.Add((VMNTexto ("Liberado agora: $(VMNTamanho $soma), medido no disco.`n" + $txt + "`nIsso é espaço em disco; não muda FPS.") 12.5 (Pincel 'Success')))
    $v.Status.Text = 'Limpeza concluída.'
    AdicionarLinha ("    Manutenção: $(VMNTamanho $soma) liberados.")
}
function VMNShowCheck($r) {
    $v = $script:VMN; $v.Achados.Children.Clear()
    $v.Deriva = @()
    if (-not $r -or -not @($r.Achados).Count) { [void]$v.Achados.Children.Add((LinhaAviso 0xE73E (Pincel 'Success') 'Tudo certo: ' 'nenhuma regressão encontrada (monitor, disco, inicialização, plano, travamentos, ajustes).')) }
    foreach ($a in @($r.Achados)) {
        $cor = if ($a.nivel -eq 'aviso') { Pincel 'Warning' } else { Pincel 'Cyan' }
        [void]$v.Achados.Children.Add((LinhaAviso $(if ($a.nivel -eq 'aviso') { 0xE7BA } else { 0xE946 }) $cor ($a.titulo + ': ') $a.texto))
        if ($a.id -eq 'ajustes') { $v.Deriva = @(($a.chave -replace '^ajustes\|', '') -split ',' | Where-Object { $_ }) }
    }
    $v.BtnReaplicar.Visibility = if ($v.Deriva.Count) { 'Visible' } else { 'Collapsed' }
    $v.Status.Text = 'Checagem feita (somente leitura). Nada foi alterado.'
}

function New-VMNPanel {
    $runnerAtualizado = $false
    try { $runnerAtualizado = Update-VMNRunner $Base } catch { }
    $v = $script:VMN
    $v.Botoes = New-Object System.Collections.ArrayList
    $p = New-Object System.Windows.Controls.StackPanel
    [void]$p.Children.Add((NovoBanner 'Limpeza libera espaço em disco; não aumenta FPS. Por isso aqui só entra o que é seguro, com arquivos antigos e fora de uso. Prefetch, "limpar RAM", cache de navegador e logs de eventos ficam de fora de propósito: pioram ou apagam diagnóstico. A checagem diária é o que mais ajuda: ela pega o que o Windows desfaz com o tempo.'))

    # --- automático
    [void]$p.Children.Add((CabecalhoGrupo 'Automático'))
    $b = NovoBloco; $s = New-Object System.Windows.Controls.StackPanel
    $g = NovaGrade @('*', 'Auto'); $l = VMNRotulo 'MANUTENÇÃO AUTOMÁTICA'; $v.AutoTitulo = NaColuna (NovoTexto '' 12 (Pincel 'Slate')) 1; $v.AutoTitulo.FontFamily = $FonteMono
    [void]$g.Children.Add($l); [void]$g.Children.Add($v.AutoTitulo); [void]$s.Children.Add($g)
    [void]$s.Children.Add((LinhaAviso 0xE916 (Pincel 'Cyan') 'A cada 30 min: ' 'temporários com mais de 1 dia (Windows e usuários) e, se você marcar abaixo, cache de RAM. Não roda com jogo aberto, na bateria ou com a CPU ocupada.'))
    [void]$s.Children.Add((LinhaAviso 0xE787 (Pincel 'Cyan') 'A cada 7 dias: ' 'limpeza completa (Windows Update antigo, Otimização de Entrega, WinSxS, despejos e relatórios de erro). Só começa com o PC ocioso há 10 min e para se você voltar. Disco abaixo de 15% livre: prazo cai para 1 dia.'))
    [void]$s.Children.Add((LinhaAviso 0xE9D9 (Pincel 'Cyan') 'Todo dia: ' 'checagem de saúde somente leitura; o Windows avisa só quando algo mudou.'))
    $v.ChkRam = New-Object System.Windows.Controls.CheckBox; $v.ChkRam.Foreground = Pincel 'OffWhite'; $v.ChkRam.Margin = Esp 0 12 0 0; $v.ChkRam.IsChecked = $false
    $ramTxt = New-Object System.Windows.Controls.StackPanel
    [void]$ramTxt.Children.Add((NovoTexto 'Liberar cache de RAM (lista de espera) a cada 30 min' 13 (Pincel 'OffWhite')))
    [void]$ramTxt.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Sem ganho medido: ' 'só age quando a memória livre está abaixo de 1 GB e o cache passa de 1 GB (regra do ISLC). Com memória sobrando, esvaziar o cache deixa o PC mais lento, porque o Windows relê tudo do disco.'))
    $v.ChkRam.Content = $ramTxt; [void]$s.Children.Add($v.ChkRam)
    $v.AutoInfo = VMNTexto '' 12 (Pincel 'Slate'); $v.AutoInfo.Margin = Esp 0 8 0 0; [void]$s.Children.Add($v.AutoInfo)
    $v.Disco = VMNTexto '' 12 (Pincel 'Slate'); [void]$s.Children.Add($v.Disco)
    $row = VMNLinha
    $v.BtnAuto = VMNBotao 'Ligar automático' 'BtnPrimario'; [void]$row.Children.Add($v.BtnAuto); [void]$v.Botoes.Add($v.BtnAuto)
    $bh = VMNBotao 'Ver histórico'; [void]$row.Children.Add($bh)
    [void]$s.Children.Add($row); $b.Child = $s; [void]$p.Children.Add($b)

    # --- sensor
    [void]$p.Children.Add((CabecalhoGrupo 'Temporários do seu usuário e Lixeira'))
    $b = NovoBloco; $s = New-Object System.Windows.Controls.StackPanel
    [void]$s.Children.Add((VMNRotulo 'SENSOR DE ARMAZENAMENTO DO WINDOWS'))
    [void]$s.Children.Add((VMNTexto 'Feito e mantido pela Microsoft: menos código nosso apagando arquivos. Configuração do ViegaPost: todo dia, temporários que os apps não estão usando, Lixeira com mais de 30 dias e Downloads nunca. Os valores atuais ficam guardados para voltar.'))
    $v.SensorInfo = VMNTexto '' 12 (Pincel 'Slate'); $v.SensorInfo.Margin = Esp 0 8 0 0; [void]$s.Children.Add($v.SensorInfo)
    $row = VMNLinha
    $v.BtnSensor = VMNBotao 'Configurar Sensor'; [void]$row.Children.Add($v.BtnSensor); [void]$v.Botoes.Add($v.BtnSensor)
    $v.BtnSensorVoltar = VMNBotao 'Voltar como estava'; [void]$row.Children.Add($v.BtnSensorVoltar); [void]$v.Botoes.Add($v.BtnSensorVoltar)
    [void]$s.Children.Add($row); $b.Child = $s; [void]$p.Children.Add($b)

    # --- limpar agora
    [void]$p.Children.Add((CabecalhoGrupo 'Limpar agora'))
    $b = NovoBloco; $s = New-Object System.Windows.Controls.StackPanel
    [void]$s.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Sem volta: ' 'arquivos apagados não voltam. Por isso a análise vem antes e tudo começa desmarcado.'))
    $v.Lista = New-Object System.Windows.Controls.StackPanel; [void]$s.Children.Add($v.Lista)
    $row = VMNLinha
    $ba = VMNBotao 'Analisar (não apaga nada)'; [void]$row.Children.Add($ba); [void]$v.Botoes.Add($ba)
    $v.BtnLimpar = VMNBotao 'Limpar marcados'; $v.BtnLimpar.Visibility = 'Collapsed'; [void]$row.Children.Add($v.BtnLimpar); [void]$v.Botoes.Add($v.BtnLimpar)
    [void]$s.Children.Add($row); $b.Child = $s; [void]$p.Children.Add($b)

    # --- checagem
    [void]$p.Children.Add((CabecalhoGrupo 'Checagem de saúde (somente leitura)'))
    $b = NovoBloco; $s = New-Object System.Windows.Controls.StackPanel
    [void]$s.Children.Add((VMNTexto 'Procura: disco quase cheio, monitor abaixo da frequência máxima, programas novos na inicialização, troca de plano de energia, travamentos, atualização esperando reinício, TRIM desligado, saúde do disco e ajustes do ViegaPost que o Windows desfez.'))
    $v.Achados = New-Object System.Windows.Controls.StackPanel; $v.Achados.Margin = Esp 0 6 0 0; [void]$s.Children.Add($v.Achados)
    $row = VMNLinha
    $bc = VMNBotao 'Checar agora'; [void]$row.Children.Add($bc); [void]$v.Botoes.Add($bc)
    $v.BtnReaplicar = VMNBotao 'Reaplicar ajustes desfeitos'; $v.BtnReaplicar.Visibility = 'Collapsed'; [void]$row.Children.Add($v.BtnReaplicar); [void]$v.Botoes.Add($v.BtnReaplicar)
    [void]$s.Children.Add($row); $b.Child = $s; [void]$p.Children.Add($b)

    # --- sob demanda
    [void]$p.Children.Add((CabecalhoGrupo 'Resolver problema (só quando acontecer)'))
    $b = NovoBloco; $s = New-Object System.Windows.Controls.StackPanel
    [void]$s.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Cache de shaders: ' 'só se os engasgos começaram depois de atualizar o driver ou o jogo. Limpar obriga a recompilar: as primeiras partidas engasgam MAIS. Não é rotina.'))
    [void]$s.Children.Add((LinhaAviso 0xE946 (Pincel 'Slate') 'DNS: ' 'só quando um site ou servidor não abre. Não muda o ping.'))
    $row = VMNLinha
    $bs = VMNBotao 'Limpar cache de shaders'; [void]$row.Children.Add($bs); [void]$v.Botoes.Add($bs)
    $bd = VMNBotao 'Limpar cache de DNS'; [void]$row.Children.Add($bd); [void]$v.Botoes.Add($bd)
    [void]$s.Children.Add($row); $b.Child = $s; [void]$p.Children.Add($b)

    $v.Status = VMNTexto 'Nada foi alterado.' 12 (Pincel 'Slate'); $v.Status.Margin = Esp 10 10 10 20
    [void]$p.Children.Add($v.Status)

    # --- eventos
    $v.Timer = New-Object System.Windows.Threading.DispatcherTimer; $v.Timer.Interval = [TimeSpan]::FromMilliseconds(300)
    $v.Timer.Add_Tick({ VMNDone })
    $mod = Join-Path $Base 'Manutencao\Manutencao.psm1'
    $ba.Add_Click({
        $m = Join-Path $Base 'Manutencao\Manutencao.psm1'
        VMNStart 'analisar' { param($m, $app) Import-Module $m -Force; foreach ($i in Get-VMNItems $app) { try { Invoke-VMNItem $i $app -WhatIf } catch { [pscustomobject]@{ id = $i.id; nome = $i.nome; Arquivos = 0; Bytes = 0; Pulados = 0; Estado = 'erro'; Nota = $_.Exception.Message; MedidoPorDisco = $false } } } } @($m, $Base)
    })
    $v.BtnLimpar.Add_Click({
        $v = $script:VMN
        $ids = @($v.Checks.Keys | Where-Object { $v.Checks[$_].IsChecked })
        if (-not $ids.Count) { $v.Status.Text = 'Marque pelo menos um item.'; return }
        $nomes = (@(Get-VMNItems $Base | Where-Object { $ids -contains $_.id }) | ForEach-Object { '- ' + $_.nome }) -join "`n"
        if ((MostrarDialogo 'Limpar agora?' ("Vou apagar, sem volta, somente arquivos antigos e fora de uso de:`n`n$nomes`n`nWinSxS pode levar vários minutos.") @('Cancelar', 'Limpar') 'aviso') -ne 'Limpar') { return }
        $m = Join-Path $Base 'Manutencao\Manutencao.psm1'
        VMNStart 'limpar' {
            param($m, $app, $ids)
            Import-Module $m -Force
            foreach ($i in @(Get-VMNItems $app | Where-Object { $ids -contains $_.id })) {
                $antes = Get-VMNFreeBytes
                try { $r = Invoke-VMNItem $i $app -Manual; if ($r.MedidoPorDisco) { $r.Bytes = [math]::Max([int64]0, (Get-VMNFreeBytes) - $antes) }; $r }
                catch { [pscustomobject]@{ id = $i.id; nome = $i.nome; Arquivos = 0; Bytes = [int64]0; Pulados = 0; Estado = 'erro'; Nota = $_.Exception.Message; MedidoPorDisco = $false } }
            }
        } @($m, $Base, $ids)
    })
    $bc.Add_Click({
        $m = Join-Path $Base 'Manutencao\Manutencao.psm1'
        VMNStart 'checar' { param($m, $cat) Import-Module $m -Force; Invoke-VMNDailyCheck $cat -Force -NoToast } @($m, $CaminhoCatalogo)
    })
    $bs.Add_Click({
        if ((MostrarDialogo 'Limpar cache de shaders?' 'Use só se os engasgos começaram depois de atualizar driver ou jogo. Feche os jogos antes. Nas próximas partidas cada jogo vai recompilar e engasgar mais até terminar.' @('Cancelar', 'Limpar') 'aviso') -ne 'Limpar') { return }
        $m = Join-Path $Base 'Manutencao\Manutencao.psm1'
        VMNStart 'shader' { param($m) Import-Module $m -Force; Clear-VMNShaderCache } @($m)
    })
    $bd.Add_Click({ try { & ipconfig.exe /flushdns | Out-Null; $script:VMN.Status.Text = 'Cache de DNS limpo.' } catch { $script:VMN.Status.Text = 'Não foi possível limpar o DNS.' } })
    $bh.Add_Click({ Start-Process explorer.exe -ArgumentList ('"' + (Get-VMNHome) + '"') })
    $v.BtnAuto.Add_Click({
        $v = $script:VMN
        try {
            $t = Get-VMNTasks
            if ($t.Limpeza -or $t.Rapida -or $t.Checagem) {
                [void](Unregister-VMNTasks); $v.Status.Text = 'Manutenção automática desligada. As tarefas foram removidas do Agendador.'
            } else {
                $ram = [bool]$v.ChkRam.IsChecked
                $msg = "Vou criar três tarefas no Agendador do Windows (pasta ViegaPost):`n`n- Rápida: a cada 30 min, temporários com mais de 1 dia$(if ($ram) { ' e cache de RAM quando a memória livre estiver baixa' }). Sai na hora se houver jogo aberto.`n- Completa: cada item a cada 7 dias; só começa com o PC ocioso há 10 min e na tomada.`n- Checagem: 1 vez por dia, sem janela; notifica só o que mudou.`n`nO executor é copiado para %ProgramData%\ViegaPost\manutencao\bin (só administradores alteram). Desligar remove tudo."
                if ((MostrarDialogo 'Ligar manutenção automática?' $msg @('Cancelar', 'Ligar')) -ne 'Ligar') { return }
                [void](Register-VMNTasks $Base $ram); $v.Status.Text = 'Manutenção automática ligada.'
            }
        } catch { $v.Status.Text = 'Não concluído: ' + $_.Exception.Message }
        VMNRefreshStatus
    })
    $v.ChkRam.Add_Click({
        $v = $script:VMN
        try { $t = Get-VMNTasks; if ($t.Rapida) { [void](Install-VMNRunner $Base ([bool]$v.ChkRam.IsChecked)); $v.Status.Text = 'Cache de RAM a cada 30 min: ' + $(if ($v.ChkRam.IsChecked) { 'ligado.' } else { 'desligado.' }) } else { $v.Status.Text = 'A opção vale quando você ligar o automático.' } }
        catch { $v.Status.Text = 'Não concluído: ' + $_.Exception.Message }
    })
    $v.BtnSensor.Add_Click({ try { [void](Set-VMNStorageSense); $script:VMN.Status.Text = 'Sensor de Armazenamento configurado. Valores antigos guardados.' } catch { $script:VMN.Status.Text = 'Não concluído: ' + $_.Exception.Message }; VMNRefreshStatus })
    $v.BtnSensorVoltar.Add_Click({ try { [void](Restore-VMNStorageSense); $script:VMN.Status.Text = 'Sensor de Armazenamento voltou como estava.' } catch { $script:VMN.Status.Text = 'Não concluído: ' + $_.Exception.Message }; VMNRefreshStatus })
    $v.BtnReaplicar.Add_Click({
        $v = $script:VMN
        $ajs = @($v.Deriva | ForEach-Object { $AjustesPorId[[string]$_] } | Where-Object { $_ })
        if (-not $ajs.Count) { return }
        $nomes = ($ajs | ForEach-Object { '- ' + $_.nome }) -join "`n"
        if ((MostrarDialogo 'Reaplicar ajustes?' ("O Windows desfez estes ajustes que você tinha aplicado:`n`n$nomes`n`nO backup dos valores originais continua o mesmo; Desfazer continua funcionando.") @('Cancelar', 'Reaplicar')) -ne 'Reaplicar') { return }
        IniciarExecucao @() $ajs
    })
    if ($runnerAtualizado) { $v.Status.Text = 'Executor da manutenção automática atualizado para esta versão do app.' }
    try { VMNRefreshStatus } catch { $v.Status.Text = 'Status indisponível: ' + $_.Exception.Message }
    try { $c = Read-VMNJson (Join-Path (Get-VMNUserHome) 'checagem.json'); if ($c) { VMNShowCheck ([pscustomobject]@{ Achados = @($c.achados) }); $v.Status.Text = 'Mostrando a última checagem automática.' } } catch { }
    return $p
}
