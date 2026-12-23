import AppKit

extension BoardInk {
    /// Tons claros e pouco saturados: na mesma luminosidade do texto do Dot sobre `Theme.canvas`.
    var color: NSColor {
        switch self {
        case .white: Palette.white
        case .orange: Palette.orange
        case .yellow: Palette.yellow
        case .green: Theme.ready
        case .blue: Palette.blue
        case .pink: Palette.pink
        }
    }
    private enum Palette {
        static let white = NSColor(srgbRed: 0.93, green: 0.93, blue: 0.91, alpha: 1)
        static let orange = NSColor(srgbRed: 0.95, green: 0.56, blue: 0.38, alpha: 1)
        static let yellow = NSColor(srgbRed: 0.95, green: 0.81, blue: 0.49, alpha: 1)
        static let blue = NSColor(srgbRed: 0.47, green: 0.74, blue: 0.98, alpha: 1)
        static let pink = NSColor(srgbRed: 0.96, green: 0.60, blue: 0.75, alpha: 1)
    }
}

/// Ponto do traço, em pontos da lousa. `w` multiplica a espessura.
struct BoardPoint: Equatable {
    var x: CGFloat, y: CGFloat, w: CGFloat = 1
    var point: CGPoint { CGPoint(x: x, y: y) }
}

/// A forma de um traço, ou de um elemento de `BoardContent`. Não muda depois de criada: mover um traço só troca o deslocamento de `BoardStroke`, e os
/// caminhos já calculados continuam valendo. As telhas são pintadas em outras threads, daí a trava.
final class BoardGeometry {
    static let markerAlpha: CGFloat = 0.32
    /// O marca-texto é mais largo que a caneta na mesma espessura escolhida.
    static let markerScale: CGFloat = 5

    let isMarker: Bool
    let ink: BoardInk
    /// Largura de verdade, já com a escala do marca-texto.
    let width: CGFloat
    /// Pontos ligados por retas (linha e retângulo endireitados), em vez de curva.
    let straight: Bool
    let points: [BoardPoint]
    let bounds: CGRect
    let content: BoardContent
    /// Texto solto ou o de dentro da forma, já medido, e onde começa.
    let label: BoardLabel?
    let labelOrigin: CGPoint

    private let lock = NSLock()
    private var paths: [Int: CGPath] = [:]
    private var deltas: [UInt8]?

    init(isMarker: Bool, ink: BoardInk, width: CGFloat, straight: Bool = false, points: [BoardPoint], content: BoardContent = .ink) {
        self.isMarker = isMarker
        self.ink = ink
        self.width = width
        self.straight = straight
        self.points = points
        self.content = content
        var plug: CGFloat = 0
        switch content {
        case .text(let t):
            let made = BoardLabel(t.string, size: t.size, ink: ink)
            label = made
            labelOrigin = t.origin
            bounds = CGRect(origin: t.origin, size: made.size).insetBy(dx: -t.size * 0.15, dy: -t.size * 0.15)
            return
        case .figure(let f) where !f.label.isEmpty:
            let room = f.inner(line: width)
            let made = BoardLabel(f.label, size: BoardFigure.labelSize(line: width), ink: ink, wrap: room.width, centered: true)
            label = made
            labelOrigin = CGPoint(x: room.midX - made.size.width / 2, y: room.midY - made.size.height / 2)
        case .wire:
            plug = BoardWire.plug(line: width)
            fallthrough
        default:
            label = nil
            labelOrigin = .zero
        }
        var a = CGPoint(x: CGFloat.infinity, y: .infinity), b = CGPoint(x: -CGFloat.infinity, y: -.infinity)
        for p in BoardPath.flatten(points, straight: straight, tolerance: max(0.25, width / 16)) {
            let r = max(plug, width * p.w / 2) + 0.5
            a.x = min(a.x, p.x - r); a.y = min(a.y, p.y - r)
            b.x = max(b.x, p.x + r); b.y = max(b.y, p.y + r)
        }
        bounds = points.isEmpty ? .null : CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// Contorno com o detalhe que a escala pede: curva sem quinas em qualquer zoom.
    func path(scale: CGFloat) -> CGPath {
        let level = max(-4, min(4, Int(ceil(log2(max(scale, 0.01))))))
        lock.lock(); defer { lock.unlock() }
        if let p = paths[level] { return p }
        let detail = pow(2, CGFloat(level))
        // De longe, o traço inteiro cabe em poucos pixels: os pontos que não aparecem só custariam.
        let near = level < 0 ? BoardPath.simplify(points, width: width, tolerance: 0.2 / detail) : points
        let flat = BoardPath.flatten(near, straight: straight, tolerance: 0.12 / detail)
        let path = BoardPath.outline(flat, width: width)
        if case .wire = content, let a = points.first, let b = points.last {
            for p in [a, b] { BoardPath.circle(path, p.point, BoardWire.plug(line: width)) }
        }
        if paths.count > 1 { paths.removeAll() }
        paths[level] = path
        return path
    }

    /// Diferenças entre pontos, prontas para o arquivo: gravar de novo não refaz a conta de cada traço.
    func encodedDeltas() -> [UInt8] {
        lock.lock(); defer { lock.unlock() }
        if let deltas { return deltas }
        let made = BoardFile.deltas(points)
        deltas = made
        return made
    }

    /// Menor distância entre o segmento e a tinta (0 = encosta).
    func distance(from a: CGPoint, to b: CGPoint) -> CGFloat {
        if text != nil {
            let r = frame
            if r.contains(a) || r.contains(b) { return 0 }
            let c = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            return (0..<4).map { BoardPath.distance(a, b, c[$0], c[($0 + 1) % 4]) }.min() ?? .infinity
        }
        guard let first = points.first else { return .infinity }
        func radius(_ p: BoardPoint) -> CGFloat { width * p.w / 2 }
        if points.count == 1 { return max(0, BoardPath.distance(first.point, a, b) - radius(first)) }
        var best = CGFloat.infinity
        for i in 1..<points.count {
            let p = points[i - 1], q = points[i]
            best = min(best, BoardPath.distance(a, b, p.point, q.point) - max(radius(p), radius(q)))
            if best <= 0 { return 0 }
        }
        return best
    }

    /// Pontos espalhados por igual no traço, para saber quanto dele o laço pegou.
    func samples() -> [CGPoint] {
        if text != nil {
            return (0..<15).map { CGPoint(x: frame.minX + frame.width * (CGFloat($0 % 5) + 0.5) / 5, y: frame.minY + frame.height * (CGFloat($0 / 5) + 0.5) / 3) }
        }
        return points.count < 2 ? points.map(\.point) : BoardPath.resample(points.map(\.point), count: 24)
    }
}

/// Um traço na lousa. `id` também é a ordem: o maior fica por cima.
struct BoardStroke {
    var id: Int
    let shape: BoardGeometry
    var offset: CGVector
    let bounds: CGRect

    init(id: Int, shape: BoardGeometry, offset: CGVector = .zero) {
        self.id = id
        self.shape = shape
        self.offset = offset
        bounds = shape.bounds.offsetBy(dx: offset.dx, dy: offset.dy)
    }

    func moved(by d: CGVector, id: Int? = nil) -> BoardStroke {
        BoardStroke(id: id ?? self.id, shape: shape, offset: CGVector(dx: offset.dx + d.dx, dy: offset.dy + d.dy))
    }

    /// O segmento passa a até `radius` da tinta?
    func touches(from a: CGPoint, to b: CGPoint, radius: CGFloat) -> Bool {
        let sweep = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        guard bounds.insetBy(dx: -radius, dy: -radius).intersects(sweep.insetBy(dx: -0.01, dy: -0.01)) else { return false }
        let p = CGPoint(x: a.x - offset.dx, y: a.y - offset.dy), q = CGPoint(x: b.x - offset.dx, y: b.y - offset.dy)
        return shape.distance(from: p, to: q) <= radius
    }

    /// Mais da metade do traço dentro do laço.
    func isInside(_ lasso: CGPath) -> Bool {
        guard lasso.boundingBox.intersects(bounds) else { return false }
        let all = shape.samples()
        let inside = all.filter { lasso.contains(CGPoint(x: $0.x + offset.dx, y: $0.y + offset.dy), using: .evenOdd) }.count
        return inside * 2 > all.count
    }

    func draw(in ctx: CGContext, scale: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: offset.dx, y: offset.dy)
        if let area = shape.area {
            ctx.addPath(area)
            ctx.setFillColor(shape.ink.color.withAlphaComponent(BoardGeometry.areaAlpha).cgColor)
            ctx.fillPath()
        }
        ctx.addPath(shape.path(scale: scale))
        // O contorno é um preenchimento só, então o marca-texto não soma onde o traço se cruza. `strokePath` somaria: o
        // CoreGraphics parte traços longos em pedaços.
        ctx.setFillColor(shape.ink.color.withAlphaComponent(shape.isMarker ? BoardGeometry.markerAlpha : 1).cgColor)
        ctx.fillPath(using: .winding)
        shape.label?.draw(in: ctx, at: shape.labelOrigin)
        ctx.restoreGState()
    }
}

/// A conta do traço: curva, contorno e distâncias.
enum BoardPath {
    /// Curva Catmull-Rom centrípeta pelos pontos (não faz laço em quina), em segmentos com erro até `tolerance`.
    /// `range`: só os trechos entre esses índices, com os vizinhos de fora ajudando na direção.
    static func flatten(_ p: [BoardPoint], range: ClosedRange<Int>? = nil, straight: Bool, tolerance: CGFloat,
                        scale: CGFloat = 1) -> [BoardPoint] {
        guard !p.isEmpty else { return [] }
        let r = range ?? 0...(p.count - 1)
        func scaled(_ q: BoardPoint) -> BoardPoint { BoardPoint(x: q.x * scale, y: q.y * scale, w: q.w) }
        var out = [scaled(p[r.lowerBound])]
        out.reserveCapacity(r.count * 2)
        for i in r where i > r.lowerBound {
            let b = scaled(p[i - 1]), c = scaled(p[i])
            if !straight {
                let a = i >= 2 ? scaled(p[i - 2]) : b, d = i + 1 < p.count ? scaled(p[i + 1]) : c
                let (c1, c2) = handles(a, b, c, d)
                let ux = b.x - 2 * c1.x + c2.x, uy = b.y - 2 * c1.y + c2.y
                let vx = c1.x - 2 * c2.x + c.x, vy = c1.y - 2 * c2.y + c.y
                let bend = max(hypot(ux, uy), hypot(vx, vy))
                let n = min(64, Int(ceil(sqrt(0.75 * bend / tolerance))))
                if n > 1 {
                    for k in 1..<n {
                        let t = CGFloat(k) / CGFloat(n), s = 1 - t
                        let k0 = s * s * s, k1 = 3 * s * s * t, k2 = 3 * s * t * t, k3 = t * t * t
                        out.append(BoardPoint(x: k0 * b.x + k1 * c1.x + k2 * c2.x + k3 * c.x,
                                              y: k0 * b.y + k1 * c1.y + k2 * c2.y + k3 * c.y,
                                              w: b.w + (c.w - b.w) * t * t * (3 - 2 * t)))
                    }
                }
            }
            out.append(c)
        }
        return out
    }

    private static func handles(_ a: BoardPoint, _ b: BoardPoint, _ c: BoardPoint, _ d: BoardPoint) -> (CGPoint, CGPoint) {
        let d1 = sqrt(hypot(b.x - a.x, b.y - a.y)), d2 = sqrt(hypot(c.x - b.x, c.y - b.y)), d3 = sqrt(hypot(d.x - c.x, d.y - c.y))
        var c1 = CGPoint(x: b.x + (c.x - b.x) / 3, y: b.y + (c.y - b.y) / 3)
        var c2 = CGPoint(x: c.x - (c.x - b.x) / 3, y: c.y - (c.y - b.y) / 3)
        if d1 > 1e-4, d2 > 1e-4 {
            let k = 2 * d1 * d1 + 3 * d1 * d2 + d2 * d2, m = 3 * d1 * (d1 + d2)
            c1 = CGPoint(x: (d1 * d1 * c.x - d2 * d2 * a.x + k * b.x) / m, y: (d1 * d1 * c.y - d2 * d2 * a.y + k * b.y) / m)
        }
        if d3 > 1e-4, d2 > 1e-4 {
            let k = 2 * d3 * d3 + 3 * d3 * d2 + d2 * d2, m = 3 * d3 * (d3 + d2)
            c2 = CGPoint(x: (d3 * d3 * b.x - d2 * d2 * d.x + k * c.x) / m, y: (d3 * d3 * b.y - d2 * d2 * d.y + k * c.y) / m)
        }
        return (c1, c2)
    }

    static func axis(_ q: [BoardPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let f = q.first else { return path }
        path.move(to: f.point)
        if q.count == 1 { path.addLine(to: f.point) } else { path.addLines(between: q.map(\.point)) }
        return path
    }

    /// Fita de largura variável com pontas redondas. Todas as partes giram para o mesmo lado, então a união sai
    /// inteira no preenchimento por `winding`, sem buraco nas curvas fechadas.
    static func outline(_ points: [BoardPoint], width: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        var q: [BoardPoint] = []
        q.reserveCapacity(points.count)
        for p in points where q.isEmpty || hypot(p.x - q[q.count - 1].x, p.y - q[q.count - 1].y) > 1e-3 { q.append(p) }
        guard let first = q.first, let last = q.last else { return path }
        let half = width / 2
        circle(path, first.point, first.w * half)
        guard q.count > 1 else { return path }
        circle(path, last.point, last.w * half)

        var left: [CGPoint] = [], right: [CGPoint] = []
        func side(_ p: BoardPoint, _ n: CGVector) {
            let r = p.w * half
            left.append(CGPoint(x: p.x + n.dx * r, y: p.y + n.dy * r))
            right.append(CGPoint(x: p.x - n.dx * r, y: p.y - n.dy * r))
        }
        func close() {
            path.addLines(between: left + right.reversed())
            path.closeSubpath()
            left.removeAll(keepingCapacity: true); right.removeAll(keepingCapacity: true)
        }
        var length: CGFloat = 0, normal = CGVector.zero
        for i in 1..<q.count {
            let a = q[i - 1], b = q[i]
            let len = hypot(b.x - a.x, b.y - a.y)
            let n = CGVector(dx: -(b.y - a.y) / len, dy: (b.x - a.x) / len)
            if i == 1 { side(a, n) } else {
                let dot = n.dx * normal.dx + n.dy * normal.dy
                let bend = sqrt(max(0, (1 - dot) / (1 + max(dot, -0.999))))   // tangente da metade do ângulo
                if dot > 0.9, a.w * half * bend < 0.5 * min(len, length) {
                    let mx = n.dx + normal.dx, my = n.dy + normal.dy, m = hypot(mx, my)
                    side(a, CGVector(dx: mx / m, dy: my / m))
                } else {
                    side(a, normal); close()
                    circle(path, a.point, a.w * half)
                    side(a, n)
                }
            }
            normal = n; length = len
        }
        side(last, normal)
        close()
        return path
    }

    static func circle(_ path: CGMutablePath, _ c: CGPoint, _ r: CGFloat) {
        let k = r * 0.5523
        path.move(to: CGPoint(x: c.x + r, y: c.y))
        path.addCurve(to: CGPoint(x: c.x, y: c.y - r), control1: CGPoint(x: c.x + r, y: c.y - k), control2: CGPoint(x: c.x + k, y: c.y - r))
        path.addCurve(to: CGPoint(x: c.x - r, y: c.y), control1: CGPoint(x: c.x - k, y: c.y - r), control2: CGPoint(x: c.x - r, y: c.y - k))
        path.addCurve(to: CGPoint(x: c.x, y: c.y + r), control1: CGPoint(x: c.x - r, y: c.y + k), control2: CGPoint(x: c.x - k, y: c.y + r))
        path.addCurve(to: CGPoint(x: c.x + r, y: c.y), control1: CGPoint(x: c.x + k, y: c.y + r), control2: CGPoint(x: c.x + r, y: c.y + k))
        path.closeSubpath()
    }

    /// Tira os pontos que a curva refaz sozinha (Douglas-Peucker, com a espessura contando como distância).
    static func simplify(_ p: [BoardPoint], width: CGFloat, tolerance: CGFloat) -> [BoardPoint] {
        guard p.count > 2 else { return p }
        var keep = [Bool](repeating: false, count: p.count)
        keep[0] = true; keep[p.count - 1] = true
        var stack = [(0, p.count - 1)]
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            let s = p[a], e = p[b], dx = e.x - s.x, dy = e.y - s.y, len = dx * dx + dy * dy
            var worst: CGFloat = 0, at = a
            for i in (a + 1)..<b {
                let t = len > 0 ? min(1, max(0, ((p[i].x - s.x) * dx + (p[i].y - s.y) * dy) / len)) : 0
                let off = hypot(p[i].x - s.x - t * dx, p[i].y - s.y - t * dy)
                let fat = abs(p[i].w - s.w - t * (e.w - s.w)) * width * 0.4
                if max(off, fat) > worst { worst = max(off, fat); at = i }
            }
            if worst > tolerance { keep[at] = true; stack.append((a, at)); stack.append((at, b)) }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    static func resample(_ p: [CGPoint], count: Int) -> [CGPoint] {
        guard p.count > 1, count > 1 else { return p }
        let total = length(p), step = total / CGFloat(count - 1)
        guard total > 0 else { return [p[0]] }
        var out = [p[0]], walked: CGFloat = 0
        for i in 1..<p.count {
            let a = p[i - 1], b = p[i], d = hypot(b.x - a.x, b.y - a.y)
            while out.count < count - 1, d > 0, walked + d >= step * CGFloat(out.count) {
                let t = (step * CGFloat(out.count) - walked) / d
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            walked += d
        }
        out.append(p[p.count - 1])
        return out
    }

    static func length(_ p: [CGPoint]) -> CGFloat {
        zip(p, p.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y, len = dx * dx + dy * dy
        let t = len > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }

    /// Entre dois segmentos: 0 se cruzam.
    static func distance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGFloat {
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat { (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x) }
        if side(a, b, c) * side(a, b, d) < 0, side(c, d, a) * side(c, d, b) < 0 { return 0 }
        return min(distance(a, c, d), distance(b, c, d), distance(c, a, b), distance(d, a, b))
    }
}
