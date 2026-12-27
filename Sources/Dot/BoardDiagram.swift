import AppKit

/// Os modelos são só receitas. Depois de inseridos, todos os elementos são editáveis.
enum BoardDiagram: String, CaseIterable {
    case flow = "Fluxo simples", decision = "Decisão", mind = "Mapa mental"

    struct Node {
        let label: String, kind: BoardFigure.Kind, ink: BoardInk, center: CGPoint
        let parent: Int?

        init(_ label: String, _ kind: BoardFigure.Kind, _ ink: BoardInk, _ x: CGFloat, _ y: CGFloat, parent: Int? = nil) {
            self.label = label
            self.kind = kind
            self.ink = ink
            center = CGPoint(x: x, y: y)
            self.parent = parent
        }

        var figure: BoardFigure {
            let size = kind == .diamond ? CGSize(width: 240, height: 150) : CGSize(width: 160, height: 84)
            let r = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
            return BoardFigure(kind: kind, rect: r, label: label).fitting(line: 3)
        }
    }

    var nodes: [Node] {
        switch self {
        case .flow:
            return [Node("Início", .ellipse, .green, -256, 0),
                    Node("Etapa", .rectangle, .blue, 0, 0, parent: 0),
                    Node("Fim", .ellipse, .orange, 256, 0, parent: 1)]
        case .decision:
            return [Node("Proposta", .rectangle, .blue, -290, 0),
                    Node("Aprovada?", .diamond, .yellow, 0, 0, parent: 0),
                    Node("Executar", .rectangle, .green, 290, 0, parent: 1),
                    Node("Revisar", .rectangle, .pink, 0, 200, parent: 1)]
        case .mind:
            return [Node("Ideia central", .ellipse, .orange, 0, 0),
                    Node("Objetivo", .rectangle, .green, -270, -90, parent: 0),
                    Node("Público", .rectangle, .blue, -270, 90, parent: 0),
                    Node("Recursos", .rectangle, .yellow, 270, -90, parent: 0),
                    Node("Próximos passos", .rectangle, .pink, 270, 90, parent: 0)]
        }
    }
}

enum BoardArrangement: String, CaseIterable {
    case left = "Alinhar à esquerda", middle = "Alinhar centros na vertical", right = "Alinhar à direita"
    case top = "Alinhar pelo topo", center = "Alinhar centros na horizontal", bottom = "Alinhar pela base"
    case across = "Distribuir na horizontal", down = "Distribuir na vertical"

    var minimum: Int { self == .across || self == .down ? 3 : 2 }

    func arrange(_ items: [BoardStroke]) -> [BoardStroke] {
        guard items.count >= minimum else { return [] }
        let box = items.reduce(CGRect.null) { $0.union($1.frame) }
        if minimum == 3 {
            let horizontal = self == .across
            func start(_ r: CGRect) -> CGFloat { horizontal ? r.minX : r.minY }
            func length(_ r: CGRect) -> CGFloat { horizontal ? r.width : r.height }
            let ordered = items.sorted { start($0.frame) < start($1.frame) }
            let occupied = items.reduce(CGFloat.zero) { $0 + length($1.frame) }
            let gap = max(0, (length(box) - occupied) / CGFloat(items.count - 1))
            var cursor = start(box)
            return ordered.map { s in
                let delta = cursor - start(s.frame)
                cursor += length(s.frame) + gap
                return s.moved(by: horizontal ? CGVector(dx: delta, dy: 0) : CGVector(dx: 0, dy: delta))
            }
        }
        return items.map { s in
            var delta = CGVector.zero
            switch self {
            case .left: delta.dx = box.minX - s.frame.minX
            case .middle: delta.dx = box.midX - s.frame.midX
            case .right: delta.dx = box.maxX - s.frame.maxX
            case .top: delta.dy = box.minY - s.frame.minY
            case .center: delta.dy = box.midY - s.frame.midY
            case .bottom: delta.dy = box.maxY - s.frame.maxY
            case .across, .down: break
            }
            return s.moved(by: delta)
        }
    }
}

extension BoardDiagram {
    var preview: NSImage {
        let list = nodes
        return NSImage(size: NSSize(width: 48, height: 28), flipped: true) { r in
            let points = list.map { CGPoint(x: r.midX + $0.center.x * 0.065, y: r.midY + ($0.center.y - (self == .decision ? 100 : 0)) * 0.08) }
            for (i, node) in list.enumerated() {
                guard let parent = node.parent else { continue }
                Theme.iconMuted.setStroke()
                NSBezierPath.strokeLine(from: points[parent], to: points[i])
            }
            for (i, node) in list.enumerated() {
                node.ink.color.setFill()
                NSBezierPath(ovalIn: NSRect(x: points[i].x - 3, y: points[i].y - 3, width: 6, height: 6)).fill()
            }
            return true
        }
    }
}

/// Alinhamento durante o arrasto. A tolerância é constante na tela, mesmo com zoom.
final class BoardGuides {
    let layer = CAShapeLayer()
    private let frame: CGRect
    private let targets: [CGRect]
    private let zoom: CGFloat

    init(frame: CGRect, targets: [CGRect], zoom: CGFloat) {
        self.frame = frame
        self.targets = targets
        self.zoom = zoom
        layer.strokeColor = BoardInk.yellow.color.cgColor
        layer.fillColor = nil
        layer.lineWidth = 1
        layer.lineDashPattern = [5, 4]
    }

    func snap(_ delta: CGVector, enabled: Bool) -> CGVector {
        guard enabled else { layer.path = nil; return delta }
        let r = frame.offsetBy(dx: delta.dx, dy: delta.dy)
        let path = CGMutablePath()
        func match(_ axes: [KeyPath<CGRect, CGFloat>], vertical: Bool) -> CGFloat {
            var best = 5 / zoom
            var line: (CGFloat, CGRect)?
            for target in targets {
                for axis in axes {
                    let value = target[keyPath: axis]
                    let diff = value - r[keyPath: axis]
                    if abs(diff) < abs(best) {
                        best = diff
                        line = (value, target)
                    }
                }
            }
            guard let (value, target) = line else { return 0 }
            let span = r.union(target)
            if vertical {
                path.move(to: CGPoint(x: value * zoom, y: span.minY * zoom - 12))
                path.addLine(to: CGPoint(x: value * zoom, y: span.maxY * zoom + 12))
            } else {
                path.move(to: CGPoint(x: span.minX * zoom - 12, y: value * zoom))
                path.addLine(to: CGPoint(x: span.maxX * zoom + 12, y: value * zoom))
            }
            return best
        }
        let dx = match([\.midX, \.minX, \.maxX], vertical: true)
        let dy = match([\.midY, \.minY, \.maxY], vertical: false)
        layer.path = path
        return CGVector(dx: delta.dx + dx, dy: delta.dy + dy)
    }
}
