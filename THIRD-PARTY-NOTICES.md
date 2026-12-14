# Avisos de terceiros

A licença MIT em [`LICENSE`](LICENSE) vale para o código e a documentação do ViegaPost. Os itens abaixo vêm de outras pessoas e continuam sob as condições dos seus autores.

## Fontes (SIL Open Font License 1.1)

| Fonte | Arquivos | Licença |
|---|---|---|
| Sora, © The Sora Project Authors | `assets/fonts/Sora-*.ttf` | [`assets/fonts/OFL-Sora.txt`](assets/fonts/OFL-Sora.txt) |
| JetBrains Mono, © The JetBrains Mono Project Authors | `assets/fonts/JetBrainsMono-*.ttf` | [`assets/fonts/OFL-JetBrainsMono.txt`](assets/fonts/OFL-JetBrainsMono.txt) |

## ResetExplode (MIT)

Partes de `Diagnostico/` (contador de erros de hardware, saúde dos discos e teste de rede) foram adaptadas de C# para PowerShell a partir do [ResetExplode](https://github.com/GustavoReset/ResetExplode).

```
MIT License

Copyright (c) 2026 Gustavo (GustavoReset)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## PresentMon (Intel, MIT)

A ferramenta "Medir FPS" baixa o [PresentMon](https://github.com/GameTechDev/PresentMon) 2.6.1 do GitHub oficial da Intel na primeira vez que é usada e confere o SHA-256 e a assinatura digital antes de rodar. O executável não vem junto com o ViegaPost.

## Planos de energia de terceiros (`assets/planos/*.pow`)

Os planos abaixo foram exportados das ferramentas e sistemas citados. **Não são cobertos pela licença MIT do ViegaPost**: pertencem aos respectivos autores, e o ViegaPost só os disponibiliza para importação, com o nome e a origem de cada um. Se você é autor de um deles e não quer que ele seja distribuído aqui, abra uma *issue* e ele sai na versão seguinte.

| Arquivo | Origem |
|---|---|
| `atlas.pow` | AtlasOS |
| `revios.pow` | ReviOS (Revision) |
| `bitsum-highest-performance.pow` | Bitsum (Process Lasso) |
| `razer-cortex.pow` | Razer Cortex |
| `hone.pow` | Hone |
| `ggos.pow` | ggOS |
| `apb-os.pow` | APB-OS |
| `forgedos.pow` | ForgedOS |
| `rekos.pow` | Rek OS |
| `eagleos.pow` | EagleOS |
| `kernelos.pow` | KernelOS |
| `adamx.pow`, `adamx-utility.pow` | Adamx |
| `khorvie.pow` | Khorvie |
| `exm.pow` | Exm |
| `xilly.pow` | Xilly |
| `coreveeair.pow` | CoreVeeAir |
| `azurite.pow` | Azurite |
| `echox.pow` | EchoX Optimizer |
| `tjxtech.pow` | TJxTech |
| `tom-intel-1.pow`, `tom-intel-2.pow` | Tom |
| `gaming-test.pow` | origem desconhecida |

## Referências sem código copiado

Os ajustes marcados como "Atlas" no catálogo reaplicam valores de registro e de serviços documentados pelo [AtlasOS](https://github.com/Atlas-OS/Atlas); o código que os aplica foi escrito para o ViegaPost. O mesmo vale para as outras referências citadas no README.
