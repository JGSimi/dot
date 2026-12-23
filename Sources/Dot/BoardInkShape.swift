import Foundation

/// Forma limpa que sai de um traço segurado no fim.
enum BoardShape: Equatable {
    /// Caixa girada em volta do centro.
    struct Box: Equatable {
        var center: CGPoint
        var size: CGSize
        var angle: CGFloat
        /// Sem contar o giro.
        var rect: CGRect { CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height) }

        func local(_ p: CGPoint) -> CGPoint {
            let dx = p.x - center.x, dy = p.y - center.y
            return CGPoint(x: dx * cos(angle) + dy * sin(angle), y: dy * cos(angle) - dx * sin(angle))
        }
        func global(_ p: CGPoint) -> CGPoint {
            CGPoint(x: center.x + p.x * cos(angle) - p.y * sin(angle), y: center.y + p.x * sin(angle) + p.y * cos(angle))
        }

        /// O lado mais perto da mão acompanha o arraste; o oposto fica parado.
        func dragged(from a: CGPoint, to b: CGPoint, proportional: Bool) -> Box {
            let p = local(a), q = local(b)
            let sx: CGFloat = p.x < 0 ? -1 : 1, sy: CGFloat = p.y < 0 ? -1 : 1
            var w = size.width + (q.x - p.x) * sx, h = size.height + (q.y - p.y) * sy
            if proportional {
                let k = max(w / size.width, h / size.height)
                w = size.width * k; h = size.height * k
            }
            let shift = CGPoint(x: (w - size.width) / 2 * sx, y: (h - size.height) / 2 * sy)
            return Box(center: global(shift), size: CGSize(width: max(1, abs(w)), height: max(1, abs(h))), angle: angle)
        }
    }

    case line(CGPoint, CGPoint)
    case rectangle(Box)
    case ellipse(Box)

    var isStraight: Bool { if case .ellipse = self { false } else { true } }

    var points: [BoardPoint] {
        switch self {
        case .line(let a, let b):
            return [a, b].map { BoardPoint(x: $0.x, y: $0.y) }
        case .rectangle(let box):
            return Self.corners(box).map { BoardPoint(x: $0.x, y: $0.y) }
        case .ellipse(let box):
            // Passa um pouco do começo: a emenda fica dentro da curva, sem bico.
            let n = 48
            return (0...(n + 1)).map { i in
                let t = CGFloat(i) / CGFloat(n) * 2 * .pi
                let p = box.global(CGPoint(x: cos(t) * box.size.width / 2, y: sin(t) * box.size.height / 2))
                return BoardPoint(x: p.x, y: p.y)
            }
        }
    }

    private static func corners(_ b: Box) -> [CGPoint] {
        let w = b.size.width / 2, h = b.size.height / 2
        return [(-w, -h), (w, -h), (w, h), (-w, h), (-w, -h)].map { b.global(CGPoint(x: $0.0, y: $0.1)) }
    }

    func dragged(from a: CGPoint, to b: CGPoint, proportional: Bool = false) -> BoardShape {
        switch self {
        case .line(let start, let end): .line(start, CGPoint(x: end.x + b.x - a.x, y: end.y + b.y - a.y))
        case .rectangle(let box): .rectangle(box.dragged(from: a, to: b, proportional: proportional))
        case .ellipse(let box): .ellipse(box.dragged(from: a, to: b, proportional: proportional))
        }
    }

    /// O ponto da forma mais perto de `p` (o rabisco desliza até ela).
    func nearest(to p: CGPoint) -> CGPoint {
        let q = points
        var best = q[0].point, d = CGFloat.infinity
        for i in 1..<q.count {
            let a = q[i - 1], b = q[i], dx = b.x - a.x, dy = b.y - a.y, len = dx * dx + dy * dy
            let t = len > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len)) : 0
            let c = CGPoint(x: a.x + t * dx, y: a.y + t * dy), e = hypot(p.x - c.x, p.y - c.y)
            if e < d { d = e; best = c }
        }
        return best
    }

    // MARK: Reconhecer

    /// `nil` se o traço não for claramente uma das três formas. `zoom` traduz o tamanho para a tela.
    static func recognize(_ stroke: [CGPoint], zoom: CGFloat = 1) -> BoardShape? {
        let length = BoardPath.length(stroke)
        guard stroke.count > 1, length * zoom >= 40 else { return nil }
        let p = BoardPath.resample(stroke, count: 96)
        guard p.count == 96 else { return nil }
        let a = p[0], b = p[95], chord = hypot(b.x - a.x, b.y - a.y)

        if length <= chord * 1.1 {
            let off = p.map { BoardPath.distance($0, a, b) }.max() ?? 0
            guard off <= chord * 0.05 else { return nil }
            return .line(a, leveled(a, b))
        }

        // Fechada, dando uma volta só, e maior que uma letra.
        let xs = p.map(\.x), ys = p.map(\.y)
        let w = xs.max()! - xs.min()!, h = ys.max()! - ys.min()!, size = hypot(w, h)
        guard size * zoom >= 60, min(w, h) > size * 0.12, chord <= length * 0.12, chord <= size * 0.3 else { return nil }
        guard abs(abs(turning(p)) - 2 * .pi) < 1.4 else { return nil }

        let ellipse = fitEllipse(p), rectangle = fitRectangle(p)
        let e = errors(p, .ellipse(ellipse)), r = errors(p, .rectangle(rectangle))
        // O erro se mede contra o lado menor: uma forma fina não pode passar só por ser comprida.
        func good(_ x: (mean: CGFloat, worst: CGFloat), _ box: Box) -> Bool {
            let side = min(box.size.width, box.size.height)
            return x.mean < side * 0.055 && x.worst < side * 0.2
        }
        if r.mean < e.mean {
            guard good(r, rectangle) else { return nil }
            // Cada canto tem de ter tinta por perto.
            let side = min(rectangle.size.width, rectangle.size.height)
            for c in corners(rectangle).dropLast() where !p.contains(where: { hypot($0.x - c.x, $0.y - c.y) < side * 0.26 }) { return nil }
            return .rectangle(tidy(rectangle))
        }
        return good(e, ellipse) ? .ellipse(tidy(ellipse)) : nil
    }

    /// Quase na horizontal ou na vertical: fica certinha.
    private static func leveled(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y, limit = tan(3 * CGFloat.pi / 180)
        if abs(dy) < abs(dx) * limit { return CGPoint(x: b.x, y: a.y) }
        if abs(dx) < abs(dy) * limit { return CGPoint(x: a.x, y: b.y) }
        return b
    }

    private static func tidy(_ box: Box) -> Box {
        var b = box
        let ratio = b.size.width / b.size.height
        if ratio > 0.9, ratio < 1.11 {
            let s = (b.size.width + b.size.height) / 2
            b.size = CGSize(width: s, height: s)
        }
        let quarter = CGFloat.pi / 2, turns = (b.angle / quarter).rounded()
        if abs(b.angle - turns * quarter) < 9 * .pi / 180 {
            if Int(turns) % 2 != 0 { b.size = CGSize(width: b.size.height, height: b.size.width) }
            b.angle = 0
        }
        return b
    }

    /// Quanto o traço gira ao todo (volta completa = 2π; um 8 dá zero, uma espiral passa disso).
    private static func turning(_ p: [CGPoint]) -> CGFloat {
        let step = 4
        var sum: CGFloat = 0, last: CGFloat?
        for i in stride(from: step, to: p.count, by: step) {
            let a = atan2(p[i].y - p[i - step].y, p[i].x - p[i - step].x)
            if let last { sum += atan2(sin(a - last), cos(a - last)) }
            last = a
        }
        // A curva que falta entre o fim e o começo.
        let first = atan2(p[step].y - p[0].y, p[step].x - p[0].x)
        return sum + (last.map { atan2(sin(first - $0), cos(first - $0)) } ?? 0)
    }

    private static func errors(_ p: [CGPoint], _ shape: BoardShape) -> (mean: CGFloat, worst: CGFloat) {
        let d = p.map { q -> CGFloat in let n = shape.nearest(to: q); return hypot(n.x - q.x, n.y - q.y) }
        return (d.reduce(0, +) / CGFloat(d.count), d.max() ?? 0)
    }

    private static func box(_ p: [CGPoint], angle: CGFloat) -> Box {
        let turned = Box(center: .zero, size: .zero, angle: angle), q = p.map(turned.local)
        let x0 = q.map(\.x).min()!, x1 = q.map(\.x).max()!, y0 = q.map(\.y).min()!, y1 = q.map(\.y).max()!
        return Box(center: turned.global(CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2)), size: CGSize(width: x1 - x0, height: y1 - y0), angle: angle)
    }

    private static func fitRectangle(_ p: [CGPoint]) -> Box {
        var best = box(p, angle: 0)
        for deg in stride(from: -44, through: 45, by: 1) {
            let b = box(p, angle: CGFloat(deg) * .pi / 180)
            if b.size.width * b.size.height < best.size.width * best.size.height * 0.995 { best = b }
        }
        // Os extremos seguem a pior tremida; cada lado vai para a média dos pontos dele.
        for _ in 0..<2 {
            let w = best.size.width / 2, h = best.size.height / 2
            var sides: [[CGFloat]] = [[], [], [], []]
            for q in p.map(best.local) {
                let d = [abs(q.x + w), abs(q.x - w), abs(q.y + h), abs(q.y - h)]
                let k = d.firstIndex(of: d.min()!)!
                if d[k] < min(w, h) * 0.3 { sides[k].append(k < 2 ? q.x : q.y) }
            }
            func mean(_ v: [CGFloat], _ other: CGFloat) -> CGFloat { v.isEmpty ? other : v.reduce(0, +) / CGFloat(v.count) }
            let x0 = mean(sides[0], -w), x1 = mean(sides[1], w), y0 = mean(sides[2], -h), y1 = mean(sides[3], h)
            best = Box(center: best.global(CGPoint(x: (x0 + x1) / 2, y: (y0 + y1) / 2)),
                       size: CGSize(width: max(1, x1 - x0), height: max(1, y1 - y0)), angle: best.angle)
        }
        return best
    }

    private static func fitEllipse(_ p: [CGPoint]) -> Box {
        let n = CGFloat(p.count)
        let cx = p.reduce(0) { $0 + $1.x } / n, cy = p.reduce(0) { $0 + $1.y } / n
        var xx: CGFloat = 0, yy: CGFloat = 0, xy: CGFloat = 0
        for q in p { xx += (q.x - cx) * (q.x - cx); yy += (q.y - cy) * (q.y - cy); xy += (q.x - cx) * (q.y - cy) }
        let angle = atan2(2 * xy, xx - yy) / 2
        // Quase círculo: a direção não quer dizer nada.
        let round = hypot(xx - yy, 2 * xy) < (xx + yy) * 0.12
        return box(p, angle: round ? 0 : angle)
    }
}
