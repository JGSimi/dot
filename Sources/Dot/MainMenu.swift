import AppKit

@MainActor
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Sobre o Dot", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        if Updater.shared.isAvailable {
            let check = appMenu.addItem(withTitle: "Buscar atualizações…", action: #selector(Updater.checkForUpdates(_:)), keyEquivalent: "")
            check.target = Updater.shared
        }
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Ocultar Dot", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Encerrar Dot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        add(appMenu, title: "Dot", to: main)

        let file = NSMenu(title: "Arquivo")
        let claude = file.addItem(withTitle: "Nova sessão com Claude", action: #selector(MainWindowController.newSession(_:)), keyEquivalent: "t")
        let codex = file.addItem(withTitle: "Nova sessão com Codex", action: #selector(MainWindowController.newCodexSession(_:)), keyEquivalent: "t")
        codex.keyEquivalentModifierMask = [.command, .shift]
        SessionTool.claude.style(claude)
        SessionTool.codex.style(codex)
        let resume = NSMenu(title: "Retomar conversa")
        SessionTool.claude.style(resume.addItem(withTitle: "Retomar com Claude…", action: #selector(MainWindowController.resumeClaude(_:)), keyEquivalent: ""))
        SessionTool.codex.style(resume.addItem(withTitle: "Retomar com Codex…", action: #selector(MainWindowController.resumeCodex(_:)), keyEquivalent: ""))
        file.addItem(withTitle: resume.title, action: nil, keyEquivalent: "").submenu = resume
        let global = file.addItem(withTitle: "Nova sessão sem projeto com Claude", action: #selector(MainWindowController.newGlobalSession(_:)), keyEquivalent: "t")
        global.keyEquivalentModifierMask = [.command, .option]
        SessionTool.claude.style(global)
        let globalCodex = file.addItem(withTitle: "Nova sessão sem projeto com Codex", action: #selector(MainWindowController.newGlobalCodexSession(_:)), keyEquivalent: "t")
        globalCodex.keyEquivalentModifierMask = [.command, .option, .shift]
        SessionTool.codex.style(globalCodex)
        file.addItem(.separator())
        file.addItem(withTitle: "Abrir projeto…", action: #selector(MainWindowController.newDot(_:)), keyEquivalent: "n")
        file.addItem(withTitle: "Criar projeto…", action: #selector(MainWindowController.createProject(_:)), keyEquivalent: "n")
            .keyEquivalentModifierMask = [.command, .shift]
        let openAlt = file.addItem(withTitle: "Abrir projeto…", action: #selector(MainWindowController.newDot(_:)), keyEquivalent: "o")
        openAlt.allowsKeyEquivalentWhenHidden = true
        openAlt.isHidden = true
        file.addItem(.separator())
        file.addItem(withTitle: "Fixar sessão", action: #selector(MainWindowController.togglePinnedSession(_:)), keyEquivalent: "")
        file.addItem(withTitle: "Fixar dot", action: #selector(MainWindowController.togglePinnedDot(_:)), keyEquivalent: "")
        file.addItem(.separator())
        file.addItem(withTitle: "Fechar sessão", action: #selector(MainWindowController.closeSession(_:)), keyEquivalent: "w")
        file.addItem(withTitle: "Fechar dot", action: #selector(MainWindowController.closeDot(_:)), keyEquivalent: "w")
            .keyEquivalentModifierMask = [.command, .shift]
        file.addItem(.separator())
        file.addItem(withTitle: "Mostrar no Finder", action: #selector(MainWindowController.revealInFinder(_:)), keyEquivalent: "r")
            .keyEquivalentModifierMask = [.command, .shift]
        add(file, title: "Arquivo", to: main)

        let edit = NSMenu(title: "Editar")
        // Sem nada para desfazer (o terminal em foco, por exemplo), o item fica apagado e a tecla segue para a sessão.
        edit.addItem(withTitle: "Desfazer", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Refazer", action: Selector(("redo:")), keyEquivalent: "z").keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Recortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Colar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Selecionar tudo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add(edit, title: "Editar", to: main)

        let view = NSMenu(title: "Visualizar")
        view.addItem(withTitle: "Navegador", action: #selector(MainWindowController.toggleLocalhost(_:)), keyEquivalent: "l")
        view.addItem(withTitle: "Brain", action: #selector(MainWindowController.toggleBrain(_:)), keyEquivalent: "j")
        view.addItem(withTitle: "Lousa", action: #selector(MainWindowController.toggleBoard(_:)), keyEquivalent: "d")
        view.addItem(withTitle: "Alternar canvas e sessão expandida", action: #selector(MainWindowController.toggleWorkflow(_:)), keyEquivalent: "e")
        view.addItem(withTitle: "Navegar pelo canvas com o teclado", action: #selector(MainWindowController.navigateCanvas(_:)), keyEquivalent: "e")
            .keyEquivalentModifierMask = [.command, .option]
        let haptics = view.addItem(withTitle: "Resposta tátil no canvas", action: #selector(MainWindowController.toggleCanvasHaptics(_:)), keyEquivalent: "")
        haptics.state = Settings.canvasHaptics ? .on : .off
        view.addItem(withTitle: "Mostrar ou ocultar arquivos", action: #selector(MainWindowController.toggleExplorer(_:)), keyEquivalent: "b")
        view.addItem(withTitle: "Fechar arquivo", action: #selector(MainWindowController.closePreview(_:)), keyEquivalent: "w")
            .keyEquivalentModifierMask = [.command, .option]
        view.addItem(.separator())
        view.addItem(withTitle: "Aumentar fonte", action: #selector(MainWindowController.biggerFont(_:)), keyEquivalent: "+")
        let alt = view.addItem(withTitle: "Aumentar fonte", action: #selector(MainWindowController.biggerFont(_:)), keyEquivalent: "=")
        alt.allowsKeyEquivalentWhenHidden = true
        alt.isHidden = true
        view.addItem(withTitle: "Diminuir fonte", action: #selector(MainWindowController.smallerFont(_:)), keyEquivalent: "-")
        view.addItem(withTitle: "Tamanho padrão", action: #selector(MainWindowController.resetFont(_:)), keyEquivalent: "0")
        view.addItem(.separator())
        view.addItem(withTitle: "Tela cheia", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]
        add(view, title: "Visualizar", to: main)

        // ⌘1…9 e ⌃1…9 são tratados pelo monitor de teclado da janela; aqui ficam para aparecer no menu.
        let sessions = NSMenu(title: "Sessões")
        sessions.addItem(withTitle: "Buscar sessões e ações…", action: #selector(MainWindowController.toggleSearch(_:)), keyEquivalent: "k")
        sessions.addItem(withTitle: "Ir para a próxima sessão pendente", action: #selector(MainWindowController.nextPending(_:)), keyEquivalent: "k")
            .keyEquivalentModifierMask = [.command, .shift]
        sessions.addItem(withTitle: "Aceitar pedido de permissão", action: #selector(MainWindowController.acceptNextPermission(_:)), keyEquivalent: "\r")
            .keyEquivalentModifierMask = [.command, .option]
        sessions.addItem(withTitle: "Aceitar pedidos sozinho", action: #selector(MainWindowController.toggleAutoAccept(_:)), keyEquivalent: "a")
            .keyEquivalentModifierMask = [.command, .option]
        sessions.addItem(.separator())
        sessions.addItem(withTitle: "Próxima sessão", action: #selector(MainWindowController.nextSession(_:)), keyEquivalent: "]")
            .keyEquivalentModifierMask = [.command, .shift]
        sessions.addItem(withTitle: "Sessão anterior", action: #selector(MainWindowController.previousSession(_:)), keyEquivalent: "[")
            .keyEquivalentModifierMask = [.command, .shift]
        sessions.addItem(.separator())
        for i in 1...9 {
            let item = sessions.addItem(withTitle: "Ir para a sessão \(i)", action: #selector(MainWindowController.selectSessionByTag(_:)), keyEquivalent: "\(i)")
            item.tag = i
        }
        add(sessions, title: "Sessões", to: main)

        let dots = NSMenu(title: "Dots")
        for i in 1...9 {
            let item = dots.addItem(withTitle: "Dot \(i)", action: #selector(MainWindowController.selectDotByTag(_:)), keyEquivalent: "\(i)")
            item.keyEquivalentModifierMask = [.control]
            item.tag = i
        }
        add(dots, title: "Dots", to: main)

        let window = NSMenu(title: "Janela")
        window.addItem(withTitle: "Minimizar", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        add(window, title: "Janela", to: main)
        NSApp.windowsMenu = window

        return main
    }

    private static func add(_ submenu: NSMenu, title: String, to main: NSMenu) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        main.addItem(item)
    }
}
