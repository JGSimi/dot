import Foundation

/// Os fundos das outras telas, com os mesmos pontos do `DotSky`. Cada um diz algo do lugar: o brain é uma galáxia, o
/// localhost um radar, os arquivos dunas, a busca um salto no espaço, a sessão guardada uma lua e o arquivo sem
/// visualização uma chuva de meteoros. Conta pura de célula e tempo; quem desenha é `DotSkyView`.
enum DotScene: CaseIterable {
    case galaxy, radar, dunes, warp, moon, meteors

    /// Nível (0 a 4) da célula no instante `t`. `calm` apaga perto do texto.
    func level(_ column: Int, _ row: Int, columns: Int, rows: Int, at t: Double, calm: Double = 1) -> Int {
        guard calm > 0 else { return 0 }
        let x = Double(column), y = Double(row), w = Double(columns), h = Double(rows)
        let light: Double
        switch self {
        case .galaxy: light = max(Self.galaxy(x - w / 2, y - h / 2, radius: max(w, h * 1.4) * 0.5, t), Self.star(column, row, t))
        case .radar: light = Self.radar(x - w / 2, y - h, reach: max(w, h * 0.8), t)
        case .dunes: light = Self.dunes(x, y, h, t) ?? Self.star(column, row, t) * 0.8
        case .warp: light = Self.warp(x - w / 2, y - h / 2, reach: (w * w + h * h).squareRoot() / 2, t)
        case .moon: light = Self.moon((x - w * 0.82) / (min(w, h) * 0.3), (y - h * 0.74) / (min(w, h) * 0.3)) ?? Self.star(column, row, t)
        case .meteors: light = Self.meteors(x, y, w, t)
        }
        return min(4, max(0, Int(light * calm * 4 + DotSky.dither(column, row) * 0.9)))
    }

    /// Dois braços em espiral, vistos de lado, girando devagar em volta de um miolo claro.
    private static func galaxy(_ dx: Double, _ dy: Double, radius: Double, _ t: Double) -> Double {
        let a = -0.32, u = dx * cos(a) + dy * sin(a), v = (dy * cos(a) - dx * sin(a)) * 2
        let d = (u * u + v * v).squareRoot() / radius
        guard d < 1.15 else { return 0 }
        let turn = 2 * atan2(v, u) - 6.5 * log(d + 0.07) - t * 0.05
        let arm = pow(0.5 + 0.5 * cos(turn), 2.2), dust = DotSky.noise(dx * 0.22, dy * 0.3 + 9)
        return exp(-d * d * 70) * 0.9 + arm * (1 - d / 1.15) * (0.25 + 0.75 * dust) * 0.95
    }

    /// Ondas saindo do pé do painel, cada vez mais fracas.
    private static func radar(_ dx: Double, _ dy: Double, reach: Double, _ t: Double) -> Double {
        let d = (dx * dx + dy * dy).squareRoot()
        guard d < reach else { return 0 }
        if d < 2.2 { return 1 }
        let wave = 0.5 + 0.5 * cos((d - t * 2.2) * 2 * .pi / 11)
        return pow(wave, 5) * pow(1 - d / reach, 1.3) * 0.95
    }

    /// Três fileiras de dunas no pé do painel: a crista acesa e a encosta apagando. `nil` acima delas.
    private static func dunes(_ x: Double, _ y: Double, _ h: Double, _ t: Double) -> Double? {
        for k in [2.0, 1, 0] {
            let f = 0.16 - k * 0.035, top = h * (0.72 + k * 0.09)
            let crest = top + (2.6 + k) * sin(x * f + k * 2.1 + t * (0.05 + k * 0.03)) + 1.5 * sin(x * f * 2.3 + k)
            if y >= crest { return max(0.06, 0.85 - (y - crest) * 0.11) * (0.65 + k * 0.17) }
        }
        return nil
    }

    /// Riscos partindo do centro, mais longos e rápidos na beirada.
    private static func warp(_ dx: Double, _ dy: Double, reach: Double, _ t: Double) -> Double {
        let d = (dx * dx + dy * dy).squareRoot(), lanes = 72.0
        guard d > 3 else { return 0 }
        let angle = (atan2(dy, dx) / (2 * .pi) + 0.5) * lanes, lane = Int(angle.rounded(.down)) % Int(lanes)
        // Cada faixa tem o seu ângulo; a distância até a reta dela deixa o risco com um ponto de largura.
        let center = 0.2 + 0.6 * DotSky.hash(lane, 3), off = abs(angle - angle.rounded(.down) - center) * 2 * .pi / lanes * d
        guard off < 0.62 else { return 0 }
        let p = (DotSky.hash(lane, 17) + t * (0.1 + 0.14 * DotSky.hash(lane, 29))).truncatingRemainder(dividingBy: 1)
        let head = p * p * reach * 1.2, tail = 3 + head * 0.22
        guard d <= head, d > head - tail else { return 0 }
        return (1 - (head - d) / tail) * min(1, 0.25 + d / reach)
    }

    /// Lua cheia com crateras, iluminada de cima à esquerda. 0 no halo, `nil` fora.
    private static func moon(_ dx: Double, _ dy: Double) -> Double? {
        let d2 = dx * dx + dy * dy
        guard d2 < 1 else { return d2 < 1.4 ? 0 : nil }
        let shade = max(0, -0.5 * dx - 0.5 * dy + 0.7 * (1 - d2).squareRoot())
        for (cx, cy, r) in [(-0.35, -0.3, 0.2), (0.22, -0.48, 0.13), (0.1, 0.12, 0.27), (-0.45, 0.35, 0.14), (0.5, 0.2, 0.12)] {
            let c = ((dx - cx) * (dx - cx) + (dy - cy) * (dy - cy)).squareRoot() / r
            if c < 1 { return shade * (c > 0.72 ? 1 : 0.3) }
        }
        return 0.1 + shade * 0.75
    }

    private static func meteors(_ x: Double, _ y: Double, _ w: Double, _ t: Double) -> Double {
        // 2 colunas para cada linha, como a estrela cadente do céu.
        let along = x * 0.894 + y * 0.447, across = y * 0.894 - x * 0.447, lane = Int((across / 5).rounded(.down))
        guard abs(across - (Double(lane) + 0.5) * 5) < 0.5 else { return 0 }
        let period = w * 1.8 + 20, head = (DotSky.hash(lane, 5) * period + t * (5 + 5 * DotSky.hash(lane, 8))).truncatingRemainder(dividingBy: period)
        let tail = 6 + 10 * DotSky.hash(lane, 13)
        guard along <= head, along > head - tail else { return 0 }
        return 1 - (head - along) / tail
    }

    private static func star(_ column: Int, _ row: Int, _ t: Double) -> Double {
        let h = DotSky.hash(column &+ 13, row &+ 29)
        guard h < 0.01 else { return 0 }
        let size = DotSky.hash(column &+ 91, row &- 37)
        return 0.2 + size * size * 0.5 + 0.14 * sin(t * (0.5 + size) + h * 4000)
    }
}
