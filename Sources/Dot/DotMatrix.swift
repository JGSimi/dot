import AppKit

/// Desenho numa grade de pontos: `o` aceso, `.` vazio. É a linguagem dos ícones da lateral, a mesma do céu e das barras
/// de uso (aceso grande, apagado miúdo).
struct DotPattern: Equatable {
    let lines: [String]
    var columns: Int { lines.map(\.count).max() ?? 0 }
    var rows: Int { lines.count }

    static func filled(columns: Int, rows: Int) -> DotPattern {
        DotPattern(lines: Array(repeating: String(repeating: "o", count: columns), count: rows))
    }

    /// Inicial de um projeto, 5 × 7. Sem acento; o que não for letra latina nem número vira um planeta.
    static func letter(for name: String) -> DotPattern {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        guard let c = plain.first(where: { $0.isLetter || $0.isNumber }), let rows = font[c] else { return planet }
        // Cada linha são 5 bits, o mais alto à esquerda.
        return DotPattern(lines: rows.map { row in String((0..<5).map { row >> (4 - $0) & 1 == 1 ? "o" : "." }) })
    }

    private static let font: [Character: [UInt8]] = [
        "a": [14, 17, 17, 31, 17, 17, 17], "b": [30, 17, 17, 30, 17, 17, 30], "c": [14, 17, 16, 16, 16, 17, 14],
        "d": [30, 17, 17, 17, 17, 17, 30], "e": [31, 16, 16, 30, 16, 16, 31], "f": [31, 16, 16, 30, 16, 16, 16],
        "g": [14, 17, 16, 23, 17, 17, 14], "h": [17, 17, 17, 31, 17, 17, 17], "i": [14, 4, 4, 4, 4, 4, 14],
        "j": [7, 2, 2, 2, 2, 18, 12], "k": [17, 18, 20, 24, 20, 18, 17], "l": [16, 16, 16, 16, 16, 16, 31],
        "m": [17, 27, 21, 21, 17, 17, 17], "n": [17, 17, 25, 21, 19, 17, 17], "o": [14, 17, 17, 17, 17, 17, 14],
        "p": [30, 17, 17, 30, 16, 16, 16], "q": [14, 17, 17, 17, 21, 18, 13], "r": [30, 17, 17, 30, 20, 18, 17],
        "s": [15, 16, 16, 14, 1, 1, 30], "t": [31, 4, 4, 4, 4, 4, 4], "u": [17, 17, 17, 17, 17, 17, 14],
        "v": [17, 17, 17, 17, 17, 10, 4], "w": [17, 17, 17, 21, 21, 21, 10], "x": [17, 17, 10, 4, 10, 17, 17],
        "y": [17, 17, 17, 10, 4, 4, 4], "z": [31, 1, 2, 4, 8, 16, 31],
        "0": [14, 17, 19, 21, 25, 17, 14], "1": [4, 12, 4, 4, 4, 4, 14], "2": [14, 17, 1, 2, 4, 8, 31],
        "3": [31, 2, 4, 2, 1, 17, 14], "4": [2, 6, 10, 18, 31, 2, 2], "5": [31, 16, 30, 1, 1, 17, 14],
        "6": [6, 8, 16, 30, 17, 17, 14], "7": [31, 1, 2, 4, 8, 8, 8], "8": [14, 17, 17, 14, 17, 17, 14],
        "9": [14, 17, 17, 15, 1, 2, 12],
    ]

    static let planet = DotPattern(lines: ["..ooo..", ".ooooo.", "ooooooo", "ooooooo", "ooooooo", ".ooooo.", "..ooo.."])
    /// Dot das sessões sem projeto.
    static let house = DotPattern(lines: ["...o...", "..ooo..", ".ooooo.", "ooooooo", ".ooooo.", ".oo.oo.", ".oo.oo."])

    // Botões da lateral, 9 × 9.
    static let search = DotPattern(lines: [
        "..ooo....",
        ".o...o...",
        "o.....o..",
        "o.....o..",
        "o.....o..",
        ".o...o...",
        "..ooo.o..",
        ".......o.",
        "........o"])
    static let plus = DotPattern(lines: [
        ".........",
        "....o....",
        "....o....",
        "....o....",
        ".ooooooo.",
        "....o....",
        "....o....",
        "....o....",
        "........."])
    static let globe = DotPattern(lines: [
        "..ooooo..",
        ".o..o..o.",
        "o..o.o..o",
        "o..o.o..o",
        "ooooooooo",
        "o..o.o..o",
        "o..o.o..o",
        ".o..o..o.",
        "..ooooo.."])
    /// Cheio, para não parecer outro globo no tamanho real.
    static let brain = DotPattern(lines: [
        "..oo.oo..",
        ".ooo.ooo.",
        "oo.o.o.oo",
        "oooo.oooo",
        "o.oo.oo.o",
        "oooo.oooo",
        "oo.o.o.oo",
        ".ooo.ooo.",
        "..oo.oo.."])
    static let folder = DotPattern(lines: [
        ".........",
        ".ooo.....",
        "o...oooo.",
        "o.......o",
        "o.......o",
        "o.......o",
        "o.......o",
        ".ooooooo.",
        "........."])
}

/// Um `DotPattern` em camadas, centrado no quadro. Com `panel`, os pontos apagados aparecem miúdos em volta.
final class DotMatrixLayer: CALayer {
    private var pattern = DotPattern(lines: [])
    private var panel: (columns: Int, rows: Int)?
    private var lit: [CALayer] = []
    var color = NSColor.white { didSet { if color != oldValue { paint() } } }
    /// Distância entre pontos; `nil` ocupa o quadro todo.
    var pitch: CGFloat?

    override init() { super.init() }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ p: DotPattern, panel: (columns: Int, rows: Int)? = nil) {
        guard p != pattern || panel?.columns != self.panel?.columns || panel?.rows != self.panel?.rows else { return }
        pattern = p
        self.panel = panel
        setNeedsLayout()
    }

    private func paint() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        lit.forEach { $0.backgroundColor = color.cgColor }
        CATransaction.commit()
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        sublayers?.forEach { $0.removeFromSuperlayer() }
        lit = []
        let columns = panel?.columns ?? pattern.columns, rows = panel?.rows ?? pattern.rows
        guard columns > 0, rows > 0, !bounds.isEmpty else { return }
        let dx = pitch ?? bounds.width / CGFloat(columns), dy = pitch ?? bounds.height / CGFloat(rows)
        let big = min(dx, dy) * 0.82, small = min(dx, dy) * 0.34
        let left = bounds.midX - CGFloat(columns - 1) / 2 * dx, top = bounds.midY - CGFloat(rows - 1) / 2 * dy
        let insetX = (columns - pattern.columns) / 2, insetY = (rows - pattern.rows) / 2
        let lines = pattern.lines.map(Array.init)
        for row in 0..<rows {
            for column in 0..<columns {
                let r = row - insetY, c = column - insetX
                let on = lines.indices.contains(r) && lines[r].indices.contains(c) && lines[r][c] == "o"
                guard on || panel != nil else { continue }
                let d = on ? big : small, dot = CALayer()
                dot.bounds.size = CGSize(width: d, height: d)
                dot.position = CGPoint(x: left + CGFloat(column) * dx, y: top + CGFloat(row) * dy)
                dot.cornerRadius = Radius.pill(d)
                dot.backgroundColor = (on ? color : NSColor(white: 1, alpha: 0.22)).cgColor
                if on { lit.append(dot) }
                addSublayer(dot)
            }
        }
    }

    /// Os pontos crescem e voltam em diagonal, uma vez: resposta ao mouse.
    func ripple() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let now = convertTime(CACurrentMediaTime(), from: nil), span = max(1, bounds.width + bounds.height)
        for dot in lit {
            let a = CAKeyframeAnimation(keyPath: "transform.scale")
            a.values = [1, 1.35, 1]
            a.duration = 0.22
            a.beginTime = now + 0.16 * Double((dot.position.x + dot.position.y) / span)
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.add(a, forKey: "ripple")
        }
    }
}
