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

    static let claudeSpark = DotPattern.spark.image(side: 14, color: claudeColor, label: "Instruções do Claude")
    static let agents = DotPattern.agents.image(side: 14, color: agentsColor, label: "AGENTS.md")
}
