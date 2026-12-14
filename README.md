<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

# Dot

Terminal nativo para macOS feito para trabalhar com o [Claude Code](https://claude.com/claude-code).

**[Baixar o Dot](https://github.com/JGSimi/dot/releases/latest/download/Dot.dmg)** · grátis · macOS 14 ou mais novo · Apple Silicon e Intel

## O que ele faz

- **Dots e sessões.** Cada pasta de projeto é um dot na lateral; cada dot tem uma ou mais sessões do Claude Code.
  `⌘T` abre sessão, `⌘1…9` troca de sessão, `⌃1…9` troca de dot.
- **Arquivos à mão.** Explorador próprio (`⌘B`), arrastar arquivo para o terminal escreve `@caminho` no prompt,
  clique duplo abre a pré-visualização ao lado.
- **Modo workflow** (`⌘E`). Canvas infinito com todas as sessões. Conecte duas sessões arrastando um ponto azul
  e elas passam a conversar entre si pelas mensagens nativas do Claude Code.
- **Localhost** (`⌘L`). Lista os servidores rodando na máquina e mostra o projeto ao lado do terminal,
  sem sair do app. No modo workflow, a página também abre como cartão no canvas.
- **Brain** (`⌘J`). Memória compartilhada por todas as sessões: notas em Markdown em `~/.dot/brain`,
  vistas como uma teia e editáveis no próprio app.

## Para usar

1. Instale o [Claude Code](https://docs.claude.com/en/docs/claude-code/setup) e confira que `claude` roda no Terminal.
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
