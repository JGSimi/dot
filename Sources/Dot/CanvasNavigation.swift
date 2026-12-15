import AppKit

/// O gesto pertence à vista sob o ponteiro no início, inclusive durante a inércia.
struct CanvasScrollGesture {
    enum Destination { case content, pan, zoom }
    private var destination: Destination = .content

    mutating func route(phase: NSEvent.Phase, momentum: NSEvent.Phase,
                        start: () -> Destination) -> Destination {
        if phase.contains(.began) || phase.contains(.mayBegin) || (phase.isEmpty && momentum.isEmpty) {
            destination = start()
        }
        return destination
    }

    static func destination(modifiers: NSEvent.ModifierFlags, overFocusedBody: Bool) -> Destination {
        if !modifiers.isDisjoint(with: [.command, .control]) { return .zoom }
        if modifiers.contains(.option) { return .pan }
        return overFocusedBody ? .content : .pan
    }

    /// Em escala logarítmica, dois movimentos opostos se anulam. Limita picos da roda acelerada.
    static func zoomFactor(delta: CGFloat, precise: Bool) -> CGFloat {
        let change = delta * (precise ? 0.004 : 0.085)
        return exp(min(0.32, max(-0.32, change)))
    }
}

/// Posição do centro em coordenadas do documento e escala em pontos da tela.
struct CanvasViewport {
    var center: NSPoint
    var scale: CGFloat

    func zoomed(to newScale: CGFloat, at anchor: NSPoint) -> Self {
        let ratio = scale / newScale
        return Self(center: NSPoint(x: anchor.x + (center.x - anchor.x) * ratio,
                                    y: anchor.y + (center.y - anchor.y) * ratio), scale: newScale)
    }

    // Interpolar a largura visível junto com o centro mantém o ponto sob o cursor até o último quadro.
    func interpolated(to end: Self, fraction t: CGFloat) -> Self {
        if t >= 1 { return end }
        return Self(center: NSPoint(x: center.x + (end.center.x - center.x) * t,
                                    y: center.y + (end.center.y - center.y) * t),
                    scale: 1 / ((1 - t) / scale + t / end.scale))
    }
}

/// Só sinaliza a entrada numa guia ou a passagem por 100%. Pequenas oscilações não repetem o toque.
struct CanvasFeedback {
    private var guideX: CGFloat?
    private var guideY: CGFloat?
    private var zoomArmed = true
    private var lastPulse: TimeInterval = -.infinity

    mutating func alignment(x: CGFloat?, y: CGFloat?) -> Bool {
        defer { guideX = x; guideY = y }
        return (x != nil && x != guideX) || (y != nil && y != guideY)
    }

    mutating func crossedActualSize(from old: CGFloat, to new: CGFloat) -> Bool {
        if abs(old - 1) > 0.04 { zoomArmed = true }
        guard zoomArmed, (old < 1 && new >= 1) || (old > 1 && new <= 1) else { return false }
        zoomArmed = false
        return true
    }

    mutating func allowPulse(at time: TimeInterval) -> Bool {
        guard time - lastPulse >= 0.16 else { return false }
        lastPulse = time
        return true
    }
}
