import AppKit

/// Sem projeto aberto. A pasta recente pode ser reaberta com qualquer ferramenta.
final class EmptyStateView: NSView {
    var onOpen: (() -> Void)?
    var onCreate: (() -> Void)?
    var onGlobal: ((SessionTool) -> Void)?
    var onOpenRecent: ((URL, SessionTool) -> Void)?
    private let sky = DotSkyView(style: .empty)
    private let title = NSTextField(labelWithString: "Abrir um projeto")
    private let text = NSTextField(wrappingLabelWithString: "Escolha uma pasta, crie um projeto novo ou comece sem projeto, na sua pasta pessoal.")
    private let openButton = TextButton(symbol: "folder.badge.plus", title: "Escolher pasta")
    private let createButton = TextButton(symbol: "plus.rectangle.on.folder", title: "Criar projeto")
    private let globalButton = TextButton(symbol: "house", title: "Começar sem projeto")
    private let recent = NSTextField(labelWithString: "Último projeto")
    private let name = NSTextField(labelWithString: "")
    private let codex = TextButton(symbol: nil, title: "Abrir com Codex")
    private let claude = TextButton(symbol: nil, title: "Abrir com Claude")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.background.cgColor
        sky.autoresizingMask = [.width, .height]
        addSubview(sky)
        title.font = .systemFont(ofSize: 24, weight: .semibold)
        title.textColor = Theme.textPrimary
        text.font = .systemFont(ofSize: 14)
        text.textColor = Theme.textSecondary
        openButton.primary = true
        openButton.action = { [weak self] in self?.onOpen?() }
        openButton.toolTip = "Abrir projeto (⌘N)"
        createButton.filled = true
        createButton.action = { [weak self] in self?.onCreate?() }
        createButton.toolTip = "Criar projeto (⇧⌘N)"
        globalButton.filled = true
        globalButton.action = { [weak self] in
            guard let self, let onGlobal = self.onGlobal else { return }
            SessionTool.choose(at: self.globalButton, action: onGlobal)
        }
        globalButton.toolTip = "Nova sessão sem projeto (⌥⌘T)"
        recent.font = .systemFont(ofSize: 12)
        recent.textColor = Theme.textSecondary
        name.font = .systemFont(ofSize: 15, weight: .medium)
        name.textColor = Theme.textPrimary
        name.lineBreakMode = .byTruncatingMiddle
        for v in [title, text, openButton, createButton, globalButton, recent, name, codex, claude] as [NSView] { addSubview(v) }
        setRecent(nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setRecent(_ url: URL?) {
        for v in [recent, name, codex, claude] as [NSView] { v.isHidden = url == nil }
        needsLayout = true
        guard let url else { return }
        name.stringValue = Dot.name(for: url)
        name.toolTip = url.path
        for (button, tool) in [(codex, SessionTool.codex), (claude, SessionTool.claude)] {
            button.action = { [weak self] in self?.onOpenRecent?(url, tool) }
            button.setAccessibilityLabel("Abrir \(url.lastPathComponent) com \(tool.name)")
            button.toolTip = url.path
        }
    }

    override func layout() {
        super.layout()
        let w = min(464, bounds.width - 48)
        let x = floor((bounds.width - w) / 2)
        text.preferredMaxLayoutWidth = w
        let th = text.fittingSize.height
        let gap: CGFloat = bounds.height < 400 ? 24 : 40
        // Os três botões numa linha; sem largura, os dois secundários descem.
        let buttons = [openButton, createButton, globalButton]
        for b in buttons { b.sizeToFit(); b.frame.size = NSSize(width: b.frame.width + 8, height: 36) }
        let wraps = buttons.map(\.frame.width).reduce(16, +) > w
        let total = 38 + th + 54 + (wraps ? 44 : 0) + (recent.isHidden ? 0 : gap + 84)
        var y = floor((bounds.height - total) / 2)
        sky.frame = bounds
        sky.quiet = NSRect(x: x, y: y, width: w, height: total)
        title.frame = NSRect(x: x, y: y, width: w, height: 30)
        y += 38
        text.frame = NSRect(x: x, y: y, width: w, height: th)
        y += th + 18
        openButton.frame.origin = NSPoint(x: x, y: y)
        if wraps { y += 44 }
        createButton.frame.origin = NSPoint(x: wraps ? x : openButton.frame.maxX + 8, y: y)
        globalButton.frame.origin = NSPoint(x: createButton.frame.maxX + 8, y: y)
        y += 36 + gap
        recent.frame = NSRect(x: x, y: y, width: w, height: 16)
        name.frame = NSRect(x: x, y: y + 20, width: w, height: 20)
        codex.sizeToFit()
        claude.sizeToFit()
        let width = min(floor((w - 8) / 2), max(codex.frame.width, claude.frame.width) + 4)
        codex.frame = NSRect(x: x, y: y + 52, width: width, height: 32)
        claude.frame = codex.frame.offsetBy(dx: width + 8, dy: 0)
    }
}
