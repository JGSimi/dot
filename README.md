<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

# Dot

Terminal nativo de macOS para trabalhar com [Claude Code](https://claude.com/claude-code) e [Codex CLI](https://developers.openai.com/codex/cli/).

**[Baixar o Dot](https://github.com/JGSimi/dot/releases/latest/download/Dot.dmg)** · grátis · macOS 14 ou mais novo · Apple Silicon e Intel

## O que ele faz

- **Dots e sessões.** Cada pasta de projeto é um dot na lateral. Abra Claude em laranja (`⌘T`) ou Codex em azul (`⇧⌘T`).
  A cor acompanha a ferramenta que está rodando, mesmo quando você troca pelo shell.
  `⌘1…9` troca de sessão, `⌃1…9` troca de dot.
- **Buscar sessões e ações** (`⌘K`). Digite parte da tarefa, do projeto, da ferramenta ou do estado.
  Use as setas e Return para abrir um resultado. Esc devolve o foco à vista anterior.
  `⇧⌘K` leva ao próximo pedido de atenção ou, se não houver nenhum, a uma sessão pronta.
- **Arquivos à mão.** Explorador próprio (`⌘B`), arrastar arquivo para o terminal escreve `@caminho` no prompt,
  clique duplo abre o arquivo num cartão do canvas, para ler e editar. Salva sozinho e avisa se uma sessão mudou o mesmo arquivo.
- **Modo workflow** (`⌘E`). Canvas infinito com todas as sessões. Conecte duas sessões arrastando um ponto azul
  ou clicando no botão de corrente e depois no cartão de destino. Use **Organizar** para distribuir
  os projetos em linhas conforme a janela, mantendo juntas as sessões de cada dot.
- **Navegador** (`⌘L`). Digite um site, uma URL ou só a porta do servidor local. O globo do painel
  volta à lista de servidores. No canvas, use **Abrir página** para criar um cartão.
- **Prévias das sessões**. Peça ao Claude ou ao Codex para mostrar um artefato no Dot. A ferramenta
  `dot_preview` recebe `url` com uma página HTTP(S) ou um caminho do projeto, como `demo.html`.
  Abre HTML independente, SVG, imagens e PDF. Para páginas com arquivos auxiliares, use um servidor local.
  No Global, guarde os artefatos em `~/.dot/artifacts` e passe o caminho absoluto.
- **Brain** (`⌘J`). Memória compartilhada por todas as sessões: notas em Markdown em `~/.dot/brain`,
  vistas como uma galáxia em 3D e editáveis no próprio app. As quatro estrelas iniciais são um ponto de partida.
  Claude e Codex podem criar novas estrelas por assunto, acrescentar memórias e ligar projetos com
  `[[estrela/nota]]`. Por exemplo, peça “Guarde uma técnica de animação na estrela movimento e ligue ao Dot”.
  A pasta `movimento` aparece como uma estrela e cada arquivo Markdown dentro dela vira um planeta.
  No canvas, clique em **Ver Brain** (ou no menu **…** em janelas estreitas) para acompanhar as mudanças
  ao lado das sessões. O cabeçalho mostra as notas novas e atualizadas. Clique no cartão para interagir,
  numa estrela para aproximar ou num planeta para abrir a nota. Fechar o cartão mantém as memórias.
- **Lousa** (`⌘D`). Um quadro infinito para rabiscar: caneta, marca-texto, borracha e seleção. Formas geométricas com
  texto dentro, ligadas por fios que acompanham quando você as move, e texto solto. Segurar parado no fim do traço endireita
  linhas, retângulos e elipses. Salva sozinha e exporta PNG.
  - Em **Modelos**, insira um fluxo, uma decisão ou um mapa mental. Dê dois cliques para editar o texto. Clique no
    **+** azul para criar outra forma conectada ou arraste até uma forma existente para ligá-las.
  - Com **Selecionar** (`V`), use **Forma** para trocar o contorno. Selecione várias peças com ⇧ + clique ou
    desenhe um laço para **Organizar**. As guias amarelas alinham durante o arrasto. Segure ⌃ para mover livremente.
  - As setas movem a seleção em 1 ponto ou 10 com ⇧. `D` duplica com as conexões internas, `Z` enquadra a seleção
    e `0` mostra tudo. `⌘V` também cola texto editável.

## Retomar conversas

Ao abrir de novo, o Dot restaura os cartões e pede a cada ferramenta que retome a conversa pelo identificador
salvo. Isso permite trabalhar com várias conversas na mesma pasta. Para preservar a associação entre o cartão
e o histórico, o Dot inicia o Codex com `--no-daemon`.

Para recuperar uma conversa de versões anteriores, selecione o projeto e abra **Arquivo → Retomar conversa**.
Escolha Claude ou Codex e selecione a conversa no histórico da ferramenta. Se você trocar de cliente pelo
shell e o Dot não conseguir identificar a conversa, esse seletor aparece ao reabrir o cartão.

## Conectar Claude e Codex

Clique em **Nova sessão** no canvas ou em **+** na barra de sessões e escolha a ferramenta.
Depois de ligar os cartões, peça a uma sessão que envie uma pergunta à outra. A linha acende na cor de quem enviou.
O Dot aguarda o prompt ficar livre para entregar mensagens e compartilha a tela de texto entre sessões conectadas.
A linha mostra qual sessão ainda precisa receber o aviso. A outra pode recebê-lo assim que estiver livre.
Clique na linha e escolha **Desconectar** para encerrar a ligação e descartar os envios pendentes.

Duas sessões Claude usam o envio nativo. Ligações com Codex usam a ferramenta MCP local `dot_send`,
configurada só nos processos iniciados pelo Dot. Se você trocar de cliente pelo shell, conecte os cartões de novo.
O cliente aberto pelo shell recebe um comando local para enviar mensagens pela mesma conexão.
Os clientes podem pedir autorização para fazer o envio.

## Navegar no canvas

- **Organizar** distribui as sessões de cada projeto em colunas de acordo com o espaço disponível.
  O Dot conserva os cartões já posicionados quando você adiciona outra sessão.
- **Ver tudo** enquadra os cartões mantendo suas posições e tamanhos. Ao expandir uma sessão e voltar
  com `⌘E`, o canvas recupera o enquadramento anterior se você continuou na mesma sessão.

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
