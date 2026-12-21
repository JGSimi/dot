import Foundation
import simd

/// O brain como uma galáxia em 3D: cada pasta é uma estrela, cada nota um planeta em órbita dela e cada ligação [[...]] uma
/// rota entre planetas. Aqui fica só a conta (lugares, câmera e o quadro em pontos); quem mostra é `BrainGraphView`.
struct BrainGalaxy {
    typealias Vec = SIMD3<Double>
    typealias RGB = SIMD3<Float>

    struct Star {
        let id: String
        let color: RGB
        var center = Vec.zero
        /// Corpo da estrela, e o sistema inteiro (até a última órbita).
        var radius = 0.0, reach = 0.0
        var count = 0
        var lastRing = 0
        /// Plano das órbitas.
        var east = Vec(1, 0, 0), north = Vec(0, 0, 1)
    }

    struct Planet {
        let id: String
        let star: Int
        let slot: Int
        var degree = 0
        var radius = 0.0
        /// Quando a nota apareceu: ela cresce até o tamanho.
        var birth = -Double.infinity
        let seed: Int
        /// As notas mais ligadas ganham anel.
        var ringed: Bool { degree >= 4 }
    }

    /// Grão de poeira: some no conjunto, mas é o que dá profundidade quando a câmera anda.
    struct Grain { var at: Vec; var light: Float; var color: RGB }

    private(set) var stars: [Star] = []
    private(set) var planets: [Planet] = []
    private(set) var links: [(a: Int, b: Int)] = []
    private(set) var grains: [Grain] = []
    /// Raio do disco.
    private(set) var radius = 300.0

    init() {}

    /// `stars` na ordem do mapa; a de id vazio (notas soltas) é o miolo. Notas que já estavam no mapa não mudam de órbita.
    init(stars input: [(id: String, color: RGB)], notes: [(id: String, star: String)], links input2: [(String, String)],
         after old: BrainGalaxy = BrainGalaxy(), at t: Double = 0) {
        stars = input.map { Star(id: $0.id, color: $0.color) }
        let starIndex = Dictionary(stars.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let before = Dictionary(old.planets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var taken = Array(repeating: Set<Int>(), count: stars.count)
        var placed: [Planet] = [], fresh: [(id: String, star: Int)] = []
        for n in notes.sorted(by: { (Self.seed($0.id), $0.id) < (Self.seed($1.id), $1.id) }) {
            guard let s = starIndex[n.star] else { continue }
            if let o = before[n.id], old.stars[o.star].id == n.star {
                taken[s].insert(o.slot)
                placed.append(Planet(id: n.id, star: s, slot: o.slot, birth: o.birth, seed: o.seed))
            } else { fresh.append((n.id, s)) }
        }
        for n in fresh {
            var slot = 0
            while taken[n.star].contains(slot) { slot += 1 }
            taken[n.star].insert(slot)
            placed.append(Planet(id: n.id, star: n.star, slot: slot, birth: old.planets.isEmpty ? -.infinity : t, seed: Self.seed(n.id)))
        }
        planets = placed
        let index = Dictionary(planets.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        links = input2.compactMap { l in
            guard let a = index[l.0], let b = index[l.1], a != b else { return nil }
            return (a, b)
        }
        for l in links { planets[l.a].degree += 1; planets[l.b].degree += 1 }
        for i in planets.indices { planets[i].radius = 7.5 + min(6, Double(planets[i].degree) * 1.1) }
        arrange(taken.map { $0.max() })
        scatter()
    }

    // MARK: Lugares

    /// Número fixo de um nome (o `hashValue` do Swift muda a cada abertura).
    static func seed(_ s: String) -> Int {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Int(h & 0x7fffffff)
    }

    /// Órbita de cada vaga: 3 notas na primeira, 5 na segunda, 7 na terceira…
    static func orbit(_ slot: Int) -> (ring: Int, place: Int) {
        var ring = 0, left = slot
        while left >= 3 + ring * 2 { left -= 3 + ring * 2; ring += 1 }
        return (ring, left)
    }

    func orbitRadius(star: Int, ring: Int) -> Double { stars[star].radius + 31 + Double(ring) * 27 }

    private mutating func arrange(_ lastSlot: [Int?]) {
        for planet in planets { stars[planet.star].count += 1 }
        for i in stars.indices {
            let count = stars[i].count, h = Self.seed(stars[i].id + "/plano")
            stars[i].lastRing = Self.orbit(lastSlot[i] ?? 0).ring
            stars[i].radius = count == 0 ? 13 : 15 + min(9, 2.4 * Double(count).squareRoot())
            stars[i].reach = lastSlot[i].map { orbitRadius(star: i, ring: Self.orbit($0).ring) + 13 } ?? stars[i].radius + 16
            // Cada sistema com a sua inclinação.
            let lean = 0.12 + 0.3 * DotSky.hash(h, 1), turn = 2 * .pi * DotSky.hash(h, 2)
            let up = Vec(sin(lean) * cos(turn), cos(lean), sin(lean) * sin(turn))
            stars[i].east = normalize(cross(up, Vec(0, 0, 1)))
            stars[i].north = cross(stars[i].east, up)
        }
        // As pastas em volta do miolo, cada uma com espaço para o seu sistema. Com poucas, um anel; com muitas, anéis
        // concêntricos: cada um leva as que cabem nele, e o universo cresce para fora sem esvaziar o meio.
        let core = stars.firstIndex { $0.id.isEmpty }, around = stars.indices.filter { $0 != core }
        let gap = 34.0, widest = around.map { stars[$0].reach }.max() ?? 60
        let first = (core.map { stars[$0].reach } ?? 30) + widest + gap
        var rings: [[Int]] = [], left = around[...]
        while !left.isEmpty {
            let floor = first + Double(rings.count) * (widest * 2 + gap * 1.5)
            var ring: [Int] = [], used = 0.0
            // Folga de 15% na volta: nos anéis cheios, a corda entre vizinhas fica perto do arco.
            while let i = left.first, ring.isEmpty || used + stars[i].reach * 2 + gap <= 2 * .pi * floor * 0.85 {
                used += stars[i].reach * 2 + gap; ring.append(i); left.removeFirst()
            }
            rings.append(ring)
        }
        var outer = first
        for (r, ring) in rings.enumerated() {
            let total = ring.reduce(0) { $0 + stars[$1].reach * 2 + gap }
            let at = max(total / (2 * .pi), first + Double(r) * (widest * 2 + gap * 1.5), r == 0 ? 0 : outer + widest * 2 + gap * 1.5)
            var angle = -0.9 + Double(r) * 0.7
            for (k, i) in ring.enumerated() {
                let span = (stars[i].reach * 2 + gap) / total * 2 * .pi, a = angle + span / 2
                let lift = (k % 2 == 0 ? 1.0 : -1) * first * (0.1 + 0.12 * DotSky.hash(Self.seed(stars[i].id), 3))
                stars[i].center = around.count == 1 && core == nil ? .zero : Vec(cos(a) * at, lift, sin(a) * at)
                angle += span
            }
            outer = at
        }
        radius = around.isEmpty ? 200 : outer + widest
    }

    /// Nota em órbita no instante `t`. As de dentro andam mais depressa.
    func position(_ i: Int, at t: Double) -> Vec {
        let p = planets[i], s = stars[p.star], o = Self.orbit(p.slot), r = orbitRadius(star: p.star, ring: o.ring)
        // O ângulo de ouro espalha as notas da órbita seja qual for o número delas.
        let a = Double(o.place) * 2.399963 + Double(o.ring) * 1.1 + t * 0.9 / r
        return s.center + r * (cos(a) * s.east + sin(a) * s.north)
    }

    /// Câmera a `distance` da nota, com nada entre as duas. De preferência de lado para a estrela: metade da nota acesa.
    func view(of i: Int, at t: Double, distance: Double) -> GalaxyCamera {
        let at = position(i, at: t), out = at - stars[planets[i].star].center, side = atan2(out.x, out.z)
        let others = stars.map { ($0.center, $0.radius) } + planets.indices.filter { $0 != i }.map { (position($0, at: t), planets[$0].radius) }
        var best = GalaxyCamera(), room = -Double.infinity
        for pitch in [0.34, 0.6, 0.1, 0.9] {
            for turn in [1.4, -1.4, 1.1, -1.1, 1.8, -1.8, 0.7, -0.7, 2.3, -2.3] {
                let c = GalaxyCamera(target: at, yaw: side + turn, pitch: pitch, distance: distance), back = -c.forward
                // Folga do corpo mais perto da linha de visão.
                let free = others.map { body in
                    let k = min(distance, max(0, dot(body.0 - at, back)))
                    return length(body.0 - at - back * k) - body.1 - planets[i].radius * (1 - k / distance)
                }.min() ?? .infinity
                if free > 6 { return c }
                if free > room { room = free; best = c }
            }
        }
        return best
    }

    /// Poeira da galáxia (dois braços em espiral, cinza) e a nuvem de cada sistema, na cor da pasta.
    private mutating func scatter() {
        func random(_ i: Int, _ k: Int) -> Double { DotSky.hash(i &* 7 &+ 3, k &* 131 &+ 11) }
        func bell(_ i: Int, _ k: Int) -> Double { random(i, k) + random(i, k + 1) + random(i, k + 2) - 1.5 }
        let reach = radius * 1.45
        for i in 0..<16_000 {
            let d = pow(random(i, 1), 0.75), arm = random(i, 2) < 0.5 ? 0 : Double.pi
            let a = arm + 2.7 * log(d + 0.12) + bell(i, 3) * (0.5 + 0.35 * d)
            let at = Vec(cos(a) * d * reach, bell(i, 6) * reach * 0.055 * (1.4 - d), sin(a) * d * reach)
            guard DotSky.noise(at.x * 0.016 + 50, at.z * 0.016 + 50) > 0.36 else { continue }
            grains.append(Grain(at: at, light: Float((1.05 - d) * (0.5 + 0.8 * random(i, 9)))  , color: RGB(repeating: 0.66)))
        }
        // Miolo claro.
        for i in 0..<700 {
            let r = radius * 0.1, at = Vec(bell(i, 20) * r, bell(i, 23) * r * 0.6, bell(i, 26) * r)
            grains.append(Grain(at: at, light: 0.8, color: RGB(0.86, 0.83, 0.78)))
        }
        for (k, s) in stars.enumerated() where s.count > 0 && !s.id.isEmpty {
            for i in 0..<2600 {
                let n = i + (k + 1) * 10_007
                let x = bell(n, 30) * 1.15, z = bell(n, 33) * 1.15, y = bell(n, 36) * 0.4
                let at = s.center + s.reach * (x * s.east + z * s.north + y * cross(s.north, s.east))
                guard DotSky.noise(at.x * 0.03 + 90, at.z * 0.03 + at.y * 0.03 + 90) > 0.42 else { continue }
                grains.append(Grain(at: at, light: 0.75, color: s.color))
            }
        }
    }
}

/// Câmera em volta de um ponto.
struct GalaxyCamera: Equatable {
    var target = SIMD3<Double>.zero
    var yaw = 0.5, pitch = 0.6, distance = 900.0

    static let pitchRange = -1.45...1.45

    var forward: SIMD3<Double> { -SIMD3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw)) }
    var right: SIMD3<Double> { SIMD3(cos(yaw), 0, -sin(yaw)) }
    var up: SIMD3<Double> { cross(right, forward) }
}

/// Da galáxia para a tela, em pontos. O centro da imagem é o da área livre, não o da vista.
struct GalaxyLens {
    let camera: GalaxyCamera
    let center: CGPoint
    let focal: Double
    private let eye, f, r, u: SIMD3<Double>
    static let near = 6.0

    init(_ camera: GalaxyCamera, center: CGPoint, focal: Double) {
        self.camera = camera; self.center = center; self.focal = focal
        f = camera.forward; r = camera.right; u = camera.up
        eye = camera.target - f * camera.distance
    }

    struct Spot { var x, y, z: Double }

    /// `nil` atrás da câmera.
    @inline(__always) func project(_ p: SIMD3<Double>) -> Spot? {
        let v = p - eye, z = dot(v, f)
        guard z > Self.near else { return nil }
        return Spot(x: Double(center.x) + focal * dot(v, r) / z, y: Double(center.y) - focal * dot(v, u) / z, z: z)
    }

    /// Da tela (x à direita, y para baixo, z para quem olha) para o espaço.
    @inline(__always) func world(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> { x * r - y * u - z * f }
}

/// O quadro: uma grade de pontos com tamanho e cor, como a tela de um terminal.
final class GalaxyFrame {
    typealias Vec = SIMD3<Double>
    typealias RGB = SIMD3<Float>

    /// A grade do brain é mais fina que a do céu, para um planeta pequeno ainda ter desenho.
    static let cell = 5.0

    private(set) var columns = 0, rows = 0
    /// Tamanho (0 a 4, a escala do `DotSky`) e cor de cada ponto.
    private(set) var levels: [UInt8] = []
    private(set) var colors: [RGB] = []
    private var depth: [Float] = []
    private var dust: [SIMD4<Float>] = []
    private var light: [Float] = []

    struct Body: Equatable {
        enum Kind: Equatable { case star(Int), planet(Int) }
        let kind: Kind
        let x, y, radius, z: Double
        /// Até onde o desenho vai, com o anel.
        var reach: Double
    }
    /// Estrelas e planetas na tela, para clique e nomes.
    private(set) var bodies: [Body] = []

    struct Look {
        /// Nota em foco: as rotas dela acendem.
        var focus: Int?
        /// Notas e estrelas apagadas (busca, ou o resto quando o mouse está numa nota).
        var dim: (Int) -> Bool = { _ in false }
        var dimStar: (Int) -> Bool = { _ in false }
        var selected: Int?
        var hoveredStar: Int?
        /// Onde há nomes, em pontos: a poeira apaga atrás deles.
        var quiet: [CGRect] = []
        var trail = MeteorTrail()
    }

    /// `t` move o brilho e as luzes; `orbit`, as notas em volta das estrelas (para quando o mouse vai escolher uma).
    func render(_ g: BrainGalaxy, lens: GalaxyLens, size: CGSize, at t: Double, orbit: Double? = nil, look: Look = Look()) {
        columns = max(1, Int((size.width / Self.cell).rounded(.up))); rows = max(1, Int((size.height / Self.cell).rounded(.up)))
        let n = columns * rows
        if levels.count != n {
            levels = Array(repeating: 0, count: n); colors = Array(repeating: .zero, count: n)
            depth = Array(repeating: .infinity, count: n); dust = Array(repeating: .zero, count: n); light = Array(repeating: 0, count: n)
        } else {
            // Um acesso exclusivo por vetor, em vez de três por célula.
            depth.withUnsafeMutableBufferPointer { $0.update(repeating: .infinity) }
            dust.withUnsafeMutableBufferPointer { $0.update(repeating: .zero) }
            light.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
        }
        bodies.removeAll(keepingCapacity: true)
        sky(lens, t)
        dust.withUnsafeMutableBufferPointer { cells in
            for p in g.grains {
                guard let s = lens.project(p.at), let c = index(s.x, s.y) else { continue }
                let w = p.light * Float(min(0.5, 230 / s.z) * min(1, (s.z - GalaxyLens.near) / 60))
                cells[c] += SIMD4(p.color * w, w)
            }
        }
        let spots = g.planets.indices.map { g.position($0, at: orbit ?? t) }
        // De trás para a frente: a folga escura de cada corpo apaga o que ficou atrás.
        let forward = lens.camera.forward
        let far = { (at: Vec) in dot(at - lens.camera.target, forward) }
        let order = g.stars.indices.map { (Body.Kind.star($0), far(g.stars[$0].center)) } + spots.indices.map { (.planet($0), far(spots[$0])) }
        for (kind, _) in order.sorted(by: { $0.1 > $1.1 }) {
            switch kind {
            case .star(let i): star(g.stars[i], i, lens, t, dim: look.dimStar(i), lit: look.hoveredStar == i)
            case .planet(let i): planet(g, i, spots[i], lens, t, dim: look.dim(i), selected: look.selected == i)
            }
        }
        orbits(g, lens, look)
        for (k, l) in g.links.enumerated() {
            let active = look.focus != nil && (l.a == look.focus || l.b == look.focus)
            route(spots[l.a], spots[l.b], lens, t, k, active: active, faded: !active && (look.dim(l.a) || look.dim(l.b)))
        }
        Self.finish(look, columns: columns, rows: rows, depth: depth, dust: &dust,
                    light: &light, colors: &colors, levels: &levels)
    }

    // MARK: Fundo

    /// Estrelas muito longe: só giram com a câmera.
    private static let backdrop: [(Vec, Double)] = (0..<900).map { i in
        let y = DotSky.hash(i, 401) * 2 - 1, a = DotSky.hash(i, 402) * 2 * .pi, r = (1 - y * y).squareRoot()
        return (Vec(cos(a) * r, y, sin(a) * r) * 50_000, DotSky.hash(i, 403))
    }

    private func sky(_ lens: GalaxyLens, _ t: Double) {
        for (i, point) in Self.backdrop.enumerated() {
            let far = lens.camera.target + point.0
            guard let s = lens.project(far), let c = index(s.x, s.y) else { continue }
            let size = point.1
            dust[c] = SIMD4(0.8, 0.8, 0.8, 1) * Float(0.2 + size * size * 0.5 + 0.12 * sin(t * (0.5 + size) + Double(i)))
        }
    }

    // MARK: Corpos

    private func star(_ s: BrainGalaxy.Star, _ i: Int, _ lens: GalaxyLens, _ t: Double, dim: Bool, lit: Bool) {
        guard let p = lens.project(s.center) else { return }
        let r = s.radius * lens.focal / p.z, hollow = s.count == 0
        bodies.append(Body(kind: .star(i), x: p.x, y: p.y, radius: r, z: p.z, reach: r))
        let glow = hollow ? 1.25 : 2.3, fade: Float = dim ? 0.35 : 1
        each(p.x, p.y, r * glow) { c, dx, dy in
            let x = dx * glow, y = dy * glow, d2 = x * x + y * y
            if d2 < 1 {
                let rim = 1 - d2.squareRoot() < Self.cell / r
                if hollow {
                    if rim { put(c, p.z, 0.5, s.color * fade) } else { hush(c, p.z) }
                    return
                }
                let z = (1 - d2).squareRoot(), n = lens.world(x, y, z)
                let boil = DotSky.noise(n.x * 3.2 + t * 0.12 + Double(i) * 9, n.y * 3.2 - t * 0.07) * 0.6
                    + DotSky.noise(n.z * 5 + 30, n.y * 5 + t * 0.15) * 0.4
                let heat = Float(min(1, z * 0.75 + boil * 0.3))
                put(c, p.z - s.radius * z, 0.34 + 0.8 * boil + 0.22 * z + (lit ? 0.15 : 0), mix(s.color, RGB(1, 0.98, 0.94), heat * 0.55) * fade)
            } else if !hollow {
                // Coroa: raios que ondulam.
                let d = d2.squareRoot(), a = atan2(y, x)
                let ray = 0.35 + 0.9 * DotSky.noise(cos(a) * 3 + 20 + Double(i) * 5, sin(a) * 3 + 20 + t * 0.1)
                let w = Float(pow(max(0, 1 - (d - 1) / (glow - 1)), 1.8) * ray * (lit ? 1.1 : 0.8)) * fade
                dust[c] += SIMD4(s.color * w, w)
            }
        }
    }

    private func planet(_ g: BrainGalaxy, _ i: Int, _ at: Vec, _ lens: GalaxyLens, _ t: Double, dim: Bool, selected: Bool) {
        let planet = g.planets[i], star = g.stars[planet.star]
        guard let p = lens.project(at) else { return }
        let age = max(0, min(1, (t - planet.birth) / 0.9)), size = planet.radius * (1 - pow(1 - age, 3))
        let r = max(Self.cell * 0.75, size * lens.focal / p.z)
        bodies.append(Body(kind: .planet(i), x: p.x, y: p.y, radius: r, z: p.z, reach: planet.ringed ? r * 1.75 : r))
        // Luz da própria estrela, com um pouco de quem olha: o lado escuro ainda se lê.
        let sun = normalize(normalize(star.center - at) - lens.camera.forward * 0.6)
        let kind = planet.seed % 4, tilt = Double(planet.seed % 100) / 100 - 0.5, spin = t * 0.12 + Double(planet.seed % 628) / 100
        let o = Double(planet.seed % 97), fade: Float = dim ? 0.3 : 1
        let tone = mix(star.color, RGB(repeating: 1), Float(planet.seed % 31) / 31 * 0.22)
        let bright = mix(tone, RGB(repeating: 1), 0.5)
        let ct = cos(tilt), st = sin(tilt), cs = cos(spin), ss = sin(spin)
        each(p.x, p.y, r + Self.cell * 1.1) { c, ex, ey in
            let k = (r + Self.cell * 1.1) / r, x = ex * k, y = ey * k, d2 = x * x + y * y
            // Folga escura em volta, para a silhueta ler sobre a poeira.
            guard d2 < 1 else { hush(c, p.z); return }
            let z = (1 - d2).squareRoot(), n = lens.world(x, y, z)
            let shade = max(0, dot(n, sun))
            // Gira em volta do próprio eixo, um pouco inclinado.
            let ny = n.y * ct - n.x * st, nx0 = n.x * ct + n.y * st
            let nx = nx0 * cs + n.z * ss, nz = n.z * cs - nx0 * ss
            func rough(_ f: Double) -> Double {
                (DotSky.noise(nx * f + o, ny * f + o) + DotSky.noise(nz * f + o + 40, ny * f + nx * f * 0.5 + 40)) / 2
            }
            let ground: Double
            switch kind {
            case 0: ground = 0.5 + 0.5 * sin(ny * 9 + rough(2) * 2.5)                          // gigante gasoso, em faixas
            case 1: ground = rough(2.2) > 0.5 ? 1 : 0.18                                       // mares e continentes
            case 2: ground = max(0, min(1, (rough(3.4) - 0.3) * 2.2))                          // rocha
            default: ground = abs(ny) > 0.62 ? 1 : 0.25 + 0.5 * rough(2.6)                     // calotas de gelo
            }
            put(c, p.z - planet.radius * z, 0.3 + shade * (0.34 + 0.7 * ground), mix(tone, bright, Float(ground * shade)) * fade)
        }
        if planet.ringed { ring(at, size, lens, tone * fade, t, planet.seed) }
        if selected {
            // Mira: um anel de pontos claros em volta.
            let reach = r * (planet.ringed ? 2 : 1) + 9, steps = max(12, Int(2 * .pi * reach / (Self.cell * 2)))
            for k in 0..<steps {
                let a = Double(k) / Double(steps) * 2 * .pi + t * 0.3
                if let c = index(p.x + cos(a) * reach, p.y + sin(a) * reach) { put(c, p.z - planet.radius * 2, 0.6, RGB(repeating: 1)) }
            }
        }
    }

    private func ring(_ at: Vec, _ size: Double, _ lens: GalaxyLens, _ color: RGB, _ t: Double, _ seed: Int) {
        guard let p = lens.project(at) else { return }
        let lean = 0.1 + 0.4 * DotSky.hash(seed, 5), turn = 2 * .pi * DotSky.hash(seed, 6)
        let up = Vec(sin(lean) * cos(turn), cos(lean), sin(lean) * sin(turn)), e = normalize(cross(up, Vec(0, 0, 1))), n = cross(e, up)
        let scale = lens.focal / p.z, bands = max(1, Int(0.6 * size * scale / Self.cell) + 1)
        for b in 0..<bands {
            let r = size * (1.5 + 0.5 * (bands == 1 ? 0.5 : Double(b) / Double(bands - 1)))
            let steps = max(16, min(900, Int(2 * .pi * r * scale / (Self.cell * 0.8))))
            for k in 0..<steps {
                let a = Double(k) / Double(steps) * 2 * .pi
                guard let s = lens.project(at + r * (cos(a) * e + sin(a) * n)), let c = index(s.x, s.y) else { continue }
                let turn = a - t * 0.2
                put(c, s.z, 0.5 + 0.24 * sin(turn * 5) * sin(turn * 3 + Double(b)), mix(color, RGB(repeating: 1), 0.25))
            }
        }
    }

    // MARK: Linhas

    private func orbits(_ g: BrainGalaxy, _ lens: GalaxyLens, _ look: Look) {
        for (i, s) in g.stars.enumerated() where s.count > 0 {
            guard let m = lens.project(s.center) else { continue }
            for ring in 0...s.lastRing {
                let r = g.orbitRadius(star: i, ring: ring)
                let steps = max(24, min(700, Int(2 * .pi * r * lens.focal / m.z / (Self.cell * 2))))
                let lit = look.hoveredStar == i
                for k in 0..<steps {
                    let a = Double(k) / Double(steps) * 2 * .pi
                    guard let p = lens.project(s.center + r * (cos(a) * s.east + sin(a) * s.north)), let c = index(p.x, p.y) else { continue }
                    line(c, p.z, lit ? 0.6 : 0.45, s.color * (lit ? 1 : 0.75))
                }
            }
        }
    }

    /// Rota de uma ligação: um arco pontilhado, com uma luz que vai e vem.
    private func route(_ a: Vec, _ b: Vec, _ lens: GalaxyLens, _ t: Double, _ k: Int, active: Bool, faded: Bool) {
        let span = length(b - a), top = (a + b) / 2 + Vec(0, span * 0.28, 0)
        guard let pa = lens.project(a), let pb = lens.project(b) else { return }
        let pixels = hypot(pa.x - pb.x, pa.y - pb.y) * 1.15
        let steps = max(6, min(900, Int(pixels / (Self.cell * (active ? 1.4 : 2)))))
        let pulse = (t * (active ? 0.35 : 0.09) + DotSky.hash(k, 77)).truncatingRemainder(dividingBy: 1)
        for i in 1..<steps {
            let u = Double(i) / Double(steps), at = (1 - u) * (1 - u) * a + 2 * u * (1 - u) * top + u * u * b
            guard let p = lens.project(at), let c = index(p.x, p.y) else { continue }
            let near = max(0, 1 - abs(u - pulse) * span / 14)
            if faded { line(c, p.z, 0.26, RGB(repeating: 0.3)) } else {
                line(c, p.z, (active ? 0.62 : 0.3) + near * 0.4, RGB(repeating: Float(active ? 1 : 0.62 + near * 0.38)))
            }
        }
    }

    // MARK: Grade

    @inline(__always) private func index(_ x: Double, _ y: Double) -> Int? {
        guard x >= 0, y >= 0 else { return nil }
        let c = x / Self.cell, r = y / Self.cell
        guard c < Double(columns), r < Double(rows) else { return nil }
        return Int(r) * columns + Int(c)
    }

    /// Células a até `r` pontos de (x, y), com a distância em raios.
    private func each(_ x: Double, _ y: Double, _ r: Double, _ body: (Int, Double, Double) -> Void) {
        let cell = Self.cell
        guard x + r > 0, y + r > 0, x - r < Double(columns) * cell, y - r < Double(rows) * cell else { return }
        let c0 = max(0, Int((x - r) / cell)), c1 = min(columns - 1, Int((x + r) / cell))
        let r0 = max(0, Int((y - r) / cell)), r1 = min(rows - 1, Int((y + r) / cell))
        guard c0 <= c1, r0 <= r1 else { return }
        for row in r0...r1 {
            let dy = ((Double(row) + 0.5) * cell - y) / r
            for column in c0...c1 {
                let dx = ((Double(column) + 0.5) * cell - x) / r
                if dx * dx + dy * dy < 1 { body(row * columns + column, dx, dy) }
            }
        }
    }

    /// Ponto de um corpo: cobre o que está atrás, mesmo apagado.
    @inline(__always) private func put(_ c: Int, _ z: Double, _ l: Double, _ color: RGB) {
        guard Float(z) < depth[c] else { return }
        depth[c] = Float(z); light[c] = Float(l); colors[c] = color
    }

    /// Folga em volta de um corpo: apaga a poeira e os corpos de trás.
    @inline(__always) private func hush(_ c: Int, _ z: Double) {
        dust[c] *= 0.2
        if depth[c] > Float(z), depth[c] < .infinity { light[c] = 0 }
    }

    /// Ponto de uma linha: passa por trás dos corpos e não tapa uma linha mais forte.
    @inline(__always) private func line(_ c: Int, _ z: Double, _ l: Double, _ color: RGB) {
        guard Float(z) < depth[c], Float(l) > light[c] else { return }
        light[c] = Float(l); colors[c] = color
    }

    private static func finish(_ look: Look, columns: Int, rows: Int, depth: [Float], dust: inout [SIMD4<Float>],
                               light: inout [Float], colors: inout [RGB], levels: inout [UInt8]) {
        for r in look.quiet {
            let x0 = max(0, Int(r.minX / Self.cell)), x1 = min(columns - 1, Int(r.maxX / Self.cell))
            let y0 = max(0, Int(r.minY / Self.cell)), y1 = min(rows - 1, Int(r.maxY / Self.cell))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                for x in x0...x1 {
                    let c = y * columns + x
                    dust[c] *= 0.12
                    if depth[c] == .infinity { light[c] *= 0.4 }
                }
            }
        }
        for row in 0..<rows {
            for column in 0..<columns {
                let c = row * columns + column
                var l = light[c]
                if l == 0, depth[c] == .infinity {
                    let d = dust[c]
                    if d.w > 0.02 {
                        l = min(0.8, d.w)
                        colors[c] = RGB(d.x, d.y, d.z) / d.w * (0.42 + 0.4 * l)
                    }
                }
                levels[c] = l <= 0 ? 0 : UInt8(min(4, max(0, Int(l * 4 + Float(DotSky.dither(column, row)) * 0.9))))
            }
        }
        // O rastro só pode mudar células acesas pelo mouse. Mantém a precedência dos corpos e das linhas.
        for cell in look.trail.heat.keys where cell.column >= 0 && cell.column < columns && cell.row >= 0 && cell.row < rows {
            let c = cell.row * columns + cell.column
            guard light[c] == 0, depth[c] == .infinity else { continue }
            let spark = look.trail.level(cell)
            if spark > 0 { levels[c] = UInt8(spark); colors[c] = RGB(repeating: 0.5) }
        }
    }

    @inline(__always) private func mix(_ a: RGB, _ b: RGB, _ k: Float) -> RGB { a + (b - a) * max(0, min(1, k)) }
}

extension GalaxyCamera {
    /// Mesmo ângulo, na distância em que todas as esferas cabem na área (em pontos), centradas.
    func fitting(_ spheres: [(center: SIMD3<Double>, radius: Double)], in area: CGSize, focal: Double) -> GalaxyCamera {
        guard !spheres.isEmpty, area.width > 0, area.height > 0 else { return self }
        var cam = self
        cam.target = spheres.reduce(.zero) { $0 + $1.center } / Double(spheres.count)
        cam.distance = 4000
        for _ in 0..<12 {
            let lens = GalaxyLens(cam, center: .zero, focal: focal)
            var lo = SIMD2(Double.infinity, .infinity), hi = -lo
            for s in spheres {
                guard let p = lens.project(s.center) else { continue }
                let r = s.radius * focal / p.z
                lo = min(lo, SIMD2(p.x - r, p.y - r)); hi = max(hi, SIMD2(p.x + r, p.y + r))
            }
            guard lo.x < hi.x else { break }
            let mid = (lo + hi) / 2, scale = cam.distance / focal
            cam.target += cam.right * mid.x * scale - cam.up * mid.y * scale
            let k = max((hi.x - lo.x) / Double(area.width), (hi.y - lo.y) / Double(area.height))
            cam.distance = max(40, cam.distance * k)
        }
        return cam
    }
}
