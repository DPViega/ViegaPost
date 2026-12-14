Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# MANUTENÇÃO (ViegaPost 2.2.0)
#   Limpeza: ganho é espaço em disco, nunca FPS. Tudo SEM VOLTA, então só apaga arquivos
#   antigos, fora de uso, dentro de pastas conhecidas, sem seguir links/junções.
#   Checagem: somente leitura. Procura regressões que pioram o PC com o tempo e avisa
#   só quando algo mudou.
# ---------------------------------------------------------------------------

function Get-VMNHome {
    $p = Join-Path $env:ProgramData 'ViegaPost\manutencao'
    [void][IO.Directory]::CreateDirectory($p)
    return $p
}
function Get-VMNUserHome {
    $p = Join-Path $env:LOCALAPPDATA 'ViegaPost\manutencao'
    [void][IO.Directory]::CreateDirectory($p)
    return $p
}
function Save-VMNJson([string]$Path, $Data) {
    $tmp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($tmp, ($Data | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding $true))
        # [NullString]::Value: o PowerShell 5.1 converteria $null em texto vazio, um caminho inválido.
        if ([IO.File]::Exists($Path)) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) } else { [IO.File]::Move($tmp, $Path) }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
}
function Read-VMNJson([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}
function Get-VMNSum($Items, [string]$Prop) {
    # Soma segura: lista vazia ou item sem a propriedade não quebra (StrictMode / PowerShell 5.1).
    $t = [int64]0
    foreach ($x in @($Items)) { if ($null -ne $x -and $x.PSObject.Properties[$Prop] -and $null -ne $x.$Prop) { $t += [int64]$x.$Prop } }
    return $t
}
function Get-VMNProp($Object, [string]$Name, $Default = $null) {
    if ($null -ne $Object -and $Object.PSObject.Properties[$Name]) { return $Object.$Name }
    if ($Object -is [Collections.IDictionary] -and $Object.Contains($Name)) { return $Object[$Name] }
    return $Default
}

# ------------------------------- limpeza segura ------------------------------
function Test-VMNLink($Item) {
    # Symlink, junção ou outro reparse point. Pastas do OneDrive com "arquivos sob demanda"
    # também são reparse points; mesmo assim não entramos: aqui só existem pastas do sistema.
    return [bool]($Item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}
function Get-VMNAgeDate($Item) {
    # Usa a data mais recente entre criação e modificação. Um instalador que acabou de extrair
    # arquivos antigos (modificação antiga, criação de agora) fica protegido.
    $a = $Item.LastWriteTime; $b = $Item.CreationTime
    if ($b -gt $a) { return $b } else { return $a }
}
function Invoke-VMNOldFiles {
    # Apaga (ou só mede, com -WhatIf) arquivos com mais de $Days dias dentro de $Root.
    # Nunca entra em link/junção, nunca apaga a própria raiz, ignora arquivos em uso.
    param(
        [Parameter(Mandatory)][string]$Root,
        [int]$Days = 7,
        [string[]]$Include = @('*'),
        [string[]]$ExcludeDirs = @(),
        [switch]$NoRecurse,
        [switch]$WhatIf,
        [datetime]$Now = (Get-Date)
    )
    $r = [ordered]@{ Raiz = $Root; Arquivos = 0; Bytes = [int64]0; Pulados = 0; Erros = 0 }
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return [pscustomobject]$r }
    $rootItem = Get-Item -LiteralPath $Root -Force
    if (Test-VMNLink $rootItem) { throw "A pasta $Root é um link/junção; nada foi apagado." }
    $full = $rootItem.FullName.TrimEnd('\', '/')
    $limit = $Now.AddDays(-$Days)
    $dirs = New-Object Collections.Generic.List[IO.DirectoryInfo]
    $stack = New-Object Collections.Generic.Stack[IO.DirectoryInfo]
    $stack.Push($rootItem)
    while ($stack.Count) {
        $d = $stack.Pop()
        try { $entries = $d.GetFileSystemInfos() } catch { $r.Erros++; continue }
        foreach ($e in $entries) {
            if (-not $e.FullName.StartsWith($full + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { continue }
            if (Test-VMNLink $e) { $r.Pulados++; continue }
            if ($e -is [IO.DirectoryInfo]) {
                if ($NoRecurse -or ($ExcludeDirs -contains $e.Name)) { continue }
                $stack.Push($e); $dirs.Add($e); continue
            }
            $ok = $false
            foreach ($pat in $Include) { if ($e.Name -like $pat) { $ok = $true; break } }
            if (-not $ok) { continue }
            if ((Get-VMNAgeDate $e) -gt $limit) { $r.Pulados++; continue }
            $len = [int64]$e.Length
            if ($WhatIf) { $r.Arquivos++; $r.Bytes += $len; continue }
            try {
                if ($e.Attributes -band [IO.FileAttributes]::ReadOnly) { $e.Attributes = $e.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly) }
                $e.Delete(); $r.Arquivos++; $r.Bytes += $len
            } catch { $r.Pulados++ }
        }
    }
    if (-not $WhatIf) {
        # Pastas vazias e antigas, de dentro para fora. A raiz fica.
        for ($i = $dirs.Count - 1; $i -ge 0; $i--) {
            $d = $dirs[$i]
            try {
                $d.Refresh()
                if ($d.Exists -and (Get-VMNAgeDate $d) -le $limit -and -not $d.EnumerateFileSystemInfos().GetEnumerator().MoveNext()) { $d.Delete() }
            } catch { }
        }
    }
    return [pscustomobject]$r
}
function Limit-VMNKeepNewest([string]$Root, [string]$Pattern, [int]$Keep, [int]$Days, [switch]$WhatIf, [datetime]$Now = (Get-Date)) {
    # Logs: mantém os $Keep mais novos e apaga os mais antigos que $Days dias.
    $r = [ordered]@{ Raiz = $Root; Arquivos = 0; Bytes = [int64]0; Pulados = 0; Erros = 0 }
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return [pscustomobject]$r }
    $files = @(Get-ChildItem -LiteralPath $Root -Filter $Pattern -File -Force -ErrorAction SilentlyContinue | Where-Object { -not (Test-VMNLink $_) } | Sort-Object LastWriteTime -Descending)
    foreach ($f in @($files | Select-Object -Skip $Keep)) {
        if ($f.LastWriteTime -gt $Now.AddDays(-$Days)) { continue }
        if ($WhatIf) { $r.Arquivos++; $r.Bytes += $f.Length; continue }
        try { $len = $f.Length; $f.Delete(); $r.Arquivos++; $r.Bytes += $len } catch { $r.Pulados++ }
    }
    return [pscustomobject]$r
}

# ------------------------------- catálogo da limpeza -------------------------
function Get-VMNItems([string]$AppDir) {
    $win = $env:SystemRoot
    return @(
        [pscustomobject]@{ id = 'windows_temp'; nome = 'Temporários do Windows (C:\Windows\Temp)'; freq = 7; admin = $true; pesado = $false
            desc = 'Arquivos com mais de 7 dias deixados por instaladores e serviços. A pasta Temp do seu usuário fica com o Sensor de Armazenamento.'
            evitar = 'Nada a evitar: só apaga o que tem mais de 7 dias e não está em uso.' }
        [pscustomobject]@{ id = 'wu_download'; nome = 'Downloads antigos do Windows Update'; freq = 7; admin = $true; pesado = $false
            desc = 'Pacotes de atualização já baixados há mais de 30 dias. Não roda com atualização pendente de reinício ou em instalação.'
            evitar = 'Atualização em andamento: o app espera e tenta outro dia.' }
        [pscustomobject]@{ id = 'do_cache'; nome = 'Cache de Otimização de Entrega'; freq = 7; admin = $true; pesado = $false
            desc = 'Cópias de atualizações guardadas para compartilhar. Usa o comando da própria Microsoft (Delete-DeliveryOptimizationCache).'
            evitar = 'Vários PCs na mesma rede baixando a mesma atualização: o cache ajuda a economizar internet.' }
        [pscustomobject]@{ id = 'winsxs'; nome = 'Componentes antigos do Windows (WinSxS)'; freq = 7; admin = $true; pesado = $true
            desc = 'Versões substituídas por atualizações. Automático: aciona a tarefa nativa do Windows (ela respeita 30 dias de carência). Manual: DISM /StartComponentCleanup, SEM /ResetBase, então as atualizações continuam desinstaláveis.'
            evitar = 'Atualização recém-instalada com problema: espere resolver antes de limpar manualmente.' }
        [pscustomobject]@{ id = 'dumps'; nome = 'Despejos de memória grandes (MEMORY.DMP, LiveKernelReports)'; freq = 7; admin = $true; pesado = $false
            desc = 'Arquivos de travamento com mais de 30 dias; podem ter o tamanho da sua RAM. Os minidumps ficam: o Diagnóstico de travamentos usa.'
            evitar = 'Você vai mandar o despejo completo para suporte técnico: copie antes.' }
        [pscustomobject]@{ id = 'wer'; nome = 'Relatórios de erro antigos (WER)'; freq = 7; admin = $true; pesado = $false
            desc = 'Relatórios de programas que travaram, com mais de 30 dias.'
            evitar = 'Investigando um travamento antigo: veja antes no Diagnóstico.' }
        [pscustomobject]@{ id = 'app_logs'; nome = 'Logs antigos do ViegaPost'; freq = 7; admin = $false; pesado = $false
            desc = 'Mantém os 30 logs mais recentes e apaga os com mais de 30 dias.'
            evitar = 'Nada a evitar.' }
    )
}
function Test-VMNRebootPending {
    $keys = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')
    foreach ($k in $keys) { if (Test-Path -LiteralPath $k) { return $true } }
    return $false
}
function Test-VMNServicingBusy {
    return [bool](@(Get-Process -Name 'TiWorker', 'TrustedInstaller', 'DismHost', 'MoUsoCoreWorker' -ErrorAction SilentlyContinue).Count)
}
function Invoke-VMNItem($Item, [string]$AppDir, [switch]$WhatIf, [switch]$Manual) {
    # Retorna medição (WhatIf) ou resultado. Bytes = soma dos arquivos apagados; itens que usam
    # ferramentas do Windows informam 'medidoPorDisco' e o chamador mede o espaço livre.
    $win = $env:SystemRoot
    $res = [ordered]@{ id = $Item.id; nome = $Item.nome; Arquivos = 0; Bytes = [int64]0; Pulados = 0; Estado = 'ok'; Nota = ''; MedidoPorDisco = $false }
    $somar = { param($x) $res.Arquivos += $x.Arquivos; $res.Bytes += $x.Bytes; $res.Pulados += $x.Pulados }
    switch ($Item.id) {
        'windows_temp' { & $somar (Invoke-VMNOldFiles -Root (Join-Path $win 'Temp') -Days 7 -WhatIf:$WhatIf) }
        'wu_download' {
            if ((Test-VMNRebootPending) -or (Test-VMNServicingBusy)) { $res.Estado = 'adiado'; $res.Nota = 'Atualização pendente ou em instalação.'; break }
            & $somar (Invoke-VMNOldFiles -Root (Join-Path $win 'SoftwareDistribution\Download') -Days 30 -WhatIf:$WhatIf)
        }
        'do_cache' {
            $c = Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue
            if (-not $c) { $res.Estado = 'indisponivel'; $res.Nota = 'Comando não existe nesta versão do Windows.'; break }
            if ($WhatIf) {
                try { $s = Get-DeliveryOptimizationStatus -ErrorAction Stop; $res.Bytes = Get-VMNSum $s 'FileSize'; $res.Arquivos = @($s).Count } catch { $res.Nota = 'Tamanho desconhecido até limpar.' }
            } else { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop | Out-Null; $res.MedidoPorDisco = $true }
        }
        'winsxs' {
            if ((Test-VMNRebootPending) -or (Test-VMNServicingBusy)) { $res.Estado = 'adiado'; $res.Nota = 'Atualização pendente ou em instalação.'; break }
            if ($WhatIf) { $res.Nota = 'Medido depois, pela diferença de espaço livre (a análise do DISM demora minutos).'; break }
            if ($Manual) {
                $p = Start-Process -FilePath (Join-Path $win 'System32\dism.exe') -ArgumentList '/Online', '/Cleanup-Image', '/StartComponentCleanup', '/Quiet', '/NoRestart' -WindowStyle Hidden -PassThru -Wait
                if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { throw "DISM terminou com código $($p.ExitCode)." }
            } else {
                Start-ScheduledTask -TaskPath '\Microsoft\Windows\Servicing\' -TaskName 'StartComponentCleanup' -ErrorAction Stop
                $res.Nota = 'Tarefa nativa do Windows acionada; ela termina sozinha.'
            }
            $res.MedidoPorDisco = $true
        }
        'dumps' {
            $f = Join-Path $win 'MEMORY.DMP'
            if (Test-Path -LiteralPath $f) {
                $i = Get-Item -LiteralPath $f -Force
                if ((Get-VMNAgeDate $i) -le (Get-Date).AddDays(-30) -and -not (Test-VMNLink $i)) {
                    $res.Arquivos++; $res.Bytes += $i.Length
                    if (-not $WhatIf) { try { $i.Delete() } catch { $res.Arquivos--; $res.Bytes -= $i.Length; $res.Pulados++ } }
                }
            }
            & $somar (Invoke-VMNOldFiles -Root (Join-Path $win 'LiveKernelReports') -Days 30 -Include @('*.dmp') -WhatIf:$WhatIf)
        }
        'wer' {
            foreach ($d in 'ReportArchive', 'ReportQueue') { & $somar (Invoke-VMNOldFiles -Root (Join-Path $env:ProgramData "Microsoft\Windows\WER\$d") -Days 30 -WhatIf:$WhatIf) }
        }
        'app_logs' {
            if ($AppDir) { & $somar (Limit-VMNKeepNewest -Root (Join-Path $AppDir 'logs') -Pattern 'viegapost_*.txt' -Keep 30 -Days 30 -WhatIf:$WhatIf) }
            & $somar (Limit-VMNKeepNewest -Root (Get-VMNHome) -Pattern 'execucao_*.txt' -Keep 30 -Days 30 -WhatIf:$WhatIf)
        }
        default { throw 'Item desconhecido.' }
    }
    return [pscustomobject]$res
}
function Get-VMNFreeBytes([string]$Drive = $env:SystemDrive) {
    try { return [int64](New-Object IO.DriveInfo($Drive)).AvailableFreeSpace } catch { return [int64]0 }
}
function Get-VMNFreePercent([string]$Drive = $env:SystemDrive) {
    try { $d = New-Object IO.DriveInfo($Drive); return [math]::Round(100.0 * $d.AvailableFreeSpace / $d.TotalSize, 1) } catch { return 100 }
}

# ------------------------------- "não atrapalhar" -----------------------------
$script:VMNGames = @('FortniteClient-Win64-Shipping', 'FortniteClient-Win64-Shipping_BE', 'FortniteClient-Win64-Shipping_EAC_EOS',
    'VALORANT-Win64-Shipping', 'League of Legends', 'RainbowSix', 'RainbowSix_DX12', 'RainbowSix_BE', 'cod', 'cod22', 'cod23', 'cod24', 'cod25',
    'cs2', 'FC26', 'r5apex', 'r5apex_dx12', 'GTA5', 'GTA5_Enhanced', 'RocketLeague', 'Overwatch', 'dota2', 'eldenring', 'Cyberpunk2077', 'MarvelRivals-Win64-Shipping')
function Get-VMNPowerOnline {
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $s = [System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus
        return ([string]$s -ne 'Offline')
    } catch { return $true }
}
function Test-VMNQuiet([string[]]$ExtraGames = @()) {
    # Retorna '' se pode rodar, ou o motivo para não rodar agora.
    if (-not (Get-VMNPowerOnline)) { return 'na bateria' }
    $names = @($script:VMNGames + $ExtraGames)
    $g = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $names -contains $_.ProcessName })
    if ($g.Count) { return 'jogo aberto (' + $g[0].ProcessName + ')' }
    try {
        $cl = @(Get-CimInstance Win32_Processor -ErrorAction Stop | ForEach-Object { [int]$_.LoadPercentage }); $cpu = 0; if ($cl.Count) { $cpu = ($cl | Measure-Object -Average).Average }
        if ($cpu -gt 60) { return "CPU ocupada ($([int]$cpu)%)" }
    } catch { }
    return ''
}

# ------------------------------- execução agendada ----------------------------
function Get-VMNState { $s = Read-VMNJson (Join-Path (Get-VMNHome) 'estado.json'); if ($s) { return $s }; return [pscustomobject]@{ itens = [pscustomobject]@{}; historico = @(); ultimaTentativa = ''; ultimoMotivo = '' } }
function Get-VMNDueItems($Items, $State, [double]$FreePercent, [datetime]$Now = (Get-Date)) {
    $low = $FreePercent -lt 15
    return @(foreach ($i in $Items) {
        $last = Get-VMNProp (Get-VMNProp $State.itens $i.id) 'ultima' ''
        $dt = [datetime]::MinValue
        if ($last) { [void][datetime]::TryParse([string]$last, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$dt) }
        $freq = [int]$i.freq
        if ($low) { $freq = [math]::Min($freq, 1) }
        if (($Now - $dt).TotalDays -ge $freq) { $i }
    })
}
function Invoke-VMNScheduled([string]$AppDir, [switch]$Force) {
    $base = Get-VMNHome
    $mutex = New-Object Threading.Mutex($false, 'Global\ViegaPostManutencao')
    if (-not $mutex.WaitOne(0)) { return 'outra execução em andamento' }
    $log = Join-Path $base ('execucao_' + (Get-Date -Format 'yyyy-MM') + '.txt')
    $write = { param($t) Add-Content -LiteralPath $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $t) -Encoding UTF8 }
    try {
        $state = Get-VMNState
        $state.ultimaTentativa = (Get-Date).ToString('o')
        $why = if ($Force) { '' } else { Test-VMNQuiet }
        $free = Get-VMNFreePercent
        $due = Get-VMNDueItems (Get-VMNItems $AppDir) $state $free
        if ($why) { $state.ultimoMotivo = 'adiado: ' + $why }
        elseif (-not $due.Count) { $state.ultimoMotivo = 'nada vencido' }
        else {
            $total = [int64]0; $feitos = @()
            foreach ($i in $due) {
                if (-not $Force) { $why = Test-VMNQuiet; if ($why) { & $write ('parado: ' + $why); $state.ultimoMotivo = 'interrompido: ' + $why; break } }
                $antes = Get-VMNFreeBytes
                try {
                    $r = Invoke-VMNItem $i $AppDir
                    $bytes = $r.Bytes
                    if ($r.MedidoPorDisco) { $bytes = [math]::Max([int64]0, (Get-VMNFreeBytes) - $antes) }
                    if ($r.Estado -eq 'ok') {
                        $rec = [pscustomobject]@{ ultima = (Get-Date).ToString('o'); bytes = $bytes; arquivos = $r.Arquivos; pulados = $r.Pulados; nota = $r.Nota }
                        if ($state.itens.PSObject.Properties[$i.id]) { $state.itens.($i.id) = $rec } else { $state.itens | Add-Member -NotePropertyName $i.id -NotePropertyValue $rec }
                        $total += $bytes; $feitos += $i.id
                    }
                    & $write ("{0}: {1} ({2:N1} MB, {3} arquivos, {4} pulados) {5}" -f $i.id, $r.Estado, ($bytes / 1MB), $r.Arquivos, $r.Pulados, $r.Nota)
                } catch { & $write ("{0}: erro {1}" -f $i.id, $_.Exception.Message) }
            }
            if ($feitos.Count) {
                $h = @($state.historico) + @([pscustomobject]@{ data = (Get-Date).ToString('o'); bytes = $total; itens = $feitos })
                $state.historico = @($h | Select-Object -Last 60)
                $state.ultimoMotivo = "concluído: {0:N1} MB liberados" -f ($total / 1MB)
            }
        }
        Save-VMNJson (Join-Path $base 'estado.json') $state
        return [string]$state.ultimoMotivo
    } finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

# ------------------------------- modo rápido (a cada 30 min) ------------------
function Initialize-VMNMemType {
    if ('VMNMem' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class VMNMem {
  [DllImport("ntdll.dll")] static extern int NtSetSystemInformation(int cls, ref int info, int len);
  [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr info, int len, out int ret);
  [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr h, uint access, out IntPtr token);
  [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string system, string name, out long luid);
  [StructLayout(LayoutKind.Sequential, Pack = 1)] struct TP { public int Count; public long Luid; public int Attr; }
  [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool disableAll, ref TP state, int len, IntPtr prev, IntPtr ret);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  static int Enable() {
    IntPtr token;
    if (!OpenProcessToken(GetCurrentProcess(), 0x28, out token)) return -1;
    try {
      TP tp = new TP(); tp.Count = 1; tp.Attr = 2;
      if (!LookupPrivilegeValue(null, "SeProfileSingleProcessPrivilege", out tp.Luid)) return -2;
      AdjustTokenPrivileges(token, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
      if (Marshal.GetLastWin32Error() != 0) return -3;
      return 0;
    } finally { CloseHandle(token); }
  }
  // Lê as listas de memória: páginas livres+zeradas e páginas em espera (standby). Somente leitura.
  public static int Query(out long freeBytes, out long standbyBytes) {
    freeBytes = 0; standbyBytes = 0;
    int e = Enable(); if (e != 0) return e;
    int n = 22 * IntPtr.Size; IntPtr buf = Marshal.AllocHGlobal(n);
    try {
      int ret; int st = NtQuerySystemInformation(80, buf, n, out ret);
      if (st != 0) return st;
      long page = Environment.SystemPageSize;
      long zero = Marshal.ReadIntPtr(buf, 0).ToInt64(), free = Marshal.ReadIntPtr(buf, IntPtr.Size).ToInt64(), sb = 0;
      for (int i = 0; i < 8; i++) sb += Marshal.ReadIntPtr(buf, (5 + i) * IntPtr.Size).ToInt64();
      freeBytes = (zero + free) * page; standbyBytes = sb * page; return 0;
    } finally { Marshal.FreeHGlobal(buf); }
  }
  public static int PurgeStandby() {
    int e = Enable(); if (e != 0) return e;
    int command = 4; // MemoryPurgeStandbyList
    return NtSetSystemInformation(80, ref command, 4); // SystemMemoryListInformation
  }
}
'@
}
function Get-VMNMemory {
    # Listas de memória direto do Windows (precisa de administrador/SYSTEM). Sem privilégio, só o
    # total disponível é conhecido e StandbyMB fica -1: nesse caso nada é liberado.
    $o = [ordered]@{ LivreMB = -1; StandbyMB = -1; DisponivelMB = -1 }
    try { $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop; $o.DisponivelMB = [int]([int64]$os.FreePhysicalMemory / 1KB) } catch { }
    try {
        Initialize-VMNMemType
        $f = [int64]0; $sb = [int64]0
        if ([VMNMem]::Query([ref]$f, [ref]$sb) -eq 0) { $o.LivreMB = [int]($f / 1MB); $o.StandbyMB = [int]($sb / 1MB) }
    } catch { }
    return [pscustomobject]$o
}
function Test-VMNStandbyPurge($Mem, [int]$FreeBelowMB = 1024, [int]$StandbyAboveMB = 1024) {
    # Mesma regra do ISLC: só vale liberar quando a memória livre está baixa E o cache em espera é grande.
    # Com memória livre sobrando, esvaziar o cache só obriga o Windows a reler tudo do disco.
    if ($Mem.LivreMB -lt 0 -or $Mem.StandbyMB -lt 0) { return $false }
    return ($Mem.LivreMB -lt $FreeBelowMB -and $Mem.StandbyMB -ge $StandbyAboveMB)
}
function Clear-VMNStandbyList {
    # Esvazia a lista de espera (standby) da RAM. Precisa de administrador/SYSTEM. Retorna 0 se deu certo.
    Initialize-VMNMemType
    return [VMNMem]::PurgeStandby()
}
function Get-VMNTempRoots {
    # Windows\Temp e a pasta Temp de cada usuário (a tarefa roda como SYSTEM, então $env:TEMP não serve).
    $roots = @(Join-Path $env:SystemRoot 'Temp')
    try {
        foreach ($p in @(Get-CimInstance Win32_UserProfile -Filter 'Special=False' -ErrorAction Stop)) {
            if ($p.LocalPath) { $roots += (Join-Path $p.LocalPath 'AppData\Local\Temp') }
        }
    } catch { if ($env:TEMP) { $roots += $env:TEMP } }
    return ,@($roots | Sort-Object -Unique)
}
function Invoke-VMNQuick([switch]$Force, $Config = $null) {
    # A cada 30 min: temporários com mais de 1 dia e, se a opção estiver ligada, cache de RAM quando
    # a memória livre estiver baixa. Sai em menos de 1 s se houver jogo aberto, bateria ou CPU ocupada.
    $base = Get-VMNHome
    $mutex = New-Object Threading.Mutex($false, 'Global\ViegaPostManutencao')
    if (-not $mutex.WaitOne(0)) { return 'outra execução em andamento' }
    try {
        $why = if ($Force) { '' } else { Test-VMNQuiet }
        if ($why) { return 'adiado: ' + $why }
        $bytes = [int64]0; $files = 0
        foreach ($r in Get-VMNTempRoots) {
            try { $x = Invoke-VMNOldFiles -Root $r -Days 1; $bytes += $x.Bytes; $files += $x.Arquivos } catch { }
        }
        $purged = $false; $nota = ''
        if ([bool](Get-VMNProp $Config 'ramCache' $false)) {
            try {
                $mem = Get-VMNMemory
                if (Test-VMNStandbyPurge $mem) { $rc = Clear-VMNStandbyList; $purged = ($rc -eq 0); $nota = "RAM: livre $($mem.LivreMB) MB, espera $($mem.StandbyMB) MB, retorno $rc" }
            } catch { $nota = 'RAM: ' + $_.Exception.Message }
        }
        $state = Get-VMNState
        $q = Get-VMNProp $state 'rapida'
        $rec = [pscustomobject]@{ ultima = (Get-Date).ToString('o'); bytes = [int64](Get-VMNProp $q 'bytes' 0) + $bytes; arquivos = [int64](Get-VMNProp $q 'arquivos' 0) + $files; purgas = [int](Get-VMNProp $q 'purgas' 0) + [int]$purged; ultimaPurga = $(if ($purged) { (Get-Date).ToString('o') } else { [string](Get-VMNProp $q 'ultimaPurga' '') }) }
        if ($state.PSObject.Properties['rapida']) { $state.rapida = $rec } else { $state | Add-Member -NotePropertyName rapida -NotePropertyValue $rec }
        Save-VMNJson (Join-Path $base 'estado.json') $state
        if ($files -or $purged -or $nota) {
            Add-Content -LiteralPath (Join-Path $base ('execucao_' + (Get-Date -Format 'yyyy-MM') + '.txt')) -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + ("  rapida: {0:N1} MB em {1} temporarios. {2}" -f ($bytes / 1MB), $files, $nota)) -Encoding UTF8
        }
        return ("ok: {0:N1} MB; RAM {1}" -f ($bytes / 1MB), $(if ($purged) { 'liberada' } else { 'sem necessidade' }))
    } finally { $mutex.ReleaseMutex(); $mutex.Dispose() }
}

# ------------------------------- Sensor de Armazenamento ----------------------
$script:VMNSSKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy'
# 01 ligado | 04 apagar temporários | 08 lixeira + 256 dias | 32 downloads + 512 dias | 2048 frequência (1 diário, 7, 30, 0 = disco cheio)
$script:VMNSSWanted = [ordered]@{ '01' = 1; '04' = 1; '08' = 1; '256' = 30; '32' = 0; '512' = 0; '2048' = 1 }
function Get-VMNStorageSense {
    $o = [ordered]@{ Gerenciado = $false; Ligado = $false; Frequencia = $null; Temp = $false; LixeiraDias = $null; Downloads = $false; Configurado = $false }
    if (Test-Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\StorageSense') { $o.Gerenciado = [bool](@((Get-Item 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\StorageSense').GetValueNames()).Count) }
    if (Test-Path -LiteralPath $script:VMNSSKey) {
        $p = Get-ItemProperty -LiteralPath $script:VMNSSKey
        $v = { param($n) $x = $p.PSObject.Properties[$n]; if ($x) { [int]$x.Value } else { $null } }
        $o.Ligado = (& $v '01') -eq 1; $o.Frequencia = & $v '2048'; $o.Temp = (& $v '04') -eq 1
        if ((& $v '08') -eq 1) { $o.LixeiraDias = & $v '256' }
        $o.Downloads = (& $v '32') -eq 1
        $ok = $true; foreach ($k in $script:VMNSSWanted.Keys) { if ((& $v $k) -ne $script:VMNSSWanted[$k]) { $ok = $false } }
        $o.Configurado = $ok
    }
    return [pscustomobject]$o
}
function Set-VMNStorageSense {
    # Guarda os valores originais (uma vez) e configura: diário, temporários, Lixeira 30 dias, Downloads nunca.
    $backup = Join-Path (Get-VMNUserHome) 'sensor-original.json'
    if (-not (Test-Path -LiteralPath $backup)) {
        $orig = [ordered]@{ chaveExistia = (Test-Path -LiteralPath $script:VMNSSKey); valores = [ordered]@{} }
        if ($orig.chaveExistia) {
            $k = Get-Item -LiteralPath $script:VMNSSKey
            foreach ($n in $script:VMNSSWanted.Keys) { if ($k.GetValueNames() -contains $n) { $orig.valores[$n] = $k.GetValue($n) } else { $orig.valores[$n] = $null } }
        }
        Save-VMNJson $backup $orig
    }
    if (-not (Test-Path -LiteralPath $script:VMNSSKey)) { New-Item -Path $script:VMNSSKey -Force | Out-Null }
    foreach ($n in $script:VMNSSWanted.Keys) { Set-ItemProperty -LiteralPath $script:VMNSSKey -Name $n -Value $script:VMNSSWanted[$n] -Type DWord }
    return (Get-VMNStorageSense)
}
function Restore-VMNStorageSense {
    $backup = Join-Path (Get-VMNUserHome) 'sensor-original.json'
    $orig = Read-VMNJson $backup
    if (-not $orig) { throw 'Não há valores originais guardados do Sensor de Armazenamento.' }
    foreach ($p in $orig.valores.PSObject.Properties) {
        if ($null -eq $p.Value) { Remove-ItemProperty -LiteralPath $script:VMNSSKey -Name $p.Name -ErrorAction SilentlyContinue }
        else { Set-ItemProperty -LiteralPath $script:VMNSSKey -Name $p.Name -Value ([int]$p.Value) -Type DWord }
    }
    Remove-Item -LiteralPath $backup -Force
    return (Get-VMNStorageSense)
}

# ------------------------------- checagem diária (somente leitura) ------------
function Get-VMNRefresh {
    # Frequência atual do monitor principal e a maior disponível na mesma resolução.
    if (-not ('VMN.Display' -as [type])) {
        Add-Type -Namespace VMN -Name Display -MemberDefinition @'
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
public struct DEVMODE {
  [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
  public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra; public int dmFields;
  public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput;
  public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate;
  [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
  public short dmLogPixels; public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency;
  public int dmICMMethod; public int dmICMIntent; public int dmMediaType; public int dmDitherType; public int dmReserved1; public int dmReserved2; public int dmPanningWidth; public int dmPanningHeight;
}
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);
'@
    }
    $dm = New-Object VMN.Display+DEVMODE; $dm.dmSize = [Runtime.InteropServices.Marshal]::SizeOf($dm)
    if (-not [VMN.Display]::EnumDisplaySettings($null, -1, [ref]$dm)) { return $null }
    $w = $dm.dmPelsWidth; $h = $dm.dmPelsHeight; $cur = $dm.dmDisplayFrequency; $max = $cur
    $i = 0; $m = New-Object VMN.Display+DEVMODE; $m.dmSize = $dm.dmSize
    while ([VMN.Display]::EnumDisplaySettings($null, $i, [ref]$m)) {
        if ($m.dmPelsWidth -eq $w -and $m.dmPelsHeight -eq $h -and $m.dmDisplayFrequency -gt $max) { $max = $m.dmDisplayFrequency }
        $i++; if ($i -gt 2000) { break }
    }
    return [pscustomobject]@{ Largura = $w; Altura = $h; Atual = $cur; Maxima = $max }
}
function Get-VMNStartupItems {
    $list = @()
    foreach ($k in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run') {
        try { $i = Get-Item -LiteralPath $k -ErrorAction Stop; foreach ($n in $i.GetValueNames()) { if ($n) { $list += $n } } } catch { }
    }
    foreach ($d in [Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup')) {
        if ($d -and (Test-Path -LiteralPath $d)) { $list += @(Get-ChildItem -LiteralPath $d -File -ErrorAction SilentlyContinue | Where-Object Name -ne 'desktop.ini' | ForEach-Object { [IO.Path]::GetFileNameWithoutExtension($_.Name) }) }
    }
    return ,@($list | Sort-Object -Unique)
}
function Get-VMNTweakState($Adj) {
    # Mesma regra do EstadoAjuste do app, a partir do catálogo (registro, serviços, tarefas).
    $checked = $false
    foreach ($r in @(Get-VMNProp $Adj 'registro' @())) {
        if (-not $r -or $r.t -eq 'del' -or $r.t -eq 'Binary') { continue }
        if (($r.c -like '*\Services\*' -or $r.c -like '*\Control\WMI\Autologger\*') -and -not (Test-Path -LiteralPath $r.c)) { continue }
        $checked = $true
        $v = $null; try { $v = (Get-ItemProperty -LiteralPath $r.c -Name $r.n -ErrorAction Stop).($r.n) } catch { }
        if ($null -eq $v) { return 'desfeito' }
        if ($r.t -eq 'DWord') { if (([int64]$v -band 4294967295) -ne ([int64]$r.v -band 4294967295)) { return 'desfeito' } }
        elseif ($r.t -eq 'QWord') { if ([int64]$v -ne [int64]$r.v) { return 'desfeito' } }
        elseif ([string]$v -ne [string]$r.v) { return 'desfeito' }
    }
    foreach ($sv in @(Get-VMNProp $Adj 'servicos' @())) {
        if (-not $sv) { continue }
        $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$sv"
        if (-not (Test-Path -LiteralPath $k)) { continue }
        $checked = $true
        if ((Get-ItemProperty -LiteralPath $k -ErrorAction SilentlyContinue).Start -ne 4) { return 'desfeito' }
    }
    foreach ($t in @(Get-VMNProp $Adj 'tarefas' @())) {
        if (-not $t) { continue }
        if ($t -like '*\*') { $ip = $t.LastIndexOf('\'); $tks = @(Get-ScheduledTask -TaskPath $t.Substring(0, $ip + 1) -TaskName $t.Substring($ip + 1) -ErrorAction SilentlyContinue) }
        else { $tks = @(Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) }
        foreach ($x in $tks) { $checked = $true; if ([string]$x.State -ne 'Disabled') { return 'desfeito' } }
    }
    if ($checked) { return 'ok' } else { return 'sem-conferencia' }
}
function Get-VMNDrift([string]$CatalogPath, [string]$BackupPath = (Join-Path $env:ProgramData 'ViegaPost\backup-original.json')) {
    # Ajustes aplicados pelo app (estão no backup de valores originais) que o Windows desfez.
    $b = Read-VMNJson $BackupPath
    $c = Read-VMNJson $CatalogPath
    if (-not $b -or -not $c) { return ,@() }
    $ids = @($b.PSObject.Properties | ForEach-Object { [string](Get-VMNProp $_.Value 'aj' '') } | Where-Object { $_ } | Sort-Object -Unique)
    $out = @()
    foreach ($id in $ids) {
        $a = @($c.ajustes | Where-Object { $_.id -eq $id })
        if (-not $a.Count) { continue }
        if ((Get-VMNTweakState $a[0]) -eq 'desfeito') { $out += [pscustomobject]@{ id = $id; nome = $a[0].nome } }
    }
    return ,@($out)
}
function Invoke-VMNCheck([string]$CatalogPath, $Previous) {
    # Retorna achados {id; chave; nivel; titulo; texto} e um retrato para a próxima comparação.
    $f = New-Object Collections.ArrayList
    $add = { param($id, $chave, $nivel, $titulo, $texto) [void]$f.Add([pscustomobject]@{ id = $id; chave = $chave; nivel = $nivel; titulo = $titulo; texto = $texto }) }
    $since = (Get-Date).AddDays(-1)
    $last = [string](Get-VMNProp $Previous 'data' '')
    if ($last) { $dt = [datetime]::MinValue; if ([datetime]::TryParse($last, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind, [ref]$dt)) { $since = $dt } }
    $snap = [ordered]@{ data = (Get-Date).ToString('o'); inicializacao = @(); plano = '' }

    $pct = Get-VMNFreePercent
    if ($pct -lt 15) { & $add 'disco' ("disco|" + [math]::Floor($pct / 5)) 'aviso' 'Disco C: quase cheio' ("Só $pct% livre. SSD muito cheio grava mais devagar e o Windows Update pode falhar. Abra a Manutenção e veja o que dá para liberar.") }

    try {
        $m = Get-VMNRefresh
        if ($m -and $m.Maxima -gt $m.Atual) { & $add 'monitor' "monitor|$($m.Atual)|$($m.Maxima)" 'aviso' 'Monitor abaixo da frequência máxima' ("Está em $($m.Atual) Hz; o monitor aceita $($m.Maxima) Hz em $($m.Largura)x$($m.Altura). Ajuste em Configurações > Sistema > Tela > Tela avançada. Isso costuma voltar sozinho depois de atualizar o driver.") }
    } catch { }

    $st = Get-VMNStartupItems; $snap.inicializacao = $st
    $prevSt = @(Get-VMNProp $Previous 'inicializacao' @())
    if ($Previous) {
        $novos = @($st | Where-Object { $prevSt -notcontains $_ })
        if ($novos.Count) { & $add 'inicializacao' ('inicializacao|' + ($novos -join ',')) 'info' 'Novos programas na inicialização' (($novos -join ', ') + '. Se não precisa deles ao ligar o PC, desative em Gerenciador de Tarefas > Aplicativos de inicialização.') }
    }

    try {
        $g = ([regex]::Match((& powercfg.exe /getactivescheme | Out-String), '[0-9a-fA-F-]{36}')).Value
        $snap.plano = $g
        $prevG = [string](Get-VMNProp $Previous 'plano' '')
        if ($prevG -and $g -and $g -ne $prevG) { & $add 'plano' "plano|$g" 'info' 'Plano de energia mudou' 'O plano ativo não é mais o mesmo de antes. Atualizações e programas de fabricante às vezes trocam o plano. Confira em Power Plans.' }
    } catch { }

    try {
        $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since; Id = 41, 1001, 6008 } -ErrorAction Stop | Where-Object { $_.Id -ne 1001 -or $_.ProviderName -like '*WER-SystemErrorReporting*' -or $_.ProviderName -eq 'BugCheck' })
        $wh = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; StartTime = $since; ProviderName = 'Microsoft-Windows-WHEA-Logger'; Level = 1, 2 } -ErrorAction SilentlyContinue)
        $n = $ev.Count + $wh.Count
        if ($n) { & $add 'travamentos' ('travamentos|' + (@($ev + $wh | ForEach-Object { $_.RecordId }) -join ',')) 'aviso' 'Travamento ou desligamento inesperado' ("$n evento(s) desde a última checagem (reinício inesperado, tela azul ou erro de hardware). Abra Ferramentas > Diagnóstico de travamentos.") }
    } catch { }

    if (Test-VMNRebootPending) {
        try {
            $up = (Get-Date) - (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime
            if ($up.TotalDays -ge 3) { & $add 'reinicio' ('reinicio|' + (Get-Date -Format 'yyyy-MM-dd')) 'info' 'Atualização esperando reinício' ("O PC está ligado há $([int]$up.TotalDays) dias com atualização pendente. Reinicie quando puder.") }
        } catch { }
    }

    try {
        $t = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem' -Name DisableDeleteNotification -ErrorAction Stop).DisableDeleteNotification
        if ([int]$t -eq 1) { & $add 'trim' 'trim|1' 'aviso' 'TRIM desligado' 'O SSD não está recebendo TRIM e perde desempenho de escrita com o tempo. Corrija em um terminal de administrador: fsutil behavior set DisableDeleteNotify 0' }
    } catch { }

    try {
        foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop)) {
            if ([string]$d.HealthStatus -ne 'Healthy') { & $add 'saude' ("saude|$($d.FriendlyName)|$($d.HealthStatus)") 'aviso' 'Disco com problema de saúde' ("$($d.FriendlyName): estado $($d.HealthStatus). Faça backup dos seus arquivos.") }
        }
    } catch { }

    if ($CatalogPath) {
        $dr = Get-VMNDrift $CatalogPath
        if ($dr.Count) { & $add 'ajustes' ('ajustes|' + (@($dr | ForEach-Object id) -join ',')) 'aviso' 'O Windows desfez ajustes que você aplicou' ((@($dr | ForEach-Object nome) -join '; ') + '. Abra o ViegaPost > Manutenção para reaplicar.') }
    }

    $est = Read-VMNJson (Join-Path $env:ProgramData 'ViegaPost\manutencao\estado.json')
    if ($est) {
        $novos = @(@($est.historico) | Where-Object { $_ -and [string]$_.data -gt [string](Get-VMNProp $Previous 'data' '') })
        $b = Get-VMNSum $novos 'bytes'
        if ($b -ge 500MB) { & $add 'limpeza' ('limpeza|' + $novos[-1].data) 'info' 'Manutenção liberou espaço' ("{0:N1} GB liberados desde a última checagem. Isso é espaço em disco; não muda FPS." -f ($b / 1GB)) }
    }
    return [pscustomobject]@{ Achados = @($f); Retrato = [pscustomobject]$snap }
}
function Select-VMNNew($Findings, $Notified) {
    # Notifica só o que ainda não foi notificado (pela chave). Achados que sumiram saem da lista.
    $old = @($Notified)
    return ,@($Findings | Where-Object { $old -notcontains $_.chave })
}
function Show-VMNToast([string]$Title, [string]$Text) {
    try {
        [void][Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
        [void][Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom, ContentType = WindowsRuntime]
        $x = New-Object Windows.Data.Xml.Dom.XmlDocument
        $esc = { param($s) [Security.SecurityElement]::Escape($s) }
        $x.LoadXml("<toast><visual><binding template='ToastGeneric'><text>$(& $esc $Title)</text><text>$(& $esc $Text)</text></binding></visual></toast>")
        $app = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'
        [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($app).Show((New-Object Windows.UI.Notifications.ToastNotification $x))
        return $true
    } catch { return $false }
}
function Invoke-VMNDailyCheck([string]$CatalogPath, [switch]$Force, [switch]$NoToast) {
    $uh = Get-VMNUserHome
    $prev = Read-VMNJson (Join-Path $uh 'checagem.json')
    $last = [string](Get-VMNProp (Get-VMNProp $prev 'retrato') 'data' '')
    if (-not $Force -and $last -and $last.StartsWith((Get-Date).ToString('yyyy-MM-dd'))) { return $null }
    $r = Invoke-VMNCheck $CatalogPath (Get-VMNProp $prev 'retrato')
    $notified = @(Get-VMNProp $prev 'notificados' @()) | Where-Object { @($r.Achados | ForEach-Object chave) -contains $_ }
    $new = Select-VMNNew $r.Achados $notified
    if ($new.Count -and -not $NoToast) {
        $t = if ($new.Count -eq 1) { 'ViegaPost: ' + $new[0].titulo } else { "ViegaPost: $($new.Count) itens para ver" }
        $txt = if ($new.Count -eq 1) { $new[0].texto } else { (@($new | Select-Object -First 3 | ForEach-Object titulo) -join ' · ') + '. Abra ViegaPost > Manutenção.' }
        [void](Show-VMNToast $t $txt)
    }
    $save = [ordered]@{ retrato = $r.Retrato; achados = @($r.Achados); notificados = @(@($notified) + @($new | ForEach-Object chave) | Sort-Object -Unique) }
    Save-VMNJson (Join-Path $uh 'checagem.json') $save
    return $r
}

# ------------------------------- tarefas agendadas -----------------------------
$script:VMNTaskPath = '\ViegaPost\'
function Install-VMNRunner([string]$AppDir, [bool]$RamCache = $false) {
    # Copia o executor para %ProgramData%\ViegaPost\manutencao\bin, onde só administradores escrevem.
    # Uma tarefa SYSTEM nunca executa script de uma pasta que um usuário comum pode alterar.
    $bin = Join-Path (Get-VMNHome) 'bin'
    [void][IO.Directory]::CreateDirectory($bin)
    & icacls.exe $bin /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
    foreach ($f in 'Manutencao.psm1', 'Executar.ps1') { Copy-Item -LiteralPath (Join-Path $AppDir "Manutencao\$f") -Destination (Join-Path $bin $f) -Force }
    Copy-Item -LiteralPath (Join-Path $AppDir 'catalogo.json') -Destination (Join-Path $bin 'catalogo.json') -Force
    Save-VMNJson (Join-Path $bin 'config.json') ([ordered]@{ appDir = $AppDir; ramCache = $RamCache })
    return $bin
}
function Update-VMNRunner([string]$AppDir) {
    # Com o automático ligado, mantém a cópia do executor igual à do app (após atualizar o app).
    $t = Get-VMNTasks
    if (-not ($t.Limpeza -or $t.Rapida -or $t.Checagem)) { return $false }
    $bin = Join-Path (Get-VMNHome) 'bin'
    $cfg = Get-VMNConfig
    $precisa = (-not $cfg) -or ([string](Get-VMNProp $cfg 'appDir' '') -ne $AppDir)
    foreach ($par in @(@('Manutencao\Manutencao.psm1', 'Manutencao.psm1'), @('Manutencao\Executar.ps1', 'Executar.ps1'), @('catalogo.json', 'catalogo.json'))) {
        $a = Join-Path $AppDir $par[0]; $b = Join-Path $bin $par[1]
        if (-not (Test-Path -LiteralPath $b) -or (Get-FileHash -LiteralPath $a).Hash -ne (Get-FileHash -LiteralPath $b).Hash) { $precisa = $true }
    }
    if ($precisa) { [void](Install-VMNRunner $AppDir ([bool](Get-VMNProp $cfg 'ramCache' $false))) }
    return $precisa
}
function Get-VMNConfig { return (Read-VMNJson (Join-Path (Get-VMNHome) 'bin\config.json')) }
function Register-VMNTasks([string]$AppDir, [bool]$RamCache = $false) {
    $bin = Install-VMNRunner $AppDir $RamCache
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $runner = Join-Path $bin 'Executar.ps1'
    # 1) Limpeza completa (prazo de 7 dias por item): SYSTEM, tenta a cada 30 min, só com PC ocioso há 10 min e na tomada.
    $a1 = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$runner`" -Modo limpeza"
    $t1 = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(5)) -RepetitionInterval (New-TimeSpan -Minutes 30)
    $s1 = New-ScheduledTaskSettingsSet -RunOnlyIfIdle -IdleDuration (New-TimeSpan -Minutes 10) -IdleWaitTimeout (New-TimeSpan -Minutes 0) -DontStopOnIdleEnd:$false `
        -AllowStartIfOnBatteries:$false -DontStopIfGoingOnBatteries:$false -ExecutionTimeLimit (New-TimeSpan -Hours 1) -MultipleInstances IgnoreNew -Priority 7
    $s1.IdleSettings.StopOnIdleEnd = $true; $s1.IdleSettings.RestartOnIdle = $false
    $p1 = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskPath $script:VMNTaskPath -TaskName 'Manutencao' -Action $a1 -Trigger $t1 -Settings $s1 -Principal $p1 -Description 'ViegaPost: limpeza de arquivos antigos (espaço em disco). Só roda com o PC ocioso e na tomada.' -Force | Out-Null
    # 1b) Rápida: SYSTEM, a cada 30 min, prioridade baixa; o script sai na hora se houver jogo aberto.
    $a0 = New-ScheduledTaskAction -Execute $ps -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$runner`" -Modo rapida"
    $t0 = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(10)) -RepetitionInterval (New-TimeSpan -Minutes 30)
    $s0 = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries:$false -DontStopIfGoingOnBatteries:$false -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew -Priority 7
    Register-ScheduledTask -TaskPath $script:VMNTaskPath -TaskName 'Rapida' -Action $a0 -Trigger $t0 -Settings $s0 -Principal $p1 -Description 'ViegaPost: a cada 30 min, temporários com mais de 1 dia e cache de RAM quando a memória livre está baixa. Não roda com jogo aberto.' -Force | Out-Null
    # 2) Checagem: seu usuário, sem janela, 1 vez por dia (e 10 min depois de entrar no Windows).
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
    $a2 = New-ScheduledTaskAction -Execute $conhost -Argument "--headless `"$ps`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$runner`" -Modo checagem"
    $t2a = New-ScheduledTaskTrigger -Daily -At '13:17'
    $t2b = New-ScheduledTaskTrigger -AtLogOn -User $user; $t2b.Delay = 'PT10M'
    $s2 = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew -Priority 7
    $p2 = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskPath $script:VMNTaskPath -TaskName 'Checagem' -Action $a2 -Trigger @($t2a, $t2b) -Settings $s2 -Principal $p2 -Description 'ViegaPost: checagem de saúde somente leitura; notifica só quando algo muda.' -Force | Out-Null
    return (Get-VMNTasks)
}
function Unregister-VMNTasks {
    foreach ($n in 'Manutencao', 'Rapida', 'Checagem') { Unregister-ScheduledTask -TaskPath $script:VMNTaskPath -TaskName $n -Confirm:$false -ErrorAction SilentlyContinue }
    return (Get-VMNTasks)
}
function Get-VMNTasks {
    $o = [ordered]@{ Limpeza = $null; Rapida = $null; Checagem = $null }
    foreach ($p in @(@('Limpeza', 'Manutencao'), @('Rapida', 'Rapida'), @('Checagem', 'Checagem'))) {
        $t = Get-ScheduledTask -TaskPath $script:VMNTaskPath -TaskName $p[1] -ErrorAction SilentlyContinue
        if ($t) { $o[$p[0]] = [string]$t.State }
    }
    return [pscustomobject]$o
}

# ------------------------------- ações sob demanda ----------------------------
function Get-VMNShaderRoots {
    $l = $env:LOCALAPPDATA
    return @((Join-Path $l 'D3DSCache'), (Join-Path $l 'NVIDIA\DXCache'), (Join-Path $l 'NVIDIA\GLCache'), (Join-Path $l 'AMD\DxCache'), (Join-Path $l 'AMD\DxcCache'), (Join-Path $l 'AMD\VkCache'), (Join-Path $l 'Intel\ShaderCache'))
}
function Clear-VMNShaderCache([switch]$WhatIf) {
    if (-not $WhatIf) { $why = Test-VMNQuiet; if ($why -like 'jogo*') { throw "Feche o jogo antes ($why)." } }
    $t = [ordered]@{ Arquivos = 0; Bytes = [int64]0; Pulados = 0 }
    foreach ($r in Get-VMNShaderRoots) { $x = Invoke-VMNOldFiles -Root $r -Days 0 -WhatIf:$WhatIf; $t.Arquivos += $x.Arquivos; $t.Bytes += $x.Bytes; $t.Pulados += $x.Pulados }
    return [pscustomobject]$t
}
Export-ModuleMember -Function *-VMN*
