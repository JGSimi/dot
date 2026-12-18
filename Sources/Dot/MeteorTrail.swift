import Foundation

/// Meteoro que o mouse risca no céu: acende pontos da própria grade do céu por onde passa, e eles esfriam até sumir.
/// Sem movimento não há nada aceso. Só a conta, em células; quem desenha é `DotSkyView`.
struct MeteorTrail {
    struct Cell: Hashable { var column, row: Int }

    /// Segundos até um ponto apagar: a cauda é o caminho feito nesse tempo.
    static let life = 0.6
    /// Um salto maior que isto (em células) é o mouse voltando de fora, não um risco.
    private static let jump = 45.0

    /// Calor de cada ponto aceso, de 1 (acabou de passar) a 0.
    private(set) var heat: [Cell: Double] = [:]
    private var last: CGPoint?

    var isEmpty: Bool { heat.isEmpty }

    /// Mouse em `point`, em células. O primeiro ponto só marca o começo.
    mutating func follow(_ point: CGPoint) {
        guard let from = last else { last = point; return }
        let dx = point.x - from.x, dy = point.y - from.y, distance = (dx * dx + dy * dy).squareRoot()
        guard distance < Self.jump else { last = point; return }
        // Um ponto por célula andada; tremer no lugar não acende nada.
        guard distance >= 1 else { return }
        let steps = Int(distance)
        for i in 1...steps { pass(from.x + dx * Double(i) / distance, from.y + dy * Double(i) / distance) }
        last = CGPoint(x: from.x + dx * Double(steps) / distance, y: from.y + dy * Double(steps) / distance)
    }

    /// O mouse saiu do céu: o próximo movimento começa outro risco.
    mutating func lift() { last = nil }

    mutating func step(_ elapsed: Double) {
        heat = heat.compactMapValues { let h = $0 - elapsed / Self.life; return h > 0 ? h : nil }
    }

    /// Tamanho do ponto (0 a 4, a escala do céu). A cauda se desfaz: cada ponto some num momento próprio.
    func level(_ cell: Cell) -> Int {
        guard let h = heat[cell], h > DotSky.hash(cell.column &+ 5, cell.row &+ 71) * 0.55 else { return 0 }
        return min(4, 1 + Int(h * 3.4))
    }

    private mutating func pass(_ x: Double, _ y: Double) {
        let column = Int(x.rounded(.down)), row = Int(y.rounded(.down))
        heat[Cell(column: column, row: row)] = 1
        // Poucas estrelas em volta do caminho, sempre as mesmas, brilham quando ele passa.
        for r in row - 3...row + 3 {
            for c in column - 3...column + 3 where DotSky.hash(c &+ 211, r &- 97) < 0.09 {
                let cell = Cell(column: c, row: r), far = Double(max(abs(c - column), abs(r - row)))
                heat[cell] = max(heat[cell] ?? 0, 0.72 - 0.12 * far)
            }
        }
    }
}
