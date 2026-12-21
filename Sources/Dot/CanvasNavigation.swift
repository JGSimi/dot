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

/// Compara grades na escala de "Ver tudo". Cada projeto fica inteiro e na ordem da lateral.
enum CanvasArrangement {
    struct Layout {
        var rows: Int
        var groups: [[NSRect]]
        var items: [NSRect]
    }

    static func layout(counts: [Int], viewport: NSSize, pages: [NSRect] = []) -> Layout {
        let size = CanvasStyle.cardSize, grid = CanvasStyle.grid
        let stepX = size.width + 6 * grid, stepY = size.height + 4 * grid
        let start = CanvasStyle.layoutInset
        var best = Layout(rows: 1, groups: [], items: [])
        var bestScale: CGFloat = -1
        for rows in 1...max(1, counts.max() ?? 0) {
            let widths = counts.map { CGFloat(($0 + rows - 1) / rows) * stepX }
            let heights = counts.map { CGFloat(min(rows, $0)) * stepY }
            let blocks = zip(widths, heights).map { NSSize(width: $0, height: $1) }
                + pages.map { NSSize(width: $0.width + 6 * grid, height: $0.height + 4 * grid) }
            // Testa as larguras das faixas em que pode haver uma quebra.
            var limits: Set<CGFloat> = [blocks.map(\.width).max() ?? stepX]
            for i in blocks.indices {
                var sum: CGFloat = 0
                for block in blocks[i...] { sum += block.width; limits.insert(sum) }
            }
            for limit in limits.sorted(by: >) {
                var x: CGFloat = 0, y: CGFloat = 0, width: CGFloat = 0, line: CGFloat = 0
                var origins: [NSPoint] = []
                for block in blocks {
                    if x > 0 && x + block.width > limit { y += line + 2 * grid; x = 0; line = 0 }
                    origins.append(NSPoint(x: start + x, y: start + y))
                    x += block.width
                    width = max(width, x)
                    line = max(line, block.height)
                }
                let w = max(1, width - 6 * grid + 2 * CanvasStyle.groupPadding + 96)
                let h = max(1, y + line - 4 * grid + CanvasStyle.groupTop + CanvasStyle.groupPadding + 96)
                let scale = min(max(1, viewport.width) / w, max(1, viewport.height - 60) / h)
                guard scale > bestScale else { continue }
                bestScale = scale
                let groups = counts.indices.map { i in
                    (0..<counts[i]).map { index in
                        NSRect(x: origins[i].x + CGFloat(index / rows) * stepX,
                               y: origins[i].y + CGFloat(index % rows) * stepY,
                               width: size.width, height: size.height)
                    }
                }
                let items = pages.indices.map { NSRect(origin: origins[counts.count + $0], size: pages[$0].size) }
                best = Layout(rows: rows, groups: groups, items: items)
            }
        }
        return best
    }

    /// Mantém a posição dos cartões antigos. Se a grade estiver ocupada, tenta
    /// crescer pelos outros lados antes de atravessar a área de outro projeto.
    static func insert(_ frame: NSRect, grid: [NSRect], siblings: [NSRect], obstacles: [NSRect]) -> NSRect {
        let gap = 4 * CanvasStyle.grid
        let area = siblings.reduce(NSRect.null) { $0.union($1) }
        func free(_ r: NSRect) -> Bool {
            let padded = r.insetBy(dx: -gap / 2, dy: -gap / 2)
            return !siblings.contains { $0.intersects(padded) } && !obstacles.contains { $0.intersects(padded) }
        }
        var candidates = [frame]
        if let first = siblings.first, let anchor = grid.first {
            candidates = grid.map { $0.offsetBy(dx: first.minX - anchor.minX, dy: first.minY - anchor.minY) }
            for r in siblings {
                for (x, y) in [(r.minX, r.maxY + gap), (r.maxX + gap, r.minY),
                               (r.minX, r.minY - frame.height - gap), (r.minX - frame.width - gap, r.minY)] {
                    candidates.append(NSRect(origin: NSPoint(x: CanvasStyle.snap(x), y: CanvasStyle.snap(y)), size: frame.size))
                }
            }
        }
        if let best = candidates.first(where: { candidate in
            guard free(candidate) else { return false }
            let expanded = area.union(candidate)
            return !obstacles.contains { expanded.intersects($0) && !area.intersects($0) }
        }) { return best }
        if let open = candidates.first(where: free) { return open }
        var fallback = frame
        fallback.origin.x = CanvasStyle.snap((obstacles + siblings).map(\.maxX).max() ?? frame.minX) + gap
        return fallback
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
