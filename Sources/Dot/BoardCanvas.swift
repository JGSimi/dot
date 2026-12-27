import AppKit

enum BoardTool: String, CaseIterable, Codable {
    case pen, marker, eraser, select, rectangle, ellipse, diamond, triangle, wire, text

    var figure: BoardFigure.Kind? { BoardFigure.Kind(rawValue: rawValue) }
    /// Sai tinta da ponta: o botão mostra a cor.
    var usesInk: Bool { self != .eraser && self != .select }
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
                finishEditing()
                endGesture()
                aim(nil)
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
    /// Elemento cujo texto está no campo de edição: nas telhas, a forma sai sem ele e o texto solto não sai.
    private var masked: (id: Int, as: BoardStroke?)?
    private(set) var editor: BoardEditor?
    private(set) lazy var surface = BoardSurface { [weak self] in
        guard let self else { return [] }
        guard !self.lifted.isEmpty || self.masked != nil else { return self.strokes }
        return self.strokes.compactMap { s in
            if self.lifted.contains(s.id) { return nil }
            return s.id == self.masked?.id ? self.masked?.as : s
        }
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
        var guides: BoardGuides?
        var offset = CGVector.zero
        var wires: [Following] = []
        var started = false
        init(start: CGPoint, startView: CGPoint, hit: Int?) { self.start = start; self.startView = startView; self.hit = hit }
    }
    private final class Lassoing {
        var points: [CGPoint]
        let keep: Set<Int>
        let layer = CAShapeLayer()
        let scale: CGFloat
        init(at p: CGPoint, keep: Set<Int>, scale: CGFloat) { points = [p]; self.keep = keep; self.scale = scale }
    }
    /// Um elemento que muda a cada quadro, por cima das telhas.
    private final class Following {
        let before: BoardStroke?
        var now: BoardStroke
        let live: BoardLive
        init(before: BoardStroke?, now: BoardStroke, live: BoardLive) { self.before = before; self.now = now; self.live = live }
    }
    private final class Shaping {
        let start: CGPoint, startView: CGPoint, kind: BoardFigure.Kind
        var piece: Following?
        init(start: CGPoint, startView: CGPoint, kind: BoardFigure.Kind) { self.start = start; self.startView = startView; self.kind = kind }
    }
    private final class Resizing {
        /// Canto parado e canto na mão.
        let anchor: CGPoint, corner: CGPoint, start: CGPoint
        let piece: Following
        var wires: [Following] = []
        var changed = false
        init(anchor: CGPoint, corner: CGPoint, start: CGPoint, piece: Following) { self.anchor = anchor; self.corner = corner; self.start = start; self.piece = piece }
    }
    private final class Wiring {
        var wire: BoardWire
        /// A ponta na mão é a do começo (só ao religar um fio que já existe).
        let holdsStart: Bool
        let startView: CGPoint
        let piece: Following
        var moved = false
        var port: Int?
        init(wire: BoardWire, holdsStart: Bool, startView: CGPoint, piece: Following) {
            self.wire = wire; self.holdsStart = holdsStart; self.startView = startView; self.piece = piece
        }
    }
    private enum Gesture {
        case write(Writing), erase(Erasing), grab(Grabbing), lasso(Lassoing), pan(CGPoint)
        case shape(Shaping), resize(Resizing), wire(Wiring)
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
    /// Alças de tamanho e pontos de ligação, por cima da tinta.
    private var handleLayer: CALayer?
    private var aimed: (id: Int, layer: CALayer)?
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
        finishEditing()
        endGesture()
        aim(nil)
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
        editor?.follow(c)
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
        if event.clickCount == 2, tool == .select, !spaceDown { finishEditing(); write(at: point(event)); return }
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
        finishEditing()
        endGesture()
        stopFlight()
        aim(nil)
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
        case .rectangle, .ellipse, .diamond, .triangle:
            gesture = .shape(Shaping(start: at, startView: p, kind: tool.figure ?? .rectangle))
            isDrawing = true
        case .wire:
            let from = anchor(at: at)
            pull(BoardWire(from: .init(id: from?.id, point: at), to: .init(id: nil, point: at)), view: p)
        case .text:
            write(at: p)
        case .select:
            if let h = handle(at: p) { grip(h, at: at, view: p); return }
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
        case .grab(let g): grab(g, to: at, view: p, copies: modifiers.contains(.option), snap: !modifiers.contains(.control))
        case .lasso(let l):
            let last = l.points[l.points.count - 1]
            guard hypot(at.x - last.x, at.y - last.y) * camera.zoom >= 2 else { return }
            l.points.append(at)
            let path = CGMutablePath()
            path.addLines(between: l.points.map { CGPoint(x: $0.x * l.scale, y: $0.y * l.scale) })
            path.closeSubpath()
            BoardSurface.still { l.layer.path = path }
        case .shape(let s): shape(s, to: at, view: p, even: modifiers.contains(.shift))
        case .resize(let r): resize(r, to: at, even: modifiers.contains(.shift))
        case .wire(let w): wire(w, to: at, view: p)
        case .pan(let last):
            gesture = .pan(p)
            look(camera.panned(CGVector(dx: p.x - last.x, dy: p.y - last.y)))
        case nil: break
        }
    }

    func release(_ p: CGPoint, modifiers: NSEvent.ModifierFlags = []) {
        guard let g = gesture else { return }
        if case .wire(let w) = g, !w.moved, let side = w.port, let source = element(w.wire.from.id),
           hypot(p.x - w.startView.x, p.y - w.startView.y) <= 4 {
            endGesture()
            extend(source, side: side)
            return
        }
        if case .grab(let grab) = g, !grab.started, let hit = grab.hit {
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
        case .shape(let s): place(s)
        case .resize(let r): settle(r)
        case .wire(let w): plug(w)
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
            if let guides = g.guides { surface.remove(guides.layer) }
            if let sheet = g.sheet {
                lifted = []
                surface.invalidate(g.moving.map(\.bounds) + g.wires.compactMap { $0.before?.bounds })
                surface.whenShown { [surface] in surface.remove(sheet) }
                dismiss(g.wires)
                refreshSelection()
            }
        case .lasso(let l): surface.remove(l.layer)
        case .shape(let s): dismiss([s.piece].compactMap { $0 })
        case .resize(let r): putBack([r.piece] + r.wires)
        case .wire(let w): aim(nil); putBack([w.piece])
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
        // Retângulo ou elipse sem giro que a mão endireitou vira forma: aceita texto e fio.
        let figure: BoardFigure? = switch w.shape {
        case .rectangle(let b)? where b.angle == 0: BoardFigure(kind: .rectangle, rect: b.rect)
        case .ellipse(let b)? where b.angle == 0: BoardFigure(kind: .ellipse, rect: b.rect)
        default: nil
        }
        let shape = figure.map { BoardGeometry($0, ink: w.ink, width: w.width) }
            ?? BoardGeometry(isMarker: w.isMarker, ink: w.ink, width: w.width, straight: straight, points: points)
        commit(Change(removed: [], added: [BoardStroke(id: takeID(), shape: shape)]))
        let holder = w.live.holder
        surface.whenShown { [surface] in surface.remove(holder) }
    }

    private func takeID() -> Int { defer { nextID += 1 }; return nextID }

    // MARK: Apagar

    static let eraserRadius: CGFloat = 9

    private func erase(_ e: Erasing, to at: CGPoint) {
        let r = Self.eraserRadius / camera.zoom
        var gone = strokes.filter { $0.touches(from: e.last, to: at, radius: r) }
        e.last = at
        guard !gone.isEmpty else { return }
        gone = withWires(gone)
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
                if case .ink = s.shape.content {} else {
                    let live = BoardLive(scale: scale, backing: self.surface.backing)
                    live.show(s)
                    self.surface.add(live.holder, at: .pen, scale: scale)
                    self.vanish(live.holder)
                    continue
                }
                let live = BoardLiveInk(ink: s.shape.ink, width: s.shape.width, isMarker: s.shape.isMarker, scale: scale)
                live.show(s.shape.points, straight: s.shape.straight)
                let holder = live.holder
                self.surface.add(holder, at: s.shape.isMarker ? .marker : .pen, scale: scale, offset: s.offset)
                self.vanish(holder)
            }
        }
    }

    private func vanish(_ holder: CALayer) {
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = holder.opacity
        a.toValue = 0
        a.duration = 0.2
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        holder.opacity = 0
        holder.add(a, forKey: "some")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.surface.remove(holder) }
    }

    // MARK: Selecionar

    private func stroke(at p: CGPoint) -> BoardStroke? {
        let r = 6 / camera.zoom
        // A caneta fica na frente do marca-texto.
        return strokes.last { !$0.shape.isMarker && $0.touches(from: p, to: p, radius: r) }
            ?? strokes.last { $0.shape.isMarker && $0.touches(from: p, to: p, radius: 0) }
            ?? anchor(at: p, slack: 0)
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
        onChange?()
    }

    /// Caixa em volta da seleção e um halo em cada traço (com muitos, só a caixa).
    private func refreshSelection() {
        BoardSurface.still {
            if let selectionLayer { surface.remove(selectionLayer) }
            selectionLayer = nil
            var list = selected, offset = CGVector.zero
            if case .grab(let g)? = gesture, g.started { list = g.moving; offset = g.offset }
            if case .resize(let r)? = gesture { list = [r.piece.now] }
            refreshHandles()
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
                for s in list where s.shape.text == nil {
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

    private func grab(_ g: Grabbing, to at: CGPoint, view p: CGPoint, copies: Bool, snap: Bool) {
        if !g.started {
            guard hypot(p.x - g.startView.x, p.y - g.startView.y) > 3 else { return }
            let list = selected
            guard !list.isEmpty else { return }
            g.copies = copies
            // Fio com uma ponta presa em quem fica não anda: estica.
            let ids = Set(list.map(\.id))
            let stretched = copies ? [] : strokes.filter { s in
                guard let w = s.shape.wire else { return false }
                let held = [w.from.id, w.to.id].compactMap { $0 }
                return held.contains(where: ids.contains) ? !held.allSatisfy(ids.contains) || (held.count < 2 && !ids.contains(s.id)) : ids.contains(s.id) && !held.isEmpty
            }
            let apart = Set(stretched.map(\.id))
            // Só fios presos dos dois lados: não há o que mover.
            if !copies, ids.isSubset(of: apart), stretched.allSatisfy({ $0.shape.wire.map { $0.from.id != nil && $0.to.id != nil } ?? false }) { return }
            g.started = true
            let along = copies ? [] : strokes.filter { s in !ids.contains(s.id) && !apart.contains(s.id) && s.shape.wire?.touches(ids) == true }
            g.moving = copies ? cloned(list, by: .zero) : list.filter { !apart.contains($0.id) } + along
            g.wires = stretched.map(follow)
            let moving = g.moving
            let sheet = BoardSurface.Sheet { moving }
            g.sheet = sheet
            let anchors = moving.filter { $0.shape.isAnchor }
            if !anchors.isEmpty {
                let visible = camera.visible(bounds.size)
                let targets = strokes.filter { (copies || !ids.contains($0.id)) && $0.shape.isAnchor && visible.intersects($0.bounds) }
                let frame = anchors.reduce(CGRect.null) { $0.union($1.frame) }
                let guides = BoardGuides(frame: frame, targets: targets.map(\.frame), zoom: zoom)
                surface.add(guides.layer, at: .above, scale: zoom)
                g.guides = guides
            }
            if !copies { lifted = Set(moving.map(\.id)).union(apart) }
            hideHandles()
            surface.add(sheet)
            surface.invalidate((moving + stretched).map(\.bounds))
            refreshSelection()
        }
        g.offset = CGVector(dx: at.x - g.start.x, dy: at.y - g.start.y)
        guard let sheet = g.sheet else { return }
        BoardSurface.still {
            if let guides = g.guides { g.offset = guides.snap(g.offset, enabled: snap) }
            surface.move(sheet, to: g.offset)
            if let selectionLayer { surface.move(selectionLayer, to: g.offset) }
            guard !g.wires.isEmpty else { return }
            let moved = Dictionary(uniqueKeysWithValues: g.moving.map { ($0.id, $0.moved(by: g.offset)) })
            stretch(g.wires, with: moved, by: g.offset)
        }
    }

    private func drop(_ g: Grabbing) {
        if let guides = g.guides { surface.remove(guides.layer) }
        guard let sheet = g.sheet else { return }
        lifted = []
        let moved = g.moving.map { $0.moved(by: g.offset) }
        if g.copies { selection = Set(moved.map(\.id)) }
        commit(Change(removed: g.copies ? [] : g.moving + g.wires.compactMap(\.before), added: moved + g.wires.map(\.now)))
        surface.whenShown { [surface] in surface.remove(sheet) }
        dismiss(g.wires)
    }

    func deleteSelection() {
        let list = withWires(selected)
        guard gesture == nil, !list.isEmpty else { return }
        commit(Change(removed: list, added: []))
        fade(list)
    }

    // MARK: Formas, fios e textos

    private func element(_ id: Int?) -> BoardStroke? { id.flatMap { i in strokes.last { $0.id == i } } }

    /// Fio sem a forma em que está preso não tem para onde ir: sai junto.
    private func withWires(_ list: [BoardStroke]) -> [BoardStroke] {
        let ids = Set(list.map(\.id))
        return list + strokes.filter { !ids.contains($0.id) && $0.shape.wire?.touches(ids) == true }
    }

    /// Cópias com ids novos; os fios entre elas ligam as cópias, os outros ficam com a ponta solta.
    private func cloned(_ list: [BoardStroke], by d: CGVector) -> [BoardStroke] {
        let ids = Dictionary(uniqueKeysWithValues: list.map { ($0.id, takeID()) })
        return list.map { s in
            guard var w = s.wire else { return s.moved(by: d, id: ids[s.id]) }
            w.from.id = w.from.id.flatMap { ids[$0] }
            w.to.id = w.to.id.flatMap { ids[$0] }
            let g = s.shape
            // As duas pontas andam o mesmo tanto: a curva é a mesma, só muda a quem ela pertence.
            let points = g.points.map { BoardPoint(x: $0.x + s.offset.dx, y: $0.y + s.offset.dy, w: $0.w) }
            return BoardStroke(id: ids[s.id]!, shape: BoardGeometry(isMarker: false, ink: g.ink, width: g.width, points: points, content: .wire(w)), offset: d)
        }
    }

    /// O fio refeito com estas formas no lugar das que estão na lousa. `d`: quanto andam as pontas soltas.
    private func rewired(_ s: BoardStroke, with moved: [Int: BoardStroke], by d: CGVector = .zero) -> BoardStroke {
        guard var w = s.wire else { return s }
        w.from.point.x += d.dx; w.from.point.y += d.dy
        w.to.point.x += d.dx; w.to.point.y += d.dy
        func end(_ e: BoardWire.End) -> BoardStroke? { e.id.flatMap { moved[$0] } ?? element(e.id) }
        return BoardStroke(id: s.id, shape: .wire(w, from: end(w.from), to: end(w.to), ink: s.shape.ink, width: s.shape.width))
    }

    /// Troca elementos por versões novas deles (mesmo id), com os fios indo atrás.
    private func change(_ new: [BoardStroke]) {
        let byID = Dictionary(uniqueKeysWithValues: new.map { ($0.id, $0) }), ids = Set(byID.keys)
        let wires = strokes.filter { $0.shape.wire?.touches(ids) == true || (ids.contains($0.id) && $0.shape.wire != nil) }
        let fresh = wires.map { rewired(byID[$0.id] ?? $0, with: byID) }
        let redone = Set(fresh.map(\.id))
        commit(Change(removed: strokes.filter { ids.contains($0.id) || redone.contains($0.id) }, added: new.filter { !redone.contains($0.id) } + fresh))
    }

    /// Cor escolhida na barra: vale para o que está na mão, para o texto aberto e para a seleção.
    func pick(ink new: BoardInk) {
        ink = new
        if let editor { editor.ink = new } else { restyle(ink: new, width: nil) }
    }
    func pick(width new: CGFloat) {
        lineWidth = new
        if let editor {
            if editor.figure == nil { editor.text?.size = BoardText.size(for: new) } else { editor.line = new }
            editor.restyle()
        } else { restyle(ink: nil, width: new) }
    }
    private func restyle(ink: BoardInk?, width: CGFloat?) {
        guard gesture == nil, tool == .select, !selection.isEmpty else { return }
        change(selected.map { BoardStroke(id: $0.id, shape: $0.shape.restyled(ink: ink, width: width), offset: $0.offset) })
    }

    // Camadas vivas

    private func follow(_ s: BoardStroke) -> Following { follow(s, before: s) }
    private func follow(_ s: BoardStroke, before: BoardStroke?) -> Following {
        let f = Following(before: before, now: s, live: BoardLive(scale: camera.zoom, backing: surface.backing))
        BoardSurface.still {
            f.live.show(s)
            surface.add(f.live.holder, at: .pen, scale: f.live.scale)
        }
        return f
    }
    private func show(_ f: Following, _ s: BoardStroke) {
        f.now = s
        BoardSurface.still { f.live.show(s) }
    }
    private func stretch(_ list: [Following], with moved: [Int: BoardStroke], by d: CGVector = .zero) {
        for f in list {
            guard let s = f.before else { continue }
            show(f, rewired(s, with: moved, by: selection.contains(s.id) ? d : .zero))
        }
    }
    /// Some junto com a chegada das telhas que já têm o elemento.
    private func dismiss(_ list: [Following]) {
        guard !list.isEmpty else { return }
        surface.whenShown { [surface] in list.forEach { surface.remove($0.live.holder) } }
    }
    private func putBack(_ list: [Following]) {
        lifted = []
        surface.invalidate(list.compactMap { $0.before?.bounds })
        dismiss(list)
        refreshSelection()
    }
    private func lift(_ list: [Following]) {
        lifted = Set(list.compactMap { $0.before?.id })
        surface.invalidate(list.compactMap { $0.before?.bounds })
    }

    // Desenhar uma forma

    private static func box(_ a: CGPoint, _ b: CGPoint, even: Bool) -> CGRect {
        var w = b.x - a.x, h = b.y - a.y
        if even { let m = max(abs(w), abs(h)); w = w < 0 ? -m : m; h = h < 0 ? -m : m }
        return CGRect(x: min(a.x, a.x + w), y: min(a.y, a.y + h), width: max(1, abs(w)), height: max(1, abs(h)))
    }

    private func shape(_ s: Shaping, to at: CGPoint, view p: CGPoint, even: Bool) {
        guard s.piece != nil || hypot(p.x - s.startView.x, p.y - s.startView.y) > 4 else { return }
        let g = BoardGeometry(BoardFigure(kind: s.kind, rect: Self.box(s.start, at, even: even)), ink: ink, width: lineWidth)
        if let f = s.piece { show(f, BoardStroke(id: f.now.id, shape: g)) } else { s.piece = follow(BoardStroke(id: takeID(), shape: g), before: nil) }
    }

    private func place(_ s: Shaping) {
        let made: BoardStroke
        if let f = s.piece { made = f.now } else {
            // Um clique só: tamanho padrão, com o meio no mouse.
            var size = Self.defaultFigure
            if s.kind == .ellipse || s.kind == .triangle { size.width = 120; size.height = 120 }
            let r = CGRect(x: s.start.x - size.width / 2, y: s.start.y - size.height / 2, width: size.width, height: size.height)
            made = BoardStroke(id: takeID(), shape: BoardGeometry(BoardFigure(kind: s.kind, rect: r), ink: ink, width: lineWidth))
        }
        commit(Change(removed: [], added: [made]))
        dismiss([s.piece].compactMap { $0 })
        // Pronta para mover, escrever dentro ou puxar um fio.
        tool = .select
        select([made.id])
    }

    // Alças

    private func handle(at p: CGPoint) -> Handle? {
        guard tool == .select, selection.count == 1, let s = selected.first else { return nil }
        return handles(for: s).map { ($0.0, hypot($0.1.x - p.x, $0.1.y - p.y)) }.filter { $0.1 <= 10 }.min { $0.1 < $1.1 }?.0
    }

    private func grip(_ h: Handle, at: CGPoint, view p: CGPoint) {
        guard let s = selected.first else { return }
        switch h {
        case .corner(let i):
            let r = s.frame
            let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            let g = Resizing(anchor: c[(i + 2) % 4], corner: c[i], start: at, piece: follow(s))
            g.wires = strokes.filter { $0.shape.wire?.touches([s.id]) == true }.map(follow)
            gesture = .resize(g)
            lift([g.piece] + g.wires)
            hideHandles()
        case .port(let side):
            pull(BoardWire(from: .init(id: s.id, point: at), to: .init(id: nil, point: at)), view: p)
            if case .wire(let w)? = gesture { w.port = side }
        case .wireEnd(let start):
            guard let w = s.wire else { return }
            let g = Wiring(wire: w, holdsStart: start, startView: p, piece: follow(s))
            gesture = .wire(g)
            isDrawing = true
            lift([g.piece])
            hideHandles()
        }
    }

    private func resize(_ r: Resizing, to at: CGPoint, even: Bool) {
        guard let old = r.piece.before else { return }
        r.changed = true
        let to = CGPoint(x: r.corner.x + at.x - r.start.x, y: r.corner.y + at.y - r.start.y)
        let new: BoardGeometry
        if var f = old.figure {
            let ratio = f.rect.width / f.rect.height
            var box = Self.box(r.anchor, to, even: false)
            if even {
                let w = max(box.width, box.height * ratio), h = w / ratio
                box = CGRect(x: to.x < r.anchor.x ? r.anchor.x - w : r.anchor.x, y: to.y < r.anchor.y ? r.anchor.y - h : r.anchor.y, width: w, height: h)
            }
            f.rect = box
            new = BoardGeometry(f.fitting(line: old.shape.width, anchor: CGPoint(x: to.x < r.anchor.x ? 1 : 0, y: to.y < r.anchor.y ? 1 : 0)), ink: old.shape.ink, width: old.shape.width)
        } else if var t = old.text {
            // O texto cresce por inteiro, preso no canto oposto.
            let dx = r.corner.x - r.anchor.x, dy = r.corner.y - r.anchor.y
            let k = ((to.x - r.anchor.x) * dx + (to.y - r.anchor.y) * dy) / max(1, dx * dx + dy * dy)
            t.size = min(600, max(6, t.size * k))
            let size = BoardLabel(t.string, size: t.size, ink: .white).size
            t.origin = CGPoint(x: dx < 0 ? r.anchor.x - size.width : r.anchor.x, y: dy < 0 ? r.anchor.y - size.height : r.anchor.y)
            new = BoardGeometry(t, ink: old.shape.ink)
        } else { return }
        show(r.piece, BoardStroke(id: old.id, shape: new))
        stretch(r.wires, with: [old.id: r.piece.now])
        refreshSelection()
    }

    private func settle(_ r: Resizing) {
        let all = [r.piece] + r.wires
        guard r.changed else { return putBack(all) }
        lifted = []
        commit(Change(removed: all.compactMap(\.before), added: all.map(\.now)))
        dismiss(all)
    }

    // Fio

    private func pull(_ w: BoardWire, view p: CGPoint) {
        let s = BoardStroke(id: takeID(), shape: .wire(w, from: element(w.from.id), to: nil, ink: ink, width: lineWidth))
        gesture = .wire(Wiring(wire: w, holdsStart: false, startView: p, piece: follow(s, before: nil)))
        isDrawing = true
        hideHandles()
    }

    private func wire(_ w: Wiring, to at: CGPoint, view p: CGPoint) {
        guard w.moved || hypot(p.x - w.startView.x, p.y - w.startView.y) > 4 else { return }
        w.moved = true
        let other = w.holdsStart ? w.wire.to : w.wire.from
        let target = anchor(at: at, except: other.id), end = BoardWire.End(id: target?.id, point: at)
        if w.holdsStart { w.wire.from = end } else { w.wire.to = end }
        aim(target)
        let g = w.piece.now.shape
        show(w.piece, BoardStroke(id: w.piece.now.id, shape: .wire(w.wire, from: element(w.wire.from.id), to: element(w.wire.to.id), ink: g.ink, width: g.width)))
    }

    private func plug(_ w: Wiring) {
        aim(nil)
        let made = w.piece.now
        var twin = false
        if let a = w.wire.from.id, let b = w.wire.to.id { twin = strokes.contains { $0.id != made.id && $0.shape.wire?.joins(a, b) == true } }
        // Sem arrastar, curto demais para ser um fio, ou repetido em cima de outro: fica como estava.
        guard w.moved, !twin, BoardPath.length(made.shape.points.map(\.point)) * camera.zoom > 8 else { return putBack([w.piece]) }
        lifted = []
        commit(Change(removed: [w.piece.before].compactMap { $0 }, added: [made]))
        dismiss([w.piece])
        refreshSelection()
    }

    /// Realce de onde o fio vai encaixar.
    private func aim(_ s: BoardStroke?) {
        guard s?.id != aimed?.id else { return }
        BoardSurface.still {
            if let aimed { surface.remove(aimed.layer) }
            aimed = nil
            guard let s else { return }
            let l = CAShapeLayer(), k = camera.zoom
            var t = CGAffineTransform(scaleX: k, y: k).translatedBy(x: s.offset.dx, y: s.offset.dy)
            if s.shape.figure != nil { l.path = BoardPath.axis(s.shape.points).copy(using: &t) } else {
                let r = s.shape.frame.applying(t).insetBy(dx: -8 * k, dy: -4 * k), c = min(Radius.control, r.height / 2, r.width / 2)
                l.path = CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil)
            }
            l.fillColor = nil
            l.strokeColor = Theme.folderTint.withAlphaComponent(0.35).cgColor
            l.lineWidth = (s.shape.figure == nil ? 0 : s.shape.width * k) + 8
            l.lineJoin = .round
            surface.add(l, at: .below, scale: k)
            aimed = (s.id, l)
        }
    }

    private func hideHandles() {
        guard let handleLayer else { return }
        BoardSurface.still { surface.remove(handleLayer) }
        self.handleLayer = nil
    }

    private func refreshHandles() {
        hideHandles()
        guard gesture == nil, editor == nil, tool == .select, selection.count == 1, let s = selected.first else { return }
        let holder = CALayer(), k = camera.zoom
        for (h, p) in handles(for: s) {
            // Quadradinho muda o tamanho, bolinha puxa fio.
            var side: CGFloat = 9, round = false
            if case .corner = h {} else { side = 10; round = true }
            if case .port = h, s.shape.figure != nil { side = 14 }
            let l = CAShapeLayer(), b = camera.board(p)
            let r = CGRect(x: b.x * k - side / 2, y: b.y * k - side / 2, width: side, height: side), c = round ? side / 2 : 2
            l.path = CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil)
            l.fillColor = (round ? Theme.folderTint : Theme.canvas).cgColor
            l.strokeColor = (round ? Theme.canvas : Theme.folderTint).cgColor
            l.lineWidth = 1.5
            holder.addSublayer(l)
            if case .port = h, s.shape.figure != nil {
                let plus = CGMutablePath()
                plus.move(to: CGPoint(x: r.midX - 2.5, y: r.midY))
                plus.addLine(to: CGPoint(x: r.midX + 2.5, y: r.midY))
                plus.move(to: CGPoint(x: r.midX, y: r.midY - 2.5))
                plus.addLine(to: CGPoint(x: r.midX, y: r.midY + 2.5))
                let mark = CAShapeLayer()
                mark.path = plus
                mark.strokeColor = Theme.canvas.cgColor
                mark.lineWidth = 1.25
                holder.addSublayer(mark)
            }
        }
        surface.add(holder, at: .above, scale: k)
        handleLayer = holder
    }

    // Escrever

    /// Abre o texto da forma embaixo do ponto (da vista), ou um texto novo ali.
    func write(at p: CGPoint) {
        let at = camera.board(p)
        if let hit = anchor(at: at, slack: 0) { edit(hit); return }
        let size = BoardText.size(for: lineWidth)
        open(BoardEditor(id: nil, figure: nil, text: BoardText(origin: CGPoint(x: at.x, y: at.y - size * BoardLabel.leading / 2), size: size, string: ""), line: lineWidth, ink: ink))
    }

    private func edit(_ s: BoardStroke) {
        finishEditing()
        var bare: BoardStroke?
        if var f = s.figure { f.label = ""; bare = BoardStroke(id: s.id, shape: BoardGeometry(f, ink: s.shape.ink, width: s.shape.width)) }
        select([])
        masked = (s.id, bare)
        surface.invalidate([s.bounds])
        open(BoardEditor(id: s.id, figure: s.figure, text: s.text, line: s.shape.width, ink: s.shape.ink))
    }

    private func open(_ e: BoardEditor) {
        editor = e
        addSubview(e)
        e.follow(camera)
        e.onDone = { [weak self, weak e] in if let self, let e, self.editor === e { self.finishEditing() } }
        window?.makeFirstResponder(e)
        e.setSelectedRange(NSRange(location: (e.string as NSString).length, length: 0))
        onChange?()
    }

    /// Guarda o que foi escrito. Texto vazio some; forma com texto vazio fica sem ele.
    func finishEditing() {
        guard let e = editor else { return }
        editor = nil
        let focused = e.window?.firstResponder === e
        let string = e.string.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines)
        let blank = string.trimmingCharacters(in: .whitespaces).isEmpty
        let old = element(e.id)
        masked = nil
        if let old { surface.invalidate([old.bounds]) }
        var kept: Int?
        if var f = old?.figure, let old {
            f.label = blank ? "" : string
            kept = old.id
            if f.label != old.figure?.label || e.ink != old.shape.ink || e.line != old.shape.width {
                change([BoardStroke(id: old.id, shape: BoardGeometry(f.fitting(line: e.line), ink: e.ink, width: e.line))])
            }
        } else if var t = e.text {
            t.string = string
            if let old {
                if blank { commit(Change(removed: withWires([old]), added: [])) } else {
                    kept = old.id
                    if t != old.text || e.ink != old.shape.ink { change([BoardStroke(id: old.id, shape: BoardGeometry(t, ink: e.ink))]) }
                }
            } else if !blank {
                let made = BoardStroke(id: takeID(), shape: BoardGeometry(t, ink: e.ink))
                commit(Change(removed: [], added: [made]))
                kept = made.id
            }
        }
        // O campo só sai quando as telhas já mostram o texto.
        surface.whenShown { e.removeFromSuperview() }
        if focused { window?.makeFirstResponder(self) }
        if tool == .text { tool = .select }
        if tool == .select, let kept { select([kept]); refreshSelection() }
        onChange?()
    }


    // MARK: Diagramas

    private var usableCenter: CGPoint {
        camera.board(CGPoint(x: (bounds.width + insets.left - insets.right) / 2,
                             y: (bounds.height + insets.top - insets.bottom) / 2))
    }

    private func connection(_ a: BoardStroke, _ b: BoardStroke) -> BoardStroke {
        let wire = BoardWire(from: .init(id: a.id, point: .zero), to: .init(id: b.id, point: .zero))
        return BoardStroke(id: takeID(), shape: .wire(wire, from: a, to: b, ink: b.shape.ink, width: 2))
    }

    func insertDiagram(_ diagram: BoardDiagram) {
        guard gesture == nil else { return }
        finishEditing()
        let nodes = diagram.nodes
        let figures = nodes.map(\.figure)
        let box = figures.reduce(CGRect.null) { $0.union($1.rect) }
        let center = usableCenter
        var dx = center.x - box.midX
        let dy = center.y - box.midY
        let target = box.offsetBy(dx: dx, dy: dy).insetBy(dx: -48, dy: -48)
        if strokes.contains(where: { $0.bounds.intersects(target) }) {
            dx = contentBounds.maxX + 96 - box.minX
        }
        var added = zip(figures, nodes).map { figure, node in
            var f = figure
            f.rect = f.rect.offsetBy(dx: dx, dy: dy)
            return BoardStroke(id: takeID(), shape: BoardGeometry(f, ink: node.ink, width: 3))
        }
        for (i, node) in nodes.enumerated() {
            if let parent = node.parent { added.append(connection(added[parent], added[i])) }
        }
        tool = .select
        select([])
        commit(Change(removed: [], added: added))
        focus(added)
    }

    private func focus(_ items: [BoardStroke]) {
        guard !items.isEmpty else { return }
        wheelGoal = nil
        let area = items.reduce(CGRect.null) { $0.union($1.bounds) }
        fly(to: .fitting(area, in: bounds.size, insets: insets), seconds: 0.24)
    }

    func focusSelection() {
        guard gesture == nil else { return }
        focus(selected)
    }

    /// Clicar na porta prolonga o diagrama. Arrastar continua puxando um fio livre.
    private func extend(_ source: BoardStroke, side: Int) {
        guard var f = source.figure else { return }
        f.label = ""
        let direction = source.shape.ports[side].out
        let dx = direction.dx * (f.rect.width + 88), dy = direction.dy * (f.rect.height + 88)
        f.rect = f.rect.offsetBy(dx: dx, dy: dy)
        // Salta para além da peça ocupada mesmo quando ela é muito maior que a nova.
        while let obstacle = strokes.first(where: { $0.shape.isAnchor && $0.bounds.intersects(f.rect.insetBy(dx: -12, dy: -12)) }) {
            if dx > 0 { f.rect.origin.x = obstacle.bounds.maxX + 88 }
            if dx < 0 { f.rect.origin.x = obstacle.bounds.minX - f.rect.width - 88 }
            if dy > 0 { f.rect.origin.y = obstacle.bounds.maxY + 88 }
            if dy < 0 { f.rect.origin.y = obstacle.bounds.minY - f.rect.height - 88 }
        }
        let next = BoardStroke(id: takeID(), shape: BoardGeometry(f, ink: source.shape.ink, width: source.shape.width))
        commit(Change(removed: [], added: [next, connection(source, next)]))
        select([next.id])
        let visible = CGRect(x: insets.left, y: insets.top, width: max(1, bounds.width - insets.left - insets.right),
                             height: max(1, bounds.height - insets.top - insets.bottom))
        if !visible.contains(camera.view(next.bounds.origin)) ||
            !visible.contains(camera.view(CGPoint(x: next.bounds.maxX, y: next.bounds.maxY))) {
            focus([source, next])
        }
    }

    var selectedKind: BoardFigure.Kind? {
        selection.count == 1 ? selected.first?.shape.figure?.kind : nil
    }

    func convertFigure(to kind: BoardFigure.Kind) {
        guard gesture == nil, selection.count == 1, let s = selected.first, var f = s.figure, f.kind != kind else { return }
        f.kind = kind
        let fitted = f.fitting(line: s.shape.width, anchor: CGPoint(x: 0.5, y: 0.5))
        change([BoardStroke(id: s.id, shape: BoardGeometry(fitted, ink: s.shape.ink, width: s.shape.width))])
    }

    var arrangementCount: Int { selected.filter { $0.shape.wire == nil }.count }

    func arrange(_ mode: BoardArrangement) {
        guard gesture == nil else { return }
        let items = selected.filter { $0.shape.wire == nil }
        let moved = mode.arrange(items)
        let offsets = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.offset) })
        if moved.contains(where: { offsets[$0.id] != $0.offset }) { change(moved) }
    }

    func duplicateSelection() {
        guard gesture == nil, !selection.isEmpty else { return }
        let list = selected
        let area = list.reduce(CGRect.null) { $0.union($1.bounds) }
        let internalWires = strokes.filter { s in
            guard !selection.contains(s.id), let w = s.wire, let a = w.from.id, let b = w.to.id else { return false }
            return selection.contains(a) && selection.contains(b)
        }
        let copies = cloned(list + internalWires, by: CGVector(dx: area.width + 32, dy: 0))
        commit(Change(removed: [], added: copies))
        select(Set(copies.map(\.id)))
        if !camera.visible(bounds.size).contains(area.offsetBy(dx: area.width + 32, dy: 0)) { focus(list + copies) }
    }

    private func nudge(_ d: CGVector) {
        let moved = selected.compactMap { s -> BoardStroke? in
            if let w = s.wire, w.from.id != nil && w.to.id != nil { return nil }
            return s.moved(by: d)
        }
        if !moved.isEmpty { change(moved) }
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
        if !adding.isEmpty {
            let last = strokes.last?.id ?? 0, sorted = adding.count == 1 && adding[0].id > last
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
        finishEditing()
        guard gesture == nil, let c = undoStack.popLast() else { return }
        replace(removing: c.added, adding: c.removed)
        redoStack.append(c)
        scheduleSave()
        onChange?()
    }
    @objc func redo(_ sender: Any?) {
        finishEditing()
        guard gesture == nil, let c = redoStack.popLast() else { return }
        replace(removing: c.removed, adding: c.added)
        undoStack.append(c)
        scheduleSave()
        onChange?()
    }

    /// Apaga tudo; dá para desfazer.
    func clear() {
        finishEditing()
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
        guard gesture == nil else { return }
        if board.availableType(from: [Self.pasteboardType]) == nil {
            guard let string = board.string(forType: .string), !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let text = BoardText(origin: usableCenter, size: BoardText.size(for: lineWidth), string: string)
            let item = BoardStroke(id: takeID(), shape: BoardGeometry(text, ink: ink))
            let centered = item.moved(by: CGVector(dx: -item.frame.width / 2, dy: -item.frame.height / 2))
            tool = .select
            commit(Change(removed: [], added: [centered]))
            select([item.id])
            return
        }
        guard let data = board.data(forType: Self.pasteboardType),
              let file = try? BoardFile.decode(data), !file.strokes.isEmpty else { return }
        pasteCount += 1
        // Ao lado do original; se ele está fora da vista, no meio da tela.
        let from = file.strokes.reduce(CGRect.null) { $0.union($1.bounds) }
        let step = CGFloat(pasteCount) * 20 / camera.zoom
        var d = CGVector(dx: step, dy: step)
        let view = camera.visible(bounds.size)
        if !view.contains(CGPoint(x: from.midX + d.dx, y: from.midY + d.dy)) { d = CGVector(dx: view.midX - from.midX, dy: view.midY - from.midY) }
        let added = cloned(file.strokes, by: d)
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
        case #selector(paste(_:)): return free && NSPasteboard.general.availableType(from: [Self.pasteboardType, .string]) != nil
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
        finishEditing()
        endGesture()
        pendingSave?.cancel()
        pendingSave = nil
        guard let store else { return }
        if needsSave { needsSave = !store.saveNow(BoardFile(camera: camera, strokes: strokes)) } else { store.wait() }
    }

    // MARK: Teclado

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        if !mods.isEmpty || !press(key: event.charactersIgnoringModifiers?.lowercased() ?? "", code: event.keyCode, isRepeat: event.isARepeat, shift: event.modifierFlags.contains(.shift)) {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49, spaceDown else { return super.keyUp(with: event) }
        spaceDown = false
        refreshCursor()
    }

    /// `false`: a tecla não é da lousa.
    func press(key: String, code: UInt16, isRepeat: Bool = false, shift: Bool = false) -> Bool {
        if (123...126).contains(code), !selection.isEmpty {
            guard gesture == nil else { return true }
            let step: CGFloat = shift ? 10 : 1
            nudge(CGVector(dx: code == 123 ? -step : code == 124 ? step : 0,
                           dy: code == 126 ? -step : code == 125 ? step : 0))
            return true
        }
        if code == 53 {
            if gesture != nil { cancelGesture(); return true }
            if !selection.isEmpty { select([]); return true }
            return false
        }
        if code == 36 || code == 76 {
            guard gesture == nil, !isRepeat, selection.count == 1, let one = selected.first, one.shape.isAnchor else { return false }
            edit(one)
            return true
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
        let tools: [String: BoardTool] = ["p": .pen, "1": .pen, "m": .marker, "2": .marker, "e": .eraser, "3": .eraser, "v": .select, "4": .select,
                                          "r": .rectangle, "o": .ellipse, "l": .diamond, "g": .triangle, "f": .wire, "t": .text]
        // Com a mão desenhando, a tecla não troca nada, mas também não vaza para outra tela.
        if let t = tools[key] { if gesture == nil, !isRepeat { tool = t }; return true }
        switch key {
        case "[", "]":
            guard gesture == nil else { return true }
            if key == "[" { if let w = Self.widths.last(where: { $0 < lineWidth }) { pick(width: w) } }
            else if let w = Self.widths.first(where: { $0 > lineWidth }) { pick(width: w) }
        case "0": showAll()
        case "d": if !isRepeat { duplicateSelection() }
        case "z": if !isRepeat { focusSelection() }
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
        if over {
            cursor.set()
            if tool == .wire, gesture == nil { aim(anchor(at: camera.board(point(event)))) }
        } else if wasUnderMouse { NSCursor.arrow.set() }   // passou para um botão por cima
        wasUnderMouse = over
    }
    override func mouseExited(with event: NSEvent) {
        if wasUnderMouse, gesture == nil { NSCursor.arrow.set() }
        wasUnderMouse = false
        if gesture == nil { aim(nil) }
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
        case .rectangle, .ellipse, .diamond, .triangle, .wire: return .crosshair
        case .text: return .iBeam
        case .select:
            guard gesture == nil, let window else { return .crosshair }
            let at = convert(window.mouseLocationOutsideOfEventStream, from: nil), p = camera.board(at)
            if let h = handle(at: at) { return Self.cursor(h) }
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
