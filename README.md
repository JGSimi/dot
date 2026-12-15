<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

# Dot

Terminal nativo de macOS para trabalhar com [Claude Code](https://claude.com/claude-code) e [Codex CLI](https://developers.openai.com/codex/cli/).

**[Baixar o Dot](https://github.com/JGSimi/dot/releases/latest/download/Dot.dmg)** · grátis · macOS 14 ou mais novo · Apple Silicon e Intel

## O que ele faz

- **Dots e sessões.** Cada pasta de projeto é um dot na lateral. Abra Claude em laranja (`⌘T`) ou Codex em azul (`⇧⌘T`).
  O Dot lembra a ferramenta de cada sessão ao reabrir. `⌘1…9` troca de sessão, `⌃1…9` troca de dot.
- **Arquivos à mão.** Explorador próprio (`⌘B`), arrastar arquivo para o terminal escreve `@caminho` no prompt,
  clique duplo abre a pré-visualização ao lado.
- **Modo workflow** (`⌘E`). Canvas infinito com todas as sessões. Conecte duas sessões arrastando um ponto azul
  ou clicando no botão de corrente e depois no cartão de destino.
- **Localhost** (`⌘L`). Lista os servidores rodando na máquina e mostra o projeto ao lado do terminal,
  sem sair do app. No modo workflow, a página também abre como cartão no canvas.
- **Brain** (`⌘J`). Memória compartilhada por todas as sessões: notas em Markdown em `~/.dot/brain`,
  vistas como uma teia e editáveis no próprio app.

## Conectar Claude e Codex

Clique em **Nova sessão** no canvas ou em **+** na barra de sessões e escolha a ferramenta.
Depois de ligar os cartões, peça a uma sessão que envie uma pergunta à outra. A linha acende na cor de quem enviou.
O Dot aguarda o prompt ficar livre para entregar mensagens e compartilha a tela de texto entre sessões conectadas.
Clique na linha e escolha **Desconectar** para encerrar a ligação e descartar os envios pendentes.

Duas sessões Claude usam o envio nativo. Ligações com Codex usam a ferramenta MCP local `dot_send`,
configurada só nos processos iniciados pelo Dot. Os clientes podem pedir autorização para usá-la.

## Navegar no canvas

- No trackpad, deslize dois dedos para mover o canvas e faça a pinça para dar zoom. No Magic Mouse, deslize um dedo.
  O zoom inteligente alterna entre o cartão sob o ponteiro e a visão geral.
- Com o mouse, role para mover na vertical, segure `⇧` para mover na horizontal ou `⌘` para dar zoom no ponteiro.
  Arraste o fundo ou use o botão do meio para mover o canvas.
- A rolagem dentro do cartão em foco controla o terminal ou a página. Para mover o canvas sem sair do cartão,
  segure `⌥` enquanto rola ou arrasta.
- Em trackpads compatíveis, um toque sinaliza a passagem por 100% de zoom e o alinhamento dos cartões.
  Para desligar, desmarque **Visualizar → Resposta tátil no canvas**.

## Para usar

1. Instale o [Claude Code](https://docs.claude.com/en/docs/claude-code/setup) e, para abrir sessões do Codex, o [Codex CLI](https://developers.openai.com/codex/cli/). Confira os comandos `claude` e `codex` no Terminal.
2. Baixe o Dot, arraste para Aplicativos e abra.
3. Escolha a pasta do projeto. Pronto.

## Compilar

Precisa do Xcode 16 ou mais novo (só as ferramentas de linha de comando).

```sh
scripts/run.sh            # compila, monta build/Dot.app e abre
scripts/release.sh 0.1.0  # build universal, assinatura Developer ID, notarização e dist/Dot.dmg
```

## Licença

MIT. Veja [LICENSE](LICENSE).
