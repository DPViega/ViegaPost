#Requires -Version 5.1
<#
    VIEGA POST
    Pós-formatação do Windows: instala apps por categoria (winget / Microsoft Store /
    download oficial) e aplica ajustes de debloat, desempenho e placa de vídeo.
    Catálogo editável em catalogo.json. Identidade visual em assets\.
#>

$ErrorActionPreference = 'Continue'
$NomeApp   = 'VIEGA POST'
$VersaoApp = '2.5.0'

# ---------------------------------------------------------------------------
# Pasta base (funciona como .ps1 e como .exe gerado pelo ps2exe)
# ---------------------------------------------------------------------------
if ($PSScriptRoot) { $Base = $PSScriptRoot }
else { $Base = [System.AppDomain]::CurrentDomain.BaseDirectory.TrimEnd('\') }
$Assets = Join-Path $Base 'assets'

# ---------------------------------------------------------------------------
# Administrador
# ---------------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($PSCommandPath) {
        Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -STA -File `"$PSCommandPath`""
    } else {
        Start-Process ([Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -Verb RunAs
    }
    exit
}

# APIs nativas: esconder console e barra de título escura
try {
    Add-Type -Name Janela -Namespace Nativo -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
'@
    $h = [Nativo.Janela]::GetConsoleWindow()
    if ($h -ne [IntPtr]::Zero) { [void][Nativo.Janela]::ShowWindow($h, 0) }
} catch {}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$script:MutexApp = New-Object Threading.Mutex($false, 'Global\ViegaPost-ConfigWriter')
$ocupado = $false
try { $ocupado = -not $script:MutexApp.WaitOne(0) } catch [Threading.AbandonedMutexException] { $ocupado = $false }
if ($ocupado) { [void][System.Windows.MessageBox]::Show('Outra instância do ViegaPost está aberta. Feche-a antes de continuar.'); exit 1 }

# ---------------------------------------------------------------------------
# Catálogo
# ---------------------------------------------------------------------------
$CaminhoCatalogo = Join-Path $Base 'catalogo.json'
if (-not (Test-Path $CaminhoCatalogo)) {
    [System.Windows.MessageBox]::Show("Não encontrei o catalogo.json em:`n$Base`n`nDeixe o catalogo.json na mesma pasta do VIEGA POST.", $NomeApp, 'OK', 'Error') | Out-Null
    exit 1
}
try {
    $Catalogo = Get-Content $CaminhoCatalogo -Raw -Encoding UTF8 | ConvertFrom-Json
} catch {
    [System.Windows.MessageBox]::Show("Erro ao ler o catalogo.json:`n$($_.Exception.Message)", $NomeApp, 'OK', 'Error') | Out-Null
    exit 1
}

# ===========================================================================
# TRABALHO EM SEGUNDO PLANO (roda num runspace separado para a janela não travar)
# ===========================================================================
$Trabalhador = {
    param($sync, $itens, $ajustes, $pularInstalados, $arquivoLog, $pastaBase)

    $ProgressPreference = 'SilentlyContinue'

    function Log([string]$msg) {
        $linha = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $msg
        $sync.Log.Enqueue($linha)
        try { Add-Content -Path $arquivoLog -Value $linha -Encoding UTF8 } catch {}
    }
    function Avancar { $sync.Feito++ }

    function Executar([string]$exe, [string[]]$argumentos) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exe
        $psi.Arguments = ($argumentos | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $p = [System.Diagnostics.Process]::Start($psi)
        $saida = $p.StandardOutput.ReadToEnd()
        $p.WaitForExit()
        return @{ Codigo = $p.ExitCode; Saida = $saida }
    }

    function AtualizarPath {
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    }

    function GravarJsonAtomico($arquivo, $dados) {
        $dir = Split-Path $arquivo
        $temp = Join-Path $dir ([IO.Path]::GetRandomFileName())
        try {
            [void][IO.Directory]::CreateDirectory($dir)
            $json = $dados | ConvertTo-Json -Depth 12
            [void]($json | ConvertFrom-Json -ErrorAction Stop)
            [IO.File]::WriteAllText($temp, $json, (New-Object Text.UTF8Encoding($true)))
            if ([IO.File]::Exists($arquivo)) { [IO.File]::Replace($temp, $arquivo, ($arquivo + '.anterior'), $true) }
            else { [IO.File]::Move($temp, $arquivo) }
        } catch { $sync.Abortar = $true; throw } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
    }

    # ----------------------------------------------------------- backup
    # Guarda o valor ORIGINAL (antes do VIEGA POST) de tudo que for alterado.
    # Só grava a primeira vez: 'Voltar ao padrão' volta ao estado de antes do app.
    $script:ArquivoBackup = Join-Path $env:ProgramData 'ViegaPost\backup-original.json'
    $script:Backup = [ordered]@{}
    $script:BackupAtivo = $true
    $script:AjusteAtual = ''
    if (Test-Path $script:ArquivoBackup) {
        try {
            $lido = Get-Content $script:ArquivoBackup -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            foreach ($pr in $lido.PSObject.Properties) { $script:Backup[$pr.Name] = $pr.Value }
        } catch { Log ('ERRO: backup inválido; nenhuma alteração iniciada. ' + $_.Exception.Message); $sync.Falhas += 'Leitura do backup'; $sync.Terminou = $true; return }
    }
    function SalvarBackup {
        if ($script:BackupAtivo) { GravarJsonAtomico $script:ArquivoBackup $script:Backup }
    }
    # Backup da SESSÃO (usado pela Otimização Recomendada para 'Reverter tudo')
    $script:SessaoArquivo = $sync.SessaoArquivo
    $script:Sessao = [ordered]@{}
    if ($script:SessaoArquivo -and (Test-Path $script:SessaoArquivo)) {
        try {
            $lidoS = Get-Content $script:SessaoArquivo -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            foreach ($pr in $lidoS.PSObject.Properties) { $script:Sessao[$pr.Name] = $pr.Value }
        } catch { Log ('ERRO: backup da sessão inválido; nenhuma alteração iniciada. ' + $_.Exception.Message); $sync.Falhas += 'Leitura da sessão'; $sync.Terminou = $true; return }
    }
    function SalvarSessao {
        if ($script:SessaoArquivo) { GravarJsonAtomico $script:SessaoArquivo $script:Sessao }
    }

    function RegistrarOriginal($caminho, $nome) {
        $chave = "reg|$caminho|$nome"
        $precisaGlobal = -not $script:Backup.Contains($chave)
        $precisaSessao = [bool]$script:SessaoArquivo -and -not $script:Sessao.Contains($chave)
        if ($script:Backup.Contains($chave) -and $script:Backup[$chave].aj -ne $script:AjusteAtual) {
            throw "O recurso $nome já pertence ao ajuste $($script:Backup[$chave].aj). Desfaça o ajuste anterior antes de aplicar outro sobre o mesmo recurso."
        }
        if (-not ($precisaGlobal -or $precisaSessao)) { return }
        $e = [ordered]@{ t = 'reg'; aj = $script:AjusteAtual; c = $caminho; n = $nome; existia = $false; chaveExistia = $false; tipo = $null; v = $null }
        $k = $null
        if (Test-Path -LiteralPath $caminho -ErrorAction Stop) { $k = Get-Item -LiteralPath $caminho -ErrorAction Stop }
        if ($k) {
            $e.chaveExistia = $true
            if ($k.GetValueNames() -contains $nome) {
                $e.existia = $true
                $e.tipo = [string]$k.GetValueKind($nome)
                $v = $k.GetValue($nome, $null, 'DoNotExpandEnvironmentNames')
                if ($v -is [byte[]]) { $e.v = [Convert]::ToBase64String($v) } else { $e.v = $v }
            }
        }
        if ($precisaGlobal) { $script:Backup[$chave] = $e }
        if ($precisaSessao) { $script:Sessao[$chave] = $e }
        SalvarBackup
        SalvarSessao
    }
    function RegistrarAcao([string]$id, $valor) {
        $chave = "acao|$id"
        if ($script:Backup.Contains($chave) -and $script:Backup[$chave].aj -ne $script:AjusteAtual) { throw "Recurso compartilhado com $($script:Backup[$chave].aj). Desfaça o ajuste anterior primeiro." }
        $e = [ordered]@{ t = 'acao'; aj = $script:AjusteAtual; id = $id; v = $valor }
        if (-not $script:Backup.Contains($chave)) { $script:Backup[$chave] = $e }
        if ($script:SessaoArquivo -and -not $script:Sessao.Contains($chave)) { $script:Sessao[$chave] = $e }
        SalvarBackup
        SalvarSessao
    }
    function ReverterSessao($pedido) {
        $arq = [string]$pedido.arquivo
        if (-not (Test-Path -LiteralPath $arq)) { throw 'Nenhum backup de sessão encontrado.' }
        $lido = Get-Content -LiteralPath $arq -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $pendentes = [ordered]@{}
        foreach ($pr in $lido.PSObject.Properties) { $pendentes[$pr.Name] = $pr.Value }
        $res = RestaurarEntradas @($pendentes.Values)
        foreach ($k in $res.Restauradas) {
            # Só encerra o histórico global quando o original global coincide com o da sessão.
            if ($script:Backup.Contains($k) -and (($script:Backup[$k] | ConvertTo-Json -Depth 8 -Compress) -eq ($pendentes[$k] | ConvertTo-Json -Depth 8 -Compress))) { $script:Backup.Remove($k) }
            $pendentes.Remove($k)
        }
        GravarJsonAtomico $arq $pendentes
        SalvarBackup
        $script:ReiniciarExplorer = $true; $sync.Reiniciar = $true
        if ($res.Erros) { throw "$($res.Erros) recursos não restaurados; pendências mantidas para tentar novamente." }
        $destino = $arq -replace '\.json$', ('-revertido_' + (Get-Date -Format 'yyyyMMdd_HHmmss_fff') + '.json')
        Move-Item -LiteralPath $arq -Destination $destino -ErrorAction Stop
        Log "    $($res.Ok) recursos da sessão restaurados. Sessões antigas podem incluir operações sem recuperação exata."
    }
    function ConverterValor($valor, $tipo) {
        if ($tipo -eq 'Binary' -and $valor -is [string]) {
            $h = $valor -replace '[^0-9A-Fa-f]', ''
            $bytes = [byte[]](0..($h.Length / 2 - 1) | ForEach-Object { [Convert]::ToByte($h.Substring($_ * 2, 2), 16) })
            return , $bytes
        }
        if ($tipo -eq 'DWord' -and ($valor -is [int] -or $valor -is [long] -or $valor -is [double])) {
            $l = [long]$valor
            if ($l -gt [int]::MaxValue) { $l -= 4294967296 }
            return [int32]$l
        }
        return $valor
    }
    function Set-Reg($caminho, $nome, $valor, $tipo = 'DWord') {
        RegistrarOriginal $caminho $nome
        if (-not (Test-Path -LiteralPath $caminho)) { New-Item -Path $caminho -Force -ErrorAction Stop | Out-Null }
        $esperado = ConverterValor $valor $tipo
        New-ItemProperty -LiteralPath $caminho -Name $nome -Value $esperado -PropertyType $tipo -Force -ErrorAction Stop | Out-Null
        $gravado = (Get-Item -LiteralPath $caminho -ErrorAction Stop).GetValue($nome, $null, 'DoNotExpandEnvironmentNames')
        if (($gravado | ConvertTo-Json -Compress) -ne ($esperado | ConvertTo-Json -Compress)) { throw "Valor não confirmado: $caminho / $nome" }
    }
    function DefinirServico([string]$nome, [int]$inicio) {
        $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$nome"
        if (-not (Test-Path -LiteralPath $k)) { Log "    $nome não existe neste Windows (ok)"; return }
        $sv = Get-Service -Name $nome -ErrorAction Stop
        RegistrarAcao ('servico|' + $nome) ([string]$sv.Status)
        Set-Reg $k 'Start' $inicio
        if ($inicio -eq 4) { Stop-Service -Name $nome -ErrorAction Stop }
        Log "    serviço $nome -> $(@{2='automático';3='manual';4='desativado'}[$inicio])"
    }

    function RestaurarEntradas($entradas) {
        $entradas = @($entradas)
        [array]::Reverse($entradas)
        $ok = 0; $erros = 0; $restauradas = @()
        foreach ($e in $entradas) {
            try {
                if ($e.t -eq 'reg') {
                    if ($e.existia) {
                        if (-not (Test-Path -LiteralPath $e.c)) { New-Item -Path $e.c -Force -ErrorAction Stop | Out-Null }
                        $v = $e.v
                        if ($e.tipo -eq 'Binary') { $v = [Convert]::FromBase64String([string]$e.v) }
                        elseif ($e.tipo -eq 'MultiString') { $v = [string[]]@($e.v) }
                        elseif ($e.tipo -eq 'DWord') { $v = ConverterValor ([long]$e.v) 'DWord' }
                        New-ItemProperty -LiteralPath $e.c -Name $e.n -Value $v -PropertyType $e.tipo -Force -ErrorAction Stop | Out-Null
                    } else {
                        if (Test-Path -LiteralPath $e.c) { $rk = Get-Item -LiteralPath $e.c -ErrorAction Stop; if ($rk.GetValueNames() -contains $e.n) { Remove-ItemProperty -LiteralPath $e.c -Name $e.n -ErrorAction Stop } }
                        if (-not $e.chaveExistia) {
                            $k = Get-Item -LiteralPath $e.c -ErrorAction SilentlyContinue
                            if ($k -and $k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0) { Remove-Item -LiteralPath $e.c -ErrorAction SilentlyContinue }
                        }
                    }
                } elseif ($e.t -eq 'acao') {
                    switch ($e.id) {
                        'plano'      { if ($e.v) { powercfg -setactive $e.v | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Não foi possível restaurar o plano de energia.' } } }
                        'hibernacao' { if ($e.v -eq 1) { powercfg /hibernate on | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'Falha ao restaurar hibernação.' } } }
                        'reservado'  { $r = Executar 'DISM.exe' @('/Online', '/Set-ReservedStorageState', ('/State:' + $e.v)); if ($r.Codigo -ne 0) { throw "DISM retornou $($r.Codigo)" } }
                        'paginacao'  { if ($null -ne $e.v) { Get-CimInstance Win32_ComputerSystem -ErrorAction Stop | Set-CimInstance -Property @{ AutomaticManagedPagefile = [bool]$e.v } -ErrorAction Stop } }
                        'objetos3d'  { foreach ($k in @($e.v)) { if ($k -and -not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null } } }
                        'netfx3'     { if ($e.v -eq 'Disabled') { $r = Executar 'DISM.exe' @('/Online', '/Disable-Feature', '/FeatureName:NetFx3', '/NoRestart'); if ($r.Codigo -notin @(0,3010)) { throw "DISM retornou $($r.Codigo)" } } }
                        default {
                            if ([string]$e.id -like 'servico|*') {
                                $nome = ([string]$e.id).Substring(8)
                                if ($e.v -eq 'Running') { Start-Service -Name $nome -ErrorAction Stop }
                                elseif ($e.v -eq 'Stopped') { Stop-Service -Name $nome -ErrorAction Stop }
                            }
                            elseif ([string]$e.id -like 'nip|*') { ImportarNip (([string]$e.id).Substring(4)) }
                            elseif ([string]$e.id -like 'powercfg|*') {
                                $pp = ([string]$e.id).Split('|')
                                powercfg /setacvalueindex $pp[1] $pp[2] $pp[3] ([int]$e.v) | Out-Null
                                if ($LASTEXITCODE -ne 0) { throw 'Falha ao restaurar opção de energia.' }
                                powercfg /setactive ([regex]::Match(((powercfg /getactivescheme) -join ' '), '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}').Value) | Out-Null
                            }
                            elseif ([string]$e.id -like 'nicenergia|*') {
                                foreach ($x in @($e.v)) {
                                    $pp = ([string]$x).Split('|')
                                    Set-NetAdapterAdvancedProperty -Name $pp[0] -RegistryKeyword $pp[1] -RegistryValue $pp[2] -ErrorAction Stop
                                }
                            }
                            elseif ([string]$e.id -like 'tarefa|*') {
                                $full = ([string]$e.id).Substring(7)
                                $i = $full.LastIndexOf('\')
                                if ($e.v -ne 'Disabled') { Enable-ScheduledTask -TaskPath $full.Substring(0, $i + 1) -TaskName $full.Substring($i + 1) -ErrorAction Stop | Out-Null } else { Disable-ScheduledTask -TaskPath $full.Substring(0, $i + 1) -TaskName $full.Substring($i + 1) -ErrorAction Stop | Out-Null }
                            }
                        }
                    }
                }
                $ok++
                if ($e.t -eq 'reg') { $restauradas += "reg|$($e.c)|$($e.n)" } else { $restauradas += "acao|$($e.id)" }
            } catch { $erros++; Log "    x não restaurou $($e.c) $($e.n)$($e.id): $($_.Exception.Message)" }
        }
        return @{ Ok = $ok; Erros = $erros; Restauradas = @($restauradas) }
    }

    function RestaurarPadrao {
        if ($script:Backup.Count -eq 0) { Log '    Nenhum valor original salvo.'; return }
        $res = RestaurarEntradas @($script:Backup.Values)
        foreach ($k in $res.Restauradas) { $script:Backup.Remove($k) }
        SalvarBackup
        $script:ReiniciarExplorer = $true; $sync.Reiniciar = $true
        if ($res.Erros) { throw "$($res.Erros) restaurações falharam. As entradas pendentes continuam no backup; tente novamente." }
        Log "    $($res.Ok) recursos restaurados. Apps e arquivos excluídos não são recuperados por este backup."
    }

    function NomeSimples([string]$t) { return (($t -replace '[^A-Za-z0-9]', '').ToLower()) }
    function AtivarPlano($pl) {
        $atual = [regex]::Match(((powercfg /getactivescheme) -join ' '), '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}').Value
        RegistrarAcao 'plano' $atual
        $lista = (powercfg /list) -join "`n"
        $guid = $null
        if ($pl.guid) {
            if ($lista -match [regex]::Escape([string]$pl.guid)) { $guid = [string]$pl.guid }
            elseif ($pl.guid -eq 'e9a42b02-d5df-448d-aa00-03f14749eb61') {
                $m = [regex]::Match($lista, '([0-9a-fA-F-]{36})\s+\((Ultimate Performance|Desempenho M.ximo)\)')
                if ($m.Success) { $guid = $m.Groups[1].Value }
            }
            if (-not $guid) {
                $o = (powercfg -duplicatescheme $pl.guid) -join ' '
                $guid = [regex]::Match($o, '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}').Value
                if (-not $guid) { throw "este Windows não tem o plano $($pl.nome) disponível." }
                Log "    plano recriado a partir do padrão do Windows"
            }
        } else {
            $alvo = NomeSimples $pl.nomeInterno
            foreach ($m in [regex]::Matches($lista, '([0-9a-fA-F]{8}-[0-9a-fA-F-]{27})\s+\((.+?)\)')) {
                if ((NomeSimples $m.Groups[2].Value) -eq $alvo) { $guid = $m.Groups[1].Value; break }
            }
            if ($guid) { Log '    plano já estava importado, só ativando' }
            else {
                $arq = Join-Path $pastaBase ([string]$pl.arquivo)
                if (-not (Test-Path -LiteralPath $arq)) { throw "arquivo do plano não encontrado: $arq" }
                $o = (powercfg -import "$arq") -join ' '
                $guid = [regex]::Match($o, '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}').Value
                if (-not $guid) { throw "o powercfg não conseguiu importar: $o" }
                Log "    plano importado"
            }
        }
        powercfg -setactive $guid | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "powercfg -setactive falhou (código $LASTEXITCODE)" }
        Log "    ativo agora: $($pl.nome)"
    }

    # Desfaz UM ajuste: volta os valores salvos dele; serviços sem backup voltam ao padrão do Windows
    function DesfazerAjuste($pedido) {
        $alvo = [string]$pedido.alvo
        $chaves = @($script:Backup.Keys | Where-Object { $script:Backup[$_].aj -eq $alvo })
        if (-not $chaves.Count) { throw 'Não há original salvo para este item. Nenhum padrão foi forçado.' }
        $res = RestaurarEntradas @($chaves | ForEach-Object { $script:Backup[$_] })
        foreach ($k in $res.Restauradas) { $script:Backup.Remove($k) }
        SalvarBackup
        $script:ReiniciarExplorer = $true
        if ($res.Erros) { throw "$($res.Erros) recursos não restaurados; backup pendente preservado." }
        Log "    $($res.Ok) recursos voltaram ao original. Reinicie para concluir a restauração dos serviços."
    }

    # ---------------------------------------------------------------- winget
    $script:WingetPronto = $null
    function GarantirWinget {
        if ($null -ne $script:WingetPronto) { return $script:WingetPronto }
        AtualizarPath
        if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
            Log 'winget não encontrado. Tentando registrar o Instalador de Aplicativo...'
            try { Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop } catch {}
            Start-Sleep -Seconds 3
            AtualizarPath
        }
        if (Get-Command winget.exe -ErrorAction SilentlyContinue) {
            Log 'Atualizando fontes do winget...'
            [void](Executar 'winget.exe' @('source', 'update', '--disable-interactivity'))
            $script:WingetPronto = $true
        } else {
            Log '!! winget indisponível. Atualize o "Instalador de Aplicativo" na Microsoft Store e rode de novo.'
            Start-Process 'ms-windows-store://pdp/?ProductId=9NBLGGH4NNS1'
            $script:WingetPronto = $false
        }
        return $script:WingetPronto
    }

    function CriarAtalhoPortatil($item) {
        $a = $item.atalho
        $raizes = @()
        foreach ($r in @("$env:LOCALAPPDATA\Microsoft\WinGet\Packages", "$env:ProgramFiles\WinGet\Packages")) {
            $raizes += @(Get-ChildItem -Path $r -Directory -Filter "$($item.id)_*" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
        }
        if ($a.pasta) { $raizes += [Environment]::ExpandEnvironmentVariables([string]$a.pasta) }
        $exe = $null
        foreach ($r in $raizes) {
            if (Test-Path -LiteralPath $r) {
                $exe = Get-ChildItem -LiteralPath $r -Filter $a.exe -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($exe) { break }
            }
        }
        if (-not $exe) { Log "    (não achei $($a.exe) para criar o atalho)"; return }
        $pasta = Join-Path ([Environment]::GetFolderPath('Programs')) 'VIEGA POST'
        if (-not (Test-Path $pasta)) { New-Item -ItemType Directory -Path $pasta -Force | Out-Null }
        $sh = New-Object -ComObject WScript.Shell
        $lnk = $sh.CreateShortcut((Join-Path $pasta "$($a.nome).lnk"))
        $lnk.TargetPath = $exe.FullName
        $lnk.WorkingDirectory = $exe.DirectoryName
        $lnk.Save()
        Log "    atalho: Iniciar > VIEGA POST > $($a.nome)"
    }

    # Códigos do winget que significam "está ok"
    $CodigosOk        = @(0, -1978335189, -1978335135)   # ok / sem atualização / já instalado
    $CodigosReiniciar = @(3010, 1641, -1978334967)        # precisa reiniciar

    function InstalarWinget($item) {
        if (-not (GarantirWinget)) { Log "  x $($item.nome): winget indisponível."; return }
        $fonte = 'winget'
        if ($item.tipo -eq 'msstore') { $fonte = 'msstore' }

        if ($pularInstalados) {
            $r = Executar 'winget.exe' @('list', '--id', $item.id, '-e', '--accept-source-agreements', '--disable-interactivity')
            if ($r.Codigo -eq 0 -and $r.Saida -match [regex]::Escape($item.id)) {
                Log "  = $($item.nome) já está instalado. Pulando."
                if ($item.atalho) { CriarAtalhoPortatil $item }
                return
            }
        }

        if ($item.semAdmin) {
            # Alguns instaladores (ex.: Spotify) se recusam a rodar como administrador.
            $cmd = Join-Path $env:TEMP ("posfmt_" + ($item.id -replace '[^\w]', '_') + '.cmd')
            $linha = "winget install --id $($item.id) -e --source $fonte --accept-package-agreements --accept-source-agreements"
            Set-Content -Path $cmd -Value "@echo off`r`necho Instalando $($item.nome) (sem administrador)...`r`n$linha`r`ntimeout /t 5" -Encoding ASCII
            Start-Process explorer.exe -ArgumentList "`"$cmd`""
            Log "  > $($item.nome): aberto em janela separada (sem administrador)."
            return
        }

        $argsWinget = @('install', '--id', $item.id, '-e', '--source', $fonte,
                        '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
        if ($fonte -eq 'winget') { $argsWinget += '--silent' }

        $r = Executar 'winget.exe' $argsWinget
        if ($CodigosOk -contains $r.Codigo) {
            Log "  OK $($item.nome)"
            if ($item.atalho) { CriarAtalhoPortatil $item }
        } elseif ($CodigosReiniciar -contains $r.Codigo) {
            Log "  OK $($item.nome) (vai precisar reiniciar)"
            if ($item.atalho) { CriarAtalhoPortatil $item }
            $sync.Reiniciar = $true
        } else {
            $ult = ($r.Saida -split "`r?`n" | Where-Object { $_ -match '[A-Za-zÀ-ú]{3}' } | Select-Object -Last 2) -join ' | '
            Log ("  x $($item.nome) falhou (código {0}). {1}" -f $r.Codigo, $ult)
            $sync.Falhas += $item.nome
        }
    }

    function InstalarUrl($item) {
        $nomeArq = $item.arquivo
        if (-not $nomeArq) { $nomeArq = Split-Path $item.url -Leaf }
        $pastaDownload = Join-Path $env:TEMP ('ViegaPost-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($pastaDownload)
        $destino = Join-Path $pastaDownload ([IO.Path]::GetFileName($nomeArq))
        try {
            Log "  baixando $($item.nome)..."
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri $item.url -OutFile $destino -UseBasicParsing -ErrorAction Stop
        } catch {
            Log "  x download de $($item.nome) falhou: $($_.Exception.Message)"
            if ($item.paginaReserva) { Start-Process $item.paginaReserva; Log "  > abri a página de download para baixar manualmente." }
            $sync.Falhas += $item.nome
            return
        }

        if ($item.sha256) {
            $hash = (Get-FileHash -Path $destino -Algorithm SHA256).Hash
            if ($hash -ne $item.sha256.ToUpper()) {
                Log "  x $($item.nome): o arquivo baixado é DIFERENTE do verificado (SHA-256 $hash). Não vou executar."
                Remove-Item $destino -Force -ErrorAction SilentlyContinue
                $sync.Falhas += $item.nome
                return
            }
            Log "  SHA-256 confere."
        }

        try {
            if ($item.semAdmin) {
                # explorer.exe abre o arquivo sem privilégio de administrador
                Start-Process explorer.exe -ArgumentList "`"$destino`""
                Log "  > instalador de $($item.nome) aberto sem administrador (siga a tela dele)."
                return
            }
            Log "  executando instalador de $($item.nome) (siga a tela se ele pedir algo)..."
            if ($item.args) { $p = Start-Process $destino -ArgumentList $item.args -PassThru -Wait }
            else { $p = Start-Process $destino -PassThru -Wait }
            if ($p.ExitCode -notin @(0, 3010, 1641)) { throw "Instalador retornou código $($p.ExitCode)." }
            if ($p.ExitCode -in @(3010, 1641)) { $sync.Reiniciar = $true }
            Log "  OK $($item.nome)"
        } catch {
            Log "  x $($item.nome) falhou: $($_.Exception.Message)"
            $sync.Falhas += $item.nome
        }
    }

    function CriarPwa($item) {
        $candidatos = @(
            "$env:ProgramFiles\BraveSoftware\Brave-Browser\Application\brave.exe",
            "${env:ProgramFiles(x86)}\BraveSoftware\Brave-Browser\Application\brave.exe",
            "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\Application\brave.exe",
            "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
            "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe"
        )
        $nav = $candidatos | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $nav) { Log "  x $($item.nome): não achei Brave nem Edge."; $sync.Falhas += $item.nome; return }
        $nomeAtalho = $item.atalho
        if (-not $nomeAtalho) { $nomeAtalho = $item.nome }
        $shell = New-Object -ComObject WScript.Shell
        $pastas = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))
        foreach ($pasta in $pastas) {
            $lnk = $shell.CreateShortcut((Join-Path $pasta "$nomeAtalho.lnk"))
            $lnk.TargetPath = $nav
            $lnk.Arguments = "--app=$($item.url)"
            $lnk.IconLocation = "$nav,0"
            $lnk.Save()
        }
        Log "  OK $($item.nome) (atalho na Área de Trabalho e no Iniciar, via $(Split-Path $nav -Leaf))"
    }

    # ------------------------------------------------------- placa de vídeo
    $script:Guias = @()
    function AbrirGuia([string]$arquivo) {
        $p = Join-Path $pastaBase "GPU\$arquivo"
        if ((Test-Path $p) -and ($script:Guias -notcontains $p)) { $script:Guias += $p }
    }

    function DetectarGPUs {
        Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue |
            Where-Object { $_.PNPDeviceID -match 'VEN_(10DE|1002|8086)' } |
            ForEach-Object {
                $fab = 'Intel'
                if ($_.PNPDeviceID -match 'VEN_10DE') { $fab = 'NVIDIA' }
                elseif ($_.PNPDeviceID -match 'VEN_1002') { $fab = 'AMD' }
                $tipo = 'Dedicada'
                if ($fab -eq 'AMD' -and $_.Name -notmatch '\bRX\s|Radeon Pro|FirePro|Radeon VII|\bR[579]\s|\bHD\s\d{4}') { $tipo = 'Integrada' }
                if ($fab -eq 'Intel' -and $_.Name -notmatch 'Arc.*\b[AB]\d{3}') { $tipo = 'Integrada' }
                [pscustomobject]@{ Fabricante = $fab; Tipo = $tipo; Nome = $_.Name }
            }
    }

    function EncontrarProfileInspector {
        $raizes = @("$env:LOCALAPPDATA\Microsoft\WinGet\Packages", "$env:ProgramFiles\WinGet\Packages")
        foreach ($r in $raizes) {
            $d = Get-ChildItem -Path $r -Filter 'Orbmu2k.nvidiaProfileInspector*' -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($d) {
                $exe = Get-ChildItem -Path $d.FullName -Filter 'nvidiaProfileInspector.exe' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($exe) { return $exe.FullName }
            }
        }
        foreach ($l in "$env:LOCALAPPDATA\Microsoft\WinGet\Links\nvpi.exe", "$env:LOCALAPPDATA\Microsoft\WinGet\Links\nvidiaProfileInspector.exe") {
            if (Test-Path $l) { return $l }
        }
        return $null
    }

    function ChavesPlaca([string]$fab) {
        $rx = @{ NVIDIA = 'NVIDIA'; AMD = 'AMD|Advanced Micro Devices|ATI Technologies|Radeon'; Intel = 'Intel' }[$fab]
        Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match '^\d{4}$' } |
            Where-Object { $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue; "$($p.ProviderName) $($p.DriverDesc)" -match $rx } |
            ForEach-Object { 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\' + $_.PSChildName }
    }
    function ImportarNip([string]$rel) {
        if (-not (Test-Path (Join-Path $env:SystemRoot 'System32\nvapi64.dll'))) { throw 'driver NVIDIA não instalado (instale pelo NVCleanstall e aplique de novo).' }
        $nip = Join-Path $pastaBase $rel
        if (-not (Test-Path -LiteralPath $nip)) { throw "arquivo não encontrado: $nip" }
        $npi = EncontrarProfileInspector
        if (-not $npi) {
            Log '    instalando NVIDIA Profile Inspector...'
            InstalarWinget ([pscustomobject]@{ nome = 'NVIDIA Profile Inspector'; tipo = 'winget'; id = 'Orbmu2k.nvidiaProfileInspector' })
            $npi = EncontrarProfileInspector
        }
        if (-not $npi) { throw 'NVIDIA Profile Inspector não encontrado.' }
        $pr = Start-Process -FilePath $npi -ArgumentList @("`"$nip`"", '-silentImport', '-mergeImport') -PassThru
        if (-not $pr.WaitForExit(90000)) { try { $pr.Kill() } catch {}; throw 'o Profile Inspector não terminou em 90 s.' }
        if ($pr.ExitCode -ne 0) { throw "Profile Inspector retornou $($pr.ExitCode)." }
        Log "    perfil $(Split-Path $nip -Leaf) importado no perfil global."
    }

    function ConfigurarNvidia {
        if (-not (Test-Path (Join-Path $env:SystemRoot 'System32\nvapi64.dll'))) {
            Log '    driver NVIDIA ainda não instalado. Instale pelo NVCleanstall e rode só este ajuste de novo.'
            $nvc = @("${env:ProgramFiles(x86)}\NVCleanstall\NVCleanstall.exe", "$env:ProgramFiles\NVCleanstall\NVCleanstall.exe") |
                   Where-Object { Test-Path $_ } | Select-Object -First 1
            if ($nvc) { Start-Process $nvc; Log '    > NVCleanstall aberto.' }
            return
        }
        $nip = Join-Path $pastaBase 'GPU\NVIDIA_Desempenho.nip'
        if (-not (Test-Path $nip)) { throw "arquivo não encontrado: $nip" }

        $npi = EncontrarProfileInspector
        if (-not $npi) {
            Log '    instalando NVIDIA Profile Inspector...'
            InstalarWinget ([pscustomobject]@{ nome = 'NVIDIA Profile Inspector'; tipo = 'winget'; id = 'Orbmu2k.nvidiaProfileInspector' })
            $npi = EncontrarProfileInspector
        }
        if (-not $npi) { throw 'NVIDIA Profile Inspector não encontrado.' }

        # -silentImport: sem janelas | -mergeImport: só altera os itens do arquivo
        $p = Start-Process -FilePath $npi -ArgumentList @("`"$nip`"", '-silentImport', '-mergeImport') -PassThru
        if (-not $p.WaitForExit(90000)) {
            try { $p.Kill() } catch {}
            throw 'o Profile Inspector não terminou em 90 s.'
        }
        Log '    perfil NVIDIA_Desempenho.nip aplicado (veja em Painel NVIDIA > Gerenciar configurações 3D).'
    }

    # --------------------------------------------------------------- ajustes
    $script:ReiniciarExplorer = $false

    function AplicarAjuste($aj) {
        $id = [string]$aj.id
        if ($aj.guia) { AbrirGuia ([string]$aj.guia); return }
        if ($aj.configuracaoWindows) {
            if ($aj.configuracaoWindows -notin @('ms-settings:startupapps','ms-settings:display-advanced','ms-settings:storagesense')) { throw 'Página de configuração não permitida.' }
            Start-Process ([string]$aj.configuracaoWindows) -ErrorAction Stop; return
        }
        if ($id -eq 'RelatorioBateria') {
            $arq = Join-Path (Split-Path $arquivoLog) ('bateria_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.html')
            $r = Executar 'powercfg.exe' @('/batteryreport','/output',$arq)
            if ($r.Codigo -ne 0 -or -not (Test-Path -LiteralPath $arq)) { throw 'Relatório de bateria indisponível neste equipamento.' }
            Log ('    relatório local: ' + $arq); Start-Process $arq; return
        }
        $generico = $false
        if ($id -eq 'Svc_BitLocker') {
            $cript = $true
            try { $cript = @(Get-BitLockerVolume -ErrorAction Stop | Where-Object { [string]$_.VolumeStatus -ne 'FullyDecrypted' }).Count -gt 0 } catch {}
            if ($cript) { throw 'há disco criptografado (ou não deu para confirmar que não há): o serviço do BitLocker foi mantido por segurança.' }
        }
        if ($aj.servicos) { foreach ($sv in $aj.servicos) { DefinirServico $sv 4 }; $generico = $true }
        if ($aj.escolha) {
            if ($null -eq $aj.valorEscolhido) { throw 'nenhuma opção escolhida (desmarque e marque o card de novo).' }
            Set-Reg $aj.escolha.c $aj.escolha.n $aj.valorEscolhido $aj.escolha.t
            Log "    $($aj.escolha.n) = $($aj.valorEscolhido)"
            $generico = $true
        }
        if ($aj.nip) {
            ImportarNip ([string]$aj.nip)
            if ($aj.nipReverter) { RegistrarAcao ('nip|' + [string]$aj.nipReverter) 1 }
            $generico = $true
        }
        if ($aj.registroGPU) {
            $chs = @(ChavesPlaca ([string]$aj.gpu))
            if (-not $chs.Count) { Log "    nenhum driver $($aj.gpu) instalado neste PC (instale o driver e aplique de novo)." }
            foreach ($ch in $chs) {
                foreach ($r in $aj.registroGPU) {
                    $alvo = $ch; if ($r.sub) { $alvo = "$ch\$($r.sub)" }
                    Set-Reg $alvo $r.n $r.v $r.t
                }
                Log "    aplicado em $(Split-Path $ch -Leaf): $((Get-ItemProperty -LiteralPath $ch -ErrorAction SilentlyContinue).DriverDesc)"
            }
            $generico = $true
        }
        if ($aj.tarefas) {
            foreach ($t in $aj.tarefas) {
                if ($t -like '*\*') {
                    $ip = $t.LastIndexOf('\')
                    $tks = @(Get-ScheduledTask -TaskPath $t.Substring(0, $ip + 1) -TaskName $t.Substring($ip + 1) -ErrorAction SilentlyContinue)
                } else { $tks = @(Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) }
                if (-not $tks.Count) { Log "    tarefa $t não existe neste Windows (ok)"; continue }
                foreach ($x in $tks) {
                    RegistrarAcao ('tarefa|' + $x.TaskPath + $x.TaskName) ([string]$x.State)
                    Disable-ScheduledTask -TaskPath $x.TaskPath -TaskName $x.TaskName -ErrorAction Stop | Out-Null
                    Log "    tarefa desativada: $($x.TaskName)"
                }
            }
            $generico = $true
        }
        if ($aj.appx -and @($aj.appx).Count -gt 0) {
            $nunca = 'Microsoft\.WindowsStore|StorePurchaseApp|DesktopAppInstaller|VCLibs|UI\.Xaml|Microsoft\.NET|Services\.Store|Microsoft\.MicrosoftEdge|WebView'
            foreach ($n in $aj.appx) {
                if ($n -match $nunca) { Log "    protegido (não removido): $n"; continue }
                $pk = @(Get-AppxPackage -AllUsers -Name $n -ErrorAction SilentlyContinue)
                if ($pk.Count) {
                    foreach ($x in $pk) {
                        if ($x.Name -match $nunca) { Log ('    pacote protegido: ' + $x.Name); continue }
                        try { $x | Remove-AppxPackage -AllUsers -ErrorAction Stop } catch { throw "Não foi possível remover $($x.Name) para todos os usuários: $($_.Exception.Message)" }
                    }
                    Log "    removido: $n"
                } else { Log "    $n não está instalado (ok)" }
                Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
                    Where-Object { $_.DisplayName -like $n -and $_.DisplayName -notmatch $nunca } |
                    Remove-AppxProvisionedPackage -Online -ErrorAction Stop | Out-Null
            }
            $generico = $true
        }
        if ($aj.registro) {
            foreach ($r in $aj.registro) {
                if (($r.c -like '*\CurrentControlSet\Services\*' -or $r.c -like '*\Control\WMI\Autologger\*') -and -not (Test-Path -LiteralPath $r.c)) { Log "    $(Split-Path $r.c -Leaf) não existe neste Windows (ok)"; continue }
                if ($r.t -eq 'del') {
                    RegistrarOriginal $r.c $r.n
                    if ((Get-Item -LiteralPath $r.c -ErrorAction Stop).GetValueNames() -contains $r.n) { Remove-ItemProperty -LiteralPath $r.c -Name $r.n -ErrorAction Stop }
                } else { Set-Reg $r.c $r.n $r.v $r.t }
            }
            $generico = $true
        }
        if ($aj.reiniciar) { $sync.Reiniciar = $true }
        if ($aj.explorer) { $script:ReiniciarExplorer = $true }
        if ($generico) { return }
        switch ($id) {
            'RestaurarPadrao' { RestaurarPadrao }
            'DesfazerAjuste'  { DesfazerAjuste $aj }
            'AtivarPlano'     { AtivarPlano $aj.plano }
            'Atlas_UsbSemSuspensao' {
                $esq = [regex]::Match(((powercfg /getactivescheme) -join ' '), '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}').Value
                $sub = '2a737441-1930-4402-8d77-b2bebba308a3'; $cfg = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'
                $hex = @([regex]::Matches(((powercfg /q $esq $sub $cfg) -join "`n"), '0x([0-9a-fA-F]{8})') | ForEach-Object { $_.Groups[1].Value })
                if ($hex.Count -lt 2) { throw 'este plano de energia não tem a opção de suspensão seletiva de USB.' }
                RegistrarAcao "powercfg|$esq|$sub|$cfg" ([Convert]::ToInt32($hex[$hex.Count - 2], 16))
                powercfg /setacvalueindex $esq $sub $cfg 0 | Out-Null
                powercfg /setactive $esq | Out-Null
                Log '    suspensão seletiva de USB desligada na tomada (plano ativo).'
            }
            'Atlas_EnergiaRede' {
                $chavesEco = @('*EEE', 'EEE', 'EEELinkAdvertisement', '*EEELinkAdvertisement', 'AdvancedEEE', 'EnableGreenEthernet', 'EeePhyEnable', 'GigaLite', 'ULPMode', '*ULPMode', 'PowerSavingMode', 'ReduceSpeedOnPowerDown', '*ReduceSpeedOnPowerDown', 'AutoDisableGigabit', '*AutoDisableGigabit', 'DMACoalescing', '*DMACoalescing', 'SipsEnabled', '*SipsEnabled')
                $orig = @(); $n = 0
                foreach ($p in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.MediaType -eq '802.3' } | Get-NetAdapterAdvancedProperty -ErrorAction SilentlyContinue | Where-Object { $chavesEco -contains $_.RegistryKeyword })) {
                    $atual = [string](@($p.RegistryValue)[0])
                    if ($atual -eq '0') { continue }
                    if ($p.ValidRegistryValues -and -not (@($p.ValidRegistryValues) -contains '0')) { continue }
                    RegistrarAcao ('nicenergia|' + $p.Name + '|' + $p.RegistryKeyword) @("$($p.Name)|$($p.RegistryKeyword)|$atual")
                    Set-NetAdapterAdvancedProperty -Name $p.Name -RegistryKeyword $p.RegistryKeyword -RegistryValue '0' -ErrorAction Stop
                    Log "    $($p.Name): $($p.DisplayName) desligado"; $n++
                }
                if (-not $n) { Log '    nenhuma opção de economia de energia ligada na placa de rede com fio (ok).' }
            }
            'W10_Objetos3D' {
                $chaves = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}',
                            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Explorer\MyComputer\NameSpace\{0DB7E03F-FC29-4DC6-9020-FF41B59E513A}')
                $existiam = @($chaves | Where-Object { Test-Path -LiteralPath $_ })
                RegistrarAcao 'objetos3d' $existiam
                foreach ($k in $existiam) { Remove-Item -LiteralPath $k -Recurse -Force -ErrorAction SilentlyContinue }
                if (-not $existiam.Count) { Log '    a pasta Objetos 3D já não aparece.' }
                $script:ReiniciarExplorer = $true
            }
            'NetFx3' {
                $f = Get-WindowsOptionalFeature -Online -FeatureName NetFx3 -ErrorAction Stop
                RegistrarAcao 'netfx3' ([string]$f.State)
                if ($f -and [string]$f.State -eq 'Enabled') { Log '    .NET 3.5 já estava ativo.' }
                else {
                    Log '    baixando e ativando o .NET 3.5 (pode levar alguns minutos)...'
                    $r = Executar 'DISM.exe' @('/Online', '/Enable-Feature', '/FeatureName:NetFx3', '/All', '/NoRestart')
                    if ($r.Codigo -ne 0 -and $r.Codigo -ne 3010) { throw "DISM retornou $($r.Codigo)" }
                }
            }
            'Exp_LimparRecentes' {
                $n = 0
                foreach ($pasta in @("$env:APPDATA\Microsoft\Windows\Recent", "$env:APPDATA\Microsoft\Windows\Recent\AutomaticDestinations", "$env:APPDATA\Microsoft\Windows\Recent\CustomDestinations")) {
                    Get-ChildItem -LiteralPath $pasta -File -Force -ErrorAction SilentlyContinue | ForEach-Object { try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; $n++ } catch {} }
                }
                $script:ReiniciarExplorer = $true
                Log "    $n item(ns) do histórico apagados."
            }
            'Deb_OneDrive' {
                Stop-Process -Name OneDrive -Force -ErrorAction SilentlyContinue
                $r = Executar 'winget.exe' @('uninstall', '--id', 'Microsoft.OneDrive', '-e', '--silent', '--accept-source-agreements', '--disable-interactivity')
                $setups = @("$env:SystemRoot\System32\OneDriveSetup.exe", "$env:SystemRoot\SysWOW64\OneDriveSetup.exe") +
                          @(Get-ChildItem "$env:LOCALAPPDATA\Microsoft\OneDrive" -Filter OneDriveSetup.exe -Recurse -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
                if ($CodigosOk -notcontains $r.Codigo) {
                    $s1 = $setups | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
                    if ($s1) { Start-Process -FilePath $s1 -ArgumentList '/uninstall' -Wait }
                }
                # tira o OneDrive do painel lateral do Explorador (volta com 'Voltar ajustes ao padrão')
                Set-Reg 'HKCU:\Software\Classes\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}' 'System.IsPinnedToNameSpaceTree' 0
                Set-Reg 'HKCU:\Software\Classes\Wow6432Node\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}' 'System.IsPinnedToNameSpaceTree' 0
                # política oficial: impede o OneDrive de se reinstalar/rodar (sai com 'Baixar de novo' ou 'Voltar ao padrão')
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC' 1
                $script:ReiniciarExplorer = $true
                Log '    OneDrive removido. Seus arquivos da nuvem continuam na conta Microsoft; os que estavam baixados ficam em C:\Users\<você>\OneDrive.'
            }
            'ReverterSessao'  { ReverterSessao $aj }
            'PontoRestauracao' {
                if ($aj.PSObject.Properties['reativar'] -and $aj.reativar) {
                    # Outro programa desligou a Restauração do Sistema. Volta ao padrão do Windows,
                    # com os valores atuais salvos (Voltar ajustes ao padrão desfaz).
                    Log '    Reativando a Restauração do Sistema (política e serviços de Cópias de Sombra)...'
                    $pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore'
                    foreach ($n in 'DisableSR', 'DisableConfig') {
                        $v = $null; try { $v = (Get-ItemProperty -LiteralPath $pol -Name $n -ErrorAction Stop).$n } catch {}
                        if ($null -ne $v -and [int]$v -ne 0) { Set-Reg $pol $n 0 }
                    }
                    foreach ($sv in 'VSS', 'swprv') {
                        $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$sv"
                        if ((Test-Path -LiteralPath $k) -and [int](Get-ItemProperty -LiteralPath $k -ErrorAction Stop).Start -eq 4) {
                            Set-Reg $k 'Start' 3
                            Set-Service -Name $sv -StartupType Manual -ErrorAction Stop
                        }
                    }
                }
                try { Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop }
                catch { throw "A proteção do disco $env:SystemDrive não pôde ser ligada: $($_.Exception.Message)" }
                Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0
                $antes = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue).Count
                $avisos = $null
                Checkpoint-Computer -Description 'Antes do Viega Post' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningVariable avisos -WarningAction SilentlyContinue
                $depois = @(Get-ComputerRestorePoint -ErrorAction SilentlyContinue).Count
                if ($depois -le $antes) { throw ('O Windows não criou o ponto de restauração. ' + (@($avisos) -join ' ')) }
                Log "    Ponto de restauração criado ($depois no total)."
            }
            'PlanoDesempenhoMaximo' {
                $atual = [regex]::Match(((powercfg /getactivescheme) -join ' '), '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}').Value
                RegistrarAcao 'plano' $atual
                $lista = (powercfg /list) -join "`n"
                $guid = $null
                $m = [regex]::Match($lista, '([0-9a-fA-F-]{36})\s+\((Ultimate Performance|Desempenho M.ximo)\)')
                if ($m.Success) { $guid = $m.Groups[1].Value }
                else {
                    $o = (powercfg -duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61) -join ' '
                    $m2 = [regex]::Match($o, '[0-9a-fA-F]{8}-[0-9a-fA-F-]{27}')
                    if ($m2.Success) { $guid = $m2.Value }
                }
                if ($guid) { powercfg -setactive $guid | Out-Null }
                else { powercfg -setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c | Out-Null; Log '    (Ultimate indisponível neste PC; usei Alto Desempenho)' }
            }
            'ModoJogo' {
                Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 1
                Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AllowAutoGameMode' 1
            }
            'HAGS' {
                Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 2
                $sync.Reiniciar = $true
            }
            'DesativarGameDVR' {
                Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0
            }
            'MouseSemAceleracao' {
                Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '0' 'String'
                Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '0' 'String'
                Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '0' 'String'
            }
            'AppsSegundoPlano' {
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BackgroundAppGlobalToggle' 0
            }
            'EfeitosVisuais' {
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0
                Set-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String'
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarAnimations' 0
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 3
                $script:ReiniciarExplorer = $true
            }
            'RemoverBloat' {
                $bloat = @(
                    'Clipchamp.Clipchamp', 'Microsoft.BingNews', 'Microsoft.BingWeather', 'Microsoft.BingSearch',
                    'Microsoft.GetHelp', 'Microsoft.Getstarted', 'Microsoft.MicrosoftSolitaireCollection',
                    'Microsoft.People', 'Microsoft.WindowsFeedbackHub', 'Microsoft.WindowsMaps',
                    'Microsoft.MixedReality.Portal', 'Microsoft.MicrosoftOfficeHub', 'Microsoft.SkypeApp',
                    'Microsoft.PowerAutomateDesktop', 'Microsoft.549981C3F5F10', 'Microsoft.ZuneVideo',
                    'Microsoft.Copilot', 'Microsoft.Windows.Ai.Copilot.Provider', 'MicrosoftTeams', 'MSTeams',
                    'Microsoft.MicrosoftStickyNotes.Promo', 'Microsoft.Microsoft3DViewer', 'Microsoft.Print3D'
                )
                # Nunca remover: Store, winget, Xbox/Game Bar e bibliotecas do sistema.
                $protegidos = 'Microsoft\.WindowsStore|Microsoft\.StorePurchaseApp|Microsoft\.DesktopAppInstaller|Microsoft\.Xbox|Microsoft\.GamingApp|Microsoft\.VCLibs|Microsoft\.UI\.Xaml|Microsoft\.NET|Microsoft\.Services\.Store'
                foreach ($n in $bloat) {
                    if ($n -match $protegidos) { Log "    protegido (não removido): $n"; continue }
                    $pk = Get-AppxPackage -AllUsers -Name $n -ErrorAction SilentlyContinue
                    if ($pk) {
                        $pk | Remove-AppxPackage -AllUsers -ErrorAction Stop
                        Log "    removido: $n"
                    }
                    Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue |
                        Where-Object DisplayName -eq $n |
                        Remove-AppxProvisionedPackage -Online -ErrorAction Stop | Out-Null
                }
                Log '    Microsoft Store e Instalador de Aplicativo mantidos.'
            }
            'Telemetria' {
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
                Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' 'AllowTelemetry' 0
                Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' 'DisabledByGroupPolicy' 1
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy' 'TailoredExperiencesWithDiagnosticDataEnabled' 0
                foreach ($s in 'DiagTrack', 'dmwappushservice') { DefinirServico $s 4 }
            }
            'BingIniciar' {
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 0
                Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1
                $script:ReiniciarExplorer = $true
            }
            'DicasSugestoes' {
                $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
                foreach ($v in 'SilentInstalledAppsEnabled', 'SystemPaneSuggestionsEnabled', 'SoftLandingEnabled',
                               'OemPreInstalledAppsEnabled', 'PreInstalledAppsEnabled', 'SubscribedContent-338388Enabled',
                               'SubscribedContent-338389Enabled', 'SubscribedContent-353694Enabled',
                               'SubscribedContent-353696Enabled', 'SubscribedContent-310093Enabled',
                               'SubscribedContent-338387Enabled', 'SubscribedContent-338393Enabled',
                               'RotatingLockScreenOverlayEnabled') {
                    Set-Reg $cdm $v 0
                }
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Start_IrisRecommendations' 0
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
                $script:ReiniciarExplorer = $true
            }
            'Widgets' {
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
                $script:ReiniciarExplorer = $true
            }
            'Recall' {
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'AllowRecallEnablement' 0
                Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'TurnOffSavingSnapshots' 1
                Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsAI' 'TurnOffSavingSnapshots' 1
            }
            'ExtensoesOcultos' {
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt' 0
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Hidden' 1
                $script:ReiniciarExplorer = $true
            }
            'CaminhosLongos' {
                Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' 'LongPathsEnabled' 1
            }
            'ModoDesenvolvedor' {
                Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' 'AllowDevelopmentWithoutDevLicense' 1
            }
            'WSL' {
                $r = Executar 'wsl.exe' @('--install', '--no-distribution')
                Log "    wsl --install terminou (código $($r.Codigo))."
                $sync.Reiniciar = $true
            }
            'FinalizarTarefa' {
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings' 'TaskbarEndTask' 1
                $script:ReiniciarExplorer = $true
            }
            'MenuClassico' {
                Set-Reg 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32' '(default)' '' 'String'
                $script:ReiniciarExplorer = $true
            }
            'ModoEscuro' {
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'AppsUseLightTheme' 0
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'SystemUsesLightTheme' 0
            }
            'PowerThrottling' {
                Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff' 1
            }
            'VMP_Desligar' {
                $r = Executar 'dism.exe' @('/online', '/disable-feature', '/featurename:VirtualMachinePlatform', '/norestart')
                Log "    DISM terminou (código $($r.Codigo))."
                if (@(0, 3010) -notcontains [int]$r.Codigo) { throw "O DISM não desativou a Plataforma de Máquina Virtual (código $($r.Codigo))." }
                $sync.Reiniciar = $true
            }
            'IntegridadeMemoria' {
                Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled' 0
                Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard' 'EnableVirtualizationBasedSecurity' 0
                $sync.Reiniciar = $true
            }
            'MenuRapido' {
                Set-Reg 'HKCU:\Control Panel\Desktop' 'MenuShowDelay' '0' 'String'
                Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseHoverTime' '100' 'String'
            }
            'SysMain' { DefinirServico 'SysMain' 4 }
            'PaginacaoAutomatica' {
                $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
                RegistrarOriginal 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'PagingFiles'
                RegistrarAcao 'paginacao' ([bool]$cs.AutomaticManagedPagefile)
                if (-not $cs.AutomaticManagedPagefile) {
                    $cs | Set-CimInstance -Property @{ AutomaticManagedPagefile = $true } -ErrorAction Stop
                    Log '    paginação estava manual/desligada: agora o Windows gerencia.'
                } else { Log '    já estava gerenciada pelo Windows.' }
            }
            'LimparTemporarios' {
                # Só arquivos com mais de 2 dias, fora de uso; não segue links/junções (Manutencao.psm1).
                Import-Module (Join-Path $pastaBase 'Manutencao\Manutencao.psm1') -Force
                $total = [int64]0; $pulados = 0
                foreach ($pasta in @($env:TEMP, (Join-Path $env:SystemRoot 'Temp'))) {
                    $r = Invoke-VMNOldFiles -Root $pasta -Days 2
                    $total += $r.Bytes; $pulados += $r.Pulados
                }
                Log ("    {0:N0} MB liberados; {1} arquivos recentes ou em uso mantidos." -f ($total / 1MB), $pulados)
            }
            'Atlas_Reservado' {
                $estadoReservado = [string](Get-WindowsReservedStorageState -Online -ErrorAction Stop).ReservedStorageState
                if ($estadoReservado -notin @('Enabled','Disabled')) { throw 'Estado do armazenamento reservado desconhecido.' }
                RegistrarAcao 'reservado' $estadoReservado
                $r = Executar 'DISM.exe' @('/Online', '/Set-ReservedStorageState', '/State:Disabled')
                if ($r.Codigo -ne 0) { throw "DISM retornou $($r.Codigo)." }
            }
            'InicializacaoRapida' {
                Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 0
            }
            'Hibernacao' {
                $hib = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -ErrorAction SilentlyContinue).HibernateEnabled
                RegistrarAcao 'hibernacao' $hib
                $r = Executar 'powercfg.exe' @('/hibernate', 'off')
                if ($r.Codigo -ne 0) { throw "powercfg retornou $($r.Codigo)" }
            }
            'DriversWU' {
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' 'ExcludeWUDriversInQualityUpdate' 1
            }
            'EntregaOtimizacao' {
                Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0
            }
            'TeclasAderentes' {
                Set-Reg 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '506' 'String'
                Set-Reg 'HKCU:\Control Panel\Accessibility\ToggleKeys' 'Flags' '58' 'String'
                Set-Reg 'HKCU:\Control Panel\Accessibility\Keyboard Response' 'Flags' '122' 'String'
            }
            'ExplorerEstePC' {
                Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'LaunchTo' 1
                $script:ReiniciarExplorer = $true
            }
            'ConfigGPU' {
                $gpus = @(DetectarGPUs)
                if ($gpus.Count -eq 0) { Log '    nenhuma placa NVIDIA/AMD/Intel detectada.'; return }
                foreach ($g in $gpus) {
                    Log "    detectada: $($g.Nome)  [$($g.Fabricante) - $($g.Tipo)]"
                    switch ("$($g.Fabricante)_$($g.Tipo)") {
                        'NVIDIA_Dedicada' {
                            if (Test-Path (Join-Path $env:SystemRoot 'System32\nvapi64.dll')) {
                                foreach ($x in @(@('NV_PerfilDesempenho', 'Desempenho'), @('NV_BaixaLatencia', 'Latencia'))) {
                                    $script:AjusteAtual = $x[0]
                                    ImportarNip "GPU\NVIDIA_$($x[1]).nip"
                                    RegistrarAcao "nip|GPU\NVIDIA_$($x[1])_Padrao.nip" 1
                                }
                                $script:AjusteAtual = 'ConfigGPU'
                            } else { ConfigurarNvidia }
                            AbrirGuia 'NVIDIA.txt'
                        }
                        'AMD_Dedicada'    { AbrirGuia 'AMD_Dedicada.txt' }
                        'AMD_Integrada'   { AbrirGuia 'AMD_Integrada.txt' }
                        'Intel_Dedicada'  { AbrirGuia 'Intel_Dedicada.txt' }
                        'Intel_Integrada' { AbrirGuia 'Intel_Integrada.txt' }
                    }
                }
                if (@($gpus | Where-Object Fabricante -ne 'NVIDIA').Count -gt 0) {
                    Log '    AMD/Intel: os painéis não têm importação oficial; vou abrir o guia com as opções certas.'
                }
                if (@($gpus | Where-Object Tipo -eq 'Integrada').Count -gt 0 -and @($gpus | Where-Object Tipo -eq 'Dedicada').Count -gt 0) {
                    Log '    PC com integrada + dedicada: monitor na dedicada e integrada desativada na BIOS libera RAM (veja o guia).'
                }
            }
            'OtimizacaoJanela' {
                $k = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
                $atual = (Get-ItemProperty -Path $k -Name 'DirectXUserGlobalSettings' -ErrorAction SilentlyContinue).DirectXUserGlobalSettings
                $mapa = [ordered]@{}
                if ($atual) {
                    foreach ($par in ($atual -split ';')) { if ($par -match '^(.+?)=(.*)$') { $mapa[$Matches[1]] = $Matches[2] } }
                }
                $mapa['SwapEffectUpgradeEnable'] = '1'
                $valor = ($mapa.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value);" }) -join ''
                Set-Reg $k 'DirectXUserGlobalSettings' $valor 'String'
            }
            default { throw "ajuste desconhecido: $id" }
        }
    }

    $script:BuildWin = 0
    try { $script:BuildWin = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber } catch {}
    function RodarAjuste($aj) {
        if ($aj.so -and $script:BuildWin -gt 0) {
            $eh10 = $script:BuildWin -lt 22000
            if (($aj.so -eq '11' -and $eh10) -or ($aj.so -eq '10' -and -not $eh10)) {
                Log "- $($aj.nome)"
                Log "  = pulado: só funciona no Windows $($aj.so)."
                Avancar
                return
            }
        }
        try {
            Log "- $($aj.nome)"
            $script:AjusteAtual = [string]$aj.id
            AplicarAjuste $aj
            $script:AjusteAtual = ''
            SalvarBackup
            SalvarSessao
            Log "  OK"
        } catch {
            Log "  x falhou: $($_.Exception.Message)"
            $sync.Falhas += $aj.nome
            if ($sync.Abortar) { throw }
        } finally {
            $script:AjusteAtual = ''
        }
        Avancar
    }

    # ================================================================ fluxo
    try {
        Log "===== VIEGA POST iniciado ====="

        # 1) Ponto de restauração primeiro, antes de mexer em qualquer coisa
        $restauro = $ajustes | Where-Object { $_.id -eq 'PontoRestauracao' }
        if ($restauro) { RodarAjuste $restauro; if ($sync.Falhas -contains $restauro.nome) { throw 'Ponto de restauração falhou. Execução interrompida antes dos demais itens.' } }

        # 2) Apps
        if ($itens.Count -gt 0) {
            Log "===== Instalando $($itens.Count) app(s) ====="
            # PWAs por último (dependem do Brave já instalado)
            $ordenados = @($itens | Where-Object { $_.tipo -ne 'pwa' }) + @($itens | Where-Object { $_.tipo -eq 'pwa' })
            $fabricanteCPU = ''
            try { $fabricanteCPU = (Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1).Manufacturer } catch {}
            foreach ($item in $ordenados) {
                Log "- $($item.nome)"
                if ($item.seCPU -and $fabricanteCPU -and ($fabricanteCPU -notmatch $item.seCPU)) {
                    Log "  = pulado: processador não é $($item.seCPU) ($fabricanteCPU)."
                    Avancar
                    continue
                }
                try {
                    switch ($item.tipo) {
                        'winget'  { InstalarWinget $item }
                        'msstore' { InstalarWinget $item }
                        'url'     { InstalarUrl $item }
                        'pagina'  { Start-Process $item.url; Log "  > página aberta no navegador." }
                        'pwa'     { CriarPwa $item }
                        default   { Log "  x tipo desconhecido: $($item.tipo)" }
                    }
                } catch {
                    Log "  x erro: $($_.Exception.Message)"
                    $sync.Falhas += $item.nome
                }
                Avancar
            }
        }

        # 3) Ajustes
        $resto = @($ajustes | Where-Object { $_.id -ne 'PontoRestauracao' })
        if ($resto.Count -gt 0) {
            Log "===== Aplicando $($resto.Count) ajuste(s) ====="
            foreach ($aj in $resto) { RodarAjuste $aj }
        }

        if ($script:ReiniciarExplorer) {
            Log 'Reiniciando o Explorer para aplicar os ajustes visuais...'
            Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
        }

        foreach ($g in $script:Guias) { Start-Process notepad.exe -ArgumentList "`"$g`"" }

        Log "===== Concluído ====="
        if ($sync.Falhas.Count -gt 0) { Log ("Falharam: " + ($sync.Falhas -join ', ')) }
        if ($script:BackupAtivo -and $script:Backup.Count -gt 0) { Log "Backup dos valores originais: $script:ArquivoBackup ($($script:Backup.Count) itens)" }
        Log "Log salvo em: $arquivoLog"
    } catch {
        $sync.Falhas += 'Execução interrompida'
        Log "ERRO GERAL: $($_.Exception.Message)"
    } finally {
        $sync.Terminou = $true
    }
}

# ===========================================================================
# INTERFACE (WPF) - identidade VIEGA POST
#   Obsidian #0A0E14 | Off-White #F5F7F9 | Viega Cyan #00F5D4 | Deep Teal #00C2A8
#   Graphite #1C2128 | Slate #8A8F98 | Success #2ECC71 | Warning #FFB020
# ===========================================================================
[xml]$XamlJanela = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="VIEGA POST" Width="1280" Height="820" MinWidth="1040" MinHeight="680"
        WindowStartupLocation="CenterScreen" Background="#0A0E14" Foreground="#F5F7F9"
        FontFamily="Segoe UI" FontSize="13" UseLayoutRounding="True" SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <SolidColorBrush x:Key="Obsidian" Color="#0A0E14"/>
    <SolidColorBrush x:Key="Painel"   Color="#0D1218"/>
    <SolidColorBrush x:Key="Graphite" Color="#1C2128"/>
    <SolidColorBrush x:Key="Borda"    Color="#262C35"/>
    <SolidColorBrush x:Key="BordaHover" Color="#3A424D"/>
    <SolidColorBrush x:Key="OffWhite" Color="#F5F7F9"/>
    <SolidColorBrush x:Key="Slate"    Color="#8A8F98"/>
    <SolidColorBrush x:Key="Cyan"     Color="#00F5D4"/>
    <SolidColorBrush x:Key="Teal"     Color="#00C2A8"/>
    <SolidColorBrush x:Key="CyanTint" Color="#1400F5D4"/>
    <SolidColorBrush x:Key="Success"  Color="#00F5D4"/>
    <SolidColorBrush x:Key="Warning"  Color="#FFB020"/>
    <FontFamily x:Key="FonteTitulo">Segoe UI</FontFamily>
    <FontFamily x:Key="FonteMono">Consolas</FontFamily>

    <!-- Botão principal (Viega Cyan) -->
    <Style x:Key="BtnPrimario" TargetType="Button">
      <Setter Property="Foreground" Value="#0A0E14"/>
      <Setter Property="Background" Value="{StaticResource Cyan}"/>
      <Setter Property="FontWeight" Value="Bold"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Height" Value="44"/>
      <Setter Property="Padding" Value="30,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="10" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{StaticResource Teal}"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.85"/></Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="b" Property="Background" Value="#232A33"/>
                <Setter Property="Foreground" Value="{StaticResource Slate}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Botão secundário (contorno) -->
    <Style x:Key="BtnFantasma" TargetType="Button">
      <Setter Property="Foreground" Value="{StaticResource OffWhite}"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="BorderBrush" Value="{StaticResource Borda}"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Padding" Value="14,0"/>
      <Setter Property="Margin" Value="8,0,0,0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="1" CornerRadius="8" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Cyan}"/>
                <Setter Property="Foreground" Value="{StaticResource Cyan}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Item do menu lateral -->
    <Style x:Key="Nav" TargetType="RadioButton">
      <Setter Property="Foreground" Value="#C9CDD3"/>
      <Setter Property="Margin" Value="0,2"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="b" Background="Transparent" CornerRadius="8" Padding="12,9">
              <Grid>
                <Border x:Name="barra" Width="3" CornerRadius="2" Background="{StaticResource Cyan}" HorizontalAlignment="Left"
                        Margin="-12,2,0,2" Visibility="Hidden"/>
                <ContentPresenter VerticalAlignment="Center"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="#141A22"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="b" Property="Background" Value="{StaticResource CyanTint}"/>
                <Setter TargetName="barra" Property="Visibility" Value="Visible"/>
                <Setter Property="Foreground" Value="{StaticResource Cyan}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Ferramenta no menu lateral -->
    <Style x:Key="NavAcao" TargetType="Button">
      <Setter Property="Foreground" Value="#C9CDD3"/>
      <Setter Property="Margin" Value="0,3"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="Transparent" BorderBrush="{StaticResource Borda}" BorderThickness="1" CornerRadius="8" Padding="12,8">
              <ContentPresenter/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Cyan}"/>
                <Setter Property="Foreground" Value="{StaticResource Cyan}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Card de app / ajuste -->
    <Style x:Key="Card" TargetType="CheckBox">
      <Setter Property="Foreground" Value="{StaticResource OffWhite}"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Border x:Name="b" Background="{StaticResource Graphite}" BorderBrush="{StaticResource Borda}"
                    BorderThickness="1" CornerRadius="10" Padding="14,11">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Border x:Name="caixa" Width="20" Height="20" CornerRadius="6" BorderThickness="1.5"
                        BorderBrush="{StaticResource BordaHover}" Background="Transparent"
                        VerticalAlignment="{TemplateBinding VerticalContentAlignment}" Margin="0,1,12,0">
                  <TextBlock x:Name="check" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11"
                             Foreground="#0A0E14" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
                </Border>
                <ContentPresenter Grid.Column="1" VerticalAlignment="Center"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{StaticResource BordaHover}"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Cyan}"/>
                <Setter TargetName="b" Property="Background" Value="#12262A"/>
                <Setter TargetName="caixa" Property="Background" Value="{StaticResource Cyan}"/>
                <Setter TargetName="caixa" Property="BorderBrush" Value="{StaticResource Cyan}"/>
                <Setter TargetName="check" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.55"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Chave liga/desliga -->
    <Style x:Key="Chave" TargetType="CheckBox">
      <Setter Property="Foreground" Value="#C9CDD3"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <StackPanel Orientation="Horizontal" Background="Transparent">
              <Border x:Name="trilho" Width="38" Height="22" CornerRadius="11" Background="#2A3038" VerticalAlignment="Center">
                <Ellipse x:Name="bola" Width="16" Height="16" Fill="{StaticResource OffWhite}" HorizontalAlignment="Left" Margin="3,0"/>
              </Border>
              <ContentPresenter Margin="10,0,0,0" VerticalAlignment="Center"/>
            </StackPanel>
            <ControlTemplate.Triggers>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="trilho" Property="Background" Value="{StaticResource Cyan}"/>
                <Setter TargetName="bola" Property="HorizontalAlignment" Value="Right"/>
                <Setter TargetName="bola" Property="Fill" Value="#0A0E14"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Barra de progresso fina -->
    <Style TargetType="ProgressBar">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid x:Name="PART_Track" Background="#161B22">
              <Border x:Name="PART_Indicator" Background="{StaticResource Cyan}" HorizontalAlignment="Left"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Barra de rolagem escura -->
    <Style x:Key="BotaoTrilho" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"/></ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="10"/>
      <Setter Property="MinWidth" Value="10"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Track x:Name="PART_Track" IsDirectionReversed="True">
              <Track.DecreaseRepeatButton>
                <RepeatButton Style="{StaticResource BotaoTrilho}" Command="ScrollBar.PageUpCommand"/>
              </Track.DecreaseRepeatButton>
              <Track.IncreaseRepeatButton>
                <RepeatButton Style="{StaticResource BotaoTrilho}" Command="ScrollBar.PageDownCommand"/>
              </Track.IncreaseRepeatButton>
              <Track.Thumb>
                <Thumb>
                  <Thumb.Template>
                    <ControlTemplate TargetType="Thumb">
                      <Border x:Name="t" Background="#2F3640" CornerRadius="4" Margin="2"/>
                      <ControlTemplate.Triggers>
                        <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="t" Property="Background" Value="#4A525E"/></Trigger>
                      </ControlTemplate.Triggers>
                    </ControlTemplate>
                  </Thumb.Template>
                </Thumb>
              </Track.Thumb>
            </Track>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Width" Value="Auto"/>
          <Setter Property="MinWidth" Value="0"/>
          <Setter Property="Height" Value="10"/>
          <Setter Property="Template">
            <Setter.Value>
              <ControlTemplate TargetType="ScrollBar">
                <Track x:Name="PART_Track">
                  <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource BotaoTrilho}" Command="ScrollBar.PageLeftCommand"/></Track.DecreaseRepeatButton>
                  <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource BotaoTrilho}" Command="ScrollBar.PageRightCommand"/></Track.IncreaseRepeatButton>
                  <Track.Thumb>
                    <Thumb>
                      <Thumb.Template>
                        <ControlTemplate TargetType="Thumb"><Border Background="#2F3640" CornerRadius="4" Margin="2"/></ControlTemplate>
                      </Thumb.Template>
                    </Thumb>
                  </Track.Thumb>
                </Track>
              </ControlTemplate>
            </Setter.Value>
          </Setter>
        </Trigger>
      </Style.Triggers>
    </Style>

    <!-- Dica (tooltip) escura -->
    <Style TargetType="ToolTip">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ToolTip">
            <Border Background="#1C2128" BorderBrush="#3A424D" BorderThickness="1" CornerRadius="8" Padding="12,9" MaxWidth="420">
              <ContentPresenter TextElement.Foreground="#F5F7F9" TextElement.FontSize="12.5"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <!-- Caixa de seleção padrão (as que não usam Card/Chave) -->
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{StaticResource OffWhite}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid Background="Transparent">
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Border x:Name="caixa" Width="20" Height="20" CornerRadius="6" BorderThickness="1.5" BorderBrush="{StaticResource BordaHover}" Background="Transparent" VerticalAlignment="Top" Margin="0,1,10,0">
                <TextBlock x:Name="check" Text="&#xE73E;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="#0A0E14" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
              </Border>
              <ContentPresenter Grid.Column="1" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="caixa" Property="BorderBrush" Value="{StaticResource Cyan}"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="caixa" Property="BorderBrush" Value="{StaticResource Cyan}"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="caixa" Property="Background" Value="{StaticResource Cyan}"/>
                <Setter TargetName="caixa" Property="BorderBrush" Value="{StaticResource Cyan}"/>
                <Setter TargetName="check" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.5"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Aba dentro de uma seção -->
    <Style x:Key="Aba" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{StaticResource Slate}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,2,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Grid Background="Transparent">
              <ContentPresenter Margin="12,9,12,11" VerticalAlignment="Center"/>
              <Border x:Name="sub" Height="2" VerticalAlignment="Bottom" Background="Transparent" CornerRadius="1"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter Property="Foreground" Value="{StaticResource OffWhite}"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter Property="Foreground" Value="{StaticResource OffWhite}"/>
                <Setter TargetName="sub" Property="Background" Value="{StaticResource Cyan}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Filtro em pílula -->
    <Style x:Key="Chip" TargetType="RadioButton">
      <Setter Property="Foreground" Value="#C9CDD3"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Margin" Value="6,0,0,0"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Border x:Name="b" BorderBrush="{StaticResource BordaHover}" BorderThickness="1" CornerRadius="14" Padding="12,5" Background="Transparent">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Cyan}"/></Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Cyan}"/>
                <Setter TargetName="b" Property="Background" Value="{StaticResource CyanTint}"/>
                <Setter Property="Foreground" Value="{StaticResource Cyan}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Botão-texto -->
    <Style x:Key="BtnLink" TargetType="Button">
      <Setter Property="Foreground" Value="#C9CDD3"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border Background="Transparent" Padding="10,8">
              <ContentPresenter VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter Property="Foreground" Value="{StaticResource Cyan}"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Card clicável (Ferramentas) -->
    <Style x:Key="CardBotao" TargetType="Button">
      <Setter Property="Foreground" Value="{StaticResource OffWhite}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="b" Background="{StaticResource Graphite}" BorderBrush="{StaticResource Borda}" BorderThickness="1" CornerRadius="12" Padding="20,18">
              <ContentPresenter HorizontalAlignment="Stretch"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Cyan}"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.45"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- Campo de busca -->
    <Style x:Key="Busca" TargetType="TextBox">
      <Setter Property="Foreground" Value="{StaticResource OffWhite}"/>
      <Setter Property="CaretBrush" Value="{StaticResource Cyan}"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Height" Value="36"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Border x:Name="b" Background="#10151C" BorderBrush="{StaticResource Borda}" BorderThickness="1" CornerRadius="8">
              <Grid>
                <TextBlock Text="&#xE721;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{StaticResource Slate}" VerticalAlignment="Center" Margin="12,0,0,0"/>
                <ScrollViewer x:Name="PART_ContentHost" Margin="34,0,8,0" VerticalAlignment="Center"/>
              </Grid>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{StaticResource BordaHover}"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Cyan}"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="256"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>

    <!-- ===== MENU LATERAL ===== -->
    <Border Grid.Column="0" Background="{StaticResource Painel}" BorderBrush="{StaticResource Graphite}" BorderThickness="0,0,1,0">
      <DockPanel Margin="18,24,18,18">
        <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="6,0,0,28">
          <Image x:Name="imgLogo" Width="46" Height="42" Stretch="Uniform" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel Margin="12,0,0,0" VerticalAlignment="Center">
            <TextBlock Text="VIEGA POST" FontFamily="{DynamicResource FonteTitulo}" FontWeight="Bold" FontSize="19" Foreground="{StaticResource Cyan}"/>
            <TextBlock Text="pós-formatação" FontFamily="{DynamicResource FonteMono}" FontSize="11" Foreground="{StaticResource Slate}" Margin="1,1,0,0"/>
          </StackPanel>
        </StackPanel>

        <StackPanel DockPanel.Dock="Bottom" Margin="6,16,0,0">
          <TextBlock Text="PLACA DE VÍDEO" FontFamily="{DynamicResource FonteMono}" FontSize="10.5" Foreground="{StaticResource Slate}"/>
          <TextBlock x:Name="txtGpu" TextWrapping="Wrap" FontSize="12" Foreground="#C9CDD3" Margin="0,4,0,12"/>
          <TextBlock x:Name="txtVersao" FontFamily="{DynamicResource FonteMono}" FontSize="10.5" Foreground="#4A525E"/>
        </StackPanel>

        <ScrollViewer VerticalScrollBarVisibility="Auto">
          <StackPanel x:Name="painelNav"/>
        </ScrollViewer>
      </DockPanel>
    </Border>

    <!-- ===== ÁREA PRINCIPAL ===== -->
    <Grid Grid.Column="1">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="*"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>

      <!-- Cabeçalho: título da seção, busca e abas -->
      <StackPanel Grid.Row="0" Margin="40,28,40,0">
        <DockPanel>
          <StackPanel x:Name="painelBusca" DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Bottom">
            <Button x:Name="btnMarcar" Content="Marcar todos" Style="{StaticResource BtnFantasma}"/>
            <Button x:Name="btnDesmarcar" Content="Desmarcar" Style="{StaticResource BtnFantasma}"/>
            <Grid Width="240" Margin="12,0,0,0">
              <TextBox x:Name="txtBusca" Style="{StaticResource Busca}" AutomationProperties.Name="Buscar nesta aba"/>
              <TextBlock x:Name="txtBuscaDica" Text="Buscar nesta aba" IsHitTestVisible="False" Margin="36,0,0,0" VerticalAlignment="Center" Foreground="{StaticResource Slate}" FontSize="12.5"/>
            </Grid>
          </StackPanel>
          <StackPanel>
            <TextBlock x:Name="txtTitulo" FontFamily="{DynamicResource FonteTitulo}" FontWeight="Bold" FontSize="28" Foreground="{StaticResource OffWhite}"/>
            <TextBlock x:Name="txtSub" FontSize="13" Foreground="{StaticResource Slate}" Margin="0,4,0,0" TextWrapping="Wrap"/>
          </StackPanel>
        </DockPanel>
        <DockPanel x:Name="linhaAbas" Margin="0,16,0,0">
          <StackPanel x:Name="painelFiltros" DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center" Margin="12,0,0,6"/>
          <ContentControl x:Name="abasHost"/>
        </DockPanel>
        <Border Height="1" Background="{StaticResource Graphite}" Margin="0,0,0,4"/>
      </StackPanel>

      <!-- Conteúdo -->
      <ScrollViewer x:Name="rolagem" Grid.Row="1" Margin="32,8,22,0" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
        <ContentControl x:Name="conteudo" Margin="0,0,8,16"/>
      </ScrollViewer>

      <!-- Barra de seleção: só aparece quando há algo marcado -->
      <Border x:Name="barraSelecao" Grid.Row="2" Visibility="Collapsed" Margin="40,8,40,12" Background="#161C25" BorderBrush="{StaticResource BordaHover}" BorderThickness="1" CornerRadius="12" Padding="20,10,10,10">
        <DockPanel>
          <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
            <CheckBox x:Name="chkPular" Style="{StaticResource Chave}" Content="Pular apps já instalados" IsChecked="True" Margin="0,0,18,0" VerticalAlignment="Center"/>
            <Button x:Name="btnLimpar" Content="Desmarcar tudo" Style="{StaticResource BtnFantasma}" Height="40" Margin="0,0,10,0"/>
            <Button x:Name="btnIniciar" Content="REVISAR E APLICAR" Style="{StaticResource BtnPrimario}"/>
          </StackPanel>
          <StackPanel VerticalAlignment="Center">
            <TextBlock x:Name="txtContagem" FontSize="14" FontWeight="SemiBold" Foreground="{StaticResource OffWhite}"/>
            <TextBlock x:Name="txtResumo" FontSize="12" Foreground="{StaticResource Slate}" Margin="0,2,0,0" TextWrapping="Wrap"/>
          </StackPanel>
        </DockPanel>
      </Border>

      <!-- Console: recolhido; abre sozinho quando algo roda -->
      <Border x:Name="consoleBorda" Grid.Row="3" Visibility="Collapsed" Margin="40,0,40,10" Background="#06090D" BorderBrush="{StaticResource Graphite}" BorderThickness="1" CornerRadius="10" Height="180">
        <ScrollViewer x:Name="rolagemLog" Margin="14,10,6,8" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel x:Name="painelLog" Margin="0,0,8,0"/>
        </ScrollViewer>
      </Border>

      <!-- Faixa de status -->
      <Border Grid.Row="4" Background="#06090D" BorderBrush="{StaticResource Graphite}" BorderThickness="0,1,0,0">
        <Grid>
          <ProgressBar x:Name="barra" Height="2" VerticalAlignment="Top" Minimum="0" Maximum="100" Value="0"/>
          <DockPanel Margin="40,0,24,0" Height="40">
            <Button x:Name="btnConsole" DockPanel.Dock="Right" Content="Mostrar console" Style="{StaticResource BtnLink}"/>
            <Button x:Name="btnAtualizar" DockPanel.Dock="Right" Visibility="Collapsed" Style="{StaticResource BtnLink}" Foreground="{StaticResource Cyan}" FontWeight="SemiBold" Margin="0,0,8,0"/>
            <TextBlock x:Name="txtStatus" Text="PRONTO" FontFamily="{DynamicResource FonteMono}" FontSize="11.5" Foreground="{StaticResource Cyan}" VerticalAlignment="Center" Margin="0,0,16,0"/>
            <TextBlock x:Name="txtUltima" FontFamily="{DynamicResource FonteMono}" FontSize="11.5" Foreground="{StaticResource Slate}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
          </DockPanel>
        </Grid>
      </Border>
    </Grid>
  </Grid>
</Window>
'@

$janela = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $XamlJanela))
function El([string]$nome) { $janela.FindName($nome) }
function Pincel([string]$chave) { $janela.FindResource($chave) }

$imgLogo = El 'imgLogo';   $painelNav = El 'painelNav'; $txtGpu = El 'txtGpu'; $txtVersao = El 'txtVersao'
$txtTitulo = El 'txtTitulo'; $txtSub = El 'txtSub';     $conteudo = El 'conteudo'; $rolagem = El 'rolagem'
$painelLog = El 'painelLog'; $rolagemLog = El 'rolagemLog'; $txtStatus = El 'txtStatus'
$barra = El 'barra'; $chkPular = El 'chkPular'; $txtContagem = El 'txtContagem'
$btnMarcar = El 'btnMarcar'; $btnDesmarcar = El 'btnDesmarcar'
$btnLimpar = El 'btnLimpar'; $btnIniciar = El 'btnIniciar'
$barraSelecao = El 'barraSelecao'; $txtResumo = El 'txtResumo'; $consoleBorda = El 'consoleBorda'
$txtUltima = El 'txtUltima'; $btnConsole = El 'btnConsole'; $btnAtualizar = El 'btnAtualizar'; $abasHost = El 'abasHost'; $linhaAbas = El 'linhaAbas'
$painelFiltros = El 'painelFiltros'; $painelBusca = El 'painelBusca'; $txtBusca = El 'txtBusca'; $txtBuscaDica = El 'txtBuscaDica'

# --- Fontes da marca (Sora + JetBrains Mono), com fallback para as do Windows
$pastaFontes = Join-Path $Assets 'fonts'
function CarregarFonte([string]$familia, [string]$reserva) {
    try {
        if (Test-Path (Join-Path $pastaFontes '*.ttf')) {
            $uri = New-Object System.Uri(($pastaFontes.TrimEnd('\') + '\'))
            return New-Object System.Windows.Media.FontFamily($uri, "./#$familia, $reserva")
        }
    } catch {}
    return New-Object System.Windows.Media.FontFamily($reserva)
}
$FonteTitulo = CarregarFonte 'Sora' 'Segoe UI'
$FonteMono   = CarregarFonte 'JetBrains Mono' 'Consolas'
$janela.Resources['FonteTitulo'] = $FonteTitulo.PSObject.BaseObject
$janela.Resources['FonteMono']   = $FonteMono.PSObject.BaseObject

# --- Logo e ícone
function CarregarImagem([string]$caminho) {
    if (-not (Test-Path $caminho)) { return $null }
    $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
    $bmp.BeginInit()
    $bmp.UriSource = New-Object System.Uri($caminho)
    $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $bmp.EndInit()
    $bmp.Freeze()
    return $bmp
}
$imgLogo.Source = CarregarImagem (Join-Path $Assets 'logo.png')
try { $janela.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create((New-Object System.Uri((Join-Path $Assets 'viega-post.ico')))) } catch {}

# --- Barra de título escura (Windows 10 20H1+ / Windows 11)
$janela.Add_SourceInitialized({
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($janela)).Handle
        $sim = 1;             [void][Nativo.Janela]::DwmSetWindowAttribute($hwnd, 20, [ref]$sim, 4)
        $cor = 0x00140E0A;    [void][Nativo.Janela]::DwmSetWindowAttribute($hwnd, 35, [ref]$cor, 4)   # legenda Obsidian (Win11)
        $txt = 0x00F9F7F5;    [void][Nativo.Janela]::DwmSetWindowAttribute($hwnd, 36, [ref]$txt, 4)   # texto Off-White (Win11)
    } catch {}
})

$txtVersao.Text = "v$VersaoApp  ·  by Viega"
try { $txtGpu.Text = (Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object Name) -join "`n" } catch { $txtGpu.Text = 'não detectada' }
$script:GpusPC = $null
try {
    $script:GpusPC = @(Get-CimInstance Win32_VideoController -ErrorAction Stop | Where-Object { $_.PNPDeviceID -match 'VEN_(10DE|1002|8086)' } | ForEach-Object {
        $fab = 'Intel'
        if ($_.PNPDeviceID -match 'VEN_10DE') { $fab = 'NVIDIA' } elseif ($_.PNPDeviceID -match 'VEN_1002') { $fab = 'AMD' }
        [pscustomobject]@{ Fabricante = $fab; Nome = [string]$_.Name }
    })
} catch {}

# ---------------------------------------------------------------------------
# Diálogo escuro no padrão da marca
# ---------------------------------------------------------------------------
function MostrarDialogo([string]$titulo, [string]$mensagem, [string[]]$botoes = @('OK'), [string]$tom = 'info') {
    $corTom = @{ info = '#00F5D4'; ok = '#2ECC71'; aviso = '#FFB020' }[$tom]
    if (-not $corTom) { $corTom = '#00F5D4' }
    [xml]$x = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize"
        SizeToContent="WidthAndHeight" ShowInTaskbar="False" FontFamily="Segoe UI" FontSize="13">
  <Border Background="#1C2128" BorderBrush="#2F3640" BorderThickness="1" CornerRadius="14" Margin="18" Padding="26,22" MinWidth="380" MaxWidth="560">
    <Border.Effect><DropShadowEffect BlurRadius="24" ShadowDepth="0" Opacity="0.6" Color="#000000"/></Border.Effect>
    <StackPanel>
      <StackPanel Orientation="Horizontal" Margin="0,0,0,12">
        <Border Width="4" Height="20" CornerRadius="2" Background="$corTom" Margin="0,0,10,0"/>
        <TextBlock x:Name="t" FontWeight="Bold" FontSize="17" Foreground="#F5F7F9" VerticalAlignment="Center"/>
      </StackPanel>
      <TextBlock x:Name="m" TextWrapping="Wrap" Foreground="#C9CDD3" LineHeight="20"/>
      <WrapPanel x:Name="bts" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,22,0,0"/>
    </StackPanel>
  </Border>
</Window>
"@
    $d = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
    ($d.FindName('t')).Text = $titulo
    ($d.FindName('t')).FontFamily = $FonteTitulo
    ($d.FindName('m')).Text = $mensagem
    $painelBts = $d.FindName('bts')
    $script:RespostaDialogo = $botoes[-1]
    for ($i = 0; $i -lt $botoes.Count; $i++) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $botoes[$i]
        $b.Tag = $botoes[$i]
        if ($i -eq $botoes.Count - 1) {
            $b.Style = $janela.FindResource('BtnPrimario'); $b.Height = 38; $b.Padding = New-Object System.Windows.Thickness(22, 0, 22, 0)
            $b.Margin = New-Object System.Windows.Thickness(10, 6, 0, 0)
        } else {
            $b.Style = $janela.FindResource('BtnFantasma'); $b.Height = 38; $b.Margin = New-Object System.Windows.Thickness(10, 6, 0, 0)
        }
        $b.Add_Click({ $script:RespostaDialogo = $this.Tag; [System.Windows.Window]::GetWindow($this).Close() })
        [void]$painelBts.Children.Add($b)
    }
    $d.Add_MouseLeftButtonDown({ try { $this.DragMove() } catch {} })
    if ($janela.IsVisible) { $d.Owner = $janela; $d.WindowStartupLocation = 'CenterOwner' } else { $d.WindowStartupLocation = 'CenterScreen' }
    [void]$d.ShowDialog()
    return $script:RespostaDialogo
}

# ---------------------------------------------------------------------------
# Utilitários visuais
# ---------------------------------------------------------------------------
function Cor([string]$hex) { New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($hex)) }
function Esp([double]$l, [double]$t, [double]$r, [double]$b) { New-Object System.Windows.Thickness($l, $t, $r, $b) }
function Glifo([int]$codigo, [double]$tamanho = 14, $cor = $null) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = [string][char]$codigo
    $t.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe MDL2 Assets')
    $t.FontSize = $tamanho
    if ($cor) { $t.Foreground = $cor }
    return $t
}
function NovoTexto([string]$texto, [double]$tamanho = 13, $cor = $null) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $texto
    $t.FontSize = $tamanho
    if ($cor) { $t.Foreground = $cor }
    return $t
}
function NovaGrade([string[]]$colunas) {
    $g = New-Object System.Windows.Controls.Grid
    $conv = New-Object System.Windows.GridLengthConverter
    foreach ($w in $colunas) {
        $c = New-Object System.Windows.Controls.ColumnDefinition
        $c.Width = $conv.ConvertFromString($w)
        [void]$g.ColumnDefinitions.Add($c)
    }
    return $g
}
function NaColuna($elemento, [int]$coluna) { [System.Windows.Controls.Grid]::SetColumn($elemento, $coluna); return $elemento }

# Versão do Windows (itens marcados como só 10 ou só 11)
$BuildWindows = 0
try { $BuildWindows = [int](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').CurrentBuildNumber } catch {}
$EhWin10 = ($BuildWindows -gt 0 -and $BuildWindows -lt 22000)
$NomeCPU = ''
$script:AchadosCheckup = @()
try { $NomeCPU = ([string](Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1).Name).Trim() } catch {}
Import-Module (Join-Path $Base 'Checkup\Checkup.psm1') -Force
function BloqueioHardware($obj) {
    if (-not $obj -or -not $obj.PSObject.Properties['bloquearSe']) { return $null }
    return (Test-VCKBloqueio $obj.bloquearSe $NomeCPU)
}
function SemPlaca($obj) {
    if (-not $obj -or -not $obj.gpu -or $null -eq $script:GpusPC) { return $false }
    return -not (@($script:GpusPC | Where-Object { $_.Fabricante -eq [string]$obj.gpu }).Count)
}
function IncompativelOS($obj) {
    if (BloqueioHardware $obj) { return $true }
    if (SemPlaca $obj) { return $true }
    if (-not $obj -or -not $obj.so -or $BuildWindows -eq 0) { return $false }
    return (($obj.so -eq '11' -and $EhWin10) -or ($obj.so -eq '10' -and -not $EhWin10))
}

# Agrupa mantendo a ordem em que os grupos aparecem (Group-Object pode reordenar)
function Agrupar($itens, [string]$prop) {
    $mapa = [ordered]@{}
    foreach ($i in @($itens)) {
        $k = [string]$i.$prop
        if (-not $mapa.Contains($k)) { $mapa[$k] = New-Object System.Collections.ArrayList }
        [void]$mapa[$k].Add($i)
    }
    foreach ($k in $mapa.Keys) { [pscustomobject]@{ Name = $k; Group = $mapa[$k]; Count = $mapa[$k].Count } }
}

# ---------------------------------------------------------------------------
# Estado
# ---------------------------------------------------------------------------
$IconesApps = @{
    'Essenciais' = 0xE774; 'Trabalho' = 0xE821; 'E-mail' = 0xE715; 'Games' = 0xE7FC
    'Drivers' = 0xE7F4; 'Utilitários' = 0xE90F; 'Mídia' = 0xE8D6
}
$Origem = @{ winget = 'winget'; msstore = 'Microsoft Store'; url = 'download do fornecedor'; pagina = 'abre página externa'; pwa = 'atalho web' }

$Paineis     = [ordered]@{}
$Caixas      = [ordered]@{}
$Selos       = @{}
$Subtitulos  = @{}
$Radios      = @{}
$AbasApps    = New-Object System.Collections.ArrayList
$AbasAjustes = New-Object System.Collections.ArrayList
$CardsPorId  = @{}
$AjustesPorId = [ordered]@{}
foreach ($a in $Catalogo.ajustes) { $AjustesPorId[[string]$a.id] = $a }
$script:CategoriaAtual = $null
$script:Sincronizando = $false
$script:Rodando = $false
$ArquivoBackup = Join-Path $env:ProgramData 'ViegaPost\backup-original.json'

# ---------------------------------------------------------------------------
# Menu lateral
# ---------------------------------------------------------------------------
# Seis seções no menu; cada seção tem abas no topo da página.
$Secoes = [ordered]@{}
$SecaoDe = @{}
$script:SecaoMontagem = ''
$script:Navegando = $false
function NovaSecao([string]$nome, [int]$codigo) {
    $rb = New-Object System.Windows.Controls.RadioButton
    $rb.GroupName = 'nav'
    $rb.Style = $janela.FindResource('Nav')
    $rb.Tag = $nome
    $rb.Margin = Esp 0 2 0 2
    $g = NovaGrade @('Auto', '*', 'Auto')
    $ic = Glifo $codigo 16
    $ic.VerticalAlignment = 'Center'; $ic.Width = 22
    $tx = NaColuna (NovoTexto $nome 14) 1
    $tx.Margin = Esp 12 0 8 0; $tx.VerticalAlignment = 'Center'
    $st = NaColuna (NovoTexto '' 11 (Pincel 'Cyan')) 2
    $st.FontFamily = $FonteMono; $st.VerticalAlignment = 'Center'
    [void]$g.Children.Add($ic); [void]$g.Children.Add($tx); [void]$g.Children.Add($st)
    $rb.Content = $g
    $rb.Add_Checked({ if (-not $script:Navegando) { AbrirSecao $this.Tag } })
    [void]$painelNav.Children.Add($rb)
    $abas = New-Object System.Windows.Controls.WrapPanel
    $Secoes[$nome] = @{ Radio = $rb; Abas = $abas; Cats = (New-Object System.Collections.ArrayList); Ultima = $null; Selo = $st }
}
function TituloSecao([string]$texto, [double]$topo = 16) { $script:SecaoMontagem = $texto }
function NovoItemNav([string]$nome, [int]$codigo, [string]$rotulo = '') {
    $sec = $script:SecaoMontagem
    if (-not $rotulo) { $rotulo = $nome }
    $rb = New-Object System.Windows.Controls.RadioButton
    $rb.GroupName = 'aba'
    $rb.Style = $janela.FindResource('Aba')
    $rb.Tag = $nome
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = 'Horizontal'
    $tx = NovoTexto $rotulo 13.5
    $tx.VerticalAlignment = 'Center'
    $st = NovoTexto '' 11 (Pincel 'Slate')
    $st.FontFamily = $FonteMono; $st.Margin = Esp 8 1 0 0; $st.VerticalAlignment = 'Center'
    [void]$sp.Children.Add($tx); [void]$sp.Children.Add($st)
    $rb.Content = $sp
    $rb.Add_Checked({ if (-not $script:Navegando) { MostrarCategoria $this.Tag } })
    [void]$Secoes[$sec].Abas.Children.Add($rb)
    [void]$Secoes[$sec].Cats.Add($nome)
    $SecaoDe[$nome] = $sec
    $Selos[$nome] = $st
    $Radios[$nome] = $rb
}

# Ferramentas viram cards numa página própria
$PainelFerramentas = New-Object System.Windows.Controls.WrapPanel
function NovaFerramenta([string]$texto, [int]$codigo) {
    $b = New-Object System.Windows.Controls.Button
    $b.Style = $janela.FindResource('CardBotao')
    $b.Width = 300; $b.Margin = Esp 8 8 8 8
    $sp = New-Object System.Windows.Controls.StackPanel
    $ic = Glifo $codigo 22 (Pincel 'Cyan')
    $ic.HorizontalAlignment = 'Left'; $ic.Margin = Esp 0 0 0 14
    $t1 = NovoTexto $texto 15
    $t1.FontWeight = 'SemiBold'; $t1.TextWrapping = 'Wrap'
    $t2 = NovoTexto '' 12 (Pincel 'Slate')
    $t2.TextWrapping = 'Wrap'; $t2.Margin = Esp 0 6 0 0; $t2.LineHeight = 17
    [void]$sp.Children.Add($ic); [void]$sp.Children.Add($t1); [void]$sp.Children.Add($t2)
    $b.Content = $sp
    [void]$PainelFerramentas.Children.Add($b)
    return @{ Botao = $b; Sub = $t2 }
}

# ---------------------------------------------------------------------------
# Cards
# ---------------------------------------------------------------------------
function NovoCardApp($item) {
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Style = $janela.FindResource('Card')
    $cb.Width = 262
    $cb.Margin = Esp 8 8 8 8
    $cb.IsChecked = [bool]$item.padrao
    $cb.Tag = $item
    $sp = New-Object System.Windows.Controls.StackPanel
    $t1 = NovoTexto $item.nome 13.5 (Pincel 'OffWhite')
    $t1.FontWeight = 'SemiBold'; $t1.TextTrimming = 'CharacterEllipsis'
    $sub = $Origem[[string]$item.tipo]
    if ($item.seCPU) { $sub += " · só $($item.seCPU)" }
    $t2 = NovoTexto $sub 11 (Pincel 'Slate')
    $t2.FontFamily = $FonteMono; $t2.Margin = Esp 0 3 0 0
    [void]$sp.Children.Add($t1); [void]$sp.Children.Add($t2)
    $cb.Content = $sp
    $dica = @()
    if ($item.obs) { $dica += $item.obs }
    if ($item.id) { $dica += "ID: $($item.id)" } elseif ($item.url) { $dica += $item.url }
    if ($dica.Count) { $cb.ToolTip = ($dica -join "`n`n") }
    RegistrarCardApp $cb
    return $cb
}

function NovoCardAppDetalhado($item) {
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Style = $janela.FindResource('Card')
    $cb.Width = 416
    $cb.Margin = Esp 8 8 8 8
    $cb.VerticalContentAlignment = 'Top'
    $cb.IsChecked = [bool]$item.padrao
    $cb.Tag = $item
    $sp = New-Object System.Windows.Controls.StackPanel
    $t1 = NovoTexto $item.nome 14 (Pincel 'OffWhite')
    $t1.FontWeight = 'SemiBold'; $t1.TextWrapping = 'Wrap'
    [void]$sp.Children.Add($t1)
    $selos = New-Object System.Windows.Controls.WrapPanel
    $selos.Margin = Esp 0 8 0 0
    [void]$selos.Children.Add((NovoSelo ($Origem[[string]$item.tipo]).ToUpper() 'neutro'))
    if ($item.preco) {
        $tp = 'ok'; if ($item.preco -match 'Pago') { $tp = 'aviso' }
        [void]$selos.Children.Add((NovoSelo ([string]$item.preco).ToUpper() $tp))
    }
    if ($item.risco -eq 'alto') { [void]$selos.Children.Add((NovoSelo 'RISCO ALTO' 'perigo')) }
    if ($item.seCPU) { [void]$selos.Children.Add((NovoSelo "SÓ PROCESSADOR $(([string]$item.seCPU).ToUpper())" 'info')) }
    if ($item.atalho) { [void]$selos.Children.Add((NovoSelo 'ATALHO NO INICIAR' 'info')) }
    [void]$sp.Children.Add($selos)
    if ($item.desc) {
        $t2 = NovoTexto $item.desc 12 (Cor '#AEB3BB')
        $t2.TextWrapping = 'Wrap'; $t2.Margin = Esp 0 2 0 0; $t2.LineHeight = 17
        [void]$sp.Children.Add($t2)
    }
    if ($item.comoUsar) {
        $tc = NovoTexto 'COMO USAR' 10.5 (Pincel 'Cyan')
        $tc.FontFamily = $FonteMono; $tc.Margin = Esp 0 10 0 2
        [void]$sp.Children.Add($tc)
        $i = 1
        foreach ($passo in $item.comoUsar) {
            $g = NovaGrade @('Auto', '*')
            $g.Margin = Esp 0 3 0 0
            $n = NovoTexto "$i." 12 (Pincel 'Cyan'); $n.FontFamily = $FonteMono; $n.Margin = Esp 0 0 8 0; $n.VerticalAlignment = 'Top'
            $tp2 = NaColuna (NovoTexto $passo 12 (Cor '#C9CDD3')) 1
            $tp2.TextWrapping = 'Wrap'; $tp2.LineHeight = 17
            [void]$g.Children.Add($n); [void]$g.Children.Add($tp2)
            [void]$sp.Children.Add($g)
            $i++
        }
    }
    if ($item.atencao) { [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Atenção: ' $item.atencao)) }
    foreach ($campo in @(@('recomendado','Recomendado: '), @('evitar','Evite se: '), @('impacto','Impacto: '), @('risco','Risco: '), @('obsReverter','Desfazer: '))) {
        if ($item.($campo[0])) { [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Slate') $campo[1] ([string]$item.($campo[0])))) }
    }
    $cb.Content = $sp
    RegistrarCardApp $cb
    return $cb
}

function NovoCardPlano($pl) {
    $b = New-Object System.Windows.Controls.Border
    $b.Background = Pincel 'Graphite'
    $b.BorderBrush = Pincel 'Borda'; $b.BorderThickness = Esp 1 1 1 1
    $b.CornerRadius = New-Object System.Windows.CornerRadius(10)
    $b.Padding = Esp 16 12 16 14
    $b.Margin = Esp 8 8 8 8
    $b.Width = 416
    $sp = New-Object System.Windows.Controls.StackPanel
    $t1 = NovoTexto $pl.nome 14 (Pincel 'OffWhite')
    $t1.FontWeight = 'SemiBold'; $t1.TextWrapping = 'Wrap'
    $tf = NovoTexto ("por " + $pl.fonte) 11 (Pincel 'Slate'); $tf.FontFamily = $FonteMono; $tf.Margin = Esp 0 2 0 0
    [void]$sp.Children.Add($t1); [void]$sp.Children.Add($tf)
    $selos = New-Object System.Windows.Controls.WrapPanel
    $selos.Margin = Esp 0 8 0 0
    switch ([string]$pl.nivel) {
        'seguro'      { [void]$selos.Children.Add((NovoSelo 'ORIGINAL DO WINDOWS' 'ok')) }
        'recomendado' { [void]$selos.Children.Add((NovoSelo 'AVALIAR NO SEU PC' 'info')) }
        'agressivo'   { [void]$selos.Children.Add((NovoSelo 'AGRESSIVO' 'aviso')) }
        'extremo'     { [void]$selos.Children.Add((NovoSelo 'EXTREMO' 'perigo')) }
    }
    [void]$sp.Children.Add($selos)
    $td = NovoTexto $pl.desc 12 (Cor '#AEB3BB'); $td.TextWrapping = 'Wrap'; $td.LineHeight = 17; $td.Margin = Esp 0 2 0 4
    [void]$sp.Children.Add($td)
    foreach ($pt in $pl.pontos) {
        $tp = NovoTexto ("•  " + $pt) 11.5 (Cor '#C9CDD3'); $tp.TextWrapping = 'Wrap'; $tp.Margin = Esp 0 2 0 0
        [void]$sp.Children.Add($tp)
    }
    foreach ($al in $pl.alertas) { [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Atenção: ' $al)) }
    if ($pl.recomendado) { [void]$sp.Children.Add((LinhaAviso 0xE73E (Pincel 'Success') 'Recomendado: ' $pl.recomendado)) }
    if ($pl.evitar)      { [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Evite se: ' $pl.evitar)) }
    [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Slate') 'Impacto / risco: ' 'Sem ganho universal; consumo, temperatura e bateria podem piorar. Compare com o plano atual.'))
    [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Slate') 'Desfazer: ' 'Voltar ajustes ao padrão restaura o plano ativo original registrado; planos importados continuam disponíveis.'))
    $acoes = New-Object System.Windows.Controls.WrapPanel
    $acoes.Margin = Esp 0 12 0 0
    [void]$acoes.Children.Add((NovoBotaoAcao 'Ativar este plano' 0xE945 $pl 'plano'))
    [void]$sp.Children.Add($acoes)
    $b.Child = $sp
    return $b
}

function NomePlanoAtual {
    try {
        $o = (powercfg /getactivescheme) -join ' '
        $m = [regex]::Match($o, '\(([^)]+)\)')
        if ($m.Success) { return $m.Groups[1].Value }
    } catch {}
    return 'desconhecido'
}

function NovoSelo([string]$texto, [string]$tipo) {
    $b = New-Object System.Windows.Controls.Border
    $b.CornerRadius = New-Object System.Windows.CornerRadius(5)
    $b.Padding = Esp 7 2 7 2
    $b.Margin = Esp 0 0 6 6
    $b.BorderThickness = Esp 1 1 1 1
    $t = NovoTexto $texto 10
    $t.FontFamily = $FonteMono
    switch ($tipo) {
        'info'   { $b.BorderBrush = Cor '#5500F5D4'; $b.Background = Cor '#1400F5D4'; $t.Foreground = Pincel 'Cyan' }
        'ok'     { $b.BorderBrush = Cor '#552ECC71'; $b.Background = Cor '#142ECC71'; $t.Foreground = Pincel 'Success' }
        'aviso'  { $b.BorderBrush = Cor '#66FFB020'; $b.Background = Cor '#14FFB020'; $t.Foreground = Pincel 'Warning' }
        'perigo' { $b.BorderBrush = Pincel 'Warning'; $b.Background = Pincel 'Warning'; $t.Foreground = Pincel 'Obsidian'; $t.FontWeight = 'Bold' }
        default  { $b.BorderBrush = Cor '#3A424D'; $b.Background = [System.Windows.Media.Brushes]::Transparent; $t.Foreground = Pincel 'Slate' }
    }
    $b.Child = $t
    return $b
}

function LinhaAviso([int]$glifo, $cor, [string]$rotulo, [string]$texto) {
    $g = NovaGrade @('Auto', '*')
    $g.Margin = Esp 0 6 0 0
    $ic = Glifo $glifo 12 $cor
    $ic.Margin = Esp 0 2 8 0; $ic.VerticalAlignment = 'Top'
    $tb = NaColuna (New-Object System.Windows.Controls.TextBlock) 1
    $tb.TextWrapping = 'Wrap'; $tb.FontSize = 12; $tb.LineHeight = 17
    $r1 = New-Object System.Windows.Documents.Run($rotulo)
    $r1.Foreground = $cor; $r1.FontWeight = 'SemiBold'
    $r2 = New-Object System.Windows.Documents.Run($texto)
    $r2.Foreground = Cor '#C9CDD3'
    [void]$tb.Inlines.Add($r1); [void]$tb.Inlines.Add($r2)
    [void]$g.Children.Add($ic); [void]$g.Children.Add($tb)
    return $g
}

$BotoesAcao = New-Object System.Collections.ArrayList
function NovoBotaoAcao([string]$texto, [int]$glifo, $aj, [string]$acao) {
    $b = New-Object System.Windows.Controls.Button
    $b.Style = $janela.FindResource('BtnFantasma')
    $b.Height = 28; $b.FontSize = 11.5
    $b.Padding = Esp 10 0 12 0
    $b.Margin = Esp 0 0 8 0
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = 'Horizontal'
    $ic = Glifo $glifo 11
    $ic.Margin = Esp 0 1 7 0; $ic.VerticalAlignment = 'Center'
    $tx = NovoTexto $texto 11.5
    $tx.VerticalAlignment = 'Center'
    [void]$sp.Children.Add($ic); [void]$sp.Children.Add($tx)
    $b.Content = $sp
    $b.Tag = @{ Ajuste = $aj; Acao = $acao }
    $b.Add_Click({ ExecutarAcaoCard $this.Tag.Ajuste $this.Tag.Acao })
    [void]$BotoesAcao.Add($b)
    return $b
}

function PedidoDesfazer($aj) {
    [pscustomobject]@{
        id = 'DesfazerAjuste'; nome = "Desfazer: $($aj.nome)"; alvo = [string]$aj.id
        alvoPadrao = $aj.padraoWindows; reiniciar = [bool]($aj.reiniciar -or $aj.servicos)
    }
}

function ExecutarAcaoCard($aj, [string]$acao) {
    if ($script:Rodando) { return }
    if ($acao -eq 'plano') {
        $texto = "Vou ativar o plano de energia:`n`n$($aj.nome)"
        if ($aj.alertas) { $texto += "`n`nAtenção:`n- " + (@($aj.alertas) -join "`n- ") }
        $texto += "`n`nO plano atual fica salvo: use ""Voltar ajustes ao padrão"" para restaurar o plano anterior. Selecionar Equilibrado apenas ativa esse outro plano."
        $tom = 'info'; if ($aj.nivel -eq 'extremo') { $tom = 'aviso' }
        if ((MostrarDialogo 'Ativar plano de energia?' $texto @('Cancelar', 'Ativar') $tom) -eq 'Ativar') {
            IniciarExecucao @() @([pscustomobject]@{ id = 'AtivarPlano'; nome = "Ativar plano: $($aj.nome)"; plano = $aj })
        }
        return
    }
    if ($acao -eq 'desfazer') {
        $texto = "Vou devolver só este item ao estado anterior:`n`n$($aj.nome)"
        if ($aj.servicos) { $texto += "`n`nServiços: " + ($aj.servicos -join ', ') + "`nSó serão restaurados os originais salvos. Sem backup, nenhum padrão será forçado." }
        if ($aj.appx) { $texto += "`n`nApps removidos não voltam por aqui: use ""Baixar de novo"" no card." }
        if ((MostrarDialogo 'Desfazer este item?' $texto @('Cancelar', 'Desfazer')) -eq 'Desfazer') {
            foreach ($c in $CardsPorId[[string]$aj.id]) { $c.IsChecked = $false }
            IniciarExecucao @() @(PedidoDesfazer $aj)
        }
    } else {
        $apps = @($aj.reinstalar | ForEach-Object {
            $tipoR = 'msstore'; if ($_.tipo) { $tipoR = [string]$_.tipo }
            [pscustomobject]@{ nome = $_.nome; tipo = $tipoR; id = $_.id; url = $_.url }
        })
        $texto = "Vou baixar de novo (Microsoft Store / winget):`n`n- " + (($apps | ForEach-Object { $_.nome }) -join "`n- ")
        $ajs = @()
        if ($aj.servicos -or $aj.registro -or $aj.id -eq 'Deb_OneDrive') {
            $texto += "`n`nE também reativar o que este item tinha desligado, para tudo funcionar."
            $ajs = @(PedidoDesfazer $aj)
            foreach ($c in $CardsPorId[[string]$aj.id]) { $c.IsChecked = $false }
        }
        $texto += "`n`nNão precisa entrar na conta da Store: o winget baixa direto."
        if ((MostrarDialogo 'Baixar de novo?' $texto @('Cancelar', 'Baixar')) -eq 'Baixar') { IniciarExecucao $apps $ajs }
    }
}

# Apps instalados (lido uma vez, para a aba Debloat)
$script:AppxInstalados = $null
function EstaInstalado($aj) {
    if ($aj.id -eq 'Deb_OneDrive') {
        return [bool](@("$env:LOCALAPPDATA\Microsoft\OneDrive\OneDrive.exe", "$env:ProgramFiles\Microsoft OneDrive\OneDrive.exe", "${env:ProgramFiles(x86)}\Microsoft OneDrive\OneDrive.exe") | Where-Object { Test-Path $_ })
    }
    if (-not $aj.appx) { return $null }
    if ($null -eq $script:AppxInstalados) {
        try { $script:AppxInstalados = @(Get-AppxPackage -AllUsers -ErrorAction Stop | ForEach-Object { $_.Name }) } catch { $script:AppxInstalados = @() }
    }
    if ($script:AppxInstalados.Count -eq 0) { return $null }
    foreach ($n in $aj.appx) { if (@($script:AppxInstalados | Where-Object { $_ -like $n }).Count) { return $true } }
    return $false
}

function NovoCardAjuste($aj) {
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Style = $janela.FindResource('Card')
    $cb.Width = 416
    $cb.Margin = Esp 8 8 8 8
    $cb.VerticalContentAlignment = 'Top'
    $cb.Tag = $aj
    $cb.IsChecked = [bool]$aj.padrao

    $sp = New-Object System.Windows.Controls.StackPanel
    $t1 = NovoTexto $aj.nome 14 (Pincel 'OffWhite')
    $t1.FontWeight = 'SemiBold'; $t1.TextWrapping = 'Wrap'
    [void]$sp.Children.Add($t1)
    if ($aj.desc) {
        $t2 = NovoTexto $aj.desc 12 (Cor '#AEB3BB')
        $t2.TextWrapping = 'Wrap'; $t2.Margin = Esp 0 4 0 0; $t2.LineHeight = 17
        [void]$sp.Children.Add($t2)
    }

    $selos = New-Object System.Windows.Controls.WrapPanel
    $selos.Margin = Esp 0 10 0 0
    if ([string]$aj.impacto -eq 'nenhum') { [void]$selos.Children.Add((NovoSelo 'SEM GANHO DE DESEMPENHO' 'neutro')) }
    elseif ($aj.impacto) { [void]$selos.Children.Add((NovoSelo ("IMPACTO " + ([string]$aj.impacto).ToUpper()) 'info')) }
    switch ([string]$aj.risco) {
        'médio' { [void]$selos.Children.Add((NovoSelo 'RISCO MÉDIO' 'aviso')) }
        'alto'  { [void]$selos.Children.Add((NovoSelo 'RISCO ALTO' 'perigo')) }
        'baixo' { [void]$selos.Children.Add((NovoSelo 'RISCO BAIXO' 'neutro')) }
        default { [void]$selos.Children.Add((NovoSelo 'RISCO NÃO AVALIADO' 'aviso')) }
    }
    if ($aj.reiniciar) { [void]$selos.Children.Add((NovoSelo 'REINICIAR' 'neutro')) }
    if ($aj.jaParado) { [void]$selos.Children.Add((NovoSelo 'JÁ VEM PARADO: GARANTIA' 'neutro')) }
    if ($aj.acaoUnica) { [void]$selos.Children.Add((NovoSelo 'AÇÃO ÚNICA' 'neutro')) }
    elseif ($aj.reinstalar -and $aj.aba -eq 'Debloat') { [void]$selos.Children.Add((NovoSelo 'REINSTALÁVEL' 'ok')) }
    elseif ($aj.reversivel -eq $false) { [void]$selos.Children.Add((NovoSelo 'SEM VOLTA' 'aviso')) }
    elseif ($aj.reversivel -eq $true) { [void]$selos.Children.Add((NovoSelo 'TEM VOLTA' 'neutro')) }
    if ($aj.aba -eq 'Debloat') {
        $inst = EstaInstalado $aj
        if ($inst -eq $true) { [void]$selos.Children.Add((NovoSelo 'INSTALADO' 'info')) }
        elseif ($inst -eq $false) { [void]$selos.Children.Add((NovoSelo 'NÃO ESTÁ NO PC' 'neutro')) }
    }
    if ($aj.aba -eq 'Atlas' -or $aj.atlas) { [void]$selos.Children.Add((NovoSelo 'ATLAS' 'info')) }
    $motivoBloq = BloqueioHardware $aj
    if ($motivoBloq) { [void]$selos.Children.Add((NovoSelo 'NÃO USE NESTE PROCESSADOR' 'perigo')); $cb.IsEnabled = $false; $cb.IsChecked = $false; $cb.ToolTip = $motivoBloq }
    if (SemPlaca $aj) { [void]$selos.Children.Add((NovoSelo "SEM PLACA $(([string]$aj.gpu).ToUpper()) NESTE PC" 'aviso')); $cb.IsEnabled = $false; $cb.ToolTip = "Este PC não tem placa $($aj.gpu)." }
    elseif ($aj.gpu) { [void]$selos.Children.Add((NovoSelo "SÓ $(([string]$aj.gpu).ToUpper())" 'neutro')) }
    if ($aj.so) {
        if (IncompativelOS $aj) { [void]$selos.Children.Add((NovoSelo "SÓ WINDOWS $($aj.so)" 'aviso')); $cb.IsEnabled = $false; $cb.ToolTip = "Não se aplica a este Windows (build $BuildWindows)." }
        else { [void]$selos.Children.Add((NovoSelo "WINDOWS $($aj.so)" 'neutro')) }
    }
    if ($aj.fonte -eq 'Windows10Debloater') { [void]$selos.Children.Add((NovoSelo 'W10 DEBLOATER' 'neutro')) }
    elseif ($aj.fonte -eq 'Win11Debloat') { [void]$selos.Children.Add((NovoSelo 'WIN11DEBLOAT' 'neutro')) }
    elseif ($aj.fonte -like 'Optimizer*' -or $aj.fonte -like '*optimizerDuck*') { [void]$selos.Children.Add((NovoSelo (([string]$aj.fonte) -replace ' \(hellzerg\)', '').ToUpper() 'neutro')) }
    [void]$sp.Children.Add($selos)

    if ($aj.recomendado) { [void]$sp.Children.Add((LinhaAviso 0xE73E (Pincel 'Success') 'Recomendado: ' $aj.recomendado)) }
    if ($aj.evitar)      { [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Evite se: ' $aj.evitar)) }
    if ($motivoBloq)     { [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Bloqueado neste PC: ' $motivoBloq)) }
    if ($aj.evidencia) { [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Slate') 'Evidência: ' $aj.evidencia)) }
    if ($aj.obsReverter) { [void]$sp.Children.Add((LinhaAviso 0xE7A7 (Pincel 'Slate') 'Para desfazer: ' $aj.obsReverter)) }

    # Ações do card: desfazer só este item / baixar de novo o que foi removido
    $acoes = New-Object System.Windows.Controls.WrapPanel
    $acoes.Margin = Esp 0 10 0 0
    $podeDesfazer = [bool]$aj.servicos -or ((-not $aj.acaoUnica) -and $aj.reversivel -ne $false -and -not ($aj.appx -and -not $aj.registro -and -not $aj.tarefas))
    if ($podeDesfazer) {
        $rot = 'Desfazer este item'
        if ($aj.servicos) { $rot = 'Reativar serviço' }
        [void]$acoes.Children.Add((NovoBotaoAcao $rot 0xE7A7 $aj 'desfazer'))
    }
    if ($aj.reinstalar) { [void]$acoes.Children.Add((NovoBotaoAcao 'Baixar de novo' 0xE896 $aj 'reinstalar')) }
    if ($acoes.Children.Count -gt 0) { [void]$sp.Children.Add($acoes) }
    $cb.Content = $sp

    if ($aj.escolha) {
        $cb.Add_Checked({
            if ($script:Sincronizando) { return }
            $e = $this.Tag.escolha
            $bot = @('Cancelar') + @($e.opcoes | ForEach-Object { [string]$_.rotulo })
            $r = MostrarDialogo $this.Tag.nome ([string]$e.texto) $bot
            $op = @($e.opcoes | Where-Object { $_.rotulo -eq $r })[0]
            if (-not $op) { $this.IsChecked = $false; return }
            $this.Tag | Add-Member -NotePropertyName valorEscolhido -NotePropertyValue $op.v -Force
        })
    }
    $cb.Add_Checked({ SincronizarId $this })
    $cb.Add_Unchecked({ SincronizarId $this })
    $id = [string]$aj.id
    if (-not $CardsPorId.ContainsKey($id)) { $CardsPorId[$id] = New-Object System.Collections.ArrayList }
    [void]$CardsPorId[$id].Add($cb)
    return $cb
}

# O mesmo ajuste pode aparecer em mais de uma aba: todos os cards ficam iguais
function ChaveApp($item) { if ($item.id) { return "app|$($item.id)" } return "app|$($item.url)|$($item.nome)" }
function RegistrarCardApp($cb) {
    $k = ChaveApp $cb.Tag
    if (-not $CardsPorId.ContainsKey($k)) { $CardsPorId[$k] = New-Object System.Collections.ArrayList }
    [void]$CardsPorId[$k].Add($cb)
    $cb.Add_Checked({ SincronizarId $this })
    $cb.Add_Unchecked({ SincronizarId $this })
}
function SincronizarId($cb) {
    if (-not $script:Sincronizando) {
        $script:Sincronizando = $true
        try {
            $chaveS = [string]$cb.Tag.id; if ($cb.Tag.tipo) { $chaveS = ChaveApp $cb.Tag }
            foreach ($o in $CardsPorId[$chaveS]) {
                if (-not [object]::ReferenceEquals($o, $cb)) { $o.IsChecked = $cb.IsChecked }
            }
        } finally { $script:Sincronizando = $false }
    }
    AtualizarContagem
}

function NovoBanner([string]$texto) {
    $b = New-Object System.Windows.Controls.Border
    $b.Background = Cor '#0F161D'
    $b.BorderBrush = Pincel 'Graphite'; $b.BorderThickness = Esp 1 1 1 1
    $b.CornerRadius = New-Object System.Windows.CornerRadius(10)
    $b.Margin = Esp 8 0 8 6; $b.Padding = Esp 0 0 16 0
    $g = NovaGrade @('Auto', '*')
    $barra = New-Object System.Windows.Controls.Border
    $barra.Width = 3; $barra.Background = Pincel 'Cyan'
    $barra.CornerRadius = New-Object System.Windows.CornerRadius(10, 0, 0, 10)
    $t = NaColuna (NovoTexto $texto 12.5 (Cor '#C9CDD3')) 1
    $t.TextWrapping = 'Wrap'; $t.Margin = Esp 14 12 0 12; $t.LineHeight = 18
    [void]$g.Children.Add($barra); [void]$g.Children.Add($t)
    $b.Child = $g
    return $b
}

function CabecalhoGrupo([string]$texto) {
    $t = NovoTexto $texto.ToUpper() 11 (Pincel 'Cyan')
    $t.FontFamily = $FonteMono
    $t.Margin = Esp 10 18 0 0
    return $t
}

# ---------------------------------------------------------------------------
# Classificação do PC (Fraco / Médio / Forte)
# ---------------------------------------------------------------------------
# --- Categorização do PC: nota de 1 (fraco) a 4 (forte) por componente
$RotuloNota = @{ 1 = 'fraco'; 2 = 'de entrada'; 3 = 'intermediário'; 4 = 'forte' }
function RotuloParte([string]$parte, [int]$nota) {
    $t = $RotuloNota[$nota]
    if ($parte -in 'Placa de vídeo', 'Memória') { $t = $t -replace 'fraco$', 'fraca' -replace 'intermediário$', 'intermediária' }
    return $t
}

function NotaGPU([string]$n) {
    $n = $n -replace '\(TM\)|\(R\)|®|™', ''
    $mobile = $n -match 'Laptop|Max-Q|Mobile|\b\d{3,4}M\b'
    $nota = 2
    if ($n -match 'NVIDIA|GeForce|Quadro|RTX|GTX') {
        if     ($n -match 'RTX\s*(50[6-9]0|40[7-9]0|4060\s*Ti|30[7-9]0|3060\s*Ti|2080|TITAN)') { $nota = 4 }
        elseif ($n -match 'RTX\s*(5050|4060|4050|3060|3050|2070|2060)|GTX\s*(1660|1080|1070)') { $nota = 3 }
        elseif ($n -match 'GTX\s*(1650|1060|1050\s*Ti|9[78]0)') { $nota = 2 }
        elseif ($n -match 'GTX\s*(1050|9[56]0|7\d0)|\bGT\s*\d|\bMX\s*\d') { $nota = 1 }
    } elseif ($n -match 'AMD|Radeon|ATI') {
        if     ($n -match 'RX\s*(9070|9060|79\d0|78\d0|77\d0|69\d0|68\d0|67\d0)') { $nota = 4 }
        elseif ($n -match 'RX\s*(7600|66\d0|5700|5600)|RX\s*Vega|Radeon\s*VII') { $nota = 3 }
        elseif ($n -match 'RX\s*(590|580|570|480|470|5500|6500|6400)|\b(8[89]0M|7[4-8]0M|680M)\b') { $nota = 2 }
        else { $nota = 1 }   # RX 550/560, R5/R7, Vega 3-11, Radeon Graphics (Vega 6/7), 610M/660M
    } elseif ($n -match 'Intel') {
        if     ($n -match 'Arc\s*(B5[78]0|A7[57]0|A580)') { $nota = 3 }
        elseif ($n -match 'Arc\s*(A380|1[34]0V|\d{3}T)|Arc\s*Graphics') { $nota = 2 }
        else { $nota = 1 }   # UHD, HD, Iris Xe, Arc A310
    }
    if ($mobile -and $nota -eq 4 -and $n -notmatch '(40|50)[89]0') { $nota = 3 }
    return $nota
}

function NotaCPU([string]$n, [int]$threads) {
    $nota = if ($threads -le 4) { 1 } elseif ($threads -le 8) { 2 } elseif ($threads -le 12) { 3 } else { 4 }
    if ($n -match 'Celeron|Pentium|Atom|Athlon|\bAMD A\d|\bE[12]-|Silver|Gold \d') { $nota = 1 }
    if ($n -match 'i\d-[2-7]\d{3}') { $nota = [math]::Min($nota, 2) }
    elseif ($n -match 'i\d-[89]\d{3}') { $nota = [math]::Min($nota, 3) }
    if ($n -match 'Ryzen \d (PRO )?1\d{3}') { $nota = [math]::Min($nota, 2) }
    elseif ($n -match 'Ryzen \d (PRO )?2\d{3}') { $nota = [math]::Min($nota, 3) }
    if ($n -match 'X3D') { $nota = 4 }
    return $nota
}

function NotaRAM([int]$gb) { if ($gb -le 0) { 3 } elseif ($gb -le 8) { 1 } elseif ($gb -le 12) { 2 } elseif ($gb -le 16) { 3 } else { 4 } }
function NotaDisco([string]$d) { switch -Wildcard ($d) { 'HD*' { 1 } 'SSD NVMe' { 4 } default { 3 } } }

function DetectarPC {
    if ($script:PCInfo) { return $script:PCInfo }
    $r = [ordered]@{ Ram = 0; Cpu = '?'; Nucleos = 0; Threads = 0; Gpus = @(); Dedicada = $false; IntegradaModerna = $false; TemIntegrada = $false
        Disco = '?'; Motivos = @(); Classe = 'MÉDIO'; Notebook = $false; VM = $false; Tipo = 'Desktop'; Pentes = 0; RamVel = 0; RamVelMax = 0; CpuAMD = $false
        Componentes = @(); Gargalo = ''; GpuPrincipal = ''; Impressoras = -1; RdpAtivo = $true; Biometria = $true }
    try { $r.Ram = [math]::Round((Get-CimInstance Win32_ComputerSystem -ErrorAction Stop).TotalPhysicalMemory / 1GB) } catch {}
    try {
        $cpu = Get-CimInstance Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $r.Cpu = ($cpu.Name -replace '\s+', ' ').Trim(); $r.Nucleos = [int]$cpu.NumberOfCores; $r.Threads = [int]$cpu.NumberOfLogicalProcessors
    } catch {}
    $r.CpuAMD = $r.Cpu -match 'AMD|Ryzen|Athlon'
    $melhorGpu = 0
    try {
        foreach ($v in (Get-CimInstance Win32_VideoController -ErrorAction Stop | Where-Object { $_.PNPDeviceID -match 'VEN_(10DE|1002|8086)' })) {
            $r.Gpus += $v.Name
            $ded = $false
            if ($v.PNPDeviceID -match 'VEN_10DE') { $ded = $true }
            elseif ($v.PNPDeviceID -match 'VEN_1002' -and $v.Name -match '\bRX\s|Radeon Pro|Radeon VII') { $ded = $true }
            elseif ($v.PNPDeviceID -match 'VEN_8086' -and $v.Name -match 'Arc.*\b[AB]\d{3}') { $ded = $true }
            if ($ded) { $r.Dedicada = $true } else {
                $r.TemIntegrada = $true
                if ($v.Name -match '\b(6[5-9]0M|7[4-9]0M|8[0-9]0M|8[0-9]0S)\b|Arc\(TM\) Graphics|Arc Graphics') { $r.IntegradaModerna = $true }
            }
            $ng = NotaGPU $v.Name
            if ($ng -gt $melhorGpu -or ($ng -eq $melhorGpu -and $ded)) { $melhorGpu = $ng; $r.GpuPrincipal = "$($v.Name)$(if (-not $ded) { ' (integrada)' })" }
        }
    } catch {}
    try {
        $num = (Get-Partition -DriveLetter ($env:SystemDrive.Substring(0, 1)) -ErrorAction Stop | Get-Disk -ErrorAction Stop).Number
        $pd = Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.DeviceId -eq "$num" } | Select-Object -First 1
        if ($pd) {
            $r.Disco = [string]$pd.MediaType
            if ($pd.BusType -eq 'NVMe') { $r.Disco = 'SSD NVMe' }
            elseif ($r.Disco -eq 'SSD') { $r.Disco = 'SSD SATA' }
            elseif ($r.Disco -eq 'HDD') { $r.Disco = 'HD mecânico' }
            elseif ($r.Disco -eq 'Unspecified') { $r.Disco = 'disco (tipo não informado)' }
        }
    } catch {}
    try { if (Get-CimInstance Win32_Battery -ErrorAction Stop) { $r.Notebook = $true } } catch {}
    try {
        $ch = @((Get-CimInstance Win32_SystemEnclosure -ErrorAction Stop).ChassisTypes)
        if (@($ch | Where-Object { $_ -in 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32 }).Count) { $r.Notebook = $true }
    } catch {}
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        if ("$($cs.Manufacturer) $($cs.Model)" -match 'Virtual|VMware|VirtualBox|KVM|QEMU|Xen|Parallels') { $r.VM = $true }
    } catch {}
    try {
        $m = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop)
        $r.Pentes = $m.Count
        $r.RamVel = [int](($m | Measure-Object ConfiguredClockSpeed -Minimum).Minimum)
        $r.RamVelMax = [int](($m | Measure-Object Speed -Maximum).Maximum)
    } catch {}
    $r.RdpAtivo = $true
    try { $r.RdpAtivo = ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -ErrorAction Stop).fDenyTSConnections -eq 0) } catch {}
    $r.Biometria = $true
    try { $r.Biometria = @(Get-PnpDevice -Class Biometric -PresentOnly -ErrorAction Stop).Count -gt 0 } catch { if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { $r.Biometria = $false } }
    $r.Impressoras = -1
    try {
        if ((Get-Service Spooler -ErrorAction Stop).Status -eq 'Running') {
            $r.Impressoras = @(Get-CimInstance Win32_Printer -ErrorAction Stop | Where-Object { $_.Name -notmatch 'PDF|XPS|OneNote|Fax|Send To|Enviar para' }).Count
        }
    } catch {}
    return (ClassificarPC $r $melhorGpu)
}

function ClassificarPC($r, [int]$notaGpu) {
    if ($notaGpu -eq 0) { $notaGpu = 1; $r.GpuPrincipal = 'não detectada' }
    $comp = @(
        [pscustomobject]@{ Parte = 'Placa de vídeo'; Item = $r.GpuPrincipal; Nota = $notaGpu }
        [pscustomobject]@{ Parte = 'Processador'; Item = "$($r.Cpu) ($($r.Nucleos)n/$($r.Threads)t)"; Nota = (NotaCPU $r.Cpu $r.Threads) }
        [pscustomobject]@{ Parte = 'Memória'; Item = "$($r.Ram) GB$(if ($r.RamVel) { " @ $($r.RamVel) MHz" })$(if ($r.Pentes) { ", $($r.Pentes) pente(s)" })"; Nota = (NotaRAM $r.Ram) }
        [pscustomobject]@{ Parte = 'Disco'; Item = $r.Disco; Nota = (NotaDisco $r.Disco) }
    )
    $r.Componentes = $comp
    $r.Motivos = @($comp | Where-Object { $_.Nota -le 1 } | ForEach-Object { "$($_.Parte.ToLower()) $(RotuloParte $_.Parte 1) ($($_.Item))" })
    if ($r.TemIntegrada -and -not $r.Dedicada -and $r.Pentes -eq 1) { $r.Motivos += 'vídeo integrado com RAM em um pente só (single channel)' }
    $min = ($comp | Measure-Object Nota -Minimum).Minimum
    $gpu = $comp[0].Nota; $cpu = $comp[1].Nota; $ram = $comp[2].Nota; $dsk = $comp[3].Nota
    if ($min -le 1) { $r.Classe = 'FRACO' }
    elseif ($gpu -ge 4 -and $cpu -ge 3 -and $ram -ge 3 -and $dsk -ge 3) { $r.Classe = 'FORTE' }
    else { $r.Classe = 'MÉDIO' }
    if ($min -eq ($comp | Measure-Object Nota -Maximum).Maximum) { $r.Gargalo = 'equilibrado' }
    else { $r.Gargalo = ($comp | Sort-Object Nota | Select-Object -First 1).Parte }
    if ($r.VM) { $r.Tipo = 'Máquina virtual' }
    elseif ($r.Notebook -and $r.Dedicada) { $r.Tipo = 'Notebook gamer' }
    elseif ($r.Notebook) { $r.Tipo = 'Notebook' }
    else { $r.Tipo = 'Desktop' }
    $script:PCInfo = $r
    return $r
}

function TabelaComponentes($pc) {
    $g = NovaGrade @('Auto', '*', 'Auto')
    $g.Margin = Esp 0 12 0 0
    $lin = 0
    foreach ($c in $pc.Componentes) {
        [void]$g.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition))
        $a = NovoTexto $c.Parte.ToUpper() 10.5 (Pincel 'Slate'); $a.FontFamily = $FonteMono; $a.Margin = Esp 0 3 14 3; $a.VerticalAlignment = 'Center'
        $b = NovoTexto $c.Item 12.5 (Cor '#C9CDD3'); $b.TextWrapping = 'Wrap'; $b.Margin = Esp 0 3 14 3; $b.VerticalAlignment = 'Center'
        $cor = switch ($c.Nota) { 1 { Pincel 'Warning' } 4 { Pincel 'Success' } default { Pincel 'Cyan' } }
        $t = NovoTexto ((RotuloParte $c.Parte $c.Nota).ToUpper() + "  $($c.Nota)/4") 11 $cor; $t.FontFamily = $FonteMono; $t.FontWeight = 'Bold'; $t.VerticalAlignment = 'Center'
        foreach ($x in @(@($a, 0), @($b, 1), @($t, 2))) { [System.Windows.Controls.Grid]::SetRow($x[0], $lin); [System.Windows.Controls.Grid]::SetColumn($x[0], $x[1]); [void]$g.Children.Add($x[0]) }
        $lin++
    }
    return $g
}
function TituloPC($pc) {
    $base = if ($pc.Tipo -like 'Notebook*') { 'NOTEBOOK' } elseif ($pc.VM) { 'VM' } else { 'PC' }
    return "$base $($pc.Classe)"
}
function TextoGargalo($pc) {
    $extra = switch ($pc.Tipo) { 'Notebook gamer' { ' · notebook com placa dedicada' } 'Notebook' { ' · notebook' } 'Máquina virtual' { ' · máquina virtual (ajustes de placa e energia ficam de fora)' } default { ' · desktop' } }
    if ($pc.Gargalo -eq 'equilibrado') { return "Componentes equilibrados$extra" }
    return "O que mais limita: $($pc.Gargalo.ToLower())$extra"
}

function CorClasse([string]$c) { switch ($c) { 'FRACO' { Pincel 'Warning' } 'FORTE' { Pincel 'Success' } default { Pincel 'Cyan' } } }

function NovoPainelPC {
    $pc = DetectarPC
    $b = New-Object System.Windows.Controls.Border
    $b.Background = Pincel 'Graphite'
    $b.BorderBrush = Pincel 'Borda'; $b.BorderThickness = Esp 1 1 1 1
    $b.CornerRadius = New-Object System.Windows.CornerRadius(12)
    $b.Margin = Esp 8 6 8 4; $b.Padding = Esp 20 18 20 18
    $sp = New-Object System.Windows.Controls.StackPanel

    $rot = NovoTexto 'SEU PC (ESTIMATIVA AUTOMÁTICA)' 10.5 (Pincel 'Slate'); $rot.FontFamily = $FonteMono
    $cls = NovoTexto (TituloPC $pc) 26 (CorClasse $pc.Classe); $cls.FontFamily = $FonteTitulo; $cls.FontWeight = 'Bold'; $cls.Margin = Esp 0 2 0 0
    $tspec = NovoTexto (TextoGargalo $pc) 12.5 (Cor '#C9CDD3'); $tspec.TextWrapping = 'Wrap'; $tspec.Margin = Esp 0 4 0 0
    [void]$sp.Children.Add($rot); [void]$sp.Children.Add($cls); [void]$sp.Children.Add($tspec)
    [void]$sp.Children.Add((TabelaComponentes $pc))
    if ($pc.Motivos.Count) {
        [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Por quê: ' (($pc.Motivos -join ', ') + '.')))
    }
    $dica = switch ($pc.Classe) {
        'FRACO' { 'Marque os itens desta aba: são os que mais fazem diferença no seu caso.' }
        'MÉDIO' { 'Os itens desta aba ajudam, principalmente os de "Jogos" e "Leveza do sistema".' }
        default { 'Seu PC tem folga: foque em "Jogos". Os de leveza quase não mudam nada para você.' }
    }
    [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Cyan') 'Dica: ' $dica))

    # Tabela das três classes
    $grade = NovaGrade @('*', '*', '*')
    $grade.Margin = Esp 0 16 0 0
    $col = 0
    foreach ($c in $Catalogo.classesPC) {
        $cb = New-Object System.Windows.Controls.Border
        $cb.Background = Cor '#141A22'
        $cb.CornerRadius = New-Object System.Windows.CornerRadius(10)
        $cb.Padding = Esp 14 12 14 12
        $cb.Margin = Esp 0 0 $(if ($col -lt 2) { 10 } else { 0 }) 0
        $cb.BorderThickness = Esp 1 1 1 1
        if ($c.classe -eq $pc.Classe) { $cb.BorderBrush = CorClasse $c.classe } else { $cb.BorderBrush = Pincel 'Borda' }
        $csp = New-Object System.Windows.Controls.StackPanel
        $ct = NovoTexto ("PC " + $c.classe) 14 (CorClasse $c.classe); $ct.FontFamily = $FonteTitulo; $ct.FontWeight = 'Bold'
        $cr = NovoTexto $c.resumo 11.5 (Pincel 'Slate'); $cr.TextWrapping = 'Wrap'; $cr.Margin = Esp 0 4 0 6; $cr.LineHeight = 16
        [void]$csp.Children.Add($ct); [void]$csp.Children.Add($cr)
        foreach ($ex in $c.exemplos) {
            $te = NovoTexto ("•  " + $ex) 11.5 (Cor '#C9CDD3'); $te.TextWrapping = 'Wrap'; $te.Margin = Esp 0 2 0 0; $te.LineHeight = 16
            [void]$csp.Children.Add($te)
        }
        if ($c.auto) {
            $ta = NovoTexto $c.auto 11 (Pincel 'Cyan'); $ta.TextWrapping = 'Wrap'; $ta.Margin = Esp 0 8 0 0; $ta.LineHeight = 15
            [void]$csp.Children.Add($ta)
        }
        $cb.Child = $csp
        [void]$grade.Children.Add((NaColuna $cb $col))
        $col++
    }
    [void]$sp.Children.Add($grade)
    $b.Child = $sp
    return $b
}

# ---------------------------------------------------------------------------
# Montagem das abas
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
# OTIMIZAÇÃO RECOMENDADA (automática)
#   Analisa o PC, monta sugestões conservadoras com backup dos valores alterados,
#   aplica, mostra o resumo e permite reverter tudo.
#   Ponto de extensão para IA: PlanejarOtimizacao (troque as regras por um modelo).
# ---------------------------------------------------------------------------
$NomeAuto = 'Otimização Recomendada'
$ArquivoAuto       = Join-Path $env:ProgramData 'ViegaPost\auto-otimizacao.json'
$ArquivoAutoBackup = Join-Path $env:ProgramData 'ViegaPost\auto-otimizacao-backup.json'
$script:PC = $null
$script:PlanoAuto = $null
$script:ModoAuto = $null

function AnalisarPC { return (DetectarPC) }

function PlanejarOtimizacao($pc) {
    # Recomendações elegíveis, nunca selecionadas por padrão. A classe não desliga recursos.
    $lista = New-Object System.Collections.ArrayList
    foreach ($id in @('OtimizacaoJanela', 'DesativarGameDVR', 'Proc_Navegadores', 'EfeitosVisuais')) {
        $a = $AjustesPorId[$id]
        if (-not $a -or $a.risco -ne 'baixo' -or $a.reversivel -ne $true -or $a.autoElegivel -ne $true -or (IncompativelOS $a)) { continue }
        if ($id -eq 'EfeitosVisuais' -and ($pc.Ram -le 0 -or $pc.Ram -gt 8)) { continue }
        [void]$lista.Add([pscustomobject]@{ Ajuste=$a; Grupo='Escolhas opcionais'; Motivo=$a.recomendado })
    }
    return $lista
}

function RecomendacoesManuais($pc) {
    $r = @('A classificação do hardware é uma estimativa para jogos, não uma medição do seu uso.',
        'Revise os apps de inicialização e meça antes/depois com a mesma carga. Menos processos não comprova mais FPS.',
        'Mantenha segurança e atualizações ativas. Prefira drivers do fabricante/OEM adequados ao modelo.',
        'Confira a taxa de atualização do monitor e a GPU usada por cada jogo nas Configurações do Windows.')
    if ($pc.Disco -eq 'HD mecânico') { $r += 'Investigue atividade de disco e espaço livre. Um SSD pode ser uma melhoria de hardware relevante.' }
    if ($pc.Ram -gt 0 -and $pc.Ram -le 8) { $r += 'Observe pressão de memória durante o uso. Preserve paginação gerenciada e evite limpadores periódicos de RAM.' }
    if ($pc.Notebook) { $r += 'Compare desempenho, temperatura e autonomia. Mantenha o plano OEM/Equilibrado como ponto de partida.' }
    $r += 'XMP/EXPO/DOCP é ajuste de memória que exige compatibilidade e teste de estabilidade; não ative para tentar corrigir travamentos.'
    return $r
}

function LinhaResumo([int]$glifo, $cor, [string]$titulo, [string]$sub) {
    $g = NovaGrade @('Auto', '*')
    $g.Margin = Esp 0 5 0 5
    $ic = Glifo $glifo 13 $cor
    $ic.Margin = Esp 0 2 12 0; $ic.VerticalAlignment = 'Top'
    $sp = NaColuna (New-Object System.Windows.Controls.StackPanel) 1
    $t1 = NovoTexto $titulo 13 (Pincel 'OffWhite'); $t1.TextWrapping = 'Wrap'
    [void]$sp.Children.Add($t1)
    if ($sub) {
        $t2 = NovoTexto $sub 11.5 (Pincel 'Slate'); $t2.TextWrapping = 'Wrap'; $t2.Margin = Esp 0 1 0 0
        [void]$sp.Children.Add($t2)
    }
    [void]$g.Children.Add($ic); [void]$g.Children.Add($sp)
    return $g
}

function NovoPainelPlaca($ab) {
    $bl = NovoBloco
    $sp = New-Object System.Windows.Controls.StackPanel
    $r = NovoTexto 'PLACA DETECTADA' 10.5 (Pincel 'Slate'); $r.FontFamily = $FonteMono
    [void]$sp.Children.Add($r)
    $minhas = @($script:GpusPC | Where-Object { $_.Fabricante -eq [string]$ab.gpu })
    if ($minhas.Count) {
        foreach ($g in $minhas) {
            $t = NovoTexto $g.Nome 20 (Pincel 'Cyan'); $t.FontFamily = $FonteTitulo; $t.FontWeight = 'Bold'; $t.TextWrapping = 'Wrap'
            [void]$sp.Children.Add($t)
        }
        [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Cyan') 'Primeiro: ' 'instale o driver (em "Programas e drivers"), reinicie e depois aplique os ajustes. Meça antes e depois (PresentMon) para ver o ganho real.'))
    } else {
        $t = NovoTexto "Nenhuma placa $($ab.gpu) neste PC" 20 (Pincel 'Warning'); $t.FontFamily = $FonteTitulo; $t.FontWeight = 'Bold'
        [void]$sp.Children.Add($t)
        [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Bloqueado: ' "os ajustes desta aba só funcionam com placa $($ab.gpu). Programas e guias continuam disponíveis (útil para preparar um PC novo)."))
    }
    $acoes = New-Object System.Windows.Controls.WrapPanel
    $acoes.Margin = Esp 0 12 0 0
    foreach ($gu in @($ab.guias)) {
        $b = New-Object System.Windows.Controls.Button
        $b.Style = $janela.FindResource('BtnFantasma'); $b.Height = 30; $b.FontSize = 11.5
        $b.Padding = Esp 12 0 12 0; $b.Margin = Esp 0 0 8 0
        $b.Content = 'Abrir guia: ' + ([string]$gu -replace '\.txt$', '' -replace '_', ' ')
        $b.Tag = Join-Path $Base "GPU\$gu"
        $b.Add_Click({ if (Test-Path -LiteralPath $this.Tag) { Start-Process notepad.exe -ArgumentList "`"$($this.Tag)`"" } })
        [void]$acoes.Children.Add($b)
    }
    [void]$sp.Children.Add($acoes)
    $bl.Child = $sp
    return $bl
}

function NovoBloco {
    $b = New-Object System.Windows.Controls.Border
    $b.Background = Pincel 'Graphite'
    $b.BorderBrush = Pincel 'Borda'; $b.BorderThickness = Esp 1 1 1 1
    $b.CornerRadius = New-Object System.Windows.CornerRadius(12)
    $b.Margin = Esp 8 6 8 6; $b.Padding = Esp 22 18 22 18
    return $b
}

function BotaoGrande([string]$texto, [string]$estilo) {
    $b = New-Object System.Windows.Controls.Button
    $b.Style = $janela.FindResource($estilo)
    $b.Content = $texto
    if ($estilo -eq 'BtnFantasma') { $b.Height = 44; $b.Margin = Esp 10 0 0 0 }
    [void]$BotoesAcao.Add($b)
    return $b
}

function MontarPainelAuto {
    $pilha = New-Object System.Windows.Controls.StackPanel
    if (-not $script:PC) { $script:PC = AnalisarPC }
    $pc = $script:PC

    # ---------- já aplicada: resumo
    if (Test-Path $ArquivoAuto) {
        $res = $null
        try { $res = Get-Content $ArquivoAuto -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
        if ($res) {
            $ok = @($res.itens | Where-Object { $_.ok }).Count
            $falha = @($res.itens | Where-Object { -not $_.ok }).Count
            $topo = NovoBloco
            $sp = New-Object System.Windows.Controls.StackPanel
            $r1 = NovoTexto 'OTIMIZAÇÃO AUTOMÁTICA APLICADA' 10.5 (Pincel 'Slate'); $r1.FontFamily = $FonteMono
            $r2 = NovoTexto "PC $($res.classe)  ·  $ok alterações" 24 (Pincel 'Success'); $r2.FontFamily = $FonteTitulo; $r2.FontWeight = 'Bold'; $r2.Margin = Esp 0 2 0 0
            $r3 = NovoTexto "em $($res.data)$(if ($res.atualizado) { " (atualizado em $($res.atualizado))" })   ·   $($res.specs)" 12 (Cor '#C9CDD3'); $r3.TextWrapping = 'Wrap'; $r3.Margin = Esp 0 6 0 0
            [void]$sp.Children.Add($r1); [void]$sp.Children.Add($r2); [void]$sp.Children.Add($r3)
            if ($res.processosAntes) {
                $ag = MedirCarga
                $dif = [int]$res.processosAntes - [int]$ag.Processos
                $txtC = "antes: $($res.processosAntes) processos e $($res.ramAntes) GB de RAM em uso  ->  agora: $($ag.Processos) processos e $($ag.Ram) GB"
                if ($dif -gt 0) { $txtC += "  ($dif processos a menos)" }
                [void]$sp.Children.Add((LinhaAviso 0xE9D9 (Pincel 'Success') 'Medição real: ' ($txtC + '. Leitura pontual: RAM/processos não provam ganho de desempenho. Compare a mesma carga e faça medições repetidas.')))
            }
            if ($falha) { [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Atenção: ' "$falha item(ns) não foram aplicados (detalhes abaixo e no log).")) }
            [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Cyan') 'Desfazer: ' 'o botão tenta restaurar os recursos registrados e mantém falhas pendentes. Sessões da versão 2.0 podem conter limpezas e padrões de GPU sem recuperação exata.'))
            $bts = New-Object System.Windows.Controls.StackPanel
            $bts.Orientation = 'Horizontal'; $bts.Margin = Esp 0 16 0 0
            $bRev = BotaoGrande 'REVERTER TUDO' 'BtnFantasma'
            $bRev.Add_Click({ ReverterAuto })
            [void]$bts.Children.Add($bRev)
            $bVer = BotaoGrande 'VERIFICAR ESTADO' 'BtnFantasma'
            $bVer.Add_Click({ VerificarAuto })
            [void]$bts.Children.Add($bVer)
            [void]$sp.Children.Add($bts)
            $topo.Child = $sp
            [void]$pilha.Children.Add($topo)

            foreach ($g in (Agrupar $res.itens 'grupo')) {
                [void]$pilha.Children.Add((CabecalhoGrupo $g.Name))
                $bl = NovoBloco; $bl.Padding = Esp 20 10 20 10
                $spg = New-Object System.Windows.Controls.StackPanel
                foreach ($it in $g.Group) {
                    if ($it.ok) { [void]$spg.Children.Add((LinhaResumo 0xE73E (Pincel 'Success') $it.nome $it.motivo)) }
                    else { [void]$spg.Children.Add((LinhaResumo 0xE7BA (Pincel 'Warning') $it.nome ('Não aplicado. ' + $it.motivo))) }
                }
                $bl.Child = $spg
                [void]$pilha.Children.Add($bl)
            }
            if ($res.manuais) {
                [void]$pilha.Children.Add((CabecalhoGrupo 'Próximos passos (manuais)'))
                $bl = NovoBloco; $bl.Padding = Esp 20 10 20 10
                $spm = New-Object System.Windows.Controls.StackPanel
                foreach ($m in $res.manuais) { [void]$spm.Children.Add((LinhaResumo 0xE946 (Pincel 'Cyan') $m $null)) }
                $bl.Child = $spm
                [void]$pilha.Children.Add($bl)
            }
            return $pilha
        }
    }

    # ---------- ainda não aplicada: análise + plano
    $script:PlanoAuto = PlanejarOtimizacao $pc
    $script:CaixasAuto = @()
    $manuais = RecomendacoesManuais $pc

    $hero = NovoBloco
    $sp = New-Object System.Windows.Controls.StackPanel
    $chips = New-Object System.Windows.Controls.WrapPanel
    [void]$chips.Children.Add((NovoSelo 'BACKUP ANTES DE ALTERAR' 'ok'))
    [void]$chips.Children.Add((NovoSelo 'VOCÊ ESCOLHE' 'info'))
    [void]$chips.Children.Add((NovoSelo 'SEM GANHO GARANTIDO' 'neutro'))
    $h1 = NovoTexto 'Analisei o seu PC' 12 (Pincel 'Slate'); $h1.FontFamily = $FonteMono; $h1.Margin = Esp 0 8 0 0
    $h2 = NovoTexto (TituloPC $pc) 30 (CorClasse $pc.Classe); $h2.FontFamily = $FonteTitulo; $h2.FontWeight = 'Bold'
    $spec = @()
    if ($pc.Cpu -ne '?') { $spec += "$($pc.Cpu) ($($pc.Nucleos)n/$($pc.Threads)t)" }
    if ($pc.Ram) { $spec += "$($pc.Ram) GB$(if ($pc.RamVel) { " @ $($pc.RamVel) MHz" })$(if ($pc.Pentes) { ", $($pc.Pentes) pente(s)" })" }
    if ($pc.Disco -ne '?') { $spec += $pc.Disco }
    if ($pc.Gpus.Count) { $spec += ($pc.Gpus -join ' + ') }
    if ($pc.Notebook) { $spec += 'notebook' }
    if ($pc.VM) { $spec += 'máquina virtual' }
    $script:SpecsTexto = $spec -join '   ·   '
    $h3 = NovoTexto (TextoGargalo $pc) 12.5 (Cor '#C9CDD3'); $h3.TextWrapping = 'Wrap'; $h3.Margin = Esp 0 4 0 0
    [void]$sp.Children.Add($chips); [void]$sp.Children.Add($h1); [void]$sp.Children.Add($h2); [void]$sp.Children.Add($h3)
    [void]$sp.Children.Add((TabelaComponentes $pc))
    $cg = MedirCarga
    [void]$sp.Children.Add((LinhaAviso 0xE9D9 (Pincel 'Slate') 'Agora: ' "$($cg.Processos) processos e $($cg.Ram) GB de RAM em uso. Anote para comparar: o resumo mostra o antes e o depois."))
    if ($pc.Motivos.Count) { [void]$sp.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Por quê: ' (($pc.Motivos -join ', ') + '.'))) }
    $n = @($script:PlanoAuto).Count
    [void]$sp.Children.Add((LinhaAviso 0xE946 (Pincel 'Cyan') 'O que acontece: ' "há $n opções abaixo, todas desmarcadas. Leia e escolha. Serviços, atualizações, segurança, rede, USB e plano de energia não entram neste fluxo."))
    $bts = New-Object System.Windows.Controls.StackPanel
    $bts.Orientation = 'Horizontal'; $bts.Margin = Esp 0 18 0 0
    $bGo = BotaoGrande 'APLICAR ESCOLHIDOS' 'BtnPrimario'
    $bGo.Add_Click({ AplicarAuto })
    $bRe = BotaoGrande 'Analisar de novo' 'BtnFantasma'
    $bRe.Add_Click({ $script:PC = $null; $script:PCInfo = $null; AtualizarPainelAuto })
    [void]$bts.Children.Add($bGo); [void]$bts.Children.Add($bRe)
    [void]$sp.Children.Add($bts)
    $hero.Child = $sp
    [void]$pilha.Children.Add($hero)

    foreach ($g in (Agrupar $script:PlanoAuto 'Grupo')) {
        [void]$pilha.Children.Add((CabecalhoGrupo "$($g.Name)  ($($g.Count))"))
        $bl = NovoBloco; $bl.Padding = Esp 20 10 20 10
        $spg = New-Object System.Windows.Controls.StackPanel
        foreach ($p in $g.Group) {
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.IsChecked = $false; $cb.Tag = $p; $cb.Margin = Esp 4 8 4 12
            $info = New-Object System.Windows.Controls.StackPanel
            [void]$info.Children.Add((LinhaResumo 0xE946 (Pincel 'Cyan') $p.Ajuste.nome $p.Ajuste.desc))
            foreach ($campo in @(@('Recomendado: ', 'recomendado'), @('Evite se: ', 'evitar'), @('Impacto: ', 'evidencia'), @('Como desfazer: ', 'obsReverter'))) {
                [void]$info.Children.Add((LinhaAviso 0xE946 (Pincel 'Slate') $campo[0] ([string]$p.Ajuste.($campo[1]))))
            }
            [void]$info.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Risco: ' 'Baixo nas condições descritas. Pode alterar recursos que você utiliza.'))
            $cb.Content = $info; $script:CaixasAuto += $cb
            [void]$spg.Children.Add($cb)
        }
        $bl.Child = $spg
        [void]$pilha.Children.Add($bl)
    }
    [void]$pilha.Children.Add((CabecalhoGrupo 'Recomendações manuais (o app não faz sozinho)'))
    $bl = NovoBloco; $bl.Padding = Esp 20 10 20 10
    $spm = New-Object System.Windows.Controls.StackPanel
    foreach ($m in $manuais) { [void]$spm.Children.Add((LinhaResumo 0xE946 (Pincel 'Slate') $m $null)) }
    $bl.Child = $spm
    [void]$pilha.Children.Add($bl)
    $script:ManuaisAuto = $manuais
    return $pilha
}

function AtualizarPainelAuto {
    $Paineis[$NomeAuto] = MontarPainelAuto
    if ($script:CategoriaAtual -eq $NomeAuto) { $conteudo.Content = $Paineis[$NomeAuto] }
    if (Test-Path $ArquivoAuto) { $Selos[$NomeAuto].Text = 'FEITO'; $Selos[$NomeAuto].Foreground = Pincel 'Success' }
    else { $Selos[$NomeAuto].Text = 'AUTO'; $Selos[$NomeAuto].Foreground = Pincel 'Cyan' }
}

function MedirCarga {
    $m = [ordered]@{ Processos = 0; Ram = 0 }
    try { $m.Processos = @(Get-Process -ErrorAction Stop).Count } catch {}
    try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop; $m.Ram = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 1) } catch {}
    return $m
}

# Confere no PC se o valor do ajuste ainda está aplicado (atualizações do Windows às vezes desfazem)
function EstadoAjuste($aj) {
    if ($aj.id -eq 'OtimizacaoJanela') {
        $v = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' -ErrorAction SilentlyContinue).DirectXUserGlobalSettings
        if ($v -match '(^|;)SwapEffectUpgradeEnable=1(;|$)') { return 'ok' }
        return 'desfeito'
    }
    $conferiu = $false
    foreach ($r in @($aj.registro)) {
        if (-not $r -or $r.t -eq 'del' -or $r.t -eq 'Binary') { continue }
        if (($r.c -like '*\Services\*' -or $r.c -like '*\Control\WMI\Autologger\*') -and -not (Test-Path -LiteralPath $r.c)) { continue }
        $conferiu = $true
        $v = (Get-ItemProperty -LiteralPath $r.c -Name $r.n -ErrorAction SilentlyContinue).($r.n)
        if ($null -eq $v) { return 'desfeito' }
        if ($r.t -eq 'DWord' -or $r.t -eq 'QWord') {
            $m = [int64]4294967295
            if ($r.t -eq 'QWord') { if ([int64]$v -ne [int64]$r.v) { return 'desfeito' } }
            elseif (([int64]$v -band $m) -ne ([int64]$r.v -band $m)) { return 'desfeito' }
        } elseif ([string]$v -ne [string]$r.v) { return 'desfeito' }
    }
    foreach ($sv in @($aj.servicos)) {
        if (-not $sv) { continue }
        $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$sv"
        if (-not (Test-Path -LiteralPath $k)) { continue }
        $conferiu = $true
        if ((Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue).Start -ne 4) { return 'desfeito' }
    }
    foreach ($t in @($aj.tarefas)) {
        if (-not $t) { continue }
        if ($t -like '*\*') { $ip = $t.LastIndexOf('\'); $tks = @(Get-ScheduledTask -TaskPath $t.Substring(0, $ip + 1) -TaskName $t.Substring($ip + 1) -ErrorAction SilentlyContinue) }
        else { $tks = @(Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) }
        foreach ($x in $tks) { $conferiu = $true; if ([string]$x.State -ne 'Disabled') { return 'desfeito' } }
    }
    if ($conferiu) { return 'ok' } else { return 'sem-conferencia' }
}

function VerificarAuto {
    if ($script:Rodando) { return }
    try { $res = Get-Content $ArquivoAuto -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { [void](MostrarDialogo 'Não foi possível verificar' $_.Exception.Message @('OK') 'aviso'); return }
    $linhas = @()
    foreach ($it in @($res.itens)) {
        $a = $AjustesPorId[[string]$it.id]
        if (-not $a -or $a.autoElegivel -ne $true) { $linhas += "$($it.nome): legado/manual; não será reaplicado automaticamente."; continue }
        $estado = EstadoAjuste $a
        $linhas += "$($it.nome): $estado"
    }
    [void](MostrarDialogo 'Verificação (somente leitura)' (($linhas -join "`n") + "`n`nUma diferença pode ter sido feita por você ou pelo Windows. Nada foi reaplicado. Para novas escolhas, reverta a sessão e revise as opções.") @('OK'))
}

function AplicarAuto {
    if ($script:Rodando) { return }
    $escolhidos = @($script:CaixasAuto | Where-Object IsChecked | ForEach-Object { $_.Tag })
    if (-not $escolhidos.Count) { [void](MostrarDialogo 'Escolha primeiro' 'Tudo começa desmarcado. Leia as informações e marque apenas o que você quer mudar.' @('OK')); return }
    $nomes = ($escolhidos | ForEach-Object { '- ' + $_.Ajuste.nome }) -join "`n"
    $texto = "Vou criar um ponto de restauração e aplicar somente estas escolhas:`n`n$nomes`n`nO backup guarda os valores antes de cada alteração. Não há promessa de aumento de FPS."
    if ((MostrarDialogo 'Aplicar escolhas?' $texto @('Cancelar', 'Aplicar')) -ne 'Aplicar') { return }
    $script:PlanoAuto = $escolhidos
    $script:ModoAuto = 'aplicar'; $script:CargaAntes = MedirCarga
    IniciarExecucao @() (@($AjustesPorId['PontoRestauracao']) + @($escolhidos | ForEach-Object { $_.Ajuste })) $ArquivoAutoBackup
}

function ReverterAuto {
    if ($script:Rodando) { return }
    $texto = "Vou tentar restaurar os recursos registrados nesta sessão. Falhas ficam pendentes para nova tentativa.`n`nRecursos compartilhados com ajustes manuais também podem mudar. Sessões antigas podem incluir ações irreversíveis; revise o histórico. Vai pedir para reiniciar."
    if ((MostrarDialogo 'Reverter otimização automática?' $texto @('Cancelar', 'Reverter tudo') 'aviso') -ne 'Reverter tudo') { return }
    $script:ModoAuto = 'reverter'
    IniciarExecucao @() @([pscustomobject]@{ id = 'ReverterSessao'; nome = 'Reverter otimização automática'; arquivo = $ArquivoAutoBackup; reiniciar = $true })
}

function ConcluirAuto($s) {
    if ($script:ModoAuto -eq 'aplicar') {
        if ($s.Falhas -contains 'Leitura do backup' -or $s.Falhas -contains 'Leitura da sessão') { $script:ModoAuto = $null; return }
        $itens = foreach ($p in $script:PlanoAuto) {
            [ordered]@{ id = [string]$p.Ajuste.id; nome = $p.Ajuste.nome; grupo = $p.Grupo; motivo = $p.Motivo; ok = ($s.Falhas -notcontains $p.Ajuste.nome -and $s.Falhas -notcontains 'Execução interrompida') }
        }
        $resumo = [ordered]@{
            data = (Get-Date -Format 'dd/MM/yyyy HH:mm'); classe = $script:PC.Classe; specs = $script:SpecsTexto
            processosAntes = $script:CargaAntes.Processos; ramAntes = $script:CargaAntes.Ram
            itens = @($itens); manuais = @($script:ManuaisAuto)
        }
        try {
            $dir = Split-Path $ArquivoAuto
            if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            $resumo | ConvertTo-Json -Depth 6 | Set-Content -Path $ArquivoAuto -Encoding UTF8
        } catch {}
    } elseif ($script:ModoAuto -eq 'complementar') {
        try {
            $res = Get-Content $ArquivoAuto -Raw -Encoding UTF8 | ConvertFrom-Json
            $lista = New-Object System.Collections.ArrayList
            foreach ($i in @($res.itens)) { [void]$lista.Add([ordered]@{ id = [string]$i.id; nome = $i.nome; grupo = $i.grupo; motivo = $i.motivo; ok = [bool]$i.ok }) }
            foreach ($p in $script:PlanoPendente) {
                $ok = ($s.Falhas -notcontains $p.Ajuste.nome -and $s.Falhas -notcontains 'Execução interrompida')
                $ex = @($lista | Where-Object { ($_.id -and $_.id -eq [string]$p.Ajuste.id) -or $_.nome -eq $p.Ajuste.nome })[0]
                if ($ex) { $ex.ok = $ok }
                else { [void]$lista.Add([ordered]@{ id = [string]$p.Ajuste.id; nome = $p.Ajuste.nome; grupo = $p.Grupo; motivo = $p.Motivo; ok = $ok }) }
            }
            $novo = [ordered]@{
                data = $res.data; atualizado = (Get-Date -Format 'dd/MM/yyyy HH:mm'); classe = $script:PC.Classe; specs = $res.specs
                processosAntes = $res.processosAntes; ramAntes = $res.ramAntes; itens = @($lista); manuais = @($script:ManuaisAuto)
            }
            $novo | ConvertTo-Json -Depth 6 | Set-Content -Path $ArquivoAuto -Encoding UTF8
        } catch {}
    } elseif ($script:ModoAuto -eq 'reverter') {
        if (-not (Test-Path $ArquivoAutoBackup) -and (Test-Path $ArquivoAuto)) {
            $destino = $ArquivoAuto -replace '\.json$', ('-revertido_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm') + '.json')
            Move-Item -LiteralPath $ArquivoAuto -Destination $destino -Force -ErrorAction SilentlyContinue
        }
    }
    $script:ModoAuto = $null
    AtualizarPainelAuto
    $Radios[$NomeAuto].IsChecked = $true
    MostrarCategoria $NomeAuto
}

foreach ($sx in @(@('Início', 0xE80F), @('Apps', 0xE71D), @('Otimização', 0xE9E9), @('Energia', 0xE945), @('Manutenção', 0xE895), @('Ferramentas', 0xE90F))) { NovaSecao $sx[0] $sx[1] }
TituloSecao 'Início'
$NomeInicio = 'Início'
$Caixas[$NomeInicio] = New-Object System.Collections.ArrayList
$Subtitulos[$NomeInicio] = 'Como está o seu PC e o que vale fazer agora.'
NovoItemNav $NomeInicio 0
$Paineis[$NomeInicio] = New-Object System.Windows.Controls.StackPanel
TituloSecao 'Otimização'
$Caixas[$NomeAuto] = New-Object System.Collections.ArrayList
$Subtitulos[$NomeAuto] = 'Analisa o PC e sugere poucos ajustes. Leia as condições, escolha os itens e aplique; nada começa marcado.'
NovoItemNav $NomeAuto 0xE768 'Recomendada'
$Paineis[$NomeAuto] = New-Object System.Windows.Controls.StackPanel
# Manutenção: limpeza segura (espaço em disco) e checagem diária de regressões.
TituloSecao 'Manutenção'
. (Join-Path $Base 'Manutencao\Painel.ps1')
Import-Module (Join-Path $Base 'Atualizacao\Atualizador.psm1') -Force
Import-Module (Join-Path $Base 'Diagnostico\Diagnostico.psm1') -Force
Import-Module (Join-Path $Base 'Medicao\Medicao.psm1') -Force
$Caixas[$NomeManut] = New-Object System.Collections.ArrayList
$Subtitulos[$NomeManut] = 'Limpeza segura de arquivos antigos (espaço em disco, não FPS) e checagem diária do que o Windows desfaz. Nada começa ligado.'
NovoItemNav $NomeManut 0xE90F
$Paineis[$NomeManut] = New-VMNPanel

TituloSecao 'Apps'
foreach ($cat in $Catalogo.categorias) {
    $lista = New-Object System.Collections.ArrayList
    if ($cat.detalhado) {
        $pilha = New-Object System.Windows.Controls.StackPanel
        if ($cat.texto) { [void]$pilha.Children.Add((NovoBanner $cat.texto)) }
        foreach ($g in (Agrupar $cat.itens 'grupo')) {
            [void]$pilha.Children.Add((CabecalhoGrupo $g.Name))
            $wrap = New-Object System.Windows.Controls.WrapPanel
            foreach ($item in $g.Group) {
                $c = NovoCardAppDetalhado $item
                [void]$wrap.Children.Add($c); [void]$lista.Add($c)
            }
            [void]$pilha.Children.Add($wrap)
        }
        $Paineis[$cat.nome] = $pilha
        $Subtitulos[$cat.nome] = "$($cat.itens.Count) apps com explicação e passo a passo. Marque os que quer instalar."
    } else {
        $wrap = New-Object System.Windows.Controls.WrapPanel
        foreach ($item in $cat.itens) {
            $c = NovoCardApp $item
            [void]$wrap.Children.Add($c); [void]$lista.Add($c)
        }
        $Paineis[$cat.nome] = $wrap
        $Subtitulos[$cat.nome] = "$($cat.itens.Count) apps. Passe o mouse num card para ver detalhes."
    }
    $Caixas[$cat.nome] = $lista
    [void]$AbasApps.Add($cat.nome)
    $ic = $IconesApps[$cat.nome]
    if ($cat.icone) { $ic = [Convert]::ToInt32([string]$cat.icone, 16) }
    if (-not $ic) { $ic = 0xE71D }
    NovoItemNav $cat.nome $ic
}

TituloSecao 'Otimização'
foreach ($ab in $Catalogo.abasAjustes) {
    $lista = New-Object System.Collections.ArrayList
    $pilha = New-Object System.Windows.Controls.StackPanel
    [void]$pilha.Children.Add((NovoBanner $ab.texto))

    if ($ab.preset) {
        if ($ab.win10) {
            $bl = NovoBloco
            $spw = New-Object System.Windows.Controls.StackPanel
            $rw = NovoTexto 'SEU WINDOWS' 10.5 (Pincel 'Slate'); $rw.FontFamily = $FonteMono
            $nomeW = if ($EhWin10) { "Windows 10 (build $BuildWindows)" } else { "Windows 11 (build $BuildWindows)" }
            $tw = NovoTexto $nomeW 22 $(if ($EhWin10) { Pincel 'Warning' } else { Pincel 'Cyan' })
            $tw.FontFamily = $FonteTitulo; $tw.FontWeight = 'Bold'
            [void]$spw.Children.Add($rw); [void]$spw.Children.Add($tw)
            if ($EhWin10) {
                [void]$spw.Children.Add((LinhaAviso 0xE7BA (Pincel 'Warning') 'Suporte: ' 'confira o ciclo de suporte da sua edição e a elegibilidade ao ESU na Microsoft. Edições comuns e LTSC têm calendários diferentes; ajustes de desempenho não substituem atualizações de segurança.'))
                [void]$spw.Children.Add((LinhaAviso 0xE946 (Pincel 'Cyan') 'Esta aba: ' 'tudo aqui funciona no seu Windows. Itens só do Windows 11 ficam bloqueados nas outras abas.'))
            } else {
                [void]$spw.Children.Add((LinhaAviso 0xE946 (Pincel 'Cyan') 'Você está no Windows 11: ' 'os itens "SÓ WINDOWS 10" desta aba ficam bloqueados. Use esta aba para preparar um PC com Windows 10.'))
            }
            $bl.Child = $spw
            [void]$pilha.Children.Add($bl)
        } elseif ($ab.gpu) {
            [void]$pilha.Children.Add((NovoPainelPlaca $ab))
        } elseif (-not $ab.semPainel) {
            [void]$pilha.Children.Add((NovoPainelPC))
        }
        if ($ab.programas) {
            [void]$pilha.Children.Add((CabecalhoGrupo 'Programas e drivers'))
            $wrap = New-Object System.Windows.Controls.WrapPanel
            foreach ($item in $ab.programas) {
                $c = NovoCardAppDetalhado $item
                [void]$wrap.Children.Add($c); [void]$lista.Add($c)
            }
            [void]$pilha.Children.Add($wrap)
        }
        foreach ($g in $ab.grupos) {
            [void]$pilha.Children.Add((CabecalhoGrupo $g.grupo))
            $wrap = New-Object System.Windows.Controls.WrapPanel
            foreach ($id in $g.ids) {
                $aj = $AjustesPorId[[string]$id]
                if (-not $aj) { continue }
                $c = NovoCardAjuste $aj
                [void]$wrap.Children.Add($c); [void]$lista.Add($c)
            }
            [void]$pilha.Children.Add($wrap)
        }
    } else {
        foreach ($g in (Agrupar @($Catalogo.ajustes | Where-Object { $_.aba -eq $ab.aba }) 'grupo')) {
            [void]$pilha.Children.Add((CabecalhoGrupo $g.Name))
            $wrap = New-Object System.Windows.Controls.WrapPanel
            foreach ($aj in $g.Group) {
                $c = NovoCardAjuste $aj
                [void]$wrap.Children.Add($c); [void]$lista.Add($c)
            }
            [void]$pilha.Children.Add($wrap)
        }
    }
    $Paineis[$ab.nome] = $pilha
    $Caixas[$ab.nome] = $lista
    $Subtitulos[$ab.nome] = "$($lista.Count) otimizações. Leia o ""Recomendado"" e o ""Evite se"" de cada card antes de marcar."
    if ($ab.gpu) { $Subtitulos[$ab.nome] = "Driver, programas e guias da placa $($ab.gpu). Leia os riscos e as limitações de reversão de cada item." }
    [void]$AbasAjustes.Add($ab.nome)
    NovoItemNav $ab.nome ([Convert]::ToInt32([string]$ab.icone, 16))
}

# Power Plans
TituloSecao 'Energia'
$NomePlanos = 'Power Plans'
if ($Catalogo.planos) {
    $pilha = New-Object System.Windows.Controls.StackPanel
    [void]$pilha.Children.Add((NovoBanner $Catalogo.planosTexto))
    $bAtual = New-Object System.Windows.Controls.Border
    $bAtual.Background = Pincel 'Graphite'; $bAtual.BorderBrush = Pincel 'Borda'; $bAtual.BorderThickness = Esp 1 1 1 1
    $bAtual.CornerRadius = New-Object System.Windows.CornerRadius(10)
    $bAtual.Margin = Esp 8 6 8 4; $bAtual.Padding = Esp 18 12 18 12
    $spA = New-Object System.Windows.Controls.StackPanel
    $rotA = NovoTexto 'PLANO ATIVO AGORA' 10.5 (Pincel 'Slate'); $rotA.FontFamily = $FonteMono
    $script:TxtPlanoAtual = NovoTexto (NomePlanoAtual) 20 (Pincel 'Cyan')
    $script:TxtPlanoAtual.FontFamily = $FonteTitulo; $script:TxtPlanoAtual.FontWeight = 'Bold'
    [void]$spA.Children.Add($rotA); [void]$spA.Children.Add($script:TxtPlanoAtual)
    [void]$spA.Children.Add((LinhaAviso 0xE946 (Pincel 'Cyan') 'Seu caso: ' 'comece pelo plano OEM/Equilibrado. Só experimente outro plano para um problema medido; compare desempenho, consumo, temperatura e autonomia.'))
    $bAtual.Child = $spA
    [void]$pilha.Children.Add($bAtual)
    foreach ($g in (Agrupar $Catalogo.planos 'grupo')) {
        [void]$pilha.Children.Add((CabecalhoGrupo $g.Name))
        $wrap = New-Object System.Windows.Controls.WrapPanel
        foreach ($pl in $g.Group) { [void]$wrap.Children.Add((NovoCardPlano $pl)) }
        [void]$pilha.Children.Add($wrap)
    }
    $Paineis[$NomePlanos] = $pilha
    $Caixas[$NomePlanos] = New-Object System.Collections.ArrayList
    $Subtitulos[$NomePlanos] = "$(@($Catalogo.planos).Count) planos de energia com o que cada um muda. Clique em ""Ativar este plano"" para usar."
    NovoItemNav $NomePlanos 0xE83F
    $Selos[$NomePlanos].Text = "$(@($Catalogo.planos).Count)"
}

TituloSecao 'Ferramentas'
$FerrPonto = NovaFerramenta 'Criar ponto de restauração' 0xE777
$FerrPonto.Sub.Text = 'Rede de segurança do sistema antes de mudanças. Não recupera arquivos pessoais.'
$FerrPadrao = NovaFerramenta 'Voltar ajustes ao padrão' 0xE7A7
$FerrDiag = NovaFerramenta 'Diagnóstico de travamentos' 0xEBE8
$FerrDiag.Sub.Text = 'Tela azul, tela preta e reinícios: lê os eventos e aponta ajustes suspeitos.'
$FerrCheckup = NovaFerramenta 'Checkup do PC' 0xE9D9
$FerrCheckup.Sub.Text = 'Memória no XMP, BIOS, microcode, chipset, X3D, VBS e Modo de Jogo. Só lê.'
$FerrMedir = NovaFerramenta 'Medir FPS antes e depois' 0xEC4A
$FerrMedir.Sub.Text = 'Grava o jogo com o PresentMon e diz se um ajuste deu ganho real ou ficou na variação.'
$FerrHw = NovaFerramenta 'Erros de hardware' 0xE7BA
$FerrHw.Sub.Text = 'Erros WHEA e reinícios do driver de vídeo nos últimos 7 dias. Só lê.'
$FerrDiscos = NovaFerramenta 'Saúde dos discos' 0xEDA2
$FerrDiscos.Sub.Text = 'S.M.A.R.T., desgaste, temperatura e erros de cada disco. Só lê.'
$FerrRede = NovaFerramenta 'Teste de rede' 0xE968
$FerrRede.Sub.Text = 'Latência, jitter, perda, DNS, velocidade e bufferbloat (~30 s).'
$FerrApps = NovaFerramenta 'Atualizar apps instalados' 0xE896
$FerrApps.Sub.Text = 'Atualiza pelo winget os programas que têm versão nova.'
$FerrLogs = NovaFerramenta 'Pasta de logs' 0xE8B7
$FerrLogs.Sub.Text = 'Tudo que o app executou, um arquivo por sessão.'
$FerrLogs.Botao.Add_Click({ $p = Join-Path $Base 'logs'; [void][IO.Directory]::CreateDirectory($p); Start-Process explorer.exe -ArgumentList ('"' + $p + '"') })
$FerrBackups = NovaFerramenta 'Backups e relatórios' 0xE8F1
$FerrBackups.Sub.Text = 'Valores originais salvos, sessões e manutenção (%ProgramData%\ViegaPost).'
$FerrBackups.Botao.Add_Click({ $p = Join-Path $env:ProgramData 'ViegaPost'; [void][IO.Directory]::CreateDirectory($p); Start-Process explorer.exe -ArgumentList ('"' + $p + '"') })
$FerrAtualizar = NovaFerramenta 'Verificar atualizações' 0xE895
$FerrAtualizar.Sub.Text = "Versão $VersaoApp. Consulta as versões publicadas no GitHub do ViegaPost."
$FerrAtualizar.Botao.Add_Click({ if ($script:Atualizacao) { OfertarAtualizacao } else { IniciarVerificacaoAtualizacao $true } })
$Caixas['Ferramentas'] = New-Object System.Collections.ArrayList
$Subtitulos['Ferramentas'] = 'Proteção, reversão e diagnóstico. Nenhuma ferramenta muda nada sem perguntar antes.'
NovoItemNav 'Ferramentas' 0
$pf = New-Object System.Windows.Controls.StackPanel
[void]$pf.Children.Add($PainelFerramentas)
$Paineis['Ferramentas'] = $pf

function ContarBackup {
    if (-not (Test-Path $ArquivoBackup)) { return 0 }
    try { return @((Get-Content $ArquivoBackup -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties).Count } catch { return 0 }
}
function AtualizarFerramentas {
    $n = ContarBackup
    if ($n -gt 0) { $FerrPadrao.Sub.Text = "Devolve $n valor(es) original(is) salvos ao estado de antes do app." } else { $FerrPadrao.Sub.Text = 'Nenhum ajuste aplicado ainda: nada para voltar.' }
}
AtualizarFerramentas

# ---------------------------------------------------------------------------
# Navegação, contagem e seleção
# ---------------------------------------------------------------------------
$AbasAvancadas = @('Debloat', 'Windows 10', 'PC Fraco', 'Serviços', 'Menos processos', 'Regedits', 'Atlas')
$ArquivoUI = Join-Path $env:LOCALAPPDATA 'ViegaPost\ui.json'
$script:ModoAvancado = $false
try { $script:ModoAvancado = [bool](Get-Content -LiteralPath $ArquivoUI -Raw -Encoding UTF8 | ConvertFrom-Json).avancado } catch {}

function AbaVisivel([string]$nome) {
    if ($script:ModoAvancado) { return $true }
    if ($AbasAvancadas -contains $nome) { return $false }
    $ab = @($Catalogo.abasAjustes | Where-Object { $_.nome -eq $nome })[0]
    if ($ab -and $ab.gpu -and $null -ne $script:GpusPC -and -not @($script:GpusPC | Where-Object { $_.Fabricante -eq [string]$ab.gpu }).Count) { return $false }
    return $true
}
$LinkModo = New-Object System.Windows.Controls.Button
$LinkModo.Style = $janela.FindResource('BtnLink')
$LinkModo.Margin = Esp 8 0 0 0
$LinkModo.Add_Click({ DefinirModo (-not $script:ModoAvancado) $true })
[void]$Secoes['Otimização'].Abas.Children.Add($LinkModo)
function DefinirModo([bool]$avancado, [bool]$salvar) {
    $script:ModoAvancado = $avancado
    if ($salvar) { try { [void][IO.Directory]::CreateDirectory((Split-Path $ArquivoUI)); [IO.File]::WriteAllText($ArquivoUI, (@{ avancado = $avancado } | ConvertTo-Json)) } catch {} }
    if ($salvar) { AdicionarLinha $(if ($avancado) { '    Modo Avançado: todas as abas de Otimização visíveis.' } else { '    Modo Simples: abas avançadas de Otimização escondidas.' }) }
    foreach ($sx in $Secoes.Values) { foreach ($c in $sx.Cats) { $Radios[$c].Visibility = $(if (AbaVisivel $c) { 'Visible' } else { 'Collapsed' }) } }
    $ocultas = @($Secoes['Otimização'].Cats | Where-Object { -not (AbaVisivel $_) }).Count
    if ($avancado) { $LinkModo.Content = 'Voltar ao modo simples' } else { $LinkModo.Content = "+ $ocultas abas avançadas" }
    if ($script:CategoriaAtual) {
        if (AbaVisivel $script:CategoriaAtual) { MostrarCategoria $script:CategoriaAtual } else { MostrarCategoria $NomeAuto }
    }
}

# Filtros em pílula e busca (valem para a aba aberta)
$script:Filtro = 'todos'
foreach ($fx in @(@('todos', 'Todos'), @('baixo', 'Risco baixo'), @('marcados', 'Marcados'))) {
    $c = New-Object System.Windows.Controls.RadioButton
    $c.GroupName = 'filtro'; $c.Style = $janela.FindResource('Chip'); $c.Content = $fx[1]; $c.Tag = $fx[0]
    if ($fx[0] -eq 'todos') { $c.IsChecked = $true }
    $c.Add_Checked({ $script:Filtro = $this.Tag; AplicarFiltro })
    [void]$painelFiltros.Children.Add($c)
}
$FiltroTodos = $painelFiltros.Children[0]; $FiltroRisco = $painelFiltros.Children[1]
function AplicarFiltro {
    $busca = $txtBusca.Text.Trim()
    $txtBuscaDica.Visibility = $(if ($busca) { 'Collapsed' } else { 'Visible' })
    $cx = $Caixas[$script:CategoriaAtual]
    if (-not $cx) { return }
    foreach ($c in $cx) {
        $t = $c.Tag; $ok = $true
        if ($busca) { $txt = [string]$t.nome + ' ' + [string]$t.desc; $ok = $txt.IndexOf($busca, [StringComparison]::OrdinalIgnoreCase) -ge 0 }
        if ($ok -and $script:Filtro -eq 'baixo') { $ok = ([string]$t.risco -eq 'baixo') }
        if ($ok -and $script:Filtro -eq 'marcados') { $ok = [bool]$c.IsChecked }
        $c.Visibility = $(if ($ok) { 'Visible' } else { 'Collapsed' })
    }
}
$txtBusca.Add_TextChanged({ AplicarFiltro })

function AbrirSecao([string]$sec) {
    $alvo = $Secoes[$sec].Ultima
    if (-not $alvo -or -not (AbaVisivel $alvo)) { $alvo = @($Secoes[$sec].Cats | Where-Object { AbaVisivel $_ })[0] }
    if ($alvo) { MostrarCategoria $alvo }
}
function MostrarCategoria([string]$nome) {
    $sec = $SecaoDe[$nome]
    if (-not $sec) { return }
    $script:CategoriaAtual = $nome
    $Secoes[$sec].Ultima = $nome
    $script:Navegando = $true
    try { $Secoes[$sec].Radio.IsChecked = $true; $Radios[$nome].IsChecked = $true } finally { $script:Navegando = $false }
    $abasVis = @($Secoes[$sec].Cats | Where-Object { AbaVisivel $_ }).Count
    $abasHost.Content = $Secoes[$sec].Abas
    $linhaAbas.Visibility = $(if ($abasVis -gt 1 -or $sec -eq 'Otimização') { 'Visible' } else { 'Collapsed' })
    if ($nome -eq $NomeInicio) { AtualizarInicio }
    $conteudo.Content = $Paineis[$nome]
    $txtTitulo.Text = $sec
    $txtSub.Text = $Subtitulos[$nome]
    $temCards = $Caixas[$nome].Count -gt 0
    $vis = $(if ($temCards) { 'Visible' } else { 'Collapsed' })
    $painelBusca.Visibility = $vis; $painelFiltros.Visibility = $vis
    $FiltroRisco.Visibility = $(if ($AbasAjustes -contains $nome) { 'Visible' } else { 'Collapsed' })
    $vApps = $(if ($sec -eq 'Apps') { 'Visible' } else { 'Collapsed' })
    $btnMarcar.Visibility = $vApps; $btnDesmarcar.Visibility = $vApps
    $script:Filtro = 'todos'; $FiltroTodos.IsChecked = $true
    $txtBusca.Text = ''
    AplicarFiltro
    $rolagem.ScrollToTop()
}

# ---------------------------------------------------------------------------
# Início: retrato do PC, estado e próximos passos (montado ao abrir)
# ---------------------------------------------------------------------------
function InicioBloco {
    $b = New-Object System.Windows.Controls.Border
    $b.Background = Pincel 'Graphite'; $b.BorderBrush = Pincel 'Borda'; $b.BorderThickness = Esp 1 1 1 1
    $b.CornerRadius = New-Object System.Windows.CornerRadius(14)
    $b.Margin = Esp 8 8 8 8
    return $b
}
function InicioRotulo([string]$t) { $x = NovoTexto $t.ToUpper() 10.5 (Pincel 'Slate'); $x.FontFamily = $FonteMono; return $x }
function InicioTile([string]$rotulo, [string]$valor, [string]$sub, $cor) {
    $b = InicioBloco; $b.Padding = Esp 18 16 18 16
    $sp = New-Object System.Windows.Controls.StackPanel
    [void]$sp.Children.Add((InicioRotulo $rotulo))
    $v = NovoTexto $valor 22 $(if ($cor) { $cor } else { Pincel 'OffWhite' }); $v.FontFamily = $FonteTitulo; $v.FontWeight = 'Bold'; $v.Margin = Esp 0 4 0 2
    $v.TextTrimming = 'CharacterEllipsis'
    $s2 = NovoTexto $sub 12 (Pincel 'Slate'); $s2.TextWrapping = 'Wrap'
    [void]$sp.Children.Add($v); [void]$sp.Children.Add($s2)
    $b.Child = $sp
    return $b
}
function InicioBarras([int]$nota) {
    $g = NovaGrade @('*', '*', '*', '*')
    $g.Height = 8; $g.VerticalAlignment = 'Center'
    for ($k = 0; $k -lt 4; $k++) {
        $seg = New-Object System.Windows.Controls.Border
        $seg.CornerRadius = New-Object System.Windows.CornerRadius(4); $seg.Margin = Esp 0 0 $(if ($k -lt 3) { 4 } else { 0 }) 0
        if ($k -lt $nota) { $seg.Background = $(if ($nota -le 1) { Pincel 'Warning' } else { Pincel 'Cyan' }) } else { $seg.Background = Cor '#232A34' }
        [void]$g.Children.Add((NaColuna $seg $k))
    }
    $g.ToolTip = "Nota $nota de 4"
    return $g
}
function InicioPasso([int]$n, [string]$titulo, [string]$texto, [string]$botao, [scriptblock]$acao, [bool]$primario, [bool]$alerta) {
    $b = New-Object System.Windows.Controls.Border
    $b.BorderBrush = Pincel 'Graphite'; $b.BorderThickness = Esp 0 1 0 0; $b.Padding = Esp 22 14 22 14
    $g = NovaGrade @('Auto', '*', 'Auto')
    $num = New-Object System.Windows.Controls.Border
    $num.Width = 28; $num.Height = 28; $num.CornerRadius = New-Object System.Windows.CornerRadius(8)
    $num.VerticalAlignment = 'Top'; $num.Margin = Esp 0 2 16 0
    if ($alerta) { $num.Background = Cor '#2A2110' } elseif ($primario) { $num.Background = Pincel 'CyanTint' } else { $num.Background = Cor '#161C25' }
    $nt = NovoTexto "$n" 12 $(if ($alerta) { Pincel 'Warning' } elseif ($primario) { Pincel 'Cyan' } else { Cor '#C9CDD3' })
    $nt.FontFamily = $FonteMono; $nt.HorizontalAlignment = 'Center'; $nt.VerticalAlignment = 'Center'
    $num.Child = $nt
    $sp = NaColuna (New-Object System.Windows.Controls.StackPanel) 1
    $sp.VerticalAlignment = 'Center'
    $t1 = NovoTexto $titulo 13.5 $(if ($alerta) { Pincel 'Warning' } else { Pincel 'OffWhite' }); $t1.FontWeight = 'SemiBold'; $t1.TextWrapping = 'Wrap'
    $t2 = NovoTexto $texto 12.5 (Pincel 'Slate'); $t2.TextWrapping = 'Wrap'; $t2.Margin = Esp 0 2 0 0
    [void]$sp.Children.Add($t1); [void]$sp.Children.Add($t2)
    $btn = NaColuna (New-Object System.Windows.Controls.Button) 2
    $btn.Style = $janela.FindResource($(if ($primario) { 'BtnPrimario' } else { 'BtnFantasma' }))
    $btn.Content = $botao; $btn.Height = 40; $btn.VerticalAlignment = 'Center'; $btn.Margin = Esp 16 0 0 0
    if ($primario) { $btn.Padding = Esp 22 0 22 0 }
    $btn.Tag = $acao
    $btn.Add_Click({ if ($script:Rodando) { return }; & $this.Tag })
    [void]$g.Children.Add($num); [void]$g.Children.Add($sp); [void]$g.Children.Add($btn)
    $b.Child = $g
    return $b
}
function AtualizarInicio {
    $p = $Paineis[$NomeInicio]
    $p.Children.Clear()
    if (-not $script:PC) { try { $script:PC = AnalisarPC } catch {} }
    $pc = $script:PC

    # modo da interface
    $topo = New-Object System.Windows.Controls.StackPanel
    $topo.Orientation = 'Horizontal'; $topo.HorizontalAlignment = 'Right'; $topo.Margin = Esp 8 4 8 0
    $lm = InicioRotulo 'Interface'; $lm.VerticalAlignment = 'Center'; $lm.Margin = Esp 0 0 6 0
    [void]$topo.Children.Add($lm)
    foreach ($mx in @(@($false, 'Simples'), @($true, 'Avançado'))) {
        $c = New-Object System.Windows.Controls.RadioButton
        $c.GroupName = 'modoUI'; $c.Style = $janela.FindResource('Chip'); $c.Content = $mx[1]; $c.Tag = $mx[0]
        $c.IsChecked = ($script:ModoAvancado -eq $mx[0])
        $c.ToolTip = $(if ($mx[0]) { 'Mostra todas as abas de otimização, inclusive Debloat, Serviços e Regedits.' } else { 'Mostra só o essencial: Recomendada, Windows e a aba da sua placa de vídeo.' })
        $c.Add_Checked({ if ($script:ModoAvancado -ne [bool]$this.Tag) { DefinirModo ([bool]$this.Tag) $true } })
        [void]$topo.Children.Add($c)
    }
    [void]$p.Children.Add($topo)
    $nVis = @($Secoes['Otimização'].Cats | Where-Object { AbaVisivel $_ }).Count
    $nTot = @($Secoes['Otimização'].Cats).Count
    $txModo = $(if ($script:ModoAvancado) { "Avançado: a Otimização mostra todas as $nTot abas, inclusive Debloat, Serviços, Regedits e Atlas." } else { "Simples: a Otimização mostra só $nVis abas (Recomendada, Windows e a da sua placa de vídeo). As outras $($nTot - $nVis) ficam escondidas." })
    $tm = NovoTexto $txModo 12 (Pincel 'Slate'); $tm.HorizontalAlignment = 'Right'; $tm.Margin = Esp 8 6 8 0; $tm.TextWrapping = 'Wrap'
    [void]$p.Children.Add($tm)

    # retrato do PC
    if ($pc) {
        $b = InicioBloco; $b.Padding = Esp 26 22 26 22
        $g = NovaGrade @('*', '380')
        $esq = New-Object System.Windows.Controls.StackPanel
        [void]$esq.Children.Add((InicioRotulo 'Seu PC'))
        $cl = NovoTexto (TituloPC $pc) 30 (CorClasse $pc.Classe); $cl.FontFamily = $FonteTitulo; $cl.FontWeight = 'Bold'; $cl.Margin = Esp 0 4 0 4
        [void]$esq.Children.Add($cl)
        $spec = "$($pc.Cpu)  ·  $($pc.Ram) GB  ·  $($pc.Disco)"
        if (@($pc.Gpus).Count) { $spec += '  ·  ' + (@($pc.Gpus | ForEach-Object { [string]$_ }) -join ' + ') }
        $t = NovoTexto $spec 12.5 (Cor '#C9CDD3'); $t.TextWrapping = 'Wrap'
        [void]$esq.Children.Add($t)
        $t = NovoTexto ((TextoGargalo $pc) + '. A classe é uma estimativa para jogos, não uma medição.') 12 (Pincel 'Slate'); $t.TextWrapping = 'Wrap'; $t.Margin = Esp 0 8 24 0
        [void]$esq.Children.Add($t)
        [void]$g.Children.Add($esq)
        $dir = NaColuna (New-Object System.Windows.Controls.StackPanel) 1
        $dir.VerticalAlignment = 'Center'
        foreach ($c in @($pc.Componentes)) {
            $lg = NovaGrade @('110', '*', '104')
            $lg.Margin = Esp 0 5 0 5
            $a1 = NovoTexto $c.Parte 12.5 (Cor '#C9CDD3'); $a1.VerticalAlignment = 'Center'
            $a1.ToolTip = [string]$c.Item
            $a3 = NaColuna (NovoTexto (RotuloParte $c.Parte $c.Nota) 11.5 (Pincel 'Slate')) 2; $a3.FontFamily = $FonteMono; $a3.VerticalAlignment = 'Center'; $a3.Margin = Esp 12 0 0 0
            [void]$lg.Children.Add($a1); [void]$lg.Children.Add((NaColuna (InicioBarras ([int]$c.Nota)) 1)); [void]$lg.Children.Add($a3)
            [void]$dir.Children.Add($lg)
        }
        [void]$g.Children.Add($dir)
        $b.Child = $g
        [void]$p.Children.Add($b)
    }

    # estado
    $ug = New-Object System.Windows.Controls.Primitives.UniformGrid
    $ug.Columns = 4
    $nAj = 0; try { $nAj = @((AjustesAplicados).Keys).Count } catch {}
    [void]$ug.Children.Add((InicioTile 'Ajustes aplicados' "$nAj" $(if ($nAj) { 'com o valor original salvo' } else { 'nenhum ainda' }) $null))
    $pct = 100; try { $pct = Get-VMNFreePercent } catch {}
    [void]$ug.Children.Add((InicioTile "Disco $($env:SystemDrive)" "$pct% livre" 'o app avisa abaixo de 15%' $(if ($pct -lt 15) { Pincel 'Warning' } else { $null })))
    $tk = $null; try { $tk = Get-VMNTasks } catch {}
    $ligada = $tk -and $tk.Limpeza -and $tk.Rapida -and $tk.Checagem
    [void]$ug.Children.Add((InicioTile 'Manutenção' $(if ($ligada) { 'Ligada' } else { 'Desligada' }) '30 min · 7 dias · diária' $(if ($ligada) { Pincel 'Cyan' } else { Cor '#C9CDD3' })))
    $chk = $null; try { $chk = Read-VMNJson (Join-Path (Get-VMNUserHome) 'checagem.json') } catch {}
    $avisos = @(); $quando = ''
    if ($chk) { $avisos = @(@($chk.achados) | Where-Object { $_ -and $_.nivel -eq 'aviso' }); try { $quando = VMNData ([string]$chk.retrato.data) } catch {} }
    if (-not $chk) { $cv = 'Nunca rodou'; $cs = 'somente leitura' }
    elseif ($avisos.Count) { $cv = "$($avisos.Count) alerta(s)"; $cs = "última em $quando" }
    else { $cv = 'Tudo certo'; $cs = "última em $quando" }
    [void]$ug.Children.Add((InicioTile 'Checagem de saúde' $cv $cs $(if ($avisos.Count) { Pincel 'Warning' } elseif ($chk) { Pincel 'Cyan' } else { Cor '#C9CDD3' })))
    [void]$p.Children.Add($ug)

    # próximos passos: o primeiro pendente ganha o botão principal
    $passos = New-Object System.Collections.ArrayList
    if ($script:Atualizacao) {
        [void]$passos.Add(@{ T = "Nova versão $($script:Atualizacao.Versao) disponível"; X = "Você tem a $VersaoApp. A atualização mantém seus backups e ajustes."; B = 'Atualizar'; A = { OfertarAtualizacao }; P = $true })
    }
    $achCk = @($script:AchadosCheckup | Where-Object { $_ -and $_.Nivel -ne 'info' })
    if ($achCk.Count) {
        $prim = $achCk | Sort-Object { if ($_.Nivel -eq 'alerta') { 0 } else { 1 } } | Select-Object -First 1
        $extra = if ($achCk.Count -gt 1) { " (+$($achCk.Count - 1) no checkup)" } else { '' }
        [void]$passos.Add(@{ T = "$($prim.Titulo)$extra"; X = $prim.Texto; B = 'Ver checkup'; A = { MostrarCheckup }; P = $true; Al = ($prim.Nivel -eq 'alerta') })
    }
    if ($avisos.Count) {
        [void]$passos.Add(@{ T = "A checagem encontrou $($avisos.Count) alerta(s)"; X = (@($avisos | Select-Object -First 2 | ForEach-Object { $_.titulo }) -join ' · '); B = 'Ver'; A = { MostrarCategoria $NomeManut }; P = $true; Al = $true })
    }
    $rp = $null; try { $rp = @(Get-ComputerRestorePoint -ErrorAction Stop | Sort-Object SequenceNumber -Descending)[0] } catch {}
    $rpData = $null; if ($rp) { try { $rpData = [Management.ManagementDateTimeConverter]::ToDateTime($rp.CreationTime) } catch {} }
    $bloqRP = BloqueiosRestauracao
    if ($bloqRP.Count) {
        [void]$passos.Add(@{ T = 'Restauração do Sistema desligada neste PC'; X = 'Outro programa desligou a política e os serviços de Cópias de Sombra. O ViegaPost pode reativar e criar o ponto (com volta).'; B = 'Reativar e criar'; A = { $FerrPonto.Botao.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent))) }; P = $true; Al = $true })
    } elseif ($rpData -and $rpData -gt (Get-Date).AddDays(-7)) {
        [void]$passos.Add(@{ T = 'Ponto de restauração recente'; X = "Último criado em $($rpData.ToString('dd/MM HH:mm')). Crie outro antes de mudanças grandes."; B = 'Criar outro'; A = { $FerrPonto.Botao.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent))) }; P = $false })
    } else {
        [void]$passos.Add(@{ T = 'Criar um ponto de restauração'; X = 'Rede de segurança antes de qualquer ajuste. Não recupera arquivos pessoais.'; B = 'Criar agora'; A = { $FerrPonto.Botao.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Button]::ClickEvent))) }; P = $true })
    }
    $classe = $(if ($pc) { ([string]$pc.Classe).ToLower() } else { '' })
    if (Test-Path -LiteralPath $ArquivoAuto) {
        [void]$passos.Add(@{ T = 'Revisar a otimização aplicada'; X = 'Veja o que foi aplicado, confira o estado ou reverta tudo.'; B = 'Abrir'; A = { MostrarCategoria $NomeAuto }; P = $false })
    } else {
        [void]$passos.Add(@{ T = "Ver a otimização recomendada$(if ($classe) { " para um PC $classe" })"; X = 'Poucos ajustes de risco baixo, todos desmarcados, cada um com o porquê.'; B = 'Abrir'; A = { MostrarCategoria $NomeAuto }; P = $true })
    }
    $rf = $null; try { $rf = Get-VMNRefresh } catch {}
    if ($rf -and $rf.Maxima -gt $rf.Atual) {
        [void]$passos.Add(@{ T = "Monitor em $($rf.Atual) Hz, mas aceita $($rf.Maxima) Hz"; X = 'Depois de formatar ou atualizar o driver, o Windows costuma voltar para 60 Hz. É o ajuste com mais efeito visível e não custa nada.'; B = 'Abrir Tela'; A = { Start-Process 'ms-settings:display-advanced' }; P = $true; Al = $true })
    } elseif ($rf) {
        [void]$passos.Add(@{ T = "Monitor em $($rf.Atual) Hz"; X = 'É a frequência máxima nesta resolução.'; B = 'Abrir Tela'; A = { Start-Process 'ms-settings:display-advanced' }; P = $false })
    }
    if (-not $ligada) {
        [void]$passos.Add(@{ T = 'Ligar a manutenção automática'; X = 'Limpeza de arquivos antigos e checagem diária do que o Windows desfaz.'; B = 'Abrir'; A = { MostrarCategoria $NomeManut }; P = $true })
    }
    $lista = InicioBloco
    $sp = New-Object System.Windows.Controls.StackPanel
    $cab = New-Object System.Windows.Controls.StackPanel; $cab.Orientation = 'Horizontal'; $cab.Margin = Esp 22 18 22 12
    $h = NovoTexto 'Próximos passos' 17 (Pincel 'OffWhite'); $h.FontFamily = $FonteTitulo; $h.FontWeight = 'SemiBold'
    $hs = NovoTexto 'nada é aplicado sem você escolher' 12.5 (Pincel 'Slate'); $hs.Margin = Esp 12 0 0 0; $hs.VerticalAlignment = 'Bottom'
    [void]$cab.Children.Add($h); [void]$cab.Children.Add($hs); [void]$sp.Children.Add($cab)
    $primeiro = $true; $n = 1
    foreach ($ps in $passos) {
        $pri = [bool]$ps.P -and $primeiro
        if ($pri) { $primeiro = $false }
        [void]$sp.Children.Add((InicioPasso $n $ps.T $ps.X $ps.B $ps.A $pri ([bool]$ps.Al)))
        $n++
    }
    $lista.Child = $sp
    [void]$p.Children.Add($lista)
}

function TodasAsCaixas { foreach ($k in $Caixas.Keys) { $Caixas[$k] } }

function ItensSelecionados {
    $vistos = @{}
    foreach ($k in $Caixas.Keys) {
        foreach ($cx in @($Caixas[$k] | Where-Object { $_.IsChecked -and $_.Tag.tipo })) {
            $chave = ChaveApp $cx.Tag
            if (-not $vistos.ContainsKey($chave)) { $vistos[$chave] = $true; $cx.Tag }
        }
    }
}
function AjustesSelecionados {
    foreach ($a in $Catalogo.ajustes) {
        $cards = $CardsPorId[[string]$a.id]
        if ((IncompativelOS $a)) { continue }
        if ($cards -and @($cards | Where-Object { $_.IsChecked }).Count -gt 0) { $a }
    }
}

function AtualizarContagem {
    foreach ($k in $Caixas.Keys) {
        if ($Caixas[$k].Count -eq 0) { continue }
        $n = @($Caixas[$k] | Where-Object { $_.IsChecked }).Count
        if ($Selos[$k]) {
            if ($n -gt 0) { $Selos[$k].Text = "$n/$($Caixas[$k].Count)"; $Selos[$k].Foreground = Pincel 'Cyan' }
            else { $Selos[$k].Text = "$($Caixas[$k].Count)"; $Selos[$k].Foreground = Pincel 'Slate' }
        }
    }
    $apps = @(ItensSelecionados).Count
    $ajL = @(AjustesSelecionados)
    $ajs = $ajL.Count
    # Contagem por seção sem repetir o mesmo item que aparece em mais de uma aba
    $Secoes['Apps'].Selo.Text = $(if ($apps) { "$apps" } else { '' })
    $Secoes['Otimização'].Selo.Text = $(if ($ajs) { "$ajs" } else { '' })
    $partes = @()
    if ($apps) { $partes += "$apps app$(if ($apps -gt 1) { 's' })" }
    if ($ajs) { $partes += "$ajs ajuste$(if ($ajs -gt 1) { 's' })" }
    $txtContagem.Text = ($partes -join ' e ') + $(if (($apps + $ajs) -gt 1) { ' selecionados' } else { ' selecionado' })
    $res = @()
    $alto = @($ajL | Where-Object { $_.risco -eq 'alto' }).Count
    $rein = @($ajL | Where-Object { $_.reiniciar }).Count
    $sem = @($ajL | Where-Object { $_.reversivel -eq $false }).Count
    if ($alto) { $res += "$alto de risco alto" }
    if ($sem) { $res += "$sem sem volta" } elseif ($ajs) { $res += 'todos com volta' }
    if ($rein) { $res += "$rein pede$(if ($rein -gt 1) { 'm' }) reinício" }
    if ($ajs -and -not ($ajL | Where-Object { $_.id -eq 'PontoRestauracao' })) { $res += 'sem ponto de restauração marcado' }
    if ($apps) { $res += 'instaladores podem abrir janelas próprias' }
    $txtResumo.Text = $res -join '  ·  '
    $chkPular.Visibility = $(if ($apps) { 'Visible' } else { 'Collapsed' })
    $barraSelecao.Visibility = $(if (($apps + $ajs) -gt 0) { 'Visible' } else { 'Collapsed' })
    if (-not $script:Rodando) { $btnIniciar.IsEnabled = (($apps + $ajs) -gt 0) }
}

$btnMarcar.Add_Click({
    $atual = $script:CategoriaAtual
    if ($AbasAjustes -contains $atual) {
        $r = MostrarDialogo 'Marcar todos?' "Isso marca TODAS as otimizações de ""$atual"", inclusive as com risco médio ou alto.`n`nConfira o ""Evite se"" de cada card antes de iniciar." @('Cancelar', 'Marcar todos') 'aviso'
        if ($r -ne 'Marcar todos') { return }
    }
    foreach ($c in $Caixas[$atual]) { if ($c.IsEnabled -and $c.Tag.risco -ne 'alto' -and $c.Tag.reversivel -ne $false) { $c.IsChecked = $true } }
})
$btnDesmarcar.Add_Click({ foreach ($c in $Caixas[$script:CategoriaAtual]) { $c.IsChecked = $false } })
$btnLimpar.Add_Click({ foreach ($c in (TodasAsCaixas)) { $c.IsChecked = $false } })

# ---------------------------------------------------------------------------
# Console colorido
# ---------------------------------------------------------------------------
function AdicionarLinha([string]$linha) {
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.FontFamily = $FonteMono
    $tb.FontSize = 12
    $tb.TextWrapping = 'Wrap'
    $tb.Margin = Esp 0 1 0 1
    $hora = ''; $msg = $linha
    if ($linha -match '^\[(\d\d:\d\d:\d\d)\] (.*)$') { $hora = $Matches[1]; $msg = $Matches[2] }
    $cor = Pincel 'OffWhite'
    if     ($msg -match '^=====')                         { $cor = Pincel 'Cyan' }
    elseif ($msg -match '^\s+OK\b|SHA-256 confere')       { $cor = Pincel 'Success' }
    elseif ($msg -match '^\s+x |falhou|ERRO|!!|Falharam') { $cor = Pincel 'Warning' }
    elseif ($msg -match '^\s+[=>]|^\s{4}')                { $cor = Pincel 'Slate' }
    if ($hora) {
        $r1 = New-Object System.Windows.Documents.Run("$hora  ")
        $r1.Foreground = Cor '#4A525E'
        [void]$tb.Inlines.Add($r1)
    }
    $r2 = New-Object System.Windows.Documents.Run($msg)
    $r2.Foreground = $cor
    [void]$tb.Inlines.Add($r2)
    [void]$painelLog.Children.Add($tb)
    $txtUltima.Text = $msg.Trim()
    $rolagemLog.ScrollToEnd()
}
AdicionarLinha "===== $NomeApp v$VersaoApp pronto ====="
AdicionarLinha "    catálogo: $CaminhoCatalogo"
AdicionarLinha "    tudo vem desmarcado: escolha os apps e otimizações no menu à esquerda."

# ---------------------------------------------------------------------------
# Execução
# ---------------------------------------------------------------------------
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(250)

function MostrarConsole([bool]$mostrar) {
    $consoleBorda.Visibility = $(if ($mostrar) { 'Visible' } else { 'Collapsed' })
    $btnConsole.Content = $(if ($mostrar) { 'Esconder console' } else { 'Mostrar console' })
}
$btnConsole.Add_Click({ MostrarConsole ($consoleBorda.Visibility -ne 'Visible') })

function Travar([bool]$travar) {
    $script:Rodando = $travar
    foreach ($c in (TodasAsCaixas)) { $c.IsEnabled = (-not $travar) -and -not (IncompativelOS $c.Tag) }
    foreach ($b in $btnMarcar, $btnDesmarcar, $btnLimpar, $chkPular, $FerrPonto.Botao, $FerrPadrao.Botao) { $b.IsEnabled = -not $travar }
    foreach ($b in $BotoesAcao) { $b.IsEnabled = -not $travar }
    $btnIniciar.IsEnabled = -not $travar
    if ($travar) { $btnIniciar.Content = 'EXECUTANDO...'; MostrarConsole $true } else { $btnIniciar.Content = 'REVISAR E APLICAR' }
}

$timer.Add_Tick({
    $s = $script:sync
    $linha = $null
    while ($s.Log.TryDequeue([ref]$linha)) { AdicionarLinha $linha }
    if ($s.Total -gt 0) {
        $barra.Value = [Math]::Min(100, [int](100 * $s.Feito / $s.Total))
        $txtStatus.Text = "EXECUTANDO  $($s.Feito)/$($s.Total)"
    }
    if ($s.Terminou) {
        $timer.Stop()
        $barra.Value = 100
        Travar $false
        AtualizarContagem
        AtualizarFerramentas
        if ($script:TxtPlanoAtual) { $script:TxtPlanoAtual.Text = NomePlanoAtual }
        if ($script:ModoAuto) { ConcluirAuto $s }
        try { $script:PS.EndInvoke($script:Handle); $script:PS.Dispose(); $script:RS.Close() } catch {}

        if ($s.Falhas.Count -gt 0) {
            $txtStatus.Text = 'CONCLUÍDO COM AVISOS'; $txtStatus.Foreground = Pincel 'Warning'
            $msg = "Alguns itens não deram certo (detalhes no console):`n`n- " + ($s.Falhas -join "`n- ")
            $tom = 'aviso'
        } else {
            $txtStatus.Text = '[ OK ] CONCLUÍDO'; $txtStatus.Foreground = Pincel 'Success'
            $msg = 'Tudo pronto.'
            $tom = 'ok'
        }
        if ($s.Reiniciar) {
            $msg += "`n`nAlguns itens precisam reiniciar o PC para valer."
            if ((MostrarDialogo 'Concluído' $msg @('Depois', 'Reiniciar agora') $tom) -eq 'Reiniciar agora') { Restart-Computer -Force }
        } else {
            [void](MostrarDialogo 'Concluído' $msg @('Fechar') $tom)
        }
    }
})

function BloqueiosRestauracao {
    # Somente leitura: o que impede criar ponto de restauração neste PC.
    $b = @()
    try {
        $p = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore' -ErrorAction Stop
        if ($p.PSObject.Properties['DisableSR'] -and [int]$p.DisableSR -ne 0) { $b += 'política DisableSR (Restauração desligada)' }
        if ($p.PSObject.Properties['DisableConfig'] -and [int]$p.DisableConfig -ne 0) { $b += 'política DisableConfig (configuração bloqueada)' }
    } catch {}
    foreach ($sv in @(@('VSS', 'Cópias de Sombra de Volume'), @('swprv', 'Provedor de Cópias de Sombra'))) {
        try { if ([int](Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($sv[0])" -ErrorAction Stop).Start -eq 4) { $b += "serviço $($sv[1]) ($($sv[0])) desabilitado" } } catch {}
    }
    return ,@($b)
}
function IniciarExecucao($itens, $ajustes, $sessao = $null) {
    $ajustes = @($ajustes)
    if (@($ajustes | Where-Object { $_.id -eq 'PontoRestauracao' }).Count) {
        $bloq = BloqueiosRestauracao
        if ($bloq.Count) {
            $msg = "A Restauração do Sistema está desligada neste PC, então o ponto de restauração vai falhar:`n`n- " + ($bloq -join "`n- ") + "`n`nIsso costuma ser feito por outros otimizadores (o ViegaPost não desliga isso). Reativar volta ao padrão do Windows; os valores atuais ficam salvos e ""Voltar ajustes ao padrão"" desfaz."
            $r = MostrarDialogo 'Restauração do Sistema desligada' $msg @('Cancelar', 'Continuar sem ponto', 'Reativar e criar ponto') 'aviso'
            if ($r -eq 'Cancelar' -or -not $r) { return }
            if ($r -eq 'Continuar sem ponto') {
                $ajustes = @($ajustes | Where-Object { $_.id -ne 'PontoRestauracao' })
                if (-not $ajustes.Count -and -not @($itens).Count) { return }
            } else {
                $ajustes = @($ajustes | ForEach-Object {
                    if ($_.id -eq 'PontoRestauracao') { $c = $_ | Select-Object *; $c | Add-Member -NotePropertyName reativar -NotePropertyValue $true -Force; $c } else { $_ }
                })
            }
        }
    }
    $itens = @($itens); $ajustes = @($ajustes)
    if (-not $sessao -and (Test-Path -LiteralPath $ArquivoAutoBackup) -and @($ajustes | Where-Object { $_.id -ne 'ReverterSessao' }).Count) {
        [void](MostrarDialogo 'Sessão pendente' 'Reverta a sessão automática antes de aplicar ou desfazer ajustes manuais. Isso evita misturar históricos sobre o mesmo recurso.' @('OK') 'aviso')
        return
    }
    Travar $true
    $barra.Value = 0
    $painelLog.Children.Clear()
    $txtStatus.Text = 'EXECUTANDO'; $txtStatus.Foreground = Pincel 'Cyan'

    $script:sync = [hashtable]::Synchronized(@{
        Log       = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
        Feito     = 0
        Total     = $itens.Count + $ajustes.Count
        Terminou  = $false
        Reiniciar = $false
        Falhas    = @()
        SessaoArquivo = $sessao
    })
    $pastaLog = Join-Path $Base 'logs'
    try { New-Item -ItemType Directory -Path $pastaLog -Force | Out-Null } catch { $pastaLog = $env:TEMP }
    $arquivoLog = Join-Path $pastaLog ('viegapost_' + (Get-Date -Format 'yyyy-MM-dd_HH-mm') + '.txt')

    $script:RS = [runspacefactory]::CreateRunspace()
    $script:RS.ApartmentState = 'STA'
    $script:RS.Open()
    $script:PS = [powershell]::Create()
    $script:PS.Runspace = $script:RS
    [void]$script:PS.AddScript($Trabalhador).
        AddArgument($script:sync).AddArgument($itens).AddArgument($ajustes).
        AddArgument([bool]$chkPular.IsChecked).AddArgument($arquivoLog).AddArgument($Base)
    $script:Handle = $script:PS.BeginInvoke()
    $timer.Start()
}

$btnIniciar.Add_Click({
    $itens = @(ItensSelecionados)
    $ajustes = @(AjustesSelecionados)
    if (($itens.Count + $ajustes.Count) -eq 0) { return }

    $texto = "Vou instalar $($itens.Count) app(s) e aplicar $($ajustes.Count) otimização(ões).`n`nPode levar um tempo, e alguns instaladores abrem janelas próprias."
    $tom = 'info'
    $altos = @($ajustes | Where-Object { $_.risco -eq 'alto' })
    if ($altos.Count) {
        $texto += "`n`nRISCO ALTO marcado:`n- " + (($altos | ForEach-Object { $_.nome }) -join "`n- ")
        $tom = 'aviso'
    }
    if ($ajustes.Count -gt 0 -and -not ($ajustes | Where-Object { $_.id -eq 'PontoRestauracao' })) {
        $texto += "`n`nO ponto de restauração não está marcado. Os valores de registro e serviços ficam salvos para ""Voltar ajustes ao padrão"", e o ponto de restauração é uma proteção adicional, não um backup dos seus arquivos."
        $tom = 'aviso'
    }
    if ((MostrarDialogo 'Pronto para começar?' $texto @('Cancelar', 'Começar') $tom) -eq 'Começar') { IniciarExecucao $itens $ajustes }
})

# ---------------------------------------------------------------------------
# Diagnóstico de travamentos (tela azul/preta): lê o código do erro e aponta suspeitos
# ---------------------------------------------------------------------------
$MapaBugcheck = @{
    0xEF  = @('CRITICAL_PROCESS_DIED', 'processo', 'Um processo essencial do Windows terminou. Investigue o dump e os eventos; o código sozinho não identifica a causa.')
    0xF4  = @('CRITICAL_OBJECT_TERMINATION', 'processo', 'Um processo essencial foi encerrado (serviços agrupados, disco ou antivírus).')
    0x116 = @('VIDEO_TDR_FAILURE', 'video', 'O driver de vídeo parou de responder (driver, HAGS, MPO, overclock da placa, dois monitores).')
    0x117 = @('VIDEO_TDR_TIMEOUT', 'video', 'O driver de vídeo demorou demais para responder.')
    0x119 = @('VIDEO_SCHEDULER_INTERNAL_ERROR', 'video', 'Erro no agendamento da placa de vídeo (HAGS, driver).')
    0x10E = @('VIDEO_MEMORY_MANAGEMENT_INTERNAL', 'video', 'Erro de memória do driver de vídeo.')
    0x141 = @('VIDEO_ENGINE_TIMEOUT_DETECTED', 'video', 'A placa de vídeo travou.')
    0x9F  = @('DRIVER_POWER_STATE_FAILURE', 'energia', 'Um driver falhou ao entrar/sair de economia de energia (USB, rede, placa de vídeo).')
    0x133 = @('DPC_WATCHDOG_VIOLATION', 'energia', 'Um driver travou o processador (rede, áudio, USB, SSD ou vídeo).')
    0xA   = @('IRQL_NOT_LESS_OR_EQUAL', 'hardware', 'Driver ou memória RAM instável.')
    0xD1  = @('DRIVER_IRQL_NOT_LESS_OR_EQUAL', 'energia', 'Um driver acessou memória errada (rede, áudio, USB, vídeo).')
    0x1A  = @('MEMORY_MANAGEMENT', 'hardware', 'Possíveis causas incluem RAM instável: perfil DOCP/XMP, pente com defeito ou mau contato.')
    0x50  = @('PAGE_FAULT_IN_NONPAGED_AREA', 'hardware', 'RAM instável ou driver com defeito.')
    0x3B  = @('SYSTEM_SERVICE_EXCEPTION', 'hardware', 'Driver com defeito ou RAM instável.')
    0x7E  = @('SYSTEM_THREAD_EXCEPTION_NOT_HANDLED', 'hardware', 'Driver com defeito (veja qual no minidump) ou RAM.')
    0x139 = @('KERNEL_SECURITY_CHECK_FAILURE', 'hardware', 'Driver com defeito ou RAM instável.')
    0x124 = @('WHEA_UNCORRECTABLE_ERROR', 'hardware', 'Erro de hardware: overclock/undervolt, DOCP/XMP, temperatura ou fonte.')
    0x1E  = @('KMODE_EXCEPTION_NOT_HANDLED', 'hardware', 'Driver com defeito ou RAM.')
    0x7A  = @('KERNEL_DATA_INPAGE_ERROR', 'hardware', 'O Windows não conseguiu ler dados da memória virtual: SSD/cabo com problema ou RAM instável.')
    0x34  = @('CACHE_MANAGER', 'hardware', 'Erro no cache de arquivos: possível instabilidade de RAM (ou disco).')
    0x77  = @('KERNEL_STACK_INPAGE_ERROR', 'hardware', 'Falha ao ler do disco/arquivo de paginação: SSD ou RAM.')
    0xC2  = @('BAD_POOL_CALLER', 'hardware', 'Driver com defeito ou RAM.')
    0x19  = @('BAD_POOL_HEADER', 'hardware', 'Memória do kernel corrompida: RAM instável ou driver.')
    0x4E  = @('PFN_LIST_CORRUPT', 'hardware', 'Lista de memória corrompida: investigar RAM e drivers.')
}
$SuspeitosPorTipo = @{
    processo = @('Proc_SvcHostThreshold', 'Atlas_SvcHostSplit', 'Proc_CdpManual', 'Svc_AreaRemota', 'Svc_PCA', 'Svc_TrkWks', 'Reg_ServicoIA')
    video    = @('HAGS', 'Corr_MPO', 'NV_PerfilDesempenho', 'NV_BaixaLatencia', 'NV_EnergiaMaxima', 'AMD_AntiLagGlobal', 'OtimizacaoJanela', 'Sis_PrioridadeCPU')
    energia  = @('Atlas_UsbSemSuspensao', 'Atlas_EnergiaRede', 'PowerThrottling', 'AtivarPlano', 'NV_EnergiaMaxima')
    hardware = @('Atlas_EnergiaRede', 'AMD_AntiLagGlobal')
}

function LerTravamentos {
    $lista = New-Object System.Collections.ArrayList
    try {
        foreach ($ev in @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41 } -MaxEvents 15 -ErrorAction Stop)) {
            $x = [xml]$ev.ToXml()
            $cod = [int64](@($x.Event.EventData.Data | Where-Object { $_.Name -eq 'BugcheckCode' })[0].'#text')
            [void]$lista.Add([pscustomobject]@{ Quando = $ev.TimeCreated; Codigo = $cod })
        }
    } catch {}
    try {
        foreach ($ev in @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 1001; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting' } -MaxEvents 15 -ErrorAction Stop)) {
            $m = [regex]::Match($ev.Message, '0x([0-9a-fA-F]{8})')
            if ($m.Success) {
                $cod = [Convert]::ToInt64($m.Groups[1].Value, 16)
                if (-not @($lista | Where-Object { $_.Codigo -eq $cod -and [math]::Abs(($_.Quando - $ev.TimeCreated).TotalMinutes) -lt 10 }).Count) {
                    [void]$lista.Add([pscustomobject]@{ Quando = $ev.TimeCreated; Codigo = $cod })
                }
            }
        }
    } catch {}
    return @($lista | Sort-Object Quando -Descending)
}

function AjustesAplicados {
    $ids = @{}
    try {
        $b = Get-Content $ArquivoBackup -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($pp in $b.PSObject.Properties) { if ($pp.Value.aj) { $ids[[string]$pp.Value.aj] = $true } }
    } catch {}
    return $ids
}

$FerrDiag.Botao.Add_Click({
    if ($script:Rodando) { return }
    $trav = @(LerTravamentos | Where-Object { $_.Quando -gt (Get-Date).AddDays(-14) })
    $dumps = @(Get-ChildItem (Join-Path $env:SystemRoot 'Minidump') -Filter *.dmp -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    $aplicados = AjustesAplicados
    $tipos = @{}
    $txt = ''
    if (-not $trav.Count) {
        $txt = "Não achei registros de travamento nos últimos 14 dias.`n`nSe o PC reiniciou mesmo assim, o Windows pode não ter conseguido gravar o erro (queda de energia, fonte, temperatura)."
    } else {
        $txt = "Eventos encontrados nos últimos 14 dias (consulta limitada): $($trav.Count)`n"
        foreach ($t in ($trav | Select-Object -First 6)) {
            $info = $MapaBugcheck[[int]$t.Codigo]
            $hex = '0x{0:X}' -f $t.Codigo
            if ($t.Codigo -eq 0) { $txt += "`n• $($t.Quando.ToString('dd/MM HH:mm')): desligou sem código (energia, fonte, temperatura ou travamento total)"; $tipos['energia'] = $true }
            elseif ($info) { $txt += "`n• $($t.Quando.ToString('dd/MM HH:mm')): $hex $($info[0])`n   $($info[2])"; $tipos[$info[1]] = $true }
            else { $txt += "`n• $($t.Quando.ToString('dd/MM HH:mm')): $hex (código pouco comum: veja o minidump com o WhoCrashed ou BlueScreenView)"; $tipos['hardware'] = $true }
        }
    }
    $codHw = @($trav | Where-Object { $MapaBugcheck[[int]$_.Codigo] -and $MapaBugcheck[[int]$_.Codigo][1] -eq 'hardware' } | ForEach-Object { $_.Codigo } | Select-Object -Unique)
    if ($codHw.Count -ge 3) { $txt += "`n`nATENÇÃO: $($codHw.Count) códigos DIFERENTES de memória/driver. Esse padrão (cada tela azul com um erro diferente) justifica investigar memória e drivers; não confirma a causa: perfil DOCP/EXPO/XMP que a placa/processador não aguenta, pente com mau contato ou com defeito." }
    try {
        $resA = Get-Content $ArquivoAuto -Raw -Encoding UTF8 | ConvertFrom-Json
        $dtA = [datetime]::ParseExact(([string]$resA.data), 'dd/MM/yyyy HH:mm', $null)
        $antes = @(LerTravamentos | Where-Object { $_.Quando -lt $dtA -and $_.Quando -gt $dtA.AddDays(-14) }).Count
        $depois = @($trav | Where-Object { $_.Quando -ge $dtA }).Count
        $txt += "`n`nOtimização automática aplicada em $($resA.data): $antes evento(s) encontrados nos 14 dias antes, $depois depois. Períodos e horas de uso diferentes; a comparação não prova causalidade."
        if ($antes -eq 0 -and $depois -gt 0) { $txt += " Como os travamentos começaram depois dela, vale testar o REVERTER TUDO por um dia para descartar o app." }
    } catch {}
    if ($dumps.Count) { $txt += "`n`nMinidumps em C:\Windows\Minidump: $($dumps.Count) (o mais novo: $($dumps[0].LastWriteTime.ToString('dd/MM HH:mm'))). Programas como WhoCrashed ou BlueScreenView podem apontar módulos envolvidos; isso não confirma a causa raiz." }
    $susp = New-Object System.Collections.ArrayList
    $lista = if ($tipos.Count) { @($tipos.Keys | ForEach-Object { $SuspeitosPorTipo[$_] }) } else { @($SuspeitosPorTipo.Values | ForEach-Object { $_ }) }
    foreach ($id in ($lista | Select-Object -Unique)) {
        if (-not $id -or -not $aplicados.ContainsKey($id)) { continue }
        $a = $AjustesPorId[$id]
        if (-not $a -and $id -eq 'AtivarPlano') { $a = [pscustomobject]@{ id = 'AtivarPlano'; nome = 'Plano de energia ativado pelo VIEGA POST' } }
        if (-not $a -and $id -eq 'Atlas_SvcHostSplit') { $a = [pscustomobject]@{ id = 'Atlas_SvcHostSplit'; nome = 'Agrupar serviços (método Atlas, versão antiga)'; reiniciar = $true } }
        if ($a) { [void]$susp.Add($a) }
    }
    if ($tipos['hardware']) { $txt += "`n`nPara erros de RAM/hardware: desligue o DOCP/EXPO/XMP na BIOS por um dia (ou rode o teste de memória do OCCT). Se parar de travar, a memória não aguenta aquele perfil." }
    if ($susp.Count) {
        $txt += "`n`nAjustes do VIEGA POST aplicados neste PC que podem ter relação:`n" + (@($susp | ForEach-Object { "  - $($_.nome)" }) -join "`n")
        $txt += "`n`n'Desfazer suspeitos' volta só esses itens ao valor original. Depois, use o PC normalmente: a ausência de novos travamentos é uma pista, não prova a causa. Compare também drivers, carga e hardware."
        if ((MostrarDialogo 'Diagnóstico de travamentos' $txt @('Fechar', 'Desfazer suspeitos') 'aviso') -eq 'Desfazer suspeitos') {
            IniciarExecucao @() @($susp | ForEach-Object { PedidoDesfazer $_ })
        }
    } else {
        $txt += "`n`nNenhum ajuste do VIEGA POST ligado a esse tipo de erro está aplicado. Isso não descarta alterações do app ou de outros programas; investigue os dumps e a linha do tempo."
        [void](MostrarDialogo 'Diagnóstico de travamentos' $txt @('OK') 'aviso')
    }
})

$FerrPonto.Botao.Add_Click({
    $r = MostrarDialogo 'Criar ponto de restauração' "Vou criar agora um ponto na Restauração do Sistema chamado ""Antes do Viega Post"".`n`nLeva de 30 segundos a alguns minutos. Para voltar a ele: Iniciar > ""Criar um ponto de restauração"" > Restauração do Sistema." @('Cancelar', 'Criar agora')
    if ($r -eq 'Criar agora') { IniciarExecucao @() @($AjustesPorId['PontoRestauracao']) }
})

$FerrPadrao.Botao.Add_Click({
    $n = ContarBackup
    if ($n -eq 0) {
        [void](MostrarDialogo 'Nada para voltar' "Nenhuma otimização foi aplicada pelo VIEGA POST neste PC (ou já foi revertida).`n`nPara voltar o Windows inteiro a um estado anterior, use a Restauração do Sistema." @('OK'))
        return
    }
    $texto = "Vou devolver $n valor(es) de registro, serviços e energia ao que eram ANTES do VIEGA POST.`n`nNão voltam por aqui:`n- apps removidos (reinstale pela Microsoft Store)`n- WSL (Recursos do Windows)`n- perfil NVIDIA (Painel NVIDIA > Restaurar)`n`nA Restauração do Sistema também tem limites: não recupera arquivos pessoais excluídos. Vai pedir para reiniciar."
    if ((MostrarDialogo 'Voltar ajustes ao padrão?' $texto @('Cancelar', 'Voltar ao padrão') 'aviso') -eq 'Voltar ao padrão') {
        IniciarExecucao @() @([pscustomobject]@{ id = 'RestaurarPadrao'; nome = 'Voltar ajustes ao padrão'; reiniciar = $true })
    }
})

# ---------------------------------------------------------------------------
# Diagnósticos e checkup (rodam em segundo plano; só leem o sistema)
# ---------------------------------------------------------------------------
$script:AchadosCheckup = @()
$ModDiag = Join-Path $Base 'Diagnostico\Diagnostico.psm1'
$ModCheck = Join-Path $Base 'Checkup\Checkup.psm1'
function MostrarRelatorio([string]$titulo, $cards, [string]$rodape = '') {
    $cards = @($cards | Where-Object { $_ })
    $w = New-Object System.Windows.Window
    $w.Title = $titulo; $w.Width = 720; $w.SizeToContent = 'Height'; $w.MaxHeight = [Math]::Min(820, [System.Windows.SystemParameters]::WorkArea.Height - 40)
    $w.WindowStyle = 'None'; $w.AllowsTransparency = $true; $w.Background = [System.Windows.Media.Brushes]::Transparent; $w.ResizeMode = 'NoResize'; $w.ShowInTaskbar = $false
    $w.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI')
    $borda = New-Object System.Windows.Controls.Border
    $borda.Background = Cor '#1C2128'; $borda.BorderBrush = Cor '#2F3640'; $borda.BorderThickness = Esp 1 1 1 1
    $borda.CornerRadius = New-Object System.Windows.CornerRadius(14); $borda.Margin = Esp 18 18 18 18; $borda.Padding = Esp 24 20 24 18
    $dock = New-Object System.Windows.Controls.DockPanel
    $topo = NovoTexto $titulo 18 (Pincel 'OffWhite'); $topo.FontFamily = $FonteTitulo; $topo.FontWeight = 'Bold'; $topo.Margin = Esp 0 0 0 12
    [System.Windows.Controls.DockPanel]::SetDock($topo, 'Top'); [void]$dock.Children.Add($topo)
    $bts = New-Object System.Windows.Controls.StackPanel; $bts.Orientation = 'Horizontal'; $bts.HorizontalAlignment = 'Right'; $bts.Margin = Esp 0 14 0 0
    [System.Windows.Controls.DockPanel]::SetDock($bts, 'Bottom'); [void]$dock.Children.Add($bts)
    $bCopiar = New-Object System.Windows.Controls.Button; $bCopiar.Content = 'Copiar relatório'; $bCopiar.Style = $janela.FindResource('BtnFantasma'); $bCopiar.Height = 38; $bCopiar.Margin = Esp 0 0 10 0
    $txtCopia = ConvertTo-VDGTexto $titulo $cards
    $bCopiar.Tag = $txtCopia
    $bCopiar.Add_Click({ try { [System.Windows.Clipboard]::SetText([string]$this.Tag); $this.Content = 'Copiado' } catch {} })
    $bFechar = New-Object System.Windows.Controls.Button; $bFechar.Content = 'Fechar'; $bFechar.Style = $janela.FindResource('BtnPrimario'); $bFechar.Height = 38; $bFechar.Padding = Esp 22 0 22 0
    $bFechar.Add_Click({ [System.Windows.Window]::GetWindow($this).Close() })
    [void]$bts.Children.Add($bCopiar); [void]$bts.Children.Add($bFechar)
    $sv = New-Object System.Windows.Controls.ScrollViewer; $sv.VerticalScrollBarVisibility = 'Auto'
    $pilha = New-Object System.Windows.Controls.StackPanel
    $cores = @{ ok = '#2ECC71'; aviso = '#FFB020'; critico = '#FF5C5C'; semdados = '#8A8F98' }
    foreach ($c in $cards) {
        $cor = $cores[[string]$c.Veredito]; if (-not $cor) { $cor = '#8A8F98' }
        $b = New-Object System.Windows.Controls.Border
        $b.Background = Cor '#161B22'; $b.BorderBrush = Cor '#262C35'; $b.BorderThickness = Esp 1 1 1 1; $b.CornerRadius = New-Object System.Windows.CornerRadius(10)
        $b.Padding = Esp 16 12 16 12; $b.Margin = Esp 0 0 0 10
        $sp = New-Object System.Windows.Controls.StackPanel
        $g = NovaGrade @('*', 'Auto')
        $t = NovoTexto ([string]$c.Titulo) 14 (Pincel 'OffWhite'); $t.FontWeight = 'SemiBold'; $t.TextWrapping = 'Wrap'
        $selo = New-Object System.Windows.Controls.Border; $selo.CornerRadius = New-Object System.Windows.CornerRadius(5); $selo.Padding = Esp 8 2 8 2
        $selo.Background = Cor ('#26' + $cor.Substring(1)); $selo.BorderBrush = Cor $cor; $selo.BorderThickness = Esp 1 1 1 1; $selo.VerticalAlignment = 'Top'; $selo.Margin = Esp 10 0 0 0
        $ts = NovoTexto ([string]$c.Selo) 10 (Cor $cor); $ts.FontFamily = $FonteMono; $ts.FontWeight = 'Bold'; $selo.Child = $ts
        [void]$g.Children.Add((NaColuna $t 0)); [void]$g.Children.Add((NaColuna $selo 1)); [void]$sp.Children.Add($g)
        if ($c.Meta) { $m = NovoTexto ([string]$c.Meta) 11 (Pincel 'Slate'); $m.FontFamily = $FonteMono; $m.Margin = Esp 0 3 0 0; $m.TextWrapping = 'Wrap'; [void]$sp.Children.Add($m) }
        if ($c.Motivos) { $mo = NovoTexto ([string]$c.Motivos) 12.5 (Cor '#C9CDD3'); $mo.TextWrapping = 'Wrap'; $mo.Margin = Esp 0 8 0 0; $mo.LineHeight = 18; [void]$sp.Children.Add($mo) }
        $mets = @(); if ($c.Metricas) { $mets = @($c.Metricas | ForEach-Object { $_ }) }
        if ($mets.Count) {
            $gm = NovaGrade @('220', '*'); $gm.Margin = Esp 0 10 0 0
            $linha = 0
            foreach ($x in $mets) {
                [void]$gm.RowDefinitions.Add((New-Object System.Windows.Controls.RowDefinition))
                $k = NovoTexto ([string]$x.Nome) 11.5 (Pincel 'Slate'); $k.TextWrapping = 'Wrap'; $k.Margin = Esp 0 2 10 2
                $v = NovoTexto ([string]$x.Valor) 11.5 (Pincel 'OffWhite'); $v.TextWrapping = 'Wrap'; $v.Margin = Esp 0 2 0 2
                [System.Windows.Controls.Grid]::SetRow($k, $linha); [System.Windows.Controls.Grid]::SetRow($v, $linha)
                [void]$gm.Children.Add((NaColuna $k 0)); [void]$gm.Children.Add((NaColuna $v 1)); $linha++
            }
            [void]$sp.Children.Add($gm)
        }
        $b.Child = $sp; [void]$pilha.Children.Add($b)
    }
    if ($rodape) { $r = NovoTexto $rodape 11 (Pincel 'Slate'); $r.TextWrapping = 'Wrap'; $r.Margin = Esp 2 4 0 0; [void]$pilha.Children.Add($r) }
    $sv.Content = $pilha; [void]$dock.Children.Add($sv)
    $borda.Child = $dock; $w.Content = $borda
    $w.Add_MouseLeftButtonDown({ try { $this.DragMove() } catch {} })
    if ($janela.IsVisible) { $w.Owner = $janela; $w.WindowStartupLocation = 'CenterOwner' } else { $w.WindowStartupLocation = 'CenterScreen' }
    [void]$w.ShowDialog()
}

$script:DiagJob = $null
$timerDiag = New-Object System.Windows.Threading.DispatcherTimer
$timerDiag.Interval = [TimeSpan]::FromMilliseconds(300)
function IniciarDiagnostico($ferr, [string]$op, [string]$titulo, [string]$codigo, [bool]$silencioso = $false, [hashtable]$extra = $null) {
    if ($script:DiagJob) {
        if (-not $silencioso) { [void](MostrarDialogo $titulo 'Espere o diagnóstico que está rodando terminar.' @('OK') 'aviso') }
        return
    }
    $prog = [hashtable]::Synchronized(@{ Texto = 'Lendo o sistema…'; Pct = 0 })
    if ($extra) { foreach ($k in $extra.Keys) { $prog[$k] = $extra[$k] } }
    $ps = [powershell]::Create()
    [void]$ps.AddScript($codigo); [void]$ps.AddArgument($ModDiag); [void]$ps.AddArgument($ModCheck); [void]$ps.AddArgument($prog)
    $script:DiagJob = @{ PS = $ps; H = $ps.BeginInvoke(); Ferr = $ferr; Op = $op; Titulo = $titulo; Prog = $prog; Sub = $(if ($ferr) { $ferr.Sub.Text }); Silencioso = $silencioso }
    if ($ferr) { $ferr.Sub.Text = 'Rodando…'; $ferr.Botao.IsEnabled = $false }
    $timerDiag.Start()
}
$timerDiag.Add_Tick({
    $j = $script:DiagJob
    if (-not $j) { $timerDiag.Stop(); return }
    if (-not $j.H.IsCompleted) {
        if ($j.Ferr) { $pct = [int](100 * [double]$j.Prog.Pct); $j.Ferr.Sub.Text = "$($j.Prog.Texto)$(if ($pct -gt 0) { " ($pct%)" })" }
        return
    }
    $timerDiag.Stop(); $script:DiagJob = $null
    $res = @(); $erro = $null
    try { $res = @($j.PS.EndInvoke($j.H)); if ($j.PS.HadErrors -and -not $res.Count) { throw $j.PS.Streams.Error[-1].Exception } }
    catch { $ex = $_.Exception; while ($ex.InnerException) { $ex = $ex.InnerException }; $erro = $ex.Message }
    finally { try { $j.PS.Dispose() } catch {} }
    if ($j.Ferr) { $j.Ferr.Sub.Text = $j.Sub; $j.Ferr.Botao.IsEnabled = $true }
    if ($j.Op -eq 'checkup') {
        $script:AchadosCheckup = @($res | Where-Object { $_ -and $_.PSObject.Properties['Nivel'] })
        if ($script:CategoriaAtual -eq $NomeInicio) { AtualizarInicio }
        if ($j.Silencioso) { return }
        if ($erro) { [void](MostrarDialogo $j.Titulo "Não foi possível ler o sistema agora.`n`n$erro" @('OK') 'aviso'); return }
        MostrarCheckup; return
    }
    if ($j.Op -eq 'medir') { ConcluirMedicao $j $res $erro; return }
    if ($erro) { [void](MostrarDialogo $j.Titulo "O diagnóstico não terminou.`n`n$erro" @('OK') 'aviso'); return }
    AdicionarLinha "    $($j.Titulo): concluído."
    MostrarRelatorio $j.Titulo $res 'Só leitura: nada foi alterado no PC. "Copiar relatório" leva o texto para a área de transferência.'
})
function MostrarCheckup {
    $ach = @($script:AchadosCheckup)
    $ordem = @{ alerta = 0; aviso = 1; info = 2 }
    $cards = @($ach | Sort-Object { $ordem[[string]$_.Nivel] } | ForEach-Object { ConvertTo-VCKCard $_ })
    if (-not $cards.Count) { $cards = @(New-VDGCard 'Nada a corrigir' '' 'ok' 'TUDO CERTO' 'Memória, BIOS, processador e Windows sem problemas conhecidos nas leituras disponíveis.' @()) }
    MostrarRelatorio 'Checkup do PC' $cards "Processador: $NomeCPU. Só leitura. Itens de BIOS (XMP/EXPO, atualização) são feitos por você, no setup da placa-mãe."
}
$CodCheckup = 'param($md, $mc, $p) Import-Module $mc -Force; Get-VCKAchados (Get-VCKDados)'
$FerrCheckup.Botao.Add_Click({ IniciarDiagnostico $FerrCheckup 'checkup' 'Checkup do PC' $CodCheckup })
$FerrHw.Botao.Add_Click({ IniciarDiagnostico $FerrHw 'hw' 'Erros de hardware' 'param($md, $mc, $p) Import-Module $md -Force; Invoke-VDGHardwareCheck 7' })
$FerrDiscos.Botao.Add_Click({ IniciarDiagnostico $FerrDiscos 'discos' 'Saúde dos discos' 'param($md, $mc, $p) Import-Module $md -Force; Invoke-VDGDiskCheck' })
$FerrRede.Botao.Add_Click({
    $r = MostrarDialogo 'Teste de rede' "Mede latência, jitter e perda até o roteador e a internet, o DNS, a velocidade de download e upload (servidor público speed.cloudflare.com) e a latência com a conexão cheia (bufferbloat).`n`nLeva uns 30 segundos e usa dados: em conexão rápida, algumas centenas de MB. Pause downloads e streams antes para o resultado valer." @('Cancelar', 'Testar agora')
    if ($r -eq 'Testar agora') { IniciarDiagnostico $FerrRede 'rede' 'Diagnóstico de rede' 'param($md, $mc, $p) Import-Module $md -Force; Invoke-VDGNetworkTest $p' }
})
# Medição de FPS (PresentMon)
$PastaMedicoes = Join-Path $env:ProgramData 'ViegaPost\medicoes'
$ArquivoMedicoes = Join-Path $PastaMedicoes 'historico.json'
$PastaFerramentasExt = Join-Path $env:ProgramData 'ViegaPost\ferramentas'
function NomesDosAjustes { $h = @{}; foreach ($k in $AjustesPorId.Keys) { $h[[string]$k] = [string]$AjustesPorId[$k].nome }; return $h }
function ConcluirMedicao($j, $res, $erro) {
    if ($erro -or -not @($res).Count) { [void](MostrarDialogo 'Medir FPS' "A medição não terminou.`n`n$erro" @('OK') 'aviso'); return }
    $e = @($res)[-1]
    $hist = @(Read-VMDHistorico $ArquivoMedicoes)
    $atual = [pscustomobject]@{ Id = [guid]::NewGuid().ToString('N'); Jogo = [string]$j.Prog.Jogo; Data = (Get-Date).ToString('yyyy-MM-dd HH:mm')
        Fps = $e.Fps; Low1 = $e.Low1; Low01 = $e.Low01; MedianaMs = $e.MedianaMs; P99Ms = $e.P99Ms; Engasgos = $e.Engasgos; Quadros = $e.Quadros; Segundos = $e.Segundos
        Ajustes = @(@((AjustesAplicados).Keys) | ForEach-Object { [string]$_ } | Sort-Object) }
    Save-VMDHistorico $ArquivoMedicoes (@($hist) + @($atual))
    AdicionarLinha "    Medição de $($atual.Jogo): $($atual.Fps) FPS médio, 1% low $($atual.Low1)."
    $cards = @(New-VMDRelatorio $atual (@($hist) + @($atual)) (NomesDosAjustes))
    MostrarRelatorio 'Medir FPS' $cards 'Para comparar de verdade: mesmo jogo, mesmo trecho, mesmas configurações gráficas e nada pesado aberto junto. Mude UM ajuste por vez.'
}
function JanelaMedir {
    $w = New-Object System.Windows.Window
    $w.Width = 640; $w.SizeToContent = 'Height'; $w.WindowStyle = 'None'; $w.AllowsTransparency = $true; $w.Background = [System.Windows.Media.Brushes]::Transparent
    $w.ResizeMode = 'NoResize'; $w.ShowInTaskbar = $false; $w.FontFamily = New-Object System.Windows.Media.FontFamily('Segoe UI')
    $b = New-Object System.Windows.Controls.Border
    $b.Background = Cor '#1C2128'; $b.BorderBrush = Cor '#2F3640'; $b.BorderThickness = Esp 1 1 1 1; $b.CornerRadius = New-Object System.Windows.CornerRadius(14)
    $b.Margin = Esp 18 18 18 18; $b.Padding = Esp 24 20 24 18
    $sp = New-Object System.Windows.Controls.StackPanel
    $t = NovoTexto 'Medir FPS antes e depois' 18 (Pincel 'OffWhite'); $t.FontFamily = $FonteTitulo; $t.FontWeight = 'Bold'; [void]$sp.Children.Add($t)
    $x = NovoTexto 'Abra o jogo, vá até um trecho que dá para repetir sempre igual (um replay, um benchmark ou um caminho fixo), volte aqui, escolha o jogo e clique em Gravar. Você terá 5 segundos para voltar ao jogo.' 12.5 (Cor '#C9CDD3')
    $x.TextWrapping = 'Wrap'; $x.Margin = Esp 0 8 0 14; $x.LineHeight = 18; [void]$sp.Children.Add($x)
    $sel = @{ Proc = $null; Seg = 60 }
    $estilo = { param($bt, $on) if ($on) { $bt.BorderBrush = Pincel 'Cyan'; $bt.Foreground = Pincel 'Cyan' } else { $bt.ClearValue([System.Windows.Controls.Control]::BorderBrushProperty); $bt.ClearValue([System.Windows.Controls.Control]::ForegroundProperty) } }
    $l1 = NovoTexto 'JOGO ABERTO' 10.5 (Pincel 'Slate'); $l1.FontFamily = $FonteMono; [void]$sp.Children.Add($l1)
    $wpP = New-Object System.Windows.Controls.WrapPanel; $wpP.Margin = Esp 0 6 0 12; [void]$sp.Children.Add($wpP)
    $fora = 'explorer|ApplicationFrameHost|TextInputHost|SystemSettings|powershell|pwsh|WindowsTerminal|ShellExperienceHost|StartMenuExperienceHost|SearchHost|LockApp'
    $carregar = {
        $wpP.Children.Clear(); $sel.Proc = $null
        $ps = @(Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.Id -ne $PID -and $_.ProcessName -notmatch "^($fora)$" } | Sort-Object ProcessName -Unique | Select-Object -First 14)
        if (-not $ps.Count) { $n = NovoTexto 'Nenhum programa com janela aberta. Abra o jogo e clique em Atualizar lista.' 12 (Pincel 'Warning'); [void]$wpP.Children.Add($n) }
        foreach ($pr in $ps) {
            $bt = New-Object System.Windows.Controls.Button; $bt.Style = $janela.FindResource('BtnFantasma'); $bt.Height = 34; $bt.Margin = Esp 0 0 8 8; $bt.Padding = Esp 12 0 12 0
            $tit = [string]$pr.MainWindowTitle; if ($tit.Length -gt 28) { $tit = $tit.Substring(0, 28) + '…' }
            $bt.Content = "$($pr.ProcessName)$(if ($tit) { "  ·  $tit" })"; $bt.Tag = "$($pr.ProcessName).exe"
            $bt.Add_Click({ foreach ($o in $wpP.Children) { if ($o -is [System.Windows.Controls.Button]) { & $estilo $o $false } }; & $estilo $this $true; $sel.Proc = [string]$this.Tag })
            [void]$wpP.Children.Add($bt)
        }
    }
    & $carregar
    $l2 = NovoTexto 'DURAÇÃO' 10.5 (Pincel 'Slate'); $l2.FontFamily = $FonteMono; [void]$sp.Children.Add($l2)
    $wpD = New-Object System.Windows.Controls.WrapPanel; $wpD.Margin = Esp 0 6 0 12; [void]$sp.Children.Add($wpD)
    foreach ($s in 30, 60, 90, 120) {
        $bt = New-Object System.Windows.Controls.Button; $bt.Style = $janela.FindResource('BtnFantasma'); $bt.Height = 34; $bt.Margin = Esp 0 0 8 0; $bt.Padding = Esp 14 0 14 0
        $bt.Content = "$s s"; $bt.Tag = $s
        $bt.Add_Click({ foreach ($o in $wpD.Children) { & $estilo $o $false }; & $estilo $this $true; $sel.Seg = [int]$this.Tag })
        if ($s -eq 60) { & $estilo $bt $true }
        [void]$wpD.Children.Add($bt)
    }
    $n = @(Read-VMDHistorico $ArquivoMedicoes).Count
    $hint = NovoTexto "Medições salvas: $n. Grave 2 ou 3 vezes sem mudar nada para o app medir a variação natural; depois aplique UM ajuste e grave de novo." 11.5 (Pincel 'Slate')
    $hint.TextWrapping = 'Wrap'; $hint.Margin = Esp 0 2 0 0; [void]$sp.Children.Add($hint)
    $bts = New-Object System.Windows.Controls.StackPanel; $bts.Orientation = 'Horizontal'; $bts.HorizontalAlignment = 'Right'; $bts.Margin = Esp 0 18 0 0
    $mk = { param($txt, $prim) $o = New-Object System.Windows.Controls.Button; $o.Content = $txt; $o.Style = $janela.FindResource($(if ($prim) { 'BtnPrimario' } else { 'BtnFantasma' })); $o.Height = 38; $o.Margin = Esp 10 0 0 0; if ($prim) { $o.Padding = Esp 22 0 22 0 }; $o }
    $bAtual = & $mk 'Atualizar lista' $false; $bAtual.Add_Click({ & $carregar })
    $bHist = & $mk 'Histórico' $false
    $bHist.Add_Click({
        $h = @(Read-VMDHistorico $ArquivoMedicoes | Sort-Object Data -Descending | Select-Object -First 15)
        $nomes = NomesDosAjustes
        $cs = @($h | ForEach-Object { $m = New-Object System.Collections.Generic.List[object]
            $m.Add([pscustomobject]@{ Nome = 'FPS médio / 1% low / 0,1% low'; Valor = "$($_.Fps) / $($_.Low1) / $($_.Low01)" })
            $m.Add([pscustomobject]@{ Nome = 'Ajustes aplicados'; Valor = $(if (@($_.Ajustes).Count) { (@($_.Ajustes) | ForEach-Object { if ($nomes.ContainsKey([string]$_)) { $nomes[[string]$_] } else { $_ } }) -join ', ' } else { 'nenhum' }) })
            [pscustomobject]@{ Titulo = "$($_.Jogo) · $($_.Data)"; Meta = "$($_.Quadros) quadros em $($_.Segundos) s"; Veredito = 'ok'; Selo = 'MEDIÇÃO'; Motivos = ''; Metricas = $m } })
        if (-not $cs.Count) { $cs = @(New-VDGCard 'Nenhuma medição ainda' '' 'semdados' '' 'Grave a primeira para ter a linha de base.' @()) }
        MostrarRelatorio 'Histórico de medições' $cs "Arquivo: $ArquivoMedicoes"
    })
    $bCanc = & $mk 'Cancelar' $false; $bCanc.Add_Click({ [System.Windows.Window]::GetWindow($this).Close() })
    $bGrav = & $mk 'Gravar' $true
    $bGrav.Add_Click({
        if (-not $sel.Proc) { [void](MostrarDialogo 'Medir FPS' 'Escolha o jogo na lista (ele precisa estar aberto).' @('OK') 'aviso'); return }
        $exe = Join-Path $PastaFerramentasExt 'PresentMon-2.6.1.exe'
        if (-not (Test-Path $exe)) {
            $r = MostrarDialogo 'Baixar o PresentMon' "Para medir, o ViegaPost usa o PresentMon (Intel, código aberto, ~1 MB), baixado do GitHub oficial da Intel. Antes de rodar, o app confere o SHA-256 e a assinatura digital da Intel.`n`nFica em $PastaFerramentasExt." @('Cancelar', 'Baixar e continuar')
            if ($r -ne 'Baixar e continuar') { return }
        }
        $script:MedirSelecao = @{ Proc = $sel.Proc; Seg = $sel.Seg }
        [System.Windows.Window]::GetWindow($this).Close()
    })
    foreach ($o in $bAtual, $bHist, $bCanc, $bGrav) { [void]$bts.Children.Add($o) }
    [void]$sp.Children.Add($bts)
    $b.Child = $sp; $w.Content = $b
    $w.Add_MouseLeftButtonDown({ try { $this.DragMove() } catch {} })
    if ($janela.IsVisible) { $w.Owner = $janela; $w.WindowStartupLocation = 'CenterOwner' } else { $w.WindowStartupLocation = 'CenterScreen' }
    $script:MedirSelecao = $null
    [void]$w.ShowDialog()
    return $script:MedirSelecao
}
$FerrMedir.Botao.Add_Click({
    if ($script:DiagJob) { [void](MostrarDialogo 'Medir FPS' 'Espere o diagnóstico que está rodando terminar.' @('OK') 'aviso'); return }
    $s = JanelaMedir
    if (-not $s) { return }
    [void][IO.Directory]::CreateDirectory($PastaMedicoes)
    $extra = @{ ModMed = (Join-Path $Base 'Medicao\Medicao.psm1'); Pasta = $PastaFerramentasExt; Processo = $s.Proc; Jogo = ($s.Proc -replace '\.exe$', ''); Segundos = $s.Seg; Atraso = 5; Csv = (Join-Path $PastaMedicoes 'ultima.csv') }
    IniciarDiagnostico $FerrMedir 'medir' 'Medir FPS' 'param($md, $mc, $p) Import-Module $p.ModMed -Force; Invoke-VMDCaptura $p' $false $extra
    AdicionarLinha "    Medição de $($extra.Jogo) começa em 5 s ($($s.Seg) s de gravação)."
})
$FerrApps.Botao.Add_Click({
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) { [void](MostrarDialogo 'Atualizar apps' 'O winget não foi encontrado. Instale o "Instalador de Aplicativo" pela Microsoft Store.' @('OK') 'aviso'); return }
    $r = MostrarDialogo 'Atualizar apps instalados' "Abre uma janela do winget que lista e atualiza todos os programas com versão nova (winget upgrade --all).`n`nFeche os programas que vão ser atualizados. Alguns instaladores podem pedir confirmação." @('Cancelar', 'Atualizar')
    if ($r -eq 'Atualizar') {
        Start-Process powershell.exe -ArgumentList '-NoProfile', '-NoExit', '-Command', 'winget upgrade; Write-Host; winget upgrade --all --accept-package-agreements --accept-source-agreements; Write-Host; Write-Host "Pronto. Pode fechar esta janela." -ForegroundColor Cyan'
        AdicionarLinha '    Atualização de apps pelo winget aberta em outra janela.'
    }
})

# ---------------------------------------------------------------------------
# Atualização pelo GitHub (Releases)
# ---------------------------------------------------------------------------
$script:Atualizacao = $null
$script:UpdJob = $null
$ModuloUpd = Join-Path $Base 'Atualizacao\Atualizador.psm1'
$timerUpd = New-Object System.Windows.Threading.DispatcherTimer
$timerUpd.Interval = [TimeSpan]::FromMilliseconds(400)
function IniciarTarefaUpd([string]$op, [string]$codigo, [object[]]$argumentos, [bool]$manual) {
    if ($script:UpdJob) { return }
    $ps = [powershell]::Create()
    [void]$ps.AddScript($codigo)
    foreach ($a in $argumentos) { [void]$ps.AddArgument($a) }
    $script:UpdJob = @{ PS = $ps; H = $ps.BeginInvoke(); Op = $op; Manual = $manual }
    $timerUpd.Start()
}
function IniciarVerificacaoAtualizacao([bool]$manual) {
    if ($manual) { $FerrAtualizar.Sub.Text = 'Consultando o GitHub…' }
    IniciarTarefaUpd 'checar' 'param($m) Import-Module $m -Force; Get-VUPLatest' @($ModuloUpd) $manual
}
function MostrarAtualizacaoDisponivel {
    $i = $script:Atualizacao
    $btnAtualizar.Content = "Nova versão $($i.Versao) disponível"
    $btnAtualizar.Visibility = 'Visible'
    $FerrAtualizar.Sub.Text = "Versão $VersaoApp instalada. Disponível: $($i.Versao)."
    if ($script:CategoriaAtual -eq $NomeInicio) { AtualizarInicio }
}
function OfertarAtualizacao {
    $i = $script:Atualizacao
    if (-not $i) { return }
    if ($script:Rodando) { [void](MostrarDialogo 'Atualizar o ViegaPost' 'Espere a execução atual terminar antes de atualizar.' @('OK') 'aviso'); return }
    if (Test-VUPDevCopy $Base) {
        [void](MostrarDialogo 'Cópia de desenvolvimento' "Esta pasta é um repositório git. Para atualizar, use git pull.`n`nVersão publicada: $($i.Versao). Esta cópia: $VersaoApp." @('OK'))
        return
    }
    $notas = ($i.Notas -replace '(?m)^#+\s*', '').Trim()
    if ($notas.Length -gt 700) { $notas = $notas.Substring(0, 700) + '…' }
    $msg = "Versão $($i.Versao) disponível (você tem a $VersaoApp)."
    if ($notas) { $msg += "`n`n$notas" }
    $msg += "`n`nO ViegaPost baixa o instalador do GitHub, confere o SHA-256 publicado, fecha e abre de novo já atualizado. Backups, ajustes e configurações ficam."
    $r = MostrarDialogo 'Atualizar o ViegaPost' $msg @('Depois', 'Ver no GitHub', 'Atualizar agora')
    if ($r -eq 'Ver no GitHub') { Start-Process $i.Pagina; return }
    if ($r -ne 'Atualizar agora') { return }
    $btnAtualizar.IsEnabled = $false
    $btnAtualizar.Content = 'Baixando atualização…'
    $txtStatus.Text = 'ATUALIZANDO'; $txtStatus.Foreground = Pincel 'Cyan'
    IniciarTarefaUpd 'baixar' 'param($m, $i) Import-Module $m -Force; Save-VUPInstaller $i' @($ModuloUpd, $i) $true
}
$btnAtualizar.Add_Click({ OfertarAtualizacao })
$timerUpd.Add_Tick({
    $j = $script:UpdJob
    if (-not $j -or -not $j.H.IsCompleted) { return }
    $timerUpd.Stop(); $script:UpdJob = $null
    $res = $null; $erro = $null
    try {
        $out = @($j.PS.EndInvoke($j.H))
        if ($j.PS.HadErrors -and -not $out.Count) { throw $j.PS.Streams.Error[-1].Exception }
        $res = $out[-1]
    } catch {
        $ex = $_.Exception; while ($ex.InnerException) { $ex = $ex.InnerException }
        $erro = $ex.Message
    } finally { try { $j.PS.Dispose() } catch {} }
    if ($j.Op -eq 'checar') {
        if ($res -and (Test-VUPNewer $res.Versao $VersaoApp)) {
            $script:Atualizacao = $res
            MostrarAtualizacaoDisponivel
            AdicionarLinha "    Atualização disponível: versão $($res.Versao)."
            if ($j.Manual) { OfertarAtualizacao }
        } elseif ($j.Manual) {
            if ($erro) { $FerrAtualizar.Sub.Text = 'Não foi possível consultar agora.'; [void](MostrarDialogo 'Verificar atualizações' "Não consegui consultar o GitHub (sem internet ou serviço fora do ar).`n`n$erro" @('OK') 'aviso') }
            else { $FerrAtualizar.Sub.Text = "Versão ${VersaoApp}: é a mais recente."; [void](MostrarDialogo 'Verificar atualizações' "Você já está na versão mais recente ($VersaoApp)." @('OK') 'ok') }
        }
    } elseif ($j.Op -eq 'baixar') {
        if ($erro -or -not $res) {
            $btnAtualizar.IsEnabled = $true; MostrarAtualizacaoDisponivel
            $txtStatus.Text = 'PRONTO'
            [void](MostrarDialogo 'Atualização não concluída' "Nada foi instalado.`n`n$erro" @('OK') 'aviso')
        } else {
            AdicionarLinha "    Instalador conferido (SHA-256). Instalando a versão $($script:Atualizacao.Versao)…"
            try { Start-VUPInstall ([string]$res); $janela.Close() }
            catch { $btnAtualizar.IsEnabled = $true; [void](MostrarDialogo 'Atualização não concluída' $_.Exception.Message @('OK') 'aviso') }
        }
    }
})
# Consulta automática ao abrir (não em cópia git de desenvolvimento). Sem internet, não aparece nada.
$janela.Add_ContentRendered({ if (-not (Test-VUPDevCopy $Base)) { IniciarVerificacaoAtualizacao $false } })
$janela.Add_ContentRendered({ IniciarDiagnostico $null 'checkup' 'Checkup do PC' $CodCheckup $true })

$janela.Add_Closing({
    param($s, $e)
    if ($script:Rodando) {
        if ((MostrarDialogo 'Ainda executando' 'O VIEGA POST ainda está trabalhando. Quer mesmo fechar?' @('Continuar', 'Fechar mesmo assim') 'aviso') -ne 'Fechar mesmo assim') {
            $e.Cancel = $true; return
        }
        try { $script:PS.Stop() } catch {}
    }
})

# Abre na primeira categoria
AtualizarPainelAuto
DefinirModo $script:ModoAvancado $false
MostrarCategoria $NomeInicio
AtualizarContagem

try { [void]$janela.ShowDialog() } finally { $script:MutexApp.ReleaseMutex(); $script:MutexApp.Dispose() }
