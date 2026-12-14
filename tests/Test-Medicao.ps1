# Testes da Medição: só as contas (CSV de exemplo, estatística, comparação). Nada roda o PresentMon.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
[Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('pt-BR')
Import-Module (Join-Path $PSScriptRoot '..\Medicao\Medicao.psm1') -Force
$script:ok = 0
function Check([string]$n, [bool]$c) { if (-not $c) { throw "FALHOU: $n" }; $script:ok++ }

# CSV real do PresentMon 2.6.1 (--v1_metrics), com outro processo misturado
$csv = @('Application,ProcessID,SwapChainAddress,Runtime,SyncInterval,PresentFlags,Dropped,TimeInSeconds,msInPresentAPI,msBetweenPresents,AllowsTearing,PresentMode,msUntilRenderComplete,msUntilDisplayed,msBetweenDisplayChange,msFlipDelay,msUntilRenderStart,msGPUActive,msSinceInput',
    'jogo.exe,1,0x1,DXGI,0,0,0,0.00,0.1,2500.0000,0,Hardware: Independent Flip,1,2,10,0,0,5,0',
    'jogo.exe,1,0x1,DXGI,0,0,0,0.01,0.1,10.0000,0,Hardware: Independent Flip,1,2,10,0,0,5,0',
    'dwm.exe,2,0x2,Other,-1,0,0,0.01,0.0,16.6000,0,Hardware: Legacy Flip,1,2,16,0,0,1,0',
    'jogo.exe,1,0x1,DXGI,0,0,0,0.02,0.1,20.5000,0,Hardware: Independent Flip,1,2,10,0,0,5,0',
    'jogo.exe,1,0x1,DXGI,0,0,0,0.03,0.1,NA,0,Hardware: Independent Flip,1,2,10,0,0,5,0')
$ft = Read-VMDCsv $csv 'jogo.exe'
Check 'lê só o processo pedido e descarta o primeiro quadro' ($ft.Count -eq 2 -and $ft[0] -eq 10 -and $ft[1] -eq 20.5)
Check 'ignora NA' (-not ($ft -contains 0))
Check 'coluna v2 também serve' ((Read-VMDCsv @('Application,MsBetweenAppStart', 'a.exe,99', 'a.exe,8.5') 'a.exe')[0] -eq 8.5)
Check 'usa só o swap chain com mais quadros' ((Read-VMDCsv @('Application,SwapChainAddress,msBetweenPresents', 'd.exe,A,1', 'd.exe,B,1', 'd.exe,A,5', 'd.exe,B,7', 'd.exe,A,5', 'd.exe,A,5') 'd.exe').Count -eq 3)
Check 'CSV vazio' ((Read-VMDCsv @('Application,msBetweenPresents') 'x').Count -eq 0)
$falhou = $false; try { [void](Read-VMDCsv @('a,b', '1,2') 'x') } catch { $falhou = $true }
Check 'CSV sem coluna de tempo dá erro claro' $falhou

# 1000 quadros a 10 ms, com 10 de 40 ms (1%)
$q = New-Object System.Collections.Generic.List[double]
for ($i = 0; $i -lt 990; $i++) { $q.Add(10) }; for ($i = 0; $i -lt 10; $i++) { $q.Add(40) }
$e = Get-VMDEstatisticas $q.ToArray()
Check 'FPS médio = quadros / tempo' ($e.Fps -eq [Math]::Round(1000 / 10.3, 1))
Check '1% low = média do pior 1%' ($e.Low1 -eq 25)
Check '0,1% low' ($e.Low01 -eq 25)
Check 'mediana' ($e.MedianaMs -eq 10)
Check 'engasgos contados' ($e.Engasgos -eq 10)
$falhou = $false; try { [void](Get-VMDEstatisticas @(10, 10)) } catch { $falhou = $true }
Check 'poucos quadros dá erro' $falhou

# Ruído e comparação
Check 'ruído precisa de 2 medições' ($null -eq (Get-VMDRuido @([pscustomobject]@{ Fps = 100 })))
Check 'ruído mínimo de 2%' ((Get-VMDRuido @([pscustomobject]@{ Fps = 100 }, [pscustomobject]@{ Fps = 100.5 })) -eq 2)
Check 'ruído medido' ((Get-VMDRuido @([pscustomobject]@{ Fps = 100 }, [pscustomobject]@{ Fps = 110 })) -eq 9.5)
$a = [pscustomobject]@{ Fps = 100; Low1 = 70 }
Check 'ganho real' ((Compare-VMDMedicao $a ([pscustomobject]@{ Fps = 110; Low1 = 80 }) 3).Veredito -eq 'melhor')
Check 'dentro da variação' ((Compare-VMDMedicao $a ([pscustomobject]@{ Fps = 102; Low1 = 71 }) 3).Veredito -eq 'igual')
Check 'piorou' ((Compare-VMDMedicao $a ([pscustomobject]@{ Fps = 90; Low1 = 60 }) 3).Veredito -eq 'pior')
Check 'misto' ((Compare-VMDMedicao $a ([pscustomobject]@{ Fps = 110; Low1 = 60 }) 3).Veredito -eq 'misto')
Check 'sem ruído medido usa 3% estimado' ((Compare-VMDMedicao $a $a $null).RuidoEstimado)
Check '1% low precisa do dobro da margem' ((Compare-VMDMedicao $a ([pscustomobject]@{ Fps = 100; Low1 = 66.5 }) 3).Veredito -eq 'igual')
$r0 = @(New-VMDRelatorio ([pscustomobject]@{ Id = 'b'; Jogo = 'x'; Data = '2'; Fps = 90; Low1 = 60; Low01 = 50; MedianaMs = 1; P99Ms = 1; Engasgos = 0; Quadros = 1; Segundos = 1; Ajustes = @() }) @([pscustomobject]@{ Id = 'a'; Jogo = 'x'; Data = '1'; Fps = 100; Low1 = 70; Low01 = 60; MedianaMs = 1; P99Ms = 1; Engasgos = 0; Quadros = 1; Segundos = 1; Ajustes = @() }) @{})
Check 'sem variação medida o veredito é provável' ($r0[1].Selo -eq 'PIOROU (PROVÁVEL)' -and $r0[1].Veredito -eq 'aviso')
Check 'assinatura ignora ordem' ((Get-VMDAssinatura @('b', 'a')) -eq (Get-VMDAssinatura @('a', 'b')))

# Relatório
$m1 = [pscustomobject]@{ Id = '1'; Jogo = 'cs2'; Data = '2026-12-13 20:00'; Fps = 200; Low1 = 150; Low01 = 120; MedianaMs = 5; P99Ms = 7; Engasgos = 3; Quadros = 12000; Segundos = 60; Ajustes = @() }
$m2 = [pscustomobject]@{ Id = '2'; Jogo = 'cs2'; Data = '2026-12-13 20:05'; Fps = 202; Low1 = 151; Low01 = 121; MedianaMs = 5; P99Ms = 7; Engasgos = 2; Quadros = 12100; Segundos = 60; Ajustes = @() }
$m3 = [pscustomobject]@{ Id = '3'; Jogo = 'cs2'; Data = '2026-12-13 20:20'; Fps = 230; Low1 = 175; Low01 = 140; MedianaMs = 4.3; P99Ms = 6; Engasgos = 1; Quadros = 13800; Segundos = 60; Ajustes = @('IntegridadeMemoria') }
$r = @(New-VMDRelatorio $m1 @($m1) @{})
Check 'primeira medição vira linha de base' ($r.Count -eq 2 -and $r[1].Selo -eq 'LINHA DE BASE')
$r = @(New-VMDRelatorio $m3 @($m1, $m2, $m3) @{ IntegridadeMemoria = 'Desativar Integridade de Memória' })
Check 'comparação com ganho real' ($r[1].Selo -eq 'GANHO REAL')
Check 'lista o ajuste aplicado entre as duas' ($r[1].Motivos -like '*aplicados: Desativar Integridade de Memória*')
Check 'usa o ruído medido das duas iguais' ($r[1].Motivos -like '*medida: ±2*')
Check 'métricas da comparação' ($r[1].Metricas.Count -eq 4)

# Histórico em disco
$arq = Join-Path ([IO.Path]::GetTempPath()) "vp-med-$([guid]::NewGuid()).json"
try {
    Check 'histórico inexistente = vazio' (@(Read-VMDHistorico $arq).Count -eq 0)
    Save-VMDHistorico $arq @($m1, $m3)
    $h = @(Read-VMDHistorico $arq)
    Check 'histórico salvo e lido' ($h.Count -eq 2 -and $h[1].Fps -eq 230 -and @($h[1].Ajustes)[0] -eq 'IntegridadeMemoria')
    Save-VMDHistorico $arq @($m1)
    Check 'um item só continua lista' (@(Read-VMDHistorico $arq).Count -eq 1)
    [IO.File]::WriteAllText($arq, '[[], {"x":1}]')
    Check 'itens estranhos no arquivo são ignorados' (@(Read-VMDHistorico $arq).Count -eq 0)
    Check 'relatório aceita histórico com lixo' (@(New-VMDRelatorio $m1 @(@(), $m1) @{}).Count -eq 2)
} finally { Remove-Item $arq -ErrorAction SilentlyContinue }

$fonte = Get-Content (Join-Path $PSScriptRoot '..\Medicao\Medicao.psm1') -Raw
Check 'baixa só do GitHub da Intel, com SHA-256 fixo' ($fonte -match 'github\.com/GameTechDev/PresentMon/releases/download/' -and $fonte -match "PresentMonSha256 = '[0-9A-F]{64}'")
Check 'confere a assinatura da Intel' ($fonte -match 'O=Intel Corporation')
"Medição: $script:ok verificações passaram; nada foi executado."
