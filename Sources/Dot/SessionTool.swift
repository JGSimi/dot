import AppKit

enum SessionTool: String, CaseIterable, Codable {
    case claude, codex

    var name: String { self == .claude ? "Claude" : "Codex" }
    var color: NSColor {
        self == .claude ? NSColor(srgbRed: 1, green: 0.62, blue: 0.36, alpha: 1)
                        : NSColor(srgbRed: 0.40, green: 0.73, blue: 1, alpha: 1)
    }

    func label(size: CGFloat = 12) -> NSTextField {
        let label = NSTextField(labelWithString: name)
        label.font = .systemFont(ofSize: size, weight: .semibold)
        label.textColor = color
        label.sizeToFit()
        return label
    }

    func style(_ item: NSMenuItem) {
        let text = NSMutableAttributedString(string: item.title)
        text.addAttribute(.foregroundColor, value: color, range: (item.title as NSString).range(of: name))
        item.attributedTitle = text
    }

    static func menu(_ action: @escaping (SessionTool) -> Void) -> NSMenu {
        let menu = NSMenu()
        for tool in allCases {
            let item = ClosureMenuItem("Nova sessão com \(tool.name)") { action(tool) }
            tool.style(item)
            menu.addItem(item)
        }
        return menu
    }

    static func choose(at button: NSView, action: @escaping (SessionTool) -> Void) {
        menu(action).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }
}

struct SessionLocation: Codable, Equatable {
    let directory: URL
    var tool: SessionTool = .claude
    var conversation: UUID?
    var handle: String?
    var frame: NSRect?
    var selected = false
    var picker = false
    // Opcionais: a lista salva por versões anteriores não tem estes campos e precisa continuar abrindo.
    var pinned: Bool?
    /// Fechada, mas guardada (sessão fixa ou última de um dot fixo): volta sem processo, pronta para reabrir.
    var asleep: Bool?
    var title: String?
}
