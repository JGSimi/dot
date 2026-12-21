import AppKit

protocol WorkflowHost: AnyObject {
    var dots: [Dot] { get }
    var currentSession: Session? { get }
    var connections: [Connection] { get }
    func workflowFocus(_ session: Session)
    func workflowConnect(_ a: Session, _ b: Session)
    func workflowDisconnect(_ a: Session, _ b: Session)
    /// Liga todas as sessões do dot entre si.
    func workflowConnectAll(in dot: Dot)
    /// Mensagens trocadas pela ligação, da mais antiga para a mais nova.
    func workflowConversation(_ c: Connection) -> [LinkMessage]
    func workflowClose(_ session: Session)
    func workflowTogglePin(_ session: Session)
    func workflowTogglePin(_ dot: Dot)
    func workflowNewSession(in dot: Dot, tool: SessionTool)
    /// Abre outro arquivo a partir de um cartão (link no texto).
    func workflowOpenFile(_ url: URL)
    func workflowBrain(_ note: URL?)
    /// Sai do canvas com a sessão ocupando a janela toda.
    func workflowExpand(_ session: Session)
    /// Aceita o pedido de permissão da sessão (botão "Aceitar" do cabeçalho).
    func workflowAccept(_ session: Session)
}

/// Medidas e cores do canvas (inspirado no Freeform: grade, guias amarelas, pontos azuis de conexão).
enum CanvasStyle {
    static let grid: CGFloat = 24
    // Espaço para afastar o zoom sem encostar nas bordas superior e esquerda.
    static let layoutInset = grid * 200
    static let cardSize = NSSize(width: 816, height: 552)
    /// Arquivo: a largura da coluna de leitura e a altura da janela, para abrir em tamanho real (do cartão de sessão para cima).
    static func fileSize(viewport: NSSize) -> NSSize {
        let height = ((viewport.height - 60 - 72) / grid).rounded(.down) * grid
        return NSSize(width: cardSize.width, height: min(1008, max(cardSize.height, height)))
    }
    /// Tamanho padrão até a 0.3.4: cartão salvo assim volta no tamanho novo, reorganizado.
    static let legacyCardSize = NSSize(width: 576, height: 384)
    static let cardRadius: CGFloat = 14
    static let groupPadding: CGFloat = 20
    static let groupTop: CGFloat = 56
    static let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1, alpha: 1)
    static let guide = NSColor(srgbRed: 1, green: 0.8, blue: 0.1, alpha: 1)
    static func snap(_ v: CGFloat) -> CGFloat { (v / grid).rounded() * grid }
}

extension WorkflowHost {
    func workflowAccept(_ session: Session) {}
}

// MARK: - Vista do modo workflow

final class WorkflowView: NSView {
    weak var host: WorkflowHost?
    let scroll = NSScrollView()
    let canvas = WorkflowCanvas(frame: NSRect(x: 0, y: 0, width: 19200, height: 14400))
    private let grid = GridView()
    /// Céu de pontos bem fraco, parado em relação à janela: o canvas passa na frente.
    private let sky = DotSkyView(style: .canvas)
    private let actions = WorkflowView.panel()
    private let arrangeButton = TextButton(symbol: "rectangle.3.group", title: "Organizar")
    private let fitButton = TextButton(symbol: "viewfinder", title: "Ver tudo")
    private let more = HeaderButton(symbol: "ellipsis", label: "Mais ações do canvas")
    private let zoomBar = WorkflowView.panel()
    private let zoomLabel = TextButton(symbol: nil, title: "100%")
    private let tip = WorkflowView.panel()
    private let tipLabel = NSTextField(labelWithString: "")
    private var monitor: Any?
    var initialViewport: CanvasViewport?
    private var didInitialFit = false
    private var pendingFit: DispatchWorkItem?
    private var gesture = CanvasScrollGesture()
    /// Cartão em foco que está recebendo a rolagem.
    private weak var scrolledCard: CanvasCard?
    private var feedback = CanvasFeedback()
    private var pinching = false
    private var panButton: Int?
    private let brainButton = TextButton(symbol: "brain", title: "Ver Brain")
    private let localhostButton = TextButton(symbol: "globe", title: "Abrir página")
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
        clipsToBounds = true
        layer?.backgroundColor = Theme.canvas.cgColor

        grid.frame = bounds
        grid.autoresizingMask = [.width, .height]
        grid.scroll = scroll
        addSubview(grid)
        sky.frame = bounds
        sky.autoresizingMask = [.width, .height]
        sky.isOpen = { [weak self] p in
            guard let self else { return false }
            return !self.canvas.hasCard(at: self.canvas.convert(p, from: self.sky))
        }
        addSubview(sky)
        scroll.documentView = canvas
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.usesPredominantAxisScrolling = false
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
        arrangeButton.action = { [weak self] in self?.arrange(animated: true) }
        arrangeButton.toolTip = "Reorganizar os cartões e restaurar os tamanhos"
        fitButton.action = { [weak self] in self?.fitAll(animated: true) }
        fitButton.toolTip = "Enquadrar todos os cartões (0 no canvas)"
        brainButton.action = { [weak self] in self?.canvas.openBrain() }
        brainButton.toolTip = "Mostrar a Brain em tempo real no canvas"
        localhostButton.action = { [weak self] in self?.showServersMenu() }
        for b in [brainButton, localhostButton, arrangeButton, fitButton] { actions.addSubview(b) }
        more.action = { [weak self] in self?.showMore() }
        actions.addSubview(more)

        // Zoom embaixo à esquerda: − 100% +.
        let minus = HeaderButton(symbol: "minus", label: "Diminuir zoom")
        minus.action = { [weak self] in self?.zoomStep(1 / 1.25) }
        let plus = HeaderButton(symbol: "plus", label: "Aumentar zoom")
        plus.action = { [weak self] in self?.zoomStep(1.25) }
        zoomLabel.toolTip = "Clique para voltar a 100%. Use a pinça ou ⌘ + rolagem para dar zoom. Segure ⌥ e arraste para mover o canvas."
        zoomLabel.action = { [weak self] in self?.resetZoom() }
        zoomBar.addSubview(minus); zoomBar.addSubview(zoomLabel); zoomBar.addSubview(plus)

        tipLabel.lineBreakMode = .byTruncatingTail
        tipLabel.font = NSFont.systemFont(ofSize: 12)
        tipLabel.textColor = NSColor(white: 1, alpha: 0.75)
        tip.addSubview(tipLabel)
        addSubview(actions); addSubview(zoomBar); addSubview(tip)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Onde começam as ações do alto à direita (a barra de pedidos fica antes delas).
    var actionsMinX: CGFloat { actions.frame.minX }

    override func layout() {
        super.layout()
        let available = bounds.width - 28
        let buttons = [brainButton, localhostButton, arrangeButton, fitButton]
        buttons.forEach { $0.sizeToFit() }
        let compact = buttons
            .reduce(CGFloat(8)) { $0 + $1.frame.width + 2 } > available
        brainButton.isHidden = compact
        localhostButton.isHidden = compact
        arrangeButton.isHidden = compact
        fitButton.isHidden = compact && available < fitButton.frame.width + 40
        more.isHidden = !compact
        var x: CGFloat = 5
        for button in actions.subviews where !button.isHidden {
            let width = button === more ? 26 : button.frame.width
            button.frame = NSRect(x: x, y: 5, width: width, height: 26)
            x += width + 2
        }
        actions.frame = NSRect(x: bounds.width - x - 3 - 14, y: bounds.height - 48, width: x + 3, height: 36)

        let subs = zoomBar.subviews
        subs[0].frame = NSRect(x: 5, y: 5, width: 26, height: 26)
        zoomLabel.frame = NSRect(x: 33, y: 5, width: 62, height: 26)
        subs[2].frame = NSRect(x: 97, y: 5, width: 26, height: 26)
        zoomBar.frame = NSRect(x: 14, y: 14, width: 128, height: 36)

        tipLabel.sizeToFit()
        let tw = min(tipLabel.frame.width + 28, bounds.width - 28)
        let tx = max(zoomBar.frame.maxX + 8, (bounds.width - tw) / 2)
        let stacked = tx + tw > bounds.width - 14
        tip.frame = NSRect(x: stacked ? 14 : tx, y: stacked ? 58 : 14, width: tw, height: 36)
        tipLabel.frame = NSRect(x: 14, y: (36 - tipLabel.frame.height) / 2, width: max(0, tw - 28), height: tipLabel.frame.height)
    }

    private func showMore() {
        let menu = NSMenu()
        if fitButton.isHidden { menu.addItem(ClosureMenuItem("Ver tudo") { [weak self] in self?.fitAll(animated: true) }) }
        menu.addItem(ClosureMenuItem("Organizar cartões") { [weak self] in self?.arrange(animated: true) })
        menu.addItem(ClosureMenuItem("Ver Brain no canvas") { [weak self] in self?.canvas.openBrain() })
        menu.addItem(ClosureMenuItem("Abrir página") { [weak self] in self?.showServersMenu() })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY), in: more)
    }

    // MARK: Gestos: dois dedos movem, pinça e ⌘+rolagem dão zoom, toque duplo aproxima

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, monitor == nil {
            let mask: NSEvent.EventTypeMask = [.scrollWheel, .magnify, .smartMagnify, .keyDown,
                                              .leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                              .otherMouseDown, .otherMouseDragged, .otherMouseUp]
            monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in
                guard let self else { return e }
                return self.route(e)
            }
        } else if window == nil, let m = monitor {
            NSEvent.removeMonitor(m); monitor = nil
            interruptNavigation()
            canvas.endPan()
            panButton = nil
            pinching = false
            gesture = CanvasScrollGesture()
        }
        serverTimer?.invalidate(); serverTimer = nil
        if window != nil, host != nil {
            scanServers()
            serverTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.scanServers() }
        }
    }

    private func isOverCanvas(_ point: NSPoint) -> Bool {
        // O Brain e os controles flutuantes podem cobrir o canvas na mesma janela.
        guard let root = window?.contentView,
              let hit = root.hitTest(point) else { return false }
        return hit === scroll || hit.isDescendant(of: scroll)
    }

    private func route(_ e: NSEvent) -> NSEvent? {
        guard e.window === window, superview != nil else { return e }
        switch e.type {
        case .keyDown:
            if e.keyCode == 53, canvas.isLinking, !(window?.firstResponder is NSTextView) { canvas.cancelLink(); return nil }
        case .leftMouseDown, .otherMouseDown:
            guard isOverCanvas(e.locationInWindow) else { return e }
            interruptNavigation()
            // ⌥ e o botão do meio permitem arrastar por cima do terminal sem perder o foco.
            guard e.buttonNumber == 2 || (e.buttonNumber == 0 && e.modifierFlags.contains(.option)) else { return e }
            panButton = e.buttonNumber
            canvas.beginPan(e)
            return nil
        case .leftMouseDragged, .otherMouseDragged:
            guard panButton == e.buttonNumber else { return e }
            canvas.pan(e)
            return nil
        case .leftMouseUp, .otherMouseUp:
            guard panButton == e.buttonNumber else { return e }
            panButton = nil
            canvas.endPan()
            return nil
        case .magnify:
            if e.phase.contains(.began) || e.phase.isEmpty { pinching = isOverCanvas(e.locationInWindow) }
            guard pinching else { return e }
            interruptNavigation()
            let before = scroll.magnification
            scroll.magnify(with: e)
            zoomFeedback(from: before, to: scroll.magnification)
            if !e.phase.isDisjoint(with: [.ended, .cancelled]) { pinching = false }
            return nil
        case .smartMagnify:
            guard isOverCanvas(e.locationInWindow) else { return e }
            let p = canvas.convert(e.locationInWindow, from: nil)
            if let card = canvas.anyCard(at: p) {
                let target = fitted(card.frame.insetBy(dx: -36, dy: -36))
                let current = viewport
                if abs(current.scale - target.scale) < 0.01,
                   hypot(current.center.x - target.center.x, current.center.y - target.center.y) < 2 {
                    fitAll(animated: true)
                } else { focus(card) }
            } else { fitAll(animated: true) }
            return nil
        case .scrollWheel:
            return routeScroll(e, at: e.locationInWindow) ? nil : e
        default: break
        }
        return e
    }

    /// Mouse dentro da sessão em foco (cabeçalho e margens também): a rolagem é dela. Fora: do canvas.
    /// Devolve `false` se o evento deve seguir o caminho normal (painéis, páginas).
    func routeScroll(_ e: NSEvent, at point: NSPoint) -> Bool {
        let destination = gesture.route(phase: e.phase, momentum: e.momentumPhase) {
            self.scrolledCard = nil
            guard self.isOverCanvas(point) else { return .content }
            let card = self.canvas.anyCard(at: self.canvas.convert(point, from: nil)).flatMap { $0.focused && $0.canScroll ? $0 : nil }
            let destination = CanvasScrollGesture.destination(modifiers: e.modifierFlags, overFocused: card != nil)
            if destination == .content { self.scrolledCard = card }
            return destination
        }
        switch destination {
        case .content:
            guard let card = scrolledCard else { return false }
            // O mouse saiu com o gesto ou a inércia em curso: termina aqui, sem empurrar o canvas nem outra sessão.
            guard card.frame.contains(canvas.convert(point, from: nil)) else { return true }
            return card.scrollContent(e)
        case .zoom:
            // Soltar ⌘ durante a inércia não deve deslocar o canvas nem continuar ampliando.
            guard e.momentumPhase.isEmpty, e.scrollingDeltaY != 0 else { return true }
            let factor = CanvasScrollGesture.zoomFactor(delta: e.scrollingDeltaY, precise: e.hasPreciseScrollingDeltas)
            let anchor = canvas.convert(point, from: nil)
            zoom(by: factor, at: anchor, duration: e.hasPreciseScrollingDeltas ? 0 : 0.115)
        case .pan:
            if e.hasPreciseScrollingDeltas {
                if !e.phase.contains(.mayBegin) { interruptNavigation() }
                scroll.scrollWheel(with: e)
            } else {
                // O AppKit já troca os eixos com ⇧ na maioria dos mouses.
                var dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
                if e.modifierFlags.contains(.shift), dx == 0 { swap(&dx, &dy) }
                var target = targetViewport(for: .wheel)
                target.center.x -= dx * 36 / target.scale
                target.center.y -= dy * 36 / target.scale
                navigate(to: target, duration: 0.125, kind: .wheel)
            }
        }
        return true
    }

    private func pulse() {
        guard window?.isKeyWindow == true, Settings.canvasHaptics, feedback.allowPulse(at: CACurrentMediaTime()) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func zoomFeedback(from old: CGFloat, to new: CGFloat) {
        if feedback.crossedActualSize(from: old, to: new) { pulse() }
    }

    func alignmentChanged(x: CGFloat?, y: CGFloat?) {
        if feedback.alignment(x: x, y: y) { pulse() }
    }

    // MARK: Sincronizar com o modelo

    func reload() {
        guard let host else { return }
        let sessions = host.dots.flatMap(\.sessions)
        canvas.sync(dots: host.dots, current: host.currentSession, connections: host.connections)
        if sessions.contains(where: { $0.canvasFrame == nil }) {
            arrange(animated: false, onlyNew: sessions.contains { $0.canvasFrame != nil })
        }
        if !didInitialFit, !sessions.isEmpty, bounds.width > 100 {
            didInitialFit = true
            scheduleInitialFit()
        }
        updateTip()
        zoomChanged()
    }

    override func setFrameSize(_ newSize: NSSize) {
        // Na visão geral, manter todos os grupos visíveis. Depois de um gesto,
        // manter o ponto que o usuário estava vendo no centro da área útil.
        let old = didInitialFit && frame.size != newSize ? viewport : nil
        let overview = old != nil && canvas.contentRect().map { scroll.contentView.bounds.contains($0) } == true
        super.setFrameSize(newSize)
        if let old, newSize.width > 100, newSize.height > 100 {
            if overview { fitAll(animated: false) }
            else { navigate(to: old, duration: 0) }
        }
        if !didInitialFit, newSize.width > 100, canvas.contentRect() != nil {
            didInitialFit = true
            scheduleInitialFit()
        }
    }

    private func scheduleInitialFit() {
        if let initialViewport {
            self.initialViewport = nil
            apply(initialViewport)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.fitAll(animated: false)
            // A janela ainda pode mudar de tamanho. Qualquer gesto cancela este segundo ajuste.
            let fit = DispatchWorkItem { [weak self] in self?.fitAll(animated: false) }
            self.pendingFit = fit
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: fit)
        }
    }

    func updateTip() {
        if let from = canvas.linkSource, canvas.linkByClick {
            tipLabel.stringValue = "Esc cancela  ·  Conectar \(from.handle) a outra sessão"
            tip.isHidden = false
        } else if canvas.nothingFocused {
            tipLabel.stringValue = "⇥  ← ↑ ↓ →  Escolher     ↩  Entrar     0  Ver tudo"
            tip.isHidden = false
        } else {
            tip.isHidden = true
        }
        needsLayout = true
    }

    /// Só "Organizar" pode mover os cartões que já têm posição, inclusive ao restaurar.
    func arrange(animated: Bool, onlyNew: Bool = false) {
        guard let host else { return }
        let dots = host.dots, pages = CanvasItem.open.map(\.frame)
        let plan = CanvasArrangement.layout(counts: dots.map { $0.sessions.count }, viewport: bounds.size, pages: pages)
        for (dot, frames) in zip(dots, plan.groups) {
            let others = onlyNew ? dots.filter { $0 !== dot }.compactMap(canvas.groupRect) + pages : []
            for (session, frame) in zip(dot.sessions, frames) {
                if onlyNew && session.canvasFrame != nil { continue }
                session.canvasFrame = onlyNew
                    ? CanvasArrangement.insert(frame, grid: frames, siblings: dot.sessions.compactMap(\.canvasFrame), obstacles: others)
                    : frame
            }
        }
        if !onlyNew {
            for (item, frame) in zip(CanvasItem.open, plan.items) { item.frame = frame }
        }
        canvas.applyFrames(animated: animated && !onlyNew && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        if animated && !onlyNew { fitAll(animated: true) }
    }

    // MARK: Navegação

    private enum MotionKind { case wheel, zoom, framing }
    private struct Motion {
        let start: CanvasViewport
        let end: CanvasViewport
        let kind: MotionKind
        let time: CFTimeInterval
        let duration: CFTimeInterval
    }
    private var motion: Motion?
    private var displayLink: CADisplayLink?
    var viewport: CanvasViewport {
        let r = scroll.contentView.bounds
        return CanvasViewport(center: NSPoint(x: r.midX, y: r.midY), scale: scroll.magnification)
    }

    private func targetViewport(for kind: MotionKind) -> CanvasViewport {
        guard let motion, motion.kind == kind else { return viewport }
        return motion.end
    }

    private func fitted(_ rect: NSRect) -> CanvasViewport {
        let scale = min(1, scroll.bounds.width / rect.width, (scroll.bounds.height - 60) / rect.height)
        return CanvasViewport(center: NSPoint(x: rect.midX, y: rect.midY), scale: max(scroll.minMagnification, scale))
    }

    func fitAll(animated: Bool) {
        guard let rect = canvas.contentRect() else { return }
        navigate(to: fitted(rect.insetBy(dx: -48, dy: -48)), duration: animated ? 0.28 : 0)
    }

    func showTogether(_ rect: NSRect) {
        navigate(to: fitted(rect.insetBy(dx: -36, dy: -36)), duration: 0.26)
    }

    func focus(_ card: CanvasCard) {
        card.focusCard()
        navigate(to: fitted(card.frame.insetBy(dx: -36, dy: -36)), duration: 0.26)
    }

    private func interruptNavigation() {
        pendingFit?.cancel()
        pendingFit = nil
        displayLink?.invalidate()
        displayLink = nil
        motion = nil
    }

    /// Uma única transição interrompível. Eventos da roda se acumulam no destino, sem enfileirar animações.
    private func navigate(to target: CanvasViewport, duration: TimeInterval, kind: MotionKind = .framing) {
        pendingFit?.cancel()
        pendingFit = nil
        guard duration > 0, window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            interruptNavigation()
            apply(target)
            return
        }
        motion = Motion(start: viewport, end: target, kind: kind, time: CACurrentMediaTime(), duration: duration)
        if displayLink == nil {
            let link = self.displayLink(target: self, selector: #selector(advanceNavigation(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    @objc private func advanceNavigation(_ link: CADisplayLink) {
        guard let motion else { return }
        let t = min(1, max(0, (link.targetTimestamp - motion.time) / motion.duration))
        let eased = 1 - (1 - t) * (1 - t) * (1 - t)
        apply(motion.start.interpolated(to: motion.end, fraction: eased))
        if t >= 1 { interruptNavigation() }
    }

    private func apply(_ position: CanvasViewport) {
        let clip = scroll.contentView
        if scroll.magnification != position.scale { scroll.magnification = position.scale }
        clip.scroll(to: NSPoint(x: position.center.x - clip.bounds.width / 2,
                                y: position.center.y - clip.bounds.height / 2))
        scroll.reflectScrolledClipView(clip)
    }

    private func zoom(by factor: CGFloat, at anchor: NSPoint, duration: TimeInterval) {
        let current = viewport
        let old = duration > 0 ? targetViewport(for: .zoom).scale : current.scale
        let scale = min(scroll.maxMagnification, max(scroll.minMagnification, old * factor))
        guard scale != old else { return }
        zoomFeedback(from: old, to: scale)
        if duration == 0 {
            interruptNavigation()
            scroll.setMagnification(scale, centeredAt: anchor)
        } else {
            navigate(to: current.zoomed(to: scale, at: anchor), duration: duration, kind: .zoom)
        }
    }

    func zoomStep(_ factor: CGFloat) {
        zoom(by: factor, at: viewport.center, duration: 0.19)
    }

    private func resetZoom() {
        let current = viewport
        zoomFeedback(from: current.scale, to: 1)
        navigate(to: CanvasViewport(center: current.center, scale: 1), duration: 0.19, kind: .zoom)
    }

    private var zoomApply: DispatchWorkItem?

    @objc private func zoomChanged() {
        BrainMap.current?.map.updateVisibility()
        grid.needsDisplay = true
        // Os terminais redesenham no tamanho novo quando o zoom para (não a cada quadro da pinça).
        zoomApply?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.canvas.setTerminalZoom(self.scroll.magnification)
        }
        zoomApply = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        let title = "\(Int((scroll.magnification * 100).rounded()))%"
        if zoomLabel.title != title { zoomLabel.title = title }
    }

    /// Traz o cartão para a tela sem mudar o zoom.
    private func revealFrame(_ frame: NSRect) {
        guard !scroll.contentView.bounds.contains(frame) else { return }
        let target = CanvasViewport(center: NSPoint(x: frame.midX, y: frame.midY), scale: scroll.magnification)
        navigate(to: target, duration: 0.22)
    }

    func revealCard(_ card: CanvasCard) { revealFrame(card.frame) }

    func focusSession(_ session: Session) {
        if canvas.isLinking { canvas.cancelLink() }
        if let card = canvas.card(for: session) { focus(card) }
    }

    func reveal(_ session: Session) {
        if let frame = session.canvasFrame { revealFrame(frame) }
    }

    func detachAll() { canvas.removeAllCards() }

    // MARK: Navegador no canvas

    private func scanServers() {
        LocalServers.scan { [weak self] found in
            guard let self, self.window != nil else { return }
            self.servers = found
            let ports = Set(found.map(\.port))
            for p in WebPage.pages { p.web.updateServers(ports) }
        }
    }

    private func dot(for s: LocalServer) -> Dot? {
        guard let dir = s.directory?.standardizedFileURL.path, let host else { return nil }
        return host.dots.filter { Dot.contains(dir, in: $0.directory) }
            .max { $0.directory.path.count < $1.directory.path.count }
    }

    private func showServersMenu() {
        let menu = NSMenu()
        // Projetos abertos no Dot primeiro (o dot atual no topo), depois o resto.
        let current = host?.currentSession.flatMap { s in host?.dots.first { $0.sessions.contains { $0 === s } } }
        menu.addItem(ClosureMenuItem("Digitar endereço…") { [weak self, weak current] in
            guard let self, let window = self.window else { return }
            let alert = NSAlert()
            alert.messageText = "Abrir página no canvas"
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
            field.placeholderString = "Site ou localhost:3000"
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: "Abrir página")
            alert.addButton(withTitle: "Cancelar")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                guard let url = BrowserTarget.parse(field.stringValue) else { NSSound.beep(); return }
                self?.canvas.openPage(url, near: current)
            }
        })
        if !servers.isEmpty { menu.addItem(.separator()) }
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
            item.state = WebPage.pages.contains { $0.port == s.port } ? .on : .off
            menu.addItem(item)
        }
        let anchor = localhostButton.isHidden ? more.frame : localhostButton.frame
        menu.popUp(positioning: nil, at: NSPoint(x: anchor.minX, y: anchor.minY - 4), in: actions)
    }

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

    /// Zoom atual para os terminais dos cartões (nitidez ao afastar).
    func setTerminalZoom(_ zoom: CGFloat) {
        for card in cards.values where card.holdsTerminal {
            card.session.terminal.canvasZoom = zoom
        }
    }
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
    /// Página ou arquivo em foco.
    private(set) var focusedItem: CanvasItem?
    private var allCards: [CanvasCard] { subviews.compactMap { $0 as? CanvasCard } }

    // Ligação em andamento: arrastando um ponto azul, ou depois de clicar no botão de conectar.
    private(set) var linkSource: Session?
    private var linkFrom: (card: SessionCard, side: Side)?
    private(set) var linkByClick = false
    private var linkPoint: NSPoint?
    var isLinking: Bool { linkFrom != nil }

    private var panStart: (NSPoint, NSPoint)?
    private var dragged = false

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
                h.onAdd = { [weak self, weak dot] tool in if let dot { self?.host?.workflowNewSession(in: dot, tool: tool) } }
                h.onPin = { [weak self, weak dot] in if let dot { self?.host?.workflowTogglePin(dot) } }
                h.onConnectAll = { [weak self, weak dot] in if let dot { self?.host?.workflowConnectAll(in: dot) } }
                addSubview(h, positioned: .below, relativeTo: portLayer)
                groups[gid] = h
                return h
            }()
            let live = dot.sessions.filter { !$0.exited }
            let missing = live.enumerated().contains { i, a in
                live.dropFirst(i + 1).contains { b in !connections.contains { $0.same(a, b) } }
            }
            header.update(name: dot.name, count: dot.sessions.count, color: Theme.accent(for: dot.name), canConnectAll: missing, pinned: dot.pinned)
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
                let linked = connections.filter { $0.involves(s) }.map { $0.other(s) }.map { "\($0.tool.name) · \($0.handle)" }
                card.update(dot: dot, number: i + 1, focused: s === current && focusedItem == nil && !nothingFocused, linkedTo: linked)
                if let f = s.canvasFrame, card.frame != f { card.frame = f }
            }
        }
        for item in CanvasItem.open where item.card.superview !== self { adopt(item) }
        layoutGroups()
        refreshPorts()
        updateWires()
    }

    // MARK: Brain, páginas e arquivos

    func openBrain(root: URL = Brain.root) {
        if let existing = BrainMap.current { workflow?.focus(existing.card); return }
        let current = dots.first { dot in dot.sessions.contains { $0 === host?.currentSession } }
        let size = CanvasStyle.cardSize
        let item = BrainMap(url: root, frame: NSRect(origin: place(size, near: current), size: size))
        add(item, focus: false)
        // Mantém o teclado na sessão e enquadra os dois para acompanhar as mudanças.
        if let current, let rect = groupRect(current) {
            workflow?.showTogether(rect.union(item.frame))
        } else { workflow?.focus(item.card) }
    }

    func openPage(_ url: URL, near dot: Dot?, focus: Bool = true) {
        if let p = WebPage.pages.first(where: { $0.web.currentURL == url }) {
            p.web.reload()
            if focus { workflow?.focus(p.card) }
            return
        }
        let size = NSSize(width: CanvasStyle.grid * 32, height: CanvasStyle.grid * 24)
        add(WebPage(url: url, frame: NSRect(origin: place(size, near: dot), size: size)), focus: focus)
    }

    /// `focus: false`: só põe o cartão no lugar, sem mexer na vista nem no teclado.
    func openFile(_ url: URL, near dot: Dot?, focus: Bool = true) {
        if let f = OpenFile.files.first(where: { $0.url == url }) {
            if focus { workflow?.focus(f.card) }
            return
        }
        let size = CanvasStyle.fileSize(viewport: workflow?.bounds.size ?? .zero)
        add(OpenFile(url: url, frame: NSRect(origin: place(size, near: dot), size: size), dot: dot), focus: focus)
    }

    private func adopt(_ item: CanvasItem) {
        item.card.canvas = self
        item.card.frame = item.frame
        addSubview(item.card, positioned: .below, relativeTo: portLayer)
    }

    private func add(_ item: CanvasItem, focus: Bool) {
        CanvasItem.open.append(item)
        adopt(item)
        guard focus else { return }
        item.card.alphaValue = 0
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; item.card.animator().alphaValue = 1 }
        workflow?.focus(item.card)
    }

    /// Ao lado da área do projeto, sem cobrir nada.
    private func place(_ size: NSSize, near dot: Dot?) -> NSPoint {
        let taken = CanvasItem.open.map(\.frame) + dots.compactMap(groupRect)
        if let r = dot.flatMap(groupRect) ?? contentRect() { return CanvasArrangement.place(size, near: r, avoiding: taken) }
        let v = workflow?.scroll.contentView.bounds ?? bounds
        return NSPoint(x: CanvasStyle.snap(v.midX - size.width / 2), y: CanvasStyle.snap(v.midY - size.height / 2))
    }

    /// Fecha a página ou o arquivo. Se estava em foco, o teclado volta para a sessão atual.
    @discardableResult
    func closeItem(_ item: CanvasItem) -> Bool {
        guard item.close() else { NSSound.beep(); workflow?.focus(item.card); return false }
        let wasFocused = focusedItem === item
        CanvasItem.open.removeAll { $0 === item }
        if selectedCard === item.card { select(nil) }
        if wasFocused { focusedItem = nil }
        item.card.removeFromSuperview()
        if wasFocused, let s = host?.currentSession {
            host?.workflowFocus(s)
            workflow?.reveal(s)
        }
        workflow?.updateTip()
        return true
    }

    /// nil: nenhuma página nem arquivo em foco (a sessão atual volta a ficar em foco).
    func focusItem(_ item: CanvasItem?) {
        focusedItem = item
        if item != nil { nothingFocused = false }
        for i in CanvasItem.open where i.card.focused || i === item { i.card.setFocused(i === item) }
        if item != nil { workflow?.reload() }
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

    /// ⌃⇥: solta a sessão em foco, deixando-a escolhida; sem foco, anda entre os cartões (⇧ volta). Segurando ⌃, dá para repetir ⇥.
    func releaseOrStep(back: Bool) {
        if !nothingFocused || focusedItem != nil { unfocusAll(); return }
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        selectNext(back: back)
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
        guard !nothingFocused || focusedItem != nil else { return }
        // O cartão que estava em foco fica escolhido: as setas seguem dali.
        let was = focusedItem?.card ?? cards.values.first { $0.focused }
        nothingFocused = true
        select(was)
        focusItem(nil)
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
        for p in CanvasItem.open where p.card.frame != p.frame {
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
        CanvasItem.open.forEach { $0.card.removeFromSuperview() }
        focusedItem = nil
        CanvasItem.open.forEach { $0.card.setFocused(false) }
        cards = [:]; groups = [:]; groupBacks = [:]
    }

    func contentRect() -> NSRect? {
        let rects = dots.compactMap(groupRect) + CanvasItem.open.map(\.frame)
        guard var r = rects.first else { return nil }
        for f in rects.dropFirst() { r = r.union(f) }
        return r
    }

    func card(at p: NSPoint, margin: CGFloat) -> SessionCard? {
        subviews.reversed().compactMap { $0 as? SessionCard }.first { $0.frame.insetBy(dx: -margin, dy: -margin).contains(p) }
    }

    /// Sessão, página ou arquivo cobrindo este ponto.
    func hasCard(at p: NSPoint) -> Bool { allCards.contains { $0.frame.contains(p) } }

    fileprivate func groupRect(_ dot: Dot) -> NSRect? {
        let frames = dot.sessions.compactMap(\.canvasFrame)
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
        workflow?.alignmentChanged(x: bestX?.x, y: bestY?.y)
        setGuides(guides)
    }

    func resize(_ card: CanvasCard, to proposed: NSSize) {
        let f = card.frame
        let x = f.minX + proposed.width, y = f.minY + proposed.height
        let th = 7 / max(workflow?.scroll.magnification ?? 1, 0.2)
        let others = allCards.filter { $0 !== card }.map(\.frame)
        let alignedX = others.filter { $0.maxX >= f.minX + 360 && abs($0.maxX - x) < th }
            .min { abs($0.maxX - x) < abs($1.maxX - x) }
        let alignedY = others.filter { $0.maxY >= f.minY + 240 && abs($0.maxY - y) < th }
            .min { abs($0.maxY - y) < abs($1.maxY - y) }
        let maxX = alignedX?.maxX ?? CanvasStyle.snap(x)
        let maxY = alignedY?.maxY ?? CanvasStyle.snap(y)
        let new = NSRect(x: f.minX, y: f.minY, width: max(360, maxX - f.minX), height: max(240, maxY - f.minY))
        var guides: [(NSPoint, NSPoint)] = []
        if let o = alignedX {
            guides.append((NSPoint(x: maxX, y: min(f.minY, o.minY) - 16), NSPoint(x: maxX, y: max(new.maxY, o.maxY) + 16)))
        }
        if let o = alignedY {
            guides.append((NSPoint(x: min(f.minX, o.minX) - 16, y: maxY), NSPoint(x: max(new.maxX, o.maxX) + 16, y: maxY)))
        }
        if new != f { card.frame = new; cardChanged(card) }
        workflow?.alignmentChanged(x: alignedX?.maxX, y: alignedY?.maxY)
        setGuides(guides)
    }

    func endGesture() {
        workflow?.alignmentChanged(x: nil, y: nil)
        setGuides([])
    }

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

    func updateWires() {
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
            let waiting = c.waitingLabel
            let color = hot ? CanvasStyle.blue.cgColor : NSColor(white: 1, alpha: 0.55).cgColor
            let s = wireShapes[i], e = wireEnds[i], pill = wirePills[i]
            s.isHidden = false; e.isHidden = false; pill.isHidden = false
            s.path = g.path
            s.strokeColor = color
            s.lineWidth = hot ? 3 : 2.5
            s.lineDashPattern = waiting != nil ? [6, 6] : nil
            let ends = CGMutablePath()
            for p in [g.p1, g.p2] { ends.addEllipse(in: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)) }
            e.path = ends
            e.fillColor = color
            let total = host?.workflowConversation(c).count ?? 0
            let idle = total == 0 ? "Conectadas" : (total == 1 ? "1 mensagem" : "\(total) mensagens")
            pill.set(text: hot ? "Ver conversa" : (waiting ?? idle), hot: hot)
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
    func titleChanged(_ s: Session) { cards[ObjectIdentifier(s)]?.updateTitle() }

    func card(for session: Session) -> SessionCard? { cards[ObjectIdentifier(session)] }

    func activityChanged(_ s: Session) {
        card(for: s)?.applyActivity(animated: true)
    }

    /// Uma sessão mandou mensagem para a outra: a ligação entre elas acende por um instante.
    func flashConnection(from a: Session, to b: Session) {
        guard let i = connections.firstIndex(where: { $0.same(a, b) }), i < wireShapes.count else { return }
        let color = a.tool.color.cgColor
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
            if event.type == .rightMouseDown || event.modifierFlags.contains(.control) { wireMenu(i, at: p) } else { showConversation(i) }
            return
        }
        if event.clickCount == 2 { workflow?.fitAll(animated: true); return }
        beginPan(event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if !linkByClick, let i = connection(near: p) { wireMenu(i, at: p); return }
        super.rightMouseDown(with: event)
    }

    let conversation = ConversationPopover()

    /// Abre a conversa da ligação junto do meio dela.
    func showConversation(_ i: Int) {
        guard i < connections.count, let g = geometry(connections[i]) else { return }
        let c = connections[i]
        conversation.show(c, at: NSRect(x: g.mid.x - 1, y: g.mid.y - 12, width: 2, height: 24), in: self,
                          messages: { [weak self] in self?.host?.workflowConversation(c) ?? [] },
                          disconnect: { [weak self] in self?.host?.workflowDisconnect(c.a, c.b) })
    }

    private func wireMenu(_ i: Int, at p: NSPoint) {
        let c = connections[i]
        let menu = NSMenu()
        let title = NSMenuItem(title: "\(c.a.handle) e \(c.b.handle) conversam entre si", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Ver conversa") { [weak self] in self?.showConversation(i) })
        menu.addItem(ClosureMenuItem("Desconectar \(c.a.handle) e \(c.b.handle)") { [weak self] in self?.host?.workflowDisconnect(c.a, c.b) })
        menu.popUp(positioning: nil, at: p, in: self)
    }

    override func mouseDragged(with event: NSEvent) { pan(event) }
    override func mouseUp(with event: NSEvent) {
        if panStart != nil && !dragged { unfocusAll() }
        endPan()
    }

    func beginPan(_ event: NSEvent) {
        endPan()
        dragged = false
        panStart = (event.locationInWindow, workflow?.scroll.contentView.bounds.origin ?? .zero)
        NSCursor.closedHand.push()
    }

    func pan(_ event: NSEvent) {
        guard let (start, origin) = panStart, let scroll = workflow?.scroll else { return }
        guard dragged || hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 2 else { return }
        dragged = true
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

    private var cachedSize = NSSize.zero
    private var cachedStep: CGFloat = 0
    private var major: [NSRect] = []
    private var minor: [NSRect] = []

    override func draw(_ dirtyRect: NSRect) {
        Theme.canvas.setFill()
        dirtyRect.fill()
        guard let scroll, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let mag = scroll.magnification
        let origin = scroll.contentView.bounds.origin
        var step = CanvasStyle.grid * mag
        while step < 12 { step *= 2 }
        // Durante a rolagem basta deslocar a grade. Só o zoom e o tamanho mudam os pontos.
        if step != cachedStep || bounds.size != cachedSize {
            cachedSize = bounds.size
            cachedStep = step
            major.removeAll(keepingCapacity: true)
            minor.removeAll(keepingCapacity: true)
            let size: CGFloat = 1.6
            for row in -2...Int(bounds.height / step) + 3 {
                for column in -2...Int(bounds.width / step) + 3 {
                    let dot = NSRect(x: CGFloat(column) * step - size / 2, y: CGFloat(row) * step - size / 2,
                                     width: size, height: size)
                    if row.isMultiple(of: 2) && column.isMultiple(of: 2) { major.append(dot) }
                    else { minor.append(dot) }
                }
            }
        }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: -(origin.x * mag).truncatingRemainder(dividingBy: 2 * step),
                        y: -(origin.y * mag).truncatingRemainder(dividingBy: 2 * step))
        // Antes da troca de densidade, os pontos intermediários desaparecem gradualmente.
        let fade = min(1, (step - 12) / 8)
        ctx.setFillColor(NSColor(white: 1, alpha: 0.09).cgColor)
        ctx.fill(major)
        ctx.setAlpha(fade * fade * (3 - 2 * fade))
        ctx.fill(minor)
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
    var onAdd: ((SessionTool) -> Void)?
    var onConnectAll: (() -> Void)?
    var onPin: (() -> Void)?
    private let pin = HeaderButton(symbol: "pin", label: "Fixar dot")
    private let connectAll = TextButton(symbol: "link", title: "Conectar sessões")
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
        add.action = { [weak self] in
            guard let self, let onAdd = self.onAdd else { return }
            SessionTool.choose(at: self.add, action: onAdd)
        }
        connectAll.action = { [weak self] in self?.onConnectAll?() }
        connectAll.toolTip = "Conecta todas as sessões deste dot entre si, para conversarem pelo dot_send"
        pin.action = { [weak self] in self?.onPin?() }
        addSubview(pin)
        addSubview(name); addSubview(count); addSubview(connectAll); addSubview(add)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var wantsConnectAll = false

    func update(name n: String, count c: Int, color: NSColor, canConnectAll: Bool = false, pinned: Bool = false) {
        wantsConnectAll = canConnectAll
        pin.setPinned(pinned, pin: "Fixar dot: continua aqui com as sessões fechadas", unpin: "Desafixar dot")
        name.stringValue = n
        name.lineBreakMode = .byTruncatingMiddle
        name.toolTip = n
        count.stringValue = c == 1 ? "1 sessão" : "\(c) sessões"
        chip.backgroundColor = color.cgColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        chip.frame = CGRect(x: 4, y: (bounds.height - 14) / 2, width: 14, height: 14)
        CATransaction.commit()
        add.sizeToFit()
        add.frame.origin = NSPoint(x: bounds.width - add.frame.width, y: (bounds.height - 26) / 2)
        connectAll.sizeToFit()
        connectAll.frame.origin = NSPoint(x: add.frame.minX - connectAll.frame.width - 6, y: (bounds.height - 26) / 2)
        count.sizeToFit()
        name.sizeToFit()
        // Sem espaço para o nome, o botão some: as sessões continuam conectáveis pelos pontos azuis e pela corrente.
        connectAll.isHidden = !wantsConnectAll || connectAll.frame.minX - count.frame.width - 78 < 100
        let right = connectAll.isHidden ? add.frame.minX : connectAll.frame.minX
        let limit = max(0, right - count.frame.width - 78)
        name.frame = NSRect(x: 26, y: (bounds.height - name.frame.height) / 2, width: min(limit, name.frame.width), height: name.frame.height)
        count.frame.origin = NSPoint(x: name.frame.maxX + 8, y: (bounds.height - count.frame.height) / 2)
        pin.frame = NSRect(x: count.frame.maxX + 6, y: (bounds.height - 26) / 2, width: 26, height: 26)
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
    private let toolLabel: NSTextField
    private let handleLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let linkButton = HeaderButton(symbol: "link", label: "Conectar a outra sessão", dotted: false)
    private let closeButton = HeaderButton(symbol: "xmark", label: "Fechar sessão", dotted: false)
    private let pinButton = HeaderButton(symbol: "pin", label: "Fixar sessão", dotted: false)
    private let expandButton = HeaderButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Expandir sessão (⌘E)", dotted: false)
    private let body = FlippedView()
    private let resizer = CardResizer()
    /// Por cima do terminal quando a sessão não está em foco: o clique só foca, nada chega ao terminal.
    private let shield = CardShield()
    /// Estado no cabeçalho: ponto + palavra; pronta e "precisa de você" pintam o cabeçalho com um fundo suave.
    private let stateDot = CALayer()
    private let stateLabel = NSTextField(labelWithString: "")
    /// Pedido de permissão esperando: aceitar ali mesmo, sem entrar na sessão.
    private let acceptButton = TextButton(symbol: nil, title: "Aceitar")
    private var accent = NSColor.white
    private var shownActivity: SessionActivity?

    override func focusCard() {
        canvas?.focusItem(nil)
        canvas?.clearNothingFocused()
        canvas?.workflow?.host?.workflowFocus(session)
    }
    override func frameDidChange() { session.canvasFrame = frame }
    override var canScroll: Bool { !session.asleep }
    override func scrollContent(_ event: NSEvent) -> Bool {
        session.terminal.scrollWheel(with: event)
        return true
    }

    init(session: Session) {
        self.session = session
        toolLabel = session.tool.label()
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
        acceptButton.primary = true
        acceptButton.isHidden = true
        acceptButton.action = { [weak self] in
            guard let self else { return }
            self.canvas?.workflow?.host?.workflowAccept(self.session)
        }
        header.addSubview(acceptButton)
        chip.cornerRadius = Radius.chip
        chip.cornerCurve = .continuous
        header.layer?.addSublayer(chip)
        handleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        handleLabel.textColor = NSColor(white: 1, alpha: 0.9)
        titleLabel.font = NSFont.systemFont(ofSize: 12)
        titleLabel.textColor = Theme.textSecondary
        titleLabel.lineBreakMode = .byTruncatingTail
        header.addSubview(toolLabel)
        handleLabel.lineBreakMode = .byTruncatingMiddle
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
        pinButton.action = { [weak self] in
            guard let self else { return }
            self.canvas?.workflow?.host?.workflowTogglePin(self.session)
        }
        header.addSubview(pinButton)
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
        guard t.superview !== body else { return }
        t.removeFromSuperview()
        body.addSubview(t)
        t.canvasZoom = canvas?.workflow?.scroll.magnification ?? 1
        t.isHidden = false
        t.alphaValue = 1
        t.autoresizingMask = [.width, .height]
        needsLayout = true
    }

    var holdsTerminal: Bool { session.terminal.superview === body }

    func releaseTerminal() {
        if session.terminal.superview === body { session.terminal.removeFromSuperview() }
    }

    func updateTitle() {
        let text = session.taskTitle ?? ""
        if titleLabel.stringValue != text {
            titleLabel.stringValue = text
            titleLabel.toolTip = text
            needsLayout = true
        }
    }

    func update(dot: Dot, number: Int, focused: Bool, linkedTo: [String]) {
        self.focused = focused
        // Sessão fechada e guardada: os botões para reabrir respondem no primeiro clique.
        shield.isHidden = focused || session.asleep
        linkButton.isHidden = session.asleep
        closeButton.isHidden = !dot.canClose(session)
        pinButton.setPinned(session.pinned, pin: "Fixar sessão: ao fechar, fica aqui para reabrir", unpin: "Desafixar sessão")
        chip.backgroundColor = session.tool.color.cgColor
        if accent != Theme.accent(for: dot.name) { accent = Theme.accent(for: dot.name); shownActivity = nil }
        applyActivity(animated: false)
        handleLabel.stringValue = session.handle
        handleLabel.toolTip = session.handle
        toolLabel.stringValue = session.tool.name
        toolLabel.textColor = session.tool.color
        toolLabel.sizeToFit()
        updateTitle()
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
        toolLabel.frame.origin = NSPoint(x: 31, y: (hh - toolLabel.frame.height) / 2)
        let hx = toolLabel.frame.maxX + 8
        stateLabel.sizeToFit()
        acceptButton.sizeToFit()
        let reserved = (stateLabel.isHidden ? 0 : stateLabel.frame.width + 25) + (acceptButton.isHidden ? 0 : acceptButton.frame.width + 6)
        handleLabel.frame = NSRect(x: hx, y: (hh - handleLabel.frame.height) / 2,
                                   width: max(0, min(handleLabel.frame.width, w - hx - 124 - reserved)), height: handleLabel.frame.height)
        // Expandir fica no canto; fechar fica longe dele, para um não ser clicado no lugar do outro.
        expandButton.frame = NSRect(x: w - 32, y: (hh - 26) / 2, width: 26, height: 26)
        linkButton.frame = NSRect(x: w - 60, y: (hh - 26) / 2, width: 26, height: 26)
        closeButton.frame = NSRect(x: w - 88, y: (hh - 26) / 2, width: 26, height: 26)
        pinButton.frame = NSRect(x: w - 116, y: (hh - 26) / 2, width: 26, height: 26)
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
        if !acceptButton.isHidden {
            acceptButton.sizeToFit()
            acceptButton.frame.origin = NSPoint(x: tx - 4, y: (hh - acceptButton.frame.height) / 2)
            tx = acceptButton.frame.maxX + 10
        }
        titleLabel.sizeToFit()
        titleLabel.frame = NSRect(x: tx, y: (hh - titleLabel.frame.height) / 2,
                                  width: max(0, pinButton.frame.minX - 8 - tx), height: titleLabel.frame.height)
        body.frame = NSRect(x: 0, y: hh, width: w, height: bounds.height - hh)
        // Até atribuir o mesmo tamanho invalida o buffer inteiro do SwiftTerm.
        let terminalFrame = body.bounds.insetBy(dx: 10, dy: 6)
        if session.terminal.frame != terminalFrame { session.terminal.frame = terminalFrame }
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
        let canAccept = session.canAccept
        if acceptButton.isHidden == canAccept {
            acceptButton.isHidden = !canAccept
            if let r = session.request { acceptButton.toolTip = "Aceitar: \(r.toolName) \(r.command ?? r.path ?? r.url ?? "") (⌥⌘↩)" }
            needsLayout = true
        }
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
        stateLabel.stringValue = a.label
        stateLabel.textColor = a == .working ? Theme.textSecondary : Theme.textPrimary
        if a == .working { addBreathing() }
        needsLayout = true
    }

    /// Respiração de 2 s no ponto (1 s indo, 1 s voltando), sem piscar.
    private func addBreathing() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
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
        return (v as? NSTextField)?.isEditable == false ? self : v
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
