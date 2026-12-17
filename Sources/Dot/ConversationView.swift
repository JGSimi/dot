import AppKit

/// Conversa entre duas sessões conectadas: quem mandou, quando, o texto e como chegou.
final class ConversationPanel: NSView {
    static let width: CGFloat = 400
    private static let maxListHeight: CGFloat = 360
    private static let pad: CGFloat = 16

    var onDisconnect: (() -> Void)?
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let separator = NSView()
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let empty = NSTextField(wrappingLabelWithString: "")
    private let disconnect = TextButton(symbol: "xmark", title: "Desconectar sessões")

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 200))
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.lineBreakMode = .byTruncatingMiddle
        subtitle.font = NSFont.systemFont(ofSize: 11)
        subtitle.textColor = Theme.textSecondary
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.maximumNumberOfLines = 2
        subtitle.usesSingleLineMode = false
        subtitle.cell?.wraps = false
        separator.wantsLayer = true
        separator.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = list
        empty.font = NSFont.systemFont(ofSize: 12)
        empty.textColor = Theme.textSecondary
        empty.isSelectable = false
        empty.stringValue = "Nenhuma mensagem ainda. Quando uma das sessões usar dot_send, a conversa aparece aqui."
        disconnect.tint = Theme.attention
        disconnect.action = { [weak self] in self?.onDisconnect?() }
        disconnect.setAccessibilityLabel("Desconectar sessões")
        for v in [title, subtitle, separator, scroll, empty, disconnect] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func reload(_ link: Connection, messages: [LinkMessage]) {
        let pad = Self.pad, inner = Self.width - pad * 2
        title.stringValue = "\(link.a.handle) e \(link.b.handle)"
        subtitle.stringValue = [link.a, link.b].map { "\($0.handle) · \($0.tool.name) · \(Links.shortState($0))" }.joined(separator: "\n")
        var y: CGFloat = 14
        title.frame = NSRect(x: pad, y: y, width: inner, height: 17); y += 19
        subtitle.frame = NSRect(x: pad, y: y, width: inner, height: 30); y += 30 + 12
        separator.frame = NSRect(x: 0, y: y, width: Self.width, height: 1); y += 1

        list.subviews.forEach { $0.removeFromSuperview() }
        empty.isHidden = !messages.isEmpty
        scroll.isHidden = messages.isEmpty
        if messages.isEmpty {
            empty.preferredMaxLayoutWidth = inner
            let h = empty.sizeThatFits(NSSize(width: inner, height: 1000)).height
            empty.frame = NSRect(x: pad, y: y + 14, width: inner, height: h)
            y += 14 + h + 14
        } else {
            var ly: CGFloat = 12
            for m in messages {
                let row = MessageRow(m, tools: [link.a.handle: link.a.tool, link.b.handle: link.b.tool], width: inner)
                row.frame.origin = NSPoint(x: pad, y: ly)
                list.addSubview(row)
                ly += row.frame.height + 14
            }
            list.frame = NSRect(x: 0, y: 0, width: Self.width, height: ly)
            let h = min(ly, Self.maxListHeight)
            scroll.frame = NSRect(x: 0, y: y, width: Self.width, height: h)
            y += h
            // A mais nova embaixo, à vista.
            list.scroll(NSPoint(x: 0, y: max(0, ly - h)))
        }
        let sep2 = y
        disconnect.sizeToFit()
        disconnect.frame.origin = NSPoint(x: pad - 4, y: sep2 + 10)
        y = sep2 + 10 + disconnect.frame.height + 10
        setFrameSize(NSSize(width: Self.width, height: y))
    }

    private final class FlippedView: NSView { override var isFlipped: Bool { true } }

    /// Uma mensagem: de quem para quem, hora e como chegou; embaixo, o texto (selecionável).
    private final class MessageRow: NSView {
        override var isFlipped: Bool { true }

        init(_ m: LinkMessage, tools: [String: SessionTool], width: CGFloat) {
            super.init(frame: .zero)
            let names = NSMutableAttributedString()
            let bold = NSFont.systemFont(ofSize: 11, weight: .semibold)
            names.append(NSAttributedString(string: m.from, attributes: [.font: bold, .foregroundColor: tools[m.from]?.color ?? Theme.textPrimary]))
            names.append(NSAttributedString(string: "  →  ", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.textSecondary]))
            names.append(NSAttributedString(string: m.to, attributes: [.font: bold, .foregroundColor: tools[m.to]?.color ?? Theme.textPrimary]))
            let header = NSTextField(labelWithAttributedString: names)
            header.lineBreakMode = .byTruncatingMiddle
            header.frame = NSRect(x: 0, y: 0, width: width, height: 15)
            let body = NSTextField(wrappingLabelWithString: m.text)
            body.font = NSFont.systemFont(ofSize: 12)
            body.textColor = Theme.textPrimary
            body.isSelectable = true
            body.preferredMaxLayoutWidth = width
            let h = body.sizeThatFits(NSSize(width: width, height: 10_000)).height
            body.frame = NSRect(x: 0, y: 19, width: width, height: h)
            let when = m.date.formatted(date: Calendar.current.isDateInToday(m.date) ? .omitted : .abbreviated, time: .shortened)
            let foot = NSMutableAttributedString(string: when + " · ", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Theme.textSecondary])
            foot.append(NSAttributedString(string: Self.state(m.state), attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: Self.stateColor(m.state)]))
            let footer = NSTextField(labelWithAttributedString: foot)
            footer.lineBreakMode = .byTruncatingTail
            footer.frame = NSRect(x: 0, y: 19 + h + 3, width: width, height: 15)
            for v in [header, body, footer] { addSubview(v) }
            frame.size = NSSize(width: width, height: 19 + h + 3 + 15)
            setAccessibilityElement(true)
            setAccessibilityLabel("\(m.from) para \(m.to), \(when), \(Self.state(m.state)): \(m.text)")
        }

        required init?(coder: NSCoder) { fatalError() }

        static func state(_ s: LinkMessage.State) -> String {
            switch s {
            case .queued: return "na fila"
            case .prompt: return "entregue no prompt"
            case .context: return "entregue durante o trabalho"
            case .dropped: return "não entregue"
            }
        }

        static func stateColor(_ s: LinkMessage.State) -> NSColor {
            switch s {
            case .queued: return Theme.textSecondary
            case .prompt, .context: return Theme.ready
            case .dropped: return Theme.attention
            }
        }
    }
}

/// Popover da conversa, aberto ao clicar numa ligação do canvas. Acompanha mensagens novas enquanto aberto.
final class ConversationPopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let panel = ConversationPanel()
    private var observer: Any?
    private var link: Connection?
    private var messages: (() -> [LinkMessage])?
    var isShown: Bool { popover.isShown }

    override init() {
        super.init()
        let vc = NSViewController()
        vc.view = panel
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
        observer = NotificationCenter.default.addObserver(forName: LinkStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    @MainActor
    func show(_ link: Connection, at rect: NSRect, in view: NSView, messages: @escaping () -> [LinkMessage], disconnect: @escaping () -> Void) {
        self.link = link
        self.messages = messages
        panel.onDisconnect = { [weak self] in
            self?.popover.close()
            disconnect()
        }
        reload()
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    }

    @MainActor
    private func reload() {
        guard let link, let messages else { return }
        panel.reload(link, messages: messages())
        popover.contentSize = panel.frame.size
    }

    func close() { popover.close() }

    /// Depuração: o painel em PNG (o popover fica fora da janela e do `--snapshot`).
    func snapshot(to url: URL) {
        guard let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) else { return }
        // Sem o material do popover, o texto claro sumiria no PNG: fundo escuro só no print.
        panel.wantsLayer = true
        panel.layer?.backgroundColor = Theme.sidebar.cgColor
        panel.cacheDisplay(in: panel.bounds, to: rep)
        panel.layer?.backgroundColor = nil
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    func popoverDidClose(_ notification: Notification) {
        link = nil
        messages = nil
    }
}
