import AppKit

/// Arquivo aberto no canvas, para ler e editar.
final class OpenFile: CanvasItem {
    static var files: [OpenFile] { open.compactMap { $0 as? OpenFile } }
    /// O projeto de onde o arquivo foi aberto: fechar o projeto fecha os arquivos dele.
    private(set) weak var dot: Dot?
    lazy var file = FileCard(file: self, base: dot?.directory)
    override var card: CanvasCard { file }
    init(url: URL, frame: NSRect, dot: Dot?) {
        self.dot = dot
        super.init(url: url, frame: frame)
    }
    override func close() -> Bool {
        guard file.content.flush() else { return false }
        file.content.stop()
        return true
    }
}

/// Cartão com o arquivo (`FileContentView`): mesmo cabeçalho, foco e alça das sessões e páginas.
final class FileCard: CanvasCard {
    private unowned let file: OpenFile
    let content = FileContentView()
    private let container = FlippedView()
    private let header = CardHeader()
    private let icon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let folderLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let sourceButton = HeaderButton(symbol: "chevron.left.forwardslash.chevron.right", label: "Alternar entre página e código", dotted: false)
    private let openWithButton = HeaderButton(symbol: "arrow.up.forward.app", label: "Abrir com…", dotted: false)
    private let closeButton = HeaderButton(symbol: "xmark", label: "Fechar arquivo (⌘W)", dotted: false)
    private let shield = CardShield()
    private let resizer = CardResizer()

    init(file: OpenFile, base: URL?) {
        self.file = file
        super.init(frame: file.frame)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.3
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        container.wantsLayer = true
        container.layer?.backgroundColor = Theme.background.cgColor
        container.layer?.cornerRadius = CanvasStyle.cardRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        addSubview(container)

        header.wantsLayer = true
        header.layer?.backgroundColor = NSColor(white: 1, alpha: 0.04).cgColor
        header.card = self
        container.addSubview(header)
        let name = file.url.lastPathComponent
        icon.image = FileIcons.special(name: name, isDirectory: false) ?? NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        icon.contentTintColor = Theme.icon
        nameLabel.stringValue = name
        nameLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = NSColor(white: 1, alpha: 0.9)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        folderLabel.stringValue = FileContentView.folderName(of: file.url, base: base)
        folderLabel.toolTip = file.url.path
        folderLabel.font = NSFont.systemFont(ofSize: 12)
        folderLabel.textColor = Theme.textSecondary
        folderLabel.lineBreakMode = .byTruncatingHead
        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.textColor = Theme.textSecondary
        sourceButton.action = { [weak self] in
            guard let self else { return }
            self.focusCard()
            self.content.toggleSource()
        }
        openWithButton.action = { [weak self] in if let self { self.content.showOpenWithMenu(from: self.openWithButton) } }
        closeButton.action = { [weak self] in if let self { self.canvas?.closeItem(self.file) } }
        for v in [icon, nameLabel, folderLabel, statusLabel, sourceButton, openWithButton, closeButton] as [NSView] { header.addSubview(v) }

        content.onEscape = { [weak self] in self?.canvas?.unfocusAll() }
        content.onOpenFile = { [weak self] url in self?.canvas?.workflow?.host?.workflowOpenFile(url) }
        content.onChange = { [weak self] in self?.updateHeader() }
        container.addSubview(content)
        shield.card = self
        container.addSubview(shield)
        resizer.card = self
        container.addSubview(resizer)
        setFocused(false)
        content.show(file.url)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func focusCard() { canvas?.focusItem(file) }
    override func frameDidChange() { file.frame = frame }
    override var canScroll: Bool { content.scrolls }
    /// O texto recebe o evento do jeito normal; no cabeçalho, repassado.
    override func scrollContent(_ event: NSEvent) -> Bool {
        guard !content.bounds.contains(content.convert(event.locationInWindow, from: nil)) else { return false }
        content.scrollContent(event)
        return true
    }
    /// Texto que cabe inteiro não rola: o gesto termina aqui, sem empurrar o canvas.
    override func scrollWheel(with event: NSEvent) {}

    override func setFocused(_ f: Bool) {
        focused = f
        shield.isHidden = f
        container.layer?.borderColor = f ? CanvasStyle.blue.cgColor : NSColor(white: 1, alpha: 0.08).cgColor
        container.layer?.borderWidth = f ? 2 : 1
        layer?.shadowOpacity = f ? 0.5 : 0.3
        if f { content.focusText() } else { content.flush() }
    }

    private func updateHeader() {
        statusLabel.stringValue = content.status
        statusLabel.toolTip = content.statusDetail
        sourceButton.isHidden = !content.hasSource
        needsLayout = true
    }

    override func layout() {
        super.layout()
        container.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: CanvasStyle.cardRadius, cornerHeight: CanvasStyle.cardRadius, transform: nil)
        let w = bounds.width, hh = Self.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: w, height: hh)
        icon.frame = NSRect(x: 12, y: (hh - 14) / 2, width: 14, height: 14)
        var x = w - 32
        for b in [closeButton, openWithButton, sourceButton] where !b.isHidden {
            b.frame = NSRect(x: x, y: (hh - 26) / 2, width: 26, height: 26)
            x -= 28
        }
        for l in [nameLabel, folderLabel, statusLabel] { l.sizeToFit() }
        func line(_ l: NSTextField, x: CGFloat, width: CGFloat) {
            l.frame = NSRect(x: x, y: (hh - l.frame.height) / 2, width: max(0, width), height: l.frame.height)
        }
        line(statusLabel, x: x + 18 - statusLabel.frame.width, width: statusLabel.frame.width)
        let right = statusLabel.frame.minX - 10
        line(nameLabel, x: 34, width: min(nameLabel.frame.width, right - 34))
        line(folderLabel, x: nameLabel.frame.maxX + 10, width: min(folderLabel.frame.width, right - nameLabel.frame.maxX - 10))
        content.frame = NSRect(x: 0, y: hh, width: w, height: bounds.height - hh)
        shield.frame = content.frame
        resizer.frame = NSRect(x: w - 20, y: bounds.height - 20, width: 20, height: 20)
    }
}
