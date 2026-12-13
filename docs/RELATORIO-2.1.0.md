# ViegaPost 2.1.0 — relatório de mudanças

Revisão de 28/09/2026. Comparação com a versão 2.0.0 recebida na pasta do projeto.

## Parecer

O projeto está no caminho certo quando ajuda a escolher, explica consequências e preserva o estado anterior. O principal ganho desta revisão é confiabilidade: menos receitas automáticas, menos alegações sem prova e correções no backup. **Não foi medido aumento de FPS, velocidade ou autonomia.** Contagem de processos e RAM não são demonstração de melhoria.

Não acrescentei uma nova coleção de regedits. Separei campos comprovadamente inertes de mudanças sem benefício geral demonstrado, preferências pessoais e soluções condicionais. Nem toda opção removida era tecnicamente inoperante: algumas modificavam funções úteis sem justificativa para estar numa receita de desempenho.

## Inventário

| Item | Antes | Depois |
|---|---:|---:|
| Ajustes/ações | 216 | 204 (16 retirados, 4 acrescentados) |
| Entradas de apps nas categorias | 89 | 85 (6 retiradas, 2 acrescentadas) |
| Planos de energia | 27 | 27, somente manuais |
| Candidatos do automático | Lista ampla por classe | Até 4, condicionais e desmarcados |

A contagem de apps é de entradas nas categorias; não representa programas únicos nem inclui separadamente todos os atalhos das abas GPU.

## Automático

O planejador aceita somente uma lista explícita e ainda exige risco baixo, reversibilidade declarada e compatibilidade com o Windows. Uma classe de hardware já não autoriza uma lista extensa de desligamentos.

| Opção | Condição / possível benefício | Custo funcional |
|---|---|---|
| Jogos em janela | Windows 11; jogos DX10/DX11 compatíveis | Possível incompatibilidade por jogo; testar e reverter |
| Desativar captura Game DVR | Quem não utiliza captura | Perde recursos de gravação; se já desligada não há ganho esperado |
| Navegadores em segundo plano | Quem não precisa de apps/notificações após fechar | Pode atrasar abertura ou interromper funções de segundo plano |
| Reduzir efeitos visuais | RAM detectada entre 1 e 8 GB | Altera aparência; não promete FPS em jogos |

Tudo começa desmarcado, inclusive nessa tela. O botão aplica somente os escolhidos e tenta criar um ponto de restauração primeiro; falha nessa proteção interrompe o lote. Cada opção mostra descrição, recomendação, contraindicação, evidência/impacto, risco e reversão.

Saíram do automático: serviços, Spooler, diagnósticos, privacidade, tarefas amplas, rede, USB, planos de energia, perfis globais de GPU e exclusão de temporários. “Verificar estado” só consulta; não reaplica ajustes nem adiciona recomendações novas. Resultados não cobertos pelo verificador não são declarados corretos. Uma sessão automática pendente bloqueia mudanças manuais até a reversão para evitar mistura dos históricos.

## Backup e execução

- O original é persistido antes da mutação de cada recurso registrado. JSON usa arquivo temporário, troca no mesmo diretório e cópia `.anterior` ao substituir um backup existente.
- Falha de gravação interrompe o lote. Backup ilegível interrompe a execução em vez de ser tratado como vazio.
- Erros de escrita no Registro são terminantes e o valor aplicado por `Set-Reg` é relido. Falhas passam a aparecer como falhas, em vez de simplesmente continuar até “OK”.
- Desfazer restaura o original registrado, sem sobrescrevê-lo depois com um padrão fixo de serviço. O estado parado/em execução também é registrado para as novas mudanças de serviços.
- Reversão remove do histórico somente recursos restaurados sem erro. Pendências permanecem disponíveis; sessão só é arquivada ao terminar. Isso não equivale a validação completa de todos os efeitos de cada API.
- Ajustes diferentes sobre o mesmo recurso são bloqueados enquanto existe original associado a outro ajuste. Uma segunda instância é impedida por mutex.
- O estado real do armazenamento reservado é lido; estado desconhecido impede alteração. A paginação passa a guardar também `PagingFiles` para preservar configurações manuais nas novas operações.
- Originais de energia de rede são registrados antes de cada alteração; tarefas usam erros terminantes. A reversão de tarefas considera o estado desabilitado anterior.
- Códigos de saída dos instaladores diretos são verificados; downloads usam diretório temporário exclusivo. Foram reforçados retornos de DISM/powercfg e da importação NVIDIA legada.
- A proteção de pacotes essenciais/Store também verifica nomes de pacotes resolvidos, reduzindo risco de um curinga futuro atingir pacote protegido. Remoção Appx não esconde falha para todos os usuários com uma tentativa silenciosa em escopo diferente.

## Ajustes retirados

- **Sis_PerfilMultimidia** — Campos MMCSS sem efeito e ausência de ganho geral demonstrado.
- **Sis_PrioridadeCPU** — Sem ganho consistente; evita tratar valores equivalentes como otimização.
- **AMD_AntiLagGlobal** — Escrita interna do driver sem contrato público/validação por versão.
- **Svc_Telefonia** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_Fax** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_Demo** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_RemoteReg** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_AreaRemota** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_Biometria** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_SmartCard** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_Pagamentos** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_Hotspot** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_WMP** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_Parental** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_HyperVConvidado** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.
- **Svc_BitLocker** — Serviço já parado: desativação preventiva não demonstra ganho de desempenho.

Os 13 serviços retirados eram apresentados no catálogo como “já parados”. Isso não significa que nunca iniciem em qualquer PC. O motivo é não promover desativação preventiva como ganho; alguns são necessários para recursos que o usuário pode utilizar.

Também foram retirados blocos antigos de prioridade de jogos e agrupamento svchost que já não deveriam orientar novas ações. A opção manual de agrupamento que permanece recebe contraindicação e explicação da perda de isolamento.

## GPU, energia e catálogo

- Três imports NVIDIA e a configuração GPU viraram guias. Abrir guia não altera driver. Não há mais promessa de desfazer personalizações do usuário importando um arquivo de “padrões”. Arquivos `.nip` antigos ficam presentes para compatibilidade com históricos legados, cuja reversão exata não pode ser reconstruída retroativamente.
- Guias NVIDIA, AMD dedicada/integrada e Intel dedicada/integrada foram reescritos. Preferem configurações por jogo e comparação A/B, sem percentuais de FPS inventados, desativação genérica da integrada ou ativação automática de XMP/EXPO/DOCP.
- Os 27 planos permanecem por compatibilidade e escolha manual, sem recomendação automática por classe. Cards passam a destacar consumo, temperatura, bateria e limites do desfazer. O estado anterior do plano ativo é o alvo da reversão; clicar em Equilibrado não necessariamente restaura esse estado.
- USB sem suspensão, HAGS, energia da rede, Power Throttling e outros ajustes condicionais deixam de ser apresentados como ganho universal. Desativação de mitigações é contraindicada para uso normal e permanece fora do automático.
- Todas as 204 ações têm campos preenchidos de descrição, recomendação, contraindicação, impacto, risco, evidência e reversão. Preferências e serviços recebem aviso de ausência de ganho geral demonstrado. Os valores de impacto são categorias de apresentação, não resultados de benchmark.
- Apps têm informações de recomendação, contraindicação, risco, impacto e desinstalação; cards detalhados também as exibem. Desinstalar não recupera automaticamente dados ou configurações.
- Remoção Appx informa alcance para todos os usuários e provisionamento. Sticky Notes alerta sobre notas locais e sincronização não confirmada.
- “Marcar todos” ignora itens classificados como alto risco ou não reversíveis. Isso não certifica os demais: cada escolha ainda exige leitura.

## Apps e ferramentas

Retirados das categorias: ISLC, Mem Reduct, Razer Cortex, Windows Update Blocker, Optimizer (hellzerg) e Spotify Lite (TeamAntiLag). Os motivos incluem limpeza recorrente de RAM sem benefício demonstrado, sobreposição com outros otimizadores, bloqueio de atualizações e distribuição modificada. Não se trata de uma afirmação de que todos esses programas sejam maliciosos.

Acrescentados: RAMMap e WinDbg, por páginas oficiais, como ferramentas de diagnóstico. Quatro novas ações abrem Inicialização, Tela avançada e Armazenamento do Windows, ou geram relatório local de bateria. Nenhuma das três páginas altera configurações ao ser aberta; escolhas feitas nelas devem ser desfeitas no próprio Windows. O relatório de bateria pode conter informações do dispositivo e permanece local.

## Interface e diagnóstico

A fonte personalizada estava encapsulada como PSObject nos recursos WPF. Corrigida a atribuição para permitir construir a interface. Foram revistas frases de “100% reversível”, recomendações genéricas de plano para Ryzen, suporte do Windows 10 sem distinguir edições, e certezas sobre RAM/DOCP/serviços baseadas apenas em códigos de parada.

O diagnóstico é triagem: lista eventos e arquivos de dump, sem analisar o conteúdo dos dumps. A comparação antes/depois agora reconhece períodos diferentes e consulta limitada. Parar de travar depois de desfazer é pista, não confirmação causal.

## Testes feitos

- Parser do PowerShell e leitura do JSON.
- 1.987 verificações automatizadas de catálogo e lógica: IDs únicos, referências, arquivos necessários, campos informativos, seleções desmarcadas e seleção do automático em cenários simulados.
- Testes isolados de persistência, falha de disco antes de mutação, conflito de recursos, falha no desfazer preservando o original e restauração de serviço originalmente desabilitado sem forçar padrão.
- Construção de toda a interface WPF em processo separado, sem mostrar a janela nem acionar operações. O cenário desta máquina apresentou três candidatos automáticos, todos desmarcados.

**1.987 são asserções, muitas repetidas por item; não são 1.987 cenários independentes nem testes reais dos 204 ajustes.** Não executei otimizações, remoções, instalações, troca de plano, drivers ou alteração de segurança no Windows do usuário. O teste WPF não substitui teste visual e de cliques. Não compilei nem distribuí um novo EXE; o script e o gerador foram atualizados para 2.1.0.

## Limitações que permanecem

1. Não existe homologação universal. Aplicar/reverter deve ser testado numa VM descartável com snapshots e depois em PCs representativos, incluindo notebook, contas diferentes e builds distintas.
2. O backup legado não contém informação que a versão antiga não salvava. Perfis GPU antigos, limpezas e dados Appx não ganham reversão exata com esta atualização.
3. Algumas opções manuais continuam destrutivas ou têm recuperação parcial. Isso é declarado; foram excluídas do automático e da seleção em massa quando não reversíveis. Hibernação não preserva tamanho/tipo personalizados do arquivo e Objetos 3D legado não preserva conteúdo personalizado da chave. “Tudo tem volta” ainda não é uma promessa verdadeira para o produto inteiro.
4. Backup ainda não é um banco transacional por máquina/SID. Elevação usando outra conta pode afetar HKCU e aplicativos dessa conta administrativa. Falta recuperação assistida de JSON corrompido e detecção completa de modificações externas depois da aplicação.
5. Tratamento de erro melhorou nos caminhos descritos; não há verificação independente de todos os efeitos de cada instalador/API. Assinatura/editor e integridade de todos os downloads merecem uma etapa própria.
6. Planos binários `.pow` não foram importados nem medidos. Os 27 planos são excesso para o público leigo. Recomendo ocultar os experimentais num futuro modo avançado.
7. Classificação de hardware continua heurística, com utilidade limitada para workloads reais. Não deve diagnosticar gargalo nem recomendar compra sozinha.

## Próximos passos com melhor retorno

Primeiro homologar aplicação, reinício e reversão das quatro opções automáticas em VM/PC de teste. Depois criar histórico por usuário/máquina com prévia de valor atual e desejado; reduzir a tela simples; integrar medição repetível via PresentMon e métricas de memória/disco; e oferecer exportação de escolhas/kit de instalação. Essas ideias ficam como próximos passos, não recursos implementados.

## Pesquisa e fontes

Critério: documentação de comportamento e estudos com contexto prevalecem sobre listas populares de tweaks. GitHub foi usado para examinar projetos e pesquisas; existência num repositório não foi tomada como benchmark. Estudos de 2020/2021 são históricos e não homologam sistemas atuais. No YouTube, a busca encontrou os vídeos abaixo, mas a abertura direta falhou; não há alegação de que tenham sido assistidos integralmente.

- [MMCSS: campos de prioridade](https://learn.microsoft.com/en-us/windows/win32/procthread/multimedia-class-scheduler-service) — GPU Priority e SFIO Priority não são usados. Retirada da receita multimídia, sem confundir todos os campos com campos inertes.
- [Suspensão seletiva USB](https://learn.microsoft.com/en-us/windows-hardware/drivers/usbcon/usb-selective-suspend) — Microsoft recomenda mantê-la habilitada. Desligar permanece somente opção manual de diagnóstico.
- [Isolamento de serviços](https://learn.microsoft.com/en-us/windows/application-management/svchost-service-refactoring) — Agrupar processos sacrifica isolamento; contagem não prova ganho. Fora do automático e sem recomendação para pouca RAM.
- [Jogos em janela](https://support.microsoft.com/en-us/windows/hardware/display-graphics/optimizations-for-windowed-games-in-windows-11) — Recurso documentado para DX10/DX11 em janela, com benefício condicionado. Mantido como opção explícita.
- [Taxa do monitor](https://support.microsoft.com/en-us/windows/hardware/display-graphics/change-the-refresh-rate-on-your-monitor-in-windows) — Novo acesso à configuração nativa; sem escolher taxa automaticamente.
- [Powercfg](https://learn.microsoft.com/en-us/windows-hardware/design/device-experiences/powercfg-command-line-options) — Novo relatório de bateria local. Planos continuam escolhas manuais, não receita por classe de hardware.
- [AMD Anti-Lag](https://www.amd.com/en/resources/support-articles/faqs/DH3-033.html) — Preferir controles suportados do painel. Retirada da chave interna global não validada por versão.
- [AMD Snap Settings](https://www.amd.com/en/resources/support-articles/faqs/DH3-003.html) — Guia orienta preservar configurações pelo mecanismo do fabricante; não inventa exportação CLI.
- [Painel NVIDIA](https://www.nvidia.com/content/Control-Panel-Help/vLatest/en-us/mergedProjects/nv3d/Manage_3D_Settings_%28reference%29.htm) — Guias por jogo substituem importações globais sem captura exata do original.
- [RAMMap](https://learn.microsoft.com/en-us/sysinternals/downloads/rammap) — Adicionado como ferramenta de investigação; esvaziar RAM não é rotina de aceleração.
- [WinDbg](https://learn.microsoft.com/en-us/windows-hardware/drivers/debugger/) — Adicionado acesso à ferramenta para análise especializada de dumps.
- [Evento 41](https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/event-id-41-restart) — Desligamento inesperado não identifica sozinho a causa. Textos de diagnóstico menos categóricos.
- [Minidumps](https://learn.microsoft.com/en-us/troubleshoot/windows-client/performance/read-small-memory-dump-file) — Dados de dump têm limitações; o app continua listando eventos/arquivos, não depurando dumps.
- [Restauração do Sistema](https://support.microsoft.com/en-us/windows/experience/backup-recovery/system-restore) — Proteção complementar, não backup universal de dados removidos.
- [Sticky Notes](https://support.microsoft.com/en-us/windows/apps/stickynotes/see-your-sticky-notes-on-other-devices-and-the-web) — Sincronização depende de configuração. Alerta reforçado antes da remoção.
- [Armazenamento reservado](https://learn.microsoft.com/en-us/powershell/module/dism/get-windowsreservedstoragestate?view=windowsserver2025-ps) — Captura do estado real; estado desconhecido interrompe a alteração.
- [AtlasOS — GitHub](https://github.com/Atlas-OS/Atlas) — Referência de projeto e organização. A presença de um tweak não comprova ganho nem justifica copiá-lo.
- [Win11Debloat — GitHub](https://github.com/Raphire/Win11Debloat) — Referência de seleção explícita. Debloat deve explicar alcance e perda de dados, não prometer FPS.
- [Win11Debloat: configurações](https://github.com/Raphire/Win11Debloat/wiki/Importing-%26-Exporting-Configuration) — Exportação de escolhas é ideia futura; não foi implementada nesta versão.
- [djdallmann — pesquisa de rede](https://github.com/djdallmann/GamingPCSetup/blob/master/CONTENT/RESEARCH/NETWORK/README.md) — Experimentos contextualizados, com hardware/Windows específicos; não sustentam promessa universal de ping.
- [PresentMon — GitHub](https://github.com/GameTechDev/PresentMon) — Referência para futura medição repetível de frametime; integração ainda não implementada.
- [Gamers Nexus: HAGS, artigo experimental](https://gamersnexus.net/guides/3599-windows-10-hardware-accelerated-gpu-scheduling-benchmarks) — Experimentos de 2020 com resultados dependentes do cenário; não extrapolados para GPUs e Windows atuais.
- [Gamers Nexus: vídeo HAGS](https://www.youtube.com/watch?v=wlrWDb1pKXg) — Localizado por busca/descrição indexada. Abertura direta falhou; não assisti ao vídeo nem obtive transcrição completa. Conclusão técnica apoiada no artigo do próprio autor.
- [Steven Walton / Hardware Unboxed: Windows e Alder Lake](https://www.techspot.com/review/2358-intel-alder-lake-windows-11-benchmark/) — Experimento de 2021: resultados condicionados a plataforma/carga. Não justifica desligar segurança no automático.
- [Hardware Unboxed: vídeo Alder Lake/VBS](https://www.youtube.com/watch?v=weispOrByZ8) — Localizado por busca/descrição indexada. Abertura direta falhou; artigo do pesquisador usado como fonte técnica, sem alegar análise integral do vídeo.

## Arquivos de auditoria

`Mudancas-catalogo-2.1.0.json` registra os valores anteriores e novos por campo de cada ajuste alterado, além das categorias e planos completos antes/depois. `ViegaPost-2.1.0.patch` registra todas as diferenças textuais dos arquivos existentes e arquivos novos. `manifesto-2.1.0.json` lista caminhos e hashes de origem/destino. O ZIP da versão anterior permite recuperar o código; ele não contém backups do estado do Windows nem os logs pessoais.
