import AppKit

enum BoardTool: String, CaseIterable, Codable {
    case pen, marker, eraser, select
}

/// Cor da tinta: guardada pelo nome, para o arquivo não depender dos valores do tema.
enum BoardInk: String, CaseIterable, Codable {
    case white, orange, yellow, green, blue, pink
}

/// Superfície de desenho da lousa: tinta, câmera, seleção e desfazer. Transparente: o fundo é de `BoardView`.
///
/// Os traços ficam em `strokes`, na ordem em que aparecem; `BoardSurface` pinta. Toda mudança passa por `commit`, que é
/// também o passo do desfazer.
final class BoardCanvas: NSView, NSMenuItemValidation {
    static let widths: [CGFloat] = [1, 2, 3, 4, 6, 8, 12, 16, 24]

    var tool = BoardTool.pen {
        didSet {
            if tool != oldValue {
                endGesture()
                if tool != .select { select([]) }
                refreshCursor()
            }
            onChange?()
        }
    }
    var ink = BoardInk.white { didSet { refreshCursor(); onChange?() } }
    /// Espessura em pontos da lousa (a tela multiplica pelo zoom).
    var lineWidth: CGFloat = 4 {
        didSet {
            if !(lineWidth > 0) { lineWidth = oldValue }
            refreshCursor()
            onChange?()
        }
    }

    /// Canto superior esquerdo da vista, em pontos da lousa (y para baixo), e a escala.
    var origin: CGPoint { camera.origin }
    var zoom: CGFloat { camera.zoom }
    var isEmpty: Bool { strokes.isEmpty }
    private(set) var isDrawing = false { didSet { if isDrawing != oldValue { onChange?() } } }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Mudou ferramenta, cor, espessura, conteúdo, `isDrawing` ou o desfazer: a barra se atualiza.
    var onChange: (() -> Void)?
    /// A câmera mudou (a cada quadro do gesto): o fundo acompanha.
    var onCamera: (() -> Void)?
    /// Folga ao enquadrar (o que a barra de ferramentas cobre).
    var insets = NSEdgeInsets(top: 56, left: 56, bottom: 56, right: 56)

    private(set) var camera = BoardCamera()
    private(set) var strokes: [BoardStroke] = []
    private(set) var selection: Set<Int> = []
    private var nextID = 1

    /// Um passo do desfazer. Mover = sai o traço antigo, entra o novo com o mesmo `id`.
    private struct Change { var removed: [BoardStroke]; var added: [BoardStroke] }
    private var undoStack: [Change] = [], redoStack: [Change] = []

    private var lifted: Set<Int> = []
    private(set) lazy var surface = BoardSurface { [weak self] in
        guard let self else { return [] }
        return self.lifted.isEmpty ? self.strokes : self.strokes.filter { !self.lifted.contains($0.id) }
    }
    private lazy var cameraMotion = BoardMotion(view: self)
    private lazy var shapeMotion = BoardMotion(view: self)

    // MARK: Gestos

    private final class Writing {
        var pen: BoardPen
        let live: BoardLiveInk
        let ink: BoardInk
        let isMarker: Bool
        let width: CGFloat
        var shape: BoardShape?
        /// Forma e ponto da mão no instante em que endireitou.
        var base: (shape: BoardShape, hand: CGPoint)?
        var hold: Timer?
        var rest: CGPoint
        init(pen: BoardPen, live: BoardLiveInk, ink: BoardInk, isMarker: Bool, width: CGFloat, rest: CGPoint) {
            self.pen = pen; self.live = live; self.ink = ink; self.isMarker = isMarker; self.width = width; self.rest = rest
        }
    }
    private final class Erasing {
        var last: CGPoint
        var removed: [BoardStroke] = []
        init(last: CGPoint) { self.last = last }
    }
    private final class Grabbing {
        let start: CGPoint          // na lousa
        let startView: CGPoint
        let hit: Int?
        var copies = false
        var moving: [BoardStroke] = []
        var sheet: BoardSurface.Sheet?
        var offset = CGVector.zero
        init(start: CGPoint, startView: CGPoint, hit: Int?) { self.start = start; self.startView = startView; self.hit = hit }
    }
    private final class Lassoing {
        var points: [CGPoint]
        let keep: Set<Int>
        let layer = CAShapeLayer()
        let scale: CGFloat
        init(at p: CGPoint, keep: Set<Int>, scale: CGFloat) { points = [p]; self.keep = keep; self.scale = scale }
    }
    private enum Gesture {
        case write(Writing), erase(Erasing), grab(Grabbing), lasso(Lassoing), pan(CGPoint)
    }
    private var gesture: Gesture?
    private var spaceDown = false
    private var coalescing: Bool?
    /// A inércia de um movimento anterior não puxa a lousa depois que a caneta encosta.
    private var ignoresMomentum = false
    private var scroll = CanvasScrollGesture()
    private var wheelGoal: BoardCamera?
    private var beforeFit: BoardCamera?

    private var selectionLayer: CALayer?
    private var pasteCount = 0

    private let store: BoardStore?
    private var pendingSave: DispatchWorkItem?
    private var needsSave = false
    private var edits = 0

    // MARK: Início

    /// `file` nil: nada é lido nem gravado.
    init(file: URL?) {
        store = file.map(BoardStore.init)
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true
        layer?.addSublayer(surface.root)
        if let saved = store?.load() {
            strokes = saved.strokes
            camera = saved.camera
            nextID = (strokes.last?.id ?? 0) + 1
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Lousa")
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { settleDown() }
        surface.backing = window?.backingScaleFactor ?? 2
        surface.isActive = window != nil
        refreshCursor()
    }
    override func viewDidHide() { super.viewDidHide(); settleDown() }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        surface.backing = window?.backingScaleFactor ?? 2
        refreshSelection()
    }
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        surface.look(camera, size: newSize)
    }
    override func resignFirstResponder() -> Bool {
        spaceDown = false
        refreshCursor()
        return super.resignFirstResponder()
    }

    /// Saiu da tela: nada continua andando.
    private func settleDown() {
        endGesture()
        cameraMotion.stop()
        wheelGoal = nil
        spaceDown = false
    }

    deinit { if coalescing != nil { NSEvent.isMouseCoalescingEnabled = true } }

    // MARK: Câmera

    private func look(_ c: BoardCamera) {
        guard c != camera else { return }
        let zoomed = c.zoom != camera.zoom
        camera = c
        surface.look(c, size: bounds.size)
        if zoomed { refreshSelection(); refreshCursor() }
        onCamera?()
        scheduleSave(after: 1.5)
    }

    private func fly(to c: BoardCamera, seconds: Double) {
        let from = camera
        cameraMotion.run(seconds) { [weak self] t in self?.look(from.interpolated(to: c, t)) }
    }

    private func stopFlight() { cameraMotion.stop(); wheelGoal = nil }

    private var middle: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    private func zoomStep(_ k: CGFloat) {
        guard gesture == nil else { return }
        // Toques seguidos somam no destino, sem esperar a animação.
        let goal = cameraMotion.isRunning ? wheelGoal ?? camera : camera
        let next = goal.zoomed(to: goal.zoom * k, at: middle)
        fly(to: next, seconds: 0.19)
        wheelGoal = next
    }
    func zoomIn() { zoomStep(1.25) }
    func zoomOut() { zoomStep(1 / 1.25) }
    func resetZoom() {
        guard gesture == nil else { return }
        wheelGoal = nil
        fly(to: camera.zoomed(to: 1, at: middle), seconds: 0.19)
    }

    var contentBounds: CGRect { strokes.reduce(CGRect.null) { $0.union($1.bounds) } }

    /// Enquadra todo o desenho.
    func showAll() {
        guard gesture == nil else { return }
        wheelGoal = nil
        fly(to: strokes.isEmpty ? BoardCamera() : .fitting(contentBounds, in: bounds.size, insets: insets), seconds: 0.28)
    }

    override func scrollWheel(with event: NSEvent) {
        let kind = scroll.route(phase: event.phase, momentum: event.momentumPhase) {
            CanvasScrollGesture.destination(modifiers: event.modifierFlags, overFocused: false)
        }
        if event.momentumPhase.isEmpty { ignoresMomentum = false }
        guard gesture == nil, !ignoresMomentum else { return }
        let precise = event.hasPreciseScrollingDeltas
        if kind == .zoom {
            guard event.momentumPhase.isEmpty, event.scrollingDeltaY != 0 else { return }
            let k = CanvasScrollGesture.zoomFactor(delta: event.scrollingDeltaY, precise: precise)
            let p = convert(event.locationInWindow, from: nil)
            if precise { stopFlight(); look(camera.zoomed(to: camera.zoom * k, at: p)) } else {
                let goal = (wheelGoal ?? camera).zoom * k
                let next = camera.zoomed(to: goal, at: p)
                fly(to: next, seconds: 0.115)
                wheelGoal = next
            }
            return
        }
        var d = CGVector(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
        guard d != .zero else { return }
        if precise { stopFlight(); look(camera.panned(d)) } else {
            // O AppKit já troca os eixos com ⇧ na maioria dos mouses.
            if event.modifierFlags.contains(.shift), d.dx == 0 { d = CGVector(dx: d.dy, dy: 0) }
            let next = (cameraMotion.isRunning ? wheelGoal ?? camera : camera).panned(CGVector(dx: d.dx * 36, dy: d.dy * 36))
            fly(to: next, seconds: 0.125)
            wheelGoal = next
        }
    }

    override func magnify(with event: NSEvent) {
        guard gesture == nil else { return }
        stopFlight()
        look(camera.zoomed(to: camera.zoom * max(0.2, 1 + event.magnification), at: convert(event.locationInWindow, from: nil)))
    }

    /// Toque duplo de dois dedos: mostra tudo, ou volta para onde estava.
    override func smartMagnify(with event: NSEvent) { toggleFit() }

    func toggleFit() {
        guard gesture == nil, !strokes.isEmpty else { return }
        let all = BoardCamera.fitting(contentBounds, in: bounds.size, insets: insets)
        wheelGoal = nil
        if camera.isNear(all), let back = beforeFit { fly(to: back, seconds: 0.28) } else {
            beforeFit = camera
            fly(to: all, seconds: 0.28)
        }
    }

    // MARK: Mouse

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    /// Só a caneta de um tablet manda pressão de verdade; o mouse diz sempre 1.
    private func pressure(_ e: NSEvent) -> CGFloat? {
        e.type != .leftMouseUp && e.subtype == .tabletPoint ? CGFloat(e.pressure) : nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        press(point(event), time: event.timestamp, pressure: pressure(event), modifiers: event.modifierFlags)
    }
    override func mouseDragged(with event: NSEvent) {
        drag(point(event), time: event.timestamp, pressure: pressure(event), modifiers: event.modifierFlags)
    }
    override func mouseUp(with event: NSEvent) { release(point(event), modifiers: event.modifierFlags) }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, gesture == nil else { return super.otherMouseDown(with: event) }
        stopFlight()
        gesture = .pan(point(event))
        refreshCursor()
    }
    override func otherMouseDragged(with event: NSEvent) {
        guard case .pan? = gesture else { return super.otherMouseDragged(with: event) }
        drag(point(event), time: event.timestamp)
    }
    override func otherMouseUp(with event: NSEvent) {
        guard case .pan? = gesture else { return super.otherMouseUp(with: event) }
        release(point(event))
    }

    func press(_ p: CGPoint, time: TimeInterval, pressure: CGFloat? = nil, modifiers: NSEvent.ModifierFlags = []) {
        endGesture()
        stopFlight()
        ignoresMomentum = true
        if spaceDown { gesture = .pan(p); refreshCursor(); return }
        let at = camera.board(p)
        switch tool {
        case .pen, .marker:
            // Todos os pontos que o sistema tem, não um por quadro.
            coalescing = NSEvent.isMouseCoalescingEnabled
            NSEvent.isMouseCoalescingEnabled = false
            let isMarker = tool == .marker, width = lineWidth * (isMarker ? BoardGeometry.markerScale : 1)
            let live = BoardLiveInk(ink: ink, width: width, isMarker: isMarker, scale: camera.zoom)
            let w = Writing(pen: BoardPen(at: at, time: time, pressure: pressure, zoom: camera.zoom, uniform: isMarker),
                            live: live, ink: ink, isMarker: isMarker, width: width, rest: p)
            gesture = .write(w)
            BoardSurface.still {
                surface.add(live.holder, at: isMarker ? .marker : .pen, scale: camera.zoom)
                live.show(w.pen)
            }
            isDrawing = true
        case .eraser:
            let e = Erasing(last: at)
            gesture = .erase(e)
            isDrawing = true
            erase(e, to: at)
        case .select:
            let hit = stroke(at: at)?.id
            if let hit, !selection.contains(hit), !selectionContains(at) || modifiers.contains(.shift) {
                select(modifiers.contains(.shift) ? selection.union([hit]) : [hit])
                gesture = .grab(Grabbing(start: at, startView: p, hit: nil))
            } else if let hit, modifiers.contains(.shift) {
                select(selection.subtracting([hit]))
            } else if hit != nil || selectionContains(at) {
                gesture = .grab(Grabbing(start: at, startView: p, hit: hit ?? 0))
            } else {
                let l = Lassoing(at: at, keep: modifiers.contains(.shift) ? selection : [], scale: camera.zoom)
                select(l.keep)
                l.layer.fillColor = Theme.folderTint.withAlphaComponent(0.08).cgColor
                l.layer.fillRule = .evenOdd
                l.layer.strokeColor = Theme.folderTint.cgColor
                l.layer.lineWidth = 1.5
                l.layer.lineJoin = .round
                l.layer.lineDashPattern = [5, 4]
                BoardSurface.still { surface.add(l.layer, at: .above, scale: l.scale) }
                gesture = .lasso(l)
            }
        }
    }

    func drag(_ p: CGPoint, time: TimeInterval, pressure: CGFloat? = nil, modifiers: NSEvent.ModifierFlags = []) {
        let at = camera.board(p)
        switch gesture {
        case .write(let w): write(w, to: at, view: p, time: time, pressure: pressure, proportional: modifiers.contains(.shift))
        case .erase(let e): erase(e, to: at)
        case .grab(let g): grab(g, to: at, view: p, copies: modifiers.contains(.option))
        case .lasso(let l):
            let last = l.points[l.points.count - 1]
            guard hypot(at.x - last.x, at.y - last.y) * camera.zoom >= 2 else { return }
            l.points.append(at)
            let path = CGMutablePath()
            path.addLines(between: l.points.map { CGPoint(x: $0.x * l.scale, y: $0.y * l.scale) })
            path.closeSubpath()
            BoardSurface.still { l.layer.path = path }
        case .pan(let last):
            gesture = .pan(p)
            look(camera.panned(CGVector(dx: p.x - last.x, dy: p.y - last.y)))
        case nil: break
        }
    }

    func release(_ p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard let g = gesture else { return }
        if case .grab(let grab) = g, grab.moving.isEmpty, let hit = grab.hit {
            // Clique sem arrastar dentro da seleção: fica só o traço clicado, ou nada.
            gesture = nil
            select(hit > 0 ? [hit] : [])
            refreshCursor()
            return
        }
        endGesture()
    }

    /// Fecha o gesto como se a mão tivesse soltado.
    private func endGesture() {
        guard let g = gesture else { return }
        gesture = nil
        switch g {
        case .write(let w): finish(w)
        case .erase(let e):
            if !e.removed.isEmpty { record(Change(removed: e.removed.sorted { $0.id < $1.id }, added: [])) }
        case .grab(let g): drop(g)
        case .lasso(let l):
            surface.remove(l.layer)
            guard l.points.count > 2 else { break }
            let path = CGMutablePath()
            path.addLines(between: l.points)
            path.closeSubpath()
            select(l.keep.union(strokes.filter { $0.isInside(path) }.map(\.id)))
        case .pan: break
        }
        restoreCoalescing()
        isDrawing = false
        refreshCursor()
    }

    /// Esc no meio do gesto: como se não tivesse acontecido.
    private func cancelGesture() {
        guard let g = gesture else { return }
        gesture = nil
        switch g {
        case .write(let w):
            w.hold?.invalidate()
            shapeMotion.stop()
            surface.remove(w.live.holder)
        case .erase(let e): if !e.removed.isEmpty { replace(removing: [], adding: e.removed) }
        case .grab(let g):
            if let sheet = g.sheet {
                lifted = []
                surface.invalidate(g.moving.map(\.bounds))
                surface.whenShown { [surface] in surface.remove(sheet) }
                refreshSelection()
            }
        case .lasso(let l): surface.remove(l.layer)
        case .pan: break
        }
        restoreCoalescing()
        isDrawing = false
        refreshCursor()
    }

    private func restoreCoalescing() {
        if let coalescing { NSEvent.isMouseCoalescingEnabled = coalescing }
        coalescing = nil
    }

    // MARK: Escrever

    static let holdTime = 0.5

    private func write(_ w: Writing, to at: CGPoint, view p: CGPoint, time: TimeInterval, pressure: CGFloat?, proportional: Bool) {
        if let base = w.base {
            // Uma tremida ao soltar não estraga a forma.
            guard w.shape != base.shape || hypot(at.x - base.hand.x, at.y - base.hand.y) * camera.zoom > 3 else { return }
            shapeMotion.stop()
            let shape = base.shape.dragged(from: base.hand, to: at, proportional: proportional)
            w.shape = shape
            BoardSurface.still { w.live.show(shape.points, straight: shape.isStraight) }
            return
        }
        w.pen.add(at, time: time, pressure: pressure)
        BoardSurface.still { w.live.show(w.pen) }
        guard !w.isMarker else { return }
        if w.hold == nil || hypot(p.x - w.rest.x, p.y - w.rest.y) > 3 {
            w.rest = p
            if let hold = w.hold { hold.fireDate = Date(timeIntervalSinceNow: Self.holdTime) } else {
                // Repete só para poder ser adiado; reconhecer ou não, cada parada tenta uma vez.
                let hold = Timer(timeInterval: Self.holdTime, repeats: true) { [weak self, weak w] t in
                    t.fireDate = .distantFuture
                    if let self, let w { self.straighten(w) }
                }
                RunLoop.main.add(hold, forMode: .common)
                w.hold = hold
            }
        }
    }

    /// A mão parou: se o rabisco é claramente uma forma, ela fica limpa.
    func straightenNow() { if case .write(let w)? = gesture, !w.isMarker { straighten(w) } }

    private func straighten(_ w: Writing) {
        guard w.base == nil, !w.pen.isDot else { return }
        let rough = w.pen.points
        guard let shape = BoardShape.recognize(rough.map(\.point), zoom: camera.zoom) else { return }
        w.hold?.invalidate()
        w.shape = shape
        w.base = (shape, w.pen.end)
        if Settings.canvasHaptics, window?.isKeyWindow == true {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        let goal = rough.map { shape.nearest(to: $0.point) }
        shapeMotion.run(0.14) { t in
            BoardSurface.still {
                if t >= 1 { w.live.show(shape.points, straight: shape.isStraight); return }
                w.live.show(zip(rough, goal).map { p, q in
                    BoardPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t, w: p.w + (1 - p.w) * t)
                }, straight: true)
            }
        }
    }

    private func finish(_ w: Writing) {
        w.hold?.invalidate()
        shapeMotion.stop()
        let points = w.shape?.points ?? w.pen.finished(width: w.width)
        let straight = w.shape?.isStraight ?? false
        BoardSurface.still { w.live.show(points, straight: straight) }
        let shape = BoardGeometry(isMarker: w.isMarker, ink: w.ink, width: w.width, straight: straight, points: points)
        commit(Change(removed: [], added: [BoardStroke(id: takeID(), shape: shape)]))
        let holder = w.live.holder
        surface.whenShown { [surface] in surface.remove(holder) }
    }

    private func takeID() -> Int { defer { nextID += 1 }; return nextID }

    // MARK: Apagar

    static let eraserRadius: CGFloat = 9

    private func erase(_ e: Erasing, to at: CGPoint) {
        let r = Self.eraserRadius / camera.zoom
        let gone = strokes.filter { $0.touches(from: e.last, to: at, radius: r) }
        e.last = at
        guard !gone.isEmpty else { return }
        e.removed += gone
        replace(removing: gone, adding: [])
        fade(gone)
    }

    /// O traço que saiu some aos poucos, por cima do que ficou.
    private func fade(_ gone: [BoardStroke]) {
        guard window != nil, gone.count <= 60, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let scale = camera.zoom
        surface.whenShown { [weak self] in
            guard let self else { return }
            for s in gone {
                let live = BoardLiveInk(ink: s.shape.ink, width: s.shape.width, isMarker: s.shape.isMarker, scale: scale)
                live.show(s.shape.points, straight: s.shape.straight)
                let holder = live.holder
                self.surface.add(holder, at: s.shape.isMarker ? .marker : .pen, scale: scale, offset: s.offset)
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = holder.opacity
                a.toValue = 0
                a.duration = 0.2
                a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                holder.opacity = 0
                holder.add(a, forKey: "some")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.surface.remove(holder) }
            }
        }
    }

    // MARK: Selecionar

    private func stroke(at p: CGPoint) -> BoardStroke? {
        let r = 6 / camera.zoom
        // A caneta fica na frente do marca-texto.
        return strokes.last { !$0.shape.isMarker && $0.touches(from: p, to: p, radius: r) }
            ?? strokes.last { $0.shape.isMarker && $0.touches(from: p, to: p, radius: 0) }
    }

    private var selected: [BoardStroke] { selection.isEmpty ? [] : strokes.filter { selection.contains($0.id) } }
    private func box(_ s: [BoardStroke]) -> CGRect {
        s.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -8 / camera.zoom, dy: -8 / camera.zoom)
    }
    private func selectionContains(_ p: CGPoint) -> Bool { !selection.isEmpty && box(selected).contains(p) }

    func select(_ ids: Set<Int>) {
        guard ids != selection else { return }
        selection = ids
        refreshSelection()
    }

    /// Caixa em volta da seleção e um halo em cada traço (com muitos, só a caixa).
    private func refreshSelection() {
        BoardSurface.still {
            if let selectionLayer { surface.remove(selectionLayer) }
            selectionLayer = nil
            var list = selected, offset = CGVector.zero
            if case .grab(let g)? = gesture, !g.moving.isEmpty { list = g.moving; offset = g.offset }
            guard !list.isEmpty else { return }
            let holder = CALayer(), k = camera.zoom
            let frame = box(list).applying(CGAffineTransform(scaleX: k, y: k))
            let edge = CAShapeLayer()
            let r = min(Radius.control, frame.width / 2, frame.height / 2)
            edge.path = CGPath(roundedRect: frame, cornerWidth: r, cornerHeight: r, transform: nil)
            edge.fillColor = Theme.folderTint.withAlphaComponent(0.05).cgColor
            edge.strokeColor = Theme.folderTint.withAlphaComponent(0.8).cgColor
            edge.lineWidth = 1
            holder.addSublayer(edge)
            if list.count <= 200 {
                // Opacos num grupo translúcido: halos vizinhos não somam.
                let halos = CALayer()
                halos.opacity = 0.3
                halos.allowsGroupOpacity = true
                holder.addSublayer(halos)
                for s in list {
                    let halo = CAShapeLayer()
                    let flat = BoardPath.flatten(s.shape.points, straight: s.shape.straight, tolerance: 0.3, scale: k)
                    var t = CGAffineTransform(translationX: s.offset.dx * k, y: s.offset.dy * k)
                    halo.path = BoardPath.axis(flat).copy(using: &t)
                    halo.fillColor = nil
                    halo.strokeColor = Theme.folderTint.cgColor
                    halo.lineWidth = s.shape.width * k + 7
                    halo.lineCap = .round
                    halo.lineJoin = .round
                    halos.addSublayer(halo)
                }
            }
            surface.add(holder, at: .below, scale: k, offset: offset)
            selectionLayer = holder
        }
    }

    private func grab(_ g: Grabbing, to at: CGPoint, view p: CGPoint, copies: Bool) {
        if g.moving.isEmpty {
            guard hypot(p.x - g.startView.x, p.y - g.startView.y) > 3 else { return }
            let list = selected
            guard !list.isEmpty else { return }
            g.copies = copies
            g.moving = copies ? list.map { $0.moved(by: .zero, id: takeID()) } : list
            let moving = g.moving
            let sheet = BoardSurface.Sheet { moving }
            g.sheet = sheet
            if !copies { lifted = selection }
            surface.add(sheet)
            surface.invalidate(moving.map(\.bounds))
        }
        g.offset = CGVector(dx: at.x - g.start.x, dy: at.y - g.start.y)
        guard let sheet = g.sheet else { return }
        BoardSurface.still {
            surface.move(sheet, to: g.offset)
            if let selectionLayer { surface.move(selectionLayer, to: g.offset) }
        }
    }

    private func drop(_ g: Grabbing) {
        guard let sheet = g.sheet else { return }
        lifted = []
        let moved = g.moving.map { $0.moved(by: g.offset) }
        if g.copies { selection = Set(moved.map(\.id)) }
        commit(Change(removed: g.copies ? [] : g.moving, added: moved))
        surface.whenShown { [surface] in surface.remove(sheet) }
    }

    func deleteSelection() {
        let list = selected
        guard gesture == nil, !list.isEmpty else { return }
        commit(Change(removed: list, added: []))
        fade(list)
    }

    // MARK: Conteúdo e desfazer

    private func commit(_ c: Change) {
        replace(removing: c.removed, adding: c.added)
        record(c)
    }

    private func record(_ c: Change) {
        undoStack.append(c)
        if undoStack.count > 500 { undoStack.removeFirst() }
        redoStack = []
        scheduleSave()
        onChange?()
    }

    private func replace(removing: [BoardStroke], adding: [BoardStroke]) {
        if !removing.isEmpty {
            let ids = Set(removing.map(\.id))
            strokes.removeAll { ids.contains($0.id) }
        }
        if let first = adding.first {
            let sorted = first.id > (strokes.last?.id ?? 0)
            strokes += adding
            if !sorted { strokes.sort { $0.id < $1.id } }
        }
        if !selection.isEmpty {
            let alive = Set(strokes.map(\.id))
            selection.formIntersection(alive)
            refreshSelection()
        }
        needsSave = true
        surface.invalidate(removing.map(\.bounds) + adding.map(\.bounds))
    }

    @objc func undo(_ sender: Any?) {
        guard gesture == nil, let c = undoStack.popLast() else { return }
        replace(removing: c.added, adding: c.removed)
        redoStack.append(c)
        scheduleSave()
        onChange?()
    }
    @objc func redo(_ sender: Any?) {
        guard gesture == nil, let c = redoStack.popLast() else { return }
        replace(removing: c.removed, adding: c.added)
        undoStack.append(c)
        scheduleSave()
        onChange?()
    }

    /// Apaga tudo; dá para desfazer.
    func clear() {
        endGesture()
        guard !strokes.isEmpty else { return }
        commit(Change(removed: strokes, added: []))
    }

    // MARK: Copiar e colar

    static let pasteboardType = NSPasteboard.PasteboardType("com.joaosimi.dot.lousa")

    @objc func copy(_ sender: Any?) { copySelection(to: .general) }
    @objc func cut(_ sender: Any?) { if copySelection(to: .general) { deleteSelection() } }
    @objc func paste(_ sender: Any?) { paste(from: .general) }
    @objc func delete(_ sender: Any?) { deleteSelection() }
    override func selectAll(_ sender: Any?) {
        guard gesture == nil, !strokes.isEmpty else { return }
        tool = .select
        select(Set(strokes.map(\.id)))
    }

    @discardableResult
    func copySelection(to board: NSPasteboard) -> Bool {
        let list = selected
        guard gesture == nil, !list.isEmpty else { return false }
        board.clearContents()
        board.setData(BoardFile(strokes: list).encode(), forType: Self.pasteboardType)
        if let png = Self.bitmap(list)?.representation(using: .png, properties: [:]) { board.setData(png, forType: .png) }
        pasteCount = 0
        return true
    }

    func paste(from board: NSPasteboard) {
        guard gesture == nil, let data = board.data(forType: Self.pasteboardType),
              let file = try? BoardFile.decode(data), !file.strokes.isEmpty else { return }
        pasteCount += 1
        // Ao lado do original; se ele está fora da vista, no meio da tela.
        let from = file.strokes.reduce(CGRect.null) { $0.union($1.bounds) }
        let step = CGFloat(pasteCount) * 20 / camera.zoom
        var d = CGVector(dx: step, dy: step)
        let view = camera.visible(bounds.size)
        if !view.contains(CGPoint(x: from.midX + d.dx, y: from.midY + d.dy)) { d = CGVector(dx: view.midX - from.midX, dy: view.midY - from.midY) }
        let added = file.strokes.map { $0.moved(by: d, id: takeID()) }
        tool = .select
        commit(Change(removed: [], added: added))
        select(Set(added.map(\.id)))
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let free = gesture == nil
        switch item.action {
        case #selector(undo(_:)): return free && canUndo
        case #selector(redo(_:)): return free && canRedo
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)): return free && !selection.isEmpty
        case #selector(paste(_:)): return free && NSPasteboard.general.availableType(from: [Self.pasteboardType]) != nil
        case #selector(selectAll(_:)): return free && !isEmpty
        default: return true
        }
    }

    // MARK: Imagem

    /// Desenho inteiro com o fundo da lousa, para copiar ou exportar. `nil` se vazio.
    func image() -> NSImage? {
        guard let rep = Self.bitmap(strokes) else { return nil }
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }

    private static func bitmap(_ strokes: [BoardStroke]) -> NSBitmapImageRep? {
        guard !strokes.isEmpty else { return nil }
        let r = strokes.reduce(CGRect.null) { $0.union($1.bounds) }.insetBy(dx: -32, dy: -32)
        // Nítida em tela retina, sem passar de um tamanho que qualquer app abre.
        let k = min(2, 8192 / max(r.width, r.height))
        let w = max(1, Int((r.width * k).rounded(.up))), h = max(1, Int((r.height * k).rounded(.up)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.setFillColor(Theme.canvas.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: k, y: -k)
        ctx.translateBy(x: -r.minX, y: -r.minY)
        for s in strokes where s.shape.isMarker { s.draw(in: ctx, scale: k) }
        for s in strokes where !s.shape.isMarker { s.draw(in: ctx, scale: k) }
        guard let cg = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = CGSize(width: CGFloat(w) / 2, height: CGFloat(h) / 2)
        return rep
    }

    // MARK: Gravar

    private func scheduleSave(after seconds: Double = 0.7) {
        guard store != nil else { return }
        needsSave = true
        edits += 1
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveSoon() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func saveSoon() {
        pendingSave = nil
        // No meio de um gesto a borracha já tirou traços que Esc ainda devolve.
        guard gesture == nil else { return scheduleSave() }
        guard let store, needsSave else { return }
        let edit = edits
        needsSave = false
        store.save(BoardFile(camera: camera, strokes: strokes)) { [weak self] ok in
            // Não gravou (disco cheio, pasta sem permissão): a próxima mudança ou `save()` tenta de novo.
            if !ok, let self, self.edits == edit { self.needsSave = true }
        }
    }

    /// Grava já o que falta (ao sair da tela e ao fechar o app).
    func save() {
        endGesture()
        pendingSave?.cancel()
        pendingSave = nil
        guard let store else { return }
        if needsSave { needsSave = !store.saveNow(BoardFile(camera: camera, strokes: strokes)) } else { store.wait() }
    }

    // MARK: Teclado

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if !mods.isEmpty || !press(key: event.charactersIgnoringModifiers?.lowercased() ?? "", code: event.keyCode, isRepeat: event.isARepeat) {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49, spaceDown else { return super.keyUp(with: event) }
        spaceDown = false
        refreshCursor()
    }

    /// `false`: a tecla não é da lousa.
    func press(key: String, code: UInt16, isRepeat: Bool = false) -> Bool {
        if code == 53 {
            if gesture != nil { cancelGesture(); return true }
            if !selection.isEmpty { select([]); return true }
            return false
        }
        if code == 51 || code == 117 {
            guard !selection.isEmpty else { return false }
            deleteSelection()
            return true
        }
        if code == 49 {
            if !isRepeat, gesture == nil { spaceDown = true; refreshCursor() }
            return true
        }
        let tools: [String: BoardTool] = ["p": .pen, "1": .pen, "m": .marker, "2": .marker, "e": .eraser, "3": .eraser, "v": .select, "4": .select]
        // Com a mão desenhando, a tecla não troca nada, mas também não vaza para outra tela.
        if let t = tools[key] { if gesture == nil, !isRepeat { tool = t }; return true }
        switch key {
        case "[", "]":
            guard gesture == nil else { return true }
            if key == "[" { if let w = Self.widths.last(where: { $0 < lineWidth }) { lineWidth = w } }
            else if let w = Self.widths.first(where: { $0 > lineWidth }) { lineWidth = w }
        case "0": showAll()
        case "+", "=": zoomIn()
        case "-", "_": zoomOut()
        default: return false
        }
        return true
    }

    // MARK: Cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate], owner: self))
    }
    override func cursorUpdate(with event: NSEvent) { if isUnderMouse { cursor.set() } }
    override func mouseMoved(with event: NSEvent) {
        let over = isUnderMouse
        if over { cursor.set() } else if wasUnderMouse { NSCursor.arrow.set() }   // passou para um botão por cima
        wasUnderMouse = over
    }
    override func mouseExited(with event: NSEvent) {
        if wasUnderMouse, gesture == nil { NSCursor.arrow.set() }
        wasUnderMouse = false
    }
    private var wasUnderMouse = false

    private var isUnderMouse: Bool {
        guard let window, let root = window.contentView, window.isKeyWindow else { return false }
        let p = window.mouseLocationOutsideOfEventStream
        return root.hitTest(root.superview?.convert(p, from: nil) ?? p) === self
    }

    private func refreshCursor() {
        toolCursor = nil
        if gesture != nil || isUnderMouse { cursor.set() }
    }

    private var toolCursor: NSCursor?
    private var cursor: NSCursor {
        if case .pan? = gesture { return .closedHand }
        if spaceDown { return .openHand }
        switch tool {
        case .select:
            guard gesture == nil, let window else { return .crosshair }
            let p = camera.board(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            return selectionContains(p) || stroke(at: p) != nil ? .arrow : .crosshair
        case .eraser:
            if let toolCursor { return toolCursor }
            toolCursor = Self.ring(diameter: Self.eraserRadius * 2, fill: NSColor(white: 1, alpha: 0.12), edge: NSColor(white: 1, alpha: 0.9))
        case .pen:
            if let toolCursor { return toolCursor }
            toolCursor = Self.ring(diameter: lineWidth * zoom, fill: ink.color, edge: nil)
        case .marker:
            if let toolCursor { return toolCursor }
            toolCursor = Self.ring(diameter: lineWidth * BoardGeometry.markerScale * zoom,
                                   fill: ink.color.withAlphaComponent(0.35), edge: ink.color)
        }
        return toolCursor ?? .crosshair
    }

    /// Círculo do tamanho da ponta, com contorno escuro para aparecer também por cima da própria tinta.
    private static func ring(diameter: CGFloat, fill: NSColor, edge: NSColor?) -> NSCursor {
        let d = min(180, max(5, diameter)), side = ceil(d) + 6
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { r in
            let circle = NSBezierPath(ovalIn: NSRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d))
            NSColor(white: 0, alpha: 0.75).setStroke()
            circle.lineWidth = edge == nil ? 2.5 : 4
            circle.stroke()
            fill.setFill()
            circle.fill()
            if let edge { edge.setStroke(); circle.lineWidth = 1.5; circle.stroke() }
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }
}
