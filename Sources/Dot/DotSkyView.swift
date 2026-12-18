import AppKit
import QuartzCore

/// Fundo animado de pontos, um por tela: o Saturno na tela vazia (forte) e no canvas (bem fraco e lento), e uma `DotScene`
/// em cada uma das outras. Para quando a janela não está à vista; com "Reduzir movimento" fica parado.
final class DotSkyView: NSView {
    enum Style {
        case empty, canvas, brain, localhost, files, search, sleep, preview
        var scene: DotScene? {
            switch self {
            case .empty, .canvas: nil
            case .brain: .galaxy
            case .localhost: .radar
            case .files: .dunes
            case .search: .warp
            case .sleep: .moon
            case .preview: .meteors
            }
        }
        /// Atrás de listas e textos, só o bastante para se notar.
        var sky: CGFloat {
            switch self {
            case .empty: 0.34
            case .canvas: 0.1
            case .brain: 0.17
            case .localhost, .files: 0.15
            case .search: 0.3
            case .sleep, .preview: 0.2
            }
        }
        var planet: CGFloat { self == .empty ? 0.9 : 0.2 }
        /// O meteoro do mouse: quase a cor das estrelas de cada tela, só o bastante para se notar.
        var meteor: CGFloat { self == .empty ? 0.42 : self == .brain ? 0.24 : 0.17 }
        /// Só nas telas abertas; nos painéis o mouse está lendo ou clicando.
        var followsMouse: Bool { self == .empty || self == .canvas || self == .brain }
        /// No canvas o céu só deriva: poucos quadros bastam e não pesam atrás dos terminais.
        /// A lua fica parada (0): pode haver várias sessões guardadas à vista.
        var framesPerSecond: Double {
            switch self {
            case .empty, .search, .preview: 12
            case .localhost: 8
            case .brain, .files: 4
            case .canvas: 2
            case .sleep: 0
            }
        }
    }
    private let style: Style

    /// Área do texto, nas coordenadas desta vista.
    var quiet: NSRect = .null { didSet { if quiet != oldValue { needsDisplay = true } } }
    /// Instante mostrado (o relógio avança sozinho com a vista na tela).
    var time = DotSkyView.still { didSet { needsDisplay = true } }

    /// Instante parado, sem estrela cadente.
    private static let still = 2.5
    private var timer: Timer?
    /// Diz se o céu aparece naquele ponto da vista (no canvas, os cartões o cobrem).
    var isOpen: ((NSPoint) -> Bool)?
    private var trail = MeteorTrail()
    private let trailLayer = CAShapeLayer()
    private var trailLink: CADisplayLink?
    private var mouseMonitor: Any?
    private var observers: [(NotificationCenter, Any)] = []

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        trailLayer.fillColor = NSColor(white: 1, alpha: style.meteor).cgColor
        layer?.addSublayer(trailLayer)
        // A área de rastreamento faz a janela mandar o movimento do mouse; quem lê é o monitor, porque no canvas
        // esta vista fica atrás de tudo.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        let refresh: (Notification) -> Void = { [weak self] _ in self?.updateTimer() }
        let app = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        observers = [
            (app, app.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main, using: refresh)),
            (workspace, workspace.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                              object: nil, queue: .main, using: refresh)),
        ]
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        timer?.invalidate()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        for (center, token) in observers { center.removeObserver(token) }
    }

    var isAnimating: Bool { timer != nil }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateTimer() }
    override func viewDidHide() { super.viewDidHide(); updateTimer() }
    override func viewDidUnhide() { super.viewDidUnhide(); updateTimer() }

    private func updateTimer() {
        let runs = style.framesPerSecond > 0 && window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard runs != isAnimating else { return }
        timer?.invalidate()
        timer = nil
        if !runs { stopTrail() }
        watchMouse(runs)
        guard runs else {
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { time = Self.still }
            return
        }
        let interval = 1 / style.framesPerSecond
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.time += interval }
        t.tolerance = interval / 4
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    // MARK: Meteoro do mouse

    private func watchMouse(_ on: Bool) {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor); self.mouseMonitor = nil }
        guard on, style.followsMouse else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            if let self, event.window === self.window { self.followMouse(self.convert(event.locationInWindow, from: nil)) }
            return event
        }
    }

    /// Quem responde é o monitor; sem isto o evento subiria pela cadeia à toa.
    override func mouseMoved(with event: NSEvent) {}

    func followMouse(_ point: NSPoint) {
        guard bounds.contains(point), isOpen?(point) ?? true else { trail.lift(); return }
        trail.follow(CGPoint(x: point.x / DotSky.cell, y: point.y / DotSky.cell))
        guard !trail.isEmpty, trailLink == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(advanceTrail(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 40, preferred: 30)
        link.add(to: .main, forMode: .common)
        trailLink = link
    }

    @objc private func advanceTrail(_ link: CADisplayLink) {
        advanceTrail(by: link.targetTimestamp - link.timestamp)
        if trail.isEmpty { stopTrail() }
    }

    /// Uma camada só por cima do céu: o céu não é redesenhado por causa do mouse.
    func advanceTrail(by elapsed: Double) {
        trail.step(elapsed)
        let sky = makeSky(), cell = DotSky.cell, path = CGMutablePath()
        for c in trail.heat.keys {
            // Passa por trás do Saturno e apaga perto do texto, como as estrelas.
            let level = min(trail.level(c), Int((sky.calmness(Double(c.column), Double(c.row)) * 4).rounded()))
            guard level > 0, style.scene != nil || !sky.isPlanet(c.column, c.row) else { continue }
            let d = DotSky.diameters[level]
            path.addEllipse(in: CGRect(x: (CGFloat(c.column) + 0.5) * cell - d / 2, y: (CGFloat(c.row) + 0.5) * cell - d / 2, width: d, height: d))
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        trailLayer.path = path
        CATransaction.commit()
    }

    private func stopTrail() {
        trailLink?.invalidate()
        trailLink = nil
        trail = MeteorTrail()
        trailLayer.path = nil
    }

    // MARK: Desenho

    private func makeSky() -> DotSky {
        let cell = DotSky.cell
        var sky = DotSky(columns: Int(bounds.width / cell) + 1, rows: Int(bounds.height / cell) + 1)
        if !quiet.isNull {
            sky.quiet = CGRect(x: quiet.minX / cell, y: quiet.minY / cell, width: quiet.width / cell, height: quiet.height / cell)
        }
        sky.shootingStars = style == .empty
        return sky
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cell = DotSky.cell, sky = makeSky()
        let stars = CGMutablePath(), planet = CGMutablePath()
        for row in 0..<sky.rows {
            for column in 0..<sky.columns {
                let level = style.scene.map {
                    $0.level(column, row, columns: sky.columns, rows: sky.rows, at: time, calm: sky.calmness(Double(column), Double(row)))
                } ?? sky.level(column, row, at: time)
                guard level > 0 else { continue }
                let d = DotSky.diameters[level]
                (style.scene == nil && sky.isPlanet(column, row) ? planet : stars)
                    .addEllipse(in: CGRect(x: (CGFloat(column) + 0.5) * cell - d / 2, y: (CGFloat(row) + 0.5) * cell - d / 2, width: d, height: d))
            }
        }
        for (path, color) in [(stars, NSColor(white: 1, alpha: style.sky)), (planet, Theme.caret.withAlphaComponent(style.planet))] {
            ctx.addPath(path)
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
        }
    }
}
