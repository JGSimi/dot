import AppKit

/// O traço enquanto a mão desenha. A suavização olha para os dois lados de cada ponto, e a janela encolhe até zero na
/// ponta: o traço termina sempre embaixo do cursor, e o que ficou para trás assenta conforme a mão anda.
struct BoardPen {
    private struct Raw { var x, y, w, arc: CGFloat }

    let zoom: CGFloat
    /// Marca-texto: largura constante.
    let uniform: Bool
    private var raw: [Raw]
    private var tip: Raw
    private var lastTime: TimeInterval
    private var factor: CGFloat
    /// Pontos que já não mudam.
    private(set) var settled: [BoardPoint] = []

    // Medidas em pontos da tela: o que conta é o movimento da mão, em qualquer zoom.
    private static let step: CGFloat = 1
    private static let sigma: CGFloat = 3
    private var reach: CGFloat { Self.sigma * 3 / zoom }

    init(at p: CGPoint, time: TimeInterval, pressure: CGFloat? = nil, zoom: CGFloat, uniform: Bool = false) {
        self.zoom = zoom
        self.uniform = uniform
        factor = uniform ? 1 : pressure.map(Self.width(pressure:)) ?? 0.88
        tip = Raw(x: p.x, y: p.y, w: factor, arc: 0)
        raw = [tip]
        lastTime = time
    }

    static func width(speed: CGFloat) -> CGFloat { 0.45 + 0.72 * exp(-speed / 1250) }
    static func width(pressure: CGFloat) -> CGFloat { 0.25 + 1.2 * pow(min(1, max(0, pressure)), 0.8) }

    var end: CGPoint { CGPoint(x: tip.x, y: tip.y) }
    /// Só um toque: vira ponto.
    var isDot: Bool { raw.count == 1 || tip.arc * zoom < 1.5 }

    mutating func add(_ p: CGPoint, time: TimeInterval, pressure: CGFloat? = nil) {
        let last = raw[raw.count - 1]
        let d = hypot(p.x - last.x, p.y - last.y)
        if d * zoom < Self.step {
            tip = Raw(x: p.x, y: p.y, w: factor, arc: last.arc + d)
            return
        }
        if !uniform {
            let speed = d * zoom / CGFloat(max(0.0005, time - lastTime))
            let goal = pressure.map(Self.width(pressure:)) ?? Self.width(speed: speed)
            factor += (goal - factor) * (1 - exp(-d * zoom / (pressure == nil ? 32 : 6)))
        }
        lastTime = time
        tip = Raw(x: p.x, y: p.y, w: factor, arc: last.arc + d)
        raw.append(tip)
        while settled.count < raw.count, tip.arc - raw[settled.count].arc >= reach { settled.append(smooth(settled.count, end: tip.arc)) }
    }

    private func smooth(_ i: Int, end: CGFloat) -> BoardPoint {
        let c = raw[i], window = min(reach, c.arc, end - c.arc)
        guard window * zoom > 0.5 else { return BoardPoint(x: c.x, y: c.y, w: c.w) }
        let s = window / 3
        var x = c.x, y = c.y, w = c.w, sum: CGFloat = 1
        func take(_ r: Raw) -> Bool {
            let d = abs(r.arc - c.arc)
            guard d <= window else { return false }
            let k = exp(-d * d / (2 * s * s))
            x += r.x * k; y += r.y * k; w += r.w * k; sum += k
            return true
        }
        var k = i - 1
        while k >= 0, take(raw[k]) { k -= 1 }
        k = i + 1
        while k < raw.count, take(raw[k]) { k += 1 }
        return BoardPoint(x: x / sum, y: y / sum, w: w / sum)
    }

    /// A parte que ainda se mexe, até o cursor.
    var tail: [BoardPoint] {
        var out = (settled.count..<raw.count).map { smooth($0, end: tip.arc) }
        let last = raw[raw.count - 1]
        if tip.arc > last.arc { out.append(BoardPoint(x: tip.x, y: tip.y, w: tip.w)) }
        return out
    }
    var points: [BoardPoint] { settled + tail }

    /// O traço pronto para guardar, com poucos pontos.
    func finished(width: CGFloat) -> [BoardPoint] {
        if isDot { return [BoardPoint(x: raw[0].x, y: raw[0].y, w: uniform ? 1 : max(1.15, factor))] }
        return BoardPath.simplify(points, width: width, tolerance: 0.1 / zoom)
    }
}

/// Mostra o traço vivo em pedaços: os que assentaram viram camadas prontas e só o último muda a cada ponto. O custo não
/// cresce com o tamanho do traço nem com o da lousa.
final class BoardLiveInk {
    let holder = CALayer()
    let scale: CGFloat
    private let color: CGColor
    private let width: CGFloat
    private var chunk: CAShapeLayer
    private var start = 0
    private static let size = 40

    init(ink: BoardInk, width: CGFloat, isMarker: Bool, scale: CGFloat) {
        self.scale = scale
        self.width = width
        color = ink.color.cgColor
        chunk = CAShapeLayer()
        holder.anchorPoint = .zero
        if isMarker {
            // Os pedaços são opacos e a transparência é do grupo: onde se sobrepõem não escurece.
            holder.opacity = Float(BoardGeometry.markerAlpha)
            holder.allowsGroupOpacity = true
        }
        style(chunk)
        holder.addSublayer(chunk)
    }

    private func style(_ l: CAShapeLayer) {
        l.anchorPoint = .zero
        l.fillColor = color
    }

    private func path(_ p: [BoardPoint], _ range: ClosedRange<Int>, straight: Bool) -> CGPath {
        BoardPath.outline(BoardPath.flatten(p, range: range, straight: straight, tolerance: 0.12, scale: scale), width: width * scale)
    }

    func show(_ pen: BoardPen) {
        if pen.isDot { return show(pen.finished(width: width), straight: true) }
        let settled = pen.settled.count
        // O trecho antes do último ponto assentado já tem os dois vizinhos: a curva dele não muda mais.
        while settled - 2 - start >= Self.size {
            chunk.path = path(pen.settled, start...(start + Self.size), straight: false)
            start += Self.size
            chunk = CAShapeLayer()
            style(chunk)
            holder.addSublayer(chunk)
        }
        let from = max(0, start - 1)
        let p = Array(pen.settled[from...]) + pen.tail
        chunk.path = path(p, (start - from)...(p.count - 1), straight: false)
    }

    func show(_ p: [BoardPoint], straight: Bool) {
        if holder.sublayers?.count != 1 {
            holder.sublayers?.forEach { $0.removeFromSuperlayer() }
            holder.addSublayer(chunk)
        }
        start = 0
        guard !p.isEmpty else { chunk.path = nil; return }
        chunk.path = path(p, 0...(p.count - 1), straight: straight)
    }
}
