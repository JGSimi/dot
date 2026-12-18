import AppKit

/// Barra no topo do terminal: nome do dot, uma pílula por sessão (número, nome, ×) e "+".
/// Ocupa a faixa onde ficaria a barra de título; o espaço vazio arrasta a janela.
final class SessionBarView: NSView {
    static let height: CGFloat = 44

    var onSelect: ((Session) -> Void)?
    var onClose: ((Session) -> Void)?
    var onNew: ((SessionTool) -> Void)?
    var onPin: ((Session) -> Void)?
    private weak var dot: Dot?
    var onCanvas: (() -> Void)?

    private let dotLabel = NSTextField(labelWithString: "")
    private let tabScroll = NSScrollView()
    private let edgeFade = CAGradientLayer()
    private let tabs = FlippedView()
    private weak var activeSession: Session?
    private var revealActive = false
    private var pills: [SessionPill] = []
    private let addButton = HeaderButton(symbol: "plus", label: "Nova sessão com Claude (⌘T) ou Codex (⇧⌘T)")
    /// Canto direito: volta ao canvas (a sessão expandida encolhe de volta ao cartão).
    private let canvasButton = HeaderButton(symbol: "arrow.down.right.and.arrow.up.left", label: "Voltar ao canvas (⌘E)")

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        dotLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        dotLabel.textColor = NSColor(white: 1, alpha: 0.9)
        dotLabel.lineBreakMode = .byTruncatingTail
        addSubview(dotLabel)
        tabScroll.drawsBackground = false
        tabScroll.automaticallyAdjustsContentInsets = false
        tabScroll.wantsLayer = true
        edgeFade.startPoint = CGPoint(x: 0, y: 0.5)
        edgeFade.endPoint = CGPoint(x: 1, y: 0.5)
        tabScroll.layer?.mask = edgeFade
        tabScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateEdges),
                                               name: NSView.boundsDidChangeNotification, object: tabScroll.contentView)
        tabScroll.documentView = tabs
        addSubview(tabScroll)
        addButton.action = { [weak self] in
            guard let self, let onNew = self.onNew else { return }
            SessionTool.choose(at: self.addButton, action: onNew)
        }
        addSubview(addButton)
        canvasButton.action = { [weak self] in self?.onCanvas?() }
        addSubview(canvasButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func updateEdges() {
        let visible = tabScroll.contentView.bounds
        guard visible.width > 0 else { return }
        let fade = min(0.5, 18 / visible.width)
        let solid = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeFade.frame = tabScroll.bounds
        edgeFade.colors = [visible.minX > 0 ? clear : solid, solid, solid, visible.maxX < tabs.bounds.width - 4 ? clear : solid]
        edgeFade.locations = [0, NSNumber(value: Double(fade)), NSNumber(value: Double(1 - fade)), 1]
        CATransaction.commit()
    }

    func titleChanged(_ session: Session) {
        guard !isHidden, let index = pills.firstIndex(where: { $0.session === session }) else { return }
        pills[index].update(session: session, number: index + 1, active: session === activeSession, closable: dot?.canClose(session) ?? true)
        needsLayout = true
    }

    func reload(dot: Dot?) {
        self.dot = dot
        dotLabel.stringValue = dot?.name ?? ""
        dotLabel.toolTip = dot?.directory.path
        if activeSession !== dot?.current {
            activeSession = dot?.current
            revealActive = true
        }
        let sessions = dot?.sessions ?? []
        while pills.count > sessions.count { pills.removeLast().removeFromSuperview() }
        while pills.count < sessions.count {
            let p = SessionPill()
            p.onSelect = { [weak self] s in self?.onSelect?(s) }
            p.onClose = { [weak self] s in self?.onClose?(s) }
            p.onPin = { [weak self] s in self?.onPin?(s) }
            tabs.addSubview(p)
            pills.append(p)
        }
        for (i, (p, s)) in zip(pills, sessions).enumerated() {
            p.update(session: s, number: i + 1, active: s === dot?.current, closable: dot?.canClose(s) ?? true)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h: CGFloat = 30, y = (bounds.height - h) / 2
        dotLabel.sizeToFit()
        let labelW = min(dotLabel.frame.width, 180, max(0, bounds.width - 296))
        dotLabel.frame = NSRect(x: 14, y: y + (h - dotLabel.frame.height) / 2, width: labelW, height: dotLabel.frame.height)
        let start = dotLabel.frame.maxX + 12
        canvasButton.frame = NSRect(x: bounds.width - h - 10, y: y, width: h, height: h)
        let available = max(0, canvasButton.frame.minX - start - 44)
        let count = CGFloat(max(pills.count, 1))
        let limit = max(144, floor((available + 4) / count) - 4)
        let tabHeight: CGFloat = limit < 216 ? 38 : h
        var x: CGFloat = 0
        for p in pills {
            let width = min(max(144, p.naturalWidth), limit)
            p.frame = NSRect(x: x, y: 0, width: width, height: tabHeight)
            x += width + 4
        }
        let resized = tabScroll.frame.width != min(x, available)
        tabs.frame.size = NSSize(width: x, height: tabHeight)
        tabScroll.frame = NSRect(x: start, y: (bounds.height - tabHeight) / 2, width: min(x, available), height: tabHeight)
        if revealActive || resized, let pill = pills.first(where: { $0.session === activeSession }) {
            tabs.scrollToVisible(pill.frame.insetBy(dx: -min(16, max(0, (available - pill.frame.width) / 2)), dy: 0))
            revealActive = false
        }
        updateEdges()
        addButton.frame = NSRect(x: tabScroll.frame.maxX + 2, y: y, width: h, height: h)
    }
}

/// Pílula de uma sessão. A atual fica acesa e mostra o ×; as outras mostram o × ao passar o mouse.
final class SessionPill: HoverView {
    private(set) var session: Session?
    var onSelect: ((Session) -> Void)?
    var onClose: ((Session) -> Void)?
    var onPin: ((Session) -> Void)?
    private var active = false
    private var closable = true

    private let tool = SessionTool.claude.label(size: 11.5)
    private let number = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let close = HeaderButton(symbol: "xmark", label: "Fechar sessão (⌘W)")
    private let attention = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        highlight.cornerRadius = Radius.control
        number.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        title.font = NSFont.systemFont(ofSize: 12)
        title.lineBreakMode = .byTruncatingTail
        addSubview(tool)
        addSubview(number)
        addSubview(title)
        close.action = { [weak self] in if let s = self?.session { self?.onClose?(s) } }
        addSubview(close)
        attention.backgroundColor = Theme.caret.cgColor
        attention.cornerRadius = Radius.pill(7)
        layer?.addSublayer(attention)
    }

    required init?(coder: NSCoder) { fatalError() }

    var naturalWidth: CGFloat {
        number.sizeToFit(); title.sizeToFit()
        return 10 + number.frame.width + 6 + tool.frame.width + 6 + min(title.frame.width, 184) + 30 + 13
    }

    func update(session: Session, number n: Int, active: Bool, closable: Bool = true) {
        self.closable = closable
        self.session = session
        self.active = active
        number.stringValue = n <= 9 ? "⌘\(n)" : "\(n)"
        tool.stringValue = session.tool.name
        tool.textColor = session.tool.color
        tool.sizeToFit()
        title.stringValue = session.taskTitle ?? session.handle
        toolTip = [session.tool.name, session.handle, session.taskTitle, session.activity.label, session.pinned ? "Fixa" : nil, session.asleep ? "Fechada" : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        setAccessibilityLabel(toolTip)
        switch session.activity {
        case .attention: attention.backgroundColor = SessionCard.attentionRed.cgColor
        case .ready: attention.backgroundColor = Theme.ready.cgColor
        case .working: attention.backgroundColor = Theme.accent(for: Dot.name(for: session.directory)).cgColor
        case .idle: attention.backgroundColor = (session.needsAttention ? Theme.caret : session.tool.color).cgColor
        }
        refreshHighlight()
        needsLayout = true
    }

    override func refreshHighlight() {
        highlight.backgroundColor = NSColor(white: 1, alpha: active ? 0.11 : (hovering ? 0.05 : 0)).cgColor
        number.textColor = Theme.textSecondary
        title.textColor = active || hovering ? Theme.textPrimary : Theme.textSecondary
        close.isHidden = !closable || !(active || hovering)
    }

    override func layout() {
        super.layout()
        number.sizeToFit()
        let h = bounds.height
        let stacked = h >= 36
        let baseline = stacked ? h - 11 : h / 2
        var x: CGFloat = 10
        CATransaction.begin(); CATransaction.setDisableActions(true)
        attention.isHidden = session?.activity == .idle && session?.needsAttention != true
        attention.frame = NSRect(x: x, y: baseline - 3.5, width: 7, height: 7)
        if !attention.isHidden { x += 12 }
        number.isHidden = bounds.width < (stacked ? 125 : 206)
        number.frame.origin = NSPoint(x: x, y: baseline - number.frame.height / 2)
        if !number.isHidden { x = number.frame.maxX + 6 }
        tool.frame.origin = NSPoint(x: x, y: baseline - tool.frame.height / 2)
        close.frame = NSRect(x: bounds.width - 26, y: (h - 22) / 2, width: 22, height: 22)
        title.sizeToFit()
        let titleX: CGFloat = stacked ? 10 : tool.frame.maxX + 6
        title.frame = NSRect(x: titleX, y: (stacked ? 11 : h / 2) - title.frame.height / 2,
                             width: max(0, close.frame.minX - 4 - titleX), height: title.frame.height)
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        if let s = session, bounds.contains(convert(event.locationInWindow, from: nil)) { onSelect?(s) }
    }

    /// Botão do meio fecha, como numa aba de navegador.
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, closable, let s = session { onClose?(s) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let s = session else { return nil }
        let m = NSMenu()
        m.addItem(ClosureMenuItem(s.pinned ? "Desafixar sessão" : "Fixar sessão") { [weak self] in self?.onPin?(s) })
        if closable { m.addItem(ClosureMenuItem("Fechar sessão") { [weak self] in self?.onClose?(s) }) }
        return m
    }
}

/// Aviso rápido no centro ao trocar de dot ou de sessão.
final class SwitchHUD: NSView {
    private let blur = NSVisualEffectView()
    private let badge = CALayer()
    private let letter = NSTextField(labelWithString: "")
    private let house = NSImageView.house(size: 15)
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?
    private var generation = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        blur.material = .hudWindow
        blur.blendingMode = .withinWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = Radius.hud
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        addSubview(blur)
        badge.cornerRadius = Radius.tile
        badge.cornerCurve = .continuous
        blur.layer?.addSublayer(badge)
        letter.font = NSFont.systemFont(ofSize: 14, weight: .bold)
        letter.textColor = NSColor(white: 0.08, alpha: 1)
        letter.alignment = .center
        title.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        title.textColor = NSColor(white: 1, alpha: 0.95)
        title.alignment = .left
        title.lineBreakMode = .byTruncatingTail
        subtitle.font = NSFont.systemFont(ofSize: 12)
        subtitle.textColor = Theme.textSecondary
        subtitle.alignment = .left
        subtitle.lineBreakMode = .byTruncatingTail
        for v in [letter, house, title, subtitle] as [NSView] { blur.addSubview(v) }
        alphaValue = 0
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func flash(dot: Dot, session: Session) {
        let n = (dot.sessions.firstIndex { $0 === session } ?? 0) + 1
        badge.backgroundColor = Theme.accent(for: dot.name).cgColor
        letter.stringValue = String(dot.name.filter { $0.isLetter || $0.isNumber }.prefix(1)).uppercased()  // check-ui: ok (monograma de uma letra)
        letter.isHidden = dot.isGlobal
        house.isHidden = !dot.isGlobal
        title.stringValue = dot.name
        // Sem repetir: o nome da tarefa só entra quando o claude já deu um.
        let position = dot.sessions.count > 1 ? "\(n) de \(dot.sessions.count) sessões" : ""
        let text = [session.tool.name, position, session.taskTitle ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let detail = NSMutableAttributedString(string: text, attributes: [.foregroundColor: Theme.textSecondary])
        detail.addAttribute(.foregroundColor, value: session.tool.color, range: NSRange(location: 0, length: session.tool.name.count))
        subtitle.attributedStringValue = detail
        layoutBox()
        hideWork?.cancel()
        generation += 1
        let current = generation
        isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.1
            animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self?.animator().alphaValue = 0
            }, completionHandler: { if self?.generation == current { self?.isHidden = true } })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private func layoutBox() {
        title.sizeToFit(); subtitle.sizeToFit()
        let w = min(max(200, max(title.frame.width, subtitle.frame.width) + 76), bounds.width - 40)
        let h: CGFloat = 60
        blur.frame = NSRect(x: (bounds.width - w) / 2, y: bounds.height - SessionBarView.height - h - 12, width: w, height: h)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        badge.frame = NSRect(x: 12, y: 12, width: 36, height: 36)
        CATransaction.commit()
        letter.sizeToFit()
        letter.frame = NSRect(x: 12, y: (h - letter.frame.height) / 2, width: 36, height: letter.frame.height)
        house.frame = NSRect(x: 12, y: 12, width: 36, height: 36)
        title.frame = NSRect(x: 58, y: 31, width: w - 72, height: 20)
        subtitle.frame = NSRect(x: 58, y: 11, width: w - 72, height: 16)
    }
}
