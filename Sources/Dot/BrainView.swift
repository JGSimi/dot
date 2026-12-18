import AppKit

protocol BrainHost: AnyObject {
    /// Manda `@caminho` da nota para a sessão atual e volta para ela.
    func brainMention(_ url: URL)
}

/// Tela do brain: teia de neurônios à esquerda, editor da nota à direita.
final class BrainView: NSView, NSSearchFieldDelegate {
    weak var host: BrainHost?
    private let sky = DotSkyView(style: .brain)
    let graph = BrainGraphView()
    private let editor = BrainEditor()
    private let toolbar = NSVisualEffectView()
    private let search = NSSearchField()
    private let createButton = TextButton(symbol: "plus", title: "Criar nota")
    private let legend = BrainLegend()
    private var watcher: FileTree?
    private var editorOpen = false
    private var initialFit = true
    static let editorWidth: CGFloat = 440

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor

        addSubview(sky)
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
        reload()
        // Atualiza sozinho quando uma sessão grava no brain.
        watcher = FileTree(directory: Brain.root)
        watcher?.onChange = { [weak self] _ in self?.reload() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let fullEditor = editorOpen && bounds.width < 780
        let ew = fullEditor ? bounds.width : (editorOpen ? Self.editorWidth : 0)
        let gw = fullEditor ? bounds.width : bounds.width - ew
        graph.frame = NSRect(x: 0, y: 0, width: gw, height: bounds.height)
        graph.isHidden = fullEditor
        sky.frame = graph.frame
        sky.isHidden = fullEditor
        editor.frame = NSRect(x: bounds.width - ew, y: 0, width: ew, height: bounds.height)
        editor.isHidden = !editorOpen
        toolbar.isHidden = fullEditor
        legend.isHidden = fullEditor || gw < 550 || bounds.height < legend.frame.height + 88

        createButton.sizeToFit()
        let searchWidth = min(190, max(72, gw - createButton.frame.width - 114))
        var x: CGFloat = 8
        search.frame = NSRect(x: x, y: 7, width: searchWidth, height: 22); x += searchWidth + 8
        createButton.frame = NSRect(x: x, y: 5, width: createButton.frame.width, height: 26); x += createButton.frame.width + 4
        for v in toolbar.subviews where v is HeaderButton { v.frame = NSRect(x: x, y: 5, width: 26, height: 26); x += 28 }
        toolbar.frame = NSRect(x: gw - (x + 6) - 14, y: bounds.height - 48, width: x + 6, height: 36)
        legend.frame.origin = NSPoint(x: 14, y: 14)
        graph.insets = NSEdgeInsets(top: 64, left: legend.isHidden ? 24 : legend.frame.maxX + 16, bottom: 54, right: 24)
        if initialFit && gw > 100 {
            initialFit = false
            graph.fit(animated: false)
        }
    }

    // MARK: - Dados

    func reload() {
        let snap = Brain.scan()
        graph.load(snap)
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
        graph.ensureVisible(graph.selectedID)
        graph.needsDisplay = true
    }

    func closeEditor() {
        editor.flush()
        editorOpen = false
        graph.selectedID = nil
        needsLayout = true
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
        let url = Brain.freeURL(in: parent ?? Brain.root, base: Brain.fileName(name), ext: nil)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        reload()
    }

    func renameFolder(_ url: URL) {
        guard let name = askName(title: "Renomear pasta", button: "Renomear pasta", initial: url.lastPathComponent) else { return }
        let target = url.deletingLastPathComponent().appendingPathComponent(Brain.fileName(name), isDirectory: true)
        guard target != url, !FileManager.default.fileExists(atPath: target.path) else { return }
        try? FileManager.default.moveItem(at: url, to: target)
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

// MARK: - Teia

/// Cada pasta de primeiro nível é uma região colorida; cada ponto é uma nota; cada linha é uma ligação [[...]].
final class BrainGraphView: NSView {
    weak var brain: BrainView?

    final class Node {
        let item: Brain.Item
        var pos: CGPoint
        var vel = CGVector.zero
        var degree = 0
        var fixed = false
        init(item: Brain.Item, pos: CGPoint) { self.item = item; self.pos = pos }
        var radius: CGFloat { 5 + min(6, CGFloat(degree) * 1.3) }
    }

    struct Zone {
        let id: String          // pasta ("" = notas soltas na raiz)
        let name: String
        let url: URL
        let color: NSColor
        var center: CGPoint     // âncora fixa que puxa as notas
        var radius: CGFloat
        var count: Int
        var drawCenter: CGPoint = .zero  // centro do círculo desenhado, justo em volta das notas
    }

    /// Área livre para a teia (a legenda e a barra ficam por cima).
    var insets = NSEdgeInsets(top: 60, left: 20, bottom: 20, right: 20)

    private var nodes: [Node] = []
    private var index: [String: Int] = [:]
    private(set) var zones: [Zone] = []
    private var zoneIndex: [String: Int] = [:]
    private var edges: [(a: Int, b: Int)] = []
    var linkCount: Int { edges.count }
    private var neighbors: [[Int]] = []
    private var timer: Timer?
    private var ticks = 0

    private var origin = CGPoint.zero
    private var scale: CGFloat = 1
    private var didFit = false

    private var hovered: Int?
    private var hoveredZone: Int?
    var selectedID: String? { didSet { needsDisplay = true } }
    var filter = "" { didSet { needsDisplay = true } }

    private var dragNode: Int?
    private var dragMoved = false
    private var panLast: CGPoint?
    private var mouse = CGPoint.zero

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: Carregar

    func load(_ snap: Brain.Snapshot) {
        let old = Dictionary(uniqueKeysWithValues: nodes.map { ($0.item.id, $0) })
        let folders = snap.items.filter { $0.kind == .folder && !$0.id.contains("/") }
        let notes = snap.items.filter { $0.kind == .note }
        let colors = Brain.colors(for: folders.map(\.id) + [""])

        // Regiões: as pastas de primeiro nível, mais "Soltas" se houver nota na raiz.
        var zs: [Zone] = folders.sorted { a, b in
            let ka = Brain.regions.firstIndex(of: a.id) ?? 99, kb = Brain.regions.firstIndex(of: b.id) ?? 99
            return ka != kb ? ka < kb : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }.map { Zone(id: $0.id, name: Brain.displayName($0.name), url: $0.url, color: colors[$0.id] ?? Brain.looseColor, center: .zero, radius: 50, count: 0) }
        if notes.contains(where: { $0.region.isEmpty }) {
            zs.insert(Zone(id: "", name: "Soltas", url: Brain.root, color: Brain.looseColor, center: .zero, radius: 50, count: 0), at: 0)
        }
        for n in notes { if let i = zs.firstIndex(where: { $0.id == n.region }) { zs[i].count += 1 } }

        // Centros fixos num anel, cada região com espaço proporcional ao número de notas.
        let sizes = zs.map { 70 + 44 * sqrt(CGFloat(max($0.count, 1))) }
        let ring = max(sizes.reduce(0) { $0 + $1 * 2 + 40 } / (2 * .pi), (sizes.max() ?? 60) * 1.2)
        var angle: CGFloat = -.pi / 2
        let total = sizes.reduce(0) { $0 + $1 * 2 + 40 }
        for i in zs.indices {
            let span = (sizes[i] * 2 + 40) / total * 2 * .pi
            let a = angle + span / 2
            zs[i].center = zs.count == 1 ? .zero : CGPoint(x: cos(a) * ring, y: sin(a) * ring)
            zs[i].radius = sizes[i]
            angle += span
        }
        zones = zs
        zoneIndex = Dictionary(uniqueKeysWithValues: zs.enumerated().map { ($1.id, $0) })

        var newNodes: [Node] = []
        var newIndex: [String: Int] = [:]
        for it in notes {
            let n: Node
            if let o = old[it.id] {
                n = Node(item: it, pos: o.pos); n.vel = o.vel; n.fixed = o.fixed
            } else {
                let c = zoneIndex[it.region].map { zones[$0].center } ?? .zero
                let a = CGFloat.random(in: 0..<(2 * .pi)), d = CGFloat.random(in: 10...40)
                n = Node(item: it, pos: CGPoint(x: c.x + cos(a) * d, y: c.y + sin(a) * d))
            }
            newIndex[it.id] = newNodes.count
            newNodes.append(n)
        }
        nodes = newNodes
        index = newIndex
        edges = snap.edges.compactMap { e in
            guard e.2, let a = index[e.0], let b = index[e.1] else { return nil }
            return (a, b)
        }
        neighbors = Array(repeating: [], count: nodes.count)
        for e in edges {
            neighbors[e.a].append(e.b); neighbors[e.b].append(e.a)
            nodes[e.a].degree += 1; nodes[e.b].degree += 1
        }
        hovered = nil
        updateZoneRadii()
        if old.count != nodes.count || old.isEmpty { kick() }
        needsDisplay = true
    }

    func id(of url: URL) -> String? {
        let rootPath = Brain.root.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        guard p.hasPrefix(rootPath + "/") else { return nil }
        return String(p.dropFirst(rootPath.count + 1))
    }

    func url(forLinkName name: String) -> URL? {
        var key = name.trimmingCharacters(in: .whitespaces).lowercased()
        if key.hasSuffix(".md") { key = String(key.dropLast(3)) }
        if let n = nodes.first(where: { $0.item.name.lowercased() == key || String($0.item.id.dropLast(3)).lowercased() == key }) {
            return n.item.url
        }
        return zones.first { $0.name.lowercased() == key || $0.id.lowercased() == key }?.url
    }

    func linkedNotes(of url: URL) -> [URL] {
        guard let id = id(of: url), let i = index[id] else { return [] }
        return neighbors[i].map { nodes[$0].item }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(\.url)
    }

    func firstMatchURL() -> URL? {
        guard !filter.isEmpty else { return nil }
        return nodes.first { matches($0) }?.item.url
    }

    private func matches(_ n: Node) -> Bool { filter.isEmpty || n.item.name.lowercased().contains(filter) }

    // MARK: Simulação: cada nota é puxada para o centro da sua região

    private func kick() {
        ticks = 0
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in self?.step() }
    }

    private func step() {
        let n = nodes.count
        guard n > 0 else { timer?.invalidate(); timer = nil; fitIfNeeded(); return }
        var force = Array(repeating: CGVector.zero, count: n)
        for i in 0..<n {
            for j in (i + 1)..<n {
                var dx = nodes[i].pos.x - nodes[j].pos.x, dy = nodes[i].pos.y - nodes[j].pos.y
                if dx == 0 && dy == 0 { dx = .random(in: -1...1); dy = .random(in: -1...1) }
                let d2 = max(dx * dx + dy * dy, 20)
                let same = nodes[i].item.region == nodes[j].item.region
                let f = (same ? 2600 : 400) / d2
                let d = sqrt(d2)
                force[i].dx += dx / d * f; force[i].dy += dy / d * f
                force[j].dx -= dx / d * f; force[j].dy -= dy / d * f
            }
        }
        for e in edges {
            let a = nodes[e.a], b = nodes[e.b]
            let dx = b.pos.x - a.pos.x, dy = b.pos.y - a.pos.y
            let d = max(sqrt(dx * dx + dy * dy), 0.1)
            let f = (d - 70) * 0.003
            force[e.a].dx += dx / d * f; force[e.a].dy += dy / d * f
            force[e.b].dx -= dx / d * f; force[e.b].dy -= dy / d * f
        }
        var energy: CGFloat = 0
        for i in 0..<n {
            let node = nodes[i]
            if node.fixed || i == dragNode { node.vel = .zero; continue }
            if let z = zoneIndex[node.item.region] {
                let c = zones[z].center
                force[i].dx += (c.x - node.pos.x) * 0.02
                force[i].dy += (c.y - node.pos.y) * 0.02
            }
            node.vel = CGVector(dx: (node.vel.dx + force[i].dx) * 0.75, dy: (node.vel.dy + force[i].dy) * 0.75)
            let sp = hypot(node.vel.dx, node.vel.dy)
            if sp > 14 { node.vel.dx *= 14 / sp; node.vel.dy *= 14 / sp }
            node.pos.x += node.vel.dx; node.pos.y += node.vel.dy
            energy += sp
        }
        updateZoneRadii()
        energy += separateZones()
        ticks += 1
        if !didFit && ticks == 60 { didFit = true; fit(animated: false) }
        needsDisplay = true
        if dragNode == nil && (energy < 0.05 * CGFloat(n) || ticks > 700) {
            timer?.invalidate(); timer = nil
            fitIfNeeded()
        }
    }

    /// Regiões não se encostam: se dois círculos se cruzam, as âncoras se afastam um pouco a cada passo
    /// (as notas seguem a âncora). Devolve quanto ainda falta separar, para a simulação não parar antes.
    private func separateZones() -> CGFloat {
        var left: CGFloat = 0
        let gap: CGFloat = 56
        for a in zones.indices where zones[a].count > 0 {
            for b in zones.indices where b > a && zones[b].count > 0 {
                let ca = zones[a].drawCenter, cb = zones[b].drawCenter
                var dx = cb.x - ca.x, dy = cb.y - ca.y
                if dx == 0 && dy == 0 { dx = 1 }
                let d = hypot(dx, dy)
                let overlap = zones[a].radius + zones[b].radius + gap - d
                guard overlap > 0 else { continue }
                let push = min(overlap * 0.06, 6)
                zones[a].center.x -= dx / d * push; zones[a].center.y -= dy / d * push
                zones[b].center.x += dx / d * push; zones[b].center.y += dy / d * push
                left += push
            }
        }
        return left
    }

    private func fitIfNeeded() { if !didFit { didFit = true; fit(animated: false) } }

    private func updateZoneRadii() {
        for z in zones.indices {
            let members = nodes.filter { $0.item.region == zones[z].id }
            guard !members.isEmpty else { zones[z].drawCenter = zones[z].center; zones[z].radius = 40; continue }
            var minX = CGFloat.greatestFiniteMagnitude, minY = minX, maxX = -minX, maxY = -minX
            for n in members { minX = min(minX, n.pos.x); maxX = max(maxX, n.pos.x); minY = min(minY, n.pos.y); maxY = max(maxY, n.pos.y) }
            let c = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
            var r: CGFloat = 40
            for n in members { r = max(r, hypot(n.pos.x - c.x, n.pos.y - c.y) + n.radius + 30) }
            zones[z].drawCenter = c
            zones[z].radius = r
        }
    }

    // MARK: Vista

    private func toScreen(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + p.x * scale, y: origin.y + p.y * scale) }
    private func toWorld(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) / scale, y: (p.y - origin.y) / scale) }

    func fit(animated: Bool) {
        guard !zones.isEmpty, bounds.width > 50 else { return }
        var minX = CGFloat.greatestFiniteMagnitude, minY = minX, maxX = -minX, maxY = -minX
        for z in zones {
            let c = z.drawCenter
            minX = min(minX, c.x - z.radius); maxX = max(maxX, c.x + z.radius)
            minY = min(minY, c.y - z.radius - 30); maxY = max(maxY, c.y + z.radius)
        }
        let area = NSRect(x: insets.left, y: insets.top, width: bounds.width - insets.left - insets.right,
                          height: bounds.height - insets.top - insets.bottom)
        let w = maxX - minX + 60, h = maxY - minY + 60
        let s = min(1.4, max(0.2, min(area.width / w, area.height / h)))
        let center = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        scale = s
        origin = CGPoint(x: area.midX - center.x * s, y: area.midY - center.y * s)
        needsDisplay = true
    }

    func focus(on id: String?) {
        guard let id else { return }
        let p: CGPoint
        if let i = index[id] { p = nodes[i].pos } else if let z = zoneIndex[id] { p = zones[z].drawCenter } else { return }
        origin = CGPoint(x: bounds.midX - p.x * scale, y: bounds.midY - p.y * scale)
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = frame.size
        super.setFrameSize(newSize)
        origin.x += (newSize.width - old.width) / 2
        origin.y += (newSize.height - old.height) / 2
        if !didFit && !zones.isEmpty && newSize.width > 50 && timer == nil { didFit = true; fit(animated: false) }
    }

    // MARK: Desenho

    override func draw(_ dirtyRect: NSRect) {
        let focus = hovered ?? selectedID.flatMap { index[$0] }
        var lit = Set<Int>()
        if let f = focus { lit.insert(f); neighbors[f].forEach { lit.insert($0) } }
        let filtering = !filter.isEmpty
        // Só passar o mouse apaga o resto; a nota aberta só acende as ligações dela.
        func dimmed(_ i: Int) -> Bool {
            if filtering { return !matches(nodes[i]) }
            if hovered != nil { return !lit.contains(i) }
            return false
        }

        // Pontos das notas na tela: o nome de uma região não pode cair em cima deles.
        let dots: [NSRect] = nodes.map { n in
            let p = toScreen(n.pos), r = n.radius * max(0.7, min(scale, 1.3)) + 2
            return NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
        }
        var zoneTitles: [(rect: NSRect, text: NSAttributedString)] = []
        // Apaga os pontos em volta das letras.
        let halo = NSShadow()
        halo.shadowColor = Theme.canvas
        halo.shadowBlurRadius = 4

        // Regiões (pastas).
        for (zi, z) in zones.enumerated() {
            let c = toScreen(z.drawCenter), r = z.radius * scale
            let rect = NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
            drawPlanet(center: c, radius: r, color: z.color.withAlphaComponent(hoveredZone == zi ? 0.5 : 0.32), hollow: z.count == 0)

            let title = NSMutableAttributedString(string: z.name, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: z.color, .shadow: halo])
            let count = z.count == 0 ? "  vazia" : "  \(z.count)"
            title.append(NSAttributedString(string: count, attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: z.color.withAlphaComponent(0.8), .shadow: halo]))
            // Acima do círculo; se bater em nota ou em outro nome de região, abaixo; senão, do lado.
            let s = title.size()
            let candidates = [NSPoint(x: c.x - s.width / 2, y: rect.minY - s.height - 6),
                              NSPoint(x: c.x - s.width / 2, y: rect.maxY + 6),
                              NSPoint(x: rect.maxX + 8, y: c.y - s.height / 2),
                              NSPoint(x: rect.minX - 8 - s.width, y: c.y - s.height / 2)]
            func free(_ o: NSPoint) -> Bool {
                let tr = NSRect(origin: o, size: s).insetBy(dx: -4, dy: -2)
                return !dots.contains { $0.intersects(tr) } && !zoneTitles.contains { $0.rect.intersects(tr) }
            }
            let o = candidates.first(where: free) ?? candidates[0]
            zoneTitles.append((NSRect(origin: o, size: s), title))
        }

        // Ligações [[...]]: só um tipo de linha.
        for e in edges {
            let a = toScreen(nodes[e.a].pos), b = toScreen(nodes[e.b].pos)
            let active = focus != nil && (e.a == focus || e.b == focus)
            let faded = (filtering && (dimmed(e.a) && dimmed(e.b))) || (hovered != nil && !active)
            let path = NSBezierPath()
            path.move(to: a)
            let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
            let c = CGPoint(x: mid.x - (b.y - a.y) * 0.1, y: mid.y + (b.x - a.x) * 0.1)
            path.curve(to: b, controlPoint1: c, controlPoint2: c)
            NSColor(white: 1, alpha: active ? 0.9 : (faded ? 0.1 : 0.42)).setStroke()
            path.lineWidth = active ? 3 : 2
            path.dotted(every: 6)
            path.stroke()
        }

        // Notas.
        let colors = Dictionary(uniqueKeysWithValues: zones.map { ($0.id, $0.color) })
        var labels: [(priority: Int, rect: NSRect, text: NSAttributedString)] = []
        var labelOwner: [Int] = []
        for (i, n) in nodes.enumerated() {
            let p = toScreen(n.pos)
            guard bounds.insetBy(dx: -80, dy: -40).contains(p) else { continue }
            let r = n.radius * max(0.7, min(scale, 1.3))
            let faded = dimmed(i)
            let color = (colors[n.item.region] ?? Brain.looseColor).withAlphaComponent(faded ? 0.25 : 1)
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)).fill()
            if n.item.id == selectedID || i == hovered {
                NSColor.white.setStroke()
                let ring = NSBezierPath(ovalIn: NSRect(x: p.x - r - 3.5, y: p.y - r - 3.5, width: r * 2 + 7, height: r * 2 + 7))
                ring.lineWidth = 2
                ring.dotted(every: 4)
                ring.stroke()
            }
            guard scale > 0.55 || lit.contains(i) || n.item.id == selectedID else { continue }
            let label = NSAttributedString(string: n.item.name, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: lit.contains(i) ? .medium : .regular),
                .foregroundColor: NSColor(white: 1, alpha: faded ? 0.18 : (lit.contains(i) ? 0.95 : 0.74)), .shadow: halo,
            ])
            let s = label.size()
            let pri = (n.item.id == selectedID || i == hovered) ? 3 : (lit.contains(i) ? 2 : (faded ? 0 : 1))
            labels.append((pri * 100 + n.degree, NSRect(x: p.x - s.width / 2, y: p.y + r + 4, width: s.width, height: s.height), label))
            labelOwner.append(i)
        }
        // Nomes das regiões por cima de tudo; os nomes das notas desviam deles.
        for t in zoneTitles { t.text.draw(at: t.rect.origin) }
        // Nomes sem se sobrepor: os mais importantes primeiro; o que não cabe aparece ao passar o mouse.
        // Cada nome tenta abaixo, acima, à direita e à esquerda da sua nota, sem cobrir outro nome nem outra nota.
        var placed: [NSRect] = zoneTitles.map { $0.rect.insetBy(dx: -2, dy: -1) }
        for k in labels.indices.sorted(by: { labels[$0].priority > labels[$1].priority }) {
            let l = labels[k], own = labelOwner[k], d = dots[own]
            let w = l.rect.width, h = l.rect.height
            let candidates = [l.rect,
                              NSRect(x: d.midX - w / 2, y: d.minY - 2 - h, width: w, height: h),
                              NSRect(x: d.maxX + 4, y: d.midY - h / 2, width: w, height: h),
                              NSRect(x: d.minX - 4 - w, y: d.midY - h / 2, width: w, height: h)]
            func free(_ r: NSRect) -> Bool {
                let t = r.insetBy(dx: -3, dy: -1)
                return !placed.contains { $0.intersects(t) } && !dots.indices.contains { $0 != own && dots[$0].intersects(t) }
            }
            guard let spot = candidates.first(where: free) ?? (l.priority >= 200 ? l.rect : nil) else { continue }
            l.text.draw(at: spot.origin)
            placed.append(spot)
        }

        if let h = hovered, dragNode == nil { drawPreview(for: nodes[h]) }

        // Vazio: diz o que vai aparecer aqui e como começar.
        if edges.isEmpty && nodes.count <= zones.count + 2 && filter.isEmpty {
            let hint = NSAttributedString(string: "As sessões gravam aqui o que aprendem e decidem. Para escrever uma nota, use Criar nota.",
                                          attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(white: 1, alpha: 0.6)])
            let w = bounds.width - insets.left - insets.right
            let message = hint.size().width <= w ? hint : NSAttributedString(
                string: "Use Criar nota para começar.", attributes: hint.attributes(at: 0, effectiveRange: nil))
            message.draw(at: NSPoint(x: insets.left + (w - message.size().width) / 2, y: bounds.maxY - 48))
        }
    }

    /// Região: um planeta de pontos na cor dela, na mesma grade do fundo, com a luz de cima à esquerda. Vazia, só o contorno.
    private func drawPlanet(center c: NSPoint, radius r: CGFloat, color: NSColor, hollow: Bool) {
        let cell = DotSky.cell, path = NSBezierPath()
        let box = NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2).intersection(bounds)
        guard !box.isEmpty else { return }
        for row in Int(box.minY / cell)...Int(box.maxY / cell) {
            for column in Int(box.minX / cell)...Int(box.maxX / cell) {
                let p = NSPoint(x: (CGFloat(column) + 0.5) * cell, y: (CGFloat(row) + 0.5) * cell)
                let dx = (p.x - c.x) / r, dy = (p.y - c.y) / r, d2 = dx * dx + dy * dy
                guard d2 < 1 else { continue }
                let rim = r * (1 - sqrt(d2)) < cell
                if hollow && !rim { continue }
                let light = rim ? 0.7 : 0.12 + 0.62 * max(0, -0.55 * dx - 0.55 * dy + 0.45 * sqrt(1 - d2))
                let level = min(3, Int(light * 4 + DotSky.dither(column, row) * 0.9))
                guard level > 0 else { continue }
                let d = DotSky.diameters[level]
                path.appendOval(in: NSRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d))
            }
        }
        color.setFill()
        path.fill()
    }

    /// Se a nota estiver fora da vista (por exemplo, atrás do editor), centraliza nela.
    private func selectNote(toward d: CGVector) {
        guard !nodes.isEmpty else { return }
        guard let id = selectedID, let cur = index[id] else {
            // Nada selecionado: começa pela nota com mais ligações.
            selectedID = nodes.max { $0.degree < $1.degree }?.item.id
            ensureVisible(selectedID); return
        }
        let p = nodes[cur].pos
        var best: (Int, CGFloat)?
        for (i, n) in nodes.enumerated() where i != cur {
            let v = CGVector(dx: n.pos.x - p.x, dy: n.pos.y - p.y)
            let dist = hypot(v.dx, v.dy)
            guard dist > 0 else { continue }
            let along = (v.dx * d.dx + v.dy * d.dy) / dist
            guard along > 0.5 else { continue }       // dentro de um cone de 60° para o lado
            let score = dist * (2 - along)
            if best == nil || score < best!.1 { best = (i, score) }
        }
        if let (i, _) = best { selectedID = nodes[i].item.id; ensureVisible(selectedID) } else { NSSound.beep() }
    }

    func ensureVisible(_ id: String?) {
        guard let id, let i = index[id] else { return }
        if !bounds.insetBy(dx: 40, dy: 40).contains(toScreen(nodes[i].pos)) { focus(on: id) }
    }

    /// Cartão ao passar o mouse: o que é a nota, sem precisar abrir.
    private func drawPreview(for n: Node) {
        let lines = n.item.preview.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(3)
        let body = lines.joined(separator: "\n")
        let folder = n.item.region.isEmpty ? "Soltas" : (n.item.id as NSString).deletingLastPathComponent
        let links = n.degree == 0 ? "sem ligações" : (n.degree == 1 ? "1 ligação" : "\(n.degree) ligações")
        let text = NSMutableAttributedString(string: n.item.name + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
        text.append(NSAttributedString(string: "\(folder) · \(links)", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.textSecondary]))
        if !body.isEmpty {
            let para = NSMutableParagraphStyle(); para.paragraphSpacingBefore = 6; para.lineBreakMode = .byTruncatingTail
            text.append(NSAttributedString(string: "\n" + body, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(white: 1, alpha: 0.72), .paragraphStyle: para]))
        } else {
            text.append(NSAttributedString(string: "\nNota vazia", attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.textSecondary]))
        }
        let maxW: CGFloat = 280
        let size = text.boundingRect(with: NSSize(width: maxW, height: 200), options: [.usesLineFragmentOrigin]).size
        var box = NSRect(x: mouse.x + 16, y: mouse.y + 16, width: ceil(size.width) + 24, height: min(ceil(size.height), 200) + 20)
        if box.maxX > bounds.maxX - 8 { box.origin.x = mouse.x - box.width - 16 }
        if box.maxY > bounds.maxY - 8 { box.origin.y = mouse.y - box.height - 16 }
        let path = NSBezierPath(roundedRect: box, xRadius: Radius.row, yRadius: Radius.row)
        NSColor(white: 0.13, alpha: 0.97).setFill()
        path.fill()
        NSColor(white: 1, alpha: 0.08).setStroke()
        path.stroke()
        text.draw(with: box.insetBy(dx: 12, dy: 10), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    // MARK: Mouse

    private func node(at screen: CGPoint) -> Int? {
        var best: (Int, CGFloat)?
        for (i, n) in nodes.enumerated() {
            let p = toScreen(n.pos)
            let d = hypot(p.x - screen.x, p.y - screen.y)
            if d <= n.radius * max(0.7, min(scale, 1.3)) + 7, best == nil || d < best!.1 { best = (i, d) }
        }
        return best?.0
    }

    private func zone(at screen: CGPoint) -> Int? {
        let w = toWorld(screen)
        return zones.indices.first { hypot(zones[$0].drawCenter.x - w.x, zones[$0].drawCenter.y - w.y) <= zones[$0].radius + 24 / scale }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        let h = node(at: mouse)
        let z = h == nil ? zone(at: mouse) : nil
        if h != hovered || z != hoveredZone || h != nil { hovered = h; hoveredZone = z; needsDisplay = true }
        (h != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
    }

    override func mouseExited(with event: NSEvent) { hovered = nil; hoveredZone = nil; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        dragMoved = false
        if let i = node(at: p) {
            dragNode = i
        } else {
            if event.clickCount == 2 { fit(animated: true); return }
            panLast = p
            NSCursor.closedHand.push()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouse = p
        if let i = dragNode {
            dragMoved = true
            nodes[i].pos = toWorld(p)
            nodes[i].fixed = true
            updateZoneRadii()
            needsDisplay = true
        } else if let last = panLast {
            dragMoved = true
            origin.x += p.x - last.x; origin.y += p.y - last.y
            panLast = p
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if panLast != nil { NSCursor.pop() }
        defer { dragNode = nil; panLast = nil }
        guard !dragMoved, let i = dragNode else { return }
        brain?.open(nodes[i].item.url)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            zoom(by: 1 - event.scrollingDeltaY * 0.01, at: convert(event.locationInWindow, from: nil))
            return
        }
        origin.x += event.scrollingDeltaX
        origin.y += event.scrollingDeltaY
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) { fit(animated: true) }

    func zoom(by f: CGFloat, at p: CGPoint) {
        let w = toWorld(p)
        scale = min(3, max(0.15, scale * f))
        origin = CGPoint(x: p.x - w.x * scale, y: p.y - w.y * scale)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { brain?.closeEditor(); return }
        if event.charactersIgnoringModifiers == "f" && event.modifierFlags.contains(.command) { brain?.focusSearch(); return }
        // Teclado: setas andam de nota em nota (para o lado apertado), Return abre a nota.
        let dirs: [UInt16: CGVector] = [123: CGVector(dx: -1, dy: 0), 124: CGVector(dx: 1, dy: 0),
                                        125: CGVector(dx: 0, dy: isFlipped ? 1 : -1), 126: CGVector(dx: 0, dy: isFlipped ? -1 : 1)]
        if let d = dirs[event.keyCode] { selectNote(toward: d); return }
        if event.keyCode == 36 || event.keyCode == 76, let id = selectedID, let i = index[id] { brain?.open(nodes[i].item.url); return }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        guard let brain else { return nil }
        if let i = node(at: p) {
            let it = nodes[i].item
            menu.addItem(ClosureMenuItem("Abrir nota") { brain.open(it.url) })
            menu.addItem(ClosureMenuItem("Mencionar na sessão") { brain.mention(it.url) })
            menu.addItem(ClosureMenuItem("Mostrar no Finder") { NSWorkspace.shared.activateFileViewerSelecting([it.url]) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Mover nota para o Lixo") { brain.trash(it.url) })
        } else if let zi = zone(at: p) {
            let z = zones[zi]
            menu.addItem(ClosureMenuItem("Criar nota em \(z.name)") { brain.createNote(in: z.url) })
            if !z.id.isEmpty {
                menu.addItem(ClosureMenuItem("Mencionar na sessão") { brain.mention(z.url) })
                menu.addItem(ClosureMenuItem("Renomear pasta") { brain.renameFolder(z.url) })
            }
            menu.addItem(ClosureMenuItem("Mostrar no Finder") { NSWorkspace.shared.activateFileViewerSelecting([z.url]) })
            if !z.id.isEmpty {
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem("Mover pasta para o Lixo") { brain.trash(z.url) })
            }
        } else {
            menu.addItem(ClosureMenuItem("Criar pasta") { brain.createFolder(in: nil) })
            menu.addItem(ClosureMenuItem("Ver tudo") { [weak self] in self?.fit(animated: true) })
        }
        return menu
    }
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
    override var isFlipped: Bool { true }

    func update(zones: [BrainGraphView.Zone], notes: Int, links: Int) {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        var y: CGFloat = 12
        func label(_ s: String, size: CGFloat = 12, alpha: CGFloat = 0.85, weight: NSFont.Weight = .regular) -> NSTextField {
            let l = NSTextField(labelWithString: s)
            l.font = NSFont.systemFont(ofSize: size, weight: weight)
            l.textColor = NSColor(white: 1, alpha: alpha)
            return l
        }
        let head = label("Pastas", size: 11, alpha: 0.45, weight: .medium)
        head.frame.origin = NSPoint(x: 14, y: y); head.sizeToFit(); addSubview(head); rows.append(head)
        y += 20
        for z in zones {
            let row = LegendRow(color: z.color, title: z.name, detail: z.count == 0 ? "vazia" : "\(z.count)")
            row.action = { [weak self] in self?.onZone?(z) }
            row.frame = NSRect(x: 6, y: y, width: 200, height: 24)
            addSubview(row); rows.append(row)
            y += 24
        }
        y += 10
        let key1 = KeyRow(kind: .dot, text: "Nota · maior = mais ligações")
        key1.frame = NSRect(x: 14, y: y, width: 200, height: 18); addSubview(key1); rows.append(key1)
        y += 20
        let key2 = KeyRow(kind: .line, text: "Ligação [[nome]] entre notas")
        key2.frame = NSRect(x: 14, y: y, width: 200, height: 18); addSubview(key2); rows.append(key2)
        y += 26
        let total = label("\(notes) \(notes == 1 ? "nota" : "notas") · \(links) \(links == 1 ? "ligação" : "ligações")", size: 11, alpha: 0.4)
        total.frame.origin = NSPoint(x: 14, y: y); total.sizeToFit(); addSubview(total); rows.append(total)
        y += 26
        frame.size = NSSize(width: 214, height: y)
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
        chip.backgroundColor = (region.isEmpty ? NSColor(white: 0.85, alpha: 1) : Theme.accent(for: region)).cgColor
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
            try s.write(to: u, atomically: true, encoding: .utf8)
            lastSaved = s
            dirty = false
            status.stringValue = "Salvo"
        } catch {
            status.stringValue = "Não deu para salvar"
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
