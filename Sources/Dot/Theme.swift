import AppKit
import SwiftTerm

enum Theme {
    static let background = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1)
    static let foreground = NSColor(srgbRed: 0.88, green: 0.88, blue: 0.86, alpha: 1)
    static let caret = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
    static let selection = NSColor(srgbRed: 0.25, green: 0.27, blue: 0.32, alpha: 1)
    static let sidebar = NSColor(srgbRed: 0.13, green: 0.135, blue: 0.15, alpha: 1)
    static let explorer = NSColor(srgbRed: 0.115, green: 0.118, blue: 0.13, alpha: 1)
    static let folderTint = NSColor(srgbRed: 0.55, green: 0.68, blue: 0.85, alpha: 1)
    static let canvas = NSColor(srgbRed: 0.068, green: 0.07, blue: 0.078, alpha: 1)
    static let tag = NSColor(srgbRed: 0.20, green: 0.205, blue: 0.225, alpha: 1)
    /// Raio do fundo dos ícones da lateral (canto contínuo).
    static let tileRadius: CGFloat = Radius.tile

    // Texto e ícones sobre fundo escuro: todos com contraste de pelo menos 4,5:1 (texto) ou 3:1 (ícone).
    static let attention = NSColor(srgbRed: 1, green: 0.57, blue: 0.53, alpha: 1)
    static let ready = NSColor(srgbRed: 0.53, green: 0.84, blue: 0.68, alpha: 1)
    static let textPrimary = NSColor(white: 1, alpha: 0.92)
    static let textSecondary = NSColor(white: 1, alpha: 0.62)
    static let icon = NSColor(white: 1, alpha: 0.62)
    static let iconMuted = NSColor(white: 1, alpha: 0.48)

    /// Cor estável por nome de pasta, para o monograma da lateral.
    static func accent(for name: String) -> NSColor {
        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (0.85, 0.47, 0.34), (0.38, 0.69, 0.94), (0.60, 0.76, 0.47), (0.90, 0.75, 0.48),
            (0.78, 0.47, 0.87), (0.34, 0.71, 0.76), (0.94, 0.53, 0.57), (0.70, 0.72, 0.78),
        ]
        var h: UInt32 = 2166136261
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        let c = palette[Int(h % UInt32(palette.count))]
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
    }

    static func font(size: CGFloat) -> NSFont {
        for name in ["SF Mono", "SFMono-Regular", "JetBrains Mono", "Menlo"] {
            if let f = NSFont(name: name, size: size) { return f }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Paleta ANSI de 16 cores, ajustada para fundo escuro.
    static let ansi: [SwiftTerm.Color] = [
        "1d1f21", "e06c75", "98c379", "e5c07b", "61afef", "c678dd", "56b6c2", "d7dae0",
        "5c6370", "ef8891", "b5e08f", "f0d197", "84c3f7", "d79ce8", "7fd0da", "ffffff",
    ].map { hex in
        let v = UInt32(hex, radix: 16)!
        return SwiftTerm.Color(red8: UInt16((v >> 16) & 0xff), green8: UInt16((v >> 8) & 0xff), blue8: UInt16(v & 0xff))
    }

    static func apply(to view: TerminalView) {
        view.font = font(size: Settings.fontSize)
        view.nativeBackgroundColor = background
        view.nativeForegroundColor = foreground
        view.caretColor = caret
        view.selectedTextBackgroundColor = selection
        view.installColors(ansi)
    }
}

/// Raios por função. Dentro de outra forma, o raio é o de fora menos a folga (canto concêntrico).
enum Radius {
    /// Painel flutuante (barra de ferramentas, legenda, zoom): 36 de altura, folga 5 até os botões.
    static let panel: CGFloat = 12
    /// Botão dentro de painel: panel - 5.
    static let control: CGFloat = 7
    /// Linha de lista (servidores, legenda).
    static let row: CGFloat = 10
    /// Fundo do ícone da lateral.
    static let tile: CGFloat = 10
    /// Monograma dentro do fundo do ícone (folga 5).
    static let tileInner: CGFloat = tile - 5
    /// Célula da grade de sessões dentro do monograma.
    static let cell: CGFloat = 2.5
    /// Quadradinho de cor (10 pt).
    static let chip: CGFloat = 3
    /// Aviso de troca de sessão.
    static let hud: CGFloat = 16
    /// Destaque de arrastar arquivo sobre o terminal.
    static let drop: CGFloat = 8
    /// Círculo ou pílula: metade da altura.
    static func pill(_ height: CGFloat) -> CGFloat { height / 2 }
}
