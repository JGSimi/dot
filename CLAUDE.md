# Dot

Terminal nativo de macOS para usar o Claude Code e o Codex, pensado para trabalho agêntico de código.

## Stack

- Swift 5 (modo de linguagem), AppKit, Swift Package Manager. Sem Xcode project.
- Emulador: [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (`LocalProcessTerminalView`, PTY real).
  Antes de usar uma API dele, confira o código em `.build/checkouts/SwiftTerm/Sources/SwiftTerm/Mac`.
- `keyDown` do SwiftTerm não é `open`: ajustes de teclado vão em `KeyRemapper` (monitor local de eventos).

## Comandos

- `scripts/run.sh [pasta]`: compila em release, monta `build/Dot.app`, fecha **todas** as janelas do Dot e abre de novo.
  Rodado de dentro do Dot (`TERM_PROGRAM=Dot`), só compila: relance de fora.
- `scripts/build-app.sh [debug|release]`: só compila e monta o `.app` (assinatura ad-hoc).
- `scripts/release.sh [versão]`: build universal, assinatura Developer ID com runtime reforçado, notarização
  e selo do app (zip), depois `dist/Dot.dmg` assinado, notarizado e selado, e `docs/appcast.xml` (atualização
  automática). Falha se a Apple recusar ou se a chave EdDSA do Keychain não for o par de `SUPublicEDKey`.
  `DOT_SKIP_NOTARIZE=1` só assina, sem appcast (para testar o build com runtime reforçado sem esperar a Apple).
  `DOT_NOTES="..."` vira o texto da versão no appcast, em texto simples: o aviso do app mostraria as tags de HTML.
- `cat Sources/Dot/DotSky.swift scripts/make-icon.swift | swift -`: gera `Resources/AppIcon.icns`, `docs/icon.png` e
  `docs/favicon.png`. O ícone é o Saturno de pontos do fundo do app, em laranja; até 64 px, a silhueta cheia.
- `scripts/check-ui.sh`: regras fixas de interface (raio fora de `Radius`, texto com contraste abaixo de 4,5:1,
  caixa alta, nome provisório "Sessão N"). Rodar antes de commitar; falha se alguma voltar.
- Interface: raios só de `Radius` (concêntricos: dentro de outra forma, raio de fora menos a folga); texto
  secundário `Theme.textSecondary`, ícones `Theme.icon`/`Theme.iconMuted`. Botão é verbo + objeto.
- Site de download: `docs/index.html` (GitHub Pages, branch `main`, pasta `/docs`); o botão aponta para
  `releases/latest/download/Dot.dmg`, então todo release precisa ter o asset com esse nome.
  O visual é o do app: `docs/sky.js` é o céu de `DotSky.swift` e o meteoro de `MeteorTrail.swift` portados, e
  `docs/site.js` desenha o topo, o nome e as cenas dos recursos em pontos. Mudou o céu no app, mude no site:
  `scripts/check-sky.sh` falha se os dois divergirem.

## Lançar uma versão

Repositório público `JGSimi/dot` (MIT); site em https://jgsimi.github.io/dot/. Publicar release sai para fora:
só com o ok do João.

1. Subir `CFBundleShortVersionString` em `Resources/Info.plist` (o número do build sai de `git rev-list --count`,
   e é ele que o Sparkle compara: cada versão precisa de pelo menos um commit novo).
2. `scripts/check-ui.sh` e conferir o app (`scripts/run.sh` fora do Dot) antes de empacotar.
3. Commit e push da versão.
4. `DOT_NOTES="<o que mudou>" scripts/release.sh <versão>`: leva alguns minutos (duas notarizações). Termina com
   "app e DMG notarizados e com selo; docs/appcast.xml pronto". Não rode de novo depois de um commit: o build
   do appcast tem de ser o mesmo do app.
5. `git tag v<versão> && git push origin v<versão>`.
6. `gh release create v<versão> dist/Dot.dmg --title "Dot <versão>" --notes "<o que mudou>"`. O asset tem de se
   chamar `Dot.dmg`: o site baixa `releases/latest/download/Dot.dmg` e o appcast aponta para
   `releases/download/v<versão>/Dot.dmg`.
7. Conferir: `curl -sIL -o /dev/null -w "%{http_code}" https://github.com/JGSimi/dot/releases/download/v<versão>/Dot.dmg`
   dá 200.
8. Só então commit e push de `docs/appcast.xml` (Pages publica em https://jgsimi.github.io/dot/appcast.xml). É
   esse push que entrega a versão: os apps instalados checam a cada hora, baixam sozinhos e instalam quando
   o usuário fecha o Dot. Push do appcast antes do release = download quebrado para todo mundo.

Credenciais: o certificado "Developer ID Application: Joao Simi (PDA9JTMKC5)" fica no Keychain; a notarização usa
o perfil `dot-notary` do notarytool, também no Keychain (senha de app da conta Apple). Se o perfil sumir ou a senha
for revogada, o João roda numa janela do terminal fora do Claude Code (com `!` a senha não chega):
`xcrun notarytool store-credentials dot-notary --apple-id <e-mail da conta Apple> --team-id PDA9JTMKC5`,
com uma senha de app nova de account.apple.com › Iniciar sessão e segurança › Senhas de app. Nunca pedir a senha
no chat.

Aviso de versão nova: o app checa ao abrir e de hora em hora, baixa sozinho e mostra na lateral, acima do globo, um botão
laranja com a seta descendo (`UpdateButton`), só enquanto há versão pronta. Clicar pergunta e reabre na versão nova
(a folha diz quantas sessões estão trabalhando); sem clicar, ela entra quando o usuário fecha o Dot.

Atualização automática (Sparkle 2, `Updater.swift`): a chave privada EdDSA fica só no Keychain de quem lança
(nunca no repositório); a pública está em `SUPublicEDKey` no `Resources/Info.plist`. Criada uma vez pelo João com
`.build/artifacts/sparkle/Sparkle/bin/generate_keys` (mostra a pública); backup com `generate_keys -x <arquivo>`
guardado fora do Mac. Perder a chave = os apps instalados param de aceitar atualizações. `SUFeedURL` só entra no
app de distribuição (`release.sh`): o build de desenvolvimento nunca se troca pelo release. O app nunca se relança
sozinho: a versão nova entra quando o usuário fecha o Dot (menu Dot › "Buscar atualizações…" força a checagem).
- Sempre abrir com `open build/Dot.app`, nunca o binário direto de dentro de uma sessão Claude Code:
  o app herdaria o ambiente da sessão e morreria com o shell.

## Como funciona

- **Dot** = uma pasta (projeto). Cada dot tem uma ou mais **sessões** (um terminal com o claude cada).
  Abrir uma pasta que já é dot só leva até ele. Use sempre "dot" e "sessão" na interface.
- **Sessão sem projeto**: roda na pasta pessoal, no dot "Global" (ícone de casa). `Dot.isGlobal` é o único lugar que
  decide isso: o Global não ganha nota no brain, não vira "último projeto" e não é dono dos servidores dos projetos.
- **Criar projeto** (`ProjectCreator`, `⇧⌘N`): nome e lugar no painel do sistema; cria a pasta e abre uma sessão.
  Nunca mexe numa pasta que já existe.
- **Fixar** (alfinete no cabeçalho do cartão e da área do dot, clique direito ou menu Arquivo): fechar uma sessão fixa,
  ou a última de um dot fixo, encerra o processo mas a guarda (`Session.asleep`, `SleepView`): mesmo lugar, nome e
  conversa, com "Retomar conversa" (Return) e "Começar conversa nova". Vale para `⌘W`, `×`, fechar o dot e o shell que
  saiu sozinho. Reabrir troca a `Session` por outra no mesmo lugar (`replace`). Para tirar de vez: desafixar e fechar.
  Um dot nunca fica sem sessões: o fixo guarda a última. Dots fixos ficam em `pinnedDots`; o resto, em `SessionLocation`
  (campo novo ali tem de ser opcional, senão a lista salva por versões anteriores não abre e tudo se perde).
- **Um fundo de pontos por tela** (`DotScene` é a conta, `DotSkyView.Style` diz cena, força e quadros por segundo): tela vazia e
  canvas = céu com Saturno; localhost = radar; arquivos = dunas; busca = salto no espaço; sessão guardada = lua
  (parada); arquivo sem visualização = meteoros. Sempre cinza e fraco atrás de texto (`quiet` apaga em volta dele). Tela nova =
  um caso novo em `DotScene`, não em `DotSky`, que tem de dar os mesmos pontos do site. Texto e código não levam fundo.
  O brain não usa fundo: a tela inteira é a galáxia em 3D (`BrainGalaxy`).
- **Céu de pontos** (`DotSky` é a conta, `DotSkyView` desenha): fundo animado da tela vazia e, bem mais fraco e a 2 quadros
  por segundo, do canvas (entre a grade e os cartões, parado em relação à janela). O Saturno é a marca do Dot e o único
  com cor. Sem mascote: o João vetou a bolinha com olhos. Para fora da vista e com "Reduzir movimento". O mouse risca um
  meteoro (`MeteorTrail`): acende os pontos da própria grade por onde passa, na cor das estrelas, e some em 0,6 s; só
  aparece com movimento, passa por trás do Saturno e não entra no texto nem nos cartões. O João vetou pontos flutuando em
  volta do cursor.
- Janela sem barra de título; tudo fica na lateral fina (46px, `SidebarView`): semáforos verticais desenhados
  à mão (os nativos ficam escondidos), um ícone por dot, `+` (abrir ou criar projeto, sessão sem projeto) e, no rodapé, os anéis de uso do plano,
  localhost, brain, lousa e arquivos.
- **Uso do plano** (`Usage.swift`, `UsageView.swift`): um anel de 20 pontos por ferramenta encontrada na máquina (Claude Code,
  Codex), acima do globo. Os pontos acesos e o número são a janela de limite mais perto do fim (5 h ou semana); passar o mouse
  diz qual é e quando renova; clicar abre o painel com todas as janelas. Sem credencial e sem rede.
  Claude Code: toda sessão nasce com `--settings ~/.dot/claude/settings.json` (refeito a cada abertura por
  `ClaudeStatusLine.prepare()`), que põe a linha de status em `~/.dot/claude/statusline.sh`. O script guarda o
  `rate_limits` que o Claude Code entrega (planos Pro/Max, depois da primeira resposta) em
  `~/Library/Caches/Dot/uso/claude.json` e repassa a entrada à linha de status do usuário (`statusLine` de
  `~/.claude/settings.json`; a de projeto fica encoberta). Codex: lê `rate_limits` do `.jsonl` mais recente em
  `$CODEX_HOME/sessions`. Relê a cada 30 s. Outra ferramenta = um `UsageProvider` novo na lista do `UsageMonitor`.
- Explorador de arquivos próprio (`FileExplorerView` + `FileTree`): escondido por padrão, abre pelo botão de
  pasta ou `⌘B`, desliza entre a lateral e o terminal e mostra a pasta do dot atual. Atualiza sozinho via
  FSEvents quando arquivos mudam; ignora `.git`, `node_modules`, `.build` etc. Duplo clique abre o arquivo
  (ou abre/fecha a pasta); clique direito: "Mencionar no Claude" (manda `@caminho` ao
  prompt), abrir arquivo, abrir no app padrão, Finder, copiar caminho.
- `CLAUDE.md`, `CLAUDE.local.md` e a pasta `.claude` têm a faísca terracota; `AGENTS.md` tem ícone de agentes
  violeta (`FileIcons.swift`).
- Arrastar arquivo (do explorador ou do Finder) para o terminal escreve a menção no prompt (`DotTerminalView`):
  `@caminho/relativo` dentro do dot, caminho completo fora dele.
- **Arquivos** (`FileContentView`, pedido do João em 18/12/2026): no canvas, cada arquivo aberto é um cartão (`FileCard`) ao
  lado da área do projeto dele, na altura da janela; com a sessão expandida, abre no painel à direita (`PreviewView`, um por
  dot, borda arrastável) e vira cartão ao voltar ao canvas. Os cartões vivem enquanto o app roda, como as páginas
  (`CanvasItem.open`), e fecham com o dot. `⌘W` fecha o arquivo ou a página em foco, não a sessão; Esc solta o teclado
  (no painel, fecha).
  - Markdown aparece pronto no mesmo texto em que se edita (`MarkdownStyle`): `#`, `**`, crases e o endereço dos links somem
    (glifo nulo no `NSLayoutManager`, o texto não muda) menos na linha do cursor; coluna de até 760 pt. Link abre o
    site ou, se for caminho de arquivo, outro cartão. Código: monoespaçado, números de linha, rola de lado.
  - HTML e SVG abrem prontos, com um botão para editar o código. Imagem, PDF e vídeo têm visualização própria: a do Quick Look sai do
    lugar com o zoom do canvas. Documentos seguem no Quick Look; o resto mostra "Não dá para visualizar" com "Abrir com…".
  - Salva sozinho 0,6 s depois da última tecla (`⌘S` salva já, `⌘Z` desfaz, `⌘F` busca). As sessões mexem nos mesmos arquivos, então
    `TextFile` só grava se o disco ainda for o que foi lido; se mudou, foi apagado ou deu erro, nada é gravado e uma
    faixa pergunta qual versão fica (`⌘W` não fecha e `⌘Q` avisa). Sem edição pendente, a mudança de fora aparece sozinha.
    Só leitura: acima de 2 MB, fora de UTF-8 ou sem permissão. Atalho (symlink) grava no arquivo de verdade.
- Interface limpa: nenhum texto fixo na lateral. O nome aparece numa etiqueta ao passar o mouse; segurando ⌘ ou ⌃
  aparecem as etiquetas de todos os dots com o atalho.
- **Ícones em pontos** (`DotMatrix.swift`): a lateral fala a língua do céu. `DotPattern` é o desenho (`o` aceso, `.` vazio):
  letras 5 × 7 e botões 9 × 9; `DotMatrixLayer` pinta. Ícone novo na lateral = um desenho novo ali, não um SF Symbol.
  Passar o mouse faz uma onda curta pelos pontos (não com "Reduzir movimento"). Cor só no projeto, no uso e na atenção.
  Nas outras telas, `DotPattern.symbols` troca o SF Symbol pelo desenho de mesmo nome (`NSImage.dots`); `symbol:` novo sem
  desenho ali faz o teste falhar. Os botões dos cartões do canvas seguem em SF Symbols (`HeaderButton(dotted: false)`).
- Ícone do dot: com 1 sessão, a inicial em pontos na cor do projeto (casa no Global); com várias, grade de blocos de pontos
  que se arruma sozinha (2 lado a lado,
  3 = 2 + 1 larga, 4 = 2×2, depois 3 colunas), sessão atual acesa, célula laranja = sessão pedindo atenção.
  Clicar numa célula vai direto para a sessão. Clique direito: nova sessão, Finder, copiar caminho, fechar.
- Barra de sessões (`SessionBarView`) no topo do terminal, na faixa da barra de título escondida: nome do dot,
  uma pílula por sessão (atalho, nome da tarefa vindo do título do terminal, `×`), e `+`. A pílula atual fica
  acesa e sempre mostra o `×`; as outras mostram ao passar o mouse. Botão do meio também fecha.
- Troca de dot/sessão por atalho ou pela lateral mostra um aviso rápido no centro (`SwitchHUD`) e o terminal
  entra com esmaecimento curto. Atalho para sessão/dot inexistente toca o som de erro.
- Atalhos (modelo de abas do navegador / espaços do Arc): `⌘T` nova sessão, `⌘W` fecha a sessão,
  `⌘1…9` vai para a sessão, `⇧⌘[ / ⇧⌘]` sessão anterior/próxima; `⌥⌘T` sessão sem projeto (`⌥⇧⌘T` com Codex); `⌘N` (ou `⌘O`) abrir projeto, `⇧⌘N` criar projeto, `⌃1…9` vai para o
  dot, `⇧⌘W` fecha o dot; `⌘B` arquivos, `⌘L` navegador, `⌘J` brain, `⌘D` lousa, `⌥⌘W` fecha o arquivo. Segurar `⌘` ou `⌃` mostra os nomes e
  atalhos dos dots. ⌘1…9 e ⌃1…9 são tratados por código de tecla no monitor da janela.
- **Modo workflow** (`WorkflowView.swift`), a vista padrão: o app abre no canvas. O botão de expandir no cabeçalho
  do cartão (ou `⌘E`) deixa a sessão na janela toda, com a barra de sessões; o botão do canto direito da barra
  (ou `⌘E`) volta ao canvas. Inspirado no Freeform: troca a área do terminal por um canvas infinito com grade de pontos de 24 pt (`CanvasStyle`). Gestos (monitor local de eventos):
  dois dedos movem o canvas; com uma sessão em foco, rolam a sessão enquanto o mouse está dentro do cartão (cabeçalho e borda
  também) e o canvas fora dele (`routeScroll`; o gesto fica com quem o começou). Sessão guardada não tem o que rolar. Pinça e ⌘+rolagem dão zoom no cursor, toque
  duplo de dois dedos aproxima a sessão ou enquadra tudo, arrastar o fundo move, clique duplo no fundo enquadra.
  Cada dot é uma área com nome, contagem e "Nova sessão"; cada sessão é um cartão com o terminal funcionando.
  Arrastar o cabeçalho move na grade, com guias amarelas de alinhamento; a alça no canto redimensiona na grade;
  clique duplo no cabeçalho aproxima. "Organizar" distribui grupos inteiros em linhas conforme a janela e os cartões abertos; "Ver tudo" enquadra; zoom − % + embaixo.
  Os terminais são os mesmos objetos: entram nos cartões ao abrir o modo e voltam ao sair. No cartão, a camada do
  terminal desenha na escala da tela × zoom (`DotTerminalView.canvasZoom`, até 1,5×), aplicada 0,12 s depois que o
  zoom para: texto nítido ao afastar (sem isso a GPU encolhe o bitmap de tamanho cheio e embaça) e desenho mais leve.
- **Conexões** (`SessionLinks.swift`, `ConversationView.swift`): passando o mouse num cartão aparecem 4 pontos azuis
  (um por lado); arrastar um até outra sessão conecta. Também dá pelo botão de corrente do cabeçalho (clica e depois
  clica na outra sessão; Esc cancela) ou por "Conectar sessões" no alto da área do dot, que liga todas entre si.
  A linha se prende ao lado mais próximo de cada cartão e mostra "Conectadas" ou "N mensagens" (tracejada e
  "Aguardando…" enquanto há mensagem na fila). Clicar abre a conversa (quem mandou, hora, texto e como chegou:
  no prompt, durante o trabalho, na fila, não entregue) com "Desconectar sessões"; clique direito dá o menu.
  - **Um canal só, pelo Dot.** Toda sessão nasce com o servidor MCP `dot` (o próprio executável com `--dot-mcp
    <porta> --brain-root <pasta>`), com as três ferramentas da Brain descritas abaixo e mais quatro: `dot_send` (manda), `dot_peers` (conexões, estado, tarefa e fila de cada uma) e
    `dot_screen` (a tela e o histórico recente de uma conectada, sob pedido) e `dot_preview` (abre uma página ou artefato para o usuário, sem exigir conexão). Claude com Claude também usa `dot_send`,
    não `SendMessage`: assim o Dot confere a ligação a cada envio (o remetente vem da porta, nunca do texto),
    desconectar corta de verdade e tudo fica no histórico. O hook `guard` (`PreToolUse` de `SendMessage`) recusa
    `SendMessage` para um nome de `<estado>/sessoes.lista` (as sessões desta instância), apontando o `dot_send`;
    para subagentes da própria sessão ele passa. Erros dizem o motivo (não conectada, com a lista das
    conectadas; fila cheia; texto longo; sessão sem cliente) e o envio diz onde a mensagem está ("Entregue" ou
    "Na fila de X, que está trabalhando…"). As ferramentas vêm pré-aprovadas: `permissions.allow` no settings das
    sessões e `default_tools_approval_mode="approve"` no Codex (conectar já é o consentimento). Cliente aberto à mão
    no shell usa os comandos `--dot-send`, `--dot-peers` e `--dot-screen` com a mesma porta.
  - **Entrega sem travar e sem gastar turno.** Cada aviso tem um tipo (`Session.Notice.Kind`): `prompt` (pedido do
    Dot em nome do usuário, só digitado), `message` (de outra sessão) e `context` (conectou, desconectou,
    restaurou). Prompt livre: tudo o que está na fila entra digitado num turno só. Claude trabalhando: a fila vai
    para `<estado>/<id>.inbox` e o hook `inbox` do `estado.sh` (em `PostToolUse`, `PostToolUseFailure` e
    `UserPromptSubmit`) a devolve como `additionalContext`, no passo seguinte, sem esperar o turno acabar. Passo de
    subagente (o JSON do hook traz `agent_id`) não leva a caixa: ela é da sessão. Só um lado
    toma o arquivo (`mv`): o hook, que deixa `<id>.taken-<pid>` com os ids para o Dot marcar como entregue, ou o
    Dot, que toma de volta antes de digitar. Com os hooks, aviso de contexto nunca é digitado sozinho: vai no próximo
    passo ou junto da próxima mensagem. Codex e cliente aberto à mão não têm os hooks do Dot: lá o aviso vai
    digitado quando o prompt fica livre. Limite de 9.000 caracteres por entrega (o Claude Code corta acima de
    10.000); o resto vai no passo seguinte.
  - Conexões e conversas ficam em `~/Library/Application Support/Dot/conexoes.json` (0600, 200 mensagens por
    ligação) e voltam ao abrir, com um aviso de contexto. Mensagem que estava na fila ao fechar vira "não entregue".
    Instância de teste (`--dir`) não lê nem grava esse arquivo (só com `--links-file`).
  - Cliente que fechou (só o shell na frente) recusa mensagens novas com o motivo; se outro cliente abrir no lugar,
    a sessão é desconectada e a fila descartada. Quando uma sessão manda mensagem, a ligação acende na cor da
    ferramenta por 1,4 s.
- **Estado das sessões** (`SessionStatus.swift`): no cabeçalho de cada cartão do canvas, depois do nome. Trabalhando =
  ponto na cor do projeto respirando + "Trabalhando"; pronta = cabeçalho com fundo suave na cor do projeto + ponto
  aceso + "Pronta"; pediu permissão, fez pergunta ou falhou = o mesmo em vermelho + "Precisa de você"; parada = nada
  (sem borda nem faixa no cartão: o João vetou). Vem dos hooks do Claude Code, não do
  texto do terminal: `SessionStatus.hooks()` entra no mesmo `~/.dot/claude/settings.json` da linha de status
  (somam-se aos hooks do usuário) e chama `~/.dot/claude/estado.sh <estado>`, que grava o estado no arquivo de
  `DOT_STATUS_FILE` (variável de cada sessão, id novo por sessão) em `~/Library/Caches/Dot/estado/<pid>/`. O Dot vigia
  a pasta com kqueue (a mudança chega em poucos ms). Mapa: UserPromptSubmit e PostToolUse = trabalhando; Stop = pronta;
  PermissionRequest (na hora do diálogo; no modo auto só quando o usuário precisa decidir) e Notification de
  permissão = vermelho; StopFailure = vermelho; SessionStart/SessionEnd = parada; PostToolUse de SendMessage acende a
  ligação; `inbox` entrega a caixa de entrada das conexões. Nenhum hook avisa Esc: o Dot trata a tecla (monitor do `KeyRemapper`): Esc em trabalhando ou vermelho =
  parada; Enter no vermelho = trabalhando. "Pronta" vira "parada" quando o usuário foca a sessão ou aperta uma tecla
  nela. Sessão fechada apaga o arquivo; pastas de instâncias que já fecharam são apagadas ao abrir.
- **Pedidos de permissão** (`PendingBar.swift`, `PermissionPolicy.swift`, pedido do João em 21/12/2026): o hook
  `PermissionRequest` chama `estado.sh permission`, que grava o pedido (JSON do hook) em `<id>.req` ao lado do estado. Uma
  barra no alto, no centro (canvas: na linha das ações; expandida: abaixo da barra de sessões; brain), mostra o próximo
  pedido ("proj-1  Comando: npm test") com "Aceitar" (`⌥⌘↩`), "Ver" (`⇧⌘K`) e "Aceitar sozinho" (`⌥⌘A`); o cartão em
  "Precisa de você" ganha "Aceitar" no cabeçalho. Substitui o antigo botão do canto do canvas, que só levava à sessão.
  Aceitar manda "1" ao terminal, só se o diálogo ("Do you want…", "1. Yes") com o comando pedido estiver na tela; senão
  leva até a sessão. Pergunta (`AskUserQuestion`) e plano (`ExitPlanMode`) não têm "Aceitar".
  - **Aceitar sozinho**: começa desligado a cada abertura. Ligado, o Dot grava `aceitar.auto` na pasta `<pid>` dele; o hook
    então chama o próprio executável (`Dot --dot-permission <pasta do projeto>`, com `DOT_BIN` e `DOT_PROJECT` no ambiente
    da sessão) antes do diálogo. `PermissionPolicy` aceita (saída `decision.behavior = allow`) ou não diz nada, e o diálogo
    aparece. Nunca recusa. Pergunta: apagar, git que descarta ou envia, publicar e implantar, nuvem e GitHub fora de
    leitura, banco, `sudo`, `kill`, sistema, código escrito na hora (`python -c`, `node -e`, heredoc), dados para fora,
    segredos, arquivo fora do projeto (ou em `.claude/settings*`, `.mcp.json`, `.github/workflows`), MCP de fora que não
    seja leitura, ferramenta desconhecida e o modo plano. No modo auto do Claude Code, decide também o que o classificador
    dele deixou para o usuário, com as mesmas regras (pedido do João). Só Claude: o Codex não tem esses hooks.
    Aceito sozinho deixa `<id>.auto-<pid>` para a barra mostrar "Último aceito". O aviso do terminal (OSC 7501) chega
    antes do hook: com o modo ligado, o "precisa de você" dele espera 1,2 s e só vale se nada mudou nesse meio.
- **Navegador** (`LocalhostView.swift`, `⌘L` ou botão do globo acima do brain): painel à direita (no lugar da
  pré-visualização) que lista os servidores locais ativos (`lsof` das portas em escuta do usuário + um GET para só
  ficar quem responde uma página HTML sem erro, um por processo e um por página; a pasta do processo diz de qual
  projeto é; a lista é agrupada por projeto, com o dot atual primeiro). Quem não abriu página é perguntado de novo, de 2 s até
  60 s (`Probe`): servidor que nasce com 404 aparece quando a página fica pronta. Abrir o painel ou o botão de atualizar pergunta
  a todos na hora. Servidor aberto há um dia ou mais mostra "aberto há N dias"; o `×` da linha encerra (confirma antes e leva junto
  os processos que ele abriu). Clicar abre a página
  num `WKWebView` ali mesmo; a barra de endereço também abre sites HTTP(S), com HTTPS por padrão.
  `BrowserTarget` valida a navegação e os artefatos de `dot_preview` (HTML independente, SVG, PDF ou imagem
  no projeto, ou em `~/.dot/artifacts` no Global). O WebKit só recebe acesso de leitura ao arquivo indicado. Vazio oferece
  "Pedir ao Claude para rodar o projeto" (aviso na fila da sessão atual). Largura salva.
- **Páginas no canvas** (`WebCard.swift`): no workflow, "Abrir página" oferece digitar um endereço ou escolher um servidor local e abre a página como cartão (mover, redimensionar, foco igual às sessões) ao lado da área do dot do projeto.
  Servidor que para mostra aviso e a página recarrega sozinha quando ele volta. As páginas ficam vivas ao sair e
  voltar ao workflow (`WebPage.open`), não entre lançamentos.
- **Brain** (`Brain.swift`, `BrainView.swift`, `⌘J` ou botão do cérebro acima dos arquivos): memória compartilhada
  entre todas as sessões, em arquivos Markdown ligados por `[[estrela/nota]]` ou `[[nome-da-nota]]`. Claude e Codex
  recebem `--add-dir ~/.dot/brain` e a orientação de `Brain.guidance` pelo MCP. O Claude recebe também
  `--append-system-prompt` com `~/.dot/brain-sessao.md`. As quatro pastas iniciais são exemplos. Cada sessão
  pode criar temas duráveis, sem guardar segredos. `BrainTools.swift` executa no auxiliar MCP, fora da janela.
  `dot_brain_search` lista estrelas e busca termos, `dot_brain_read` inclui ligações de ida e volta e
  `dot_brain_remember` cria uma estrela junto com a nota ou acrescenta texto datado, com bloqueio entre sessões.
  Na tela, uma **galáxia em 3D** desenhada em pontos (pedido do João, inspirada em
  No Man's Sky): cada pasta de primeiro nível é uma estrela colorida (cor estável pelo nome, vazia = só o contorno), cada nota um
  planeta em órbita dela (maior = mais ligações; com 4 ou mais ganha anel), cada `[[ligação]]` uma rota pontilhada, e as notas
  soltas orbitam o miolo. Arrastar gira, dois dedos movem, pinça ou ⌘+rolagem aproxima no cursor; clicar na estrela (ou na
  legenda) voa até a pasta, clicar no planeta voa até a nota e abre o editor à direita; fechar volta para onde se estava;
  Esc, `0`, clique duplo no fundo ou "Ver tudo" mostra tudo. Passar o mouse para as órbitas, acende as rotas da nota e mostra
  o cartão. Busca (⌘F) apaga o resto; "Criar nota" pergunta a pasta. O editor salva sozinho; o nome do arquivo é o título;
  `[[ligação]]` clicável cria a nota se não existir; "Ligada a" embaixo.
  No canvas, “Ver Brain” abre um único `BrainCard` junto ao projeto, mantido durante a execução. Usa o mesmo
  `BrainGraphView` e acompanha a árvore inteira por FSEvents. Um clique no planeta abre a nota na Brain completa.
  `BrainObserver` agrupa eventos em uma fila de leitura fora da interface. O cache de cada nota guarda a prévia
  e os destinos das ligações, resolvidos novamente contra a lista de arquivos. A edição local invalida leituras pendentes.
  O mapa cresce em anéis e a legenda rola. A conta é pura (`BrainGalaxy`: lugares, câmera, z-buffer por célula de 5 pt, níveis e Bayer do `DotSky`) e `GalaxyBitmap`
  pinta num `IOSurface`. 12 quadros por segundo parado, 60 ao mexer; para fora da vista e com "Reduzir movimento". Uma nota
  nova não tira as outras da órbita. Para ver sem abrir o app: `DOT_RENDER=<pasta> swift test --filter testRenderBrain`.
  Atualiza sozinho via FSEvents quando uma sessão grava. Cada dot aberto ganha `projetos/<nome>.md` se faltar.
- **Lousa** (`BoardView.swift`, `BoardBackdrop.swift`, `BoardCanvas.swift`, `⌘D` ou botão do quadro abaixo do brain, pedido do João em
  23/12/2026): uma lousa só, na área toda, para rabiscar. Entra e sai como o brain, e os dois nunca ficam abertos juntos
  (`isCovered`, `uncover`). `⌘W` fecha a lousa, não a sessão; `⌘+`, `⌘−` e `⌘0` dão zoom nela. Sessão que acaba ou abre uma
  página sozinha não tira ninguém da lousa. A vista vive enquanto o app roda: ferramenta, câmera e desfazer ficam ao sair e voltar.
  - Barra embaixo (caneta `P`, marca-texto `M`, borracha `E`, selecionar `V`, retângulo `R`, elipse `O`, losango `L`, triângulo `G`,
    fio `F`, texto `T`, 6 cores, 3 espessuras `[ ]`, desfazer, refazer), em duas, três ou cinco linhas na janela estreita; no canto do alto, zoom, "Ver tudo" (`0`) e "⋯" com copiar, exportar PNG e limpar. Durante o traço
    as barras esmaecem e o mouse passa por elas. `[` e `]` andam por 9 espessuras (`BoardCanvas.widths`): acende o botão mais
    próximo, com o ponto do tamanho escolhido. Todo clique na barra devolve o teclado ao papel. "Ver tudo" enquadra no que as
    barras e os painéis deixam livre (`canvas.insets`).
  - Tinta (`BoardCanvas` e os `Board*` de baixo): pontos guardados em coordenadas da lousa, pintados em telhas (`BoardInkSurface`).
    Parar a mão no fim do traço da caneta endireita linha e forma. Espaço + arrastar move; dois dedos movem, pinça ou ⌘+rolagem dá zoom.
  - Formas, fios e textos (`BoardPiece.swift`, pedido do João em 23/12/2026) são `BoardStroke` com outro `BoardContent`: mesma lista,
    ordem, desfazer, borracha e telhas. Arrastar desenha (⇧ = lados iguais), um clique dá o tamanho padrão, e a ferramenta volta
    para Selecionar com a forma escolhida: quadradinhos mudam o tamanho, bolinhas azuis puxam fio. Fio (`BoardWire`) guarda o `id` de
    cada ponta e se refaz pelo lado mais direto quando a forma muda (`change`, `rewired`); apagar a forma leva o fio; ponta no vazio
    fica solta. Só prende em forma e texto. Retângulo ou elipse sem giro endireitado à mão também vira forma.
    Clique duplo, Return ou `T` escreve dentro da forma, que cresce até o texto caber; no vazio, texto solto. `BoardEditor` é o campo
    por cima da lousa: Esc, `⌘↩` ou clicar fora termina. Com algo selecionado, cor e espessura da barra valem para ele.
  - Fundo próprio (`BoardChart`, conta pura da câmera): carta celeste a giz, com papel de pontos, órbitas e planetas em cinza. Move e
    dá zoom junto com o papel; não tem relógio, só pinta quando a câmera ou o tamanho mudam.
  - Formato: `BoardFile` grava a versão 1 se só há traços (o Dot 0.10.0 abre) e a 2 com formas, fios ou textos.
  - Salva em `~/Library/Application Support/Dot/lousa.json`. Instância de teste não lê nem grava esse arquivo (só com `--board-file`).
- Teclado no canvas: `⌃⇥`, clique no fundo ou `⌥⌘E` solta a sessão em foco (sem foco, `⌃⇥`/`⌃⇧⇥` andam como Tab); setas/Tab escolhem o cartão (anel tracejado),
  Return entra, `+`/`−` zoom, `0` mostra tudo. No brain, setas andam entre notas, Return abre, `+`/`−` zoom e `0` mostra tudo.
- Sem nenhum dot (fechou a última sessão), a janela fica com a tela vazia: "Abrir projeto" e reabrir o último.
- Pastas do brain ficam sem acento no disco (links das sessões dependem disso); a tela mostra
  `Brain.displayName`: o nome de `<estrela>/.titulo` (uma linha, oculto, não vira planeta), senão os conhecidos
  ("Decisões", "Convenções"), senão as terminações -cao/-coes/-sao/-soes acentuadas. A sessão dá o nome no `title` do
  `dot_brain_remember` ao criar a estrela (só grava se ainda não houver); "Criar pasta" e "Renomear pasta" na tela gravam
  o `.titulo` e nunca mudam a pasta, para nenhuma ligação quebrar. `DOT_RENDER=<pasta> swift test --filter
  testRenderVastBrain` mostra um universo de 36 estrelas.
- As sessões abertas são salvas (`sessionWorkspace`, uma entrada por sessão) e reabertas no próximo lançamento, na mesma
  conversa. O Claude só grava o histórico depois da primeira mensagem: sem ele (`ClaudeStatusLine.hasConversation`), a
  sessão abre nova, porque `--resume` daria erro e deixaria só o shell.
- Depuração (argumentos de `open build/Dot.app --args …`): `--show-tags` liga as etiquetas como se ⌘
  estivesse pressionado; `--preview <arquivo>` abre um arquivo (cartão, ou painel com `--expanded`); `--test-file <arquivo>` abre, edita, muda por fora,
  gera conflito, digita com teclas de verdade (janela na frente), encerra a sessão atual e fecha com ⌘W, registrando tela e disco no `--status-log` (use uma cópia: ele muda o arquivo); `--snapshot <png>` salva a
  janela em PNG após 4 s (funciona mesmo fora de foco; Quick Look e o fundo do terminal não saem fiéis);
  `--hud` dispara o aviso de troca antes do snapshot;
  `--snapshot-delay <s>`; `--expanded` abre com a sessão expandida (sem canvas); `--usage-demo` mostra o uso do plano com números fixos, sem ler credenciais; `--localhost` abre o painel de localhost;
  `--open-page <porta>` abre a página no canvas após 3 s; `--empty` fecha todas as sessões (tela vazia);
  `--files` e `--search` abrem o explorador e a busca; `--update-demo` mostra o botão de versão nova e `--test-update` clica e
  confirma; `--test-tab` manda ⌃⇥, ⇥ e Return; `--test-scroll` rola dentro e fora da sessão em foco; `--test-sleep` fixa e
  fecha a sessão atual (os `--test-*` registram no `--status-log`);
  `--test-mouse` dá voltas com um mouse de mentira por 6 s (meteoro do mouse);
  `--canvas-keys` abre o workflow com o canvas no teclado; `--brain` abre no brain; `--brain-root <pasta>`
  usa outro brain (teste); `--brain-open <arquivo>` abre uma nota; `--connect-first-two` conecta as 2 primeiras sessões
  após 8 s; `--test-workflow` faz as 2 primeiras trocarem mensagem pelo `dot_send` (com `--codex-dir`, Claude e Codex);
  `--test-links` manda uma mensagem à 2ª no meio de um trabalho (entra pelo hook) e testa o aviso junto de um pedido
  digitado na 1ª; `--test-delivery` manda 3 mensagens de ~4.000 letras à 2ª trabalhando (duas entregas) e desconecta
  com uma mensagem na caixa de entrada (vira "não entregue"); `--conversation-demo [<png>]` abre o painel de uma conversa de exemplo (e salva o painel em PNG);
  `--links-file <arquivo>` salva e restaura conexões num arquivo à parte;
  `--zoom-check <zoom>` põe o canvas no zoom e registra (no `--status-log`) a escala em que cada terminal desenha;
  `--blurry-zoom` desliga o desenho no tamanho do zoom (para comparar);
  `--test-accept` pede um `touch` e aceita pelo botão, liga o aceite automático e pede outro (aceito sem diálogo) e um
  `rm` (que tem de perguntar; aperta Esc), registrando no `--status-log`; `--test-ask` deixa um pedido parado na tela
  (para ver a barra); `--auto-accept` abre com o aceite automático ligado; nas duas, a pasta de teste precisa de `.claude/settings.json` com `"defaultMode": "default"`;
  `--test-states` manda pedidos reais às 3 primeiras sessões (trabalhando, pronta, pergunta) e aceita o diálogo de
  confiança de pastas de teste; `--test-esc` aperta Esc na 3ª após 40 s; `--status-log <arquivo>` registra cada mudança
  de estado com o atraso desde o hook; `--snapshots <pasta>` salva um PNG a cada 0,5 s; `--dump-screens <pasta>` grava o
  texto das sessões a cada 2 s. Para testar com outra instância aberta: `open -n build/Dot.app --args --dir <pasta de
  teste>` (não use `scripts/run.sh`, que fecha todas as janelas), e apague depois as notas `projetos/<pasta>.md` que
  ela cria no brain.
  `--dir` não grava por cima das sessões do usuário. `--store <nome>` usa um domínio de preferências à parte (grava e
  restaura lá, sozinho ou com `--dir`): é o jeito de testar fechar e reabrir. Use com `--brain-root`, e apague depois com
  `defaults delete <nome>`. `--test-pins` (com `--store` e 3 `--dir`, os 2 primeiros na mesma pasta) fixa, fecha, reabre
  e encerra o app, registrando cada passo no `--status-log`.
- Com o Stage Manager ligado, o Dot fora de foco vira miniatura e o print sai minúsculo: use `--snapshot`.
- O `claude` roda dentro do shell de login do usuário (`-zsh -i -c claude`), para PATH/nvm/brew resolverem.
  Quando o claude sai, a sessão vira um shell na mesma pasta; quando o shell sai, a sessão fecha.
- Variáveis `CLAUDE*` e `DOT_*` do ambiente são removidas antes de iniciar a sessão (`Shell.environment()`): um Dot aberto
  de dentro de uma sessão do Dot herdaria o `DOT_STATUS_FILE` dela, e os hooks escreveriam na pasta da outra instância.
- Shift+Enter deve mandar ESC+CR (nova linha no prompt do Claude Code) quando o protocolo de teclado do kitty não está ligado.
- Bell/notificação de uma sessão que não está na frente a marca em laranja (canto do ícone ou célula da grade);
  com o app em segundo plano o ícone do Dock pula.

## Arquivos

- `Sources/Dot/AppDelegate.swift`: ciclo de vida, janelas.
- `Sources/Dot/MainWindowController.swift`: janela, dots e sessões, teclado, ações do menu.
- `Sources/Dot/SidebarView.swift`: lateral, etiquetas, semáforos, ícone/grade do dot, botões.
- `Sources/Dot/DotMatrix.swift`: desenhos em pontos (letras e ícones da lateral) e a camada que os pinta.
- `Sources/Dot/Usage.swift`, `UsageView.swift`: provedores de uso do plano; anel da lateral e painel.
- `Sources/Dot/Updater.swift`: atualização automática (Sparkle), ligada só com `SUFeedURL` no Info.plist.
- `Sources/Dot/FileTree.swift`, `FileExplorerView.swift`, `FileIcons.swift`: árvore vigiada, explorador, ícones.
- `Sources/Dot/SessionLinks.swift`: ligação, tipos de aviso, caixa de entrada dos hooks, regras das mensagens
  (`Links`) e histórico salvo (`LinkStore`). `ConversationView.swift`: painel da conversa.
- `Sources/Dot/SessionBridge.swift`: porta local por sessão e o servidor MCP `dot` (`DotMCP`).
- `Sources/Dot/WorkflowView.swift`: canvas, cartões, conectores, ligações. O canvas não desenha na CPU: áreas,
  ligações e guias são camadas e a grade (`GridView`) fica atrás, no tamanho da janela; pinça e toque duplo usam o
  zoom nativo do `NSScrollView`.
- `Sources/Dot/WebCard.swift`: bases `CanvasCard` e `CanvasItem` (página ou arquivo no canvas) e o cartão de página. `LocalhostView.swift`: servidores e painel.
- `Sources/Dot/Brain.swift`, `BrainView.swift`: pasta do brain e leitura das notas; tela, legenda, editor.
- `Sources/Dot/BrainGalaxy.swift`, `BrainGraphView.swift`, `GalaxyBitmap.swift`: a galáxia (conta e quadro em pontos); câmera,
  nomes, mouse e teclado; pintura.
- `Sources/Dot/BoardView.swift`: tela da lousa, barras e arquivo salvo. `BoardBackdrop.swift`: fundo (conta e pintura).
  `BoardCanvas.swift`: superfície de desenho (gestos, seleção, desfazer, teclado). `BoardCamera.swift`, `BoardInkPen.swift` (suaviza),
  `BoardInkShape.swift` (endireita), `BoardStroke.swift` (contorno),
  `BoardPiece.swift` (formas, fios, textos e a camada viva), `BoardPieces.swift` (alças), `BoardEditor.swift` (campo de texto), `BoardInkSurface.swift` (pintura) e `BoardFile.swift` (disco).
- `Sources/Dot/SessionBarView.swift`: barra de sessões, pílulas e aviso de troca.
- `Sources/Dot/FileContentView.swift`: o arquivo aberto (editor, visualizações, vigia do disco, conflito), usado por
  `FileCard.swift` (cartão) e `PreviewView.swift` (painel). `TextFile.swift`: ler e gravar sem estragar; `MarkdownStyle.swift`.
- `Sources/Dot/DotTerminalView.swift`: terminal que aceita arquivos arrastados.
- `Sources/Dot/Dot.swift`: `Session` (terminal + processo) e `Dot` (pasta + sessões).
- `Sources/Dot/DotScene.swift`: os fundos das outras telas.
- `Sources/Dot/DotSky.swift`, `MeteorTrail.swift`, `DotSkyView.swift`: céu de pontos, meteoro do mouse, desenho. O primeiro só usa Foundation, porque o script do ícone o inclui.
- `Sources/Dot/SleepView.swift`: sessão fechada e guardada, por cima do terminal.
- `Sources/Dot/SessionStatus.swift`: hooks, script e vigia do estado das sessões (barra do cartão no canvas).
- `Sources/Dot/PermissionPolicy.swift`: o que o aceite automático aceita sozinho; `PendingBar.swift`: barra de pedidos.
- `Sources/Dot/Shell.swift`: comando e ambiente da sessão.
- `Sources/Dot/Theme.swift`, `MainMenu.swift`, `KeyRemapper.swift`, `Settings.swift`.
