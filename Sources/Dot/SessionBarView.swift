import AppKit

/// Barra no topo do terminal: nome do dot, uma pílula por sessão (número, nome, ×) e "+".
/// Ocupa a faixa onde ficaria a barra de título; o espaço vazio arrasta a janela.
final class SessionBarView: NSView {
    static let height: CGFloat = 40

    var onSelect: ((Session) -> Void)?
    var onClose: ((Session) -> Void)?
    var onNew: ((SessionTool) -> Void)?
    var onCanvas: (() -> Void)?

    private let dotLabel = NSTextField(labelWithString: "")
    private let tabScroll = NSScrollView()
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

    func titleChanged(_ session: Session) {
        guard !isHidden, let index = pills.firstIndex(where: { $0.session === session }) else { return }
        pills[index].update(session: session, number: index + 1, active: session === activeSession)
        needsLayout = true
    }

    func reload(dot: Dot?) {
        dotLabel.stringValue = dot?.name ?? ""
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
            tabs.addSubview(p)
            pills.append(p)
        }
        for (i, (p, s)) in zip(pills, sessions).enumerated() {
            p.update(session: s, number: i + 1, active: s === dot?.current)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h: CGFloat = 28, y = (bounds.height - h) / 2 + 2
        dotLabel.sizeToFit()
        let labelW = min(dotLabel.frame.width, 180, max(0, bounds.width - 218))
        dotLabel.frame = NSRect(x: 14, y: y + (h - dotLabel.frame.height) / 2, width: labelW, height: dotLabel.frame.height)
        let start = dotLabel.frame.maxX + 12
        canvasButton.frame = NSRect(x: bounds.width - h - 10, y: y, width: h, height: h)
        let available = max(0, canvasButton.frame.minX - start - 44)
        let count = CGFloat(max(pills.count, 1))
        let limit = max(96, floor((available + 4) / count) - 4)
        var x: CGFloat = 0
        for p in pills {
            let width = min(p.naturalWidth, limit)
            p.frame = NSRect(x: x, y: 0, width: width, height: h)
            x += width + 4
        }
        tabs.frame.size = NSSize(width: x, height: h)
        tabScroll.frame = NSRect(x: start, y: y, width: min(x, available), height: h)
        if revealActive, let pill = pills.first(where: { $0.session === activeSession }) {
            tabs.scrollToVisible(pill.frame)
            revealActive = false
        }
        addButton.frame = NSRect(x: tabScroll.frame.maxX + 2, y: y, width: h, height: h)
    }
}

/// Pílula de uma sessão. A atual fica acesa e mostra o ×; as outras mostram o × ao passar o mouse.
final class SessionPill: HoverView {
    private(set) var session: Session?
    var onSelect: ((Session) -> Void)?
    var onClose: ((Session) -> Void)?
    private var active = false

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
        attention.cornerRadius = Radius.chip
        layer?.addSublayer(attention)
    }

    required init?(coder: NSCoder) { fatalError() }

    var naturalWidth: CGFloat {
        number.sizeToFit(); title.sizeToFit()
        return 10 + number.frame.width + 6 + tool.frame.width + 6 + min(title.frame.width, 140) + 6 + 20 + 4
    }

    func update(session: Session, number n: Int, active: Bool) {
        self.session = session
        self.active = active
        number.stringValue = n <= 9 ? "⌘\(n)" : "\(n)"
        tool.stringValue = session.tool.name
        tool.textColor = session.tool.color
        tool.sizeToFit()
        title.stringValue = session.taskTitle ?? session.handle
        toolTip = [session.tool.name, session.handle, session.taskTitle].compactMap { $0 }.joined(separator: " · ")
        setAccessibilityLabel(toolTip)
        attention.isHidden = !session.needsAttention || active
        refreshHighlight()
        needsLayout = true
    }

    override func refreshHighlight() {
        highlight.backgroundColor = NSColor(white: 1, alpha: active ? 0.11 : (hovering ? 0.05 : 0)).cgColor
        number.textColor = NSColor(white: 1, alpha: active ? 0.5 : 0.3)
        title.textColor = NSColor(white: 1, alpha: active ? 0.92 : (hovering ? 0.75 : 0.55))
        close.isHidden = !(active || hovering)
    }

    override func layout() {
        super.layout()
        number.sizeToFit()
        let h = bounds.height
        number.frame = NSRect(x: 10, y: (h - number.frame.height) / 2, width: number.frame.width, height: number.frame.height)
        close.frame = NSRect(x: bounds.width - 24, y: (h - 20) / 2, width: 20, height: 20)
        title.sizeToFit()
        number.isHidden = bounds.width < 111
        tool.frame.origin = NSPoint(x: number.isHidden ? 7 : number.frame.maxX + 6, y: (h - tool.frame.height) / 2)
        let tx = tool.frame.maxX + 6
        title.frame = NSRect(x: tx, y: (h - title.frame.height) / 2, width: max(0, close.frame.minX - 4 - tx), height: title.frame.height)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        attention.frame = NSRect(x: bounds.width - 17, y: (h - 6) / 2, width: 6, height: 6)
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        if let s = session, bounds.contains(convert(event.locationInWindow, from: nil)) { onSelect?(s) }
    }

    /// Botão do meio fecha, como numa aba de navegador.
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2, let s = session { onClose?(s) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let s = session else { return nil }
        let m = NSMenu()
        m.addItem(ClosureMenuItem("Fechar sessão") { [weak self] in self?.onClose?(s) })
        return m
    }
}

/// Aviso rápido no centro ao trocar de dot ou de sessão.
final class SwitchHUD: NSView {
    private let blur = NSVisualEffectView()
    private let badge = CALayer()
    private let letter = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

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
        badge.cornerRadius = Radius.pill(18)
        badge.cornerCurve = .continuous
        blur.layer?.addSublayer(badge)
        letter.font = NSFont.systemFont(ofSize: 18, weight: .bold)
        letter.textColor = NSColor(white: 0.08, alpha: 1)
        letter.alignment = .center
        title.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        title.textColor = NSColor(white: 1, alpha: 0.95)
        title.alignment = .center
        title.lineBreakMode = .byTruncatingTail
        subtitle.font = NSFont.systemFont(ofSize: 12)
        subtitle.textColor = Theme.textSecondary
        subtitle.alignment = .center
        subtitle.lineBreakMode = .byTruncatingTail
        for v in [letter, title, subtitle] { blur.addSubview(v) }
        alphaValue = 0
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func flash(dot: Dot, session: Session) {
        let n = (dot.sessions.firstIndex { $0 === session } ?? 0) + 1
        badge.backgroundColor = Theme.accent(for: dot.name).cgColor
        letter.stringValue = String(dot.name.filter { $0.isLetter || $0.isNumber }.prefix(1)).uppercased()  // check-ui: ok (monograma de uma letra)
        title.stringValue = dot.name
        // Sem repetir: o nome da tarefa só entra quando o claude já deu um.
        let position = dot.sessions.count > 1 ? "\(n) de \(dot.sessions.count) sessões" : ""
        let text = [session.tool.name, position, session.taskTitle ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        let detail = NSMutableAttributedString(string: text, attributes: [.foregroundColor: Theme.textSecondary])
        detail.addAttribute(.foregroundColor, value: session.tool.color, range: NSRange(location: 0, length: session.tool.name.count))
        subtitle.attributedStringValue = detail
        layoutBox()
        hideWork?.cancel()
        isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.1
            animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                self?.animator().alphaValue = 0
            }, completionHandler: { self?.isHidden = true })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private func layoutBox() {
        title.sizeToFit(); subtitle.sizeToFit()
        let w = min(max(200, max(title.frame.width, subtitle.frame.width) + 48), bounds.width - 40)
        let h: CGFloat = 132
        blur.frame = NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        // A vista de desfoque não é "flipped": y cresce para cima.
        badge.frame = NSRect(x: w / 2 - 20, y: h - 20 - 40, width: 40, height: 40)
        CATransaction.commit()
        letter.sizeToFit()
        letter.frame = NSRect(x: w / 2 - 20, y: h - 20 - 40 + (40 - letter.frame.height) / 2, width: 40, height: letter.frame.height)
        title.frame = NSRect(x: 16, y: 38, width: w - 32, height: 20)
        subtitle.frame = NSRect(x: 16, y: 18, width: w - 32, height: 16)
    }
}
