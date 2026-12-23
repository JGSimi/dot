import AppKit

// Provisório: some ao juntar com o ramo da tinta, que traz a cor de verdade.
extension BoardInk {
    var color: NSColor {
        switch self {
        case .white: NSColor(srgbRed: 0.93, green: 0.93, blue: 0.91, alpha: 1)
        case .orange: Theme.caret
        case .yellow: NSColor(srgbRed: 0.90, green: 0.75, blue: 0.48, alpha: 1)
        case .green: NSColor(srgbRed: 0.60, green: 0.76, blue: 0.47, alpha: 1)
        case .blue: NSColor(srgbRed: 0.38, green: 0.69, blue: 0.94, alpha: 1)
        case .pink: NSColor(srgbRed: 0.94, green: 0.53, blue: 0.67, alpha: 1)
        }
    }
}
