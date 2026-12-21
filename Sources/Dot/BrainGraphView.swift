import AppKit
import simd

/// O brain em 3D, desenhado em pontos: cada pasta é uma estrela, cada nota um planeta em órbita dela e cada ligação [[...]]
/// uma rota entre planetas. A conta fica em `BrainGalaxy`; aqui ficam a câmera, os nomes, o mouse e o teclado.
final class BrainGraphView: NSView {
    weak var brain: BrainView?
    var openFromCanvas: ((URL?) -> Void)?
    private func openNote(_ url: URL) {
        if let openFromCanvas { openFromCanvas(url) } else { brain?.open(url) }
    }

    struct Zone {
        let id: String          // pasta ("" = notas soltas na raiz)
        let name: String
        let url: URL
        let color: NSColor
        var count: Int
    }

    /// Área livre para a galáxia (a legenda e a barra ficam por cima).
    var insets = NSEdgeInsets(top: 60, left: 20, bottom: 20, right: 20) { didSet { refitIfHome() } }

    /// O que fica por cima (legenda e barra): nenhum nome entra embaixo.
    var overlays: [NSRect] = [] { didSet { if overlays != oldValue { wake() } } }

    private(set) var zones: [Zone] = []
    private var items: [Brain.Item] = []            // na ordem de `galaxy.planets`
    private var index: [String: Int] = [:]
    private var neighbors: [[Int]] = []
    private var galaxy = BrainGalaxy()
    private var content: [String] = []
    var linkCount: Int { galaxy.links.count }

    private let frameGrid = GalaxyFrame()
    private let bitmap = GalaxyBitmap()
    private let screen = CALayer()
    private let card = BrainNoteCard()
    private let hint = NSTextField(wrappingLabelWithString: "As sessões gravam aqui o que aprendem e decidem. Para escrever uma nota, use Criar nota.")

    // Câmera: `goal` é para onde ela vai, `camera` onde está.
    private(set) var camera = GalaxyCamera()
    private var goal = GalaxyCamera()
    /// Rapidez com que a câmera alcança o alvo: voo é lento, gesto é colado na mão.
    private var chase = 4.0
    private static let focal = 1150.0
    /// Nota que a câmera acompanha na órbita.
    private var following: String?
    /// Vendo tudo: a vista se refaz quando a janela ou o conteúdo mudam.
    private(set) var isHome = true
    private var arrived = false, landed = false
    /// Onde a câmera estava antes de abrir uma nota.
    private var before: (camera: GalaxyCamera, home: Bool)?

    // Relógios: o brilho anda sempre; as órbitas param enquanto o mouse escolhe uma nota.
    private var clock = 40.0
    private var orbitClock = 40.0
    private var orbitSpeed = 1.0
    private var link: CADisplayLink?
    private var busyUntil = 0.0
    private var frameWaiting = false
    private(set) var framesDrawn = 0
    private var observers: [(NotificationCenter, Any)] = []

    private var hovered: Int?
    private var hoveredStar: Int?
    var selectedID: String? { didSet { if selectedID != oldValue { wake() } } }
    private var filteredNotes: [Bool] = []
    private var filteredStars: [Bool] = []
    var filter = "" { didSet { if filter != oldValue { updateFilter(); wake() } } }
    private var mouse = CGPoint.zero
    private var trail = MeteorTrail()

    private enum Grab { case body(GalaxyFrame.Body.Kind), space }
    private var grab: Grab?
    private var dragStart = CGPoint.zero, dragLast = CGPoint.zero
    private var dragged = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor
        layer?.masksToBounds = true
        screen.anchorPoint = .zero
        screen.contentsGravity = .resize
        screen.magnificationFilter = .nearest
        layer?.addSublayer(screen)
        hint.font = NSFont.systemFont(ofSize: 13)
        hint.textColor = Theme.textSecondary
        hint.alignment = .center
        hint.isHidden = true
        addSubview(hint)
        card.isHidden = true
        addSubview(card)
        setAccessibilityLabel("Mapa do brain")
        let refresh: (Notification) -> Void = { [weak self] _ in self?.updateLink() }
        let app = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (app, app.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main, using: refresh)),
            (workspace, workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                              object: nil, queue: .main, using: refresh)),
        ]
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { for (center, token) in observers { center.removeObserver(token) } }

    // MARK: Carregar

    func load(_ snap: Brain.Snapshot) {
        let folders = snap.items.filter { $0.kind == .folder && !$0.id.contains("/") }
        let notes = snap.items.filter { $0.kind == .note }
        let colors = Brain.colors(for: folders.map(\.id) + [""])

        // Estrelas: as pastas de primeiro nível, mais "Soltas", no miolo, se houver nota na raiz.
        var zs = folders.sorted { a, b in
            let ka = Brain.regions.firstIndex(of: a.id) ?? 99, kb = Brain.regions.firstIndex(of: b.id) ?? 99
            return ka != kb ? ka < kb : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }.map { Zone(id: $0.id, name: $0.displayTitle ?? Brain.displayName($0.name), url: $0.url, color: colors[$0.id] ?? Brain.looseColor, count: 0) }
        if notes.contains(where: { $0.region.isEmpty }) {
            zs.insert(Zone(id: "", name: "Soltas", url: Brain.root, color: Brain.looseColor, count: 0), at: 0)
        }
        let zoneIndex = Dictionary(uniqueKeysWithValues: zs.enumerated().map { ($1.id, $0) })
        for n in notes { if let i = zoneIndex[n.region] { zs[i].count += 1 } }
        zones = zs

        let links = snap.edges.filter(\.2).map { ($0.0, $0.1) }
        let now = zs.map { $0.id + "=" + $0.name } + ["|"] + notes.map(\.id) + ["|"] + links.map { "\($0.0)>\($0.1)" }
        let changed = now != content
        if changed {  // gravar dentro de uma nota não mexe no mapa
            content = now
            let followed = following, hoveredID = hovered.map { items[$0].id }
            galaxy = BrainGalaxy(stars: zs.map { z in
                let c = z.color.usingColorSpace(.sRGB) ?? .white
                return (z.id, SIMD3(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent)))
            }, notes: notes.map { ($0.id, $0.region) }, links: links, after: galaxy, at: clock)
            index = Dictionary(uniqueKeysWithValues: galaxy.planets.enumerated().map { ($1.id, $0) })
            neighbors = Array(repeating: [], count: galaxy.planets.count)
            for l in galaxy.links { neighbors[l.a].append(l.b); neighbors[l.b].append(l.a) }
            following = followed.flatMap { index[$0] == nil ? nil : $0 }
            hovered = hoveredID.flatMap { index[$0] }
            hoveredStar = nil
        }
        let byID = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        items = galaxy.planets.compactMap { byID[$0.id] }
        updateFilter()
        buildNames()
        if changed {
            refitIfHome()
            renderNow()  // os corpos na tela têm de ser os de agora: o mouse pode perguntar por eles antes do próximo quadro
        }
        hint.isHidden = openFromCanvas != nil || !(galaxy.links.isEmpty && items.count <= zones.count + 2)
        wake()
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
        if let n = items.first(where: { $0.name.lowercased() == key || String($0.id.dropLast(3)).lowercased() == key }) { return n.url }
        return zones.first { $0.name.lowercased() == key || $0.id.lowercased() == key }?.url
    }

    func linkedNotes(of url: URL) -> [URL] {
        guard let id = id(of: url), let i = index[id] else { return [] }
        return neighbors[i].map { items[$0] }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map(\.url)
    }

    func firstMatchURL() -> URL? {
        guard !filter.isEmpty else { return nil }
        return filteredNotes.firstIndex(of: false).map { items[$0].url }
    }

    private func updateFilter() {
        guard !filter.isEmpty else { filteredNotes = []; filteredStars = []; return }
        filteredNotes = items.map { !$0.name.lowercased().contains(filter) }
        filteredStars = Array(repeating: true, count: zones.count)
        for i in items.indices where !filteredNotes[i] { filteredStars[galaxy.planets[i].star] = false }
    }

    // MARK: Câmera

    private var area: NSRect {
        NSRect(x: insets.left, y: insets.top, width: max(120, bounds.width - insets.left - insets.right),
               height: max(120, bounds.height - insets.top - insets.bottom))
    }

    private var lens: GalaxyLens {
        var c = camera
        // Um balanço leve: é o que mostra a profundidade com a câmera parada.
        c.yaw += 0.05 * sin(orbitClock * 0.11); c.pitch += 0.018 * sin(orbitClock * 0.083)
        return GalaxyLens(c, center: CGPoint(x: area.midX, y: area.midY), focal: Self.focal)
    }

    private func fly(to camera: GalaxyCamera, animated: Bool, rate: Double = 4) {
        goal = camera
        // Pelo lado mais curto.
        goal.yaw = self.camera.yaw + remainder(goal.yaw - self.camera.yaw, 2 * .pi)
        goal.pitch = min(GalaxyCamera.pitchRange.upperBound, max(GalaxyCamera.pitchRange.lowerBound, goal.pitch))
        chase = rate
        if !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { self.camera = goal }
        wake()
    }

    /// Ver tudo.
    func fit(animated: Bool) {
        guard !galaxy.stars.isEmpty, bounds.width > 50 else { return }
        following = nil
        isHome = true
        var c = goal
        // Janela larga pede a galáxia mais deitada; alta, mais de cima.
        c.pitch = min(1.15, max(0.62, Double(area.height / area.width) * 1.05))
        fly(to: c.fitting(galaxy.stars.map { ($0.center, $0.reach) }, in: area.size, focal: Self.focal), animated: animated)
    }

    /// Chegada: a câmera vem de longe e de lado até a vista inteira, na primeira vez que a tela aparece.
    private func arrive() {
        guard link != nil, arrived, !landed else { return }
        landed = true
        camera.distance *= 2.4; camera.yaw -= 0.7; camera.pitch += 0.25
        chase = 3
    }

    /// Enquadra quando há tamanho e estrelas, venha o que vier primeiro. Da primeira vez, sem voo.
    private func refitIfHome() {
        guard isHome, bounds.width > 100, bounds.height > 100, !galaxy.stars.isEmpty else { return }
        fit(animated: arrived)
        guard !arrived else { return }
        arrived = true
        arrive()
    }

    /// Voa até uma estrela (a pasta inteira) ou até uma nota.
    func focus(on id: String?) {
        guard let id else { return }
        isHome = false
        if let i = index[id] {
            let distance = galaxy.planets[i].radius * Self.focal / (Double(min(area.width, area.height)) * 0.135)
            following = id
            fly(to: galaxy.view(of: i, at: orbitClock, distance: distance), animated: true, rate: 3.2)
        } else if let s = galaxy.stars.firstIndex(where: { $0.id == id }) {
            let star = galaxy.stars[s], out = star.center
            following = nil
            let c = GalaxyCamera(yaw: length(out) < 1 ? goal.yaw : atan2(out.x, out.z) + 0.35, pitch: 0.5)
            fly(to: c.fitting([(star.center, star.reach)], in: NSSize(width: area.width * 0.86, height: area.height * 0.86), focal: Self.focal),
                animated: true, rate: 3.2)
        }
    }

    /// Abrir uma nota leva até ela; fechar volta para onde se estava.
    func visit(_ id: String?) {
        if before == nil { before = (goal, isHome) }
        focus(on: id)
    }

    func leave() {
        guard let b = before else { return }
        before = nil
        if b.home { fit(animated: true) } else { isHome = false; following = nil; fly(to: b.camera, animated: true) }
    }

    /// Gesto do usuário: a câmera passa a ser dele.
    private func take(_ change: (inout GalaxyCamera) -> Void) {
        isHome = false
        before = nil
        change(&goal)
        goal.pitch = min(GalaxyCamera.pitchRange.upperBound, max(GalaxyCamera.pitchRange.lowerBound, goal.pitch))
        goal.distance = min(galaxy.radius * 9, max(45, goal.distance))
        chase = 18
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { camera = goal }
        wake()
    }

    func zoom(by f: Double, at p: CGPoint) {
        take { c in
            // O que está sob o cursor fica sob o cursor.
            let k = c.distance / Self.focal
            let off = c.right * Double(p.x - area.midX) * k - c.up * Double(p.y - area.midY) * k
            let next = min(galaxy.radius * 9, max(45, c.distance / f))
            if following == nil { c.target += off * (1 - next / c.distance) }
            c.distance = next
        }
    }

    // MARK: Relógio

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateLink(); wake() }
    override func viewDidHide() { super.viewDidHide(); updateLink() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateLink(); wake() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); buildNames(); wake() }

    /// Anima só à vista. Com "Reduzir movimento" desenha um quadro a cada mudança, e nada anda sozinho.
    private func updateLink() {
        let runs = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard runs != (link != nil) else { return }
        link?.invalidate()
        link = nil
        guard runs else { camera = goal; return }
        let l = displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        arrive()
        wake()
    }

    var isAnimating: Bool { link != nil }

    /// Algo mudou: quadros rápidos por um instante; sem relógio, um quadro só.
    private func wake() {
        busyUntil = CACurrentMediaTime() + 0.4
        if link != nil { pace(); return }
        guard !frameWaiting else { return }
        frameWaiting = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            frameWaiting = false
            if link == nil {
                if let f = following, let i = index[f] { goal.target = galaxy.position(i, at: orbitClock) }
                camera = goal
            }
            renderNow()
        }
    }

    private func pace() {
        let busy = CACurrentMediaTime() < busyUntil || grab != nil || !trail.isEmpty
        // Parado, a galáxia só deriva: poucos quadros bastam.
        let range = busy ? CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60) : CAFrameRateRange(minimum: 8, maximum: 15, preferred: 12)
        if link?.preferredFrameRateRange != range { link?.preferredFrameRateRange = range }
    }

    @objc private func tick(_ link: CADisplayLink) {
        advance(by: min(0.1, max(0.001, link.targetTimestamp - link.timestamp)))
        pace()
    }

    func advance(by dt: Double) {
        clock += dt
        let choosing = hovered != nil || hoveredStar != nil
        orbitSpeed += ((choosing ? 0 : 1) - orbitSpeed) * (1 - exp(-dt * 8))
        orbitClock += dt * orbitSpeed
        if let f = following, let i = index[f] { goal.target = galaxy.position(i, at: orbitClock) }
        let k = 1 - exp(-dt * chase)
        camera.target += (goal.target - camera.target) * k
        camera.yaw += (goal.yaw - camera.yaw) * k
        camera.pitch += (goal.pitch - camera.pitch) * k
        camera.distance *= exp(log(goal.distance / camera.distance) * k)
        let left = length(goal.target - camera.target) / goal.distance + abs(goal.yaw - camera.yaw) + abs(goal.pitch - camera.pitch)
            + abs(log(goal.distance / camera.distance))
        if left > 0.002 { busyUntil = max(busyUntil, CACurrentMediaTime() + 0.1) }
        trail.step(dt)
        renderNow()
    }

    // MARK: Quadro

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        hint.frame = NSRect(x: insets.left, y: bounds.height - 58, width: max(0, bounds.width - insets.left - insets.right), height: 40)
        guard changed else { return }
        refitIfHome()
        wake()
    }

    func renderNow() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        framesDrawn += 1
        let focus = hovered ?? selectedID.flatMap { index[$0] }
        var lit = Set<Int>()
        if let f = focus { lit.insert(f); lit.formUnion(neighbors[f]) }
        let filtering = !filter.isEmpty
        // Só passar o mouse apaga o resto; a nota aberta só acende as ligações dela.
        let faded = filtering ? filteredNotes : items.indices.map { hovered != nil && !lit.contains($0) }
        var look = GalaxyFrame.Look()
        look.focus = focus
        look.dim = { faded[$0] }
        if filtering {
            look.dimStar = { [filteredStars] in filteredStars[$0] }
        }
        look.selected = selectedID.flatMap { index[$0] }
        look.hoveredStar = hoveredStar
        look.quiet = names.values.compactMap { $0.rect }
        look.trail = trail
        frameGrid.render(galaxy, lens: lens, size: bounds.size, at: clock, orbit: orbitClock, look: look)

        CATransaction.begin(); CATransaction.setDisableActions(true)
        screen.bounds = CGRect(x: 0, y: 0, width: Double(frameGrid.columns) * GalaxyFrame.cell, height: Double(frameGrid.rows) * GalaxyFrame.cell)
        screen.position = .zero
        screen.contents = bitmap.image(frameGrid, background: Theme.canvas, scale: window?.backingScaleFactor ?? 2)
        placeNames(lit: lit, faded: faded)
        CATransaction.commit()
        placeCard()
    }

    // MARK: Nomes

    private final class Name {
        let layer = CATextLayer()
        var size = CGSize.zero
        var text = ""
        /// Onde está na tela (`nil` = escondido) e de que lado do corpo.
        var rect: CGRect?
        var side = 0
    }
    /// Por corpo: "n:<nota>" ou "e:<pasta>".
    private var names: [String: Name] = [:]

    private func buildNames() {
        var keep = Set<String>()
        func name(_ key: String, _ parts: [(String, NSFont, NSColor)]) {
            keep.insert(key)
            let n = names[key] ?? { let n = Name(); n.layer.opacity = 0; n.layer.anchorPoint = .zero; layer?.insertSublayer(n.layer, above: screen); names[key] = n; return n }()
            n.layer.contentsScale = window?.backingScaleFactor ?? 2
            let text = parts.map(\.0).joined()
            guard text != n.text else { return }
            n.text = text
            let s = NSMutableAttributedString()
            for p in parts { s.append(NSAttributedString(string: p.0, attributes: [.font: p.1, .foregroundColor: p.2])) }
            let size = s.size()
            n.size = CGSize(width: ceil(size.width) + 2, height: ceil(size.height))
            CATransaction.begin(); CATransaction.setDisableActions(true)
            n.layer.string = s
            n.layer.bounds = CGRect(origin: .zero, size: n.size)
            CATransaction.commit()
        }
        for z in zones {
            name("e:" + z.id, [(z.name, NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold), z.color),
                               (z.count == 0 ? "  vazia" : "  \(z.count)", NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), z.color.withAlphaComponent(0.8))])
        }
        for it in items {
            let short = it.name.count > 26 ? it.name.prefix(25).trimmingCharacters(in: CharacterSet(charactersIn: "- ")) + "…" : it.name
            name("n:" + it.id, [(short, NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), NSColor(white: 1, alpha: 0.82))])
        }
        for (key, n) in names where !keep.contains(key) { n.layer.removeFromSuperlayer(); names[key] = nil }
    }

    /// Só testa colisões no entorno do nome. As bordas acumulam também os corpos fora da tela,
    /// pois um nome prioritário pode ser posicionado além dela antes de ser ajustado.
    private struct SpatialIndex {
        let width, height: Int
        var bins: [[Int]]
        init(_ bounds: CGRect) {
            width = max(1, Int(bounds.width / 64) + 1)
            height = max(1, Int(bounds.height / 64) + 1)
            bins = Array(repeating: [], count: width * height)
        }
        func col(_ x: CGFloat) -> Int { max(0, min(width - 1, Int(x / 64))) }
        func row(_ y: CGFloat) -> Int { max(0, min(height - 1, Int(y / 64))) }
        mutating func insert(_ id: Int, _ rect: CGRect) {
            for y in row(rect.minY)...row(rect.maxY) {
                for x in col(rect.minX)...col(rect.maxX) { bins[y * width + x].append(id) }
            }
        }
        func intersects(_ rect: CGRect, where test: (Int) -> Bool) -> Bool {
            for y in row(rect.minY)...row(rect.maxY) {
                for x in col(rect.minX)...col(rect.maxX) {
                    for id in bins[y * width + x] where test(id) { return true }
                }
            }
            return false
        }
    }

    /// Nomes sem se sobrepor, os mais importantes primeiro. O que não cabe aparece ao chegar perto ou passar o mouse.
    private func placeNames(lit: Set<Int>, faded: [Bool]) {
        struct Wish { let name: Name; let body: GalaxyFrame.Body; let priority: Double; let alpha: Float }
        var wishes: [Wish] = []
        let bodies = frameGrid.bodies, view = bounds.insetBy(dx: -10, dy: -10)
        var space = SpatialIndex(bounds)
        let boxes = bodies.map { CGRect(x: $0.x - $0.reach * 0.8, y: $0.y - $0.reach * 0.8, width: $0.reach * 1.6, height: $0.reach * 1.6) }
        for (i, b) in bodies.enumerated() {
            let reach = max(b.radius, b.reach * 0.8)
            space.insert(i, CGRect(x: b.x - reach, y: b.y - reach, width: reach * 2, height: reach * 2))
        }
        var shownNames = Set<ObjectIdentifier>()
        for b in bodies {
            let shown: Name?, priority: Double, alpha: Float
            switch b.kind {
            case .star(let i):
                shown = names["e:" + zones[i].id]; priority = hoveredStar == i ? 400 : 250; alpha = 1
            case .planet(let i):
                let n = names["n:" + items[i].id], own = i == hovered || items[i].id == selectedID
                shown = n
                // Quem já está à mostra tem preferência, para os nomes não piscarem com o giro.
                priority = own ? 500 : (lit.contains(i) ? 200 : 100 + Double(galaxy.planets[i].degree) * 4 + min(60, b.radius) * 0.3) + (n?.rect == nil ? 0 : 25)
                alpha = faded[i] ? 0.3 : 1
            }
            guard let n = shown else { continue }
            let p = CGPoint(x: b.x, y: b.y)
            // Uma nota pequena passando na frente da estrela não tira o nome da pasta; um corpo que a esconde, sim.
            func covered() -> Bool {
                priority < 400 && space.intersects(CGRect(origin: p, size: .zero)) { i in
                    let other = bodies[i]
                    return other.z < b.z - 1 && hypot(other.x - b.x, other.y - b.y) + b.radius * 0.5 < other.radius
                }
            }
            guard alpha == 1 || filter.isEmpty, view.contains(p), !covered() else {
                if n.rect != nil { n.rect = nil; n.layer.opacity = 0 }
                continue
            }
            shownNames.insert(ObjectIdentifier(n))
            wishes.append(Wish(name: n, body: b, priority: priority, alpha: alpha))
        }
        for n in names.values where !shownNames.contains(ObjectIdentifier(n)) && n.rect != nil { n.rect = nil; n.layer.opacity = 0 }
        var taken: [CGRect] = overlays
        var labels = SpatialIndex(bounds)
        for (i, rect) in taken.enumerated() { labels.insert(i, rect) }
        for w in wishes.sorted(by: { $0.priority > $1.priority }) {
            let b = w.body, s = w.name.size, r = b.reach + 5
            func spot(_ side: Int) -> CGRect {
                switch side {
                case 0: CGRect(x: b.x - s.width / 2, y: b.y + r, width: s.width, height: s.height)
                case 1: CGRect(x: b.x - s.width / 2, y: b.y - r - s.height, width: s.width, height: s.height)
                case 2: CGRect(x: b.x + r + 2, y: b.y - s.height / 2, width: s.width, height: s.height)
                default: CGRect(x: b.x - r - 2 - s.width, y: b.y - s.height / 2, width: s.width, height: s.height)
                }
            }
            func free(_ rect: CGRect) -> Bool {
                let t = rect.insetBy(dx: -4, dy: -1)
                return bounds.contains(t) && !labels.intersects(t) { taken[$0].intersects(t) } && !space.intersects(t) { bodies[$0] != b && boxes[$0].intersects(t) }
            }
            let sides = [w.name.side] + [0, 1, 2, 3].filter { $0 != w.name.side }
            var side = sides.first { free(spot($0)) }
            // O nome da pasta pode cobrir corpos menores ou de trás, nunca outro nome nem um corpo maior à frente.
            if side == nil, w.priority >= 250 {
                side = sides.first { k in
                    let t = spot(k)
                    return !labels.intersects(t) { taken[$0].intersects(t) } && !space.intersects(t) {
                        bodies[$0].z < b.z && bodies[$0].radius > b.radius && boxes[$0].intersects(t)
                    }
                }
            }
            guard side != nil || w.priority >= 400 else { w.name.rect = nil; w.name.layer.opacity = 0; continue }
            var rect = spot(side ?? w.name.side)
            let z: CGFloat = w.priority >= 400 ? 1 : 0
            if w.name.layer.zPosition != z { w.name.layer.zPosition = z }
            rect.origin.x = max(4, min(bounds.width - rect.width - 4, rect.minX))
            if let side { w.name.side = side }
            w.name.rect = rect
            labels.insert(taken.count, rect)
            taken.append(rect)
            let position = CGPoint(x: rect.minX.rounded(), y: rect.minY.rounded())
            if w.name.layer.position != position { w.name.layer.position = position }
            if w.name.layer.opacity != w.alpha { w.name.layer.opacity = w.alpha }
        }
    }

    /// Cartão ao passar o mouse: o que é a nota, sem precisar abrir.
    private func placeCard() {
        guard let h = hovered, !dragged else { card.isHidden = true; return }
        card.show(items[h], links: neighbors[h].count)
        var box = NSRect(origin: NSPoint(x: mouse.x + 18, y: mouse.y + 18), size: card.frame.size)
        if box.maxX > bounds.maxX - 8 { box.origin.x = mouse.x - box.width - 18 }
        if box.maxY > bounds.maxY - 8 { box.origin.y = mouse.y - box.height - 18 }
        card.frame.origin = box.origin
        card.isHidden = false
    }

    // MARK: Mouse

    /// O corpo (ou o nome dele) debaixo do ponto; o da frente ganha.
    func body(at p: CGPoint) -> GalaxyFrame.Body.Kind? {
        var best: (GalaxyFrame.Body, Double)?
        for b in frameGrid.bodies {
            let reach: Double = if case .planet = b.kind { b.radius + 7 } else { b.radius * 1.1 }
            guard hypot(b.x - p.x, b.y - p.y) <= reach, b.z < best?.1 ?? .infinity else { continue }
            best = (b, b.z)
        }
        if let best { return best.0.kind }
        for b in frameGrid.bodies {
            let key: String = switch b.kind { case .star(let i): "e:" + zones[i].id; case .planet(let i): "n:" + items[i].id }
            if names[key]?.rect?.insetBy(dx: -3, dy: -3).contains(p) == true { return b.kind }
        }
        return nil
    }

    /// Pasta debaixo do ponto, contando o sistema inteiro (para o menu).
    private func zone(at p: CGPoint) -> Int? {
        if case .star(let i)? = body(at: p) { return i }
        let l = lens
        return galaxy.stars.indices.filter { i in
            guard let s = l.project(galaxy.stars[i].center) else { return false }
            return hypot(s.x - p.x, s.y - p.y) <= galaxy.stars[i].reach * l.focal / s.z
        }.min { (l.project(galaxy.stars[$0].center)?.z ?? 0) < (l.project(galaxy.stars[$1].center)?.z ?? 0) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func hover(_ kind: GalaxyFrame.Body.Kind?) {
        var note: Int?, star: Int?
        switch kind { case .planet(let i)?: note = i; case .star(let i)?: star = i; case nil: break }
        guard note != hovered || star != hoveredStar else { return }
        hovered = note; hoveredStar = star
        wake()
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        hover(body(at: mouse))
        if hovered != nil { wake() }
        (hovered != nil || hoveredStar != nil ? NSCursor.pointingHand : NSCursor.arrow).set()
        guard link != nil else { return }
        if hovered == nil, hoveredStar == nil {
            trail.follow(CGPoint(x: mouse.x / GalaxyFrame.cell, y: mouse.y / GalaxyFrame.cell))
            if !trail.isEmpty { pace() }
        } else { trail.lift() }
    }

    override func mouseExited(with event: NSEvent) { trail.lift(); hover(nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        dragStart = p; dragLast = p; dragged = false
        if let b = body(at: p) { grab = .body(b) } else {
            if event.clickCount == 2 { before = nil; fit(animated: true); return }
            grab = .space
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard grab != nil else { return }
        let p = convert(event.locationInWindow, from: nil)
        if !dragged {
            guard hypot(p.x - dragStart.x, p.y - dragStart.y) > 3 else { return }
            dragged = true
            hover(nil)
            NSCursor.closedHand.push()
        }
        let d = CGVector(dx: p.x - dragLast.x, dy: p.y - dragLast.y)
        dragLast = p
        take { $0.yaw -= Double(d.dx) * 0.0055; $0.pitch += Double(d.dy) * 0.0055 }
    }

    override func mouseUp(with event: NSEvent) {
        let was = grab
        grab = nil
        if dragged { NSCursor.pop(); dragged = false; return }
        guard case .body(let kind)? = was else { return }
        switch kind {
        case .planet(let i): if items.indices.contains(i) { openNote(items[i].url) }
        case .star(let i): if zones.indices.contains(i) { before = nil; focus(on: zones[i].id) }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            zoom(by: exp(-Double(event.scrollingDeltaY) * 0.01), at: convert(event.locationInWindow, from: nil))
            return
        }
        let unit = event.hasPreciseScrollingDeltas ? 1.0 : 12
        following = nil
        take { c in
            let k = c.distance / Self.focal * unit
            c.target -= c.right * Double(event.scrollingDeltaX) * k - c.up * Double(event.scrollingDeltaY) * k
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: max(0.2, 1 + Double(event.magnification)), at: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        before = nil
        if isHome, let z = zone(at: p) { focus(on: zones[z].id) } else { fit(animated: true) }
    }

    // MARK: Testes

    func spot(of id: String) -> CGPoint? {
        guard let i = index[id] else { return nil }
        return frameGrid.bodies.first { $0.kind == .planet(i) }.map { CGPoint(x: $0.x, y: $0.y) }
    }
    func spot(ofStar id: String) -> CGPoint? {
        guard let i = zones.firstIndex(where: { $0.id == id }) else { return nil }
        return frameGrid.bodies.first { $0.kind == .star(i) }.map { CGPoint(x: $0.x, y: $0.y) }
    }
    func noteID(at p: CGPoint) -> String? { if case .planet(let i)? = body(at: p) { items[i].id } else { nil } }
    func turn(_ angle: Double) { take { $0.yaw += angle } }
    func hoverNote(_ id: String?) {
        if let id, let p = spot(of: id) { mouse = p }
        hover(id.flatMap { index[$0] }.map { .planet($0) })
    }

    // MARK: Teclado

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            // Esc volta um passo: fecha a nota, ou mostra tudo de novo.
            if openFromCanvas != nil { selectedID = nil; fit(animated: true) }
            else if before != nil || selectedID != nil { brain?.closeEditor() } else { fit(animated: true) }
            return
        }
        if event.charactersIgnoringModifiers == "f" && event.modifierFlags.contains(.command) { if let openFromCanvas { openFromCanvas(nil) } else { brain?.focusSearch() }; return }
        // Setas andam de nota em nota (para o lado apertado), Return abre a nota.
        let dirs: [UInt16: CGVector] = [123: CGVector(dx: -1, dy: 0), 124: CGVector(dx: 1, dy: 0),
                                        125: CGVector(dx: 0, dy: 1), 126: CGVector(dx: 0, dy: -1)]
        if let d = dirs[event.keyCode] { selectNote(toward: d); return }
        if event.keyCode == 36 || event.keyCode == 76, let id = selectedID, let i = index[id] { openNote(items[i].url); return }
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            let middle = CGPoint(x: area.midX, y: area.midY)
            switch event.charactersIgnoringModifiers {
            case "+", "=": zoom(by: 1.3, at: middle); return
            case "-": zoom(by: 1 / 1.3, at: middle); return
            case "0": before = nil; fit(animated: true); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    private func selectNote(toward d: CGVector) {
        guard !items.isEmpty else { return }
        var spots: [Int: CGPoint] = [:]
        for b in frameGrid.bodies { if case .planet(let i) = b.kind { spots[i] = CGPoint(x: b.x, y: b.y) } }
        guard let id = selectedID, let cur = index[id], let p = spots[cur] else {
            // Nada selecionado: começa pela nota com mais ligações.
            if let i = galaxy.planets.indices.max(by: { galaxy.planets[$0].degree < galaxy.planets[$1].degree }) { selectedID = items[i].id }
            ensureVisible(selectedID); return
        }
        var best: (Int, CGFloat)?
        for (i, q) in spots where i != cur {
            let v = CGVector(dx: q.x - p.x, dy: q.y - p.y), dist = hypot(v.dx, v.dy)
            guard dist > 0 else { continue }
            let along = (v.dx * d.dx + v.dy * d.dy) / dist
            guard along > 0.5 else { continue }       // dentro de um cone de 60° para o lado
            let score = dist * (2 - along)
            if best == nil || score < best!.1 { best = (i, score) }
        }
        if let (i, _) = best { selectedID = items[i].id; ensureVisible(selectedID) } else { NSSound.beep() }
    }

    func ensureVisible(_ id: String?) {
        guard let id, let i = index[id] else { return }
        let seen = frameGrid.bodies.contains { $0.kind == .planet(i) && bounds.insetBy(dx: 40, dy: 40).contains(CGPoint(x: $0.x, y: $0.y)) }
        if !seen { focus(on: id) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        guard let brain else { return nil }
        if case .planet(let i)? = body(at: p) {
            let it = items[i]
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
            menu.addItem(ClosureMenuItem("Ver tudo") { [weak self] in self?.before = nil; self?.fit(animated: true) })
        }
        return menu
    }
}

/// Resumo de uma nota, ao lado do mouse.
private final class BrainNoteCard: NSView {
    private var text = NSAttributedString()
    private var shown = ""
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ n: Brain.Item, links: Int) {
        let key = "\(n.id)|\(links)|\(n.preview)"
        guard key != shown else { return }
        shown = key
        let body = n.preview.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(3).joined(separator: "\n")
        let folder = n.region.isEmpty ? "Soltas" : (n.id as NSString).deletingLastPathComponent.split(separator: "/").enumerated()
            .map { $0.offset == 0 ? Brain.displayName(String($0.element)) : String($0.element) }.joined(separator: " › ")
        let count = links == 0 ? "sem ligações" : (links == 1 ? "1 ligação" : "\(links) ligações")
        let t = NSMutableAttributedString(string: n.name + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.white])
        t.append(NSAttributedString(string: "\(folder) · \(count)", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.textSecondary]))
        let para = NSMutableParagraphStyle(); para.paragraphSpacingBefore = 6
        t.append(NSAttributedString(string: "\n" + (body.isEmpty ? "Nota vazia" : body), attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor(white: 1, alpha: 0.72), .paragraphStyle: para]))
        text = t
        let size = t.boundingRect(with: NSSize(width: 280, height: 200), options: [.usesLineFragmentOrigin]).size
        frame.size = NSSize(width: ceil(size.width) + 24, height: min(ceil(size.height), 200) + 20)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Radius.row, yRadius: Radius.row)
        NSColor(white: 0.13, alpha: 0.97).setFill()
        path.fill()
        NSColor(white: 1, alpha: 0.08).setStroke()
        path.stroke()
        text.draw(with: bounds.insetBy(dx: 12, dy: 10), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
