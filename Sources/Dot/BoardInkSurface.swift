import AppKit

/// A tinta já pronta, em telhas pintadas fora da thread principal. Mover a câmera só desloca camadas; um traço novo só
/// repinta as telhas por onde passa; ao mudar o zoom, as telhas esticam na hora e as nítidas entram quando ficam prontas.
///
/// Tudo o que troca de lugar entre as telhas e as camadas soltas (traço vivo, seleção arrastada, traço apagado) troca na
/// mesma transação (`whenShown`), senão a tinta piscaria.
final class BoardSurface {
    fileprivate struct Key: Hashable { var x, y: Int }

    fileprivate final class Tile {
        var marker: CALayer?, pen: CALayer?
        /// Revisão da lousa que está pintada (-1: nada ainda) e a última que mexeu nesta área.
        var painted = -1, touched = 0
        var isStale: Bool { painted < touched }
    }

    /// Telhas de uma escala só.
    fileprivate final class Grid {
        static let side: CGFloat = 256
        let scale: CGFloat
        let marker = CALayer(), pen = CALayer()
        var tiles: [Key: Tile] = [:]

        init(scale: CGFloat) {
            self.scale = scale
            for l in [marker, pen] { l.anchorPoint = .zero }
        }
        func rect(_ k: Key) -> CGRect {
            let s = Self.side / scale
            return CGRect(x: CGFloat(k.x) * s, y: CGFloat(k.y) * s, width: s, height: s)
        }
        func keys(_ r: CGRect, margin: Int = 0) -> [Key] {
            let s = Self.side / scale
            let x0 = Int(floor(r.minX / s)) - margin, x1 = Int(ceil(r.maxX / s)) - 1 + margin
            let y0 = Int(floor(r.minY / s)) - margin, y1 = Int(ceil(r.maxY / s)) - 1 + margin
            guard x1 >= x0, y1 >= y0 else { return [] }
            return (y0...y1).flatMap { y in (x0...x1).map { Key(x: $0, y: y) } }
        }
        func remove() { marker.removeFromSuperlayer(); pen.removeFromSuperlayer() }
    }

    /// Um conjunto de traços que se move junto: a lousa, ou a seleção na mão.
    final class Sheet {
        fileprivate var current: Grid?
        fileprivate var next: Grid?
        let strokes: () -> [BoardStroke]
        var offset = CGVector.zero
        init(strokes: @escaping () -> [BoardStroke]) { self.strokes = strokes }
    }

    private struct Job {
        let grid: Grid, tile: Tile, key: Key, sheet: Int
    }

    /// Traço vivo e afins: camadas em pontos da tela na escala em que nasceram.
    private struct Loose { let layer: CALayer; let scale: CGFloat; var offset: CGVector }

    let root = CALayer()
    private let below = CALayer(), markers = CALayer(), liveMarkers = CALayer(), pens = CALayer(), livePens = CALayer(), above = CALayer()
    private var floats: [ObjectIdentifier: Loose] = [:]

    private(set) var camera = BoardCamera()
    private(set) var size = CGSize.zero
    var backing: CGFloat = 2 { didSet { if backing != oldValue { reset() } } }
    /// Só pinta com a lousa numa janela (os testes ligam à mão).
    var isActive = false { didSet { if isActive != oldValue { if isActive { pump() } else { reset() } } } }

    private(set) var sheets: [Sheet] = []
    private(set) var revision = 0
    private var waiting: [(revision: Int, run: () -> Void)] = []
    private var isPainting = false
    private var generation = 0
    private var settle: DispatchWorkItem?
    /// Quanto custou a última leva de telhas (para medir).
    private(set) var lastPaint: (tiles: Int, seconds: Double) = (0, 0) { didSet { paints += 1 } }
    private(set) var paints = 0

    enum Level { case below, marker, pen, above }

    init(strokes: @escaping () -> [BoardStroke]) {
        for l in [root, below, markers, liveMarkers, pens, livePens, above] { l.anchorPoint = .zero }
        for l in [below, markers, liveMarkers, pens, livePens, above] { root.addSublayer(l) }
        sheets = [Sheet(strokes: strokes)]
    }

    static func still(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    // MARK: Câmera

    func look(_ camera: BoardCamera, size: CGSize) {
        let zoomed = camera.zoom != self.camera.zoom
        self.camera = camera
        self.size = size
        Self.still { place() }
        if zoomed { sharpen() }
        pump()
    }

    /// Longe demais da escala pintada, começa outra já durante o gesto; perto, espera o zoom parar.
    private func sharpen() {
        for s in sheets {
            guard let now = s.current, s.next == nil else { continue }
            let k = camera.zoom / now.scale
            if k > 1.6 || k < 0.75 { s.next = Grid(scale: camera.zoom) }
        }
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.settle = nil
            self?.focus()
            self?.pump()
        }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.09, execute: work)
    }

    private func focus() {
        for s in sheets where (s.next ?? s.current)?.scale != camera.zoom {
            // Voltou à escala que já está na tela: ela serve.
            s.next = s.current?.scale == camera.zoom ? nil : Grid(scale: camera.zoom)
        }
    }

    /// Canto da lousa na tela, preso ao pixel: telhas nítidas e todas as camadas com o mesmo arredondamento.
    private func transform(scale: CGFloat, offset: CGVector) -> CGAffineTransform {
        let k = camera.zoom / scale
        let x = ((offset.dx - camera.origin.x) * camera.zoom * backing).rounded() / backing
        let y = ((offset.dy - camera.origin.y) * camera.zoom * backing).rounded() / backing
        return CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: x, ty: y)
    }

    private func place() {
        for s in sheets { if let g = s.current { place(g, s) } }
        for f in floats.values { f.layer.setAffineTransform(transform(scale: f.scale, offset: f.offset)) }
    }
    private func place(_ g: Grid, _ s: Sheet) {
        let t = transform(scale: g.scale, offset: s.offset)
        g.marker.setAffineTransform(t)
        g.pen.setAffineTransform(t)
    }

    // MARK: Camadas soltas

    /// `layer` desenha em pontos da lousa × `scale`.
    func add(_ layer: CALayer, at level: Level, scale: CGFloat, offset: CGVector = .zero) {
        layer.anchorPoint = .zero
        floats[ObjectIdentifier(layer)] = Loose(layer: layer, scale: scale, offset: offset)
        layer.setAffineTransform(transform(scale: scale, offset: offset))
        switch level {
        case .below: below.addSublayer(layer)
        case .marker: liveMarkers.addSublayer(layer)
        case .pen: livePens.addSublayer(layer)
        case .above: above.addSublayer(layer)
        }
    }
    func move(_ layer: CALayer, to offset: CGVector) {
        guard var f = floats[ObjectIdentifier(layer)] else { return }
        f.offset = offset
        floats[ObjectIdentifier(layer)] = f
        layer.setAffineTransform(transform(scale: f.scale, offset: offset))
    }
    func remove(_ layer: CALayer) {
        floats[ObjectIdentifier(layer)] = nil
        layer.removeFromSuperlayer()
    }
    var floatCount: Int { floats.count }

    // MARK: Conteúdo

    /// A tinta mudou nessas áreas da lousa.
    func invalidate(_ rects: [CGRect]) {
        revision += 1
        guard let base = sheets.first else { return }
        for g in [base.current, base.next].compactMap({ $0 }) {
            let slack = 1 / g.scale
            for (k, t) in g.tiles {
                let r = g.rect(k).insetBy(dx: -slack, dy: -slack)
                if rects.contains(where: { $0.intersects(r) }) { t.touched = revision }
            }
        }
        pump()
    }

    /// Roda junto com a troca que põe na tela a revisão atual.
    func whenShown(_ run: @escaping () -> Void) {
        // Fora da tela não há troca a esperar.
        guard isActive, size.width > 0, size.height > 0 else { Self.still(run); return }
        waiting.append((revision, run))
        pump()
    }

    func add(_ sheet: Sheet) { sheets.append(sheet); pump() }
    func remove(_ sheet: Sheet) {
        sheets.removeAll { $0 === sheet }
        sheet.current?.remove()
        sheet.current = nil; sheet.next = nil
    }
    func move(_ sheet: Sheet, to offset: CGVector) {
        sheet.offset = offset
        if let g = sheet.current { place(g, sheet) }
        pump()
    }
    func isReady(_ sheet: Sheet) -> Bool { sheet.current != nil }

    private func reset() {
        generation += 1
        isPainting = false
        settle?.cancel(); settle = nil
        Self.still {
            for s in sheets { s.current?.remove(); s.current = nil; s.next = nil }
            if !isActive {
                let all = waiting
                waiting = []
                all.forEach { $0.run() }
            }
        }
        pump()
    }

    // MARK: Pintura

    private func visible(_ s: Sheet) -> CGRect { camera.visible(size).offsetBy(dx: -s.offset.dx, dy: -s.offset.dy) }

    /// O que falta pintar: primeiro o que aparece, depois uma volta de telhas em redor para o próximo movimento.
    private func jobs() -> [Job] {
        var out: [Job] = []
        func take(_ g: Grid, _ i: Int, _ keys: [Key]) {
            for k in keys {
                let t = g.tiles[k] ?? Tile()
                if g.tiles[k] == nil { g.tiles[k] = t }
                if t.isStale { out.append(Job(grid: g, tile: t, key: k, sheet: i)) }
            }
        }
        for (i, s) in sheets.enumerated() {
            if s.current == nil, s.next == nil { s.next = Grid(scale: camera.zoom) }
            // Afastou muito: preencher a escala antiga custaria telhas demais, e a nova já vem.
            if let g = s.current, camera.zoom / g.scale > 0.6 { take(g, i, g.keys(visible(s))) }
            if let g = s.next, camera.zoom / g.scale > 0.4 { take(g, i, g.keys(visible(s))) }
            else if let g = s.next, g.scale != camera.zoom {
                let fresh = Grid(scale: camera.zoom)
                s.next = fresh
                take(fresh, i, fresh.keys(visible(s)))
            }
        }
        if out.isEmpty, settle == nil {
            for (i, s) in sheets.enumerated() { if let g = s.current, s.next == nil { take(g, i, g.keys(visible(s), margin: 1)) } }
        }
        return out
    }

    private func pump() {
        guard isActive, !isPainting, size.width > 0, size.height > 0 else { return }
        let jobs = jobs()
        guard !jobs.isEmpty else { finish([], [], revision); return }
        isPainting = true
        let work = paintWork(jobs), rev = revision, gen = generation
        DispatchQueue.global(qos: .userInteractive).async { [weak self] in
            let start = CACurrentMediaTime()
            let images = work()
            let spent = CACurrentMediaTime() - start
            DispatchQueue.main.async {
                guard let self, self.generation == gen else { return }
                self.lastPaint = (jobs.count, spent)
                self.isPainting = false
                self.finish(jobs, images, rev)
                self.pump()
            }
        }
    }

    /// Pinta tudo o que falta antes de voltar (testes e imagem parada).
    func paintNow() {
        guard size.width > 0, size.height > 0 else { return }
        generation += 1
        isPainting = false
        settle?.cancel(); settle = nil
        focus()
        while true {
            let list = jobs(), rev = revision
            guard !list.isEmpty else { finish([], [], rev); return }
            let start = CACurrentMediaTime(), images = paintWork(list)()
            lastPaint = (list.count, CACurrentMediaTime() - start)
            finish(list, images, rev)
        }
    }

    private typealias Images = (marker: CGImage?, pen: CGImage?)

    private func paintWork(_ jobs: [Job]) -> () -> [Images] {
        let lists = sheets.enumerated().map { i, s in jobs.contains { $0.sheet == i } ? s.strokes() : [] }
        let plan = jobs.map { (rect: $0.grid.rect($0.key), scale: $0.grid.scale, sheet: $0.sheet) }
        let backing = backing
        return {
            var out = [Images](repeating: (nil, nil), count: plan.count)
            out.withUnsafeMutableBufferPointer { buffer in
                let cells = UncheckedCells(base: buffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: plan.count) { i in
                    cells.base[i] = Self.paint(lists[plan[i].sheet], plan[i].rect, scale: plan[i].scale, backing: backing)
                }
            }
            return out
        }
    }
    /// Cada volta do laço escreve só na própria casa.
    private struct UncheckedCells: @unchecked Sendable { let base: UnsafeMutablePointer<Images> }

    private static func paint(_ strokes: [BoardStroke], _ rect: CGRect, scale: CGFloat, backing: CGFloat) -> Images {
        let near = rect.insetBy(dx: -1 / scale, dy: -1 / scale)
        var marker: [BoardStroke] = [], pen: [BoardStroke] = []
        for s in strokes where s.bounds.intersects(near) { if s.shape.isMarker { marker.append(s) } else { pen.append(s) } }
        func image(_ list: [BoardStroke]) -> CGImage? {
            guard !list.isEmpty else { return nil }
            let side = Int(Grid.side * backing), k = scale * backing
            guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
            ctx.translateBy(x: 0, y: CGFloat(side))
            ctx.scaleBy(x: k, y: -k)
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            for s in list { s.draw(in: ctx, scale: scale) }
            return ctx.makeImage()
        }
        return autoreleasepool { (image(marker), image(pen)) }
    }

    private func finish(_ jobs: [Job], _ images: [Images], _ rev: Int) {
        guard !(jobs.isEmpty && waiting.isEmpty && sheets.allSatisfy { $0.next == nil }) else { trim(); return }
        Self.still {
            for (job, image) in zip(jobs, images) {
                job.tile.painted = rev
                show(image.marker, &job.tile.marker, job, job.grid.marker)
                show(image.pen, &job.tile.pen, job, job.grid.pen)
            }
            for s in sheets {
                guard let g = s.next, g.keys(visible(s)).allSatisfy({ g.tiles[$0].map { !$0.isStale } ?? false }) else { continue }
                s.current?.remove()
                s.current = g
                s.next = nil
                markers.addSublayer(g.marker)
                pens.addSublayer(g.pen)
                place(g, s)
            }
            let ready = waiting.filter { isShown($0.revision) }
            if !ready.isEmpty {
                waiting.removeAll { w in ready.contains { $0.revision == w.revision } }
                ready.forEach { $0.run() }
            }
        }
        trim()
    }

    private func show(_ image: CGImage?, _ layer: inout CALayer?, _ job: Job, _ holder: CALayer) {
        guard let image else { layer?.removeFromSuperlayer(); layer = nil; return }
        if layer == nil {
            let l = CALayer()
            l.anchorPoint = .zero
            l.frame = CGRect(x: CGFloat(job.key.x) * Grid.side, y: CGFloat(job.key.y) * Grid.side, width: Grid.side, height: Grid.side)
            l.contentsScale = backing
            holder.addSublayer(l)
            layer = l
        }
        layer?.contents = image
    }

    private func isShown(_ rev: Int) -> Bool {
        sheets.allSatisfy { s in
            guard let g = s.current else { return false }
            return g.keys(visible(s)).allSatisfy { k in
                guard let t = g.tiles[k], t.painted >= 0 else { return true }
                return t.painted >= rev || t.touched < rev
            }
        }
    }

    /// Solta as telhas longe da vista.
    private func trim() {
        guard !isPainting else { return }
        for s in sheets {
            guard let g = s.current, camera.zoom / g.scale > 0.6 else { continue }
            let keep = visible(s).insetBy(dx: -2.5 * Grid.side / g.scale, dy: -2.5 * Grid.side / g.scale)
            for (k, t) in g.tiles where !keep.intersects(g.rect(k)) {
                t.marker?.removeFromSuperlayer(); t.pen?.removeFromSuperlayer()
                g.tiles[k] = nil
            }
        }
    }

    var tileCount: Int { sheets.reduce(0) { $0 + ($1.current?.tiles.count ?? 0) } }
}
