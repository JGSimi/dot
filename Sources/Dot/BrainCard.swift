import AppKit

/// Uma única janela para a memória de todos os projetos no canvas.
final class BrainMap: CanvasItem {
    static var current: BrainMap? { open.first { $0 is BrainMap } as? BrainMap }
    lazy var map = BrainCard(item: self)
    override var card: CanvasCard { map }
}

final class BrainCard: CanvasCard {
    private unowned let item: BrainMap
    let graph = BrainGraphView()
    private let header = CardHeader()
    private let title = NSTextField(labelWithString: "Brain")
    private let stats = NSTextField(labelWithString: "")
    private let reset = HeaderButton(symbol: "viewfinder", label: "Mostrar toda a galáxia", dotted: false)
    private let expand = HeaderButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Abrir Brain (⌘J)", dotted: false)
    private let close = HeaderButton(symbol: "xmark", label: "Fechar Brain no canvas (⌘W)", dotted: false)
    private let shield = CardShield()
    private let resizer = CardResizer()
    private var watcher: BrainObserver?
    private var previous: [String: Int]?
    private var summary = ""
    var activity: String { stats.stringValue }
    private var clearNotice: DispatchWorkItem?

    init(item: BrainMap) {
        self.item = item
        super.init(frame: item.frame)
        wantsLayer = true
        layer?.cornerRadius = CanvasStyle.cardRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = Theme.background.cgColor
        header.card = self
        shield.card = self
        resizer.card = self
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = .white
        stats.font = .systemFont(ofSize: 12)
        stats.textColor = Theme.textSecondary
        stats.lineBreakMode = .byTruncatingTail
        for view in [title, stats, reset, expand, close] as [NSView] { header.addSubview(view) }
        for view in [header, graph, shield, resizer] as [NSView] { addSubview(view) }
        graph.insets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        graph.openFromCanvas = { [weak self] url in self?.canvas?.workflow?.host?.workflowBrain(url) }
        expand.action = { [weak self] in self?.canvas?.workflow?.host?.workflowBrain(nil) }
        reset.action = { [weak self] in self?.graph.fit(animated: true) }
        close.action = { [weak self] in if let self { self.canvas?.closeItem(self.item) } }
        setFocused(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watcher = nil
        previous = nil
        clearNotice?.cancel()
        guard window != nil else { return }
        watcher = BrainObserver(root: item.url) { [weak self] in self?.reload($0) }
        updateVisibility()
    }

    private func reload(_ snapshot: Brain.Snapshot) {
        var versions: [String: Int] = [:]
        for note in snapshot.items where note.kind == .note { versions[note.id] = note.version }
        graph.load(snapshot)
        let stars = graph.zones.filter { !$0.id.isEmpty }.count
        let notes = graph.zones.reduce(0) { $0 + $1.count }
        let oldSummary = summary
        summary = "\(stars) \(stars == 1 ? "estrela" : "estrelas") · \(notes) \(notes == 1 ? "nota" : "notas") · \(graph.linkCount) \(graph.linkCount == 1 ? "ligação" : "ligações")"
        if previous == versions && oldSummary == summary { return }
        clearNotice?.cancel()
        stats.stringValue = summary
        defer { previous = versions }
        guard let previous else { return }
        let changed = versions.keys.filter { versions[$0] != previous[$0] }
        guard let path = changed.sorted().first else { return }
        let name = String(path.dropLast(3)).replacingOccurrences(of: "-", with: " ")
        let label = previous[path] == nil ? "Nova nota" : "Nota atualizada"
        stats.stringValue = "\(label) · \(name)" + (changed.count > 1 ? " (+\(changed.count - 1))" : "")
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            stats.stringValue = summary
        }
        clearNotice = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    func updateVisibility() { graph.isHidden = visibleRect.isEmpty }
    override var canScroll: Bool { false }
    override func frameDidChange() { item.frame = frame; updateVisibility() }
    override func focusCard() { canvas?.focusItem(item) }
    override func setFocused(_ f: Bool) {
        super.setFocused(f)
        shield.isHidden = f
        layer?.borderColor = f ? CanvasStyle.blue.cgColor : NSColor(white: 1, alpha: 0.12).cgColor
        layer?.borderWidth = f ? 2 : 1
        if f { window?.makeFirstResponder(graph) }
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = Self.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: w, height: h)
        title.frame = NSRect(x: 14, y: 10, width: 40, height: 17)
        stats.frame = NSRect(x: 60, y: 10, width: max(0, w - 156), height: 17)
        for (i, button) in [close, expand, reset].enumerated() {
            button.frame = NSRect(x: w - 32 - CGFloat(i) * 28, y: 5, width: 26, height: 26)
        }
        graph.frame = NSRect(x: 2, y: h, width: w - 4, height: bounds.height - h - 2)
        shield.frame = graph.frame
        resizer.frame = NSRect(x: w - 20, y: bounds.height - 20, width: 20, height: 20)
        updateVisibility()
    }
}
