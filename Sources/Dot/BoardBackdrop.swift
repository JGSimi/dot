import AppKit
import IOSurface

/// Fundo da lousa: uma carta celeste riscada a giz. O papel é uma grade de pontos com o pó de um apagador passado na
/// diagonal; em volta do zero, órbitas pontilhadas e planetas apagados. Conta pura da câmera, sem tempo: só muda quando
/// ela muda. Cada órbita tem o dobro do raio da anterior e a grade dobra de passo a cada dobro de zoom, com os pontos do
/// meio sumindo antes da troca: em qualquer zoom a tela tem a mesma densidade, e nada pula.
struct BoardChart {
    struct Dot { var x, y, diameter, alpha: Double }

    /// Canto da vista em pontos da lousa, escala e tamanho em pontos da tela.
    var origin: CGPoint
    var zoom: Double
    var size: CGSize

    static let step = 24.0
    /// Distância na tela entre os pontos que ficam: de `closest` ao dobro.
    static let closest = 14.0
    private static let firstOrbit = 320.0
    private static let tau = 2 * Double.pi

    private struct Planet { var x, y, radius, light: Double; var ringed: Bool }

    static func smooth(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * (3 - 2 * t) }

    /// Passo da grade em pontos da lousa e quanto aparecem os pontos ímpares, que somem na próxima troca.
    static func grid(base: Double, zoom: Double, closest: Double) -> (level: Int, step: Double, odd: Double) {
        let level = Int((log2(closest / (base * zoom))).rounded(.up))
        let step = base * exp2(Double(level))
        return (level, step, smooth((step * zoom / closest - 1) / 0.64))
    }

    func dots() -> [Dot] {
        var out: [Dot] = []
        out.reserveCapacity(9000)
        let w = Double(size.width), h = Double(size.height)
        guard w > 0, h > 0, zoom > 0, zoom.isFinite else { return out }
        let cx = -Double(origin.x) * zoom, cy = -Double(origin.y) * zoom  // o zero da lousa, na tela
        let near = hypot(max(0, -cx, cx - w), max(0, -cy, cy - h))
        let far = hypot(max(cx, w - cx), max(cy, h - cy))

        var orbits: [(radius: Double, light: Double)] = [], planets: [Planet] = []
        let first = Int(log2(max(40, near / 1.2) / (Self.firstOrbit * zoom)).rounded(.up))
        var k = first
        while true {
            let r = Self.firstOrbit * exp2(Double(k)) * zoom
            guard r * 0.8 < far else { break }
            // As de dentro apagam ao encolher, antes de virar um borrão no centro.
            let light = Self.smooth((r - 40) / 140)
            if r >= near, r <= far { orbits.append((r, light)) }
            let turn = [0.95, 0.36, 2.5, 5.2, 3.9][((k % 5) + 5) % 5], ringed = ((k % 5) + 5) % 5 == 1
            let p = Planet(x: cx + cos(turn) * r, y: cy + sin(turn) * r, radius: r * (ringed ? 0.055 : 0.06), light: light, ringed: ringed)
            let reach = p.radius * 2.1
            if p.x > -reach, p.x < w + reach, p.y > -reach, p.y < h + reach { planets.append(p) }
            k += 1
        }

        /// 0 em cima de um planeta ou do halo dele, 1 longe.
        func clear(_ x: Double, _ y: Double) -> Double {
            var out = 1.0
            for p in planets {
                let d = hypot(x - p.x, y - p.y) / p.radius, edge = p.ringed ? 2.15 : 1.35
                if d < edge + 0.4 { out = min(out, 1 - p.light * (1 - Self.smooth((d - edge) / 0.4))) }
            }
            return out
        }

        // Papel.
        let (level, step, odd) = Self.grid(base: Self.step, zoom: zoom, closest: Self.closest)
        let pitch = step * zoom
        let i0 = Int((-cx / pitch).rounded(.down)), i1 = Int(((w - cx) / pitch).rounded(.up))
        let j0 = Int((-cy / pitch).rounded(.down)), j1 = Int(((h - cy) / pitch).rounded(.up))
        let octave = log2(zoom), n = octave.rounded(.down), blend = octave - n
        for j in j0...j1 {
            let y = cy + Double(j) * pitch
            for i in i0...i1 {
                let shown = (i | j) & 1 == 0 ? 1 : odd
                guard shown > 0.02 else { continue }
                let x = cx + Double(i) * pitch
                var light = 0.05 + 0.18 * chalk(x, y, n, blend)
                var d = 1.6
                if Self.isStar(i, j, level) { light += 0.16; d = 2.6 }
                for o in orbits {
                    let off = abs(hypot(x - cx, y - cy) - o.radius)
                    if off < 6 { light *= 1 - o.light * (1 - off / 6) }
                }
                light *= shown * clear(x, y)
                if light > 0.008 { out.append(Dot(x: x, y: y, diameter: d, alpha: light)) }
            }
        }

        // Órbitas: só o arco que passa pela vista.
        let inside = near == 0
        let middle = atan2(h / 2 - cy, w / 2 - cx)
        var low = -Double.pi, high = Double.pi
        if !inside {
            let turns = [(0, 0), (w, 0), (0, h), (w, h)].map { (x: Double, y: Double) -> Double in
                var a = atan2(y - cy, x - cx) - middle
                if a > .pi { a -= Self.tau } else if a < -.pi { a += Self.tau }
                return a
            }
            low = turns.min()!; high = turns.max()!
        }
        // O traço some um pouco antes do planeta, pela folga de `clear`.
        for o in orbits where o.light > 0 {
            let count = 64 * exp2((log2(Self.tau * o.radius / 7 / 64)).rounded(.down))
            let odd = Self.smooth((Self.tau * o.radius / count / 7 - 1) / 0.64)
            let start = Int(((middle + low) / Self.tau * count).rounded(.down)), end = Int(((middle + high) / Self.tau * count).rounded(.up))
            for i in start..<max(start + 1, end) {
                let shown = i & 1 == 0 ? 1 : odd
                guard shown > 0.02 else { continue }
                let a = Double(i) / count * Self.tau, x = cx + cos(a) * o.radius, y = cy + sin(a) * o.radius
                guard x > -3, y > -3, x < w + 3, y < h + 3 else { continue }
                let light = 0.2 * o.light * shown * clear(x, y)
                if light > 0.008 { out.append(Dot(x: x, y: y, diameter: 1.8, alpha: light)) }
            }
        }

        // Planetas: esferas na mesma luz do Saturno do céu, numa grade presa ao centro delas.
        for p in planets where p.light > 0 {
            // 8,3 e não 8: nenhum ponto cai bem na borda, onde o arredondamento o faria piscar.
            let (_, cell, odd) = Self.grid(base: p.radius / zoom / 8.3, zoom: zoom, closest: 3.4)
            let c = cell * zoom, reach = p.radius * (p.ringed ? 2.1 : 1)
            let a0 = Int((max(-reach, -p.x) / c).rounded(.up)), a1 = Int((min(reach, w - p.x) / c).rounded(.down))
            let b0 = Int((max(-reach, -p.y) / c).rounded(.up)), b1 = Int((min(reach, h - p.y) / c).rounded(.down))
            guard a0 <= a1, b0 <= b1 else { continue }
            for b in b0...b1 {
                for a in a0...a1 {
                    let shown = (a | b) & 1 == 0 ? 1 : odd
                    guard shown > 0.02 else { continue }
                    let dx = Double(a) * c / p.radius, dy = Double(b) * c / p.radius
                    let shade: Double
                    if p.ringed { shade = DotSky.saturn(dx, dy, at: 0) ?? 0 } else {
                        let d2 = dx * dx + dy * dy
                        guard d2 < 1 else { continue }
                        shade = 0.12 + 0.88 * max(0, -0.5 * dx - 0.55 * dy + 0.67 * (1 - d2).squareRoot())
                    }
                    let light = shade * p.light * shown * 0.3
                    if light > 0.008 { out.append(Dot(x: p.x + Double(a) * c, y: p.y + Double(b) * c, diameter: 1 + 1.8 * shade, alpha: light)) }
                }
            }
        }
        return out
    }

    /// Pó de giz (0 a 1) esticado na diagonal do apagador, preso ao papel. As manchas têm sempre o mesmo tamanho na tela:
    /// entre um dobro de zoom e outro, as grandes dão lugar às menores.
    private func chalk(_ x: Double, _ y: Double, _ n: Double, _ blend: Double) -> Double {
        let wx = Double(origin.x) + x / zoom, wy = Double(origin.y) + y / zoom
        let u = (wx * 0.88 + wy * -0.47) / 620, v = (wx * 0.47 + wy * 0.88) / 170
        let s = exp2(n)
        let big = blend < 1 ? DotSky.noise(u * s, v * s) : 0, small = blend > 0 ? DotSky.noise(u * s * 2, v * s * 2) : 0
        return Self.smooth((big * (1 - blend) + small * blend - 0.25) / 0.55)
    }

    /// Uns poucos pontos do papel são estrelas. A conta usa o nível mais grosso em que o ponto existe, para a mesma
    /// estrela continuar acesa quando a grade muda de passo.
    static func isStar(_ i: Int, _ j: Int, _ level: Int) -> Bool {
        guard i != 0 || j != 0 else { return false }
        let shift = (i | j).trailingZeroBitCount
        return DotSky.hash((i >> shift) &+ (level + shift) &* 7919, j >> shift) < 0.02
    }
}

/// Pinta a carta num `IOSurface`, só quando a câmera ou o tamanho mudam. Sem relógio: parada, não gasta nada.
final class BoardBackdrop: NSView {
    private(set) var chart = BoardChart(origin: .zero, zoom: 1, size: .zero)

    private struct Screen { let surface: IOSurface; var used: [Int32] = [] }
    /// Três telas em rodízio, para não escrever na que a placa de vídeo está lendo. Limpa só os pixels que acendeu.
    private var screens: [Screen] = []
    private var turn = 0
    private var trim: DispatchWorkItem?
    private static let shades: [UInt32] = {
        let bg = Theme.canvas.usingColorSpace(.sRGB)!
        let c = [bg.redComponent, bg.greenComponent, bg.blueComponent].map(Double.init)
        return (0...255).map { i in
            c.reduce(UInt32(0xff)) { $0 << 8 | UInt32((($1 + (1 - $1) * Double(i) / 255) * 255).rounded()) }
        }
    }()

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.backgroundColor = Theme.canvas.cgColor
        setAccessibilityElement(false)
        chart.size = frame.size
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Devolve se precisa pintar de novo.
    @discardableResult
    func look(from origin: CGPoint, zoom: CGFloat) -> Bool {
        guard origin != chart.origin || Double(zoom) != chart.zoom else { return false }
        chart.origin = origin
        chart.zoom = Double(zoom)
        needsDisplay = true
        return true
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard size != chart.size else { return }
        chart.size = size
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsDisplay = true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Fora da tela, devolve a memória das telas.
        if window == nil { trim?.cancel(); screens = []; layer?.contents = nil } else { needsDisplay = true }
    }

    override func updateLayer() {
        guard let surface = paint(scale: window?.backingScaleFactor ?? 2) else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.contents = surface
        CATransaction.commit()
        trim?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.screens.indices.contains(self.turn) else { return }
            self.screens = [self.screens[self.turn]]
            self.turn = 0
        }
        trim = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func paint(scale: CGFloat) -> IOSurface? {
        let w = Int((bounds.width * scale).rounded()), h = Int((bounds.height * scale).rounded())
        guard w > 0, h > 0 else { return nil }
        if let s = screens.first?.surface, s.width != w || s.height != h { screens = []; turn = 0 }
        if screens.count < 3 {
            guard let s = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]) else { return nil }
            if let space = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() { IOSurfaceSetValue(s, kIOSurfaceColorSpace, space) }
            s.lock(options: [], seed: nil)
            var fill = Self.shades[0]
            memset_pattern4(s.baseAddress, &fill, s.bytesPerRow * h)
            s.unlock(options: [], seed: nil)
            screens.append(Screen(surface: s))
            turn = screens.count - 1
        } else { turn = (turn + 1) % 3 }
        let surface = screens[turn].surface, stride = surface.bytesPerRow / 4, shades = Self.shades, background = shades[0]
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        let pixels = surface.baseAddress.bindMemory(to: UInt32.self, capacity: stride * h)
        for i in screens[turn].used { pixels[Int(i)] = background }
        screens[turn].used.removeAll(keepingCapacity: true)
        let k = Double(scale)
        for dot in chart.dots() {
            // Borda suave calculada no pixel: o ponto anda menos de um pixel sem tremer.
            let cx = dot.x * k, cy = dot.y * k, r = dot.diameter * k / 2, light = dot.alpha * 255
            let x0 = max(0, Int(cx - r - 0.5)), x1 = min(w - 1, Int(cx + r + 0.5))
            let y0 = max(0, Int(cy - r - 0.5)), y1 = min(h - 1, Int(cy + r + 0.5))
            guard x0 <= x1, y0 <= y1 else { continue }
            for y in y0...y1 {
                let dy = Double(y) + 0.5 - cy
                for x in x0...x1 {
                    let dx = Double(x) + 0.5 - cx, cover = min(1, r + 0.5 - (dx * dx + dy * dy).squareRoot())
                    guard cover > 0 else { continue }
                    let i = y * stride + x, color = shades[min(255, Int(cover * light))]
                    if color > pixels[i] { pixels[i] = color; screens[turn].used.append(Int32(i)) }
                }
            }
        }
        return surface
    }
}
