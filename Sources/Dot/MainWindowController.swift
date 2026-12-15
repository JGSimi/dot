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
final class MainWindowController: NSWindowController, NSWindowDelegate, WorkflowHost, BrainHost {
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
    private var screenTimer: Timer?
    private let hud = SwitchHUD()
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
            if self?.isBrain == true { self?.exitBrain() }
            t.send(txt: text)
            self?.window?.makeFirstResponder(t)
        }
        explorer.onPreview = { [weak self] url in self?.showPreview(url) }
        preview.frame = NSRect(x: bounds.width, y: 0, width: previewWidth, height: bounds.height)
        preview.autoresizingMask = [.minXMargin, .height]
        preview.isHidden = true
        preview.onClose = { [weak self] in self?.closePreview(nil) }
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
        sessionBar.onNew = { [weak self] tool in self?.createSession(tool) }
        sessionBar.onCanvas = { [weak self] in self?.toggleWorkflow(nil) }
        content.addSubview(sessionBar)
        hud.frame = content.bounds
        hud.autoresizingMask = [.width, .height]
        content.addSubview(hud)
        emptyState.frame = content.bounds
        emptyState.autoresizingMask = [.width, .height]
        emptyState.isHidden = true
        emptyState.onOpen = { [weak self] in self?.newDot(nil) }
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
        if let first = selected ?? dots.first { select(first) } else { refresh() }
        layoutPanels(animated: false)
        _ = UsageMonitor.shared
        let args = CommandLine.arguments
        // O canvas é a vista padrão; ⌘E ou o botão de expandir do cartão deixam uma sessão na janela toda.
        if !args.contains("--expanded") {  // depuração: abre com a sessão expandida
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.dots.isEmpty, !self.isWorkflow, !self.isBrain else { return }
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
                let tool = ss[0].tool == .claude && ss[1].tool == .claude ? "SendMessage" : "dot_send"
                self.enqueueNotice("Teste do Dot: use \(tool) para mandar à sessão \"\(ss[1].handle)\" a mensagem \"ping de \(ss[0].handle), responda pong pelo \(tool)\". Quando ela responder, escreva aqui só: RESPOSTA RECEBIDA: <texto>.", to: ss[0])
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 110) { [weak self] in
                let ss = all(); guard let self, ss.count >= 2 else { return }
                self.disconnect(ss[0], ss[1], notify: true)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 130) { [weak self] in self?.exitWorkflow() }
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
        if args.contains("--test-states") || args.contains("--test-workflow") {
            // Pastas de teste: aceita o diálogo de confiança (seta em "Yes": Enter; senão, desce a seta).
            Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    for s in self?.dots.flatMap(\.sessions) ?? [] {
                        guard let text = s.terminal.screenText(maxLines: 8), text.contains("Yes, add it") || text.contains("Yes, I trust") else { continue }
                        let onYes = text.components(separatedBy: "\n").contains { $0.contains("❯") && $0.contains("Yes") }
                        s.terminal.send(txt: onYes ? "\r" : "\u{1b}[B")
                    }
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
                if ["k", "n", "o", "t", "l", "j", "e", "b", "[", "]", "{", "}"].contains(key)
                    || Self.digitKeyCodes.contains(event.keyCode) { self.finishSearch(nil) }
            }
            if event.type == .keyDown, let n = Self.digitKeyCodes.firstIndex(of: event.keyCode) {
                if mods == .command { self.selectSession(at: n); return nil }
                if mods == .control { self.selectDot(at: n); return nil }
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
        let handle = location?.handle.flatMap { candidate in
            !candidate.isEmpty && !candidate.contains("/") && !dots.flatMap(\.sessions).contains { $0.handle == candidate }
                ? candidate : nil
        }
        let s = Session(directory: directory, handle: handle ?? makeHandle(for: dot), tool: tool)
        s.canvasFrame = location?.frame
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
                self.refresh()
            }
            self.save()
        }
        s.terminal.onClick = { [weak self, weak s] in
            guard let self, let s, s !== self.currentSession else { return }
            self.workflowFocus(s)
        }
        s.onExit = { [weak self] s in self?.remove(s) }
        s.onActivity = { [weak self] s in
            guard let self else { return }
            self.workflow?.canvas.activityChanged(s)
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
        dot.sessions.append(s)
        if dot.current == nil || location?.selected == true { dot.current = s }
        s.start(conversation: location?.conversation, picker: location?.picker ?? picker)
        if location == nil {
            workflow?.canvas.focusPage(nil)
            workflow?.canvas.clearNothingFocused()
            select(s, in: dot, feedback: true)
            workflow?.reveal(s)
        }
        // Saindo da tela vazia: volta para o canvas, a vista padrão.
        if started && dots.count == 1 && dot.sessions.count == 1 && !isWorkflow && !isBrain {
            layoutPanels(animated: false)
            enterWorkflow()
        }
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
            workflow?.canvas.focusPage(nil)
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
        if isBrain && feedback { exitBrain() }
        if search == nil { window?.makeFirstResponder(session.terminal) }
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

    func close(_ dot: Dot) {
        for s in dot.sessions { s.stop() }
        for s in dot.sessions { remove(s) }
    }

    func close(_ session: Session) {
        session.stop()
        remove(session)
    }

    private func remove(_ session: Session) {
        guard !closing,
              let di = dots.firstIndex(where: { $0.sessions.contains { $0 === session } }) else { return }
        let dot = dots[di]
        let si = dot.sessions.firstIndex { $0 === session }!
        for c in connections where c.involves(session) { disconnect(c.a, c.b, notify: true) }
        session.terminal.removeFromSuperview()
        dot.sessions.remove(at: si)

        if dot.sessions.isEmpty {
            dots.remove(at: di)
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
            if currentDot === dot { select(dots[min(di, dots.count - 1)], feedback: true) } else { refresh() }
        } else {
            if dot.current === session { dot.current = dot.sessions[min(si, dot.sessions.count - 1)] }
            if currentDot === dot, let s = dot.current { select(s, in: dot, feedback: true) } else { refresh() }
        }
        save()
    }

    private func refresh() {
        emptyState.isHidden = !dots.isEmpty
        if dots.isEmpty {
            emptyState.setRecent(Settings.lastDirectory)
            if search == nil { window?.makeFirstResponder(nil) }
            window?.title = "Dot"
            window?.representedURL = nil
        }
        updateSearch()
        sidebar.reload(dots: dots, current: currentDot)
        sessionBar.reload(dot: currentDot)
        explorer.tool = currentSession?.tool ?? .claude
        localhost.tool = currentSession?.tool
        sidebar.brainOn = isBrain
        sidebar.localhostOn = localhostOpen
        if localhostOpen {
            localhost.projects = dots.map { ($0.name, $0.directory) }
            localhost.currentDirectory = currentDot?.directory
        }
        Brain.ensureProjectNotes(dots.map { ($0.name, $0.directory.path) })
        workflow?.reload()
        if explorerVisible, let d = currentDot { explorer.show(tree: d.tree, title: d.name) }
        if let d = currentDot {
            window?.title = d.name
            window?.representedURL = d.directory
        }
    }

    private func save() {
        Settings.openSessions = dots.flatMap { dot in
            dot.sessions.map { session in
                SessionLocation(directory: dot.directory, tool: session.tool, conversation: session.conversation,
                                handle: session.handle, frame: session.canvasFrame, selected: session === currentSession,
                                picker: session.picker)
            }
        }
        if let d = currentDot { Settings.lastDirectory = d.directory }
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
        search.update(SearchResult.items(dots: dots, current: currentSession, canvas: isWorkflow, brain: isBrain,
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
        } else if let session = currentSession { window?.makeFirstResponder(session.terminal) }
        previousResponder = nil
        previousRange = nil
        guard let result else { return }
        switch result {
        case .session(let handle):
            if let session = dots.flatMap(\.sessions).first(where: { $0.handle == handle }) { jump(to: session) }
        case .newDot: newDot(nil)
        case .claude: newSession(nil)
        case .codex: newCodexSession(nil)
        case .resumeClaude: resumeClaude(nil)
        case .resumeCodex: resumeCodex(nil)
        case .explorer: toggleExplorer(nil)
        case .brain: toggleBrain(nil)
        case .localhost: toggleLocalhost(nil)
        case .canvas: toggleWorkflow(nil)
        case .finder: revealInFinder(nil)
        }
    }

    private func jump(to session: Session) {
        guard let dot = dots.first(where: { $0.sessions.contains { $0 === session } }) else { return }
        if isBrain { exitBrain() }
        if let workflow {
            workflow.focusSession(session)
        } else {
            select(session, in: dot, feedback: true)
        }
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
        guard let project = FolderPicker.chooseProject(startingAt: currentDot?.directory.deletingLastPathComponent()) else { return }
        open(directory: project.directory, tool: project.tool)
    }

    @objc func newSession(_ sender: Any?) { createSession(.claude) }
    @objc func newCodexSession(_ sender: Any?) { createSession(.codex) }

    @objc func resumeClaude(_ sender: Any?) { createSession(.claude, picker: true) }
    @objc func resumeCodex(_ sender: Any?) { createSession(.codex, picker: true) }

    private func createSession(_ tool: SessionTool, picker: Bool = false) {
        guard let directory = currentDot?.directory ?? FolderPicker.choose(startingAt: nil) else { return }
        addSession(directory: directory, tool: tool, picker: picker)
    }

    @objc func closeSession(_ sender: Any?) {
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
        let showPreview = currentDot?.previewURL != nil && !isBrain && !localhostOpen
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
    }

    // MARK: - Localhost

    /// ⌥⌘E no workflow: solta a sessão em foco e passa o teclado para o canvas (setas, Return, zoom).
    @objc func navigateCanvas(_ sender: Any?) {
        guard !dots.isEmpty else { return }
        if isBrain { exitBrain() }
        if !isWorkflow { enterWorkflow() }
        DispatchQueue.main.async { [weak self] in self?.workflow?.canvas.unfocusAll() }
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
        if let s = currentSession, !isBrain { window?.makeFirstResponder(s.terminal) }
    }


    /// Escreve o pedido na sessão atual assim que ela estiver livre.
    private func askToRunProject() {
        guard let s = currentSession else { NSSound.beep(); return }
        enqueueNotice("Rode o servidor de desenvolvimento deste projeto em segundo plano (sem travar esta conversa) e me diga em qual porta do localhost ele ficou.", to: s)
        if isBrain { exitBrain() }
        window?.makeFirstResponder(s.terminal)
    }

    // MARK: - Pré-visualização

    func showPreview(_ url: URL) {
        if localhostOpen { closeLocalhost(animated: false) }
        guard let d = currentDot else { return }
        if isBrain { exitBrain() }
        let wasOpen = d.previewURL != nil
        if !wasOpen { makeRoom(forRightPanel: previewWidth) }
        d.previewURL = url
        _ = syncPreview()
        layoutPanels(animated: !wasOpen)
    }

    @objc func closePreview(_ sender: Any?) {
        guard let d = currentDot, d.previewURL != nil else { return }
        d.previewURL = nil
        layoutPanels(animated: true)
        preview.stop()
        if let t = currentSession?.terminal { window?.makeFirstResponder(t) }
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
        if isBrain { exitBrain() }
        guard !dots.isEmpty else { return }
        isWorkflow ? exitWorkflow() : enterWorkflow()
    }

    // MARK: - Brain

    @objc func toggleBrain(_ sender: Any?) {
        isBrain ? exitBrain() : enterBrain()
    }

    private func enterBrain() {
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
        sessionBar.isHidden = isWorkflow
        if let s = currentSession { window?.makeFirstResponder(s.terminal) }
        refresh()
    }

    func brainMention(_ url: URL) {
        exitBrain()
        guard let s = currentSession else { return }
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
        w.onPending = { [weak self] in self?.nextPending(nil) }
        content.addSubview(w, positioned: .below, relativeTo: hud)
        workflow = w
        sessionBar.isHidden = true
        w.alphaValue = 0
        refresh()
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
    func workflowClose(_ session: Session) { close(session) }
    func workflowNewSession(in dot: Dot, tool: SessionTool) { addSession(directory: dot.directory, tool: tool) }

    func workflowExpand(_ session: Session) {
        workflowFocus(session)
        exitWorkflow()
    }

    // MARK: - Conexões entre sessões

    /// Valida a ligação no momento da chamada, mesmo se o cliente mantiver a ferramenta em cache.
    private func relay(_ request: SessionBridge.Request, from sender: Session) -> SessionBridge.Reply {
        guard let other = Connection.enqueue(request, from: sender, in: connections) else {
            return .failure("Verifique se a sessão está conectada, a fila tem espaço e o texto tem até 4096 bytes.")
        }
        deliverNotices()
        startScreenMirror()
        workflow?.canvas.flashConnection(from: sender, to: other)
        return .init(text: "Mensagem aceita pelo Dot para entrega quando o prompt estiver livre.")
    }

    func connect(_ a: Session, _ b: Session) {
        guard a !== b, !a.exited, !b.exited, !connections.contains(where: { $0.same(a, b) }) else { return }
        connections.append(Connection(a: a, b: b))
        for (me, other) in [(a, b), (b, a)] {
            writeScreen(of: other)
            let msg = "[Dot] Você é \(me.handle). Conectei você à sessão \(other.tool.name) \"\(other.handle)\" (pasta \(other.directory.path)). "
                + "Para responder, " + me.sendInstructions(to: other) + " Colaborem dentro da tarefa do usuário, sem ampliar permissões. "
                + "Para ver a tela atual dela, leia \(Self.screenFile(for: other).path) (atualizada a cada 2 segundos). "
                + "Agora só responda aqui \"Conectada a \(other.handle)\" e aguarde, sem enviar mensagens."
            enqueueNotice(msg, to: me, peer: other)
        }
        startScreenMirror()
        refresh()
    }

    func disconnect(_ a: Session, _ b: Session, notify: Bool) {
        guard connections.contains(where: { $0.same(a, b) }) else { return }
        connections.removeAll { $0.same(a, b) }
        for (me, other) in [(a, b), (b, a)] {
            me.pendingNotices.removeAll { $0.peerID == other.statusID }
            if notify && !me.exited {
                enqueueNotice("[Dot] Desconectei você da sessão \"\(other.handle)\". Não troque mais mensagens com ela nem leia a tela dela. Só responda \"Desconectada\".", to: me)
            }
        }
        for s in [a, b] where !connections.contains(where: { $0.involves(s) }) {
            lastScreens[ObjectIdentifier(s)] = nil
            try? FileManager.default.removeItem(at: Self.screenFile(for: s))
        }
        refresh()
    }

    // MARK: - Avisos às sessões (entregues só com o prompt livre)

    private func enqueueNotice(_ text: String, to s: Session, peer: Session? = nil) {
        s.pendingNotices.append(.init(text: text, peerID: peer?.statusID))
        deliverNotices()
        startScreenMirror()
    }

    /// Entrega um aviso por vez em cada sessão, só com o prompt vazio e livre.
    private func deliverNotices() {
        let now = ProcessInfo.processInfo.systemUptime
        for d in dots {
            for s in d.sessions {
                guard let notice = s.takeNextNotice(now: now) else { continue }
                s.terminal.submitPrompt(notice.text)
            }
        }
        workflow?.canvas.updateWires()
    }

    /// Pasta das telas espelhadas: privada (0700) e limpa a cada abertura do app.
    static let screensDirectory: URL = {
        let fm = FileManager.default
        let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Dot/telas", isDirectory: true)
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }()

    static func screenFile(for s: Session) -> URL { screensDirectory.appendingPathComponent("\(s.handle).txt") }

    private func startScreenMirror() {
        guard screenTimer == nil else { return }
        screenTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.mirrorScreens() }
        }
    }

    private func mirrorScreens() {
        let waiting = dots.contains { d in d.sessions.contains { !$0.pendingNotices.isEmpty } }
        if waiting { deliverNotices() }
        if connections.isEmpty && !waiting { screenTimer?.invalidate(); screenTimer = nil; return }
        let linked = Set(connections.flatMap { [ObjectIdentifier($0.a), ObjectIdentifier($0.b)] })
        for d in dots { for s in d.sessions where linked.contains(ObjectIdentifier(s)) { writeScreen(of: s) } }
    }

    private var lastScreens: [ObjectIdentifier: String] = [:]

    private func writeScreen(of s: Session) {
        guard let text = s.terminal.screenText() else { return }
        let id = ObjectIdentifier(s)
        if lastScreens[id] == text { return }
        lastScreens[id] = text
        let header = "Tela da sessão \(s.handle) (\(s.directory.path)), \(Date().formatted(date: .omitted, time: .standard))\n\n"
        let url = Self.screenFile(for: s)
        try? (header + text).write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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

    @objc func biggerFont(_ sender: Any?) { setFontSize(Settings.fontSize + 1) }
    @objc func smallerFont(_ sender: Any?) { setFontSize(Settings.fontSize - 1) }
    @objc func resetFont(_ sender: Any?) { setFontSize(13) }

    // MARK: - NSWindowDelegate

    func saveForTermination() {
        guard !closing else { return }
        save()
    }

    func windowWillClose(_ notification: Notification) {
        saveForTermination()
        closing = true  // mantém a lista salva para reabrir tudo no próximo lançamento
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        screenTimer?.invalidate()
        for d in dots { for s in d.sessions { s.stop(); try? FileManager.default.removeItem(at: Self.screenFile(for: s)) } }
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

enum FolderPicker {
    static func chooseProject(startingAt dir: URL?) -> SessionLocation? {
        let tools = SessionTool.allCases
        let picker = NSPopUpButton(frame: .zero)
        picker.addItems(withTitles: tools.map { "Iniciar com " + $0.name })
        picker.setAccessibilityLabel("Ferramenta para novos projetos")
        picker.sizeToFit()
        guard let url = choose(startingAt: dir, accessory: picker) else { return nil }
        return SessionLocation(directory: url, tool: tools[picker.indexOfSelectedItem])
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

