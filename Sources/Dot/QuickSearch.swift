import AppKit

extension SessionActivity {
    var label: String {
        switch self {
        case .idle: return ""
        case .working: return "Trabalhando"
        case .ready: return "Pronta"
        case .attention: return "Precisa de você"
        }
    }
}

/// Os nomes das sessões são únicos na janela. Resolver o destino ao confirmar
/// também cobre uma sessão que terminou enquanto a busca estava aberta.
struct SearchResult {
    enum Destination: Hashable {
        case session(String)
        case newDot, createProject, globalClaude, globalCodex, claude, codex, resumeClaude, resumeCodex, explorer, brain, board, localhost, canvas, finder
    }

    let destination: Destination
    let title: String
    var detail = ""
    var symbol: String?
    var project: String?
    var activity = SessionActivity.idle
    var shortcut = ""
    var keywords = ""

    private static func normalized(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
    }

    static func filter(_ results: [Self], by query: String) -> [Self] {
        let words = normalized(query).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return results }
        return results.filter { item in
            let haystack = normalized([item.title, item.detail, item.keywords, item.activity.label,
                                       item.project ?? ""].joined(separator: " "))
            return words.allSatisfy { haystack.contains($0) }
        }
    }

    @MainActor static func items(dots: [Dot], current: Session?, canvas: Bool, brain: Bool, board: Bool = false,
                                 explorer: Bool, localhost: Bool) -> [Self] {
        var sessions = dots.flatMap { dot in
            dot.sessions.map { session in
                let title = session.taskTitle ?? session.handle
                let context = session.taskTitle == nil ? dot.name : session.handle
                return Self(destination: .session(session.handle), title: title,
                            detail: "\(context)  ·  \(session.tool.name)", project: dot.name,
                            activity: session.activity, shortcut: session === current ? "Atual" : session.asleep ? "Fechada" : "",
                            keywords: "sessão \(session.handle)")
            }
        }
        func priority(_ item: Self) -> Int {
            if item.activity == .attention { return 0 }
            if item.activity == .ready { return 1 }
            return item.shortcut.isEmpty ? 2 : item.shortcut == "Atual" ? 3 : 4
        }
        sessions.sort { priority($0) < priority($1) }
        var actions = [
            Self(destination: .newDot, title: "Abrir projeto", symbol: "folder.badge.plus", shortcut: "⌘N", keywords: "novo dot pasta"),
            Self(destination: .codex, title: "Nova sessão com Codex", symbol: "plus", shortcut: "⇧⌘T"),
            Self(destination: .claude, title: "Nova sessão com Claude", symbol: "plus", shortcut: "⌘T"),
            Self(destination: .resumeCodex, title: "Retomar conversa com Codex", symbol: "clock.arrow.circlepath"),
            Self(destination: .resumeClaude, title: "Retomar conversa com Claude", symbol: "clock.arrow.circlepath"),
            Self(destination: .createProject, title: "Criar projeto", symbol: "plus.rectangle.on.folder", shortcut: "⇧⌘N", keywords: "novo dot pasta"),
            Self(destination: .globalClaude, title: "Nova sessão sem projeto com Claude", symbol: "house", shortcut: "⌥⌘T", keywords: "global"),
            Self(destination: .globalCodex, title: "Nova sessão sem projeto com Codex", symbol: "house", shortcut: "⌥⇧⌘T", keywords: "global"),
            Self(destination: .brain, title: brain ? "Fechar Brain" : "Abrir Brain", symbol: "brain", shortcut: "⌘J", keywords: "notas memória"),
            Self(destination: .board, title: board ? "Fechar lousa" : "Abrir lousa", symbol: "scribble", shortcut: "⌘D", keywords: "quadro desenhar rabiscar")
        ]
        if current != nil {
            actions += [
                Self(destination: .explorer, title: explorer ? "Ocultar arquivos" : "Mostrar arquivos", symbol: "folder", shortcut: "⌘B", keywords: "explorador"),
                Self(destination: .localhost, title: localhost ? "Fechar navegador" : "Abrir navegador", symbol: "globe", shortcut: "⌘L", keywords: "servidor localhost site web"),
                Self(destination: .canvas, title: canvas ? "Expandir sessão" : "Voltar ao canvas", symbol: "rectangle.3.group", shortcut: "⌘E", keywords: "workflow"),
                Self(destination: .finder, title: "Mostrar projeto no Finder", symbol: "arrow.up.forward.app", shortcut: "⇧⌘R")
            ]
        }
        return sessions + actions
    }
}

/// Busca local. O campo mantém o foco enquanto as setas movem a seleção.
final class QuickSearch: NSView, NSTextFieldDelegate {
    var onFinish: ((SearchResult.Destination?) -> Void)?
    private let sky = DotSkyView(style: .search)
    private let panel = FlippedView()
    private let search = NSTextField()
    private let magnifier = NSImageView()
    private let close = HeaderButton(symbol: "xmark", label: "Fechar busca (Esc)")
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let empty = NSTextField(labelWithString: "Nenhum resultado")
    private let clear = TextButton(symbol: nil, title: "Limpar busca")
    private let hint = NSTextField(labelWithString: "↑ ↓  Navegar       ↩  Abrir       esc  Fechar")
    private var items: [SearchResult] = []
    private var results: [SearchResult] = []
    private var rows: [SearchRow] = []
    private var selection = 0
    private var reveal = false
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        sky.autoresizingMask = [.width, .height]
        sky.frame = bounds
        addSubview(sky)
        panel.wantsLayer = true
        panel.layer?.backgroundColor = Theme.sidebar.cgColor
        panel.layer?.cornerRadius = Radius.hud
        panel.layer?.cornerCurve = .continuous
        panel.layer?.shadowColor = NSColor.black.cgColor
        panel.layer?.shadowOpacity = 0.42
        panel.layer?.shadowRadius = 24
        panel.layer?.shadowOffset = CGSize(width: 0, height: -8)
        addSubview(panel)

        magnifier.image = .dots("magnifyingglass", side: 18)
        magnifier.contentTintColor = Theme.icon
        search.isBordered = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 16)
        search.textColor = Theme.textPrimary
        search.placeholderAttributedString = NSAttributedString(string: "Buscar sessões e ações", attributes: [.foregroundColor: Theme.textSecondary])
        search.setAccessibilityLabel("Buscar sessões e ações")
        search.cell?.usesSingleLineMode = true
        search.cell?.isScrollable = true
        search.delegate = self
        close.action = { [weak self] in self?.onFinish?(nil) }
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        empty.textColor = Theme.textPrimary
        empty.font = .systemFont(ofSize: 14, weight: .medium)
        clear.action = { [weak self] in self?.reset() }
        hint.font = .systemFont(ofSize: 11.5)
        hint.textColor = Theme.textSecondary
        for v in [magnifier, search, close, scroll, empty, clear, hint] as [NSView] { panel.addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func focus() { window?.makeFirstResponder(search) }

    func update(_ items: [SearchResult]) {
        let previous = results.indices.contains(selection) ? results[selection].destination : nil
        self.items = items
        filter(keeping: previous)
    }

    private func reset() {
        search.stringValue = ""
        filter()
        focus()
    }

    func controlTextDidChange(_ obj: Notification) { filter() }

    private func filter(keeping previous: SearchResult.Destination? = nil) {
        results = SearchResult.filter(items, by: search.stringValue)
        selection = results.firstIndex { $0.destination == previous } ?? 0
        while rows.count > results.count { rows.removeLast().removeFromSuperview() }
        for (i, item) in results.enumerated() {
            if i == rows.count {
                let row = SearchRow()
                row.choose = { [weak self] in self?.choose(i) }
                list.addSubview(row)
                rows.append(row)
            }
            rows[i].update(item, selected: i == selection)
        }
        empty.isHidden = !results.isEmpty
        clear.isHidden = !results.isEmpty
        scroll.isHidden = results.isEmpty
        hint.isHidden = results.isEmpty
        reveal = true
        needsLayout = true
    }

    private func choose(_ i: Int) {
        guard results.indices.contains(i) else { return }
        onFinish?(results[i].destination)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(moveDown(_:)), #selector(moveUp(_:)), #selector(insertTab(_:)), #selector(insertBacktab(_:)):
            guard !rows.isEmpty else { return true }
            let step = sel == #selector(moveDown(_:)) || sel == #selector(insertTab(_:)) ? 1 : -1
            rows[selection].selected = false
            selection = (selection + step + rows.count) % rows.count
            let row = rows[selection]
            row.selected = true
            list.scrollToVisible(row.frame)
            NSAccessibility.post(element: self, notification: .announcementRequested,
                                 userInfo: [.announcement: row.accessibilityLabel() ?? "", .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        case #selector(insertNewline(_:)): choose(selection)
        case #selector(cancelOperation(_:)): onFinish?(nil)
        default: return false
        }
        return true
    }

    override func mouseDown(with event: NSEvent) {
        if !panel.frame.contains(convert(event.locationInWindow, from: nil)) { onFinish?(nil) }
        else { focus() }
    }

    override func layout() {
        super.layout()
        let w = min(584, max(0, bounds.width - 32))
        let total = rows.reduce(CGFloat.zero) { $0 + $1.height }
        let h = min(bounds.height - 32, 470, results.isEmpty ? 178 : 92 + total)
        let top = floor(min((bounds.height - h) / 2, bounds.height * 0.16))
        panel.frame = NSRect(x: floor((bounds.width - w) / 2), y: top, width: w, height: h)
        magnifier.frame = NSRect(x: 16, y: 16, width: 22, height: 22)
        search.frame = NSRect(x: 46, y: 16, width: w - 98, height: 23)
        close.frame = NSRect(x: w - 42, y: 13, width: 28, height: 28)
        scroll.frame = NSRect(x: 6, y: 54, width: w - 12, height: h - 92)
        list.frame.size = NSSize(width: scroll.contentSize.width, height: total)
        var y: CGFloat = 0
        for row in rows {
            row.frame = NSRect(x: 0, y: y, width: list.bounds.width, height: row.height)
            y += row.height
        }
        if reveal, rows.indices.contains(selection) {
            list.scrollToVisible(rows[selection].frame)
            reveal = false
        }
        empty.sizeToFit()
        clear.sizeToFit()
        empty.frame.origin = NSPoint(x: (w - empty.frame.width) / 2, y: 75)
        clear.frame.origin = NSPoint(x: (w - clear.frame.width) / 2, y: 106)
        hint.sizeToFit()
        hint.frame.origin = NSPoint(x: 18, y: h - 27)
    }
}

private final class SearchRow: HoverView {
    var choose: (() -> Void)?
    var selected = false { didSet { refreshHighlight() } }
    var height: CGFloat { detail.isHidden ? 38 : 54 }
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let suffix = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        highlight.cornerRadius = Radius.row
        title.font = .systemFont(ofSize: 13.5, weight: .medium)
        title.textColor = Theme.textPrimary
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = Theme.textSecondary
        suffix.font = .systemFont(ofSize: 12, weight: .medium)
        for field in [title, detail, suffix] {
            field.lineBreakMode = .byTruncatingTail
            addSubview(field)
        }
        addSubview(icon)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ item: SearchResult, selected: Bool) {
        self.selected = selected
        title.stringValue = item.title
        detail.stringValue = item.detail
        detail.isHidden = item.detail.isEmpty
        icon.image = .dots(item.symbol ?? "terminal", side: 15)
        icon.contentTintColor = item.project.map(Theme.accent(for:)) ?? Theme.icon
        suffix.stringValue = item.activity == .idle ? item.shortcut : item.activity.label
        switch item.activity {
        case .attention: suffix.textColor = Theme.attention
        case .ready: suffix.textColor = Theme.ready
        default: suffix.textColor = Theme.textSecondary
        }
        toolTip = [item.title, item.detail, suffix.stringValue].filter { !$0.isEmpty }.joined(separator: " · ")
        setAccessibilityLabel(toolTip)
        needsLayout = true
    }

    override func refreshHighlight() {
        highlight.backgroundColor = NSColor.white.withAlphaComponent(selected ? 0.12 : hovering ? 0.06 : 0).cgColor
        setAccessibilitySelected(selected)
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 10, y: bounds.midY - 11, width: 24, height: 22)
        suffix.sizeToFit()
        suffix.frame.origin = NSPoint(x: bounds.width - suffix.frame.width - 14, y: bounds.midY - suffix.frame.height / 2)
        let width = max(0, suffix.frame.minX - 54)
        title.frame = NSRect(x: 44, y: detail.isHidden ? 10 : 9, width: width, height: 18)
        detail.frame = NSRect(x: 44, y: 29, width: width, height: 16)
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { choose?() }
    }

    override func accessibilityPerformPress() -> Bool { choose?(); return true }
}
