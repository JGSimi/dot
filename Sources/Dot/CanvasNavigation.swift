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

    static func destination(modifiers: NSEvent.ModifierFlags, overFocused: Bool) -> Destination {
        if !modifiers.isDisjoint(with: [.command, .control]) { return .zoom }
        if modifiers.contains(.option) { return .pan }
        return overFocused ? .content : .pan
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

/// Escolhe quantas linhas cabem por projeto para deixar as sessões o mais
/// legíveis possível em "Ver tudo". Um projeto sempre ocupa colunas inteiras.
enum CanvasArrangement {
    static func rows(counts: [Int], viewport: NSSize, pages: [NSRect] = []) -> Int {
        let size = CanvasStyle.cardSize, grid = CanvasStyle.grid
        let pageWidth = pages.map(\.width).max().map { $0 + 6 * grid } ?? 0
        let pageHeight = pages.reduce(CGFloat.zero) { $0 + $1.height + 4 * grid } - 4 * grid
        var best = 1, scale: CGFloat = 0
        for rows in 1...max(1, counts.max() ?? 0) {
            let columns = counts.reduce(0) { $0 + ($1 + rows - 1) / rows }
            let width = CGFloat(columns) * (size.width + 6 * grid) - 6 * grid + 2 * CanvasStyle.groupPadding
            let height = CGFloat(rows) * (size.height + 4 * grid) - 4 * grid + CanvasStyle.groupTop + CanvasStyle.groupPadding
            let fit = min(viewport.width / (width + pageWidth + 96),
                          (viewport.height - 60) / (max(height, pageHeight) + 96))
            if fit > scale { scale = fit; best = rows }
        }
        return best
    }

    static func frames(counts: [Int], viewport: NSSize, pages: [NSRect] = []) -> [[NSRect]] {
        let rows = rows(counts: counts, viewport: viewport, pages: pages)
        let size = CanvasStyle.cardSize, grid = CanvasStyle.grid
        var x = CanvasStyle.layoutInset
        return counts.map { count in
            let columns = (count + rows - 1) / rows
            defer { x += CGFloat(columns) * (size.width + 6 * grid) }
            return (0..<count).map { index in
                NSRect(x: x + CGFloat(index / rows) * (size.width + 6 * grid),
                       y: CanvasStyle.layoutInset + CGFloat(index % rows) * (size.height + 4 * grid),
                       width: size.width, height: size.height)
            }
        }
    }

    /// Lugar livre mais perto de `area` para um cartão novo, na grade: à direita dela se couber, senão embaixo ou adiante.
    static func place(_ size: NSSize, near area: NSRect, avoiding taken: [NSRect]) -> NSPoint {
        let grid = CanvasStyle.grid, gap = 3 * grid
        let right = CanvasStyle.snap(area.maxX + gap), top = CanvasStyle.snap(area.minY + CanvasStyle.groupTop)
        let left = CanvasStyle.snap(area.minX + CanvasStyle.groupPadding), below = CanvasStyle.snap(area.maxY + gap)
        var spots: [NSPoint] = []
        for row in 0..<12 {
            for column in 0..<12 {
                let dx = CGFloat(column) * CanvasStyle.snap(size.width + gap), dy = CGFloat(row) * CanvasStyle.snap(size.height + gap)
                spots.append(NSPoint(x: right + dx, y: top + dy))
                spots.append(NSPoint(x: left + dx, y: below + dy))
            }
        }
        func free(_ p: NSPoint) -> Bool {
            let r = NSRect(origin: p, size: size).insetBy(dx: -grid, dy: -grid)
            return !taken.contains { $0.intersects(r) }
        }
        if free(spots[0]) { return spots[0] }
        func distance(_ p: NSPoint) -> CGFloat {
            hypot(max(0, p.x - area.maxX), max(0, p.y - area.maxY)) + hypot(p.x + size.width / 2 - area.midX, p.y + size.height / 2 - area.midY)
        }
        return spots.filter(free).min { distance($0) < distance($1) }
            ?? NSPoint(x: left, y: CanvasStyle.snap((taken.map(\.maxY).max() ?? area.maxY) + gap))
    }
}
