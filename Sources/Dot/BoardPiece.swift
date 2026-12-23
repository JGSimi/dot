import AppKit

/// O que não é traço à mão: forma geométrica, fio e texto. Vivem na mesma lista dos traços, com o mesmo desfazer.
enum BoardContent {
    case ink, figure(BoardFigure), wire(BoardWire), text(BoardText)
}

/// Forma geométrica reta (sem giro), com um texto opcional no meio.
struct BoardFigure: Equatable {
    enum Kind: String, CaseIterable { case rectangle, ellipse, diamond, triangle }
    var kind: Kind
    var rect: CGRect
    var label = ""

    /// Contorno fechado, em pontos ligados por retas (a elipse, por curva).
    var outline: [BoardPoint] {
        let r = rect
        func closed(_ p: [CGPoint]) -> [BoardPoint] { (p + p.prefix(1)).map { BoardPoint(x: $0.x, y: $0.y) } }
        switch kind {
        case .ellipse:
            return BoardShape.ellipse(.init(center: CGPoint(x: r.midX, y: r.midY), size: r.size, angle: 0)).points
        case .diamond:
            return closed([CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)])
        case .triangle:
            return closed([CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)])
        case .rectangle:
            let c = min(Radius.panel, r.width / 4, r.height / 4), n = 10
            let centers = [(r.maxX - c, r.minY + c), (r.maxX - c, r.maxY - c), (r.minX + c, r.maxY - c), (r.minX + c, r.minY + c)]
            return closed(centers.enumerated().flatMap { q, at in
                (0...n).map { i in
                    let a = (CGFloat(q) - 1 + CGFloat(i) / CGFloat(n)) * .pi / 2
                    return CGPoint(x: at.0 + cos(a) * c, y: at.1 + sin(a) * c)
                }
            })
        }
    }

    /// Onde o texto cabe sem encostar no contorno.
    func inner(line: CGFloat) -> CGRect {
        let r = switch kind {
        case .rectangle: rect
        case .ellipse: rect.insetBy(dx: rect.width * 0.146, dy: rect.height * 0.146)
        case .diamond: rect.insetBy(dx: rect.width / 4, dy: rect.height / 4)
        case .triangle: CGRect(x: rect.minX + rect.width / 4, y: rect.midY, width: rect.width / 2, height: rect.height / 2)
        }
        let pad = min(6 + line / 2, r.width / 4, r.height / 4)
        return r.insetBy(dx: pad, dy: pad)
    }

    static func labelSize(line: CGFloat) -> CGFloat { 14 + line }

    /// Cresce até o texto caber; `anchor` (0…1 em cada eixo) é o ponto da caixa que não sai do lugar.
    func fitting(line: CGFloat, anchor: CGPoint = CGPoint(x: 0.5, y: 0)) -> BoardFigure {
        guard !label.isEmpty else { return self }
        var f = self
        func grow(_ w: CGFloat, _ h: CGFloat) {
            f.rect = CGRect(x: f.rect.minX - w * anchor.x, y: f.rect.minY - h * anchor.y, width: f.rect.width + w, height: f.rect.height + h)
        }
        let size = Self.labelSize(line: line)
        for _ in 0..<60 {
            let room = f.inner(line: line)
            if room.width < size * 2.5 { grow(max(4, (size * 2.5 - room.width) * 1.2), 0); continue }
            let need = BoardLabel(label, size: size, ink: .white, wrap: room.width, centered: true).size.height
            if need <= room.height { break }
            grow(0, max(2, need - room.height))
        }
        return f
    }
}

/// Texto solto: canto superior esquerdo e tamanho da letra, em pontos da lousa.
struct BoardText: Equatable {
    var origin: CGPoint
    var size: CGFloat
    var string: String
    /// A letra acompanha a espessura escolhida na barra.
    static func size(for width: CGFloat) -> CGFloat { 12 + width * 2.5 }
}

/// Fio entre dois pontos. Ponta com `id` está presa àquela forma ou texto e a segue; sem `id`, fica solta em `point`.
struct BoardWire: Equatable {
    struct End: Equatable { var id: Int?; var point: CGPoint }
    var from: End, to: End

    func touches(_ ids: Set<Int>) -> Bool { [from.id, to.id].contains { $0.map(ids.contains) ?? false } }
    func joins(_ a: Int, _ b: Int) -> Bool { (from.id == a && to.id == b) || (from.id == b && to.id == a) }

    struct Port: Equatable { var point: CGPoint; var out: CGVector }

    /// Escolhe o par de lados mais direto. Ponta solta tem uma entrada só, sem direção.
    static func link(_ a: [Port], _ b: [Port]) -> (Port, Port) {
        var best = (a[0], b[0]), least = CGFloat.infinity
        for p in a { for q in b {
            let dx = q.point.x - p.point.x, dy = q.point.y - p.point.y, d = max(1, hypot(dx, dy))
            let leaving = p.out == .zero ? 1 : (p.out.dx * dx + p.out.dy * dy) / d
            let arriving = q.out == .zero ? 1 : -(q.out.dx * dx + q.out.dy * dy) / d
            let cost = d * (3 - leaving - arriving)
            if cost < least - 0.01 { least = cost; best = (p, q) }
        } }
        return best
    }

    /// Curva que sai reta de cada lado, como um cabo.
    static func curve(_ a: Port, _ b: Port) -> [BoardPoint] {
        let d = hypot(b.point.x - a.point.x, b.point.y - a.point.y), pull = min(d * 0.45, 220)
        func handle(_ p: Port, _ other: Port) -> CGPoint {
            p.out == .zero ? CGPoint(x: p.point.x + (other.point.x - p.point.x) / 3, y: p.point.y + (other.point.y - p.point.y) / 3)
                : CGPoint(x: p.point.x + p.out.dx * pull, y: p.point.y + p.out.dy * pull)
        }
        let c = handle(a, b), e = handle(b, a), n = 32
        return (0...n).map { i in
            let t = CGFloat(i) / CGFloat(n), s = 1 - t
            let k0 = s * s * s, k1 = 3 * s * s * t, k2 = 3 * s * t * t, k3 = t * t * t
            return BoardPoint(x: k0 * a.point.x + k1 * c.x + k2 * e.x + k3 * b.point.x, y: k0 * a.point.y + k1 * c.y + k2 * e.y + k3 * b.point.y)
        }
    }

    /// Raio da bolinha que encaixa a ponta na forma.
    static func plug(line: CGFloat) -> CGFloat { line / 2 + 3 }
}

/// Linhas de texto já medidas. Imutável: as telhas a desenham em outras threads.
final class BoardLabel {
    let size: CGSize
    private let lines: [(line: CTLine, at: CGPoint)]

    static func font(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .medium)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
    }
    static let leading: CGFloat = 1.25

    init(_ string: String, size: CGFloat, ink: BoardInk, wrap: CGFloat? = nil, centered: Bool = false) {
        let font = Self.font(size), step = size * Self.leading
        let look: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink.color.cgColor]
        var found: [CTLine] = []
        for paragraph in string.components(separatedBy: "\n") {
            let text = NSAttributedString(string: paragraph, attributes: look)
            guard let wrap, text.length > 0 else { found.append(CTLineCreateWithAttributedString(text)); continue }
            let setter = CTTypesetterCreateWithAttributedString(text)
            var at = 0
            while at < text.length {
                let n = max(1, CTTypesetterSuggestLineBreak(setter, at, Double(max(1, wrap))))
                found.append(CTTypesetterCreateLine(setter, CFRange(location: at, length: n)))
                at += n
            }
        }
        let widths = found.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth($0)) }
        let widest = widths.max() ?? 0
        self.size = CGSize(width: widest, height: step * CGFloat(found.count))
        lines = found.enumerated().map { i, line in
            (line, CGPoint(x: centered ? (widest - widths[i]) / 2 : 0, y: step * CGFloat(i + 1) + font.descender))
        }
    }

    /// O contexto está com y para baixo; `origin` é o canto superior esquerdo.
    func draw(in ctx: CGContext, at origin: CGPoint) {
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for l in lines {
            ctx.textPosition = CGPoint(x: origin.x + l.at.x, y: origin.y + l.at.y)
            CTLineDraw(l.line, ctx)
        }
        ctx.restoreGState()
    }
}

extension BoardGeometry {
    static let areaAlpha: CGFloat = 0.09

    convenience init(_ f: BoardFigure, ink: BoardInk, width: CGFloat) {
        self.init(isMarker: false, ink: ink, width: width, straight: f.kind != .ellipse, points: f.outline, content: .figure(f))
    }
    convenience init(_ w: BoardWire, _ a: BoardWire.Port, _ b: BoardWire.Port, ink: BoardInk, width: CGFloat) {
        var w = w
        w.from.point = a.point; w.to.point = b.point
        self.init(isMarker: false, ink: ink, width: width, points: BoardWire.curve(a, b), content: .wire(w))
    }
    /// O fio no lugar certo: ponta presa vai ao lado mais direto do elemento, solta fica onde está.
    static func wire(_ w: BoardWire, from a: BoardStroke?, to b: BoardStroke?, ink: BoardInk, width: CGFloat) -> BoardGeometry {
        let (p, q) = BoardWire.link(a?.ports ?? [.init(point: w.from.point, out: .zero)], b?.ports ?? [.init(point: w.to.point, out: .zero)])
        return BoardGeometry(w, p, q, ink: ink, width: width)
    }
    convenience init(_ t: BoardText, ink: BoardInk) {
        self.init(isMarker: false, ink: ink, width: t.size, points: [], content: .text(t))
    }

    var figure: BoardFigure? { if case .figure(let f) = content { f } else { nil } }
    var wire: BoardWire? { if case .wire(let w) = content { w } else { nil } }
    var text: BoardText? { if case .text(let t) = content { t } else { nil } }
    /// Fio só prende em forma e em texto.
    var isAnchor: Bool { figure != nil || text != nil }
    /// Caixa da forma ou do texto, sem a espessura do contorno.
    var frame: CGRect { figure?.rect ?? text.map { CGRect(origin: $0.origin, size: label?.size ?? .zero) } ?? bounds }

    var ports: [BoardWire.Port] {
        let r = text == nil ? frame : frame.insetBy(dx: -8, dy: -4)
        let slant = figure?.kind == .triangle ? r.width / 4 : 0
        return [.init(point: CGPoint(x: r.midX, y: r.minY), out: CGVector(dx: 0, dy: -1)),
                .init(point: CGPoint(x: r.maxX - slant, y: r.midY), out: CGVector(dx: 1, dy: 0)),
                .init(point: CGPoint(x: r.midX, y: r.maxY), out: CGVector(dx: 0, dy: 1)),
                .init(point: CGPoint(x: r.minX + slant, y: r.midY), out: CGVector(dx: -1, dy: 0))]
    }

    /// O miolo da forma, para o fundo suave e para o clique.
    var area: CGPath? { figure == nil ? nil : BoardPath.axis(points) }

    /// Mesmo elemento com outra tinta ou espessura (no texto, o tamanho da letra).
    func restyled(ink newInk: BoardInk?, width newWidth: CGFloat?) -> BoardGeometry {
        let ink = newInk ?? self.ink
        switch content {
        case .ink:
            return BoardGeometry(isMarker: isMarker, ink: ink, width: newWidth.map { $0 * (isMarker ? Self.markerScale : 1) } ?? width, straight: straight, points: points)
        case .figure(let f): return BoardGeometry(f.fitting(line: newWidth ?? width), ink: ink, width: newWidth ?? width)
        case .wire(let w):
            return BoardGeometry(isMarker: false, ink: ink, width: newWidth ?? width, points: points, content: .wire(w))
        case .text(var t):
            if let newWidth { t.size = BoardText.size(for: newWidth) }
            return BoardGeometry(t, ink: ink)
        }
    }
}

extension BoardStroke {
    /// Lados onde um fio encaixa, na lousa.
    var ports: [BoardWire.Port] {
        shape.ports.map { .init(point: CGPoint(x: $0.point.x + offset.dx, y: $0.point.y + offset.dy), out: $0.out) }
    }
    var frame: CGRect { shape.frame.offsetBy(dx: offset.dx, dy: offset.dy) }
    /// Dentro da forma ou do texto, com uma folga.
    func holds(_ p: CGPoint, slack: CGFloat = 0) -> Bool {
        guard shape.isAnchor, bounds.insetBy(dx: -slack, dy: -slack).contains(p) else { return false }
        let q = CGPoint(x: p.x - offset.dx, y: p.y - offset.dy)
        return shape.text != nil || shape.area?.contains(q) == true || shape.distance(from: q, to: q) <= slack
    }
    /// A forma com o deslocamento já somado, para mexer nela.
    var figure: BoardFigure? { shape.figure.map { var f = $0; f.rect = frame; return f } }
    var text: BoardText? { shape.text.map { var t = $0; t.origin = frame.origin; return t } }
    var wire: BoardWire? {
        shape.wire.map {
            var w = $0
            w.from.point.x += offset.dx; w.from.point.y += offset.dy
            w.to.point.x += offset.dx; w.to.point.y += offset.dy
            return w
        }
    }
}

/// Um elemento em camadas, enquanto muda a cada quadro (desenhar forma, redimensionar, fio seguindo a forma).
final class BoardLive {
    let holder = CALayer()
    let scale: CGFloat
    private let backing: CGFloat
    private let area = CAShapeLayer(), ink = CAShapeLayer(), label = CALayer()
    private var shown: BoardLabel?

    init(scale: CGFloat, backing: CGFloat) {
        self.scale = scale
        self.backing = backing
        for l in [holder, area, ink, label] { l.anchorPoint = .zero }
        for l in [area, ink, label] { holder.addSublayer(l) }
    }

    func show(_ s: BoardStroke) {
        let g = s.shape
        var t = CGAffineTransform(scaleX: scale, y: scale).translatedBy(x: s.offset.dx, y: s.offset.dy)
        area.path = g.area?.copy(using: &t)
        area.fillColor = g.ink.color.withAlphaComponent(BoardGeometry.areaAlpha).cgColor
        ink.path = g.path(scale: scale).copy(using: &t)
        ink.fillColor = g.ink.color.cgColor
        if g.label !== shown { shown = g.label; label.contents = g.label.flatMap(image) }
        guard let text = g.label else { label.isHidden = true; return }
        label.isHidden = false
        let at = g.labelOrigin.applying(t)
        label.frame = CGRect(x: at.x - 2, y: at.y - 2, width: ceil(text.size.width * scale) + 4, height: ceil(text.size.height * scale) + 4)
    }

    private func image(_ text: BoardLabel) -> CGImage? {
        let w = ceil(text.size.width * scale) + 4, h = ceil(text.size.height * scale) + 4
        // Texto enorme de perto: menos nítido só enquanto se mexe.
        let k = min(backing, 4096 / max(w, h))
        guard let ctx = CGContext(data: nil, width: max(1, Int(w * k)), height: max(1, Int(h * k)), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: h * k)
        ctx.scaleBy(x: k, y: -k)
        ctx.translateBy(x: 2, y: 2)
        ctx.scaleBy(x: scale, y: scale)
        text.draw(in: ctx, at: .zero)
        return ctx.makeImage()
    }
}
