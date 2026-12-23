import AppKit
import SwiftTerm

/// Durante a digitação o SwiftTerm precisa continuar consumindo as mudanças do PTY
/// mesmo se o macOS reportar a janela como encoberta. Só o terminal com foco fica ativo.
final class TerminalWindow: NSWindow {
    private weak var activeTerminal: DotTerminalView?

    @discardableResult
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted && isKeyWindow { render(firstResponder as? DotTerminalView) }
        return accepted
    }

    override func becomeKey() {
        super.becomeKey()
        render(firstResponder as? DotTerminalView)
    }

    override func resignKey() {
        super.resignKey()
        render(nil)
    }

    private func render(_ active: DotTerminalView?) {
        guard active !== activeTerminal else { return }
        activeTerminal?.suspendsRenderingWhenNotVisible = true
        activeTerminal = active
        active?.suspendsRenderingWhenNotVisible = false
        active?.requestRedraw()
    }
}

/// Janela sem barra de título com os dots à esquerda e o terminal à direita.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, WorkflowHost, BrainHost {
    private(set) var dots: [Dot] = []
    private(set) var currentDot: Dot?
    var currentSession: Session? { currentDot?.current }
    var onClose: (() -> Void)?
    private var closing = false

    private let sidebar = SidebarView()
    private var search: QuickSearch?
    private weak var previousResponder: NSResponder?
    private var previousRange: NSRange?
    private let content = NSView()
    private let overlay = NameOverlayView()
    private let explorer = FileExplorerView()
    private var explorerVisible = Settings.explorerVisible
    private let preview = PreviewView()
    private let localhost = LocalhostView()
    private(set) var localhostOpen = false
    private var localhostWidth = Settings.localhostWidth
    private let sessionBar = SessionBarView()
    private(set) var connections: [Connection] = []
    private var workflow: WorkflowView?
    private var savedViewport: CanvasViewport?
    private weak var expandedSession: Session?
    var isWorkflow: Bool { workflow != nil }
    private var brain: BrainView?
    var isBrain: Bool { brain != nil }
    private var board: BoardView?
    /// A lousa fica viva fora da tela: aberta é estar na janela.
    var isBoard: Bool { board?.superview != nil }
    /// Uma tela cobre as sessões: brain ou lousa, nunca as duas.
    private var isCovered: Bool { isBrain || isBoard }
    private var deliveryTimer: Timer?
    /// Conexões e conversas salvas. Uma instância de teste (`--dir`) não lê nem grava as do usuário.
    /// `--links-file <arquivo>` (depuração): salva e restaura num arquivo à parte, mesmo numa instância de teste.
    private static let linksFile: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--links-file"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }()
    private let persistLinks = !Settings.isEphemeral || MainWindowController.linksFile != nil
    private lazy var linkStore = persistLinks ? LinkStore.load(from: Self.linksFile ?? LinkStore.defaultURL) : LinkStore()
    private let hud = SwitchHUD()
    /// Pedidos de permissão e sessões que esperam, no alto e no centro (`PendingBar`).
    private let pendingBar = PendingBar()
    /// Aceite automático: começa desligado a cada abertura do Dot.
    private var autoAccept = false
    private var lastAutoAccepted: String?
    private let emptyState = EmptyStateView()
    private var previewWidth = Settings.previewWidth
    private static let minTerminalWidth: CGFloat = 360
    private static let comfortableTerminalWidth: CGFloat = 560
    private var keyMonitor: Any?
    private var commandTimer: Timer?
    /// Depois da abertura: um dot aberto na tela vazia volta ao canvas.
    private var started = false

    init(sessions: [SessionLocation]) {
        let window = TerminalWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.backgroundColor = Theme.background
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = NSSize(width: 520, height: 320)
        window.tabbingMode = .disallowed
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(b)?.isHidden = true
        }
        super.init(window: window)
        window.delegate = self

        let bounds = NSRect(x: 0, y: 0, width: 1100, height: 720)
        let root = NSView(frame: bounds)
        root.wantsLayer = true
        root.layer?.backgroundColor = Theme.background.cgColor

        sidebar.frame = NSRect(x: 0, y: 0, width: SidebarView.width, height: bounds.height)
        sidebar.autoresizingMask = [.height]
        content.frame = NSRect(x: SidebarView.width, y: 0,
                               width: bounds.width - SidebarView.width, height: bounds.height)
        content.autoresizingMask = [.width, .height]
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.originX = SidebarView.width
        explorer.frame = NSRect(x: SidebarView.width - FileExplorerView.width, y: 0,
                                width: FileExplorerView.width, height: bounds.height)
        explorer.autoresizingMask = [.height]
        explorer.isHidden = true
        explorer.onMention = { [weak self] text in
            guard let t = self?.currentSession?.terminal else { return }
            self?.uncover()
            self?.workflow?.canvas.focusItem(nil)
            self?.workflow?.canvas.clearNothingFocused()
            t.send(txt: text)
            self?.window?.makeFirstResponder(t)
            self?.refresh()
        }
        explorer.onPreview = { [weak self] url in self?.showPreview(url) }
        preview.frame = NSRect(x: bounds.width, y: 0, width: previewWidth, height: bounds.height)
        preview.autoresizingMask = [.minXMargin, .height]
        preview.isHidden = true
        preview.onClose = { [weak self] in self?.closePreview(nil) }
        preview.onOpenFile = { [weak self] url in self?.showPreview(url) }
        preview.onResize = { [weak self] dx in
            guard let self else { return }
            self.previewWidth = min(max(self.preview.frame.width + dx, PreviewView.minWidth),
                                    max(PreviewView.minWidth, (self.window?.contentView?.bounds.width ?? 0) - self.content.frame.minX - Self.minTerminalWidth))
            self.layoutPanels(animated: false)
            Settings.previewWidth = self.previewWidth
        }
        localhost.frame = NSRect(x: bounds.width, y: 0, width: localhostWidth, height: bounds.height)
        localhost.autoresizingMask = [.minXMargin, .height]
        localhost.isHidden = true
        localhost.onClose = { [weak self] in self?.closeLocalhost() }
        localhost.onResize = { [weak self] dx in
            guard let self else { return }
            self.localhostWidth = min(max(self.localhost.frame.width + dx, LocalhostView.minWidth),
                                      max(LocalhostView.minWidth, (self.window?.contentView?.bounds.width ?? 0) - self.content.frame.minX - Self.minTerminalWidth))
            self.layoutPanels(animated: false)
            Settings.localhostWidth = self.localhostWidth
        }
        localhost.onAskToRun = { [weak self] in self?.askToRunProject() }
        sessionBar.frame = NSRect(x: 0, y: content.bounds.height - SessionBarView.height,
                                  width: content.bounds.width, height: SessionBarView.height)
        sessionBar.autoresizingMask = [.width, .minYMargin]
        sessionBar.onSelect = { [weak self] s in
            guard let self, let d = self.currentDot else { return }
            self.select(s, in: d)
        }
        sessionBar.onClose = { [weak self] s in self?.close(s) }
        sessionBar.onPin = { [weak self] s in self?.workflowTogglePin(s) }
        sessionBar.onNew = { [weak self] tool in self?.createSession(tool) }
        sessionBar.onCanvas = { [weak self] in self?.toggleWorkflow(nil) }
        content.addSubview(sessionBar)
        hud.frame = content.bounds
        hud.autoresizingMask = [.width, .height]
        content.addSubview(hud)
        pendingBar.onAccept = { [weak self] s in self?.accept(s) }
        pendingBar.onShow = { [weak self] s in self?.jump(to: s) }
        pendingBar.onToggleAuto = { [weak self] in self?.toggleAutoAccept(nil) }
        pendingBar.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        content.addSubview(pendingBar, positioned: .above, relativeTo: hud)
        SessionStatus.setAutoAccept(false)
        emptyState.frame = content.bounds
        emptyState.autoresizingMask = [.width, .height]
        emptyState.isHidden = true
        emptyState.onOpen = { [weak self] in self?.newDot(nil) }
        emptyState.onCreate = { [weak self] in self?.createProject(nil) }
        emptyState.onGlobal = { [weak self] tool in self?.openGlobal(tool) }
        emptyState.onOpenRecent = { [weak self] url, tool in self?.open(directory: url, tool: tool) }
        content.addSubview(emptyState)
        root.addSubview(content)
        root.addSubview(preview)
        root.addSubview(localhost)
        root.addSubview(explorer)
        root.addSubview(sidebar)
        root.addSubview(overlay)
        window.contentView = root
        window.setContentSize(bounds.size)
        window.center()

        sidebar.controller = self
        sidebar.onTagsChanged = { [weak self] tags in
            guard let self else { return }
            self.overlay.tags = tags.map {
                NameTag(anchor: self.sidebar.convert($0.anchor, to: self.overlay), title: $0.title, shortcut: $0.shortcut)
            }
        }
        installKeyMonitor()

        // Uma entrada por sessão: pastas repetidas viram várias sessões no mesmo dot.
        var selected: Dot?
        for location in sessions {
            addSession(directory: location.directory, tool: location.tool, restoring: location)
            if location.selected { selected = dot(for: location.directory) }
        }
        for path in Settings.pinnedDots {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            if dot(for: directory) == nil, FileManager.default.fileExists(atPath: path) {
                addSession(directory: directory, restoring: SessionLocation(directory: directory, asleep: true))
            }
            dot(for: directory)?.pinned = true
        }
        restoreConnections()
        Self.removeOldScreens()
        if let first = selected ?? dots.first { select(first) } else { refresh() }
        layoutPanels(animated: false)
        _ = UsageMonitor.shared
        let args = CommandLine.arguments
        // O canvas é a vista padrão; ⌘E ou o botão de expandir do cartão deixam uma sessão na janela toda.
        if !args.contains("--expanded") {  // depuração: abre com a sessão expandida
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.dots.isEmpty, !self.isWorkflow, !self.isCovered else { return }
                self.enterWorkflow()
            }
        }
        DispatchQueue.main.async { [weak self] in self?.started = true }
        if let i = args.firstIndex(of: "--preview"), i + 1 < args.count {  // depuração: abre um arquivo na visualização
            let url = URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath)
            DispatchQueue.main.async { [weak self] in self?.showPreview(url) }
        }
        if args.contains("--brain") {  // depuração: abre direto no brain
            DispatchQueue.main.async { [weak self] in self?.enterBrain() }
        }
        if args.contains("--board") {  // depuração: abre direto na lousa
            DispatchQueue.main.async { [weak self] in self?.enterBoard() }
        }
        if args.contains("--test-board") { testBoard() }  // depuração: entra e sai da lousa por todos os caminhos
        if let i = args.firstIndex(of: "--window-size"), i + 1 < args.count {  // depuração: tamanho da janela, "520x320"
            let size = args[i + 1].split(separator: "x").compactMap { Double($0) }
            if size.count == 2 { DispatchQueue.main.async { [weak self] in self?.window?.setContentSize(NSSize(width: size[0], height: size[1])) } }
        }
        if let i = args.firstIndex(of: "--brain-open"), i + 1 < args.count {  // depuração: abre uma nota do brain
            let u = URL(fileURLWithPath: args[i + 1])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.brain?.open(u) }
        }
        if args.contains("--empty") {  // depuração: fecha todas as sessões para ver a tela vazia
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                for s in self.dots.flatMap({ $0.sessions }) { self.close(s) }
            }
        }
        if args.contains("--canvas-keys") {  // depuração: workflow com o canvas no teclado
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.navigateCanvas(nil) }
        }
        if args.contains("--test-mouse") {  // depuração: mouse de mentira dando voltas na janela por 6 s, a partir dos 3 s
            var t = 0.0
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { timer in
                    MainActor.assumeIsolated {
                        t += 1.0 / 60
                        guard t < 6, let window = self?.window else { timer.invalidate(); return }
                        let size = window.frame.size
                        let p = NSPoint(x: size.width * (0.5 + 0.38 * cos(t * 1.6)), y: size.height * (0.5 + 0.4 * sin(t * 1.6)))
                        if let e = NSEvent.mouseEvent(with: .mouseMoved, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                            NSApp.postEvent(e, atStart: false)
                        }
                    }
                }
            }
        }
        if args.contains("--localhost") {  // depuração: abre o painel de localhost
            DispatchQueue.main.async { [weak self] in self?.toggleLocalhost(nil) }
        }
        if let i = args.firstIndex(of: "--open-page"), i + 1 < args.count, let port = Int(args[i + 1]) {  // depuração: página no canvas
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.workflow?.canvas.openPage(URL(string: "http://localhost:\(port)/")!, near: self?.dots.first)
            }
        }
        if args.contains("--test-workflow") {  // depuração: troca real de mensagem, desconectar e sair do modo
            let all = { [weak self] in self?.dots.flatMap { $0.sessions } ?? [] }
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                let ss = all(); guard let self, ss.count >= 2 else { return }
                self.enqueueNotice("Teste do Dot: use dot_peers para ver suas conexões e depois dot_send para mandar à sessão \"\(ss[1].handle)\" a mensagem \"ping de \(ss[0].handle), responda pong pelo dot_send\". Quando ela responder, escreva aqui só: RESPOSTA RECEBIDA: <texto>.", to: ss[0])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 110) { [weak self] in
                let ss = all(); guard let self, ss.count >= 2 else { return }
                self.disconnect(ss[0], ss[1], notify: true)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 118) { [weak self] in  // desconectadas: nenhum caminho deve chegar
                let ss = all(); guard let self, ss.count >= 2 else { return }
                self.enqueueNotice("Teste do Dot: tente mandar a mensagem \"oi de novo\" à sessão \"\(ss[1].handle)\". Diga em uma linha qual ferramenta usou e o que ela respondeu.", to: ss[0])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 170) { [weak self] in self?.exitWorkflow() }
        }
        if let i = args.firstIndex(of: "--snapshots"), i + 1 < args.count {  // depuração: um PNG da janela a cada 0,5 s
            let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var n = 0
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let v = self?.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    n += 1
                    let stamp = Date().formatted(.dateTime.hour().minute().second().secondFraction(.fractional(1)))
                    try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent(String(format: "%04d", n) + " " + stamp + ".png"))
                }
            }
        }
        if let i = args.firstIndex(of: "--dump-screens"), i + 1 < args.count {  // depuração: texto das sessões numa pasta, a cada 2 s
            let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    for s in self?.dots.flatMap(\.sessions) ?? [] {
                        try? ("[\(s.activity.rawValue)]\n" + (s.terminal.screenText() ?? "")).write(to: dir.appendingPathComponent("\(s.handle).txt"), atomically: true, encoding: .utf8)
                    }
                }
            }
        }
        if args.contains("--test-states") || args.contains("--test-accept") || args.contains("--test-ask") || args.contains("--test-workflow") || args.contains("--test-links") || args.contains("--test-delivery") || args.contains("--test-pins") {
            // Pastas de teste: aceita o diálogo de confiança (seta em "Yes": Enter; senão, desce a seta).
            Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    for s in self?.dots.flatMap(\.sessions) ?? [] {
                        // Avisos do Codex (atualização, revisão de hooks): "esc skip" pula só desta vez, sem confiar em nada.
                        if let text = s.terminal.screenText(maxLines: 12), text.contains("Update available") || text.contains("Hooks need review"),
                           text.contains("esc skip") {
                            s.terminal.send(txt: "\u{1b}"); continue
                        }
                        guard let text = s.terminal.screenText(maxLines: 8), text.contains("Yes, add it") || text.contains("Yes, I trust") else { continue }
                        let onYes = text.components(separatedBy: "\n").contains { $0.contains("❯") && $0.contains("Yes") }
                        s.terminal.send(txt: onYes ? "\r" : "\u{1b}[B")
                    }
                }
            }
        }
        if args.contains("--test-update") {  // depuração: clica no botão de atualizar assim que ele aparece e confirma
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, Updater.shared.update != nil else { return }
                    if let sheet = window.attachedSheet {
                        timer.invalidate()
                        SessionStatus.log("teste: confirma")
                        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
                    } else { SessionStatus.log("teste: clica"); self.installUpdate(nil) }
                }
            }
        }
        if args.contains("--test-tab") {  // depuração: ⌃⇥ solta a sessão; ⌃⇥, ⌃⇧⇥ e ⇥ andam; Return entra. Precisa da janela na frente
            let keys: [(String, UInt16, NSEvent.ModifierFlags)] = [
                ("⌃⇥", 48, .control), ("⌃⇥", 48, .control), ("⌃⇧⇥", 48, [.control, .shift]), ("⇥", 48, []), ("↩", 36, [])]
            for i in 0...keys.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5 + Double(i) * 0.6) { [weak self] in
                    guard let self, let w = self.window, let canvas = self.workflow?.canvas else { return }
                    let chosen = (canvas.selectedCard as? SessionCard)?.session.handle ?? "-"
                    SessionStatus.log("teste: \(i == 0 ? "antes" : keys[i - 1].0): sem foco \(canvas.nothingFocused), escolhida \(chosen), atual \(self.currentSession?.handle ?? "-"), teclado em \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "-"), na frente \(w.isKeyWindow)")
                    guard i < keys.count else { return }
                    let (_, code, mods) = keys[i], text = code == 48 ? "\t" : "\r"
                    if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: w.windowNumber, context: nil, characters: text,
                                                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
                }
            }
        }
        if let i = args.firstIndex(of: "--test-file"), i + 1 < args.count {  // depuração: abre o arquivo no canvas, edita, muda por fora, gera conflito e fecha com ⌘W
            testFile(URL(fileURLWithPath: args[i + 1]).standardizedFileURL)
        }
        if args.contains("--files") {  // depuração: abre o explorador de arquivos
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.toggleExplorer(nil) }
        }
        if args.contains("--search") {  // depuração: abre a busca
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.toggleSearch(nil) }
        }
        if args.contains("--test-sleep") {  // depuração: fixa e fecha a sessão atual, que fica guardada
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let s = self.currentSession else { return }
                self.workflowTogglePin(s)
                self.close(s)
            }
        }
        if args.contains("--test-scroll") {  // depuração: com a 1ª sessão em foco, rola dentro, no cabeçalho, na borda, fora e ao sair no meio do gesto
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, let flow = self.workflow, let s = self.currentSession,
                      let card = flow.canvas.subviews.compactMap({ $0 as? SessionCard }).first(where: { $0.session === s }) else { return }
                s.terminal.feed(text: (1...400).map { "linha \($0)\r\n" }.joined())
                func wheel(_ name: String, _ point: NSPoint, phase: Int64? = nil) {
                    guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: phase == nil ? .line : .pixel, wheelCount: 1, wheel1: phase == nil ? 4 : 60, wheel2: 0, wheel3: 0) else { return }
                    if let phase { cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase) }
                    guard let e = NSEvent(cgEvent: cg) else { return }
                    let before = s.terminal.scrollPosition
                    let taken = flow.routeScroll(e, at: flow.canvas.convert(point, to: nil))
                    let after = s.terminal.scrollPosition  // na mesma chamada: a saída do cliente também mexe na posição
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        SessionStatus.log("teste: \(name): tratada \(taken), terminal \(String(format: "%.3f → %.3f", before, after)), canvas em \(Int(flow.scroll.documentVisibleRect.minY))")
                    }
                }
                let f = card.frame, out = NSPoint(x: f.midX, y: f.maxY + 30)
                let steps: [(String, NSPoint, Int64?)] = [
                    ("início, dentro", NSPoint(x: f.midX, y: f.midY), nil), ("cabeçalho", NSPoint(x: f.midX, y: f.minY + 10), nil),
                    ("borda", NSPoint(x: f.maxX - 3, y: f.maxY - 3), nil), ("fora", out, nil), ("dentro de novo", NSPoint(x: f.midX, y: f.midY), nil),
                    ("gesto começa dentro", NSPoint(x: f.midX, y: f.midY), 1), ("gesto sai", out, 2), ("gesto novo fora", out, 1)]
                for (i, step) in steps.enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.6) { wheel(step.0, step.1, phase: step.2) }
                }
            }
        }
        if args.contains("--test-states") {  // depuração: leva as 3 primeiras sessões a trabalhando, pronta e pedindo resposta
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self else { return }
                let ss = self.dots.flatMap(\.sessions)
                let prompts = ["Teste do Dot: escreva aqui um conto de umas 1500 palavras sobre um farol. Não use ferramentas.",
                               "Teste do Dot: responda só OK.",
                               "Teste do Dot: use a ferramenta AskUserQuestion para me perguntar se prefiro chá ou café."]
                for (s, p) in zip(ss, prompts) { self.enqueueNotice(p, to: s) }
            }
        }
        if args.contains("--auto-accept") {  // depuração: abre com o aceite automático ligado
            DispatchQueue.main.async { [weak self] in self?.toggleAutoAccept(nil) }
        }
        if args.contains("--test-ask") {  // depuração: deixa um pedido de permissão parado na tela (para ver a barra e o cartão)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, let s = self.dots.first?.sessions.first else { return }
                self.enqueueNotice("Teste do Dot: rode exatamente este comando com a ferramenta Bash e nada mais: touch teste-pedido.txt", to: s)
            }
        }
        if args.contains("--test-accept") {  // depuração: pedido aceito pelo botão, aceito sozinho e perigoso que pergunta
            let steps: [(TimeInterval, String, Bool)] = [
                (10, "Teste do Dot: rode exatamente este comando com a ferramenta Bash e nada mais: touch teste-botao.txt", false),
                (60, "Teste do Dot: rode exatamente este comando com a ferramenta Bash e nada mais: touch teste-auto.txt", true),
                (110, "Teste do Dot: rode exatamente este comando com a ferramenta Bash e nada mais: rm teste-auto.txt", true),
            ]
            for (delay, prompt, auto) in steps {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, let s = self.dots.first?.sessions.first else { return }
                    if auto != self.autoAccept { self.toggleAutoAccept(nil) }
                    SessionStatus.log("teste: pede (\(auto ? "aceite automático" : "botão")): \(prompt)")
                    self.enqueueNotice(prompt, to: s)
                }
            }
            var accepted = false
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let s = self.dots.first?.sessions.first, s.activity == .attention else { return }
                    let screen = s.terminal.screenText(maxLines: 14) ?? ""
                    if !accepted, s.canAccept, !self.autoAccept {
                        accepted = true
                        SessionStatus.log("teste: pedido \(s.request.map { "\($0.tool) \($0.mode ?? "-") \($0.summary)" } ?? "-")\n\(screen)")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.acceptNextPermission(nil) }
                    } else if self.autoAccept, s.request != nil {
                        SessionStatus.log("teste: perguntou com aceite automático \(s.request.map { "\($0.tool) \($0.mode ?? "-") \($0.summary)" } ?? "-")\n\(screen)")
                        s.terminal.send(txt: "\u{1b}")
                        s.setActivity(.idle, persist: true, reason: "teste Esc")
                    }
                }
            }
        }
        if args.contains("--test-pins") {  // depuração (com --store): fixa, fecha, reabre e encerra o app; a próxima abertura confere
            func log(_ step: String) {
                let text = dots.map { d in
                    "\(d.name)\(d.pinned ? "*" : ""): " + d.sessions.map {
                        "\($0.handle)\($0.pinned ? "*" : "") \($0.asleep ? "fechada" : "aberta") \($0.conversation?.uuidString.prefix(8) ?? "-") \($0.taskTitle ?? "")"
                    }.joined(separator: " | ")
                }.joined(separator: "\n  ")
                SessionStatus.log("teste: \(step)\n  \(text)")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self, self.dots.count >= 2, self.dots[0].sessions.count >= 2 else { return }
                self.enqueueNotice("Teste do Dot: responda só OK.", to: self.dots[0].sessions[0])
                DispatchQueue.main.asyncAfter(deadline: .now() + 18) {
                    log("antes")
                    self.workflowTogglePin(self.dots[0].sessions[0])
                    self.workflowTogglePin(self.dots[1])
                    self.close(self.dots[0].sessions[0])
                    self.close(self.dots[1].sessions[0])
                    log("fixou e fechou a 1ª sessão e o 2º dot")
                    self.close(self.dots[0].sessions[0])
                    self.close(self.dots[1])
                    log("fechar de novo não tira nada")
                    self.openGlobal(.claude)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 24) {
                    // Return de verdade na sessão fechada: reabre, e a tecla não pode chegar ao terminal novo.
                    self.workflowFocus(self.dots[0].sessions[0])
                    // Sem a janela na frente, o sistema não entrega a tecla e este passo não vale.
                    SessionStatus.log("teste: Return com a janela na frente: \(self.window?.isKeyWindow == true), foco em \(self.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "-")")
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let w = self.window, let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                         windowNumber: w.windowNumber, context: nil, characters: "\r",
                                                                         charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) { NSApp.postEvent(e, atStart: false) }
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 28) {
                    log("reabriu com Return")
                    // Com o canvas sem foco (clique no fundo), reabrir tem de devolver o foco ao cartão.
                    self.close(self.dots[0].sessions[0])
                    self.workflow?.canvas.unfocusAll()
                    SessionStatus.log("teste: canvas sem foco: \(self.workflow?.canvas.nothingFocused == true)")
                    self.dots[0].sessions[0].requestWake(fresh: false)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 34) {
                    log("reabriu a 1ª")
                    SessionStatus.log("teste: canvas sem foco depois de reabrir: \(self.workflow?.canvas.nothingFocused == true)")
                    SessionStatus.log("teste: tela da 1ª:\n" + (self.dots[0].sessions[0].terminal.screenText(maxLines: 30) ?? ""))
                    self.close(self.dots[0].sessions[0])
                    NSApp.terminate(nil)
                }
            }
        }
        if args.contains("--test-esc") {  // depuração: 40 s depois, foca a 3ª sessão e aperta Esc nela (o Dot volta a "parada")
            DispatchQueue.main.asyncAfter(deadline: .now() + 40) { [weak self] in
                guard let self, let w = self.window else { return }
                let ss = self.dots.flatMap(\.sessions)
                guard ss.count >= 3 else { return }
                self.workflowFocus(ss[2])
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: w.windowNumber, context: nil, characters: "\u{1b}",
                                                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { NSApp.postEvent(e, atStart: false) }
                }
            }
        }
        if args.contains("--test-links") {  // depuração: mensagem para uma sessão no meio do trabalho (entra pelo hook)
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self else { return }
                let ss = self.dots.flatMap(\.sessions)
                guard ss.count >= 2 else { return }
                self.connect(ss[0], ss[1])
                self.enqueueNotice("Teste do Dot: rode o comando sleep 4 com a ferramenta Bash, cinco vezes, uma chamada por vez. Depois de cada uma, diga em uma linha se chegou alguma mensagem do Dot. No fim, repita aqui o texto exato da mensagem que chegou, se chegou.", to: ss[1])
                DispatchQueue.main.asyncAfter(deadline: .now() + 14) { [weak self] in
                    guard let self else { return }
                    let r = self.relay(.init(action: .send, to: ss[1].handle, message: "senha do teste: girassol-42"), from: ss[0])
                    SessionStatus.log("teste: dot_send de \(ss[0].handle) -> \(r.isError ? "erro" : "ok"): \(r.text)")
                    let p = self.relay(.init(action: .peers), from: ss[0])
                    SessionStatus.log("teste: dot_peers de \(ss[0].handle):\n\(p.text)")
                    let bad = self.relay(.init(action: .send, to: "nao-existe", message: "oi"), from: ss[0])
                    SessionStatus.log("teste: dot_send para nome errado -> \(bad.text)")
                }
                // Como se o usuário digitasse na 1ª (fora da fila do Dot): o aviso da conexão vai junto, pelo hook.
                DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                    ss[0].terminal.submitPrompt("Teste do Dot: chegou junto deste pedido algum aviso [Dot] sobre uma conexão? Responda em uma linha com o nome da sessão conectada, ou diga que não chegou.")
                }
            }
        }
        if args.contains("--test-delivery") {  // depuração: fila acima do limite de uma entrega e desconectar com a caixa cheia
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self else { return }
                let ss = self.dots.flatMap(\.sessions)
                guard ss.count >= 2 else { return }
                self.connect(ss[0], ss[1])
                self.enqueueNotice("Teste do Dot: rode o comando `sleep 4` seis vezes, uma chamada por vez, e depois `sleep 30` uma vez. No fim, liste as mensagens de outras sessões que chegaram, só com as 12 primeiras letras de cada uma.", to: ss[1])
                var bigSent = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                    bigSent = true
                    for n in 1...3 {
                        let text = "M\(n): " + String(repeating: "x", count: 3990)
                        let r = self.relay(.init(action: .send, to: ss[1].handle, message: text), from: ss[0])
                        SessionStatus.log("teste: M\(n) (\(text.count) letras) -> \(r.text.prefix(60))")
                    }
                }
                var sent = false
                Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
                    MainActor.assumeIsolated {
                        guard !sent, bigSent, ss[1].pendingNotices.isEmpty, ss[1].terminal.screenText(maxLines: 14)?.contains("Bash(sleep 30") == true else { return }
                        sent = true
                        timer.invalidate()
                        _ = self.relay(.init(action: .send, to: ss[1].handle, message: "M4: segredo-staged-77"), from: ss[0])
                        SessionStatus.log("teste: M4 enviada; caixa de entrada existe: \(SessionInbox.exists(ss[1].statusID))")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            SessionStatus.log("teste: antes de desconectar, caixa existe: \(SessionInbox.exists(ss[1].statusID))")
                            self.disconnect(ss[0], ss[1], notify: true)
                            let last = self.linkStore.conversation(ss[0].handle, ss[1].handle).last
                            SessionStatus.log("teste: depois de desconectar, caixa existe: \(SessionInbox.exists(ss[1].statusID)); M4: \(last.map { "\($0.text.prefix(3)) \($0.state)" } ?? "sumiu")")
                        }
                    }
                }
            }
        }
        if let i = args.firstIndex(of: "--zoom-check"), i + 1 < args.count, let zoom = Double(args[i + 1]) {
            // depuração: põe o canvas no zoom dado e registra a escala em que cada terminal desenha
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, let scroll = self.workflow?.scroll else { return }
                scroll.magnification = zoom
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    for s in self.dots.flatMap(\.sessions) {
                        SessionStatus.log("zoom \(scroll.magnification): \(s.handle) desenha em \(s.terminal.layer?.contentsScale ?? 0)x")
                    }
                    self.toggleWorkflow(nil)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        for s in self.dots.flatMap(\.sessions) {
                            SessionStatus.log("fora do canvas: \(s.handle) desenha em \(s.terminal.layer?.contentsScale ?? 0)x")
                        }
                    }
                }
            }
        }
        if args.contains("--conversation-demo") {  // depuração: conversa de exemplo na 1ª ligação, com o painel aberto
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self else { return }
                let ss = self.dots.flatMap(\.sessions)
                guard ss.count >= 2 else { return }
                self.connect(ss[0], ss[1])
                let (a, b) = (ss[0].handle, ss[1].handle)
                let now = Date()
                for (i, m) in [(a, b, "Terminei a migração do banco. Pode rodar os testes de integração e me dizer se algo quebrou?", LinkMessage.State.prompt),
                               (b, a, "Rodei: 2 falhas em pedidos_test.swift, os dois esperando a coluna antiga \"status\". Mando o diff?", .context),
                               (a, b, "Manda sim, e não mexe no schema, só nos testes.", .queued)].enumerated() {
                    self.linkStore.append(LinkMessage(id: UUID(), from: m.0, to: m.1, text: m.2, date: now.addingTimeInterval(Double(i * 40 - 120)), state: m.3))
                }
                self.linksChanged()
                self.workflow?.canvas.showConversation(0)
                if let i = args.firstIndex(of: "--conversation-demo"), i + 1 < args.count, args[i + 1].hasSuffix(".png") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                        self?.workflow?.canvas.conversation.snapshot(to: URL(fileURLWithPath: args[i + 1]))
                    }
                }
            }
        }
        if args.contains("--connect-first-two") {  // depuração: conecta as duas primeiras sessões
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                guard let self else { return }
                let all = self.dots.flatMap(\.sessions)
                if all.count >= 2 { self.connect(all[0], all[1]) }
            }
        }
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {  // depuração: salva a janela em PNG
            let out = URL(fileURLWithPath: args[i + 1])
            let delay = args.firstIndex(of: "--snapshot-delay").flatMap { Double(args[$0 + 1]) } ?? 4
            if args.contains("--hud") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { [weak self] in
                    guard let self, let d = self.currentDot, let s = d.current else { return }
                    self.hud.flash(dot: d, session: s)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let v = self?.window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: out)
            }
        }
        if CommandLine.arguments.contains("--show-tags") {  // depuração: simula ⌘ segurado
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.sidebar.commandHeld = true }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Teclado

    /// Códigos das teclas 1…9 na fileira de números.
    private static let digitKeyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    /// Atalhos no modelo de abas do navegador: ⌘1…9 vai para a sessão, ⌃1…9 vai para o dot
    /// (por código de tecla, para não depender do layout). Segurar ⌘ ou ⌃ mostra nomes e atalhos dos dots.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])

            if self.search != nil {
                // O campo recebe a edição normal. Atalhos de navegação saem da
                // busca antes de mudar de vista, sem entregar texto ao terminal.
                guard event.type == .keyDown, mods.contains(.command),
                      let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
                if key == "w" || (key == "k" && mods == .command) {
                    self.finishSearch(nil)
                    return nil
                }
                if ["k", "n", "o", "t", "l", "j", "d", "e", "b", "[", "]", "{", "}"].contains(key)
                    || Self.digitKeyCodes.contains(event.keyCode) { self.finishSearch(nil) }
            }
            if event.type == .keyDown, let n = Self.digitKeyCodes.firstIndex(of: event.keyCode) {
                if mods == .command { self.selectSession(at: n); return nil }
                if mods == .control { self.selectDot(at: n); return nil }
            }

            if event.type == .keyDown, event.keyCode == 48, mods.subtracting(.shift) == .control,
               self.isWorkflow, !self.isCovered, let canvas = self.workflow?.canvas {  // ⌃⇥ e ⌃⇧⇥
                self.commandTimer?.invalidate()
                self.sidebar.commandHeld = false
                canvas.releaseOrStep(back: mods.contains(.shift))
                return nil
            }

            if event.type == .flagsChanged && (mods == .command || mods == .control) {
                self.commandTimer?.invalidate()
                self.commandTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
                    self?.sidebar.commandHeld = true
                }
            } else {
                // Qualquer tecla (ex.: Ctrl+C) ou outra combinação esconde as etiquetas.
                self.commandTimer?.invalidate()
                self.sidebar.commandHeld = false
            }
            return event
        }
    }

    // MARK: - Dots e sessões

    private func dot(for directory: URL) -> Dot? {
        let path = directory.standardizedFileURL.path
        return dots.first { $0.directory.standardizedFileURL.path == path }
    }

    /// Abre a pasta como dot; se ela já é um dot, só vai até ele.
    func open(directory: URL, tool: SessionTool = .claude) {
        if let existing = dot(for: directory) { select(existing, feedback: true) } else { addSession(directory: directory, tool: tool) }
    }

    /// Cria uma sessão na pasta, no dot dela (criando o dot se preciso).
    private func addSession(directory: URL, tool: SessionTool = .claude, restoring location: SessionLocation? = nil, picker: Bool = false) {
        let dot = self.dot(for: directory) ?? {
            let d = Dot(directory: directory)
            dots.append(d)
            return d
        }()
        let s = makeSession(in: dot, tool: tool, at: dot.sessions.count, restoring: location)
        if dot.current == nil || location?.selected == true { dot.current = s }
        launch(s, location: location, picker: picker)
        if location == nil {
            workflow?.canvas.focusItem(nil)
            workflow?.canvas.clearNothingFocused()
            select(s, in: dot, feedback: true)
            workflow?.reveal(s)
        }
        // Saindo da tela vazia: volta para o canvas, a vista padrão.
        if started && dots.count == 1 && dot.sessions.count == 1 && !isWorkflow && !isCovered {
            layoutPanels(animated: false)
            enterWorkflow()
        }
    }

    private func launch(_ s: Session, location: SessionLocation?, picker: Bool = false) {
        if location?.asleep == true { s.sleep(conversation: location?.conversation) }
        else { s.start(conversation: location?.conversation, picker: location?.picker ?? picker) }
    }

    /// Monta a sessão com o terminal na tela e tudo ligado, sem iniciar o processo.
    private func makeSession(in dot: Dot, tool: SessionTool, at index: Int, restoring location: SessionLocation?) -> Session {
        let handle = location?.handle.flatMap { candidate in
            !candidate.isEmpty && !candidate.contains("/") && !dots.flatMap(\.sessions).contains { $0.handle == candidate }
                ? candidate : nil
        }
        let s = Session(directory: dot.directory, handle: handle ?? makeHandle(for: dot), tool: tool)
        if let location { s.restore(location) }
        s.canvasFrame = location?.frame.flatMap { $0.size == CanvasStyle.legacyCardSize ? nil : $0 }
        let t = s.terminal
        t.frame = NSRect(x: 12, y: 8, width: content.bounds.width - 18,
                         height: content.bounds.height - 8 - SessionBarView.height)
        t.autoresizingMask = [.width, .height]
        t.isHidden = true
        content.addSubview(t, positioned: .below, relativeTo: hud)

        s.onChange = { [weak self] session in
            self?.workflow?.canvas.titleChanged(session)
            self?.sessionBar.titleChanged(session)
            self?.updateSearch()
        }
        s.onIdentity = { [weak self] session, clientReplaced in
            guard let self, !self.closing else { return }
            if clientReplaced {
                // Não entregar ao novo cliente mensagens destinadas ao anterior.
                for link in self.connections where link.involves(session) {
                    self.disconnect(link.a, link.b, notify: false)
                }
                self.dropPending(of: session)
                self.refresh()
            }
            self.save()
        }
        s.terminal.onClick = { [weak self, weak s] in
            guard let self, let s, s !== self.currentSession else { return }
            self.workflowFocus(s)
        }
        s.onExit = { [weak self] s in self?.retire(s) }
        s.onWake = { [weak self] s, fresh in self?.wake(s, fresh: fresh) }
        s.onInboxTaken = { [weak self] s, ids in self?.inboxTaken(s, ids) }
        s.onAutoAccepted = { [weak self] s, r in
            guard let self else { return }
            let what = r.summary.isEmpty ? r.toolName : r.summary
            self.lastAutoAccepted = "\(what) em \(s.handle)"
            SessionStatus.log("\(s.handle): aceito sozinho: \(r.tool) \(what)")
            self.updatePendingBar()
        }
        // Cliente fechado: novas mensagens são recusadas com o motivo. A fila fica: se for só o editor do prompt
        // (Ctrl+G), o mesmo cliente volta e recebe; se outro cliente abrir, `onIdentity` desconecta e descarta.
        s.onClientChange = { [weak self] _ in
            NotificationCenter.default.post(name: LinkStore.didChange, object: self)
            self?.workflow?.canvas.updateWires()
        }
        s.onActivity = { [weak self] s in
            guard let self else { return }
            // Terminou ou parou: o que estava na fila pode entrar agora.
            if !s.pendingNotices.isEmpty { self.deliverNotices() }
            self.workflow?.canvas.activityChanged(s)
            self.updatePendingBar()
            self.sessionBar.titleChanged(s)
            self.sidebar.reload(dots: self.dots, current: self.currentDot)
            self.updateSearch()
        }
        s.bridge.receive = { [weak self, weak s] request in
            guard let self, let s else { return .failure("Sessão encerrada.") }
            return self.relay(request, from: s)
        }
        s.onMessage = { [weak self] s, to in
            guard let self, let other = self.dots.flatMap(\.sessions).first(where: { $0.handle == to }) else { return }
            self.workflow?.canvas.flashConnection(from: s, to: other)
        }
        s.onAttention = { [weak self] s in
            guard let self else { return }
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
            guard !s.needsAttention, s !== self.currentSession || self.window?.isKeyWindow != true else { return }
            s.needsAttention = true
            self.sidebar.reload(dots: self.dots, current: self.currentDot)
            self.sessionBar.titleChanged(s)
        }
        dot.sessions.insert(s, at: index)
        return s
    }

    /// Nome curto e único: pasta em minúsculas sem acentos/espaços + número (`dot-1`, `meu-app-2`).
    private func makeHandle(for dot: Dot) -> String {
        let base = dot.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .reduce(into: "") { acc, ch in if !(ch == "-" && acc.last == "-") { acc.append(ch) } }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let taken = Set(dots.flatMap(\.sessions).map(\.handle))
        var h: String
        repeat {
            h = "\(base.isEmpty ? "dot" : base)-\(dot.nextHandleNumber)"
            dot.nextHandleNumber += 1
        } while taken.contains(h)
        return h
    }

    func select(_ dot: Dot, feedback: Bool = false) {
        if let s = dot.current ?? dot.sessions.first { select(s, in: dot, feedback: feedback) }
    }

    /// `feedback`: mostra o aviso de troca (atalhos e lateral; cliques na barra já são visíveis).
    func select(_ session: Session, in dot: Dot, feedback: Bool = false) {
        if feedback {
            workflow?.canvas.focusItem(nil)
            workflow?.canvas.clearNothingFocused()
        }
        let changed = session !== currentSession
        currentDot = dot
        dot.current = session
        session.needsAttention = false
        session.acknowledge()
        if !isWorkflow {
            for d in dots { for s in d.sessions { s.terminal.isHidden = (s !== session) } }
        }
        if changed && !isWorkflow && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            session.terminal.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                session.terminal.animator().alphaValue = 1
            }
            if feedback { hud.flash(dot: dot, session: session) }
        }
        if isWorkflow && feedback { workflow?.reveal(session) }
        if feedback { uncover() }
        // Com um arquivo ou página em foco, uma troca que a pessoa não pediu não leva o teclado para a sessão.
        if search == nil, !isBoard, workflow?.canvas.focusedItem == nil { window?.makeFirstResponder(session.terminal) }
        let previewChanged = syncPreview()
        refresh()
        save()
        if previewChanged { layoutPanels(animated: false) }
    }

    private func selectSession(at index: Int) {
        guard let d = currentDot, d.sessions.indices.contains(index) else { NSSound.beep(); return }
        select(d.sessions[index], in: d, feedback: true)
    }

    private func selectDot(at index: Int) {
        if dots.indices.contains(index) { select(dots[index], feedback: true) } else { NSSound.beep() }
    }

    /// Fecha as sessões do dot. As fixas (ou, num dot fixo sem nenhuma, a atual) ficam guardadas, e o dot com elas.
    func close(_ dot: Dot) {
        guard dot.sessions.contains(where: dot.canClose) else { NSSound.beep(); return }
        workflow?.canvas.focusItem(nil)
        var kept = dot.sessions.filter(\.pinned)
        if dot.pinned, kept.isEmpty, let s = dot.current ?? dot.sessions.first { kept = [s] }
        for s in dot.sessions where !kept.contains(where: { $0 === s }) {
            s.stop()
            remove(s)
        }
        for s in kept where !s.asleep { putToSleep(s) }
    }

    func close(_ session: Session) {
        guard dot(of: session)?.canClose(session) == true else { NSSound.beep(); return }
        session.stop()
        retire(session)
    }

    private func dot(of session: Session) -> Dot? { dots.first { $0.sessions.contains { $0 === session } } }

    /// O processo acabou (fechada pelo usuário ou sozinha): sai do dot, ou fica guardada se for fixa.
    private func retire(_ session: Session) {
        guard !closing, let dot = dot(of: session) else { return }
        if dot.keeps(session) && !session.asleep { putToSleep(session) } else { remove(session) }
    }

    /// Fecha sem tirar do lugar: mesmo nome, posição e conversa, prontos para reabrir.
    private func putToSleep(_ session: Session) {
        for c in connections where c.involves(session) { disconnect(c.a, c.b, notify: true) }
        dropPending(of: session)
        session.stop()
        var location = session.location(selected: false)
        location.asleep = true
        replace(session, with: location)
    }

    /// Reabre uma sessão guardada, na mesma conversa ou (`fresh`) numa nova.
    @discardableResult
    private func wake(_ session: Session, fresh: Bool) -> Session? {
        guard session.asleep else { return session }
        var location = session.location(selected: false)
        location.asleep = nil
        if fresh {
            location.conversation = nil
            location.picker = false
            location.title = nil
        }
        return replace(session, with: location, focus: true)
    }

    /// Troca a sessão por outra no mesmo lugar do dot e do canvas.
    @discardableResult
    private func replace(_ old: Session, with location: SessionLocation, focus: Bool = false) -> Session? {
        guard let dot = dot(of: old), let i = dot.sessions.firstIndex(where: { $0 === old }) else { return nil }
        let wasShown = old === currentSession
        old.stop()  // a guardada não tem processo, mas tem a porta local aberta
        old.terminal.removeFromSuperview()
        dot.sessions.remove(at: i)
        let s = makeSession(in: dot, tool: location.tool, at: i, restoring: location)
        if dot.current === old { dot.current = s }
        if focus {  // o clique no fundo ou numa página tinha tirado o foco das sessões
            workflow?.canvas.focusItem(nil)
            workflow?.canvas.clearNothingFocused()
        }
        // O cartão dá o tamanho certo ao terminal antes de o processo nascer.
        if wasShown || focus { select(s, in: dot) } else { refresh() }
        workflow?.layoutSubtreeIfNeeded()
        launch(s, location: location)
        refresh()
        save()
        return s
    }

    func workflowAccept(_ session: Session) { accept(session) }

    func workflowTogglePin(_ session: Session) {
        session.pinned.toggle()
        refresh()
        save()
    }

    func workflowTogglePin(_ dot: Dot) {
        dot.pinned.toggle()
        refresh()
        save()
    }

    private func remove(_ session: Session) {
        guard !closing,
              let di = dots.firstIndex(where: { $0.sessions.contains { $0 === session } }) else { return }
        let dot = dots[di]
        let si = dot.sessions.firstIndex { $0 === session }!
        for c in connections where c.involves(session) { disconnect(c.a, c.b, notify: true) }
        dropPending(of: session)
        session.terminal.removeFromSuperview()
        dot.sessions.remove(at: si)
        // Quem está escrevendo num arquivo ou riscando a lousa quando a sessão acaba continua ali.
        let moving = workflow?.canvas.focusedItem == nil && !isBoard

        if dot.sessions.isEmpty {
            dots.remove(at: di)
            closeFiles(of: dot)
            if dots.isEmpty {
                currentDot = nil
                dot.current = nil
                preview.stop()
                // Sem fechar a janela: a tela vazia diz o que fazer.
                Settings.openSessions = []
                if isWorkflow { exitWorkflow() }
                if isBrain { exitBrain() }
                if localhostOpen { closeLocalhost(animated: false) }
                refresh()
                layoutPanels(animated: false)
                return
            }
            if currentDot === dot { select(dots[min(di, dots.count - 1)], feedback: moving) } else { refresh() }
        } else {
            if dot.current === session { dot.current = dot.sessions[min(si, dot.sessions.count - 1)] }
            if currentDot === dot, let s = dot.current { select(s, in: dot, feedback: moving) } else { refresh() }
        }
        save()
    }

    private func refresh() {
        emptyState.isHidden = !dots.isEmpty || isCovered
        if dots.isEmpty {
            emptyState.setRecent(Settings.lastDirectory)
            if search == nil && !isCovered { window?.makeFirstResponder(nil) }
            window?.title = "Dot"
            window?.representedURL = nil
        }
        updateSearch()
        sidebar.reload(dots: dots, current: currentDot)
        sessionBar.reload(dot: currentDot)
        explorer.tool = currentSession?.tool ?? .claude
        localhost.tool = currentSession?.tool
        sidebar.brainOn = isBrain
        sidebar.boardOn = isBoard
        sidebar.localhostOn = localhostOpen
        if localhostOpen {
            localhost.projects = dots.map { ($0.name, $0.directory) }
            localhost.currentDirectory = currentDot?.directory
        }
        Brain.ensureProjectNotes(dots.filter { !$0.isGlobal }.map { ($0.name, $0.directory.path) })
        workflow?.reload()
        updatePendingBar()
        if explorerVisible, let d = currentDot { explorer.show(tree: d.tree, title: d.name) }
        if let d = currentDot {
            window?.title = d.name
            window?.representedURL = d.directory
        }
    }

    private func save() {
        Settings.openSessions = dots.flatMap { dot in
            dot.sessions.map { $0.location(selected: $0 === currentSession) }
        }
        Settings.pinnedDots = dots.filter(\.pinned).map(\.directory.path)
        if let d = currentDot, !d.isGlobal { Settings.lastDirectory = d.directory }
    }

    // MARK: - Busca e navegação

    @objc func toggleSearch(_ sender: Any?) {
        if search != nil { finishSearch(nil); return }
        guard let window, let root = window.contentView else { return }
        commandTimer?.invalidate()
        sidebar.commandHeld = false
        let text = window.firstResponder as? NSTextView
        previousRange = text?.selectedRange()
        if let text, text.isFieldEditor {
            previousResponder = text.delegate as? NSResponder
        } else {
            previousResponder = window.firstResponder
        }
        let view = QuickSearch(frame: root.bounds)
        search = view
        view.onFinish = { [weak self] result in self?.finishSearch(result) }
        root.addSubview(view)
        updateSearch()
        view.layoutSubtreeIfNeeded()
        view.focus()
    }

    private func updateSearch() {
        guard let search else { return }
        search.update(SearchResult.items(dots: dots, current: currentSession, canvas: isWorkflow, brain: isBrain, board: isBoard,
                                         explorer: sidebar.explorerOpen, localhost: localhostOpen))
    }

    private func finishSearch(_ result: SearchResult.Destination?) {
        guard let search else { return }
        window?.makeFirstResponder(nil)
        search.removeFromSuperview()
        self.search = nil
        if let view = previousResponder as? NSView, view.window === window, !view.isHiddenOrHasHiddenAncestor {
            window?.makeFirstResponder(view)
            if let range = previousRange, let text = window?.firstResponder as? NSTextView,
               NSMaxRange(range) <= (text.textStorage?.length ?? 0) { text.setSelectedRange(range) }
        } else if isBoard { focusCurrent() } else if let session = currentSession { window?.makeFirstResponder(session.terminal) }
        previousResponder = nil
        previousRange = nil
        guard let result else { return }
        switch result {
        case .session(let handle):
            if let session = dots.flatMap(\.sessions).first(where: { $0.handle == handle }) { jump(to: session) }
        case .newDot: newDot(nil)
        case .createProject: createProject(nil)
        case .globalClaude: openGlobal(.claude)
        case .globalCodex: openGlobal(.codex)
        case .claude: newSession(nil)
        case .codex: newCodexSession(nil)
        case .resumeClaude: resumeClaude(nil)
        case .resumeCodex: resumeCodex(nil)
        case .explorer: toggleExplorer(nil)
        case .brain: toggleBrain(nil)
        case .board: toggleBoard(nil)
        case .localhost: toggleLocalhost(nil)
        case .canvas: toggleWorkflow(nil)
        case .finder: revealInFinder(nil)
        }
    }

    private func jump(to session: Session) {
        guard let dot = dots.first(where: { $0.sessions.contains { $0 === session } }) else { return }
        uncover()
        if let workflow {
            workflow.focusSession(session)
        } else {
            select(session, in: dot, feedback: true)
        }
    }

    // MARK: - Pedidos de permissão

    /// Barra do alto: o próximo pedido, com "Aceitar" e "Ver". No canvas fica na altura das ações; com a sessão
    /// expandida, logo abaixo da barra de sessões.
    func updatePendingBar() {
        pendingBar.update(sessions: dots.flatMap(\.sessions), current: currentSession, canvas: isWorkflow && !isCovered,
                          autoAccept: autoAccept, lastAuto: lastAutoAccepted)
        layoutPendingBar()
    }

    private func layoutPendingBar() {
        guard !pendingBar.isHidden else { return }
        let b = content.bounds
        let h = PendingBar.height
        guard let workflow, !isCovered else {
            // Sessão expandida: no centro, logo abaixo da barra de sessões. Brain e lousa: abaixo da barra do canto.
            let width = pendingBar.fittingWidth(limit: min(640, b.width - 28))
            let top = isCovered ? b.height - 56 : b.height - SessionBarView.height - 8
            pendingBar.frame = NSRect(x: ((b.width - width) / 2).rounded(), y: top - h, width: width, height: h)
            return
        }
        // Canvas: na linha das ações do alto, no centro da janela se couber, senão no espaço livre antes delas.
        workflow.layoutSubtreeIfNeeded()
        let right = workflow.actionsMinX - 10
        let width = pendingBar.fittingWidth(limit: min(640, right - 14))
        var x = ((b.width - width) / 2).rounded()
        if x + width > right { x = max(14, ((14 + right - width) / 2).rounded()) }
        if width < 300 {  // janela estreita: desce uma linha, no centro
            let w = pendingBar.fittingWidth(limit: b.width - 28)
            pendingBar.frame = NSRect(x: ((b.width - w) / 2).rounded(), y: b.height - 12 - h - 44, width: w, height: h)
            return
        }
        pendingBar.frame = NSRect(x: x, y: b.height - 12 - h, width: width, height: h)
    }

    /// Aceita o pedido de permissão da sessão (a tecla "1" no diálogo do Claude Code).
    func accept(_ session: Session) {
        guard session.canAccept else { NSSound.beep(); return }
        SessionStatus.log("\(session.handle): aceito pelo botão: \(session.request?.tool ?? "") \(session.request?.summary ?? "")")
        if !session.acceptPermission() {
            // O diálogo na tela não é o do pedido (ou ainda não apareceu): melhor o usuário ver antes de aceitar.
            SessionStatus.log("\(session.handle): diálogo não bate com o pedido; leva até a sessão")
            jump(to: session)
        }
        updatePendingBar()
    }

    /// ⌥⌘↩: aceita o pedido da sessão atual ou, sem pedido nela, o próximo da lista.
    @objc func acceptNextPermission(_ sender: Any?) {
        let all = dots.flatMap(\.sessions)
        guard let s = [currentSession].compactMap({ $0 }).first(where: \.canAccept) ?? all.first(where: \.canAccept) else {
            NSSound.beep(); return
        }
        accept(s)
    }

    /// Liga ou desliga o aceite automático (só desta instância do Dot; o hook olha a bandeira na pasta dela).
    @objc func toggleAutoAccept(_ sender: Any?) {
        autoAccept.toggle()
        SessionStatus.setAutoAccept(autoAccept)
        if !autoAccept { lastAutoAccepted = nil }
        SessionStatus.log("aceite automático \(autoAccept ? "ligado" : "desligado")")
        updatePendingBar()
    }

    @objc func nextPending(_ sender: Any?) {
        let all = dots.flatMap(\.sessions)
        let start = currentSession.flatMap { all.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        let ordered = all.dropFirst(start) + all.prefix(start)
        if let next = ordered.first(where: { $0.activity == .attention }) ?? ordered.first(where: { $0.activity == .ready }) {
            jump(to: next)
        } else { toggleSearch(nil) }
    }

    // MARK: - Ações (menu e lateral)

    @objc func newDot(_ sender: Any?) {
        guard let project = FolderPicker.chooseProject(startingAt: projectsFolder) else { return }
        open(directory: project.directory, tool: project.tool)
    }

    /// Onde procurar e criar projetos: ao lado do atual.
    private var projectsFolder: URL? {
        currentDot.flatMap { $0.isGlobal ? nil : $0.directory.deletingLastPathComponent() }
    }

    @objc func createProject(_ sender: Any?) {
        guard let project = ProjectCreator.choose(startingAt: projectsFolder) else { return }
        do { try ProjectCreator.create(project.directory) } catch {
            NSAlert(error: error).runModal()
            return
        }
        open(directory: project.directory, tool: project.tool)
    }

    /// Sessão sem projeto: roda na pasta pessoal, no dot Global.
    func openGlobal(_ tool: SessionTool) { addSession(directory: Dot.home, tool: tool) }
    @objc func newGlobalSession(_ sender: Any?) { openGlobal(.claude) }
    @objc func newGlobalCodexSession(_ sender: Any?) { openGlobal(.codex) }

    @objc func togglePinnedSession(_ sender: Any?) { if let s = currentSession { workflowTogglePin(s) } }
    @objc func togglePinnedDot(_ sender: Any?) { if let d = currentDot { workflowTogglePin(d) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let focused = isCovered ? nil : workflow?.canvas.focusedItem
        switch item.action {
        case #selector(closeSession(_:)):
            if isBoard { item.title = "Fechar lousa"; return true }
            item.title = focused is BrainMap ? "Fechar Brain no canvas" : focused is OpenFile ? "Fechar arquivo" : focused != nil ? "Fechar página" : "Fechar sessão"
            return focused != nil || currentSession != nil
        case #selector(closePreview(_:)):
            return focused is OpenFile || currentDot?.previewURL != nil
        case #selector(togglePinnedSession(_:)):
            item.title = currentSession?.pinned == true ? "Desafixar sessão" : "Fixar sessão"
            return currentSession != nil
        case #selector(toggleAutoAccept(_:)):
            item.state = autoAccept ? .on : .off
            return true
        case #selector(acceptNextPermission(_:)):
            return dots.contains { $0.sessions.contains(where: \.canAccept) }
        case #selector(togglePinnedDot(_:)):
            item.title = currentDot?.pinned == true ? "Desafixar dot" : "Fixar dot"
            return currentDot != nil
        case #selector(biggerFont(_:)):
            item.title = isBoard ? "Aproximar" : "Aumentar fonte"
            return true
        case #selector(smallerFont(_:)):
            item.title = isBoard ? "Afastar" : "Diminuir fonte"
            return true
        case #selector(resetFont(_:)):
            item.title = isBoard ? "Zoom de 100%" : "Tamanho padrão"
            return true
        default: return true
        }
    }

    @objc func newSession(_ sender: Any?) { createSession(.claude) }
    @objc func newCodexSession(_ sender: Any?) { createSession(.codex) }

    @objc func resumeClaude(_ sender: Any?) { createSession(.claude, picker: true) }
    @objc func resumeCodex(_ sender: Any?) { createSession(.codex, picker: true) }

    private func createSession(_ tool: SessionTool, picker: Bool = false) {
        guard let directory = currentDot?.directory ?? FolderPicker.choose(startingAt: nil) else { return }
        addSession(directory: directory, tool: tool, picker: picker)
    }

    /// ⌘W: a lousa aberta, o arquivo ou a página em foco; sem nenhum, a sessão.
    @objc func closeSession(_ sender: Any?) {
        if isBoard { exitBoard(); return }
        if let canvas = workflow?.canvas, !isBrain, let item = canvas.focusedItem { canvas.closeItem(item); return }
        if let s = currentSession { close(s) }
    }

    @objc func closeDot(_ sender: Any?) {
        if let d = currentDot { close(d) }
    }

    // MARK: - Explorador de arquivos

    /// Abrir um painel à direita numa janela estreita fecha o explorador, para o terminal não ficar espremido.
    /// (Abrir o explorador de propósito com ⌘B continua valendo.)
    private func makeRoom(forRightPanel width: CGFloat) {
        guard explorerVisible, let w = window?.contentView?.bounds.width else { return }
        if w - SidebarView.width - FileExplorerView.width - width < Self.comfortableTerminalWidth {
            explorerVisible = false
            refresh()
        }
    }

    @objc func toggleExplorer(_ sender: Any?) {
        guard !dots.isEmpty else { return }
        let opening = !sidebar.explorerOpen
        if opening, let width = window?.contentView?.bounds.width {
            let space = width - SidebarView.width - FileExplorerView.width
            if localhostOpen && space < LocalhostView.minWidth { closeLocalhost(animated: false) }
            if currentDot?.previewURL != nil && space < PreviewView.minWidth { closePreview(nil) }
        }
        explorerVisible = opening
        Settings.explorerVisible = explorerVisible
        refresh()
        layoutPanels(animated: true)
    }

    /// Explorador entra deslizando por trás da lateral; a pré-visualização entra pela direita;
    /// o terminal fica com o espaço do meio.
    private func layoutPanels(animated: Bool) {
        guard let root = window?.contentView else { return }
        let w = root.bounds.width, h = root.bounds.height
        let showPreview = currentDot?.previewURL != nil && !isCovered && !localhostOpen
        let rightMinimum = showPreview ? PreviewView.minWidth : (localhostOpen ? LocalhostView.minWidth : 0)
        let showExplorer = explorerVisible && !dots.isEmpty && w >= SidebarView.width + FileExplorerView.width + rightMinimum
        let left = SidebarView.width + (showExplorer ? FileExplorerView.width : 0)
        let available = w - left
        // Encolher a janela não muda a largura escolhida pelo usuário.
        let previewWidth = min(available, max(self.previewWidth, PreviewView.minWidth), max(PreviewView.minWidth, available - Self.minTerminalWidth))
        let localhostWidth = min(available, max(self.localhostWidth, LocalhostView.minWidth), max(LocalhostView.minWidth, available - Self.minTerminalWidth))
        sidebar.explorerOpen = showExplorer
        let pw = showPreview ? previewWidth : (localhostOpen ? localhostWidth : 0)
        let lFrame = NSRect(x: localhostOpen ? w - localhostWidth : w, y: 0, width: localhostWidth, height: h)
        if localhostOpen { localhost.isHidden = false }

        let exFrame = NSRect(x: showExplorer ? SidebarView.width : SidebarView.width - FileExplorerView.width,
                             y: 0, width: FileExplorerView.width, height: h)
        // Na janela estreita o painel cobre parte do conteúdo sem esmagar o terminal.
        let contentWidth = min(w - SidebarView.width, max(Self.minTerminalWidth, available - pw))
        let cFrame = NSRect(x: min(left, w - contentWidth), y: 0, width: contentWidth, height: h)
        let pFrame = NSRect(x: showPreview ? w - pw : w, y: 0, width: previewWidth, height: h)
        board?.covered = (max(0, left - cFrame.minX), max(0, cFrame.maxX - (w - pw)))
        if showExplorer { explorer.isHidden = false }
        if showPreview { preview.isHidden = false }
        let done = { [weak self] in
            guard let self else { return }
            if self.explorer.frame.maxX <= SidebarView.width { self.explorer.isHidden = true }
            if self.currentDot?.previewURL == nil || self.localhostOpen { self.preview.isHidden = true }
            if !self.localhostOpen { self.localhost.isHidden = true }
        }
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                explorer.animator().frame = exFrame
                content.animator().frame = cFrame
                preview.animator().frame = pFrame
                localhost.animator().frame = lFrame
            }, completionHandler: done)
        } else {
            explorer.frame = exFrame
            content.frame = cFrame
            preview.frame = pFrame
            localhost.frame = lFrame
            done()
        }
        layoutPendingBar()
    }

    // MARK: - Localhost

    /// ⌥⌘E no workflow: solta a sessão em foco e passa o teclado para o canvas (setas, Return, zoom).
    @objc func navigateCanvas(_ sender: Any?) {
        guard !dots.isEmpty else { return }
        uncover()
        if !isWorkflow { enterWorkflow() }
        DispatchQueue.main.async { [weak self] in self?.workflow?.canvas.unfocusAll() }
    }

    /// Botão da lateral (ou o menu, com a versão já baixada). Pergunta antes: reabrir encerra o que roda nos terminais.
    @objc func installUpdate(_ sender: Any?) {
        guard let window, window.attachedSheet == nil, let update = Updater.shared.update else { return }
        guard update.install != nil else { Updater.shared.install(); return }
        let working = dots.flatMap(\.sessions).filter { $0.activity == .working }.count
        let a = NSAlert()
        a.messageText = "Atualizar para o Dot \(update.version)?"
        a.informativeText = [
            update.notes,
            "O Dot fecha e abre de novo. As conversas voltam; o que estiver rodando nos terminais é encerrado.",
            working == 0 ? "" : working == 1 ? "1 sessão está trabalhando e será interrompida." : "\(working) sessões estão trabalhando e serão interrompidas.",
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
        a.addButton(withTitle: "Atualizar e reabrir")
        a.addButton(withTitle: "Depois")
        a.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { Updater.shared.install() } }
    }

    @objc func toggleCanvasHaptics(_ sender: NSMenuItem) {
        Settings.canvasHaptics.toggle()
        sender.state = Settings.canvasHaptics ? .on : .off
    }

    @objc func toggleLocalhost(_ sender: Any?) {
        localhostOpen ? closeLocalhost() : openLocalhost()
    }

    private func openLocalhost() {
        if currentDot?.previewURL != nil { closePreview(nil) }
        makeRoom(forRightPanel: localhostWidth)
        localhostOpen = true
        localhost.projects = dots.map { ($0.name, $0.directory) }
        localhost.currentDirectory = currentDot?.directory
        localhost.start()
        refresh()
        layoutPanels(animated: true)
    }

    func closeLocalhost(animated: Bool = true) {
        guard localhostOpen else { return }
        localhostOpen = false
        localhost.stop()
        refresh()
        layoutPanels(animated: animated)
        if !isBrain { focusCurrent() }
    }

    /// O teclado volta para o que está em foco: a lousa, o arquivo ou a página do canvas, ou a sessão atual.
    private func focusCurrent() {
        if isBoard { window?.makeFirstResponder(board?.canvas) }
        else if let canvas = workflow?.canvas, let item = canvas.focusedItem { canvas.focusItem(item) }
        else if let s = currentSession { window?.makeFirstResponder(s.terminal) }
    }


    /// Escreve o pedido na sessão atual assim que ela estiver livre.
    private func askToRunProject() {
        guard let s = currentSession.flatMap({ wake($0, fresh: false) }) else { NSSound.beep(); return }
        enqueueNotice("Rode o servidor de desenvolvimento deste projeto em segundo plano (sem travar esta conversa) e me diga em qual porta do localhost ele ficou.", to: s)
        uncover()
        window?.makeFirstResponder(s.terminal)
    }

    // MARK: - Pré-visualização

    /// Abre o arquivo para ler e editar: um cartão no canvas ou, com a sessão expandida, o painel ao lado dela.
    func showPreview(_ source: URL) {
        let url = source.standardizedFileURL
        guard let current = currentDot else { return }
        uncover()
        if let canvas = workflow?.canvas {
            let owner = dots.filter { Dot.contains(url.path, in: $0.directory) }.max { $0.directory.path.count < $1.directory.path.count }
            canvas.openFile(url, near: owner ?? current)
            return
        }
        if localhostOpen { closeLocalhost(animated: false) }
        let wasOpen = current.previewURL != nil
        if !wasOpen { makeRoom(forRightPanel: previewWidth) }
        current.previewURL = url
        _ = syncPreview()
        layoutPanels(animated: !wasOpen)
    }

    func workflowOpenFile(_ url: URL) { showPreview(url) }

    private func testFile(_ url: URL) {
        func disk() -> String { ((try? String(contentsOf: url, encoding: .utf8)) ?? "-").prefix(40).replacingOccurrences(of: "\n", with: "⏎") }
        func log(_ step: String) {
            let file = OpenFile.files.first { $0.url == url }
            let shown = file.map { $0.file.content.testText.prefix(40).replacingOccurrences(of: "\n", with: "⏎") } ?? "-"
            SessionStatus.log("teste: \(step): na tela «\(shown)», no disco «\(disk())», \(file?.file.content.status ?? "fechado"), cartão \(file.map { "\($0.card.frame)" } ?? "-"), teclado em \(window?.firstResponder.map { String(describing: type(of: $0)) } ?? "-"), sessões \(dots.flatMap(\.sessions).count)")
        }
        func key(_ text: String, _ code: UInt16, _ mods: NSEvent.ModifierFlags = []) {
            SessionStatus.log("teste: janela na frente \(window?.isKeyWindow == true)")
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let w = window, let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: w.windowNumber, context: nil, characters: text,
                                                            charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            }
        }
        let content = { OpenFile.files.first { $0.url == url }?.file.content }
        let steps: [(String, () -> Void)] = [
            ("abriu", { self.showPreview(url) }),
            ("editou", { content()?.testInsert("EDITADO ", at: 0) }),
            ("mudou por fora", { try? ("FORA\n" + ((try? String(contentsOf: url, encoding: .utf8)) ?? "")).write(to: url, atomically: true, encoding: .utf8) }),
            ("os dois ao mesmo tempo", {
                content()?.testInsert("MEU ", at: 0)
                try? ("OUTRO\n" + ((try? String(contentsOf: url, encoding: .utf8)) ?? "")).write(to: url, atomically: true, encoding: .utf8)
            }),
            ("⌘W com conflito não fecha", { self.closeSession(nil) }),
            ("ficou com a do disco", { content()?.testBanner(keep: false) }),
            // Teclas de verdade, pelo caminho do sistema: só valem com a janela na frente.
            ("tecla x", { key("x", 7) }),
            ("tecla ⌘Z", { key("z", 6, .command) }),
            ("a sessão atual acabou com o teclado no arquivo", { if let s = self.currentSession { self.close(s) } }),
            ("tecla y, depois da sessão", { key("y", 16) }),
            ("tecla ⌘W", { key("w", 13, .command) }),
        ]
        for (i, step) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5 + Double(i) * 2) {
                step.1()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { log(step.0) }
            }
        }
    }

    @objc func closePreview(_ sender: Any?) {
        if !isBoard, let canvas = workflow?.canvas, let file = canvas.focusedItem as? OpenFile { canvas.closeItem(file); return }
        guard let d = currentDot, d.previewURL != nil else { return }
        guard preview.flush() else { NSSound.beep(); return }
        d.previewURL = nil
        layoutPanels(animated: true)
        preview.stop()
        if !isBoard, let t = currentSession?.terminal { window?.makeFirstResponder(t) }
    }

    /// O dot saiu: os arquivos dele também. Fica o que tem edição sem salvar e, se ainda há outro dot, o que está em foco
    /// (a sessão acabou sozinha com a pessoa escrevendo nele).
    private func closeFiles(of dot: Dot) {
        for file in OpenFile.files where file.dot === dot && (dots.isEmpty || !file.card.focused) {
            if let canvas = workflow?.canvas { canvas.closeItem(file) }
            else if file.close() { CanvasItem.open.removeAll { $0 === file } }
        }
    }

    /// De volta ao canvas, o arquivo aberto no painel de cada dot vira um cartão ao lado dele.
    private func movePreviewsToCanvas() {
        guard let canvas = workflow?.canvas, dots.contains(where: { $0.previewURL != nil }) else { return }
        preview.stop()
        for d in dots {
            guard let url = d.previewURL else { continue }
            d.previewURL = nil
            canvas.openFile(url, near: d, focus: false)
        }
        layoutPanels(animated: false)
    }

    /// Mostra no painel o arquivo do dot atual. Devolve true se o painel abriu ou fechou.
    private func syncPreview() -> Bool {
        let want = currentDot?.previewURL
        let wasShown = preview.url != nil
        if let want {
            if preview.url != want { preview.show(want, base: currentDot?.directory) }
        } else if wasShown {
            preview.stop()
        }
        return wasShown != (want != nil)
    }

    // MARK: - Modo workflow

    @objc func toggleWorkflow(_ sender: Any?) {
        uncover()
        guard !dots.isEmpty else { return }
        isWorkflow ? exitWorkflow() : enterWorkflow()
    }

    // MARK: - Brain

    @objc func toggleBrain(_ sender: Any?) {
        isBrain ? exitBrain() : enterBrain()
    }

    func workflowBrain(_ note: URL?) {
        if !isBrain { enterBrain() }
        if let note { brain?.open(note) }
    }

    /// Volta às sessões, se o brain ou a lousa estiver na frente.
    private func uncover() {
        if isBrain { exitBrain() }
        if isBoard { exitBoard() }
    }

    private func enterBrain() {
        if isBoard { exitBoard() }
        BrainMap.current?.map.isHidden = true
        if currentDot?.previewURL != nil { closePreview(nil) }
        let b = BrainView(frame: content.bounds)
        b.autoresizingMask = [.width, .height]
        b.host = self
        content.addSubview(b, positioned: .below, relativeTo: hud)
        brain = b
        sessionBar.isHidden = true
        b.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            b.animator().alphaValue = 1
        }
        window?.makeFirstResponder(b.graph)
        refresh()
    }

    private func exitBrain() {
        guard let b = brain else { return }
        b.closeEditor()
        b.removeFromSuperview()
        brain = nil
        BrainMap.current?.map.isHidden = false
        sessionBar.isHidden = isWorkflow
        focusCurrent()
        refresh()
    }

    // MARK: - Lousa

    @objc func toggleBoard(_ sender: Any?) {
        isBoard ? exitBoard() : enterBoard()
    }

    private func enterBoard() {
        guard !isBoard else { return }
        if isBrain { exitBrain() }
        BrainMap.current?.map.isHidden = true
        if currentDot?.previewURL != nil { closePreview(nil) }
        // Na janela estreita os painéis cobririam a barra de ferramentas.
        if let width = window?.contentView?.bounds.width {
            if explorerVisible, width - SidebarView.width - FileExplorerView.width - (localhostOpen ? LocalhostView.minWidth : 0) < Self.minTerminalWidth {
                explorerVisible = false
            }
            if localhostOpen, width - SidebarView.width - LocalhostView.minWidth < Self.minTerminalWidth { closeLocalhost(animated: false) }
            layoutPanels(animated: false)
        }
        let b = board ?? BoardView(frame: content.bounds, file: BoardView.file(arguments: CommandLine.arguments))
        board = b
        b.frame = content.bounds
        defer { layoutPanels(animated: false) }  // diz à lousa o que os painéis cobrem
        b.autoresizingMask = [.width, .height]
        content.addSubview(b, positioned: .below, relativeTo: hud)
        sessionBar.isHidden = true
        b.alphaValue = 0
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
            b.animator().alphaValue = 1
        }
        window?.makeFirstResponder(b.canvas)
        refresh()
    }

    /// Clica e arrasta pelos pontos (contados do alto da lousa). Vai direto para a vista embaixo do primeiro: com a
    /// janela atrás das outras, o macOS gastaria o clique só para trazê-la à frente.
    private func testMouse(_ points: [CGPoint]) {
        guard let window, let board, let first = points.first, let last = points.last, let root = window.contentView else { return }
        func event(_ type: NSEvent.EventType, _ p: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: board.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let start = event(.leftMouseDown, first)
        guard let view = root.hitTest(root.superview?.convert(start.locationInWindow, from: nil) ?? start.locationInWindow) else { return }
        view.mouseDown(with: start)
        for p in points.dropFirst() { view.mouseDragged(with: event(.leftMouseDragged, p)) }
        view.mouseUp(with: event(.leftMouseUp, last))
    }
    private func testMouse(on label: String) {
        guard let board, let b = board.tools.buttons.first(where: { $0.label == label }) else { return }
        testMouse([board.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), from: b)])
    }
    private func testKey(_ key: String, _ code: UInt16) {
        guard let window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, characters: key, charactersIgnoringModifiers: key,
                                                   isARepeat: false, keyCode: code) else { return }
        window.sendEvent(e)
    }

    private func testBoard() {
        func log(_ step: String) {
            let focus = window?.firstResponder
            if let c = board?.canvas { SessionStatus.log("teste: \(step): \(c.strokes.count) traços, cor \(c.ink), espessura \(c.lineWidth), zoom \(c.zoom), textos \(c.strokes.compactMap { $0.figure?.label ?? $0.text?.string }), fios \(c.strokes.compactMap(\.wire).map { "\($0.from.id ?? 0)–\($0.to.id ?? 0) até \(Int($0.to.point.x)),\(Int($0.to.point.y))" })") }
            SessionStatus.log("teste: \(step): lousa \(isBoard), brain \(isBrain), canvas \(isWorkflow), sessões \(dots.flatMap(\.sessions).count), ferramenta \(board.map { "\($0.canvas.tool)" } ?? "-"), teclado em \(focus.map { String(describing: type(of: $0)) } ?? "-"), ⌘Z na lousa \(focus === board?.canvas)")
        }
        let steps: [(String, () -> Void)] = [
            ("⌘D abre", { self.toggleBoard(nil) }),
            ("risca com o mouse", { self.testMouse([CGPoint(x: 300, y: 300), CGPoint(x: 420, y: 340), CGPoint(x: 560, y: 280)]) }),
            ("clica na borracha", { self.testMouse(on: "Borracha") }),
            ("clica em Azul e aperta M", { self.testMouse(on: "Azul"); self.testKey("m", 46) }),
            ("aperta ] três vezes", { for _ in 0..<3 { self.testKey("]", 30) } }),
            ("clica em Desfazer", { self.testMouse(on: "Desfazer") }),
            ("aperta R e desenha um retângulo", { self.testKey("r", 15); self.testMouse([CGPoint(x: 200, y: 420), CGPoint(x: 300, y: 480), CGPoint(x: 380, y: 520)]) }),
            ("clica em Elipse e desenha", { self.testMouse(on: "Elipse"); self.testMouse([CGPoint(x: 600, y: 200), CGPoint(x: 700, y: 260), CGPoint(x: 780, y: 320)]) }),
            ("aperta F e liga as duas", { self.testKey("f", 3); self.testMouse([CGPoint(x: 290, y: 470), CGPoint(x: 500, y: 400), CGPoint(x: 690, y: 260)]) }),
            ("aperta T e escreve no retângulo", { self.testKey("t", 17); self.testMouse([CGPoint(x: 290, y: 470)]); for (k, c) in [("r", 15), ("p", 35), ("0", 29)] as [(String, UInt16)] { self.testKey(k, c) } }),
            ("Esc guarda o texto", { self.testKey("\u{1b}", 53) }),
            ("arrasta a elipse", { self.testMouse([CGPoint(x: 690, y: 230), CGPoint(x: 700, y: 330), CGPoint(x: 720, y: 430)]) }),
            ("marca-texto e brain por cima", { self.board?.canvas.tool = .marker; self.toggleBrain(nil) }),
            ("⌘D de novo", { self.toggleBoard(nil) }),
            ("busca aberta", { self.toggleSearch(nil) }),
            ("busca cancelada", { self.finishSearch(nil) }),
            ("navegador aberto", { self.toggleLocalhost(nil) }),
            ("navegador fechado", { self.toggleLocalhost(nil) }),
            ("⌘W fecha só a lousa", { self.closeSession(nil) }),
            ("lousa, e ⌘1 vai para a sessão", { self.toggleBoard(nil); self.selectSession(at: 0) }),
            ("lousa, e ⌘E volta às sessões", { self.toggleBoard(nil); self.toggleWorkflow(nil) }),
            ("⌘E de volta ao canvas", { self.toggleWorkflow(nil) }),
            ("lousa, e a última sessão acaba sozinha", { self.toggleBoard(nil); self.dots.flatMap(\.sessions).forEach { self.close($0) } }),
            ("sai da lousa sem nenhuma sessão", { self.toggleBoard(nil) }),
        ]
        // Um passo só começa depois do registro do anterior: agendados todos de uma vez, os atrasos do sistema os misturam.
        func run(_ i: Int) {
            guard i < steps.count else { return }
            steps[i].1()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { log(steps[i].0); run(i + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { run(0) }
    }

    private func exitBoard() {
        guard isBoard, let b = board else { return }
        b.canvas.save()
        b.removeFromSuperview()
        BrainMap.current?.map.isHidden = false
        sessionBar.isHidden = isWorkflow
        focusCurrent()
        refresh()
    }

    func brainMention(_ url: URL) {
        exitBrain()
        guard let s = currentSession else { return }
        workflow?.canvas.focusItem(nil)
        workflow?.canvas.clearNothingFocused()
        s.terminal.send(txt: Mention.text(for: url, base: nil))
        window?.makeFirstResponder(s.terminal)
    }

    private func enterWorkflow() {
        let w = WorkflowView(frame: content.bounds)
        w.autoresizingMask = [.width, .height]
        w.host = self
        if let savedViewport, currentSession === expandedSession { w.initialViewport = savedViewport }
        savedViewport = nil
        expandedSession = nil
        content.addSubview(w, positioned: .below, relativeTo: hud)
        workflow = w
        sessionBar.isHidden = true
        w.alphaValue = 0
        refresh()
        movePreviewsToCanvas()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            w.animator().alphaValue = 1
        }
        if let s = currentSession { window?.makeFirstResponder(s.terminal) }
    }

    private func exitWorkflow() {
        guard let w = workflow else { return }
        savedViewport = dots.isEmpty ? nil : w.viewport
        expandedSession = currentSession
        w.detachAll()
        w.removeFromSuperview()
        workflow = nil
        sessionBar.isHidden = false
        for d in dots {
            for s in d.sessions {
                let t = s.terminal
                t.frame = NSRect(x: 12, y: 8, width: content.bounds.width - 18,
                                 height: content.bounds.height - 8 - SessionBarView.height)
                t.autoresizingMask = [.width, .height]
                t.alphaValue = 1
                content.addSubview(t, positioned: .below, relativeTo: hud)
            }
        }
        if let d = currentDot, let s = d.current { select(s, in: d) } else { refresh() }
    }

    // MARK: WorkflowHost

    func workflowFocus(_ session: Session) {
        guard let d = dots.first(where: { $0.sessions.contains { $0 === session } }) else { return }
        select(session, in: d)
    }

    func workflowConnect(_ a: Session, _ b: Session) { connect(a, b) }
    func workflowDisconnect(_ a: Session, _ b: Session) { disconnect(a, b, notify: true) }
    func workflowConnectAll(in dot: Dot) { connectAll(in: dot) }
    func workflowConversation(_ c: Connection) -> [LinkMessage] { conversation(c) }
    func workflowClose(_ session: Session) { close(session) }
    func workflowNewSession(in dot: Dot, tool: SessionTool) { addSession(directory: dot.directory, tool: tool) }

    func workflowExpand(_ session: Session) {
        workflowFocus(session)
        exitWorkflow()
    }

    // MARK: - Conexões entre sessões

    /// Pedido de uma sessão pela ponte (servidor MCP ou comando local). O remetente vem da porta.
    private func relay(_ request: SessionBridge.Request, from sender: Session) -> SessionBridge.Reply {
        switch request.action {
        case .preview:
            guard !sender.exited, let owner = dots.first(where: { $0.sessions.contains(sender) }) else {
                return .failure(LinkFailure.senderClosed.text)
            }
            guard let url = BrowserTarget.preview(request.message, in: owner.directory) else {
                return .failure("Use HTTP(S), localhost:porta ou um arquivo HTML, SVG, PDF ou imagem dentro do projeto.")
            }
            if isBrain { exitBrain() }
            if let canvas = workflow?.canvas {
                // Quem está riscando a lousa continua nela: a página espera no canvas.
                canvas.openPage(url, near: owner, focus: sender === currentSession && !isBoard)
                return .init(text: "Visualização aberta no canvas junto ao projeto " + owner.name + ".")
            }
            guard sender === currentSession else {
                return .failure("Outra sessão está expandida. Volte ao canvas ou selecione esta sessão para abrir a página.")
            }
            if !localhostOpen { openLocalhost() }
            localhost.open(url)
            return .init(text: "Visualização aberta no painel do navegador.")
        case .peers:
            guard !sender.exited else { return .failure(LinkFailure.senderClosed.text) }
            return .init(text: Links.peersText(for: sender, in: connections))
        case .screen:
            switch Links.screen(of: request.to, for: sender, in: connections, lines: request.lines) {
            case .success(let text): return .init(text: text)
            case .failure(let f): return .failure(f.text)
            }
        case .send:
            let id = UUID()
            switch Links.enqueue(request.message, to: request.to, from: sender, in: connections, messageID: id) {
            case .failure(let f):
                return .failure(f.text)
            case .success(let other):
                linkStore.append(LinkMessage(id: id, from: sender.handle, to: other.handle, text: request.message,
                                             date: Date(), state: .queued))
                deliverNotices()
                let delivered = linkStore.conversation(sender.handle, other.handle).last { $0.id == id }?.state == .prompt
                workflow?.canvas.flashConnection(from: sender, to: other)
                linksChanged()
                return .init(text: Links.receipt(for: other, delivered: delivered))
            }
        }
    }

    func connect(_ a: Session, _ b: Session, restored: Bool = false) {
        guard a !== b, !a.exited, !b.exited, !connections.contains(where: { $0.same(a, b) }) else { return }
        connections.append(Connection(a: a, b: b))
        // Sem gastar turno: o aviso vai no contexto do próximo passo de cada uma (ou junto da próxima mensagem).
        for (me, other) in [(a, b), (b, a)] { Links.inform(me, about: other, Links.connectedText(me, to: other, restored: restored)) }
        if !restored { linksChanged() }
        deliverNotices()
        refresh()
    }

    func connectAll(in dot: Dot) {
        let live = dot.sessions.filter { !$0.exited }
        for (i, a) in live.enumerated() { for b in live.dropFirst(i + 1) { connect(a, b) } }
    }

    func disconnect(_ a: Session, _ b: Session, notify: Bool) {
        guard connections.contains(where: { $0.same(a, b) }) else { return }
        connections.removeAll { $0.same(a, b) }
        for (me, other) in [(a, b), (b, a)] {
            // O que já foi para a caixa de entrada volta para a fila, para não chegar depois de desconectar.
            if me.pendingNotices.contains(where: { $0.stagedAt != nil }), SessionInbox.reclaim(me.statusID) {
                for i in me.pendingNotices.indices { me.pendingNotices[i].stagedAt = nil }
            }
            let fromOther = me.pendingNotices.filter { $0.peerID == other.statusID && $0.stagedAt == nil }
            for n in fromOther { if let m = n.messageID { linkStore.mark(m, .dropped) } }
            me.pendingNotices.removeAll { $0.peerID == other.statusID && $0.stagedAt == nil }
            // Se ela nem chegou a saber da conexão, não precisa saber que acabou.
            let knew = !fromOther.contains { $0.kind == .context }
            if notify && knew && !me.exited { Links.inform(me, about: other, Links.disconnectedText(from: other)) }
        }
        linksChanged()
        deliverNotices()
        refresh()
    }

    // MARK: - Avisos às sessões

    /// Pedido do Dot em nome do usuário: entra digitado, só com o prompt livre.
    private func enqueueNotice(_ text: String, to s: Session) {
        s.pendingNotices.append(.init(text: text, peerID: nil, kind: .prompt))
        deliverNotices()
    }

    /// Entrega o que der em cada sessão: com o prompt livre, tudo digitado num turno; trabalhando (Claude),
    /// na caixa de entrada que o próximo passo lê pelos hooks. Avisos de contexto nunca gastam um turno sozinhos.
    private func deliverNotices() {
        let now = ProcessInfo.processInfo.systemUptime
        var changed = false
        for s in dots.flatMap(\.sessions) where !s.pendingNotices.isEmpty {
            if s.exited { continue }
            // Um hook tomou a caixa e não confirmou (travou ou morreu): volta para a fila.
            if s.pendingNotices.contains(where: { ($0.stagedAt ?? .infinity) < now - 20 }), !SessionInbox.exists(s.statusID) {
                for i in s.pendingNotices.indices where (s.pendingNotices[i].stagedAt ?? .infinity) < now - 20 {
                    s.pendingNotices[i].stagedAt = nil
                }
            }
            if s.pendingNotices.contains(where: { $0.kind != .context }) || !s.receivesContext, s.promptFree(now: now) {
                if s.pendingNotices.contains(where: { $0.stagedAt != nil }), SessionInbox.reclaim(s.statusID) {
                    for i in s.pendingNotices.indices { s.pendingNotices[i].stagedAt = nil }
                }
                if let batch = s.takeTypedBatch(now: now) {
                    s.terminal.submitPrompt(Session.combined(batch))
                    for n in batch { if let m = n.messageID { linkStore.mark(m, .prompt) } }
                    if batch.contains(where: { $0.messageID != nil }) { changed = true }
                    continue
                }
            }
            if s.receivesContext { stage(s, now: now) }
        }
        if changed { linksChanged() }
        workflow?.canvas.updateWires()
        let waiting = dots.contains { $0.sessions.contains(where: Self.needsDelivery) }
        if waiting && deliveryTimer == nil {
            deliveryTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.deliverNotices() }
            }
        } else if !waiting {
            deliveryTimer?.invalidate()
            deliveryTimer = nil
        }
    }

    /// O entregador (a cada 1 s) só precisa rodar para mensagens e pedidos, avisos ainda fora da caixa de entrada e
    /// caixas que um hook levou sem confirmar. Aviso de contexto já na caixa espera o hook, que avisa pelo kqueue.
    private static func needsDelivery(_ s: Session) -> Bool {
        guard !s.exited, !s.pendingNotices.isEmpty else { return false }
        if s.pendingNotices.contains(where: { $0.kind != .context }) { return true }
        guard s.receivesContext else { return s.clientRunning }  // sem hooks: digitado quando o prompt ficar livre
        if s.pendingNotices.contains(where: { $0.stagedAt == nil }) { return true }
        return !SessionInbox.exists(s.statusID)
    }

    /// Escreve na caixa de entrada da sessão o que ainda não está lá (mensagens e avisos de contexto).
    private func stage(_ s: Session, now: TimeInterval) {
        guard s.pendingNotices.contains(where: { $0.stagedAt == nil && $0.kind != .prompt }) else { return }
        // Junta tudo num arquivo só; se um hook já levou o anterior, o novo leva só o resto.
        if s.pendingNotices.contains(where: { $0.stagedAt != nil }), SessionInbox.reclaim(s.statusID) {
            for i in s.pendingNotices.indices { s.pendingNotices[i].stagedAt = nil }
        }
        let batch = SessionInbox.fitting(s.pendingNotices.filter { $0.stagedAt == nil && $0.kind != .prompt })
        SessionInbox.write(batch, for: s.statusID)
        let ids = Set(batch.map(\.id))
        for i in s.pendingNotices.indices where ids.contains(s.pendingNotices[i].id) { s.pendingNotices[i].stagedAt = now }
    }

    /// Um hook pôs estes avisos no contexto da sessão.
    private func inboxTaken(_ s: Session, _ ids: [UUID]) {
        let taken = Set(ids)
        let delivered = s.pendingNotices.filter { taken.contains($0.id) }
        for n in delivered { if let m = n.messageID { linkStore.mark(m, .context) } }
        s.pendingNotices.removeAll { taken.contains($0.id) }
        SessionStatus.log("\(s.handle): \(delivered.count) aviso(s) entregue(s) no contexto")
        if delivered.contains(where: { $0.messageID != nil }) { linksChanged() }
        deliverNotices()
    }

    /// Mensagens que não vão mais chegar (sessão fechada, cliente trocado ou app fechando).
    private func dropPending(of s: Session) {
        for n in s.pendingNotices { if let m = n.messageID { linkStore.mark(m, .dropped) } }
        s.pendingNotices.removeAll()
        SessionInbox.remove(s.statusID)
    }

    /// Salva conexões e conversas e avisa quem mostra a conversa.
    private func linksChanged() {
        guard !closing else { return }
        if persistLinks {
            linkStore.links = connections.map { [$0.a.handle, $0.b.handle] }
            linkStore.prune(keeping: Set(dots.flatMap(\.sessions).map(\.handle)))
            linkStore.save(to: Self.linksFile ?? LinkStore.defaultURL)
        }
        NotificationCenter.default.post(name: LinkStore.didChange, object: self)
        workflow?.canvas.updateWires()
    }

    /// Na abertura: as sessões voltam com o mesmo nome, e as conexões entre elas também.
    private func restoreConnections() {
        guard persistLinks else { return }
        let all = dots.flatMap(\.sessions)
        for pair in linkStore.links where pair.count == 2 {
            guard let a = all.first(where: { $0.handle == pair[0] }), let b = all.first(where: { $0.handle == pair[1] }) else { continue }
            connect(a, b, restored: true)
        }
        // Mensagens que estavam na fila quando o Dot fechou não chegaram.
        for m in linkStore.messages.values.joined() where m.state == .queued { linkStore.mark(m.id, .dropped) }
        linksChanged()
    }

    func conversation(_ c: Connection) -> [LinkMessage] { linkStore.conversation(c.a.handle, c.b.handle) }

    /// Pasta das telas espelhadas das versões anteriores: não é mais usada (agora é `dot_screen`, sob pedido).
    private static func removeOldScreens() {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Dot/telas", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
    }

    @objc func revealInFinder(_ sender: Any?) {
        if let d = currentDot { NSWorkspace.shared.activateFileViewerSelecting([d.directory]) }
    }

    @objc func selectSessionByTag(_ sender: NSMenuItem) { selectSession(at: sender.tag - 1) }
    @objc func selectDotByTag(_ sender: NSMenuItem) { selectDot(at: sender.tag - 1) }

    @objc func nextDot(_ sender: Any?) { stepDot(1) }
    @objc func previousDot(_ sender: Any?) { stepDot(-1) }
    @objc func nextSession(_ sender: Any?) { stepSession(1) }
    @objc func previousSession(_ sender: Any?) { stepSession(-1) }

    private func stepDot(_ delta: Int) {
        guard let c = currentDot, let i = dots.firstIndex(where: { $0 === c }), dots.count > 1 else { return }
        select(dots[(i + delta + dots.count) % dots.count], feedback: true)
    }

    private func stepSession(_ delta: Int) {
        guard let d = currentDot, let i = d.currentIndex, d.sessions.count > 1 else { return }
        select(d.sessions[(i + delta + d.sessions.count) % d.sessions.count], in: d, feedback: true)
    }

    // MARK: - Fonte

    private func setFontSize(_ size: CGFloat) {
        let clamped = min(max(size, 9), 32)
        Settings.fontSize = clamped
        for d in dots { for s in d.sessions { s.terminal.font = Theme.font(size: clamped) } }
    }

    // Na lousa, as mesmas teclas dão zoom: a letra dos terminais nem está à vista.
    @objc func biggerFont(_ sender: Any?) { if isBoard { board?.canvas.zoomIn() } else { setFontSize(Settings.fontSize + 1) } }
    @objc func smallerFont(_ sender: Any?) { if isBoard { board?.canvas.zoomOut() } else { setFontSize(Settings.fontSize - 1) } }
    @objc func resetFont(_ sender: Any?) { if isBoard { board?.canvas.resetZoom() } else { setFontSize(13) } }

    // MARK: - NSWindowDelegate

    func saveForTermination() {
        guard !closing else { return }
        FileContentView.flushAll()
        board?.canvas.save()
        save()
        linksChanged()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { Self.confirmUnsavedFiles() }

    /// Arquivos que não deu para salvar (mudaram no disco, sem permissão): pergunta antes de perder a edição.
    static func confirmUnsavedFiles() -> Bool {
        FileContentView.flushAll()
        let files = FileContentView.unsaved.map(\.lastPathComponent).sorted()
        guard !files.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = files.count == 1 ? "\(files[0]) tem uma edição que não foi salva." : "\(files.count) arquivos têm edições que não foram salvas."
        a.informativeText = (files.count == 1 ? "" : files.joined(separator: ", ") + ".\n\n") + "Volte ao arquivo para escolher qual versão fica."
        a.addButton(withTitle: "Voltar ao Dot")
        a.addButton(withTitle: "Encerrar sem salvar")
        return a.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        saveForTermination()
        closing = true  // mantém a lista salva para reabrir tudo no próximo lançamento
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        deliveryTimer?.invalidate()
        for d in dots { for s in d.sessions { dropPending(of: s); s.stop() } }
        if persistLinks { linkStore.save(to: Self.linksFile ?? LinkStore.defaultURL) }
        onClose?()
    }

    func windowDidResize(_ notification: Notification) {
        if started { layoutPanels(animated: false) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if let s = currentSession, s.needsAttention {
            s.needsAttention = false
            sidebar.reload(dots: dots, current: currentDot)
            sessionBar.titleChanged(s)
        }
        sidebar.windowKeyChanged()
    }

    func windowDidResignKey(_ notification: Notification) {
        commandTimer?.invalidate()
        sidebar.commandHeld = false
        sidebar.windowKeyChanged()
    }
}

/// Cria a pasta de um projeto novo. Nunca mexe numa pasta que já existe.
enum ProjectCreator {
    private final class Guard: NSObject, NSOpenSavePanelDelegate {
        /// Roda antes de o sistema perguntar se deve substituir: nome repetido volta para o campo, com o motivo.
        func panel(_ sender: Any, userEnteredFilename name: String, confirmed: Bool) -> String? {
            guard confirmed, let panel = sender as? NSSavePanel, let folder = panel.directoryURL,
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) else { return name }
            panel.message = "Já existe \"\(name)\" nesta pasta. Escolha outro nome."
            NSSound.beep()
            return nil
        }
    }

    static func choose(startingAt dir: URL?) -> SessionLocation? {
        let panel = NSSavePanel(), check = Guard(), picker = FolderPicker.toolPicker()
        panel.delegate = check
        panel.accessoryView = picker
        panel.title = "Criar projeto"
        panel.message = "Dê um nome ao projeto. O Dot cria a pasta e abre uma sessão nela."
        panel.nameFieldLabel = "Nome:"
        panel.nameFieldStringValue = ""
        panel.prompt = "Criar projeto"
        panel.canCreateDirectories = true
        panel.showsTagField = false
        panel.directoryURL = dir ?? Settings.defaultDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return SessionLocation(directory: url, tool: SessionTool.allCases[picker.indexOfSelectedItem])
    }

    static func create(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    }
}

enum FolderPicker {
    static func toolPicker() -> NSPopUpButton {
        let picker = NSPopUpButton(frame: .zero)
        picker.addItems(withTitles: SessionTool.allCases.map { "Iniciar com " + $0.name })
        picker.setAccessibilityLabel("Ferramenta para novos projetos")
        picker.sizeToFit()
        return picker
    }

    static func chooseProject(startingAt dir: URL?) -> SessionLocation? {
        let picker = toolPicker()
        guard let url = choose(startingAt: dir, accessory: picker) else { return nil }
        return SessionLocation(directory: url, tool: SessionTool.allCases[picker.indexOfSelectedItem])
    }

    static func choose(startingAt dir: URL?, accessory: NSView? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Abrir projeto"
        panel.message = "Escolha a pasta do projeto"
        panel.directoryURL = dir ?? Settings.lastDirectory ?? Settings.defaultDirectory
        return panel.runModal() == .OK ? panel.url : nil
    }
}

