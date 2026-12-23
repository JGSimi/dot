import AppKit

/// Formas, fios e textos dentro da lousa: criar, redimensionar, ligar e escrever.
extension BoardCanvas {
    /// Pegadores da seleção de um elemento só, em pontos da vista.
    enum Handle: Equatable {
        /// 0 = canto de cima à esquerda, seguindo o relógio.
        case corner(Int)
        /// Ponto de ligação (um por lado).
        case port(Int)
        case wireEnd(start: Bool)
    }

    static let defaultFigure = CGSize(width: 160, height: 100)
    static let portGap: CGFloat = 16

    /// Alças que a seleção mostra e onde ficam na vista.
    func handles(for s: BoardStroke) -> [(Handle, CGPoint)] {
        if let w = s.wire { return [(.wireEnd(start: true), camera.view(w.from.point)), (.wireEnd(start: false), camera.view(w.to.point))] }
        guard s.shape.isAnchor else { return [] }
        let r = selectionFrame(s)
        let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        let ports = [CGPoint(x: r.midX, y: r.minY - Self.portGap), CGPoint(x: r.maxX + Self.portGap, y: r.midY),
                     CGPoint(x: r.midX, y: r.maxY + Self.portGap), CGPoint(x: r.minX - Self.portGap, y: r.midY)]
        return corners.enumerated().map { (.corner($0), $1) } + ports.enumerated().map { (.port($0), $1) }
    }

    private func selectionFrame(_ s: BoardStroke) -> CGRect {
        let a = camera.view(s.bounds.origin)
        return CGRect(x: a.x, y: a.y, width: s.bounds.width * zoom, height: s.bounds.height * zoom).insetBy(dx: -8, dy: -8)
    }

    static func cursor(_ h: Handle) -> NSCursor {
        guard case .corner(let i) = h else { return .crosshair }
        if #available(macOS 15, *) { return .frameResize(position: [.topLeft, .topRight, .bottomRight, .bottomLeft][i], directions: .all) }
        return .crosshair
    }

    /// Forma ou texto embaixo do ponto. Uma dentro da outra: a menor.
    func anchor(at p: CGPoint, slack: CGFloat? = nil, except id: Int? = nil) -> BoardStroke? {
        strokes.reversed().filter { $0.id != id && $0.holds(p, slack: slack ?? 10 / zoom) }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// O teclado volta para a lousa, ou para o texto que está sendo escrito.
    func takeFocus() { window?.makeFirstResponder(editor ?? self) }
}
