import AppKit

/// Ícones especiais do explorador para arquivos de instrução de agentes.
enum FileIcons {
    static let claudeColor = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)   // terracota
    static let agentsColor = NSColor(srgbRed: 0.66, green: 0.58, blue: 0.95, alpha: 1)   // violeta

    /// Ícone pronto (já colorido) para o nó, ou nil para usar o ícone comum.
    static func special(name: String, isDirectory: Bool) -> NSImage? {
        let lower = name.lowercased()
        if !isDirectory && (lower == "claude.md" || lower == "claude.local.md") { return claudeSpark }
        if isDirectory && lower == ".claude" { return claudeSpark }
        if !isDirectory && lower == "agents.md" { return agents }
        return nil
    }

    /// Faísca de raios irregulares, desenhada à mão.
    static let claudeSpark: NSImage = {
        let size = NSSize(width: 16, height: 16)
        let img = NSImage(size: size, flipped: false) { rect in
            let c = NSPoint(x: rect.midX, y: rect.midY)
            let rays = 10
            let lengths: [CGFloat] = [7.2, 5.6, 6.8, 5.2, 7.0, 5.8, 6.6, 5.4, 7.2, 5.9]
            let path = NSBezierPath()
            path.lineWidth = 1.7
            path.lineCapStyle = .round
            for i in 0..<rays {
                let a = CGFloat(i) / CGFloat(rays) * 2 * .pi + 0.18
                let inner: CGFloat = 1.3
                path.move(to: NSPoint(x: c.x + cos(a) * inner, y: c.y + sin(a) * inner))
                path.line(to: NSPoint(x: c.x + cos(a) * lengths[i], y: c.y + sin(a) * lengths[i]))
            }
            claudeColor.setStroke()
            path.stroke()
            return true
        }
        img.isTemplate = false
        return img
    }()

    static let agents: NSImage = {
        let base = NSImage(systemSymbolName: "person.2.badge.gearshape.fill", accessibilityDescription: "AGENTS.md")
            ?? NSImage(systemSymbolName: "person.2.fill", accessibilityDescription: "AGENTS.md")!
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
            .applying(.init(paletteColors: [agentsColor]))
        let img = base.withSymbolConfiguration(config) ?? base
        img.isTemplate = false
        return img
    }()
}
