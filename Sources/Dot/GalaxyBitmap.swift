import AppKit
import IOSurface

/// Pinta um `GalaxyFrame` numa tela: um carimbo de ponto por tamanho. Muito mais leve que milhares de círculos.
final class GalaxyBitmap {
    /// Três telas em rodízio, para não escrever na que está à mostra. São `IOSurface`: a placa de vídeo lê direto, sem
    /// cópia nem conversão de cor a cada quadro.
    private var screens: [IOSurface] = []
    private var turn = 0
    private var side = 0
    private var stamps: [[(offset: Int, cover: UInt32)]] = []

    func image(_ frame: GalaxyFrame, background: NSColor, scale: CGFloat) -> IOSurface? {
        let s = max(2, Int((GalaxyFrame.cell * scale).rounded())), w = frame.columns * s, h = frame.rows * s
        if screens.first?.width != w || screens.first?.height != h || side != s {
            screens = (0..<3).compactMap { _ in
                let one = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])
                if let one, let space = CGColorSpace(name: CGColorSpace.sRGB)?.copyPropertyList() { IOSurfaceSetValue(one, kIOSurfaceColorSpace, space) }
                return one
            }
            side = s
            stamps = DotSky.diameters.map { Self.stamp($0 / DotSky.cell * 1.2 * CGFloat(s), side: s, stride: (screens.first?.bytesPerRow ?? 0) / 4) }
        }
        turn = (turn + 1) % 3
        guard screens.count == 3, let bg = background.usingColorSpace(.sRGB) else { return nil }
        let screen = screens[turn], stride = screen.bytesPerRow / 4
        screen.lock(options: [], seed: nil)
        defer { screen.unlock(options: [], seed: nil) }
        let base = SIMD3<Float>(Float(bg.redComponent), Float(bg.greenComponent), Float(bg.blueComponent))
        func pack(_ c: SIMD3<Float>) -> UInt32 {
            let v = c.clamped(lowerBound: .zero, upperBound: .one) * 255
            return 0xff00_0000 | UInt32(v.x) << 16 | UInt32(v.y) << 8 | UInt32(v.z)
        }
        var fill = pack(base)
        memset_pattern4(screen.baseAddress, &fill, screen.bytesPerRow * h)
        let pixels = screen.baseAddress.bindMemory(to: UInt32.self, capacity: stride * h), levels = frame.levels, colors = frame.colors
        // Meio-tom da borda do ponto: 8 misturas com o fundo por cor bastam.
        var blend = [UInt32](repeating: 0, count: 9)
        for row in 0..<frame.rows {
            for column in 0..<frame.columns {
                let i = row * frame.columns + column, level = Int(levels[i])
                guard level > 0 else { continue }
                let color = colors[i]
                for k in 1...8 { blend[k] = pack(base + (color - base) * (Float(k) / 8)) }
                let origin = row * s * stride + column * s
                for p in stamps[level] { pixels[origin + p.offset] = blend[Int(p.cover)] }
            }
        }
        return screen
    }

    /// Pixels de um ponto de diâmetro `d`, com quanto cada um é coberto (1 a 8).
    private static func stamp(_ d: CGFloat, side: Int, stride: Int) -> [(offset: Int, cover: UInt32)] {
        guard d > 0 else { return [] }
        var out: [(Int, UInt32)] = []
        let c = Double(side) / 2, r = Double(d) / 2
        for y in 0..<side {
            for x in 0..<side {
                var hits = 0
                for j in 0..<4 { for i in 0..<4 where hypot(Double(x) + (Double(i) + 0.5) / 4 - c, Double(y) + (Double(j) + 0.5) / 4 - c) <= r { hits += 1 } }
                if hits > 0 { out.append((y * stride + x, UInt32(max(1, (hits + 1) / 2)))) }
            }
        }
        return out
    }
}
