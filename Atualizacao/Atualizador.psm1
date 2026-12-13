Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# ATUALIZAÇÃO (ViegaPost 2.4.0)
#   Consulta a última versão publicada em github.com/DPViega/ViegaPost (Releases),
#   baixa o instalador só de endereços do GitHub, confere o SHA-256 publicado junto
#   e roda o instalador em modo silencioso. Nada é enviado além da consulta pública
#   à API do GitHub.
# ---------------------------------------------------------------------------
$script:VUPRepo = 'DPViega/ViegaPost'

function ConvertTo-VUPVersion([string]$Texto) {
    $t = ([string]$Texto).Trim().TrimStart('v', 'V')
    $v = $null
    if ([version]::TryParse($t, [ref]$v)) { return $v }
    return $null
}
function Test-VUPNewer([string]$Remota, [string]$Local) {
    $r = ConvertTo-VUPVersion $Remota; $l = ConvertTo-VUPVersion $Local
    if (-not $r -or -not $l) { return $false }
    return ($r -gt $l)
}
function Test-VUPAllowedUrl([string]$Url) {
    # Só downloads de release deste repositório, por HTTPS, no domínio do GitHub.
    $u = $null
    if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$u)) { return $false }
    if ($u.Scheme -ne 'https' -or $u.Host -ne 'github.com' -or $u.UserInfo -or $u.Query -or $u.Fragment) { return $false }
    return $u.AbsolutePath.StartsWith("/$script:VUPRepo/releases/download/", [StringComparison]::Ordinal)
}
function Initialize-VUPTls {
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
}
function ConvertFrom-VUPRelease($Release) {
    # Recebe o JSON de /releases/latest e devolve só o que o app usa.
    if (-not $Release -or -not $Release.PSObject.Properties['tag_name']) { throw 'Resposta do GitHub sem versão.' }
    $versao = ConvertTo-VUPVersion ([string]$Release.tag_name)
    if (-not $versao) { throw 'Versão publicada em formato desconhecido.' }
    $assets = @($Release.assets)
    $setup = @($assets | Where-Object { [string]$_.name -match '^ViegaPost-Setup-[0-9][0-9.]*\.exe$' })
    $sums = @($assets | Where-Object { [string]$_.name -eq 'SHA256SUMS.txt' })
    if ($setup.Count -ne 1 -or $sums.Count -ne 1) { throw 'A versão publicada não tem instalador e lista de SHA-256.' }
    foreach ($u in @($setup[0].browser_download_url, $sums[0].browser_download_url)) {
        if (-not (Test-VUPAllowedUrl ([string]$u))) { throw 'Endereço de download fora do GitHub do ViegaPost; nada foi baixado.' }
    }
    $notas = ''
    if ($Release.PSObject.Properties['body'] -and $Release.body) { $notas = [string]$Release.body }
    if ($notas.Length -gt 1500) { $notas = $notas.Substring(0, 1500) + '…' }
    return [pscustomobject]@{
        Versao  = $versao.ToString()
        Tag     = [string]$Release.tag_name
        Nome    = [string]$setup[0].name
        Url     = [string]$setup[0].browser_download_url
        Tamanho = [int64]$setup[0].size
        SumsUrl = [string]$sums[0].browser_download_url
        Notas   = $notas
        Pagina  = "https://github.com/$script:VUPRepo/releases/tag/$([Uri]::EscapeDataString([string]$Release.tag_name))"
    }
}
function Get-VUPLatest([int]$Timeout = 8) {
    Initialize-VUPTls
    $r = Invoke-RestMethod -Uri "https://api.github.com/repos/$script:VUPRepo/releases/latest" -Headers @{ 'User-Agent' = 'ViegaPost-Atualizador'; 'Accept' = 'application/vnd.github+json' } -TimeoutSec $Timeout -UseBasicParsing
    return (ConvertFrom-VUPRelease $r)
}
function Get-VUPExpectedHash([string]$SumsText, [string]$Nome) {
    foreach ($linha in ($SumsText -split "`r?`n")) {
        if ($linha -match '^\s*([0-9a-fA-F]{64})\s+\*?(\S+)\s*$' -and $Matches[2] -ceq $Nome) { return $Matches[1].ToLowerInvariant() }
    }
    throw "SHA-256 de $Nome não encontrado na lista publicada."
}
function Save-VUPInstaller($Info, [string]$Pasta = (Join-Path $env:TEMP 'ViegaPost-atualizacao')) {
    # Baixa o instalador, confere o SHA-256 e devolve o caminho. Em qualquer falha, apaga o arquivo.
    if (-not (Test-VUPAllowedUrl $Info.Url) -or -not (Test-VUPAllowedUrl $Info.SumsUrl)) { throw 'Endereço de download inválido.' }
    if ($Info.Nome -notmatch '^ViegaPost-Setup-[0-9][0-9.]*\.exe$') { throw 'Nome de instalador inválido.' }
    Initialize-VUPTls
    [void][IO.Directory]::CreateDirectory($Pasta)
    $h = @{ 'User-Agent' = 'ViegaPost-Atualizador' }
    $sums = [Text.Encoding]::UTF8.GetString((Invoke-WebRequest -Uri $Info.SumsUrl -Headers $h -TimeoutSec 30 -UseBasicParsing).RawContentStream.ToArray())
    $esperado = Get-VUPExpectedHash $sums $Info.Nome
    $destino = Join-Path $Pasta $Info.Nome
    if (Test-Path -LiteralPath $destino) { Remove-Item -LiteralPath $destino -Force }
    try {
        Invoke-WebRequest -Uri $Info.Url -Headers $h -TimeoutSec 600 -OutFile $destino -UseBasicParsing
        $real = (Get-FileHash -LiteralPath $destino -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($real -ne $esperado) { throw 'O arquivo baixado não confere com o SHA-256 publicado. Nada foi instalado.' }
        return $destino
    } catch {
        Remove-Item -LiteralPath $destino -Force -ErrorAction SilentlyContinue
        throw
    }
}
function Start-VUPInstall([string]$Instalador) {
    # Roda em silêncio; o app se fecha logo depois de chamar isto. /RELAUNCH=1 reabre o app ao terminar.
    Start-Process -FilePath $Instalador -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', '/RELAUNCH=1'
}
function Test-VUPDevCopy([string]$AppDir) {
    # Cópia de desenvolvimento (repositório git): não oferece instalar por cima.
    return (Test-Path -LiteralPath (Join-Path $AppDir '.git'))
}
Export-ModuleMember -Function *-VUP*
