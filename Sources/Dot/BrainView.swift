import AppKit

protocol BrainHost: AnyObject {
    /// Manda `@caminho` da nota para a sessão atual e volta para ela.
    func brainMention(_ url: URL)
}

/// Tela do brain: a galáxia de notas à esquerda, editor da nota à direita.
final class BrainView: NSView, NSSearchFieldDelegate {
    weak var host: BrainHost?
    let graph = BrainGraphView()
    private let editor = BrainEditor()
    private let toolbar = NSVisualEffectView()
    private let search = NSSearchField()
    private let createButton = TextButton(symbol: "plus", title: "Criar nota")
    private let legend = BrainLegend()
    private var watcher: BrainObserver?
    private var hasSnapshot = false
    private var editorOpen = false
    static let editorWidth: CGFloat = 440

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor

        graph.frame = bounds
        graph.brain = self
        addSubview(graph)

        editor.brain = self
        editor.isHidden = true
        addSubview(editor)

        toolbar.material = .hudWindow
        toolbar.blendingMode = .withinWindow
        toolbar.state = .active
        toolbar.wantsLayer = true
        toolbar.layer?.cornerRadius = Radius.panel
        toolbar.layer?.cornerCurve = .continuous
        addSubview(toolbar)

        search.placeholderString = "Buscar no brain"
        search.font = NSFont.systemFont(ofSize: 12)
        search.focusRingType = .none
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        toolbar.addSubview(search)

        createButton.action = { [weak self] in self?.showCreateMenu() }
        toolbar.addSubview(createButton)
        let fit = HeaderButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Ver tudo")
        fit.action = { [weak self] in self?.graph.fit(animated: true) }
        toolbar.addSubview(fit)
        let finder = HeaderButton(symbol: "folder", label: "Mostrar o brain no Finder")
        finder.action = { NSWorkspace.shared.activateFileViewerSelecting([Brain.root]) }
        toolbar.addSubview(finder)

        legend.material = .hudWindow
        legend.blendingMode = .withinWindow
        legend.state = .active
        legend.wantsLayer = true
        legend.layer?.cornerRadius = Radius.panel
        legend.layer?.cornerCurve = .continuous
        legend.onZone = { [weak self] z in self?.graph.focus(on: z.id) }
        addSubview(legend)

        Brain.prepare()
        watcher = BrainObserver(root: Brain.root) { [weak self] in self?.showSnapshot($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let fullEditor = editorOpen && bounds.width < 780
        let ew = fullEditor ? bounds.width : (editorOpen ? Self.editorWidth : 0)
        let gw = fullEditor ? bounds.width : bounds.width - ew
        graph.isHidden = fullEditor
        editor.frame = NSRect(x: bounds.width - ew, y: 0, width: ew, height: bounds.height)
        editor.isHidden = !editorOpen
        toolbar.isHidden = fullEditor
        legend.fit(maxHeight: bounds.height - 88)
        legend.isHidden = fullEditor || gw < 550 || bounds.height < legend.minimumHeight + 88

        createButton.sizeToFit()
        let searchWidth = min(190, max(72, gw - createButton.frame.width - 114))
        var x: CGFloat = 8
        search.frame = NSRect(x: x, y: 7, width: searchWidth, height: 22); x += searchWidth + 8
        createButton.frame = NSRect(x: x, y: 5, width: createButton.frame.width, height: 26); x += createButton.frame.width + 4
        for v in toolbar.subviews where v is HeaderButton { v.frame = NSRect(x: x, y: 5, width: 26, height: 26); x += 28 }
        toolbar.frame = NSRect(x: gw - (x + 6) - 14, y: bounds.height - 48, width: x + 6, height: 36)
        legend.frame.origin = NSPoint(x: 14, y: 14)
        graph.insets = NSEdgeInsets(top: 64, left: legend.isHidden ? 24 : legend.frame.maxX + 16, bottom: 40, right: 24)
        graph.frame = NSRect(x: 0, y: 0, width: gw, height: bounds.height)
        graph.overlays = [toolbar, legend].filter { !$0.isHidden }.map { graph.convert($0.frame, from: self) }
    }

    // MARK: - Dados

    func reload() {
        watcher?.invalidate()
        showSnapshot(Brain.scan())
    }

    private func showSnapshot(_ snap: Brain.Snapshot) {
        graph.load(snap)
        if !hasSnapshot && editorOpen { graph.visit(graph.selectedID) }
        hasSnapshot = true
        let notes = snap.items.filter { $0.kind == .note }.count
        let links = graph.linkCount
        legend.update(zones: graph.zones, notes: notes, links: links)
        editor.reloadFromDiskIfClean()
        editor.updateLinks(graph)
        needsLayout = true
    }

    // MARK: - Ações

    func open(_ url: URL) {
        editor.open(url)
        editor.updateLinks(graph)
        graph.selectedID = graph.id(of: url)
        if !editorOpen {
            editorOpen = true
            needsLayout = true
            layoutSubtreeIfNeeded()
        }
        if hasSnapshot { graph.visit(graph.selectedID) }
    }

    func closeEditor() {
        editor.flush()
        editorOpen = false
        graph.selectedID = nil
        needsLayout = true
        layoutSubtreeIfNeeded()
        graph.leave()
        window?.makeFirstResponder(graph)
    }

    /// "Criar nota" pergunta em qual pasta: sem pasta escondida "selecionada".
    private func showCreateMenu() {
        let menu = NSMenu()
        for z in graph.zones where !z.id.isEmpty {
            menu.addItem(ClosureMenuItem("Em \(z.name)") { [weak self] in self?.createNote(in: z.url) })
        }
        menu.addItem(ClosureMenuItem("Solta, fora das pastas") { [weak self] in self?.createNote(in: nil) })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Criar pasta…") { [weak self] in self?.createFolder(in: nil) })
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: createButton.bounds.maxY + 4), in: createButton)
    }

    func createNote(in folder: URL?) {
        let dir = folder ?? Brain.root
        let url = Brain.freeURL(in: dir, base: "nova nota", ext: "md")
        try? "".write(to: url, atomically: true, encoding: .utf8)
        reload()
        open(url)
        editor.focusTitle()
    }

    func createFolder(in parent: URL?) {
        guard let name = askName(title: "Criar pasta", button: "Criar pasta", initial: "") else { return }
        // No disco, sem acentos (os links [[estrela/nota]] das sessões dependem disso); na tela, o nome como foi digitado.
        let url = Brain.freeURL(in: parent ?? Brain.root, base: Brain.slug(name), ext: nil)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if parent == nil { Brain.setTitle(name, for: url.lastPathComponent) }
        reload()
    }

    /// Troca só o nome mostrado: a pasta fica onde está e nenhuma ligação quebra.
    func renameFolder(_ url: URL) {
        let folder = url.lastPathComponent
        guard let name = askName(title: "Renomear pasta", button: "Renomear pasta", initial: Brain.displayName(folder)) else { return }
        Brain.setTitle(name, for: folder)
        reload()
    }

    func trash(_ url: URL) {
        let isNote = url.pathExtension.lowercased() == "md"
        let a = NSAlert()
        a.messageText = isNote ? "Mover a nota “\(url.deletingPathExtension().lastPathComponent)” para o Lixo?"
                               : "Mover a pasta “\(url.lastPathComponent)” e tudo dentro dela para o Lixo?"
        a.informativeText = "As sessões deixam de ver esse conteúdo. Dá para recuperar pelo Lixo do Finder."
        a.addButton(withTitle: "Mover para o Lixo")
        a.addButton(withTitle: "Cancelar")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        if editor.url?.standardizedFileURL.path.hasPrefix(url.standardizedFileURL.path) == true { editor.close(); closeEditor() }
        try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
        reload()
    }

    func mention(_ url: URL) { editor.flush(); host?.brainMention(url) }

    /// [[link]] clicado no editor: abre a nota; se não existe, cria ao lado da nota atual.
    func followLink(_ name: String) {
        if let url = graph.url(forLinkName: name) {
            if url.pathExtension.lowercased() == "md" { open(url) } else { graph.focus(on: graph.id(of: url)) }
            return
        }
        let dir = editor.url?.deletingLastPathComponent() ?? Brain.root
        let url = dir.appendingPathComponent(Brain.fileName(name) + ".md")
        try? "".write(to: url, atomically: true, encoding: .utf8)
        reload()
        open(url)
    }

    private func askName(title: String, button: String, initial: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        field.placeholderString = "Nome"
        a.accessoryView = field
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancelar")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = field.stringValue.trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    @objc private func searchChanged() {
        graph.filter = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(insertNewline(_:)), let url = graph.firstMatchURL() {
            if url.pathExtension.lowercased() == "md" { open(url) } else { graph.focus(on: graph.id(of: url)) }
            return true
        }
        if sel == #selector(cancelOperation(_:)) {
            search.stringValue = ""; searchChanged(); window?.makeFirstResponder(graph); return true
        }
        return false
    }

    func focusSearch() { window?.makeFirstResponder(search) }
}

private extension NSBezierPath {
    /// Linha de pontos redondos do diâmetro da linha.
    func dotted(every step: CGFloat) {
        lineCapStyle = .round
        setLineDash([0, step], count: 2, phase: 0)
    }
}

/// Legenda: o que cada coisa significa, e um atalho para cada pasta.
final class BrainLegend: NSVisualEffectView {
    var onZone: ((BrainGraphView.Zone) -> Void)?
    private var rows: [NSView] = []
    /// As estrelas rolam dentro da legenda: o universo pode ter dezenas delas.
    private let zonesScroll = NSScrollView()
    private let zonesList = FlippedView()
    private var tail: [(NSView, CGFloat)] = []  // o que vem depois das estrelas, com a altura de cada linha
    private var zoneCount = 0
    private var maxHeight: CGFloat = .greatestFiniteMagnitude
    static let rowHeight: CGFloat = 24, width: CGFloat = 214
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        zonesScroll.drawsBackground = false
        zonesScroll.hasVerticalScroller = true
        zonesScroll.autohidesScrollers = true
        zonesScroll.scrollerStyle = .overlay
        zonesScroll.verticalScrollElasticity = .none
        zonesScroll.documentView = zonesList
        addSubview(zonesScroll)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Menor altura útil: o título, três estrelas e o resto.
    var minimumHeight: CGFloat { height(zonesShown: min(CGFloat(zoneCount), 3)) }

    func update(zones: [BrainGraphView.Zone], notes: Int, links: Int) {
        rows.forEach { $0.removeFromSuperview() }
        rows = []; tail = []
        zonesList.subviews.forEach { $0.removeFromSuperview() }
        func label(_ s: String, size: CGFloat = 12, alpha: CGFloat = 0.85, weight: NSFont.Weight = .regular) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.font = NSFont.systemFont(ofSize: size, weight: weight)
            l.textColor = NSColor(white: 1, alpha: alpha)
            return l
        }
        let head = label(zones.count > 12 ? "Pastas · \(zones.count)" : "Pastas", size: 11, alpha: 0.45, weight: .medium)
        head.frame.origin = NSPoint(x: 14, y: 12); head.sizeToFit(); addSubview(head); rows.append(head)
        for (k, z) in zones.enumerated() {
            let row = LegendRow(color: z.color, title: z.name, detail: z.count == 0 ? "vazia" : "\(z.count)")
            row.action = { [weak self] in self?.onZone?(z) }
            row.frame = NSRect(x: 6, y: CGFloat(k) * Self.rowHeight, width: 200, height: Self.rowHeight)
            zonesList.addSubview(row)
        }
        zoneCount = zones.count
        zonesList.frame = NSRect(x: 0, y: 0, width: Self.width - 6, height: CGFloat(zones.count) * Self.rowHeight)
        let key1 = KeyRow(kind: .dot, text: "Nota · maior = mais ligações")
        key1.frame.size = NSSize(width: 200, height: 18); tail.append((key1, 20))
        let key2 = KeyRow(kind: .line, text: "Ligação [[nome]] entre notas")
        key2.frame.size = NSSize(width: 200, height: 18); tail.append((key2, 20))
        let gestures = label("Arraste para girar, pinça para voar", size: 11, alpha: 0.62)
        gestures.sizeToFit(); tail.append((gestures, 24))
        let total = label("\(notes) \(notes == 1 ? "nota" : "notas") · \(links) \(links == 1 ? "ligação" : "ligações")", size: 11, alpha: 0.4)
        total.sizeToFit(); tail.append((total, 26))
        for (v, _) in tail { addSubview(v); rows.append(v) }
        arrange()
    }

    /// Cabe em `height`: as estrelas que sobram rolam.
    func fit(maxHeight height: CGFloat) {
        guard height != maxHeight else { return }
        maxHeight = height
        arrange()
    }

    private func height(zonesShown: CGFloat) -> CGFloat { 32 + zonesShown * Self.rowHeight + 10 + tail.reduce(0) { $0 + $1.1 } }

    private func arrange() {
        let fixed = height(zonesShown: 0)
        let shown = max(min(CGFloat(zoneCount), 3), min(CGFloat(zoneCount), floor((maxHeight - fixed) / Self.rowHeight)))
        // Meia linha à mostra avisa que a lista continua.
        let zonesHeight = shown < CGFloat(zoneCount) ? max(0, shown - 0.5) * Self.rowHeight : shown * Self.rowHeight
        zonesScroll.frame = NSRect(x: 0, y: 32, width: Self.width, height: zonesHeight)
        var y = 32 + zonesHeight + 10
        for (v, h) in tail {
            v.frame.origin = NSPoint(x: 14, y: y)
            y += h
        }
        frame.size = NSSize(width: Self.width, height: y)
    }

    final class LegendRow: HoverView {
        var action: (() -> Void)?
        init(color: NSColor, title: String, detail: String) {
            super.init(frame: .zero)
            highlight.cornerRadius = Radius.control
            let dot = NSView(frame: NSRect(x: 8, y: 7, width: 10, height: 10))
            dot.wantsLayer = true
            dot.layer?.backgroundColor = color.cgColor
            dot.layer?.cornerRadius = Radius.pill(10)
            addSubview(dot)
            let t = NSTextField(labelWithString: title)
            t.font = NSFont.systemFont(ofSize: 12)
            t.textColor = NSColor(white: 1, alpha: 0.88)
            t.sizeToFit()
            t.frame.origin = NSPoint(x: 26, y: (24 - t.frame.height) / 2)
            addSubview(t)
            let d = NSTextField(labelWithString: detail)
            d.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            d.textColor = Theme.textSecondary
            d.alignment = .right
            d.frame = NSRect(x: 140, y: (24 - 14) / 2, width: 50, height: 14)
            addSubview(d)
            toolTip = "Mostrar \(title)"
            setAccessibilityLabel(title)
            setAccessibilityRole(.button)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func refreshHighlight() {
            super.refreshHighlight()
            highlight.backgroundColor = NSColor(white: 1, alpha: hovering ? 0.08 : 0).cgColor
        }
        override func mouseUp(with event: NSEvent) { action?() }
    }

    final class KeyRow: NSView {
        enum Kind { case dot, line }
        private let kind: Kind
        init(kind: Kind, text: String) {
            self.kind = kind
            super.init(frame: .zero)
            let t = NSTextField(labelWithString: text)
            t.font = NSFont.systemFont(ofSize: 11)
            t.textColor = Theme.textSecondary
            t.sizeToFit()
            t.frame.origin = NSPoint(x: 26, y: (18 - t.frame.height) / 2)
            addSubview(t)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func draw(_ dirtyRect: NSRect) {
            NSColor(white: 1, alpha: 0.6).set()
            switch kind {
            case .dot:
                NSBezierPath(ovalIn: NSRect(x: 1, y: 6, width: 6, height: 6)).fill()
                NSBezierPath(ovalIn: NSRect(x: 9, y: 3, width: 12, height: 12)).fill()
            case .line:
                let p = NSBezierPath()
                p.move(to: NSPoint(x: 2, y: 9)); p.line(to: NSPoint(x: 20, y: 9))
                p.lineWidth = 2
                p.dotted(every: 4.5)
                p.stroke()
            }
        }
    }
}

// MARK: - Editor da nota

final class BrainEditor: NSView, NSTextViewDelegate, NSTextFieldDelegate {
    weak var brain: BrainView?
    private(set) var url: URL?
    private let chip = CALayer()
    private let folderLabel = NSTextField(labelWithString: "")
    private let titleField = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let mentionButton = TextButton(symbol: "at", title: "Mencionar na sessão")
    private let closeButton = HeaderButton(symbol: "xmark", label: "Fechar nota (Esc)")
    private let scroll = NSScrollView()
    private let text = NSTextView()
    private let linksTitle = NSTextField(labelWithString: "Ligada a")
    private let linksRow = LinkPillsView()
    private var dirty = false
    private var saveWork: DispatchWorkItem?
    private var lastSaved = ""
    private let undo = UndoManager()
    /// Desfazer só da nota: o da janela guardaria passos de um texto que já saiu da tela.
    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.background.cgColor

        chip.cornerRadius = Radius.chip
        chip.cornerCurve = .continuous
        layer?.addSublayer(chip)
        folderLabel.font = NSFont.systemFont(ofSize: 12)
        folderLabel.textColor = Theme.textSecondary
        addSubview(folderLabel)
        status.font = NSFont.systemFont(ofSize: 11)
        status.textColor = Theme.textSecondary
        addSubview(status)
        mentionButton.action = { [weak self] in if let u = self?.url { self?.brain?.mention(u) } }
        closeButton.action = { [weak self] in self?.brain?.closeEditor() }
        addSubview(mentionButton)
        addSubview(closeButton)

        titleField.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        titleField.textColor = NSColor(white: 1, alpha: 0.95)
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.placeholderString = "Nome da nota"
        titleField.delegate = self
        titleField.lineBreakMode = .byTruncatingTail
        addSubview(titleField)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.textContainerInset = NSSize(width: 0, height: 6)
        text.insertionPointColor = Theme.caret
        text.font = Self.bodyFont
        text.textColor = Self.bodyColor
        text.typingAttributes = [.font: Self.bodyFont, .foregroundColor: Self.bodyColor, .paragraphStyle: Self.paragraph]
        text.linkTextAttributes = [.foregroundColor: Theme.caret, .cursor: NSCursor.pointingHand]
        text.delegate = self
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        addSubview(scroll)

        linksTitle.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        linksTitle.textColor = Theme.textSecondary
        addSubview(linksTitle)
        linksRow.onOpen = { [weak self] u in
            if u.pathExtension.lowercased() == "md" { self?.brain?.open(u) }
        }
        addSubview(linksRow)
    }

    required init?(coder: NSCoder) { fatalError() }

    static let bodyFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    static let bodyColor = NSColor(white: 0.86, alpha: 1)
    static let paragraph: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineSpacing = 3; return p }()

    override func layout() {
        super.layout()
        let w = bounds.width, pad: CGFloat = 24
        CATransaction.begin(); CATransaction.setDisableActions(true)
        chip.frame = CGRect(x: pad, y: 21, width: 10, height: 10)
        CATransaction.commit()
        folderLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.toolTip = folderLabel.stringValue
        folderLabel.sizeToFit()
        folderLabel.frame.origin = NSPoint(x: pad + 16, y: 26 - folderLabel.frame.height / 2)
        closeButton.frame = NSRect(x: w - pad - 22, y: 14, width: 24, height: 24)
        mentionButton.sizeToFit()
        mentionButton.frame = NSRect(x: closeButton.frame.minX - 6 - mentionButton.frame.width, y: 13, width: mentionButton.frame.width, height: 26)
        status.sizeToFit()
        let room = max(0, mentionButton.frame.minX - 10 - folderLabel.frame.minX)
        status.lineBreakMode = .byTruncatingTail
        status.toolTip = status.stringValue
        status.frame.size.width = min(status.frame.width, room)
        status.frame.origin = NSPoint(x: mentionButton.frame.minX - 10 - status.frame.width, y: 26 - status.frame.height / 2)
        folderLabel.frame.size.width = max(0, min(folderLabel.frame.width, status.frame.minX - folderLabel.frame.minX - 8))
        titleField.frame = NSRect(x: pad - 2, y: 48, width: w - pad * 2 + 4, height: 30)
        let linksH = linksRow.height(forWidth: w - pad * 2)
        let bottom = linksH > 0 ? linksH + 44 : 16
        linksTitle.isHidden = linksH == 0
        linksTitle.sizeToFit()
        linksTitle.frame.origin = NSPoint(x: pad, y: bounds.height - bottom + 10)
        linksRow.frame = NSRect(x: pad, y: bounds.height - bottom + 30, width: w - pad * 2, height: linksH)
        scroll.frame = NSRect(x: pad - 4, y: 90, width: w - pad * 2 + 8, height: max(60, bounds.height - 90 - bottom))
        text.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.frame.size.width = scroll.contentSize.width
    }

    // MARK: Abrir, salvar

    func open(_ u: URL) {
        if u == url { return }
        flush()
        url = u
        let content = (try? String(contentsOf: u, encoding: .utf8)) ?? ""
        lastSaved = content
        text.string = content
        restyle()
        text.undoManager?.removeAllActions()
        dirty = false
        status.stringValue = ""
        titleField.stringValue = u.deletingPathExtension().lastPathComponent
        let rootPath = Brain.root.standardizedFileURL.path
        let folder = u.deletingLastPathComponent().standardizedFileURL.path
        let rel = folder == rootPath ? "" : String(folder.dropFirst(rootPath.count + 1))
        let region = rel.components(separatedBy: "/").first ?? ""
        folderLabel.stringValue = rel.isEmpty ? "Brain" : rel.split(separator: "/").enumerated()
            .map { $0.offset == 0 ? Brain.displayName(String($0.element)) : String($0.element) }.joined(separator: " › ")
        chip.backgroundColor = (brain?.graph.zones.first { $0.id == region }?.color ?? Brain.looseColor).cgColor
        window?.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: 0, length: 0))
        needsLayout = true
    }

    func close() { flush(); url = nil }

    func focusTitle() {
        window?.makeFirstResponder(titleField)
        titleField.currentEditor()?.selectAll(nil)
    }

    func reloadFromDiskIfClean() {
        guard let u = url else { return }
        guard FileManager.default.fileExists(atPath: u.path) else { brain?.closeEditor(); url = nil; return }
        guard !dirty, let content = try? String(contentsOf: u, encoding: .utf8), content != lastSaved else { return }
        let sel = text.selectedRange()
        lastSaved = content
        text.string = content
        restyle()
        text.setSelectedRange(NSRange(location: min(sel.location, (content as NSString).length), length: 0))
    }

    func updateLinks(_ graph: BrainGraphView) {
        linksRow.urls = url.map { graph.linkedNotes(of: $0) } ?? []
        needsLayout = true
    }

    /// Salva já o que estiver pendente.
    func flush() {
        saveWork?.cancel()
        guard dirty, let u = url else { return }
        let s = text.string
        do {
            lastSaved = try Brain.saveEdit(s, replacing: lastSaved, at: u)
            if lastSaved != s {
                let selection = text.selectedRange()
                text.string = lastSaved
                restyle()
                text.setSelectedRange(selection)
            }
            dirty = false
            status.stringValue = "Salvo"
        } catch {
            // Outra edição substituiu a nota ou uma sessão ainda detém o bloqueio.
            // Guarde o rascunho mesmo se o usuário estiver fechando o editor.
            let copy = Brain.freeURL(in: u.deletingLastPathComponent(),
                                     base: u.deletingPathExtension().lastPathComponent + "-conflito", ext: "md")
            do {
                try Data(s.utf8).write(to: copy, options: .withoutOverwriting)
                url = copy
                lastSaved = s
                dirty = false
                titleField.stringValue = copy.deletingPathExtension().lastPathComponent
                status.stringValue = "Cópia salva em outra nota"
                brain?.graph.selectedID = brain?.graph.id(of: copy)
            } catch {
                status.stringValue = "Não deu para salvar"
            }
        }
        needsLayout = true
    }

    func textDidChange(_ notification: Notification) {
        dirty = true
        status.stringValue = ""
        restyle()
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flush() }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let s = (link as? URL)?.absoluteString ?? link as? String, s.hasPrefix("dotbrain:") else { return false }
        let name = String(s.dropFirst("dotbrain:".count)).removingPercentEncoding ?? ""
        flush()
        brain?.followLink(name)
        return true
    }

    // Renomear: o nome do arquivo é o título.
    func controlTextDidEndEditing(_ obj: Notification) { renameIfNeeded() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(insertNewline(_:)) {
            renameIfNeeded()
            window?.makeFirstResponder(text)
            return true
        }
        if sel == #selector(cancelOperation(_:)) {
            titleField.stringValue = url?.deletingPathExtension().lastPathComponent ?? ""
            window?.makeFirstResponder(text)
            return true
        }
        return false
    }

    private func renameIfNeeded() {
        guard let u = url else { return }
        let name = Brain.fileName(titleField.stringValue)
        guard name != u.deletingPathExtension().lastPathComponent else { return }
        flush()
        guard url == u, !dirty else { return }
        let target = u.deletingLastPathComponent().appendingPathComponent(name + ".md")
        if FileManager.default.fileExists(atPath: target.path) {
            status.stringValue = "Já existe uma nota com esse nome"
            titleField.stringValue = u.deletingPathExtension().lastPathComponent
            needsLayout = true
            return
        }
        do {
            try FileManager.default.moveItem(at: u, to: target)
            url = target
            titleField.stringValue = name
            brain?.reload()
            brain?.graph.selectedID = brain?.graph.id(of: target)
        } catch {
            status.stringValue = "Não deu para renomear"
        }
    }

    // MARK: Destaque de markdown

    private static let heading = try! NSRegularExpression(pattern: "^#{1,6}\\s.*$", options: [.anchorsMatchLines])
    private static let bold = try! NSRegularExpression(pattern: "\\*\\*[^*\\n]+\\*\\*")
    private static let code = try! NSRegularExpression(pattern: "`[^`\\n]+`")
    private static let bullet = try! NSRegularExpression(pattern: "^\\s*([-*]|\\d+\\.)\\s", options: [.anchorsMatchLines])

    private func restyle() {
        guard let storage = text.textStorage else { return }
        let s = storage.string
        let full = NSRange(location: 0, length: (s as NSString).length)
        storage.beginEditing()
        storage.setAttributes([.font: Self.bodyFont, .foregroundColor: Self.bodyColor, .paragraphStyle: Self.paragraph], range: full)
        for m in Self.heading.matches(in: s, range: full) {
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 14, weight: .bold), .foregroundColor: NSColor.white], range: m.range)
        }
        for m in Self.bold.matches(in: s, range: full) {
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.white], range: m.range)
        }
        for m in Self.code.matches(in: s, range: full) {
            storage.addAttribute(.foregroundColor, value: NSColor(srgbRed: 0.6, green: 0.8, blue: 0.75, alpha: 1), range: m.range)
        }
        for m in Self.bullet.matches(in: s, range: full) {
            storage.addAttribute(.foregroundColor, value: Theme.textSecondary, range: m.range(at: 1))
        }
        for m in Brain.linkRegex.matches(in: s, range: full) {
            let name = (s as NSString).substring(with: m.range(at: 1))
            let enc = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? name
            storage.addAttribute(.link, value: "dotbrain:" + enc, range: m.range)
        }
        storage.endEditing()
        text.typingAttributes = [.font: Self.bodyFont, .foregroundColor: Self.bodyColor, .paragraphStyle: Self.paragraph]
    }
}

/// Pílulas das notas ligadas (clicar abre).
final class LinkPillsView: NSView {
    var onOpen: ((URL) -> Void)?
    var urls: [URL] = [] { didSet { rebuild() } }
    private var pills: [TextButton] = []
    override var isFlipped: Bool { true }

    private func rebuild() {
        pills.forEach { $0.removeFromSuperview() }
        pills = urls.map { u in
            let b = TextButton(symbol: nil, title: u.deletingPathExtension().lastPathComponent)
            b.filled = true
            b.action = { [weak self] in self?.onOpen?(u) }
            addSubview(b)
            return b
        }
        needsLayout = true
    }

    func height(forWidth w: CGFloat) -> CGFloat {
        guard !pills.isEmpty else { return 0 }
        return place(width: w, apply: false)
    }

    override func layout() { super.layout(); _ = place(width: bounds.width, apply: true) }

    private func place(width: CGFloat, apply: Bool) -> CGFloat {
        var x: CGFloat = 0, y: CGFloat = 0
        for b in pills {
            b.sizeToFit()
            let w = min(b.frame.width, width)
            if x > 0 && x + w > width { x = 0; y += 30 }
            if apply { b.frame = NSRect(x: x, y: y, width: w, height: 26) }
            x += w + 6
        }
        return y + 26
    }
}

/// Botão com texto (e ícone opcional): verbo + objeto.
final class TextButton: HoverView {
    var action: (() -> Void)?
    var filled = false { didSet { refreshHighlight() } }
    var tint: NSColor? { didSet { refreshHighlight() } }
    /// Ação principal da tela: cor de destaque.
    var primary = false { didSet { refreshHighlight() } }
    var title: String {
        get { label.stringValue }
        set { label.stringValue = newValue; setAccessibilityLabel(newValue); needsLayout = true }
    }
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let hasIcon: Bool

    init(symbol: String?, title: String) {
        hasIcon = symbol != nil
        super.init(frame: .zero)
        highlight.cornerRadius = Radius.control
        label.stringValue = title
        label.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        label.textColor = NSColor(white: 1, alpha: 0.85)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
        if let symbol {
            icon.image = .dots(symbol, side: 13)
            icon.contentTintColor = NSColor(white: 1, alpha: 0.85)
            addSubview(icon)
        }
        setAccessibilityLabel(title)
        setAccessibilityRole(.button)
        refreshHighlight()
    }

    required init?(coder: NSCoder) { fatalError() }

    func sizeToFit() {
        label.sizeToFit()
        frame.size = NSSize(width: ceil(label.frame.width) + (hasIcon ? 26 : 11) + 12, height: 26)
    }

    override func layout() {
        super.layout()
        label.sizeToFit()
        let lx: CGFloat = hasIcon ? 26 : 11
        label.alignment = hasIcon ? .left : .center
        icon.frame = NSRect(x: 9, y: (bounds.height - 14) / 2, width: 14, height: 14)
        let lw = hasIcon ? bounds.width - lx - 10 : bounds.width - 16
        label.frame = NSRect(x: hasIcon ? lx : 8, y: (bounds.height - label.frame.height) / 2, width: lw, height: label.frame.height)
    }

    override func refreshHighlight() {
        super.refreshHighlight()
        if primary {
            highlight.backgroundColor = (hovering ? Theme.caret.blended(withFraction: 0.12, of: .white) ?? Theme.caret : Theme.caret).cgColor
            label.textColor = NSColor(white: 0.08, alpha: 1)
            icon.contentTintColor = NSColor(white: 0.08, alpha: 1)
            return
        }
        if let tint {
            highlight.backgroundColor = Theme.tag.cgColor
            label.textColor = hovering ? Theme.textPrimary : tint
            icon.contentTintColor = tint
            return
        }
        let base: CGFloat = filled ? 0.07 : 0.1
        highlight.backgroundColor = NSColor(white: 1, alpha: hovering ? base + 0.08 : base).cgColor
    }

    override func accessibilityPerformPress() -> Bool { action?(); return true }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
}
