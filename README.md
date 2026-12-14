<p align="center">
  <img src="docs/img/banner.png" alt="ViegaPost: Windows recém-formatado, pronto e rápido em poucos cliques" width="100%">
</p>

<p align="center">
  <a href="https://github.com/DPViega/ViegaPost/releases/latest"><img alt="Versão" src="https://img.shields.io/github/v/release/DPViega/ViegaPost?style=flat-square&label=vers%C3%A3o&color=00F5D4&labelColor=0A0E14"></a>
  <a href="https://github.com/DPViega/ViegaPost/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/DPViega/ViegaPost/total?style=flat-square&label=downloads&color=00F5D4&labelColor=0A0E14"></a>
  <img alt="Windows 10 e 11" src="https://img.shields.io/badge/Windows-10%20%7C%2011-00F5D4?style=flat-square&labelColor=0A0E14">
  <a href="https://github.com/DPViega/ViegaPost/actions/workflows/release.yml"><img alt="Build" src="https://img.shields.io/github/actions/workflow/status/DPViega/ViegaPost/release.yml?style=flat-square&label=build&labelColor=0A0E14"></a>
</p>

<p align="center">
  <a href="https://github.com/DPViega/ViegaPost/releases/latest"><b>Baixar o instalador</b></a>
  &nbsp;·&nbsp;
  <a href="#o-que-ele-faz">O que ele faz</a>
  &nbsp;·&nbsp;
  <a href="#perguntas-frequentes">Perguntas</a>
  &nbsp;·&nbsp;
  <a href="#para-quem-desenvolve">Desenvolver</a>
</p>

---

Formatou o PC? O ViegaPost instala os programas que você usa e aplica **só as otimizações que fazem diferença de verdade**. Cada uma vem com o porquê, o risco e um botão para desfazer.

Ele é diferente da maioria dos "otimizadores" num ponto: **não promete FPS que não existe.** Ajustes sem ganho medido dizem isso no próprio card. Placebos conhecidos, como "limpar RAM", apagar Prefetch e ajustes antigos de prioridade de jogo, ficaram de fora de propósito.

## Por que confiar

<table>
  <tr>
    <td width="25%" valign="top"><b>Nada vem marcado</b><br><sub>Você escolhe cada item. A Otimização Recomendada também começa desmarcada.</sub></td>
    <td width="25%" valign="top"><b>Sem placebo</b><br><sub>Cada card diz o impacto real. Quando não há ganho de desempenho, o card avisa.</sub></td>
    <td width="25%" valign="top"><b>Tudo que pode, volta</b><br><sub>O valor original de cada mudança fica salvo. Desfaça um item ou tudo de uma vez.</sub></td>
    <td width="25%" valign="top"><b>Diz quando não volta</b><br><sub>Limpezas e remoções aparecem como <i>SEM VOLTA</i> antes de você confirmar.</sub></td>
  </tr>
</table>

## O que ele faz

<p align="center">
  <img src="docs/img/inicio.png" alt="Tela Início do ViegaPost" width="88%">
</p>

| Seção | O que você encontra |
|---|---|
| **Início** | Classifica o PC (fraco, médio ou forte; desktop, notebook ou VM), mostra o estado e sugere os próximos passos. Avisa até quando o monitor está abaixo da frequência máxima. |
| **Apps** | Mais de 80 programas em 8 categorias, instalados pelo winget, pela Microsoft Store ou pela página oficial. Pula os que já estão instalados. |
| **Otimização** | Ajustes de Windows e de placa de vídeo (NVIDIA, AMD, Intel). Cada card mostra *Recomendado*, *Evite se*, risco, se pede reinício e se tem volta. Os modos Simples e Avançado escondem ou mostram as abas mais técnicas. |
| **Energia** | 27 planos de energia, cada um explicando o que muda, com aviso de consumo e temperatura. |
| **Manutenção** | Limpeza segura de arquivos antigos (libera espaço; não aumenta FPS), Sensor de Armazenamento e uma checagem diária que pega o que o Windows desfaz sozinho. |
| **Ferramentas** | Medir FPS antes e depois (PresentMon: média, 1% e 0,1% low, com a variação natural calculada), checkup do PC (XMP, BIOS, microcode, chipset, X3D, VBS), erros de hardware, saúde dos discos, teste de rede, ponto de restauração, voltar ajustes ao padrão, diagnóstico de travamentos, atualizar apps e o próprio app. |

<table>
  <tr>
    <td width="50%"><img src="docs/img/otimizacao.png" alt="Otimização com dois ajustes selecionados"></td>
    <td width="50%"><img src="docs/img/manutencao.png" alt="Manutenção automática"></td>
  </tr>
  <tr>
    <td align="center"><sub>Cards com risco, volta e reinício; a barra resume o que vai acontecer</sub></td>
    <td align="center"><sub>Manutenção em três ritmos, sem atrapalhar jogo</sub></td>
  </tr>
</table>

## Instalar

1. Baixe **`ViegaPost-Setup-x.y.z.exe`** na [última versão](https://github.com/DPViega/ViegaPost/releases/latest).
2. Execute e siga o instalador. Ele cria os atalhos no menu Iniciar e, se você quiser, na Área de Trabalho.
3. Abra o ViegaPost. Ele pede permissão de administrador, porque mexe em configurações do sistema.

> [!NOTE]
> O instalador ainda não tem assinatura digital, então o Windows pode mostrar *"O Windows protegeu o computador"*. Clique em **Mais informações → Executar assim mesmo**. Se quiser conferir o arquivo, compare com o `SHA256SUMS.txt` publicado na mesma versão.

**Requisitos:** Windows 10 ou 11 de 64 bits e uma conta de administrador. Prefere não instalar? Cada versão também tem um ZIP portátil: extraia e abra o `viega-post.bat`.

## Atualização automática

Ao abrir, o ViegaPost consulta as versões publicadas aqui. Quando existe uma mais nova, aparece **"Nova versão disponível"** e um clique resolve o resto.

```mermaid
flowchart LR
    A[ViegaPost abre] --> B{Versão nova<br/>no GitHub?}
    B -- não --> C[Segue normal]
    B -- sim --> D[Você clica em Atualizar]
    D --> E[Baixa o instalador<br/>só deste repositório]
    E --> F{SHA-256 confere?}
    F -- não --> G[Apaga o arquivo<br/>nada é instalado]
    F -- sim --> H[Instala em silêncio<br/>e reabre o app]
```

Seus backups, ajustes aplicados e configurações continuam onde estão. A única coisa enviada para fora do seu PC é a consulta pública à API do GitHub.

## Perguntas frequentes

<details>
<summary><b>Vai aumentar meu FPS?</b></summary>
<br>
Depende do PC, e o app não promete números. O que mais costuma ajudar: o monitor na frequência certa (o Início avisa), o driver de vídeo e o modo de jogo bem configurados e menos coisa abrindo junto com o Windows. Ajustes sem ganho medido dizem isso no próprio card.
</details>

<details>
<summary><b>E se algo der errado?</b></summary>
<br>
Três redes de segurança: o <b>ponto de restauração</b> antes de aplicar, o <b>Desfazer</b> em cada card (volta o valor original salvo) e o <b>Voltar ajustes ao padrão</b>, que devolve tudo que o app mudou. A Otimização Recomendada ainda tem um <b>Reverter tudo</b> só dela.
</details>

<details>
<summary><b>A manutenção automática precisa do app aberto?</b></summary>
<br>
Não. Ela roda pelo Agendador de Tarefas do Windows. A cada 30 minutos limpa temporários antigos, mas só se não houver jogo aberto, o PC estiver na tomada e a CPU estiver livre. A limpeza completa roda a cada 7 dias, e a checagem de saúde roda uma vez por dia.
</details>

<details>
<summary><b>Por que ele não "limpa a RAM" nem apaga o Prefetch?</b></summary>
<br>
Porque isso piora o desempenho. A memória em cache é o Windows guardando o que você usa para abrir mais rápido, e o Prefetch acelera a inicialização. A única exceção é uma opção desligada por padrão, que só age quando a memória livre fica abaixo de 1 GB.
</details>

<details>
<summary><b>Ele remove a Microsoft Store ou o Windows Defender?</b></summary>
<br>
Não. A Store nunca é removida, e nenhum ajuste desliga o antivírus.
</details>

## Para quem desenvolve

O app é PowerShell com WPF, sem nada para compilar.

```
ViegaPost.ps1            interface e motor (aplicar, backup, desfazer)
catalogo.json            apps, ajustes e planos: o que aparece em cada card
Manutencao/              limpeza segura, checagem diária e tarefas agendadas
Atualizacao/             atualizador (GitHub Releases + SHA-256)
instalador/              script do Inno Setup
scripts/                 publicação de versões
tests/                   testes que rodam sem mexer no sistema
.github/workflows/       gera instalador, ZIP e Release a cada tag
```

**Testes**

```powershell
powershell -File tests\Test-ViegaPost.ps1      # catálogo e lógica de backup
powershell -File tests\Test-Manutencao.ps1     # limpeza em pastas de teste
powershell -File tests\Test-Atualizador.ps1    # atualização, sem internet
powershell -STA -File tests\Smoke-UI.ps1       # monta a interface sem abrir
```

**Publicar uma versão**

```powershell
.\scripts\Publicar-Versao.ps1 -Versao 2.4.1 -Notas "O que mudou"
```

O script roda os testes, atualiza a versão, cria o commit e a tag e envia tudo. O GitHub Actions roda os testes de novo no Windows, gera o instalador, o ZIP portátil e o `SHA256SUMS.txt` e publica a Release. A partir daí, os apps instalados já oferecem a atualização.

## Referências

As decisões seguem documentação e medições, não listas populares de tweaks: a documentação da Microsoft, [AtlasOS](https://github.com/Atlas-OS/Atlas), [Win11Debloat](https://github.com/Raphire/Win11Debloat), as [pesquisas do djdallmann](https://github.com/djdallmann/GamingPCSetup) e o [PresentMon](https://github.com/GameTechDev/PresentMon). Aparecer nessas fontes não basta para um ajuste entrar no app: ele precisa ter efeito explicável. Detalhes em [`docs/RELATORIO-2.1.0.md`](docs/RELATORIO-2.1.0.md).

## Licença

Código sob a licença [MIT](LICENSE). As fontes e os planos de energia de terceiros mantêm as licenças e a autoria originais: veja [`THIRD-PARTY-NOTICES.md`](THIRD-PARTY-NOTICES.md).

<p align="center"><sub>Feito por <a href="https://github.com/DPViega">Viega</a> · fontes Sora e JetBrains Mono (SIL OFL)</sub></p>
