param([string]$Project = (Split-Path $PSScriptRoot -Parent))
# Testes da Manutenção. Só cria e apaga arquivos dentro de uma pasta de teste em TEMP.
# Não registra tarefas, não muda o Sensor de Armazenamento e não limpa nada do sistema.
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $Project 'Manutencao\Manutencao.psm1') -Force
$script:Checks = 0
function Check([bool]$c, [string]$m) { if (-not $c) { throw "FALHOU: $m" }; $script:Checks++ }
function Reject([scriptblock]$code, [string]$m) { $x = $false; try { & $code | Out-Null } catch { $x = $true }; Check $x $m }
$fx = Join-Path ([IO.Path]::GetTempPath()) ('ViegaPost-manut-' + [guid]::NewGuid().ToString('N'))
$now = (Get-Date).AddDays(30)   # "agora" no futuro: tudo criado hoje fica com 30 dias
function NewFile([string]$p, [int]$kb, [double]$daysOld) {
    [void][IO.Directory]::CreateDirectory((Split-Path $p))
    [IO.File]::WriteAllBytes($p, (New-Object byte[] ($kb * 1KB)))
    $t = $now.AddDays(-$daysOld)
    [IO.File]::SetLastWriteTime($p, $t)
    try { [IO.File]::SetCreationTime($p, $t) } catch { }
}
try {
    $root = Join-Path $fx 'Temp'; $out = Join-Path $fx 'FORA'
    NewFile (Join-Path $root 'velho.tmp') 10 20
    NewFile (Join-Path $root 'novo.tmp') 10 1
    NewFile (Join-Path $root 'sub\velho2.log') 5 40
    NewFile (Join-Path $root 'sub\deep\velho3.bin') 5 40
    NewFile (Join-Path $out 'precioso.txt') 1 400
    $made = $false
    try { New-Item -ItemType Junction -Path (Join-Path $root 'link') -Target $out -ErrorAction Stop | Out-Null; $made = $true } catch {
        try { New-Item -ItemType SymbolicLink -Path (Join-Path $root 'link') -Target $out -ErrorAction Stop | Out-Null; $made = $true } catch { } }
    $made = $made -and [bool](Get-Item -LiteralPath (Join-Path $root 'link') -Force -ErrorAction SilentlyContinue)
    if (-not $made -and -not ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop')) { try { New-Item -ItemType SymbolicLink -Path (Join-Path $root 'link') -Target $out -ErrorAction Stop | Out-Null; $made = $true } catch { } }

    $m = Invoke-VMNOldFiles -Root $root -Days 7 -WhatIf -Now $now
    Check ($m.Arquivos -eq 3 -and $m.Bytes -eq 20KB) "Medição: 3 velhos, 20 KB (veio $($m.Arquivos)/$($m.Bytes))"
    Check (Test-Path (Join-Path $root 'velho.tmp')) 'WhatIf não apaga'

    $lock = $null
    if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') {
        NewFile (Join-Path $root 'em-uso.tmp') 1 20
        $lock = [IO.File]::Open((Join-Path $root 'em-uso.tmp'), 'Open', 'ReadWrite', 'None')
    }
    $r = Invoke-VMNOldFiles -Root $root -Days 7 -Now $now
    if ($lock) { $lock.Dispose(); Check (Test-Path (Join-Path $root 'em-uso.tmp')) 'Arquivo em uso é mantido' }
    Check (-not (Test-Path (Join-Path $root 'velho.tmp'))) 'Velho apagado'
    Check (Test-Path (Join-Path $root 'novo.tmp')) 'Recente mantido'
    Check (-not (Test-Path (Join-Path $root 'sub\deep\velho3.bin'))) 'Velho em subpasta apagado'
    Check (Test-Path $root) 'A raiz nunca é apagada'
    Check (Test-Path (Join-Path $out 'precioso.txt')) 'Nada fora da raiz é apagado'
    if ($made) { Check (Test-Path (Join-Path $root 'link')) 'Link/junção não é removido nem seguido' }
    Check ($r.Bytes -eq 20KB) 'Bytes contam só o que foi apagado'

    # Raiz que é link: recusa
    if ($made) { Reject { Invoke-VMNOldFiles -Root (Join-Path $root 'link') -Days 0 -Now $now } 'Raiz-link aceita' }
    $none = Invoke-VMNOldFiles -Root (Join-Path $fx 'nao-existe') -Days 1
    Check ($none.Arquivos -eq 0) 'Pasta inexistente não falha'

    # Proteção do instalador: modificação antiga, criação recente
    NewFile (Join-Path $root 'instalador\extraido.dll') 3 60
    try { [IO.File]::SetCreationTime((Join-Path $root 'instalador\extraido.dll'), $now.AddHours(-1)); $ct = $true } catch { $ct = $false }
    if ($ct -and (Get-Item (Join-Path $root 'instalador\extraido.dll')).CreationTime -gt $now.AddDays(-1)) {
        [void](Invoke-VMNOldFiles -Root $root -Days 7 -Now $now)
        Check (Test-Path (Join-Path $root 'instalador\extraido.dll')) 'Arquivo recém-extraído (criação nova) é mantido'
    }

    # Filtro por extensão
    $lk = Join-Path $fx 'LiveKernelReports'
    NewFile (Join-Path $lk 'a.dmp') 4 60; NewFile (Join-Path $lk 'leia.txt') 1 60
    $x = Invoke-VMNOldFiles -Root $lk -Days 30 -Include @('*.dmp') -Now $now
    Check ($x.Arquivos -eq 1 -and (Test-Path (Join-Path $lk 'leia.txt'))) 'Só *.dmp'

    # Logs: mantém os mais novos
    $lg = Join-Path $fx 'logs'
    for ($i = 1; $i -le 40; $i++) { NewFile (Join-Path $lg ("viegapost_{0:D2}.txt" -f $i)) 1 (100 - $i) }
    $y = Limit-VMNKeepNewest -Root $lg -Pattern 'viegapost_*.txt' -Keep 30 -Days 30 -Now $now
    Check ($y.Arquivos -eq 10 -and @(Get-ChildItem $lg).Count -eq 30) 'Logs: mantém os 30 mais novos'

    # Prazos de cada item
    $items = Get-VMNItems $fx
    Check ($items.Count -eq 7) 'Sete itens de limpeza'
    Check (-not (@($items | Where-Object { $_.id -match 'prefetch|ram|browser|event' }).Count)) 'Sem placebo na lista'
    $st = [pscustomobject]@{ itens = [pscustomobject]@{ windows_temp = [pscustomobject]@{ ultima = (Get-Date).AddDays(-2).ToString('o') }; winsxs = [pscustomobject]@{ ultima = (Get-Date).AddDays(-40).ToString('o') } } }
    $due = @(Get-VMNDueItems $items $st 50 | ForEach-Object id)
    Check (($due -notcontains 'windows_temp') -and ($due -contains 'winsxs') -and ($due -contains 'dumps')) 'Prazo: semanal não vence em 2 dias; mensal vence em 40; nunca rodado vence'
    $due = @(Get-VMNDueItems $items $st 10 | ForEach-Object id)
    Check ($due -contains 'windows_temp') 'Disco abaixo de 15%: prazo cai para 1 dia'

    # Semanal e modo rápido
    Check (-not (@($items | Where-Object { $_.freq -gt 7 }).Count)) 'Nenhum item com prazo acima de 7 dias'
    Check (Test-VMNStandbyPurge ([pscustomobject]@{ LivreMB = 500; StandbyMB = 6000 })) 'RAM: libera com pouca memória livre e cache grande'
    Check (-not (Test-VMNStandbyPurge ([pscustomobject]@{ LivreMB = 5000; StandbyMB = 6000 }))) 'RAM: não libera com memória livre sobrando'
    Check (-not (Test-VMNStandbyPurge ([pscustomobject]@{ LivreMB = 500; StandbyMB = 200 }))) 'RAM: não libera com cache pequeno'
    Check (-not (Test-VMNStandbyPurge ([pscustomobject]@{ LivreMB = -1; StandbyMB = -1 }))) 'RAM: sem leitura confiável, não libera'
    Check (@(Get-Command Invoke-VMNQuick, Clear-VMNStandbyList, Get-VMNTempRoots).Count -eq 3) 'Modo rápido exportado'

    # Regravar um JSON que já existe (bug do PowerShell 5.1 com $null em File.Replace)
    $jf = Join-Path $fx 'estado-teste.json'
    Save-VMNJson $jf @{ n = 1 }; Save-VMNJson $jf @{ n = 2 }; Save-VMNJson $jf @{ n = 3 }
    Check ((Read-VMNJson $jf).n -eq 3) 'JSON existente é regravado'
    Check (@(Get-ChildItem $fx -Filter '*.tmp').Count -eq 0) 'Nenhum temporário sobra'

    # Soma segura (histórico vazio não pode quebrar a checagem)
    Check ((Get-VMNSum @() 'bytes') -eq 0) 'Soma de lista vazia é 0'
    Check ((Get-VMNSum @([pscustomobject]@{ bytes = 5 }, [pscustomobject]@{ outro = 1 }, $null) 'bytes') -eq 5) 'Soma ignora itens sem a propriedade'

    # Checagem: só notifica o que é novo
    $f1 = @([pscustomobject]@{ chave = 'disco|2' }, [pscustomobject]@{ chave = 'monitor|60|144' })
    Check ((Select-VMNNew $f1 @('disco|2')).Count -eq 1) 'Não repete notificação'
    Check ((Select-VMNNew $f1 @()).Count -eq 2) 'Notifica novidades'

    # Deriva: ajuste aplicado que o Windows desfez (registro simulado em HKCU só no Windows)
    $cat = Join-Path $fx 'catalogo.json'; $bk = Join-Path $fx 'backup.json'
    @{ ajustes = @(@{ id = 'Teste'; nome = 'Ajuste de teste'; registro = @(@{ c = 'HKCU:\Software\ViegaPostTeste'; n = 'Valor'; v = 1; t = 'DWord' }) }) } | ConvertTo-Json -Depth 6 | Set-Content $cat -Encoding UTF8
    @{ 'reg|HKCU:\Software\ViegaPostTeste|Valor' = @{ aj = 'Teste' } } | ConvertTo-Json -Depth 4 | Set-Content $bk -Encoding UTF8
    if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') {
        try {
            New-Item 'HKCU:\Software\ViegaPostTeste' -Force | Out-Null; Set-ItemProperty 'HKCU:\Software\ViegaPostTeste' Valor 1 -Type DWord
            Check ((Get-VMNDrift $cat $bk).Count -eq 0) 'Ajuste no lugar: sem deriva'
            Set-ItemProperty 'HKCU:\Software\ViegaPostTeste' Valor 0 -Type DWord
            $d = Get-VMNDrift $cat $bk
            Check ($d.Count -eq 1 -and $d[0].id -eq 'Teste') 'Detecta ajuste desfeito'
        } finally { Remove-Item 'HKCU:\Software\ViegaPostTeste' -Recurse -Force -ErrorAction SilentlyContinue }
        $q = Test-VMNQuiet; Check ($q -is [string]) 'Checagem de "não atrapalhar" responde'
        $rf = Get-VMNRefresh; Check ($null -eq $rf -or $rf.Maxima -ge $rf.Atual) 'Leitura do monitor'
        $mem = Get-VMNMemory; Check ($mem.DisponivelMB -gt 0 -and ($mem.StandbyMB -eq -1 -or $mem.StandbyMB -le ($mem.DisponivelMB + 64))) 'Leitura de memória (sem liberar)'
        $tr = Get-VMNTempRoots; Check ($tr.Count -ge 1 -and $tr[0] -like '*Temp') 'Pastas Temp encontradas'
        $ss = Get-VMNStorageSense; Check ($null -ne $ss) 'Leitura do Sensor (sem alterar)'
        $chk = Invoke-VMNCheck $cat $null; Check ($null -ne $chk.Retrato) 'Checagem completa roda (somente leitura)'
    } else { Check ((Get-VMNDrift $cat $bk).Count -eq 1) 'Deriva: chave ausente conta como desfeito' }

    "Manutenção: $script:Checks verificações passaram; nada do sistema foi alterado."
} finally { Remove-Item -LiteralPath $fx -Recurse -Force -ErrorAction SilentlyContinue }
