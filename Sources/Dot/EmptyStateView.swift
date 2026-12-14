import AppKit

/// Nenhum dot aberto: diz o que fazer e oferece o botão que resolve.
final class EmptyStateView: NSView {
    var onOpen: (() -> Void)?
    var onOpenRecent: ((URL) -> Void)?
    private let title = NSTextField(labelWithString: "Nenhum projeto aberto")
    private let text = NSTextField(wrappingLabelWithString: "Escolha a pasta de um projeto para conversar com o Claude Code nela. Cada pasta vira um dot na lateral.")
    private let openButton = TextButton(symbol: "folder.badge.plus", title: "Abrir projeto")
    private var recentButton: TextButton?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.background.cgColor
        title.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        title.textColor = Theme.textPrimary
        text.font = NSFont.systemFont(ofSize: 13)
        text.textColor = Theme.textSecondary
        openButton.primary = true
        openButton.action = { [weak self] in self?.onOpen?() }
        openButton.toolTip = "Abrir projeto (⌘N)"
        for v in [title, text, openButton] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Atalho para reabrir a última pasta usada.
    func setRecent(_ url: URL?) {
        recentButton?.removeFromSuperview()
        recentButton = nil
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
        let b = TextButton(symbol: "clock.arrow.circlepath", title: "Abrir \(url.lastPathComponent) de novo")
        b.action = { [weak self] in self?.onOpenRecent?(url) }
        addSubview(b)
        recentButton = b
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = min(420, bounds.width - 64)
        let x = (bounds.width - w) / 2
        title.sizeToFit()
        text.preferredMaxLayoutWidth = w
        let th = text.fittingSize.height
        let total = title.frame.height + 8 + th + 24 + 32
        var y = (bounds.height - total) / 2
        title.frame.origin = NSPoint(x: x, y: y)
        y += title.frame.height + 8
        text.frame = NSRect(x: x, y: y, width: w, height: th)
        y += th + 24
        openButton.sizeToFit()
        openButton.frame = NSRect(x: x, y: y, width: openButton.frame.width, height: 32)
        if let r = recentButton {
            r.sizeToFit()
            r.frame = NSRect(x: openButton.frame.maxX + 8, y: y, width: r.frame.width, height: 32)
        }
    }
}
