param([string]$Project = (Split-Path $PSScriptRoot -Parent))
# Testes do atualizador. Não acessa a internet: os downloads são simulados.
$ErrorActionPreference = 'Stop'
$mod = Import-Module (Join-Path $Project 'Atualizacao\Atualizador.psm1') -Force -PassThru
$script:Checks = 0
function Check([bool]$c, [string]$m) { if (-not $c) { throw "FALHOU: $m" }; $script:Checks++ }
function Reject([scriptblock]$code, [string]$m) { $x = $false; try { & $code | Out-Null } catch { $x = $true }; Check $x $m }
$fx = Join-Path ([IO.Path]::GetTempPath()) ('ViegaPost-upd-' + [guid]::NewGuid().ToString('N'))
try {
    # Versões
    Check ((ConvertTo-VUPVersion 'v2.4.0') -eq [version]'2.4.0') 'Lê tag v2.4.0'
    Check ($null -eq (ConvertTo-VUPVersion 'beta')) 'Recusa versão sem número'
    Check (Test-VUPNewer 'v2.4.1' '2.4.0') 'Detecta versão nova'
    Check (Test-VUPNewer 'v2.10.0' '2.9.0') 'Compara como número, não como texto'
    Check (-not (Test-VUPNewer 'v2.4.0' '2.4.0')) 'Mesma versão não é nova'
    Check (-not (Test-VUPNewer 'v2.3.0' '2.4.0')) 'Versão antiga não é nova'
    Check (-not (Test-VUPNewer 'lixo' '2.4.0')) 'Tag inválida não é nova'

    # Endereços permitidos
    $ok = 'https://github.com/DPViega/ViegaPost/releases/download/v2.4.0/ViegaPost-Setup-2.4.0.exe'
    Check (Test-VUPAllowedUrl $ok) 'Aceita download de release do repositório'
    foreach ($bad in @('http://github.com/DPViega/ViegaPost/releases/download/v2.4.0/x.exe',
            'https://github.com.evil.example/DPViega/ViegaPost/releases/download/v2.4.0/x.exe',
            'https://github.com/OutraConta/ViegaPost/releases/download/v2.4.0/x.exe',
            'https://github.com/DPViega/ViegaPost/archive/main.zip',
            'https://user:pw@github.com/DPViega/ViegaPost/releases/download/v2.4.0/x.exe',
            'https://github.com/DPViega/ViegaPost/releases/download/v2.4.0/x.exe?x=1',
            'nao-e-url')) { Check (-not (Test-VUPAllowedUrl $bad)) "Recusa $bad" }

    # Release
    function NovaRelease($setupUrl = $ok, $sums = $true) {
        $a = @([pscustomobject]@{ name = 'ViegaPost-Setup-2.4.1.exe'; browser_download_url = $setupUrl; size = 1234 })
        if ($sums) { $a += [pscustomobject]@{ name = 'SHA256SUMS.txt'; browser_download_url = 'https://github.com/DPViega/ViegaPost/releases/download/v2.4.1/SHA256SUMS.txt'; size = 10 } }
        return [pscustomobject]@{ tag_name = 'v2.4.1'; body = 'Notas'; assets = $a }
    }
    $info = ConvertFrom-VUPRelease (NovaRelease)
    Check ($info.Versao -eq '2.4.1' -and $info.Nome -eq 'ViegaPost-Setup-2.4.1.exe' -and $info.Pagina -like 'https://github.com/DPViega/ViegaPost/releases/tag/*') 'Lê a release'
    Reject { ConvertFrom-VUPRelease (NovaRelease -sums $false) } 'Release sem SHA-256 recusada'
    Reject { ConvertFrom-VUPRelease (NovaRelease 'https://evil.example/x.exe') } 'Release com link de fora recusada'
    Reject { ConvertFrom-VUPRelease ([pscustomobject]@{ assets = @() }) } 'Resposta sem tag recusada'

    # Lista de SHA-256
    $h = ('a' * 64)
    Check ((Get-VUPExpectedHash "$h  ViegaPost-Setup-2.4.1.exe`n$('b'*64)  outro.zip" 'ViegaPost-Setup-2.4.1.exe') -eq $h) 'Acha o hash pelo nome'
    Check ((Get-VUPExpectedHash "$($h.ToUpper()) *ViegaPost-Setup-2.4.1.exe" 'ViegaPost-Setup-2.4.1.exe') -eq $h) 'Aceita formato binário (*) e maiúsculas'
    Reject { Get-VUPExpectedHash "$h  outro.exe" 'ViegaPost-Setup-2.4.1.exe' } 'Hash ausente recusado'

    # Download simulado: hash certo passa, hash errado apaga o arquivo
    $conteudo = [Text.Encoding]::ASCII.GetBytes('instalador de teste')
    $sha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($conteudo)).Replace('-', '').ToLowerInvariant()
    & $mod {
        param($bytes, $sums)
        $script:FakeBytes = $bytes; $script:FakeSums = $sums
        function script:Invoke-WebRequest { param($Uri, $Headers, $TimeoutSec, $OutFile, [switch]$UseBasicParsing)
            if ($OutFile) { [IO.File]::WriteAllBytes($OutFile, $script:FakeBytes); return }
            return [pscustomobject]@{ RawContentStream = (New-Object IO.MemoryStream (, [Text.Encoding]::UTF8.GetBytes($script:FakeSums))) }
        }
    } $conteudo "$sha  ViegaPost-Setup-2.4.1.exe"
    $p = Save-VUPInstaller $info $fx
    Check ((Test-Path $p) -and ([IO.File]::ReadAllBytes($p).Length -eq $conteudo.Length)) 'Download com SHA-256 certo é aceito'
    & $mod { $script:FakeSums = ('0' * 64) + '  ViegaPost-Setup-2.4.1.exe' }
    Reject { Save-VUPInstaller $info $fx } 'SHA-256 diferente é recusado'
    Check (-not (Test-Path (Join-Path $fx 'ViegaPost-Setup-2.4.1.exe'))) 'Arquivo recusado é apagado'
    $mal = $info.PSObject.Copy(); $mal.Nome = '..\..\evil.exe'
    Reject { Save-VUPInstaller $mal $fx } 'Nome de arquivo perigoso recusado'

    # Cópia de desenvolvimento
    [void][IO.Directory]::CreateDirectory((Join-Path $fx 'dev\.git'))
    Check (Test-VUPDevCopy (Join-Path $fx 'dev')) 'Reconhece cópia git'
    Check (-not (Test-VUPDevCopy $fx)) 'Instalação normal não é cópia git'

    "Atualizador: $script:Checks verificações passaram; nada foi baixado da internet."
} finally { Remove-Item -LiteralPath $fx -Recurse -Force -ErrorAction SilentlyContinue }
