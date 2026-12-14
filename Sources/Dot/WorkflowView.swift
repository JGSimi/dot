import AppKit

/// Ligação entre duas sessões (sem direção).
struct Connection {
    let a: Session
    let b: Session
    func involves(_ s: Session) -> Bool { a === s || b === s }
    func other(_ s: Session) -> Session { a === s ? b : a }
    func same(_ x: Session, _ y: Session) -> Bool { (a === x && b === y) || (a === y && b === x) }
}

protocol WorkflowHost: AnyObject {
    var dots: [Dot] { get }
    var currentSession: Session? { get }
    var connections: [Connection] { get }
    func workflowFocus(_ session: Session)
    func workflowConnect(_ a: Session, _ b: Session)
    func workflowDisconnect(_ a: Session, _ b: Session)
    func workflowClose(_ session: Session)
    func workflowNewSession(in dot: Dot)
    /// Sai do canvas com a sessão ocupando a janela toda.
    func workflowExpand(_ session: Session)
}

/// Medidas e cores do canvas (inspirado no Freeform: grade, guias amarelas, pontos azuis de conexão).
enum CanvasStyle {
    static let grid: CGFloat = 24
    static let cardSize = NSSize(width: 576, height: 384)
    static let cardRadius: CGFloat = 14
    static let groupPadding: CGFloat = 20
    static let groupTop: CGFloat = 56
    static let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
    static let guide = NSColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1)
    static func snap(_ v: CGFloat) -> CGFloat { (v / grid).rounded() * grid }
}

// MARK: - Vista do modo workflow

final class WorkflowView: NSView {
    weak var host: WorkflowHost?
    let scroll = NSScrollView()
    let canvas = WorkflowCanvas(frame: NSRect(x: 0, y: 0, width: 19200, height: 14400))
    private let grid = GridView()
    private let actions = WorkflowView.panel()
    private let zoomBar = WorkflowView.panel()
    private let zoomLabel = TextButton(symbol: nil, title: "100%")
    private let tip = WorkflowView.panel()
    private let tipLabel = NSTextField(labelWithString: "")
    private var monitor: Any?
    private var didInitialFit = false
    /// Destino da rolagem decidido no começo do gesto e mantido até o fim da inércia.
    private var scrollToCard = false
    private let localhostButton = TextButton(symbol: "globe", title: "Abrir localhost")
    private var servers: [LocalServer] = []
    private var serverTimer: Timer?

    static func panel() -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .withinWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = Radius.panel
        v.layer?.cornerCurve = .continuous
        return v
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor

        grid.frame = bounds
        grid.autoresizingMask = [.width, .height]
        grid.scroll = scroll
        addSubview(grid)
        scroll.documentView = canvas
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.allowsMagnification = true
        scroll.minMagnification = 0.2
        scroll.maxMagnification = 2
        scroll.frame = bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.contentView.postsBoundsChangedNotifications = true
        addSubview(scroll)
        canvas.workflow = self
        NotificationCenter.default.addObserver(self, selector: #selector(zoomChanged),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        // Ações no alto à direita, com nome.
        let arrange = TextButton(symbol: "rectangle.3.group", title: "Organizar")
        arrange.action = { [weak self] in self?.arrange(animated: true) }
        let fit = TextButton(symbol: "viewfinder", title: "Ver tudo")
        fit.action = { [weak self] in self?.fitAll(animated: true) }
        localhostButton.action = { [weak self] in self?.showServersMenu() }
        localhostButton.isHidden = true
        for b in [localhostButton, arrange, fit] { actions.addSubview(b) }

        // Zoom embaixo à esquerda: − 100% +.
        let minus = HeaderButton(symbol: "minus", label: "Diminuir zoom")
        minus.action = { [weak self] in self?.zoomStep(1 / 1.25) }
        let plus = HeaderButton(symbol: "plus", label: "Aumentar zoom")
        plus.action = { [weak self] in self?.zoomStep(1.25) }
        zoomLabel.toolTip = "Voltar para 100%"
        zoomLabel.action = { [weak self] in self?.zoomTo(1) }
        zoomBar.addSubview(minus); zoomBar.addSubview(zoomLabel); zoomBar.addSubview(plus)

        tipLabel.font = NSFont.systemFont(ofSize: 12)
        tipLabel.textColor = NSColor(white: 1, alpha: 0.75)
        tip.addSubview(tipLabel)
        addSubview(actions); addSubview(zoomBar); addSubview(tip)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        var x: CGFloat = 5
        for case let b as TextButton in actions.subviews where !b.isHidden {
            b.sizeToFit(); b.frame = NSRect(x: x, y: 5, width: b.frame.width, height: 26); x += b.frame.width + 2
        }
        actions.frame = NSRect(x: bounds.width - x - 3 - 14, y: bounds.height - 36 - 12, width: x + 3, height: 36)

        let subs = zoomBar.subviews
        subs[0].frame = NSRect(x: 5, y: 5, width: 26, height: 26)
        zoomLabel.frame = NSRect(x: 33, y: 5, width: 62, height: 26)
        subs[2].frame = NSRect(x: 97, y: 5, width: 26, height: 26)
        zoomBar.frame = NSRect(x: 14, y: 14, width: 128, height: 36)

        tipLabel.sizeToFit()
        let tw = tipLabel.frame.width + 28
        tip.frame = NSRect(x: (bounds.width - tw) / 2, y: 14, width: tw, height: 36)
        tipLabel.frame.origin = NSPoint(x: 14, y: (36 - tipLabel.frame.height) / 2)
    }

    // MARK: Gestos: dois dedos movem, pinça e ⌘+rolagem dão zoom, toque duplo aproxima

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .smartMagnify, .keyDown, .otherMouseDown, .otherMouseDragged, .otherMouseUp]) { [weak self] e in
                self?.route(e) ?? e
            }
        } else if window == nil, let m = monitor {
            NSEvent.removeMonitor(m); monitor = nil
        }
        serverTimer?.invalidate(); serverTimer = nil
        if window != nil {
            scanServers()
            serverTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.scanServers() }
        }
    }

    private func route(_ e: NSEvent) -> NSEvent? {
        guard e.window === window, superview != nil else { return e }
        if e.type == .keyDown {
            if e.keyCode == 53, canvas.isLinking { canvas.cancelLink(); return nil }
            return e
        }
        switch e.type {
        case .otherMouseDown:
            guard bounds.contains(convert(e.locationInWindow, from: nil)) else { return e }
            canvas.beginPan(e); return nil
        case .otherMouseDragged: canvas.pan(e); return nil
        case .otherMouseUp: canvas.endPan(); return nil
        default: break
        }
        let local = convert(e.locationInWindow, from: nil)
        guard bounds.contains(local), ![actions, zoomBar, tip].contains(where: { $0.frame.contains(local) }) else { return e }
        let p = canvas.convert(e.locationInWindow, from: nil)
        let card = canvas.anyCard(at: p)
        switch e.type {
        case .magnify:
            // Zoom nativo: durante a pinça a Apple só escala a imagem; os terminais redesenham no fim.
            scroll.magnify(with: e)
            zoomChanged()
            return nil
        case .smartMagnify:
            scroll.smartMagnify(with: e)
            return nil
        case .scrollWheel:
            if !e.modifierFlags.intersection([.command, .control]).isEmpty {
                let d = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY * 0.01 : e.scrollingDeltaY * 0.08
                zoom(to: scroll.magnification * (1 + d), at: p, animated: false)
                return nil
            }
            // Na sessão em foco, a rolagem é do terminal; no resto, move o canvas. Decidido no começo do gesto:
            // se o cartão passar sob o cursor no meio do movimento, o canvas continua andando.
            let starting = e.phase == .began || (e.phase.isEmpty && e.momentumPhase.isEmpty)
            if starting { scrollToCard = card.map { $0.focused && !$0.headerFrame.contains(p) } ?? false }
            if scrollToCard { return e }
            scroll.scrollWheel(with: e)
            return nil
        default:
            return e
        }
    }

    private func visibleRect(contains r: NSRect) -> Bool { scroll.contentView.bounds.contains(r) }

    // MARK: Sincronizar com o modelo

    func reload() {
        guard let host else { return }
        let sessions = host.dots.flatMap(\.sessions)
        canvas.sync(dots: host.dots, current: host.currentSession, connections: host.connections)
        if sessions.contains(where: { $0.canvasFrame == nil }) { arrange(animated: didInitialFit, onlyNew: didInitialFit) }
        if !didInitialFit, !sessions.isEmpty, bounds.width > 100 {
            didInitialFit = true
            DispatchQueue.main.async { self.fitAll(animated: false) }
            // De novo depois que a janela termina de assentar (tamanho final do canvas).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { self.fitAll(animated: false) }
        }
        updateTip()
        zoomChanged()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if !didInitialFit, newSize.width > 100, canvas.contentRect() != nil {
            didInitialFit = true
            DispatchQueue.main.async { self.fitAll(animated: false) }
        }
    }

    func updateTip() {
        guard let host else { return }
        if let from = canvas.linkSource, canvas.linkByClick {
            tipLabel.stringValue = "Clique na sessão que vai trabalhar com \(from.handle). Esc cancela."
            tip.isHidden = false
        } else if canvas.nothingFocused {
            tipLabel.stringValue = "Setas ou Tab escolhem, Return entra. + e − dão zoom, 0 mostra tudo."
            tip.isHidden = false
        } else {
            tipLabel.stringValue = "Para conectar, passe o mouse numa sessão e arraste um ponto azul até outra."
            tip.isHidden = host.dots.flatMap(\.sessions).count < 2 || !host.connections.isEmpty
        }
        needsLayout = true
    }

    /// Uma coluna por dot, sessões empilhadas, tudo na grade.
    func arrange(animated: Bool, onlyNew: Bool = false) {
        guard let host else { return }
        let g = CanvasStyle.grid, size = CanvasStyle.cardSize
        var x: CGFloat = g * 40
        for dot in host.dots {
            var y: CGFloat = g * 40
            var widest: CGFloat = size.width
            for s in dot.sessions {
                let f = NSRect(x: x, y: y, width: size.width, height: size.height)
                if !onlyNew || s.canvasFrame == nil { s.canvasFrame = f }
                let cur = s.canvasFrame ?? f
                widest = max(widest, cur.width)
                y = CanvasStyle.snap(max(y, cur.maxY) + g * 4)
            }
            x = CanvasStyle.snap(x + widest + g * 6)
        }
        if !onlyNew { canvas.arrangePages(x: x) }
        canvas.applyFrames(animated: animated)
        if animated && !onlyNew { fitAll(animated: true) }
    }

    // MARK: Zoom

    func fitAll(animated: Bool) {
        guard let rect = canvas.contentRect() else { return }
        show(rect.insetBy(dx: -48, dy: -48), maxMagnification: 1, animated: animated)
    }

    /// Aproxima a sessão (até 100%) e a coloca em foco.
    func focus(_ card: CanvasCard) {
        card.focusCard()
        show(card.frame.insetBy(dx: -36, dy: -36), maxMagnification: 1, animated: true)
    }

    private func show(_ target: NSRect, maxMagnification: CGFloat, animated: Bool) {
        let mag = min(maxMagnification, max(scroll.minMagnification,
                                            min(scroll.bounds.width / target.width, (scroll.bounds.height - 60) / target.height)))
        let size = NSSize(width: scroll.bounds.width / mag, height: scroll.bounds.height / mag)
        let origin = NSPoint(x: target.midX - size.width / 2, y: target.midY - size.height / 2)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                ctx.allowsImplicitAnimation = true
                scroll.animator().magnification = mag
                scroll.contentView.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak self] in
                guard let self else { return }
                self.scroll.reflectScrolledClipView(self.scroll.contentView)
                self.zoomChanged()
            }
        } else {
            scroll.magnification = mag
            scroll.contentView.setBoundsOrigin(origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            zoomChanged()
        }
    }

    private func zoom(to mag: CGFloat, at p: NSPoint, animated: Bool) {
        let m = min(scroll.maxMagnification, max(scroll.minMagnification, mag))
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                scroll.animator().setMagnification(m, centeredAt: p)
            }
        } else {
            scroll.setMagnification(m, centeredAt: p)
        }
        zoomChanged()
    }

    func zoomStep(_ f: CGFloat) {
        let c = scroll.contentView.bounds
        zoom(to: scroll.magnification * f, at: NSPoint(x: c.midX, y: c.midY), animated: true)
    }

    private func zoomTo(_ m: CGFloat) {
        let c = scroll.contentView.bounds
        zoom(to: m, at: NSPoint(x: c.midX, y: c.midY), animated: true)
    }

    @objc private func zoomChanged() {
        grid.needsDisplay = true
        zoomLabel.title = "\(Int((scroll.magnification * 100).rounded()))%"
    }

    /// Traz o cartão para a tela sem mudar o zoom.
    func revealCard(_ c: CanvasCard) {
        guard !visibleRect(contains: c.frame) else { return }
        let size = scroll.contentView.bounds.size
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.allowsImplicitAnimation = true
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: c.frame.midX - size.width / 2, y: c.frame.midY - size.height / 2))
        } completionHandler: { [weak self] in
            guard let self else { return }
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
            self.zoomChanged()
        }
    }

    func reveal(_ session: Session) {
        guard let f = session.canvasFrame, !visibleRect(contains: f) else { return }
        let size = scroll.contentView.bounds.size
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.allowsImplicitAnimation = true
            scroll.contentView.animator().setBoundsOrigin(NSPoint(x: f.midX - size.width / 2, y: f.midY - size.height / 2))
        } completionHandler: { [weak self] in
            guard let self else { return }
            self.scroll.reflectScrolledClipView(self.scroll.contentView)
        }
    }

    func detachAll() { canvas.removeAllCards() }

    // MARK: Localhost no canvas (só aparece com servidor rodando)

    private func scanServers() {
        LocalServers.scan { [weak self] found in
            guard let self, self.window != nil else { return }
            self.servers = found
            let ports = Set(found.map(\.port))
            for p in WebPage.open { p.card.setServerRunning(p.port.map(ports.contains) ?? false) }
            let show = !found.isEmpty
            if self.localhostButton.isHidden == show {
                self.localhostButton.isHidden = !show
                self.localhostButton.title = found.count == 1 ? "Abrir localhost:\(found[0].port)" : "Abrir localhost"
                self.needsLayout = true
            } else if show {
                let t = found.count == 1 ? "Abrir localhost:\(found[0].port)" : "Abrir localhost"
                if self.localhostButton.title != t { self.localhostButton.title = t; self.needsLayout = true }
            }
        }
    }

    private func dot(for s: LocalServer) -> Dot? {
        guard let dir = s.directory?.standardizedFileURL.path, let host else { return nil }
        return host.dots.filter { let d = $0.directory.standardizedFileURL.path; return dir == d || dir.hasPrefix(d + "/") }
            .max { $0.directory.path.count < $1.directory.path.count }
    }

    private func showServersMenu() {
        if servers.count == 1 { canvas.openPage(servers[0].url, near: dot(for: servers[0])); return }
        let menu = NSMenu()
        // Projetos abertos no Dot primeiro (o dot atual no topo), depois o resto.
        let current = host?.currentSession.flatMap { s in host?.dots.first { $0.sessions.contains { $0 === s } } }
        func rank(_ s: LocalServer) -> Int { let d = dot(for: s); return d == nil ? 2 : (d === current ? 0 : 1) }
        var last: Int?
        for s in servers.sorted(by: { rank($0) != rank($1) ? rank($0) < rank($1) : $0.port < $1.port }) {
            if let l = last, l != rank(s) { menu.addItem(.separator()) }
            last = rank(s)
            let d = dot(for: s)
            var title = s.title ?? "localhost:\(s.port)"
            if s.title != nil { title += "  ·  localhost:\(s.port)" }
            if let d { title += "  ·  \(d.name)" }
            let item = ClosureMenuItem(title) { [weak self] in self?.canvas.openPage(s.url, near: d) }
            item.state = WebPage.open.contains { $0.port == s.port } ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: localhostButton.frame.minX, y: localhostButton.frame.minY - 4), in: actions)
    }

    func pagesChanged() { updateTip() }
}

// MARK: - Canvas

/// O canvas não desenha nada na CPU: áreas, ligações e guias são camadas (GPU) e a grade fica atrás,
/// desenhada só no tamanho da janela. Assim mover e dar zoom não redesenha um documento gigante.
final class WorkflowCanvas: NSView {
    enum Side: CaseIterable {
        case top, right, bottom, left
        var normal: CGVector {
            switch self { case .top: return CGVector(dx: 0, dy: -1); case .right: return CGVector(dx: 1, dy: 0)
            case .bottom: return CGVector(dx: 0, dy: 1); case .left: return CGVector(dx: -1, dy: 0) }
        }
        func anchor(_ r: NSRect, offset: CGFloat = 0) -> NSPoint {
            switch self {
            case .top: return NSPoint(x: r.midX, y: r.minY - offset)
            case .right: return NSPoint(x: r.maxX + offset, y: r.midY)
            case .bottom: return NSPoint(x: r.midX, y: r.maxY + offset)
            case .left: return NSPoint(x: r.minX - offset, y: r.midY)
            }
        }
    }

    weak var workflow: WorkflowView?
    private var host: WorkflowHost? { workflow?.host }
    private var cards: [ObjectIdentifier: SessionCard] = [:]
    private var groups: [ObjectIdentifier: GroupHeader] = [:]
    private var groupBacks: [ObjectIdentifier: NSView] = [:]
    private var dots: [Dot] = []
    private var connections: [Connection] = []
    private let portLayer = PortLayer()
    private let wires = PassThroughView()
    private var wireShapes: [CAShapeLayer] = []
    private var wireEnds: [CAShapeLayer] = []
    private var wirePills: [WirePill] = []
    private let pendingShape = CAShapeLayer()
    private let targetRing = CAShapeLayer()
    private let guideShape = CAShapeLayer()
    /// Anel da escolha pelo teclado (setas), antes de entrar no cartão com Return.
    private let selectRing = CAShapeLayer()
    private(set) weak var selectedCard: CanvasCard?
    private var hoverCard: SessionCard?
    private var hoverConnection: Int?
    private(set) var focusedPage: WebCard?
    private var allCards: [CanvasCard] { subviews.compactMap { $0 as? CanvasCard } }

    // Ligação em andamento: arrastando um ponto azul, ou depois de clicar no botão de conectar.
    private(set) var linkSource: Session?
    private var linkFrom: (card: SessionCard, side: Side)?
    private(set) var linkByClick = false
    private var linkPoint: NSPoint?
    var isLinking: Bool { linkFrom != nil }

    private var panStart: (NSPoint, NSPoint)?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        wires.frame = bounds
        wires.autoresizingMask = [.width, .height]
        wires.wantsLayer = true
        addSubview(wires)
        for l in [pendingShape, targetRing, guideShape, selectRing] {
            l.fillColor = nil
            l.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull()]
            wires.layer?.addSublayer(l)
        }
        pendingShape.strokeColor = CanvasStyle.blue.cgColor
        pendingShape.lineWidth = 2.5
        pendingShape.lineCap = .round
        pendingShape.lineDashPattern = [7, 6]
        targetRing.strokeColor = CanvasStyle.blue.cgColor
        targetRing.lineWidth = 3
        selectRing.strokeColor = NSColor.white.cgColor
        selectRing.lineWidth = 2
        selectRing.lineDashPattern = [6, 4]
        guideShape.strokeColor = CanvasStyle.guide.cgColor
        guideShape.lineWidth = 1
        portLayer.frame = bounds
        portLayer.autoresizingMask = [.width, .height]
        portLayer.canvas = self
        addSubview(portLayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {}

    // MARK: Modelo

    func sync(dots: [Dot], current: Session?, connections: [Connection]) {
        self.dots = dots
        self.connections = connections
        let alive = Set(dots.flatMap(\.sessions).map(ObjectIdentifier.init))
        for (id, card) in cards where !alive.contains(id) {
            card.removeFromSuperview(); cards[id] = nil
            if hoverCard === card { hoverCard = nil }
        }
        let aliveDots = Set(dots.map(ObjectIdentifier.init))
        for (id, g) in groups where !aliveDots.contains(id) {
            g.removeFromSuperview(); groups[id] = nil
            groupBacks[id]?.removeFromSuperview(); groupBacks[id] = nil
        }

        for dot in dots {
            let gid = ObjectIdentifier(dot)
            if groupBacks[gid] == nil {
                let back = PassThroughView()
                back.wantsLayer = true
                back.layer?.backgroundColor = NSColor(white: 1, alpha: 0.03).cgColor
                back.layer?.cornerRadius = CanvasStyle.cardRadius + CanvasStyle.groupPadding
                back.layer?.cornerCurve = .continuous
                addSubview(back, positioned: .below, relativeTo: wires)
                groupBacks[gid] = back
            }
            let header = groups[gid] ?? {
                let h = GroupHeader()
                h.onAdd = { [weak self, weak dot] in if let dot { self?.host?.workflowNewSession(in: dot) } }
                addSubview(h, positioned: .below, relativeTo: portLayer)
                groups[gid] = h
                return h
            }()
            header.update(name: dot.name, count: dot.sessions.count, color: Theme.accent(for: dot.name))
            for (i, s) in dot.sessions.enumerated() {
                let id = ObjectIdentifier(s)
                let card = cards[id] ?? {
                    let c = SessionCard(session: s)
                    c.canvas = self
                    addSubview(c, positioned: .below, relativeTo: portLayer)
                    cards[id] = c
                    return c
                }()
                card.adoptTerminal()
                let linked = connections.filter { $0.involves(s) }.map { $0.other(s).handle }
                card.update(dot: dot, number: i + 1, focused: s === current && focusedPage == nil && !nothingFocused, linkedTo: linked)
                if let f = s.canvasFrame, card.frame != f { card.frame = f }
            }
        }
        for page in WebPage.open where page.card.superview !== self {
            page.card.canvas = self
            page.card.frame = page.frame
            addSubview(page.card, positioned: .below, relativeTo: portLayer)
        }
        layoutGroups()
        refreshPorts()
        updateWires()
    }

    // MARK: Páginas de localhost

    func openPage(_ url: URL, near dot: Dot?) {
        if let p = WebPage.open.first(where: { $0.url.port == url.port }) {
            p.card.reload(); workflow?.focus(p.card); return
        }
        let g = CanvasStyle.grid
        let size = NSSize(width: g * 32, height: g * 24)
        var origin: NSPoint
        if let dot, let r = groupRect(dot) {
            origin = NSPoint(x: CanvasStyle.snap(r.maxX + g * 3), y: CanvasStyle.snap(r.minY + CanvasStyle.groupTop))
        } else if let r = contentRect() {
            origin = NSPoint(x: CanvasStyle.snap(r.maxX + g * 4), y: CanvasStyle.snap(r.minY))
        } else {
            let v = workflow?.scroll.contentView.bounds ?? bounds
            origin = NSPoint(x: CanvasStyle.snap(v.midX - size.width / 2), y: CanvasStyle.snap(v.midY - size.height / 2))
        }
        var f = NSRect(origin: origin, size: size)
        let taken = allCards.map(\.frame) + dots.compactMap(groupRect)
        while taken.contains(where: { $0.insetBy(dx: -g, dy: -g).intersects(f) }) { f.origin.y = CanvasStyle.snap(f.maxY + g * 2) }
        let page = WebPage(url: url, frame: f)
        WebPage.open.append(page)
        page.card.canvas = self
        page.card.frame = f
        addSubview(page.card, positioned: .below, relativeTo: portLayer)
        page.card.alphaValue = 0
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; page.card.animator().alphaValue = 1 }
        workflow?.focus(page.card)
    }

    func closePage(_ page: WebPage) {
        WebPage.open.removeAll { $0 === page }
        if focusedPage === page.card { focusedPage = nil }
        page.card.removeFromSuperview()
        workflow?.pagesChanged()
    }

    /// nil: nenhuma página em foco (a sessão atual volta a ficar em foco).
    func focusPage(_ card: WebCard?) {
        focusedPage = card
        if card != nil { nothingFocused = false }
        for p in WebPage.open { p.card.setFocused(p.card === card) }
        if card != nil { workflow?.reload() }
    }

    /// Organizar: páginas numa coluna depois das sessões.
    func arrangePages(x: CGFloat) {
        let g = CanvasStyle.grid
        var y = g * 40
        for p in WebPage.open {
            p.frame = NSRect(origin: NSPoint(x: x, y: y), size: p.frame.size)
            y = CanvasStyle.snap(p.frame.maxY + g * 4)
        }
    }

    /// Clique no fundo: nenhum cartão em foco, a rolagem passa a mover o canvas em qualquer lugar.
    private(set) var nothingFocused = false
    func clearNothingFocused() { nothingFocused = false; select(nil) }

    func select(_ card: CanvasCard?) {
        selectedCard = card
        updateSelectRing()
        workflow?.updateTip()
    }

    private func updateSelectRing() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let c = selectedCard, c.superview === self {
            let r = CanvasStyle.cardRadius + 6
            selectRing.path = CGPath(roundedRect: c.frame.insetBy(dx: -6, dy: -6), cornerWidth: r, cornerHeight: r, transform: nil)
        } else { selectRing.path = nil }
        CATransaction.commit()
    }

    // MARK: Teclado (canvas sem cartão em foco)

    override func keyDown(with event: NSEvent) {
        let dirs: [UInt16: CGVector] = [123: CGVector(dx: -1, dy: 0), 124: CGVector(dx: 1, dy: 0),
                                        125: CGVector(dx: 0, dy: 1), 126: CGVector(dx: 0, dy: -1)]
        if let d = dirs[event.keyCode] { selectCard(toward: d); return }
        if event.keyCode == 48 { selectNext(back: event.modifierFlags.contains(.shift)); return }   // Tab
        if event.keyCode == 36 || event.keyCode == 76, let c = selectedCard { workflow?.focus(c); return }  // Return
        switch event.charactersIgnoringModifiers {
        case "=", "+": workflow?.zoomStep(1.25)
        case "-": workflow?.zoomStep(1 / 1.25)
        case "0": workflow?.fitAll(animated: true)
        default: super.keyDown(with: event)
        }
    }

    private var readingOrder: [CanvasCard] {
        allCards.sorted { abs($0.frame.minX - $1.frame.minX) > 1 ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
    }

    private func selectNext(back: Bool) {
        let list = readingOrder
        guard !list.isEmpty else { return }
        let i = selectedCard.flatMap { c in list.firstIndex { $0 === c } }
        let n = i.map { (back ? $0 - 1 + list.count : $0 + 1) % list.count } ?? 0
        select(list[n]); workflow?.revealCard(list[n])
    }

    private func selectCard(toward d: CGVector) {
        let list = allCards
        guard let cur = selectedCard else { if let f = readingOrder.first { select(f); workflow?.revealCard(f) }; return }
        let p = NSPoint(x: cur.frame.midX, y: cur.frame.midY)
        var best: (CanvasCard, CGFloat)?
        for c in list where c !== cur {
            let v = CGVector(dx: c.frame.midX - p.x, dy: c.frame.midY - p.y)
            let dist = hypot(v.dx, v.dy)
            let along = (v.dx * d.dx + v.dy * d.dy) / max(dist, 1)
            guard along > 0.5 else { continue }
            let score = dist * (2 - along)
            if best == nil || score < best!.1 { best = (c, score) }
        }
        if let (c, _) = best { select(c); workflow?.revealCard(c) } else { NSSound.beep() }
    }
    func unfocusAll() {
        guard !nothingFocused || focusedPage != nil else { return }
        // O cartão que estava em foco fica escolhido: as setas seguem dali.
        let was = focusedPage ?? cards.values.first { $0.focused }
        nothingFocused = true
        select(was)
        focusPage(nil)
        window?.makeFirstResponder(self)
        workflow?.reload()
    }

    func anyCard(at p: NSPoint) -> CanvasCard? {
        subviews.reversed().compactMap { $0 as? CanvasCard }.first { $0.frame.contains(p) }
    }

    func applyFrames(animated: Bool) {
        for card in cards.values {
            guard let f = card.session.canvasFrame else { continue }
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.3
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    card.animator().frame = f
                } completionHandler: { [weak self] in self?.layoutGroups(); self?.updateWires() }
            } else {
                card.frame = f
            }
        }
        for p in WebPage.open where p.card.frame != p.frame {
            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.3
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    p.card.animator().frame = p.frame
                }
            } else { p.card.frame = p.frame }
        }
        layoutGroups()
        updateWires()
    }

    func removeAllCards() {
        for c in cards.values { c.releaseTerminal(); c.removeFromSuperview() }
        groups.values.forEach { $0.removeFromSuperview() }
        groupBacks.values.forEach { $0.removeFromSuperview() }
        WebPage.open.forEach { $0.card.removeFromSuperview() }
        focusedPage = nil
        WebPage.open.forEach { $0.card.setFocused(false) }
        cards = [:]; groups = [:]; groupBacks = [:]
    }

    func contentRect() -> NSRect? {
        let rects = dots.compactMap(groupRect) + WebPage.open.map(\.frame)
        guard var r = rects.first else { return nil }
        for f in rects.dropFirst() { r = r.union(f) }
        return r
    }

    func card(at p: NSPoint, margin: CGFloat) -> SessionCard? {
        subviews.reversed().compactMap { $0 as? SessionCard }.first { $0.frame.insetBy(dx: -margin, dy: -margin).contains(p) }
    }

    /// Toque duplo de dois dedos (zoom nativo): aproxima a sessão sob o cursor, senão enquadra tudo.
    override func rectForSmartMagnification(at location: NSPoint, in visibleRect: NSRect) -> NSRect {
        if let c = anyCard(at: location) {
            c.focusCard()
            return c.frame.insetBy(dx: -36, dy: -36)
        }
        return contentRect()?.insetBy(dx: -48, dy: -48) ?? visibleRect
    }

    private func groupRect(_ dot: Dot) -> NSRect? {
        let frames = dot.sessions.compactMap { cards[ObjectIdentifier($0)]?.frame }
        guard var r = frames.first else { return nil }
        for f in frames.dropFirst() { r = r.union(f) }
        let p = CanvasStyle.groupPadding
        return NSRect(x: r.minX - p, y: r.minY - CanvasStyle.groupTop, width: r.width + p * 2, height: r.height + CanvasStyle.groupTop + p)
    }

    private func layoutGroups() {
        for dot in dots {
            let id = ObjectIdentifier(dot)
            guard let r = groupRect(dot) else { continue }
            groupBacks[id]?.frame = r
            groups[id]?.frame = NSRect(x: r.minX + 14, y: r.minY + 12, width: r.width - 28, height: 32)
        }
    }

    // MARK: Mover e redimensionar com grade e guias

    func move(_ card: CanvasCard, to proposed: NSPoint) {
        var r = NSRect(origin: proposed, size: card.frame.size)
        var guides: [(NSPoint, NSPoint)] = []
        let th = 7 / max(workflow?.scroll.magnification ?? 1, 0.2)
        let others = allCards.filter { $0 !== card }.map(\.frame)

        var bestX: (d: CGFloat, x: CGFloat, o: NSRect)?
        for o in others { for ox in [o.minX, o.midX, o.maxX] { for cx in [r.minX, r.midX, r.maxX] {
            let d = ox - cx
            if abs(d) < th, bestX == nil || abs(d) < abs(bestX!.d) { bestX = (d, ox, o) }
        } } }
        if let b = bestX { r.origin.x += b.d } else { r.origin.x = CanvasStyle.snap(r.minX) }

        var bestY: (d: CGFloat, y: CGFloat, o: NSRect)?
        for o in others { for oy in [o.minY, o.midY, o.maxY] { for cy in [r.minY, r.midY, r.maxY] {
            let d = oy - cy
            if abs(d) < th, bestY == nil || abs(d) < abs(bestY!.d) { bestY = (d, oy, o) }
        } } }
        if let b = bestY { r.origin.y += b.d } else { r.origin.y = CanvasStyle.snap(r.minY) }

        if let b = bestX { guides.append((NSPoint(x: b.x, y: min(r.minY, b.o.minY) - 16), NSPoint(x: b.x, y: max(r.maxY, b.o.maxY) + 16))) }
        if let b = bestY { guides.append((NSPoint(x: min(r.minX, b.o.minX) - 16, y: b.y), NSPoint(x: max(r.maxX, b.o.maxX) + 16, y: b.y))) }
        if card.frame.origin != r.origin {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            card.frame = r
            CATransaction.commit()
            cardChanged(card)
        }
        setGuides(guides)
    }

    func resize(_ card: CanvasCard, to proposed: NSSize) {
        let f = card.frame
        var maxX = CanvasStyle.snap(f.minX + max(360, proposed.width))
        var maxY = CanvasStyle.snap(f.minY + max(240, proposed.height))
        var guides: [(NSPoint, NSPoint)] = []
        let th = 7 / max(workflow?.scroll.magnification ?? 1, 0.2)
        for o in allCards where o !== card {
            if abs(o.frame.maxX - (f.minX + proposed.width)) < th { maxX = o.frame.maxX; guides.append((NSPoint(x: maxX, y: min(f.minY, o.frame.minY) - 16), NSPoint(x: maxX, y: max(f.maxY, o.frame.maxY) + 16))) }
            if abs(o.frame.maxY - (f.minY + proposed.height)) < th { maxY = o.frame.maxY; guides.append((NSPoint(x: min(f.minX, o.frame.minX) - 16, y: maxY), NSPoint(x: max(f.maxX, o.frame.maxX) + 16, y: maxY))) }
        }
        let new = NSRect(x: f.minX, y: f.minY, width: max(360, maxX - f.minX), height: max(240, maxY - f.minY))
        if new != f { card.frame = new; cardChanged(card) }
        setGuides(guides)
    }

    func endGesture() { setGuides([]) }

    private func setGuides(_ g: [(NSPoint, NSPoint)]) {
        let path = CGMutablePath()
        for (a, b) in g { path.move(to: a); path.addLine(to: b) }
        guideShape.path = g.isEmpty ? nil : path
        guideShape.lineWidth = 1 / max(workflow?.scroll.magnification ?? 1, 0.2)
    }

    private func cardChanged(_ card: CanvasCard) {
        card.frameDidChange()
        layoutGroups()
        refreshPorts()
        updateWires()
    }

    // MARK: Ligações (camadas)

    private func sides(_ a: NSRect, _ b: NSRect) -> (Side, Side) {
        var best: (Side, Side, CGFloat) = (.right, .left, .greatestFiniteMagnitude)
        for sa in Side.allCases { for sb in Side.allCases {
            let pa = sa.anchor(a), pb = sb.anchor(b)
            var score = hypot(pb.x - pa.x, pb.y - pa.y)
            if sa.normal.dx * (pb.x - pa.x) + sa.normal.dy * (pb.y - pa.y) <= 0 { score += 2000 }
            if sb.normal.dx * (pa.x - pb.x) + sb.normal.dy * (pa.y - pb.y) <= 0 { score += 2000 }
            if score < best.2 { best = (sa, sb, score) }
        } }
        return (best.0, best.1)
    }

    private func curve(_ p1: NSPoint, _ n1: CGVector, _ p2: NSPoint, _ n2: CGVector?) -> (CGPath, NSPoint) {
        let d = hypot(p2.x - p1.x, p2.y - p1.y)
        let k = max(40, min(d * 0.45, 240))
        let c1 = NSPoint(x: p1.x + n1.dx * k, y: p1.y + n1.dy * k)
        let c2 = n2.map { NSPoint(x: p2.x + $0.dx * k, y: p2.y + $0.dy * k) } ?? p2
        let path = CGMutablePath()
        path.move(to: p1)
        path.addCurve(to: p2, control1: c1, control2: c2)
        let mid = NSPoint(x: 0.125 * p1.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * p2.x,
                          y: 0.125 * p1.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * p2.y)
        return (path, mid)
    }

    private func geometry(_ c: Connection) -> (path: CGPath, p1: NSPoint, p2: NSPoint, mid: NSPoint)? {
        guard let fa = cards[ObjectIdentifier(c.a)]?.frame, let fb = cards[ObjectIdentifier(c.b)]?.frame else { return nil }
        let (sa, sb) = sides(fa, fb)
        let p1 = sa.anchor(fa), p2 = sb.anchor(fb)
        let (path, mid) = curve(p1, sa.normal, p2, sb.normal)
        return (path, p1, p2, mid)
    }

    private func updateWires() {
        updateSelectRing()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while wireShapes.count < connections.count {
            let s = CAShapeLayer(); s.fillColor = nil; s.lineCap = .round
            let e = CAShapeLayer()
            wires.layer?.insertSublayer(s, at: 0); wires.layer?.insertSublayer(e, above: s)
            wireShapes.append(s); wireEnds.append(e)
            let pill = WirePill(); wires.addSubview(pill); wirePills.append(pill)
        }
        for i in wireShapes.indices {
            guard i < connections.count, let g = geometry(connections[i]) else {
                wireShapes[i].isHidden = true; wireEnds[i].isHidden = true; if i < wirePills.count { wirePills[i].isHidden = true }
                continue
            }
            let c = connections[i]
            let hot = i == hoverConnection
            let pending = c.a.pendingNotices.contains { $0.contains("\"\(c.b.handle)\"") }
                || c.b.pendingNotices.contains { $0.contains("\"\(c.a.handle)\"") }
            let color = hot ? CanvasStyle.blue.cgColor : NSColor(white: 1, alpha: 0.55).cgColor
            let s = wireShapes[i], e = wireEnds[i], pill = wirePills[i]
            s.isHidden = false; e.isHidden = false; pill.isHidden = false
            s.path = g.path
            s.strokeColor = color
            s.lineWidth = hot ? 3 : 2.5
            s.lineDashPattern = pending ? [6, 6] : nil
            let ends = CGMutablePath()
            for p in [g.p1, g.p2] { ends.addEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)) }
            e.path = ends
            e.fillColor = color
            pill.set(text: hot ? "Desconectar" : (pending ? "Avisando…" : "Conectadas"), hot: hot)
            pill.setFrameOrigin(NSPoint(x: g.mid.x - pill.frame.width / 2, y: g.mid.y - pill.frame.height / 2))
        }
        // Ligação sendo feita.
        if let (from, side) = linkFrom, let p = linkPoint {
            let start = side.anchor(from.frame)
            var end = p, endNormal: CGVector? = nil
            if let t = linkTarget {
                let (_, sb) = sides(from.frame, t.frame)
                end = sb.anchor(t.frame); endNormal = sb.normal
                let r = CanvasStyle.cardRadius + 5
                targetRing.path = CGPath(roundedRect: t.frame.insetBy(dx: -5, dy: -5), cornerWidth: r, cornerHeight: r, transform: nil)
            } else {
                targetRing.path = nil
            }
            pendingShape.path = curve(start, side.normal, end, endNormal).0
        } else {
            pendingShape.path = nil
            targetRing.path = nil
        }
    }

    private func connection(near p: NSPoint) -> Int? {
        let tol = 8 / max(workflow?.scroll.magnification ?? 1, 0.2)
        for (i, c) in connections.enumerated() {
            guard let g = geometry(c) else { continue }
            if hypot(g.mid.x - p.x, g.mid.y - p.y) < 16 { return i }
            if g.path.copy(strokingWithWidth: tol * 2, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(p) { return i }
        }
        return nil
    }

    // MARK: Estado das sessões

    /// O hook avisou que a sessão mudou de estado: só o cartão dela se redesenha.
    func activityChanged(_ s: Session) { cards[ObjectIdentifier(s)]?.applyActivity(animated: true) }

    /// Uma sessão mandou mensagem para a outra: a ligação entre elas acende por um instante.
    func flashConnection(from a: Session, to b: Session) {
        guard let i = connections.firstIndex(where: { $0.same(a, b) }), i < wireShapes.count,
              let dot = dots.first(where: { $0.sessions.contains { $0 === a } }) else { return }
        let color = Theme.accent(for: dot.name).cgColor
        let base = NSColor(white: 1, alpha: 0.55).cgColor
        for (layer, key) in [(wireShapes[i], "strokeColor"), (wireEnds[i], "fillColor")] {
            let anim = CAKeyframeAnimation(keyPath: key)
            anim.values = [base, color, color, base]
            anim.keyTimes = [0, 0.12, 0.45, 1]
            anim.duration = 1.4
            anim.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear),
                                    CAMediaTimingFunction(name: .easeInEaseOut)]
            layer.add(anim, forKey: "flash")
        }
        let width = CAKeyframeAnimation(keyPath: "lineWidth")
        width.values = [2.5, 4, 4, 2.5]
        width.keyTimes = [0, 0.12, 0.45, 1]
        width.duration = 1.4
        wireShapes[i].add(width, forKey: "flashWidth")
        SessionStatus.log("ligação acesa: \(a.handle) -> \(b.handle)")
    }

    // MARK: Ligação em andamento

    func beginLink(from card: SessionCard, side: Side?, byClick: Bool) {
        linkFrom = (card, side ?? .right)
        linkSource = card.session
        linkByClick = byClick
        linkPoint = nil
        workflow?.updateTip()
        refreshPorts()
        updateWires()
    }

    func updateLink(to p: NSPoint) {
        linkPoint = p
        if !linkByClick { autoscroll(with: NSApp.currentEvent ?? NSEvent()) }
        refreshPorts()
        updateWires()
    }

    func endLink(at p: NSPoint) {
        defer { cancelLink() }
        guard let from = linkFrom?.card, let target = card(at: p, margin: 24), target !== from else { return }
        host?.workflowConnect(from.session, target.session)
    }

    func cancelLink() {
        linkFrom = nil; linkSource = nil; linkByClick = false; linkPoint = nil
        workflow?.updateTip()
        refreshPorts()
        updateWires()
    }

    private var linkTarget: SessionCard? {
        guard let p = linkPoint, let from = linkFrom?.card, let t = card(at: p, margin: 24), t !== from else { return nil }
        return t
    }

    private func refreshPorts() {
        var show: [SessionCard] = []
        if let h = hoverCard, !isLinking { show.append(h) }
        if let f = linkFrom?.card { show.append(f) }
        if let t = linkTarget { show.append(t) }
        portLayer.show(cards: show, activeSide: linkFrom.map { ($0.card, $0.side) })
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if linkByClick, let sv = superview {
            let p = convert(point, from: sv)
            if bounds.contains(p) { return self }
        }
        return super.hitTest(point)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if isLinking && linkByClick { updateLink(to: p); return }
        let h = card(at: p, margin: 30)
        let hc = (h == nil || !h!.frame.contains(p)) && !connections.isEmpty ? connection(near: p) : nil
        if h !== hoverCard { hoverCard = h; refreshPorts() }
        if hc != hoverConnection { hoverConnection = hc; updateWires() }
        if hc != nil { NSCursor.pointingHand.set() }
    }

    override func mouseExited(with event: NSEvent) {
        hoverCard = nil
        if hoverConnection != nil { hoverConnection = nil; updateWires() }
        refreshPorts()
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if linkByClick {
            if let t = card(at: p, margin: 24), let from = linkFrom?.card, t !== from { host?.workflowConnect(from.session, t.session) }
            cancelLink()
            return
        }
        if let i = connection(near: p) {
            let c = connections[i]
            let menu = NSMenu()
            let title = NSMenuItem(title: "\(c.a.handle) e \(c.b.handle) conversam entre si", action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Desconectar \(c.a.handle) e \(c.b.handle)") { [weak self] in self?.host?.workflowDisconnect(c.a, c.b) })
            menu.popUp(positioning: nil, at: p, in: self)
            return
        }
        if event.clickCount == 2 { workflow?.fitAll(animated: true); return }
        unfocusAll()
        beginPan(event)
    }

    override func mouseDragged(with event: NSEvent) { pan(event) }
    override func mouseUp(with event: NSEvent) { endPan() }
    // Botão do meio arrasta o canvas em qualquer lugar (também sobre as sessões).
    override func otherMouseDown(with event: NSEvent) { beginPan(event) }
    override func otherMouseDragged(with event: NSEvent) { pan(event) }
    override func otherMouseUp(with event: NSEvent) { endPan() }

    func beginPan(_ event: NSEvent) {
        panStart = (event.locationInWindow, workflow?.scroll.contentView.bounds.origin ?? .zero)
        NSCursor.closedHand.push()
    }

    func pan(_ event: NSEvent) {
        guard let (start, origin) = panStart, let scroll = workflow?.scroll else { return }
        let mag = scroll.magnification
        let d = NSPoint(x: (event.locationInWindow.x - start.x) / mag, y: (event.locationInWindow.y - start.y) / mag)
        scroll.contentView.scroll(to: NSPoint(x: origin.x - d.x, y: origin.y + d.y))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func endPan() {
        if panStart != nil { NSCursor.pop() }
        panStart = nil
    }
}

/// Vista que não recebe cliques (só mostra).
final class PassThroughView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Etiqueta no meio da ligação.
final class WirePill: NSView {
    private let label = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Radius.pill(22)
        label.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func set(text: String, hot: Bool) {
        label.stringValue = text
        label.textColor = hot ? .white : NSColor(white: 1, alpha: 0.75)
        layer?.backgroundColor = (hot ? CanvasStyle.blue : NSColor(white: 0.17, alpha: 1)).cgColor
        label.sizeToFit()
        frame.size = NSSize(width: label.frame.width + 20, height: 22)
        label.frame.origin = NSPoint(x: 10, y: (22 - label.frame.height) / 2)
    }
}

/// Grade de pontos atrás do canvas: desenhada só no tamanho da janela, acompanhando rolagem e zoom.
final class GridView: NSView {
    weak var scroll: NSScrollView?
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill()
        dirtyRect.fill()
        guard let scroll else { return }
        let mag = scroll.magnification
        let origin = scroll.contentView.bounds.origin
        var step = CanvasStyle.grid * mag
        while step < 12 { step *= 2 }
        let ox = -(origin.x * mag).truncatingRemainder(dividingBy: step)
        let oy = -(origin.y * mag).truncatingRemainder(dividingBy: step)
        let size: CGFloat = 1.6
        var rects: [NSRect] = []
        rects.reserveCapacity(Int((bounds.width / step + 2) * (bounds.height / step + 2)))
        var y = oy - step
        while y < bounds.maxY + step {
            var x = ox - step
            while x < bounds.maxX + step {
                rects.append(NSRect(x: x - size / 2, y: y - size / 2, width: size, height: size))
                x += step
            }
            y += step
        }
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(NSColor(white: 1, alpha: 0.09).cgColor)
        ctx.fill(rects)
    }
}

// MARK: - Pontos azuis de conexão

final class PortLayer: NSView {
    weak var canvas: WorkflowCanvas?
    private var ports: [PortView] = []
    override var isFlipped: Bool { true }

    /// Só os pontos recebem clique; o resto passa para baixo.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v is PortView ? v : nil
    }

    func show(cards: [SessionCard], activeSide: (SessionCard, WorkflowCanvas.Side)?) {
        let needed = cards.count * 4
        while ports.count < needed { let p = PortView(); p.canvas = canvas; addSubview(p); ports.append(p) }
        for (i, p) in ports.enumerated() {
            guard i < needed else { p.isHidden = true; continue }
            let card = cards[i / 4]
            let side = WorkflowCanvas.Side.allCases[i % 4]
            let a = side.anchor(card.frame, offset: 16)
            p.card = card
            p.side = side
            p.active = activeSide.map { $0.0 === card && $0.1 == side } ?? false
            p.frame = NSRect(x: a.x - 11, y: a.y - 11, width: 22, height: 22)
            p.isHidden = false
            p.needsDisplay = true
        }
    }
}

final class PortView: NSView {
    weak var canvas: WorkflowCanvas?
    weak var card: SessionCard?
    var side: WorkflowCanvas.Side = .right
    var active = false
    private var hovering = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Arraste até outra sessão para conectar"
        setAccessibilityLabel("Conectar a outra sessão")
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func draw(_ dirtyRect: NSRect) {
        let d: CGFloat = (hovering || active) ? 16 : 12
        let r = NSRect(x: bounds.midX - d / 2, y: bounds.midY - d / 2, width: d, height: d)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: r.insetBy(dx: -2, dy: -2)).fill()
        CanvasStyle.blue.setFill()
        NSBezierPath(ovalIn: r).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let card else { return }
        canvas?.beginLink(from: card, side: side, byClick: false)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let c = canvas else { return }
        c.updateLink(to: c.convert(event.locationInWindow, from: nil))
    }
    override func mouseUp(with event: NSEvent) {
        guard let c = canvas else { return }
        c.endLink(at: c.convert(event.locationInWindow, from: nil))
    }
}

// MARK: - Cabeçalho da área do dot

final class GroupHeader: NSView {
    var onAdd: (() -> Void)?
    private let chip = CALayer()
    private let name = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let add = TextButton(symbol: "plus", title: "Nova sessão")
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        chip.cornerRadius = Radius.chip
        chip.cornerCurve = .continuous
        layer?.addSublayer(chip)
        name.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        name.textColor = NSColor(white: 1, alpha: 0.9)
        count.font = NSFont.systemFont(ofSize: 12)
        count.textColor = Theme.textSecondary
        add.action = { [weak self] in self?.onAdd?() }
        addSubview(name); addSubview(count); addSubview(add)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(name n: String, count c: Int, color: NSColor) {
        name.stringValue = n
        count.stringValue = c == 1 ? "1 sessão" : "\(c) sessões"
        chip.backgroundColor = color.cgColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        chip.frame = CGRect(x: 4, y: (bounds.height - 14) / 2, width: 14, height: 14)
        CATransaction.commit()
        name.sizeToFit()
        name.frame.origin = NSPoint(x: 26, y: (bounds.height - name.frame.height) / 2)
        count.sizeToFit()
        count.frame.origin = NSPoint(x: name.frame.maxX + 8, y: (bounds.height - count.frame.height) / 2)
        add.sizeToFit()
        add.frame.origin = NSPoint(x: bounds.width - add.frame.width, y: (bounds.height - 26) / 2)
    }
}

// MARK: - Cartão de sessão

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

final class SessionCard: CanvasCard {
    let session: Session

    private let container = FlippedView()
    private let header = CardHeader()
    private let chip = CALayer()
    private let handleLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let linkButton = HeaderButton(symbol: "link", label: "Conectar a outra sessão")
    private let closeButton = HeaderButton(symbol: "xmark", label: "Fechar sessão")
    private let expandButton = HeaderButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Expandir sessão (⌘E)")
    private let body = FlippedView()
    private let resizer = CardResizer()
    /// Por cima do terminal quando a sessão não está em foco: o clique só foca, nada chega ao terminal.
    private let shield = CardShield()
    /// Estado no cabeçalho: ponto + palavra; pronta e "precisa de você" pintam o cabeçalho com um fundo suave.
    private let stateDot = CALayer()
    private let stateLabel = NSTextField(labelWithString: "")
    private var accent = NSColor.white
    private var shownActivity: SessionActivity?

    override func focusCard() {
        canvas?.focusPage(nil)
        canvas?.clearNothingFocused()
        canvas?.workflow?.host?.workflowFocus(session)
        canvas?.workflow?.reload()
    }
    override func frameDidChange() { session.canvasFrame = frame }

    init(session: Session) {
        self.session = session
        super.init(frame: NSRect(origin: .zero, size: CanvasStyle.cardSize))
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.35
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        container.wantsLayer = true
        container.layer?.backgroundColor = Theme.background.cgColor
        container.layer?.cornerRadius = CanvasStyle.cardRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        addSubview(container)

        header.wantsLayer = true
        header.layer?.backgroundColor = NSColor(white: 1, alpha: 0.04).cgColor
        header.card = self
        container.addSubview(header)
        stateDot.isHidden = true
        header.layer?.addSublayer(stateDot)
        stateLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        stateLabel.isHidden = true
        header.addSubview(stateLabel)
        chip.cornerRadius = Radius.chip
        chip.cornerCurve = .continuous
        header.layer?.addSublayer(chip)
        handleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        handleLabel.textColor = NSColor(white: 1, alpha: 0.9)
        titleLabel.font = NSFont.systemFont(ofSize: 12)
        titleLabel.textColor = Theme.textSecondary
        titleLabel.lineBreakMode = .byTruncatingTail
        header.addSubview(handleLabel)
        header.addSubview(titleLabel)
        linkButton.action = { [weak self] in
            guard let self else { return }
            self.canvas?.beginLink(from: self, side: nil, byClick: true)
        }
        closeButton.action = { [weak self] in
            guard let self else { return }
            self.canvas?.workflow?.host?.workflowClose(self.session)
        }
        expandButton.action = { [weak self] in
            guard let self else { return }
            self.canvas?.workflow?.host?.workflowExpand(self.session)
        }
        header.addSubview(expandButton)
        header.addSubview(linkButton)
        header.addSubview(closeButton)

        container.addSubview(body)
        shield.card = self
        container.addSubview(shield)
        resizer.card = self
        container.addSubview(resizer)
    }

    required init?(coder: NSCoder) { fatalError() }

    func adoptTerminal() {
        let t = session.terminal
        if t.superview !== body { t.removeFromSuperview(); body.addSubview(t) }
        t.isHidden = false
        t.alphaValue = 1
        t.autoresizingMask = [.width, .height]
        needsLayout = true
    }

    func releaseTerminal() {
        if session.terminal.superview === body { session.terminal.removeFromSuperview() }
    }

    func update(dot: Dot, number: Int, focused: Bool, linkedTo: [String]) {
        self.focused = focused
        shield.isHidden = focused
        chip.backgroundColor = Theme.accent(for: dot.name).cgColor
        if accent != Theme.accent(for: dot.name) { accent = Theme.accent(for: dot.name); shownActivity = nil }
        applyActivity(animated: false)
        handleLabel.stringValue = session.handle
        titleLabel.stringValue = session.taskTitle ?? ""
        container.layer?.borderColor = focused ? CanvasStyle.blue.cgColor : NSColor(white: 1, alpha: 0.08).cgColor
        container.layer?.borderWidth = focused ? 2 : 1
        layer?.shadowOpacity = focused ? 0.5 : 0.3
        linkButton.toolTip = linkedTo.isEmpty ? "Conectar a outra sessão" : "Conectada a \(linkedTo.joined(separator: ", ")). Clique para conectar a mais uma."
        needsLayout = true
    }

    override func layout() {
        super.layout()
        container.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: CanvasStyle.cardRadius, cornerHeight: CanvasStyle.cardRadius, transform: nil)
        let w = bounds.width, hh = Self.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: w, height: hh)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        chip.frame = CGRect(x: 14, y: (hh - 10) / 2, width: 10, height: 10)
        CATransaction.commit()
        handleLabel.sizeToFit()
        handleLabel.frame.origin = NSPoint(x: 32, y: (hh - handleLabel.frame.height) / 2)
        // Expandir fica no canto; fechar fica longe dele, para um não ser clicado no lugar do outro.
        expandButton.frame = NSRect(x: w - 32, y: (hh - 26) / 2, width: 26, height: 26)
        linkButton.frame = NSRect(x: w - 60, y: (hh - 26) / 2, width: 26, height: 26)
        closeButton.frame = NSRect(x: w - 88, y: (hh - 26) / 2, width: 26, height: 26)
        var tx = handleLabel.frame.maxX + 12
        if !stateLabel.isHidden {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            stateDot.frame = CGRect(x: tx, y: (hh - 7) / 2, width: 7, height: 7)
            stateDot.cornerRadius = Radius.pill(7)
            CATransaction.commit()
            stateLabel.sizeToFit()
            stateLabel.frame.origin = NSPoint(x: tx + 7 + 6, y: (hh - stateLabel.frame.height) / 2)
            tx = stateLabel.frame.maxX + 12
        }
        titleLabel.sizeToFit()
        titleLabel.frame = NSRect(x: tx, y: (hh - titleLabel.frame.height) / 2,
                                  width: max(0, closeButton.frame.minX - 8 - tx), height: titleLabel.frame.height)
        body.frame = NSRect(x: 0, y: hh, width: w, height: bounds.height - hh)
        session.terminal.frame = body.bounds.insetBy(dx: 10, dy: 6)
        shield.frame = body.frame
        resizer.frame = NSRect(x: w - 20, y: bounds.height - 20, width: 20, height: 20)
    }

    override func mouseDown(with event: NSEvent) { focusCard() }

    // MARK: Estado

    static let attentionRed = NSColor(srgbRed: 1.0, green: 0.30, blue: 0.27, alpha: 1)

    /// Trabalhando: ponto na cor do projeto respirando + "Trabalhando". Pronta: cabeçalho com fundo suave na cor do
    /// projeto + ponto aceso + "Pronta". Precisa de você: o mesmo em vermelho. Parada: nada.
    func applyActivity(animated: Bool) {
        let a = session.activity
        guard a != shownActivity else { return }
        shownActivity = a
        let color: NSColor = a == .attention ? Self.attentionRed : accent
        CATransaction.begin()
        CATransaction.setAnimationDuration(animated ? 0.3 : 0)
        if !animated { CATransaction.setDisableActions(true) }
        stateDot.backgroundColor = color.cgColor
        let fill: NSColor? = a == .ready ? accent.withAlphaComponent(0.16) : a == .attention ? Self.attentionRed.withAlphaComponent(0.18) : nil
        header.layer?.backgroundColor = (fill ?? NSColor(white: 1, alpha: 0.04)).cgColor
        CATransaction.commit()
        stateDot.removeAnimation(forKey: "breathe")
        stateDot.isHidden = a == .idle
        stateLabel.isHidden = a == .idle
        switch a {
        case .idle: stateLabel.stringValue = ""
        case .working: stateLabel.stringValue = "Trabalhando"
        case .ready: stateLabel.stringValue = "Pronta"
        case .attention: stateLabel.stringValue = "Precisa de você"
        }
        stateLabel.textColor = a == .working ? Theme.textSecondary : Theme.textPrimary
        if a == .working { addBreathing() }
        needsLayout = true
    }

    /// Respiração de 2 s no ponto (1 s indo, 1 s voltando), sem piscar.
    private func addBreathing() {
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1
        anim.toValue = 0.25
        anim.duration = 1
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        anim.isRemovedOnCompletion = false
        stateDot.add(anim, forKey: "breathe")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // O Core Animation tira as animações quando a camada sai da tela.
        if window != nil && session.activity == .working { addBreathing() }
    }
}

/// Camada sobre o terminal de uma sessão fora de foco: clicar foca a sessão (sem mandar o clique ao terminal).
final class CardShield: NSView {
    weak var card: CanvasCard?
    override func mouseDown(with event: NSEvent) { card?.focusCard() }
    override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
    override func otherMouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

/// Cabeçalho: arrastar move (na grade, com guias), clicar foca, clique duplo aproxima.
final class CardHeader: NSView {
    weak var card: CanvasCard?
    private var start: (mouse: NSPoint, origin: NSPoint)?
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v is NSTextField ? self : v
    }

    override func mouseDown(with event: NSEvent) {
        guard let card, let canvas = card.canvas else { return }
        if event.clickCount == 2 { canvas.workflow?.focus(card); return }
        start = (canvas.convert(event.locationInWindow, from: nil), card.frame.origin)
        card.focusCard()
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let card, let canvas = card.canvas, let s = start else { return }
        let p = canvas.convert(event.locationInWindow, from: nil)
        canvas.move(card, to: NSPoint(x: s.origin.x + p.x - s.mouse.x, y: s.origin.y + p.y - s.mouse.y))
    }

    override func mouseUp(with event: NSEvent) {
        if start != nil { NSCursor.pop() }
        start = nil
        card?.canvas?.endGesture()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

final class CardResizer: NSView {
    override var isFlipped: Bool { true }
    weak var card: CanvasCard?
    private var start: (mouse: NSPoint, size: NSSize)?

    override func mouseDown(with event: NSEvent) {
        guard let card, let canvas = card.canvas else { return }
        start = (canvas.convert(event.locationInWindow, from: nil), card.frame.size)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let card, let canvas = card.canvas, let s = start else { return }
        let p = canvas.convert(event.locationInWindow, from: nil)
        canvas.resize(card, to: NSSize(width: s.size.width + p.x - s.mouse.x, height: s.size.height + p.y - s.mouse.y))
    }
    override func mouseUp(with event: NSEvent) { start = nil; card?.canvas?.endGesture() }

    override func resetCursorRects() {
        if #available(macOS 15.0, *) {
            addCursorRect(bounds, cursor: NSCursor.frameResize(position: .bottomRight, directions: .all))
        } else {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 1, alpha: 0.3).setStroke()
        let p = NSBezierPath()
        p.lineWidth = 1.4
        p.lineCapStyle = .round
        for k in [6.0, 11.0] as [CGFloat] {
            p.move(to: NSPoint(x: bounds.maxX - 5, y: bounds.minY + 5 + (14 - k)))
            p.line(to: NSPoint(x: bounds.minX + 5 + (14 - k), y: bounds.maxY - 5))
        }
        p.stroke()
    }
}
