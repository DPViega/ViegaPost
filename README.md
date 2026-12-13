# ViegaPost

Pós-formatação do Windows em poucos cliques: instala os programas que você usa e aplica só otimizações com efeito real, cada uma explicada, com alerta de risco e botão para desfazer.

**[Baixar a versão mais recente](https://github.com/DPViega/ViegaPost/releases/latest)** → `ViegaPost-Setup-x.y.z.exe`

## O que ele faz

- **Início:** classifica o PC (fraco, médio, forte; desktop, notebook ou VM) e mostra os próximos passos.
- **Apps:** 85 programas em 8 categorias, instalados por winget, Microsoft Store ou página oficial.
- **Otimização:** ajustes de Windows e placa de vídeo, com "Recomendado", "Evite se", risco e reversão em cada card. Tudo começa desmarcado.
- **Manutenção:** limpeza segura de arquivos antigos (espaço em disco, não FPS) e checagem diária do que o Windows desfaz.
- **Ferramentas:** ponto de restauração, voltar ajustes ao padrão e diagnóstico de travamentos.

## Regras do projeto

1. Nada vem marcado: você escolhe.
2. Sem placebo: itens sem ganho de desempenho dizem isso; os que não fazem nada saíram.
3. Tudo que é possível tem volta: o valor original de cada mudança fica salvo.
4. A Microsoft Store nunca é removida.

## Instalação e atualização

O instalador coloca o app em `Arquivos de Programas\ViegaPost` com atalhos no menu Iniciar. Ao abrir, o app consulta as Releases deste repositório; quando há versão nova, aparece **"Nova versão disponível"**. A atualização baixa só do GitHub deste projeto, confere o SHA-256 publicado e reinstala em silêncio.

O instalador ainda não é assinado digitalmente, então o SmartScreen pode avisar na primeira vez ("Mais informações → Executar assim mesmo").

Requer Windows 10 ou 11 (64 bits) e permissão de administrador.

## Publicar uma versão (mantenedor)

```powershell
.\scripts\Publicar-Versao.ps1 -Versao 2.4.1 -Notas "O que mudou"
```

O script roda os testes, atualiza `$VersaoApp`, cria o commit e a tag `v2.4.1` e envia. O GitHub Actions gera o instalador, o ZIP portátil e o `SHA256SUMS.txt` e publica a Release; os apps instalados passam a oferecer a atualização.

## Testes

```powershell
powershell -File tests\Test-ViegaPost.ps1      # catálogo e lógica de backup
powershell -File tests\Test-Manutencao.ps1     # limpeza em pastas de teste
powershell -File tests\Test-Atualizador.ps1    # atualização, sem internet
powershell -STA -File tests\Smoke-UI.ps1       # monta a interface sem abrir
```
