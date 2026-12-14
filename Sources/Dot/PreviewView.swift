import AppKit
import Quartz
import UniformTypeIdentifiers

/// Painel à direita da sessão com a pré-visualização do arquivo.
/// Texto/código: visualização própria, monoespaçada. Outros formatos: Quick Look.
/// Sem suporte: mensagem com "Abrir com…". Acompanha mudanças no arquivo (o claude editando).
final class PreviewView: NSView {
    static let minWidth: CGFloat = 300

    private(set) var url: URL?
    var onClose: (() -> Void)?
    var onResize: ((CGFloat) -> Void)?   // delta em pontos ao arrastar a borda

    private let divider = PreviewDivider()
    private let header = NSView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let openWithButton = HeaderButton(symbol: "arrow.up.forward.app", label: "Abrir com…")
    private let closeButton = HeaderButton(symbol: "xmark", label: "Fechar visualização")
    private let body = NSView()

    private let textScroll = NSTextView.scrollableTextView()
    private var textView: NSTextView { textScroll.documentView as! NSTextView }
    private var quickLook: QLPreviewView?
    private let unsupported = UnsupportedView()

    private var watcher: DispatchSourceFileSystemObject?
    private var baseDirectory: URL?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.explorer.cgColor

        nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        nameLabel.textColor = NSColor(white: 1, alpha: 0.88)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.font = NSFont.systemFont(ofSize: 11)
        pathLabel.textColor = NSColor(white: 1, alpha: 0.4)
        pathLabel.lineBreakMode = .byTruncatingHead
        header.addSubview(nameLabel)
        header.addSubview(pathLabel)
        header.addSubview(openWithButton)
        header.addSubview(closeButton)
        openWithButton.action = { [weak self] in self?.showOpenWithMenu() }
        closeButton.action = { [weak self] in self?.onClose?() }
        addSubview(header)
        addSubview(body)

        textScroll.drawsBackground = false
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.scrollerStyle = .overlay
        let tv = textView
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 14, height: 10)
        tv.font = Theme.font(size: 12)
        tv.textColor = Theme.foreground
        tv.isAutomaticLinkDetectionEnabled = false
        tv.textContainer?.widthTracksTextView = true
        body.addSubview(textScroll)

        unsupported.onOpenWith = { [weak self] view in self?.showOpenWithMenu(from: view) }
        body.addSubview(unsupported)

        divider.onDrag = { [weak self] dx in self?.onResize?(dx) }
        addSubview(divider)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width
        divider.frame = NSRect(x: 0, y: 0, width: 6, height: bounds.height)
        header.frame = NSRect(x: 0, y: 0, width: w, height: 48)
        closeButton.frame = NSRect(x: w - 12 - 28, y: 12, width: 28, height: 28)
        openWithButton.frame = NSRect(x: closeButton.frame.minX - 4 - 28, y: 12, width: 28, height: 28)
        let textW = openWithButton.frame.minX - 16 - 8
        nameLabel.frame = NSRect(x: 16, y: 9, width: textW, height: 17)
        pathLabel.frame = NSRect(x: 16, y: 26, width: textW, height: 15)
        body.frame = NSRect(x: 0, y: 48, width: w, height: bounds.height - 48)
        for v in body.subviews { v.frame = body.bounds }
    }

    /// Esc fecha a visualização quando o foco está nela.
    override func cancelOperation(_ sender: Any?) { onClose?() }

    // MARK: - Mostrar arquivo

    func show(_ url: URL, base: URL?) {
        self.url = url
        baseDirectory = base
        nameLabel.stringValue = url.lastPathComponent
        var rel = url.deletingLastPathComponent().path
        if let base, rel.hasPrefix(base.path) { rel = base.lastPathComponent + rel.dropFirst(base.path.count) }
        pathLabel.stringValue = rel.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        pathLabel.toolTip = url.path
        load()
        watch()
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        quickLook?.close()
        quickLook?.removeFromSuperview()
        quickLook = nil
        url = nil
    }

    private enum Kind { case text(String, truncated: Bool), quickLook, unsupported, missing }

    private func classify(_ url: URL) -> Kind {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)

        // Mídia e documentos ricos: Quick Look faz melhor que texto.
        if let t = type, Self.quickLookTypes.contains(where: { t.conforms(to: $0) }) || Self.quickLookIdentifiers.contains(where: { t.identifier.contains($0) }) {
            return .quickLook
        }
        // Qualquer coisa que seja texto de verdade (inclusive sem extensão) vira texto.
        if let text = Self.readText(url) { return text }
        return .unsupported
    }

    private static let quickLookTypes: [UTType] = [
        .image, .pdf, .audiovisualContent, .audio, .movie, .rtf, .rtfd, .html, .spreadsheet, .presentation,
        .font, .threeDContent, .usdz, .epub, .webArchive,
    ]
    private static let quickLookIdentifiers = ["openxmlformats", "com.microsoft.", "com.apple.iwork", "com.apple.keynote",
                                               "com.apple.pages", "com.apple.numbers", "org.oasis-open.opendocument"]

    private static let textLimit = 2_000_000

    private static func readText(_ url: URL) -> Kind? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let data = (try? h.read(upToCount: textLimit + 1)) ?? Data()
        if data.prefix(8192).contains(0) { return nil }   // NUL = binário
        let truncated = data.count > textLimit
        let slice = truncated ? data.prefix(textLimit) : data
        guard let s = String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) else { return nil }
        return .text(s, truncated: truncated)
    }

    private func load() {
        guard let url else { return }
        let kind = classify(url)
        textScroll.isHidden = true
        unsupported.isHidden = true
        quickLook?.isHidden = true

        switch kind {
        case .text(let s, let truncated):
            textScroll.isHidden = false
            let shown = truncated ? s + "\n\n[arquivo grande: mostrando só o começo]" : s
            let attrs: [NSAttributedString.Key: Any] = [.font: Theme.font(size: 12), .foregroundColor: Theme.foreground]
            let keepScroll = textScroll.contentView.bounds.origin
            textView.textStorage?.setAttributedString(NSAttributedString(string: shown, attributes: attrs))
            textScroll.contentView.scroll(to: keepScroll)
        case .quickLook:
            let ql = quickLook ?? {
                let v = QLPreviewView(frame: body.bounds, style: .normal)!
                v.shouldCloseWithWindow = false
                v.autoresizingMask = [.width, .height]
                body.addSubview(v)
                quickLook = v
                return v
            }()
            ql.isHidden = false
            if (ql.previewItem as? NSURL) as URL? == url { ql.refreshPreviewItem() } else { ql.previewItem = url as NSURL }
        case .unsupported:
            unsupported.isHidden = false
            unsupported.show(url, missing: false)
        case .missing:
            unsupported.isHidden = false
            unsupported.show(url, missing: true)
        }
        needsLayout = true
    }

    /// Recarrega quando o arquivo muda. Editores e o claude costumam trocar o arquivo inteiro
    /// (renomear por cima), então o vigia é refeito depois de cada evento.
    private func watch() {
        watcher?.cancel()
        watcher = nil
        guard let url else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            let replaced = !src.data.intersection([.delete, .rename]).isEmpty
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard self.url == url else { return }
                self.load()
                if replaced { self.watch() }
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    // MARK: - Abrir com…

    private func showOpenWithMenu(from view: NSView? = nil) {
        guard let url else { return }
        let menu = NSMenu()
        let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
        let defaultApp = NSWorkspace.shared.urlForApplication(toOpen: url)
        for app in apps.prefix(15) {
            var title = FileManager.default.displayName(atPath: app.path)
            if app == defaultApp { title += " (padrão)" }
            let item = ClosureMenuItem(title) {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
            let icon = NSWorkspace.shared.icon(forFile: app.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !apps.isEmpty { menu.addItem(.separator()) }
        menu.addItem(ClosureMenuItem("Outro app…") {
            let panel = NSOpenPanel()
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
            panel.allowedContentTypes = [.application]
            panel.prompt = "Abrir com este app"
            if panel.runModal() == .OK, let app = panel.url {
                NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
        })
        menu.addItem(ClosureMenuItem("Mostrar no Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        let anchor = view ?? openWithButton
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }
}

// MARK: - Sem suporte

final class UnsupportedView: NSView {
    var onOpenWith: ((NSView) -> Void)?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let button = NSButton(title: "Abrir com…", target: nil, action: nil)

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.textColor = NSColor(white: 1, alpha: 0.85)
        title.alignment = .center
        detail.font = NSFont.systemFont(ofSize: 12)
        detail.textColor = NSColor(white: 1, alpha: 0.45)
        detail.alignment = .center
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.keyEquivalent = "\r"
        button.target = self
        button.action = #selector(openWith)
        for v in [icon, title, detail, button] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ url: URL, missing: Bool) {
        icon.image = NSWorkspace.shared.icon(forFile: url.path)
        if missing {
            title.stringValue = "Este arquivo não existe mais."
            detail.stringValue = "Ele pode ter sido apagado ou renomeado."
            button.isHidden = true
        } else {
            title.stringValue = "Não dá para visualizar este arquivo aqui."
            let type = (try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription) ?? url.pathExtension
            detail.stringValue = type
            button.isHidden = false
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let cx = bounds.midX, top = max(40, bounds.midY - 110)
        icon.frame = NSRect(x: cx - 32, y: top, width: 64, height: 64)
        title.frame = NSRect(x: 20, y: top + 80, width: bounds.width - 40, height: 18)
        detail.frame = NSRect(x: 20, y: top + 102, width: bounds.width - 40, height: 16)
        button.sizeToFit()
        let bw = max(button.frame.width, 140)
        button.frame = NSRect(x: cx - bw / 2, y: top + 134, width: bw, height: button.frame.height)
    }

    @objc private func openWith() { onOpenWith?(button) }
}

// MARK: - Botão do cabeçalho

final class HeaderButton: HoverView {
    var action: (() -> Void)?
    private let icon = NSImageView()

    init(symbol: String, label: String) {
        super.init(frame: .zero)
        highlight.cornerRadius = 7
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        icon.contentTintColor = NSColor(white: 1, alpha: 0.5)
        addSubview(icon)
        toolTip = label
        setAccessibilityLabel(label)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func refreshHighlight() {
        super.refreshHighlight()
        icon.contentTintColor = NSColor(white: 1, alpha: hovering ? 0.9 : 0.5)
    }

    override func layout() { super.layout(); icon.frame = bounds }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
}

// MARK: - Borda arrastável

final class PreviewDivider: NSView {
    var onDrag: ((CGFloat) -> Void)?
    private var lastX: CGFloat = 0

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

    override func mouseDown(with event: NSEvent) { lastX = event.locationInWindow.x }

    override func mouseDragged(with event: NSEvent) {
        let x = event.locationInWindow.x
        onDrag?(lastX - x)
        lastX = x
    }
}
