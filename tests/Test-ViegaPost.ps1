param([string]$Project = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference='Stop'
$t=$null; $e=$null
$ast=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $Project 'ViegaPost.ps1'),[ref]$t,[ref]$e)
$script:checks=New-Object System.Collections.ArrayList
function Check($name,$condition) { if(-not $condition){throw "FAIL: $name"}; [void]$script:checks.Add($name) }
function LoadFunction($name) {
 $n=$ast.FindAll({param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst]},$true) | Where-Object Name -eq $name | Select-Object -First 1
 . ([scriptblock]::Create(($n.Extent.Text -replace ('^function\s+'+[regex]::Escape($name)),('function script:'+$name))))
}
Check 'PowerShell syntax' ($e.Count -eq 0)
$Catalogo=Get-Content (Join-Path $Project 'catalogo.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$AjustesPorId=@{}; foreach($a in $Catalogo.ajustes){$AjustesPorId[$a.id]=$a}
Check 'Unique adjustment IDs' ($AjustesPorId.Count -eq $Catalogo.ajustes.Count)
Check 'All choices start unchecked' (@(@($Catalogo.ajustes)+@($Catalogo.categorias | ForEach-Object itens) | Where-Object padrao).Count -eq 0)
foreach($a in $Catalogo.ajustes){foreach($key in 'nome','desc','recomendado','evitar','risco','impacto','evidencia','obsReverter'){Check ("Info $($a.id): $key") (-not [string]::IsNullOrWhiteSpace([string]$a.$key))}}
foreach($ab in $Catalogo.abasAjustes){foreach($g in $ab.grupos){foreach($id in $g.ids){Check "Reference $id" ($AjustesPorId.ContainsKey($id))}}}
foreach($pl in $Catalogo.planos){if($pl.arquivo){Check "Plan file $($pl.id)" (Test-Path (Join-Path $Project $pl.arquivo))}}
foreach($a in $Catalogo.ajustes){if($a.guia){Check "Guide file $($a.id)" (Test-Path (Join-Path (Join-Path $Project 'GPU') $a.guia))}}
Check 'Unused MMCSS fields gone' (-not (@($Catalogo.ajustes | ForEach-Object registro | Where-Object { $_.n -in 'GPU Priority','SFIO Priority' }).Count))
Check 'No active NVIDIA imports' (@($Catalogo.ajustes | Where-Object nip).Count -eq 0)
foreach($name in 'PlanejarOtimizacao','RegistrarOriginal','RegistrarAcao','SalvarBackup','SalvarSessao','GravarJsonAtomico','DesfazerAjuste','RestaurarEntradas','RodarAjuste','ConverterValor','Set-Reg'){LoadFunction $name}
function IncompativelOS($a) {return ($script:is10 -and $a.so -eq '11') -or (-not $script:is10 -and $a.so -eq '10')}
foreach($is10 in $false,$true){$script:is10=$is10; foreach($ram in 0,4,8,16,32){foreach($notebook in $false,$true){foreach($vm in $false,$true){
 $pc=[pscustomobject]@{Ram=$ram;Notebook=$notebook;VM=$vm;Classe='FRACO';Gpus=@('NVIDIA','AMD');Impressoras=0}
 $plan=@(PlanejarOtimizacao $pc)
 Check "Auto allowlist win10=$is10 RAM=$ram notebook=$notebook VM=$vm" (@($plan | Where-Object { $_.Ajuste.id -notin 'OtimizacaoJanela','DesativarGameDVR','Proc_Navegadores','EfeitosVisuais' }).Count -eq 0)
 Check 'Auto reversible low risk' (@($plan | Where-Object { $_.Ajuste.risco -ne 'baixo' -or $_.Ajuste.reversivel -ne $true }).Count -eq 0)
}}}}
$risk=$AjustesPorId.Proc_Navegadores.risco; $AjustesPorId.Proc_Navegadores.risco='alto'
Check 'Auto rejects high risk metadata' (@(PlanejarOtimizacao $pc | Where-Object { $_.Ajuste.id -eq 'Proc_Navegadores' }).Count -eq 0)
$AjustesPorId.Proc_Navegadores.risco=$risk
$fixture=Join-Path $PSScriptRoot ('test-data-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
$sync=@{Falhas=@();Feito=0;Abortar=$false}; $script:logs=@(); $script:BuildWin=26100
function Log($m){$script:logs+= $m}; function Avancar{$sync.Feito++}
$file=Join-Path $fixture 'atomic.json'
GravarJsonAtomico $file ([ordered]@{a=1}); GravarJsonAtomico $file ([ordered]@{a=2})
Check 'Atomic JSON replacement' ((Get-Content $file -Raw | ConvertFrom-Json).a -eq 2)
Check 'Previous JSON preserved' ((Get-Content ($file+'.anterior') -Raw | ConvertFrom-Json).a -eq 1)
$script:ArquivoBackup=Join-Path $fixture 'global.json'; $script:SessaoArquivo=Join-Path $fixture 'session.json'
$script:Backup=[ordered]@{}; $script:Sessao=[ordered]@{}; $script:BackupAtivo=$true; $script:AjusteAtual='a'
RegistrarAcao 'test' 'original'
Check 'Global original persisted immediately' ((Get-Content $script:ArquivoBackup -Raw | ConvertFrom-Json).'acao|test'.v -eq 'original')
Check 'Session original persisted immediately' ((Get-Content $script:SessaoArquivo -Raw | ConvertFrom-Json).'acao|test'.v -eq 'original')
$script:AjusteAtual='b'; $caught=$false
try{RegistrarAcao 'test' 'second'}catch{$caught=$true}
Check 'Conflicting resource rejected' $caught
# Never call real registry commands. All registry operations below are doubles.
function Test-Path {param($LiteralPath,$Path) return $true}
function Get-Item {param($LiteralPath) $obj=[pscustomobject]@{}; $obj|Add-Member ScriptMethod GetValueNames {return @('value')}; $obj|Add-Member ScriptMethod GetValueKind {param($n) return 'DWord'}; $obj|Add-Member ScriptMethod GetValue {param($n,$v,$o) return 7}; return $obj}
$script:AjusteAtual='new'; $script:writeCalled=$false
function New-ItemProperty { [CmdletBinding()]param($LiteralPath,$Name,$Value,$PropertyType,[switch]$Force) $script:writeCalled=$true; throw 'simulated registry denial' }
$caught=$false; try{Set-Reg 'FAKE:\Key' 'value' 1}catch{$caught=$true}
Check 'Registry failure terminates' $caught
Check 'Original persisted before denied mutation' ((Get-Content $script:ArquivoBackup -Raw | ConvertFrom-Json).'reg|FAKE:\Key|value'.v -eq 7)
$script:Backup=[ordered]@{'reg|FAKE:\Key|value'=[pscustomobject]@{t='reg';aj='test';c='FAKE:\Key';n='value';v=7;tipo='DWord';existia=$true}}
$caught=$false; try{DesfazerAjuste ([pscustomobject]@{alvo='test';alvoPadrao=[pscustomobject]@{FakeService=2}})}catch{$caught=$true}
Check 'Failed undo reported' $caught
Check 'Failed undo retains original' ($script:Backup.Count -eq 1)
# A successful registry restoration must never run the former hardcoded service default.
$script:written=$null; $script:started=$false
function New-ItemProperty { [CmdletBinding()]param($LiteralPath,$Name,$Value,$PropertyType,[switch]$Force) $script:written=$Value }
function Start-Service {param($Name) $script:started=$true}
$script:Backup['reg|FAKE:\Key|value'].v=4
DesfazerAjuste ([pscustomobject]@{alvo='test';alvoPadrao=[pscustomobject]@{FakeService=2}})
Check 'Undo keeps original disabled value' ($script:written -eq 4 -and -not $script:started)
Check 'Successful undo clears restored entry' ($script:Backup.Count -eq 0)
# Storage failure before mutation must stop the worker operation.
function GravarJsonAtomico($arquivo,$dados){$sync.Abortar=$true; throw 'simulated disk full'}
$script:Backup=[ordered]@{}; $script:Sessao=[ordered]@{}; $script:writeCalled=$false
function AplicarAjuste($a){Set-Reg 'FAKE:\Key' 'value' 1}
function New-ItemProperty { [CmdletBinding()]param($LiteralPath,$Name,$Value,$PropertyType,[switch]$Force) $script:writeCalled=$true }
$caught=$false; try{RodarAjuste ([pscustomobject]@{id='test';nome='test'})}catch{$caught=$true}
Check 'Disk failure prevents mutation and aborts batch' ($caught -and -not $script:writeCalled)
[ordered]@{Passed=$script:checks.Count;Failed=0;CatalogAdjustments=$Catalogo.ajustes.Count;Fixture=$fixture;Checks=@($script:checks)} | ConvertTo-Json -Depth 4
