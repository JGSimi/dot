import Foundation

/// Céu desenhado só com pontos numa grade, em 4 tamanhos (a "fonte" da estética do Dot): estrelas, poeira, lua e
/// planeta girando. É conta pura de célula e tempo, sem estado: o mesmo instante dá sempre o mesmo desenho.
struct DotSky {
    /// Distância entre pontos.
    static let cell: CGFloat = 9
    /// Diâmetro do ponto por nível (o nível 0 não desenha).
    static let diameters: [CGFloat] = [0, 1.4, 2.4, 3.6, 5]

    let columns: Int
    let rows: Int
    /// Onde fica o texto, em células: ali o céu apaga, com a borda sumindo aos poucos.
    var quiet: CGRect = .null

    private let moon: (x: Double, y: Double, r: Double)
    private let planet: (x: Double, y: Double, r: Double)

    init(columns: Int, rows: Int) {
        self.columns = columns
        self.rows = rows
        let c = Double(columns), r = Double(rows), small = min(c, r)
        moon = (c * 0.12, r * 0.28, max(4, small * 0.11))
        planet = (c * 0.86, r * 0.82, max(6, small * 0.17))
    }

    /// Estrela cadente de vez em quando. Fora no canvas, que anda em poucos quadros por segundo.
    var shootingStars = true

    /// A célula é do Saturno (planeta ou anel), que tem a cor do Dot.
    func isPlanet(_ column: Int, _ row: Int) -> Bool {
        Self.saturn((Double(column) - planet.x) / planet.r, (Double(row) - planet.y) / planet.r, at: 0).map { $0 > 0 } ?? false
    }

    /// Nível (0 a 4) do ponto da célula no instante `t`, em segundos.
    func level(_ column: Int, _ row: Int, at t: Double) -> Int {
        let x = Double(column), y = Double(row)
        let calm = calmness(x, y)
        guard calm > 0 else { return 0 }
        let light = Self.saturn((x - planet.x) / planet.r, (y - planet.y) / planet.r, at: t) ?? moonLight(x, y) ?? skyLight(column, row, t)
        // Matriz de Bayer: o meio-tom entre dois tamanhos vira um padrão, não um degrau.
        return min(4, max(0, Int(light * calm * 4 + Self.dither(column, row) * 0.9)))
    }

    /// 0 sobre o texto, 1 longe dele.
    func calmness(_ x: Double, _ y: Double) -> Double {
        guard !quiet.isNull else { return 1 }
        let dx = max(quiet.minX - x, 0, x - quiet.maxX), dy = max(quiet.minY - y, 0, y - quiet.maxY)
        return min(1, (dx * dx + dy * dy).squareRoot() / 5)
    }

    /// Esfera com luz de cima à esquerda e manchas que giram, mais um anel inclinado que passa por trás e pela frente.
    /// Distância ao centro em raios do planeta. `nil` fora dele, 0 no halo escuro em volta. É também o ícone do app
    /// (`scripts/make-icon.swift`).
    static func saturn(_ dx: Double, _ dy: Double, at t: Double) -> Double? {
        guard abs(dx) < 2.1, abs(dy) < 2.1 else { return nil }
        let a = 0.42, u = dx * cos(a) + dy * sin(a), v = dy * cos(a) - dx * sin(a)
        let d2 = dx * dx + dy * dy
        let e = ((u / 1.95) * (u / 1.95) + (v / 0.5) * (v / 0.5)).squareRoot()
        if e > 0.8, e < 1, v > 0 || d2 > 1.12 {
            // Pedaços do anel andando em volta.
            let turn = atan2(v / 0.5, u / 1.95) - t * 0.25
            return 0.74 + 0.22 * sin(turn * 5) * sin(turn * 3 + 1)
        }
        // Folga escura entre o anel e o planeta, para o anel ler como outra coisa.
        if v > 0, e > 0.62, e < 1.2, d2 < 1 { return 0 }
        // Um halo sem poeira em volta, para a silhueta ler.
        guard d2 < 1 else { return d2 < 1.6 || (e < 1.25 && e > 0.6) ? 0 : nil }
        let z = (1 - d2).squareRoot()
        let shade = max(0, -0.5 * u - 0.55 * v + 0.67 * z)
        let spot = noise(atan2(u, z) * 2.2 + t * 0.12, v * 3.4)
        return 0.16 + shade * (0.32 + 0.6 * spot)
    }

    private func moonLight(_ x: Double, _ y: Double) -> Double? {
        let dx = (x - moon.x) / moon.r, dy = (y - moon.y) / moon.r
        let d = (dx * dx + dy * dy).squareRoot()
        guard d < 1 else { return d < 1.35 ? 0 : nil }
        let cut = ((dx - 0.5) * (dx - 0.5) + dy * dy).squareRoot()
        return cut < 0.95 ? 0 : 0.3 + min(0.6, (cut - 0.95) * 1.5)
    }

    private func skyLight(_ column: Int, _ row: Int, _ t: Double) -> Double {
        let h = Self.hash(column, row)
        if h < 0.011 {
            // Cada estrela pisca no seu ritmo; as maiores piscam menos.
            let size = Self.hash(column &+ 91, row &- 37)
            return 0.2 + size * size * 0.5 + 0.16 * sin(t * (0.5 + size) + h * 4000)
        }
        // Poeira: a densidade deriva devagar e os pontos de cada célula acendem quando ela passa.
        let x = Double(column), y = Double(row)
        let dust = 0.65 * Self.noise(x * 0.07 + t * 0.018, y * 0.1) + 0.35 * Self.noise(x * 0.19 - t * 0.02, y * 0.23 + 40)
        let density = (dust - 0.62) * 2.4
        guard density > 0, Self.hash(column &- 17, row &+ 53) < density else { return shootingStars ? shootingStar(x, y, t) : 0 }
        return 0.22 + density * 0.7
    }

    /// Uma estrela cadente a cada 11 s, cada vez num lugar.
    private func shootingStar(_ x: Double, _ y: Double, _ t: Double) -> Double {
        let period = 11.0, life = 1.3, phase = t.truncatingRemainder(dividingBy: period)
        guard phase < life else { return 0 }
        let n = Int(t / period)
        let x0 = (0.25 + 0.5 * Self.hash(n, 7)) * Double(columns), y0 = 0.04 * Double(rows) + 4 * Self.hash(n, 11)
        let head = phase / life * 34
        // Anda 2 colunas para cada linha: a distância até a reta diz se a célula está no rastro.
        let along = (x - x0) * 0.894 + (y - y0) * 0.447, off = abs((y - y0) * 0.894 - (x - x0) * 0.447)
        guard off < 0.5, along <= head, along > head - 11, along > 0 else { return 0 }
        return (1 - (head - along) / 11) * (1 - phase / life * 0.5)
    }

    // MARK: Ruído

    private static let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    static func dither(_ column: Int, _ row: Int) -> Double { Double(bayer[(row & 3) * 4 + (column & 3)]) / 16 }

    static func hash(_ x: Int, _ y: Int) -> Double {
        var h = UInt32(truncatingIfNeeded: x) &* 374_761_393 &+ UInt32(truncatingIfNeeded: y) &* 668_265_263
        h = (h ^ (h >> 13)) &* 1_274_126_177
        h ^= h >> 16
        return Double(h) / 4_294_967_296
    }

    static func noise(_ x: Double, _ y: Double) -> Double {
        let fx = x.rounded(.down), fy = y.rounded(.down), i = Int(fx), j = Int(fy)
        let u = x - fx, v = y - fy, su = u * u * (3 - 2 * u), sv = v * v * (3 - 2 * v)
        let top = hash(i, j) * (1 - su) + hash(i + 1, j) * su
        let bottom = hash(i, j + 1) * (1 - su) + hash(i + 1, j + 1) * su
        return top * (1 - sv) + bottom * sv
    }
}
