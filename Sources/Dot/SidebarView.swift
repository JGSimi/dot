import AppKit

/// Etiqueta de nome que flutua à direita da lateral (passar o mouse ou segurar ⌘).
struct NameTag {
    let anchor: NSRect      // no sistema da lateral
    let title: String
    let shortcut: String?
}

/// Lateral: semáforos no topo, um ícone por dot, "+" para novo dot; no rodapé, o uso do plano das ferramentas
/// (um anel por ferramenta), localhost, brain, lousa e arquivos.
/// Sem textos fixos: os nomes só aparecem ao passar o mouse ou segurando ⌘.
final class SidebarView: NSView {
    static let width: CGFloat = 46

    weak var controller: MainWindowController?
    var onTagsChanged: (([NameTag]) -> Void)?

    private let lights = TrafficLightsView()
    private var items: [DotItemView] = []
    private let searchButton = IconButton(.search, label: "Buscar sessões e ações", shortcut: "⌘K")
    private let rail = NSScrollView()
    private let projects = FlippedView()
    private weak var selectedDot: Dot?
    private var revealSelection = false
    private let addButton = IconButton(.plus, label: "Abrir ou criar projeto", shortcut: "⌘N")
    private let finderButton = IconButton(.folder, label: "Arquivos", shortcut: "⌘B")
    private let brainButton = IconButton(.brain, label: "Brain", shortcut: "⌘J")
    private let boardButton = IconButton(.board, label: "Lousa", shortcut: "⌘D")
    var boardOn = false { didSet { boardButton.isOn = boardOn } }
    var brainOn = false { didSet { brainButton.isOn = brainOn } }
    private let localhostButton = IconButton(.globe, label: "Navegador", shortcut: "⌘L")
    var localhostOn = false { didSet { localhostButton.isOn = localhostOn } }
    var explorerOpen = false { didSet { finderButton.isOn = explorerOpen } }
    private var hovered: NSView?
    private let updateButton = UpdateButton()
    private var updateObserver: NSObjectProtocol?
    private var usageTiles: [UsageTile] = []
    private let usagePopover = UsagePopover()
    private var usageObserver: Any?

    var commandHeld = false {
        didSet {
            guard oldValue != commandHeld else { return }
            items.first(where: { $0.isCurrent })?.setShowNumbers(commandHeld)
            publishTags()
        }
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.rail.cgColor

        addSubview(lights)
        searchButton.action = { [weak self] in self?.controller?.toggleSearch(nil) }
        rail.drawsBackground = false
        rail.automaticallyAdjustsContentInsets = false
        rail.documentView = projects
        rail.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(publishTags),
                                               name: NSView.boundsDidChangeNotification, object: rail.contentView)
        addSubview(rail)
        addButton.action = { [weak self] in self?.showAddMenu() }
        finderButton.action = { [weak self] in self?.controller?.toggleExplorer(nil) }
        brainButton.action = { [weak self] in self?.controller?.toggleBrain(nil) }
        boardButton.action = { [weak self] in self?.controller?.toggleBoard(nil) }
        localhostButton.action = { [weak self] in self?.controller?.toggleLocalhost(nil) }
        for b in [searchButton, addButton, finderButton, boardButton, brainButton, localhostButton] {
            b.onHover = { [weak self] view, inside in self?.setHovered(view, inside) }
            (b === addButton ? projects : self).addSubview(b)
        }
        usageObserver = NotificationCenter.default.addObserver(forName: UsageMonitor.didChange, object: nil, queue: .main) { [weak self] _ in
            self?.reloadUsage()
        }
        reloadUsage()
        updateButton.action = { [weak self] in self?.controller?.installUpdate(nil) }
        updateButton.onHover = { [weak self] view, inside in self?.setHovered(view, inside) }
        addSubview(updateButton)
        updateObserver = NotificationCenter.default.addObserver(forName: Updater.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadUpdate() }
        }
        reloadUpdate()
    }

    private func reloadUpdate() {
        updateButton.version = Updater.shared.update?.version
        needsLayout = true
        publishTags()
    }

    private func showAddMenu() {
        guard let controller else { return }
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem("Abrir projeto…") { [weak controller] in controller?.newDot(nil) })
        menu.addItem(ClosureMenuItem("Criar projeto…") { [weak controller] in controller?.createProject(nil) })
        menu.addItem(.separator())
        for tool in SessionTool.allCases {
            let item = ClosureMenuItem("Nova sessão sem projeto com \(tool.name)") { [weak controller] in controller?.openGlobal(tool) }
            tool.style(item)
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: addButton.bounds.maxX + 4, y: 0), in: addButton)
    }

    /// Um anel por ferramenta encontrada (Claude Code, Codex...).
    private func reloadUsage() {
        let reports = UsageMonitor.shared.reports
        while usageTiles.count > reports.count { usageTiles.removeLast().removeFromSuperview() }
        while usageTiles.count < reports.count {
            let t = UsageTile()
            t.onHover = { [weak self] view, inside in self?.setHovered(view, inside) }
            t.onClick = { [weak self] tile in self?.usagePopover.toggle(from: tile) }
            projects.addSubview(t)
            usageTiles.append(t)
        }
        for (t, r) in zip(usageTiles, reports) { t.update(r) }
        needsLayout = true
        publishTags()
    }

    required init?(coder: NSCoder) { fatalError() }

    func reload(dots: [Dot], current: Dot?) {
        if selectedDot !== current {
            selectedDot = current
            revealSelection = true
        }
        finderButton.isHidden = dots.isEmpty
        while items.count > dots.count { items.removeLast().removeFromSuperview() }
        while items.count < dots.count {
            let v = DotItemView()
            v.onSelect = { [weak self] d in self?.controller?.select(d, feedback: true) }
            v.onClose = { [weak self] d in self?.controller?.close(d) }
            v.onPin = { [weak self] d in self?.controller?.workflowTogglePin(d) }
            v.onNewSession = { [weak self] d, tool in
                self?.controller?.workflowNewSession(in: d, tool: tool)
            }
            v.onSelectSession = { [weak self] d, s in self?.controller?.select(s, in: d, feedback: true) }
            v.onHover = { [weak self] view, inside in self?.setHovered(view, inside) }
            projects.addSubview(v)
            items.append(v)
        }
        for (i, (item, d)) in zip(items, dots).enumerated() {
            item.update(dot: d, index: i + 1, selected: d === current, showNumbers: commandHeld && d === current)
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        publishTags()
    }

    func windowKeyChanged() { lights.needsDisplay = true }

    private func setHovered(_ view: NSView, _ inside: Bool) {
        if inside { hovered = view } else if hovered === view { hovered = nil }
        publishTags()
    }

    private func tag(for view: NSView) -> NameTag? {
        guard !view.isHiddenOrHasHiddenAncestor, view.window === window else { return nil }
        let anchor = view.convert(view.bounds, to: self)
        if view.superview === projects && !rail.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) { return nil }
        if let item = view as? DotItemView, let d = item.dot {
            let n = d.sessions.count
            let title = d.asleep ? "\(d.name) · fechado" : n > 1 ? "\(d.name) · \(n) sessões" : d.name
            return NameTag(anchor: anchor, title: title, shortcut: item.index <= 9 ? "⌃\(item.index)" : nil)
        }
        if let u = view as? UsageTile {
            let (title, detail) = u.tagText
            return NameTag(anchor: anchor, title: title, shortcut: detail)
        }
        if view === updateButton { return NameTag(anchor: anchor, title: updateButton.label, shortcut: nil) }
        if let b = view as? IconButton {
            return NameTag(anchor: anchor, title: b.label, shortcut: b.shortcut)
        }
        return nil
    }

    @objc private func publishTags() {
        var tags: [NameTag] = []
        if commandHeld {
            // Segurando ⌘ ou ⌃: o nome e o atalho de tudo na lateral, dots e botões.
            let views: [NSView] = [searchButton] + items + [addButton] + usageTiles + [updateButton, localhostButton, brainButton, boardButton, finderButton]
            tags = views.compactMap { tag(for: $0) }
        } else if let h = hovered, h.isDescendant(of: self), let t = tag(for: h) {
            tags = [t]
        }
        onTagsChanged?(tags)
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        lights.frame = NSRect(x: (w - TrafficLightsView.size.width) / 2, y: 16,
                              width: TrafficLightsView.size.width, height: TrafficLightsView.size.height)
        let side = DotItemView.side, step = side + 6
        let x = (w - side) / 2
        searchButton.frame = NSRect(x: x, y: lights.frame.maxY + 12, width: side, height: side)
        // Na janela baixa os botões do pé se juntam, para sobrar um projeto inteiro à vista.
        let footerCount: CGFloat = 3 + (finderButton.isHidden ? 0 : 1) + (updateButton.isHidden ? 0 : 1)
        let room = bounds.height - 12 - footerCount * step + 6 - (searchButton.frame.maxY + 8) - 8
        let footerStep = max(side, (step - max(0, side + 2 - room) / max(1, footerCount - 1)).rounded(.down))
        finderButton.frame = NSRect(x: x, y: bounds.height - side - 12, width: side, height: side)
        boardButton.frame = finderButton.frame.offsetBy(dx: 0, dy: finderButton.isHidden ? 0 : -footerStep)
        brainButton.frame = boardButton.frame.offsetBy(dx: 0, dy: -footerStep)
        localhostButton.frame = brainButton.frame.offsetBy(dx: 0, dy: -footerStep)
        updateButton.frame = localhostButton.frame.offsetBy(dx: 0, dy: -footerStep)
        let footer = updateButton.isHidden ? localhostButton.frame.minY : updateButton.frame.minY
        let top = searchButton.frame.maxY + 8
        rail.frame = NSRect(x: 0, y: top, width: w, height: max(0, footer - top - 8))
        var y: CGFloat = 0
        for item in items {
            item.frame = NSRect(x: x, y: y, width: side, height: side)
            y += step
        }
        addButton.frame = NSRect(x: x, y: y, width: side, height: side)
        y = max(addButton.frame.maxY + 12, rail.contentSize.height - CGFloat(usageTiles.count) * step + 6)
        for tile in usageTiles {
            tile.frame = NSRect(x: x, y: y, width: side, height: side)
            y += step
        }
        let last = usageTiles.last?.frame.maxY ?? addButton.frame.maxY
        projects.frame.size = NSSize(width: w, height: max(last, rail.contentSize.height))
        if revealSelection, let item = items.first(where: { $0.isCurrent }), rail.frame.height >= side {
            projects.scrollToVisible(item.frame)
            revealSelection = false
        }
        publishTags()
    }
}

// MARK: - Etiquetas flutuantes

final class NameOverlayView: NSView {
    var tags: [NameTag] = [] { didSet { needsDisplay = true } }
    var originX: CGFloat = 0

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor(white: 1, alpha: 0.92),
        ]
        let keyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: Theme.textSecondary,
        ]
        for tag in tags {
            let title = NSAttributedString(string: tag.title, attributes: titleAttrs)
            let key = tag.shortcut.map { NSAttributedString(string: $0, attributes: keyAttrs) }
            let tw = ceil(title.size().width), kw = ceil(key?.size().width ?? 0)
            let h: CGFloat = 26
            let width = 12 + tw + (key != nil ? 10 + kw : 0) + 12
            let pill = NSRect(x: originX + 8, y: tag.anchor.midY - h / 2, width: width, height: h)

            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor(white: 0, alpha: 0.45)
            shadow.shadowBlurRadius = 10
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.set()
            Theme.tag.setFill()
            NSBezierPath(roundedRect: pill, xRadius: h / 2, yRadius: h / 2).fill()
            NSGraphicsContext.restoreGraphicsState()

            title.draw(at: NSPoint(x: pill.minX + 12, y: pill.midY - title.size().height / 2))
            key?.draw(at: NSPoint(x: pill.minX + 12 + tw + 10, y: pill.midY - key!.size().height / 2))
        }
    }
}

// MARK: - Semáforos verticais

final class TrafficLightsView: NSView {
    static let diameter: CGFloat = 12
    static let gap: CGFloat = 8
    static var size: NSSize { NSSize(width: diameter + 4, height: diameter * 3 + gap * 2 + 4) }

    private var hovering = false
    override var isFlipped: Bool { true }

    private let colors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.37, blue: 0.34, alpha: 1),
        NSColor(srgbRed: 1.00, green: 0.74, blue: 0.18, alpha: 1),
        NSColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: 1),
    ]

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    private func rect(_ i: Int) -> NSRect {
        NSRect(x: 2, y: 2 + CGFloat(i) * (Self.diameter + Self.gap), width: Self.diameter, height: Self.diameter)
    }

    override func draw(_ dirtyRect: NSRect) {
        let active = (window?.isKeyWindow ?? false) || hovering
        for i in 0..<3 {
            let r = rect(i)
            let path = NSBezierPath(ovalIn: r)
            (active ? colors[i] : NSColor(white: 0.32, alpha: 1)).setFill()
            path.fill()
            guard hovering else { continue }
            let g = NSBezierPath()
            g.lineWidth = 1.2
            g.lineCapStyle = .round
            let c = NSPoint(x: r.midX, y: r.midY), k: CGFloat = 2.6
            switch i {
            case 0:
                g.move(to: NSPoint(x: c.x - k, y: c.y - k)); g.line(to: NSPoint(x: c.x + k, y: c.y + k))
                g.move(to: NSPoint(x: c.x - k, y: c.y + k)); g.line(to: NSPoint(x: c.x + k, y: c.y - k))
            case 1:
                g.move(to: NSPoint(x: c.x - k - 0.4, y: c.y)); g.line(to: NSPoint(x: c.x + k + 0.4, y: c.y))
            default:
                g.move(to: NSPoint(x: c.x - k, y: c.y)); g.line(to: NSPoint(x: c.x + k, y: c.y))
                g.move(to: NSPoint(x: c.x, y: c.y - k)); g.line(to: NSPoint(x: c.x, y: c.y + k))
            }
            NSColor(white: 0, alpha: 0.55).setStroke()
            g.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard let w = window else { return }
        if rect(0).insetBy(dx: -3, dy: -3).contains(p) { w.performClose(nil) }
        else if rect(1).insetBy(dx: -3, dy: -3).contains(p) { w.performMiniaturize(nil) }
        else if rect(2).insetBy(dx: -3, dy: -3).contains(p) {
            if event.modifierFlags.contains(.option) { w.performZoom(nil) } else { w.toggleFullScreen(nil) }
        }
    }
}

// MARK: - Base com hover

class HoverView: NSView {
    var onHover: ((NSView, Bool) -> Void)?
    private(set) var hovering = false
    let highlight = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        highlight.cornerRadius = Theme.tileRadius
        highlight.cornerCurve = .continuous
        layer?.addSublayer(highlight)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Ícones e textos internos não roubam o clique: ele é do botão inteiro.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        if v is NSImageView || v is NSTextField { return self }
        return v
    }

    override func layout() {
        super.layout()
        highlight.frame = bounds
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; refreshHighlight(); onHover?(self, true) }
    override func mouseExited(with event: NSEvent) { hovering = false; refreshHighlight(); onHover?(self, false) }

    func refreshHighlight() {
        highlight.backgroundColor = NSColor(white: 1, alpha: hovering ? 0.07 : 0).cgColor
    }

    override func mouseDown(with event: NSEvent) {}
}

// MARK: - Ícone de um dot

/// Uma sessão: a inicial da pasta num painel de pontos. Várias: grade que se arruma sozinha, um bloco de pontos por
/// sessão (a sessão atual acesa). Segurando ⌘ no dot atual, as células mostram o número do atalho.
final class DotItemView: HoverView {
    static let side: CGFloat = 32

    private(set) var dot: Dot?
    private(set) var index = 0
    private(set) var isCurrent = false
    private var showNumbers = false
    var onSelect: ((Dot) -> Void)?
    var onClose: ((Dot) -> Void)?
    var onNewSession: ((Dot, SessionTool) -> Void)?
    var onPin: ((Dot) -> Void)?

    private let badge = DotMatrixLayer()
    private var cells: [DotMatrixLayer] = []
    private var numbers: [CATextLayer] = []
    private let attention = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer?.addSublayer(badge)

        attention.backgroundColor = Theme.caret.cgColor
        attention.borderColor = Theme.rail.cgColor
        attention.borderWidth = 2
        layer?.addSublayer(attention)
    }

    required init?(coder: NSCoder) { fatalError() }

    private var multi: Bool { (dot?.sessions.count ?? 0) > 1 }

    func update(dot: Dot, index: Int, selected: Bool, showNumbers: Bool) {
        self.dot = dot
        self.index = index
        self.isCurrent = selected
        self.showNumbers = showNumbers
        let accent = Theme.accent(for: dot.name)
        let n = dot.sessions.count

        badge.isHidden = multi
        badge.color = accent
        badge.opacity = dot.asleep ? 0.45 : selected || hovering ? 1 : 0.75
        badge.show(dot.isGlobal ? .house : .letter(for: dot.name), panel: (7, 7))

        while cells.count > (multi ? n : 0) {
            cells.removeLast().removeFromSuperlayer()
            numbers.removeLast().removeFromSuperlayer()
        }
        while cells.count < (multi ? n : 0) {
            let c = DotMatrixLayer()
            layer?.insertSublayer(c, below: attention)
            cells.append(c)
            let t = CATextLayer()
            t.alignmentMode = .center
            t.font = NSFont.systemFont(ofSize: 8, weight: .bold)
            t.fontSize = 7.5
            t.contentsScale = window?.backingScaleFactor ?? 2
            layer?.insertSublayer(t, above: c)
            numbers.append(t)
        }
        for (i, c) in cells.enumerated() {
            let s = dot.sessions[i]
            let isCur = s === dot.current
            let pending = s.activity == .attention
            c.color = pending ? SessionCard.attentionRed : s.needsAttention ? Theme.caret : accent
            c.opacity = pending || s.needsAttention ? 1 : s.asleep ? 0.18 : isCur ? (selected ? 1 : 0.8) : 0.35
            numbers[i].string = "\(i + 1)"
            // O número fica no lugar do bloco: leva junto o aviso e qual é a sessão atual.
            numbers[i].foregroundColor = (pending || s.needsAttention ? c.color : isCur ? Theme.textPrimary : Theme.textSecondary).cgColor
        }
        setShowNumbers(showNumbers)

        // Com grade, o ponto de atenção já aparece na célula; sem grade, no canto.
        let pending = dot.sessions.contains { $0.activity == .attention }
        attention.backgroundColor = (pending ? SessionCard.attentionRed : Theme.caret).cgColor
        attention.isHidden = multi || (!pending && !dot.needsAttention)
        setAccessibilityLabel(n > 1 ? "\(dot.name), \(n) sessões" : dot.name)
        refreshHighlight()
        needsLayout = true
    }

    func setShowNumbers(_ on: Bool) {
        showNumbers = on
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (i, t) in numbers.enumerated() {
            // Número no lugar dos pontos: por cima deles não dá para ler.
            t.isHidden = !on || cells[i].bounds.width < 9 || cells[i].bounds.height < 9
            cells[i].isHidden = !t.isHidden
        }
        CATransaction.commit()
    }

    override func refreshHighlight() {
        let alpha: CGFloat = isCurrent ? 0.1 : (hovering ? 0.06 : 0)
        highlight.backgroundColor = NSColor(white: 1, alpha: alpha).cgColor
        if let dot { badge.opacity = dot.asleep ? 0.45 : isCurrent || hovering ? 1 : 0.75 }
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if multi { cells.forEach { $0.ripple() } } else { badge.ripple() }
    }

    /// Colunas: 2 para até 4 sessões, 3 acima disso. A última linha estica para ocupar a largura.
    private func gridFrames(count n: Int, in area: NSRect) -> [NSRect] {
        let cols = n <= 4 ? 2 : 3
        let rows = Int(ceil(Double(n) / Double(cols)))
        let gap: CGFloat = min(2.5, area.height / CGFloat(max(rows, 1)) / 3)
        let h = (area.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
        var frames: [NSRect] = []
        for r in 0..<rows {
            let inRow = min(cols, n - r * cols)
            let w = (area.width - gap * CGFloat(inRow - 1)) / CGFloat(inRow)
            for c in 0..<inRow {
                frames.append(NSRect(x: area.minX + CGFloat(c) * (w + gap), y: area.minY + CGFloat(r) * (h + gap),
                                     width: w, height: h))
            }
        }
        return frames
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        badge.frame = bounds.insetBy(dx: 5, dy: 5)
        attention.frame = NSRect(x: bounds.maxX - 9, y: 0, width: 9, height: 9)
        attention.cornerRadius = Radius.pill(9)
        let area = bounds.insetBy(dx: 5, dy: 5)
        for (c, f) in zip(cells, gridFrames(count: cells.count, in: area)) {
            c.frame = f
            c.show(.filled(columns: max(1, Int((f.width / 3).rounded())), rows: max(1, Int((f.height / 3).rounded()))))
        }
        for (i, t) in numbers.enumerated() {
            let cb = cells[i].frame
            t.contentsScale = window?.backingScaleFactor ?? 2
            t.frame = NSRect(x: cb.minX, y: cb.midY - 5, width: cb.width, height: 10)
        }
        CATransaction.commit()
        setShowNumbers(showNumbers)
    }

    override func mouseUp(with event: NSEvent) {
        guard let d = dot else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard bounds.contains(p) else { return }
        // Clique numa célula da grade vai direto para aquela sessão.
        if multi, let i = cells.firstIndex(where: { $0.frame.insetBy(dx: -1, dy: -1).contains(p) }) {
            controllerSelect(d, session: d.sessions[i])
            return
        }
        onSelect?(d)
    }

    var onSelectSession: ((Dot, Session) -> Void)?
    private func controllerSelect(_ d: Dot, session: Session) {
        if let f = onSelectSession { f(d, session) } else { onSelect?(d) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard dot != nil else { return nil }
        let m = SessionTool.menu { [weak self] tool in
            if let d = self?.dot { self?.onNewSession?(d, tool) }
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Mostrar no Finder") { [weak self] in
            if let d = self?.dot?.directory { NSWorkspace.shared.activateFileViewerSelecting([d]) }
        })
        m.addItem(ClosureMenuItem("Copiar caminho") { [weak self] in
            guard let d = self?.dot?.directory else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(d.path, forType: .string)
        })
        m.addItem(.separator())
        let n = dot?.sessions.count ?? 1
        let pinned = dot?.pinned == true
        m.addItem(ClosureMenuItem(pinned ? "Desafixar dot" : "Fixar dot") { [weak self] in
            if let d = self?.dot { self?.onPin?(d) }
        })
        // Fixo e já fechado: não há o que fechar.
        if dot.map({ d in d.sessions.contains(where: d.canClose) }) == true {
            m.addItem(ClosureMenuItem(pinned ? "Fechar sessões" : n > 1 ? "Fechar dot e \(n) sessões" : "Fechar dot") { [weak self] in
                if let d = self?.dot { self?.onClose?(d) }
            })
        }
        return m
    }
}

// MARK: - Botão de ícone (em pontos)

final class IconButton: HoverView {
    var action: (() -> Void)?
    let label: String
    let shortcut: String?
    private let icon = DotMatrixLayer()
    var isOn = false { didSet { refreshHighlight() } }

    init(_ pattern: DotPattern, label: String, shortcut: String?) {
        self.label = label
        self.shortcut = shortcut
        super.init(frame: .zero)
        icon.pitch = 2.1
        icon.color = Theme.icon
        icon.show(pattern)
        layer?.addSublayer(icon)
        setAccessibilityLabel(label)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func refreshHighlight() {
        highlight.backgroundColor = NSColor(white: 1, alpha: isOn ? 0.1 : (hovering ? 0.06 : 0)).cgColor
        icon.color = (hovering || isOn) ? Theme.textPrimary : Theme.icon
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        icon.ripple()
    }

    override func accessibilityPerformPress() -> Bool { action?(); return true }

    override func layout() {
        super.layout()
        icon.frame = bounds
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
}

/// Versão nova pronta: bloco cheio na cor do Dot, o único da lateral, com a seta de pontos descendo.
final class UpdateButton: HoverView {
    var action: (() -> Void)?
    private let icon = DotMatrixLayer()
    private(set) var label = ""
    /// `nil` esconde o botão.
    var version: String? {
        didSet {
            guard version != oldValue else { return }
            label = version.map { "Atualizar para o Dot \($0)" } ?? ""
            setAccessibilityLabel(label)
            isHidden = version == nil
            icon.flows = version != nil
            if oldValue == nil, version != nil { arrive() }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        icon.pitch = 2.1
        icon.color = NSColor(white: 0.08, alpha: 1)
        icon.show(.download)
        layer?.addSublayer(icon)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        refreshHighlight()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Cresce até o lugar, uma vez.
    private func arrive() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for part in [highlight, icon] {
            let a = CASpringAnimation(keyPath: "transform.scale")
            a.fromValue = 0.4
            a.toValue = 1
            a.damping = 11
            a.stiffness = 180
            a.duration = a.settlingDuration
            part.add(a, forKey: "arrive")
        }
    }

    override func refreshHighlight() {
        let color = hovering ? Theme.caret.blended(withFraction: 0.18, of: .white) ?? Theme.caret : Theme.caret
        highlight.backgroundColor = color.cgColor
    }

    override func accessibilityPerformPress() -> Bool { action?(); return true }

    override func layout() {
        super.layout()
        icon.frame = bounds
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }
}
