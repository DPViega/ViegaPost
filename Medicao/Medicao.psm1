# ViegaPost - Medição de FPS antes e depois (PresentMon, da Intel, código aberto).
# As contas (estatística, comparação, ruído) são funções puras testadas em tests/Test-Medicao.ps1.
Set-StrictMode -Version Latest

$PresentMonVersao = '2.6.1'
$PresentMonUrl = 'https://github.com/GameTechDev/PresentMon/releases/download/v2.6.1/PresentMon-2.6.1-x64.exe'
$PresentMonSha256 = '809C339627136CB618B1C702A330045614D90BED42A9A4C74F0D817D8142845A'

# ---------------------------------------------------------------------------
# Contas
# ---------------------------------------------------------------------------
function Read-VMDCsv([string[]]$Linhas, [string]$Processo = '') {
    # Devolve os tempos de quadro (ms) do processo. Aceita as colunas da v1 (msBetweenPresents) e da v2.
    # Usa só o swap chain com mais quadros (o dwm tem um por monitor; jogos às vezes têm launcher ou overlay)
    # e descarta o primeiro quadro, que mede o intervalo desde um quadro anterior à gravação.
    if (-not $Linhas -or $Linhas.Count -lt 2) { return ,@() }
    $cab = $Linhas[0].Split(',')
    $acha = { param($nomes) foreach ($nome in $nomes) { for ($i = 0; $i -lt $cab.Count; $i++) { if ($cab[$i] -ieq $nome) { return $i } } }; return -1 }
    $iFt = & $acha @('msBetweenPresents', 'MsBetweenAppStart', 'FrameTime')
    $iApp = & $acha @('Application'); $iSc = & $acha @('SwapChainAddress')
    if ($iFt -lt 0) { throw 'O CSV do PresentMon não tem coluna de tempo de quadro.' }
    $grupos = @{}
    $inv = [Globalization.CultureInfo]::InvariantCulture
    for ($k = 1; $k -lt $Linhas.Count; $k++) {
        $c = $Linhas[$k].Split(',')
        if ($c.Count -le $iFt) { continue }
        if ($Processo -and $iApp -ge 0 -and $c[$iApp] -ine $Processo) { continue }
        $sc = if ($iSc -ge 0 -and $c.Count -gt $iSc) { $c[$iSc] } else { '' }
        if (-not $grupos.ContainsKey($sc)) { $grupos[$sc] = New-Object System.Collections.Generic.List[double]; continue }
        $v = 0.0
        if ([double]::TryParse($c[$iFt], [Globalization.NumberStyles]::Float, $inv, [ref]$v) -and $v -gt 0 -and $v -lt 5000) { $grupos[$sc].Add($v) }
    }
    if (-not $grupos.Count) { return ,@() }
    $maior = $grupos.Values | Sort-Object Count -Descending | Select-Object -First 1
    return ,$maior.ToArray()
}

function Get-VMDEstatisticas([double[]]$FrameTimes) {
    $n = @($FrameTimes).Count
    if ($n -lt 30) { throw "Poucos quadros capturados ($n). O jogo estava aberto e em primeiro plano durante a gravação?" }
    $soma = 0.0; foreach ($f in $FrameTimes) { $soma += $f }
    $ord = [double[]]$FrameTimes.Clone(); [Array]::Sort($ord); [Array]::Reverse($ord)   # do pior para o melhor
    $media = { param($arr, $k) $s = 0.0; for ($i = 0; $i -lt $k; $i++) { $s += $arr[$i] }; $s / $k }
    $k1 = [Math]::Max(1, [int][Math]::Ceiling($n * 0.01)); $k01 = [Math]::Max(1, [int][Math]::Ceiling($n * 0.001))
    $crescente = [double[]]$FrameTimes.Clone(); [Array]::Sort($crescente)
    $mediana = $crescente[[int][Math]::Floor(($n - 1) / 2)]
    $p99 = $crescente[[Math]::Min($n - 1, [int][Math]::Ceiling($n * 0.99) - 1)]
    $eng = 0; foreach ($f in $FrameTimes) { if ($f -gt 2.5 * $mediana -and $f -gt 8) { $eng++ } }
    [pscustomobject]@{
        Quadros = $n; Segundos = [Math]::Round($soma / 1000, 1)
        Fps = [Math]::Round($n / ($soma / 1000), 1)
        Low1 = [Math]::Round(1000 / (& $media $ord $k1), 1)
        Low01 = [Math]::Round(1000 / (& $media $ord $k01), 1)
        P99Ms = [Math]::Round($p99, 2); MedianaMs = [Math]::Round($mediana, 2); Engasgos = $eng
    }
}

function Get-VMDRuido($Medicoes) {
    # Variação entre medições feitas com a mesma configuração, em % do FPS médio. Mínimo de 2%.
    $fps = @($Medicoes | ForEach-Object { [double]$_.Fps })
    if ($fps.Count -lt 2) { return $null }
    $mx = ($fps | Measure-Object -Maximum).Maximum; $mn = ($fps | Measure-Object -Minimum).Minimum; $md = ($fps | Measure-Object -Average).Average
    return [Math]::Max(2.0, [Math]::Round(100 * ($mx - $mn) / $md, 1))
}

function Compare-VMDMedicao($Antes, $Depois, $Ruido) {
    $r = if ($null -ne $Ruido) { [double]$Ruido } else { 3.0 }
    $pct = { param($a, $b) if ($a -le 0) { 0 } else { [Math]::Round(100 * ($b - $a) / $a, 1) } }
    $dFps = & $pct $Antes.Fps $Depois.Fps; $dLow = & $pct $Antes.Low1 $Depois.Low1
    # O 1% low oscila mais que a média: exige o dobro da margem.
    $ver = { param($d, $m) if ($d -gt $m) { 'melhor' } elseif ($d -lt (-$m)) { 'pior' } else { 'igual' } }
    $vF = & $ver $dFps $r; $vL = & $ver $dLow (2 * $r)
    $geral = if ($vF -eq 'pior' -or $vL -eq 'pior') { if ($vF -eq 'melhor' -or $vL -eq 'melhor') { 'misto' } else { 'pior' } } elseif ($vF -eq 'melhor' -or $vL -eq 'melhor') { 'melhor' } else { 'igual' }
    [pscustomobject]@{ DeltaFps = $dFps; DeltaLow1 = $dLow; Ruido = $r; RuidoEstimado = ($null -eq $Ruido); Veredito = $geral }
}

function Get-VMDAssinatura($Ajustes) { return ((@($Ajustes) | Where-Object { $_ } | Sort-Object -Unique) -join ',') }

function New-VMDRelatorio($Atual, $Historico, $NomesAjustes) {
    # Cards (no formato dos diagnósticos) com a medição atual e a comparação com a anterior do mesmo jogo.
    $cards = New-Object System.Collections.Generic.List[object]
    $met = { param($n, $v) [pscustomobject]@{ Nome = $n; Valor = $v } }
    $m = @(
        (& $met 'FPS médio' ([string]$Atual.Fps)), (& $met '1% low' ([string]$Atual.Low1)), (& $met '0,1% low' ([string]$Atual.Low01)),
        (& $met 'Tempo de quadro (mediana / pior 1%)' "$($Atual.MedianaMs) ms / $($Atual.P99Ms) ms"),
        (& $met 'Engasgos (quadros > 2,5× a mediana)' ([string]$Atual.Engasgos)),
        (& $met 'Quadros / duração' "$($Atual.Quadros) em $($Atual.Segundos) s"))
    $lst = New-Object System.Collections.Generic.List[object]; foreach ($x in $m) { $lst.Add($x) }
    $cards.Add([pscustomobject]@{ Titulo = "$($Atual.Jogo) · $($Atual.Data)"; Meta = "$(@($Atual.Ajustes).Count) ajuste(s) do ViegaPost aplicados nesta medição"; Veredito = 'ok'; Selo = 'MEDIÇÃO'; Motivos = ''; Metricas = $lst })

    $doJogo = @($Historico | Where-Object { $_ -and $_.PSObject.Properties['Jogo'] -and $_.Jogo -eq $Atual.Jogo -and $_.Id -ne $Atual.Id } | Sort-Object Data)
    if (-not $doJogo.Count) {
        $cards.Add([pscustomobject]@{ Titulo = 'Primeira medição deste jogo'; Meta = ''; Veredito = 'semdados'; Selo = 'LINHA DE BASE'; Motivos = 'Esta é a referência. Grave mais duas vezes no mesmo trecho, sem mudar nada, para o app saber quanto o resultado varia sozinho. Depois aplique UM ajuste e grave de novo.'; Metricas = (New-Object System.Collections.Generic.List[object]) })
        return $cards.ToArray()
    }
    $ant = $doJogo[-1]
    $assAtual = Get-VMDAssinatura $Atual.Ajustes; $assAnt = Get-VMDAssinatura $ant.Ajustes
    $mesmaAnt = @($doJogo | Where-Object { (Get-VMDAssinatura $_.Ajustes) -eq $assAnt })
    $ruido = Get-VMDRuido $mesmaAnt
    $cmp = Compare-VMDMedicao $ant $Atual $ruido
    $novos = @(@($Atual.Ajustes) | Where-Object { @($ant.Ajustes) -notcontains $_ })
    $tirados = @(@($ant.Ajustes) | Where-Object { @($Atual.Ajustes) -notcontains $_ })
    $nome = { param($id) if ($NomesAjustes -and $NomesAjustes.ContainsKey($id)) { $NomesAjustes[$id] } else { $id } }
    $mud = @(); if ($novos.Count) { $mud += 'aplicados: ' + ((@($novos | ForEach-Object { & $nome $_ })) -join ', ') }; if ($tirados.Count) { $mud += 'desfeitos: ' + ((@($tirados | ForEach-Object { & $nome $_ })) -join ', ') }
    $mudTxt = if ($mud.Count) { 'Entre as duas: ' + ($mud -join '; ') + '.' } else { 'Nenhum ajuste do ViegaPost mudou entre as duas (driver, jogo ou Windows podem ter mudado).' }
    $ruidoTxt = if ($cmp.RuidoEstimado) { "Variação natural só estimada (±$($cmp.Ruido)% na média, ±$(2 * $cmp.Ruido)% no 1% low): grave mais uma vez sem mudar nada para confirmar." } else { "Variação natural medida: ±$($cmp.Ruido)% na média e ±$(2 * $cmp.Ruido)% no 1% low, entre medições com a mesma configuração." }
    $sel = @{ melhor = @('ok', 'GANHO REAL'); pior = @('critico', 'PIOROU'); igual = @('semdados', 'DENTRO DA VARIAÇÃO'); misto = @('aviso', 'MISTO') }[$cmp.Veredito]
    if ($cmp.RuidoEstimado -and $cmp.Veredito -ne 'igual') { $sel = @($(if ($cmp.Veredito -eq 'pior') { 'aviso' } else { $sel[0] }), "$($sel[1]) (PROVÁVEL)") }
    $txt = switch ($cmp.Veredito) {
        'melhor' { 'A diferença passou da variação natural: o ganho é real neste jogo e neste trecho.' }
        'pior' { 'A diferença passou da variação natural para pior. Se a mudança foi um ajuste, vale desfazer.' }
        'misto' { 'Uma métrica melhorou e a outra piorou além da variação. Repita a medição antes de decidir.' }
        default { 'A diferença ficou dentro da variação natural: não dá para dizer que mudou. Sem ganho comprovado, o ajuste não se paga.' }
    }
    $lst2 = New-Object System.Collections.Generic.List[object]
    $lst2.Add((& $met 'FPS médio' ("{0} → {1} ({2:+0.0;-0.0;0}%)" -f $ant.Fps, $Atual.Fps, $cmp.DeltaFps)))
    $lst2.Add((& $met '1% low' ("{0} → {1} ({2:+0.0;-0.0;0}%)" -f $ant.Low1, $Atual.Low1, $cmp.DeltaLow1)))
    $lst2.Add((& $met '0,1% low' ("{0} → {1}" -f $ant.Low01, $Atual.Low01)))
    $lst2.Add((& $met 'Engasgos' ("{0} → {1}" -f $ant.Engasgos, $Atual.Engasgos)))
    $cards.Add([pscustomobject]@{ Titulo = "Comparação com $($ant.Data)"; Meta = ''; Veredito = $sel[0]; Selo = $sel[1]; Motivos = "$txt $mudTxt $ruidoTxt"; Metricas = $lst2 })
    return $cards.ToArray()
}

# ---------------------------------------------------------------------------
# Arquivos e captura
# ---------------------------------------------------------------------------
function Read-VMDHistorico([string]$Arquivo) {
    # Devolve os itens um a um (o chamador usa @(...)). Itens sem Jogo ou Fps são ignorados.
    if (-not (Test-Path $Arquivo)) { return }
    $dados = $null
    try { $dados = Get-Content $Arquivo -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return }
    foreach ($x in @($dados | ForEach-Object { $_ })) { if ($x -and $x.PSObject.Properties['Jogo'] -and $x.PSObject.Properties['Fps']) { $x } }
}
function Save-VMDHistorico([string]$Arquivo, $Itens) {
    [void][IO.Directory]::CreateDirectory((Split-Path $Arquivo -Parent))
    $ult = @($Itens | Sort-Object Data | Select-Object -Last 300)
    $json = if ($ult.Count) { ConvertTo-Json -InputObject $ult -Depth 5 } else { '[]' }
    [IO.File]::WriteAllText($Arquivo, $json, (New-Object Text.UTF8Encoding $false))
}

function Get-VMDPresentMon([string]$Pasta) {
    $exe = Join-Path $Pasta "PresentMon-$PresentMonVersao.exe"
    $ok = { param($f) (Test-Path $f) -and ((Get-FileHash $f -Algorithm SHA256).Hash -eq $PresentMonSha256) }
    if (& $ok $exe) { return $exe }
    [void][IO.Directory]::CreateDirectory($Pasta)
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}
    $tmp = "$exe.baixando"
    Invoke-WebRequest -UseBasicParsing -Uri $PresentMonUrl -OutFile $tmp -TimeoutSec 60
    if ((Get-FileHash $tmp -Algorithm SHA256).Hash -ne $PresentMonSha256) { Remove-Item $tmp -Force; throw 'O PresentMon baixado não confere com o SHA-256 esperado. Nada foi executado.' }
    $sig = Get-AuthenticodeSignature $tmp
    if ($sig.Status -ne 'Valid' -or [string]$sig.SignerCertificate.Subject -notmatch 'O=Intel Corporation') { Remove-Item $tmp -Force; throw 'A assinatura digital do PresentMon não é da Intel. Nada foi executado.' }
    Move-Item $tmp $exe -Force
    return $exe
}

function Invoke-VMDCaptura($P) {
    # $P (hashtable sincronizada): Pasta, Processo, Segundos, Atraso, Csv; devolve as estatísticas.
    $P.Texto = 'Preparando o PresentMon…'
    $exe = Get-VMDPresentMon $P.Pasta
    if (Test-Path $P.Csv) { Remove-Item $P.Csv -Force }
    $argv = @('--process_name', $P.Processo, '--output_file', $P.Csv, '--delay', [string]$P.Atraso, '--timed', [string]$P.Segundos,
              '--terminate_after_timed', '--no_console_stats', '--v1_metrics', '--stop_existing_session', '--session_name', 'ViegaPostMedicao')
    $proc = Start-Process -FilePath $exe -ArgumentList $argv -WindowStyle Hidden -PassThru
    $total = [int]$P.Atraso + [int]$P.Segundos
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $proc.HasExited) {
        $t = [int]$sw.Elapsed.TotalSeconds
        if ($t -lt [int]$P.Atraso) { $P.Texto = "Volte para o jogo: começa em $([int]$P.Atraso - $t) s" }
        else { $P.Texto = "Gravando: faltam $([Math]::Max(0, $total - $t)) s" }
        $P.Pct = [Math]::Min(0.99, $t / [double]$total)
        if ($t -gt $total + 30) { try { $proc.Kill() } catch {}; break }
        Start-Sleep -Milliseconds 500
    }
    if (-not (Test-Path $P.Csv)) { throw "O PresentMon não gravou nada. O processo $($P.Processo) estava aberto?" }
    $ft = Read-VMDCsv (Get-Content $P.Csv) $P.Processo
    return (Get-VMDEstatisticas $ft)
}

Export-ModuleMember -Function Read-VMDCsv, Get-VMDEstatisticas, Get-VMDRuido, Compare-VMDMedicao, Get-VMDAssinatura, New-VMDRelatorio,
    Read-VMDHistorico, Save-VMDHistorico, Get-VMDPresentMon, Invoke-VMDCaptura
