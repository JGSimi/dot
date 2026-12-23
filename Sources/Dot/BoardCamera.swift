import AppKit

/// De onde se olha a lousa: canto superior esquerdo da vista, em pontos da lousa, e a escala.
struct BoardCamera: Equatable {
    static let range: ClosedRange<CGFloat> = 0.1...8
    var origin = CGPoint.zero
    var zoom: CGFloat = 1

    static func clamp(_ z: CGFloat) -> CGFloat { z.isFinite ? min(range.upperBound, max(range.lowerBound, z)) : 1 }

    func board(_ p: CGPoint) -> CGPoint { CGPoint(x: origin.x + p.x / zoom, y: origin.y + p.y / zoom) }
    func view(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - origin.x) * zoom, y: (p.y - origin.y) * zoom) }
    func visible(_ size: CGSize) -> CGRect { CGRect(x: origin.x, y: origin.y, width: size.width / zoom, height: size.height / zoom) }

    /// Move o que se vê junto com a mão (em pontos da tela).
    func panned(_ d: CGVector) -> BoardCamera {
        BoardCamera(origin: CGPoint(x: origin.x - d.dx / zoom, y: origin.y - d.dy / zoom), zoom: zoom)
    }

    /// O ponto da lousa embaixo de `anchor` (na vista) não sai do lugar.
    func zoomed(to z: CGFloat, at anchor: CGPoint) -> BoardCamera {
        let z = Self.clamp(z), p = board(anchor)
        return BoardCamera(origin: CGPoint(x: p.x - anchor.x / z, y: p.y - anchor.y / z), zoom: z)
    }

    static func fitting(_ r: CGRect, in size: CGSize, insets: NSEdgeInsets) -> BoardCamera {
        let w = max(1, size.width - insets.left - insets.right), h = max(1, size.height - insets.top - insets.bottom)
        let z = clamp(min(1, w / max(1, r.width), h / max(1, r.height)))
        return BoardCamera(origin: CGPoint(x: r.midX - (insets.left + w / 2) / z, y: r.midY - (insets.top + h / 2) / z), zoom: z)
    }

    /// A origem anda junto com 1/zoom: o ponto fixo da aproximação fica parado o caminho todo.
    func interpolated(to c: BoardCamera, _ t: CGFloat) -> BoardCamera {
        if t >= 1 { return c }
        let z = zoom * pow(c.zoom / zoom, t)
        let k = abs(c.zoom / zoom - 1) < 1e-3 ? t : (1 / z - 1 / zoom) / (1 / c.zoom - 1 / zoom)
        return BoardCamera(origin: CGPoint(x: origin.x + (c.origin.x - origin.x) * k, y: origin.y + (c.origin.y - origin.y) * k), zoom: z)
    }

    func isNear(_ c: BoardCamera) -> Bool {
        abs(zoom / c.zoom - 1) < 0.01 && hypot(origin.x - c.origin.x, origin.y - c.origin.y) * zoom < 3
    }
}

/// Uma transição curta por vez, que só gasta quadros enquanto anda. Fora da tela ou com "Reduzir movimento", vai direto.
final class BoardMotion: NSObject {
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var begin = 0.0, duration = 0.0
    private var step: ((CGFloat) -> Void)?
    var isRunning: Bool { link != nil }

    init(view: NSView) { self.view = view }

    func run(_ seconds: Double, _ step: @escaping (CGFloat) -> Void) {
        stop()
        guard seconds > 0, let view, view.window?.isVisible == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { step(1); return }
        self.step = step
        duration = seconds
        begin = CACurrentMediaTime()
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        link?.invalidate()
        link = nil
        step = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let t = min(1, max(0, (link.targetTimestamp - begin) / duration)), step = self.step
        if t >= 1 { stop() }
        step?(CGFloat(1 - pow(1 - t, 3)))
    }
}
