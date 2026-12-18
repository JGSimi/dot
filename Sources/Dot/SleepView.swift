import AppKit

/// Por cima do terminal de uma sessão fechada e guardada: diz o que ela era e reabre.
final class SleepView: NSView {
    private weak var session: Session?
    private let sky = DotSkyView(style: .sleep)
    private let title = NSTextField(labelWithString: "Sessão fechada")
    private let task = NSTextField(labelWithString: "")
    private let resume = TextButton(symbol: nil, title: "Retomar conversa")
    private let fresh = TextButton(symbol: nil, title: "Começar conversa nova")

    override var isFlipped: Bool { true }

    init(session: Session) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.background.cgColor
        addSubview(sky)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.textColor = Theme.textPrimary
        task.font = .systemFont(ofSize: 13)
        task.textColor = Theme.textSecondary
        task.alignment = .center
        task.lineBreakMode = .byTruncatingTail
        task.stringValue = session.taskTitle ?? ""
        task.toolTip = session.taskTitle
        resume.primary = true
        resume.toolTip = "Retomar conversa (Return)"
        resume.action = { [weak self] in self?.session?.requestWake(fresh: false) }
        fresh.action = { [weak self] in self?.session?.requestWake(fresh: true) }
        // Sem conversa guardada só há uma coisa a fazer.
        let hasConversation = session.conversation != nil
        resume.isHidden = !hasConversation
        fresh.primary = !hasConversation
        fresh.filled = hasConversation
        for v in [title, task, resume, fresh] as [NSView] { addSubview(v) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// O clique no fundo só foca a sessão; nada é selecionado no terminal embaixo.
    override func mouseDown(with event: NSEvent) { session?.terminal.onClick?() }

    override func layout() {
        super.layout()
        title.sizeToFit()
        task.sizeToFit()
        let hasTask = !task.stringValue.isEmpty
        let height = title.frame.height + (hasTask ? 6 + task.frame.height : 0) + 18 + 32
        var y = floor((bounds.height - height) / 2)
        title.frame.origin = NSPoint(x: floor((bounds.width - title.frame.width) / 2), y: y)
        y = title.frame.maxY
        if hasTask {
            let w = max(0, min(task.frame.width, bounds.width - 48))
            task.frame = NSRect(x: floor((bounds.width - w) / 2), y: y + 6, width: w, height: task.frame.height)
            y = task.frame.maxY
        }
        let buttons = [resume, fresh].filter { !$0.isHidden }
        for b in buttons { b.sizeToFit(); b.frame.size = NSSize(width: b.frame.width + 8, height: 32) }
        var x = floor((bounds.width - buttons.map(\.frame.width).reduce(CGFloat(buttons.count - 1) * 8, +)) / 2)
        for b in buttons {
            b.frame.origin = NSPoint(x: x, y: y + 18)
            x += b.frame.width + 8
        }
        sky.frame = bounds
        sky.quiet = [title, task, resume, fresh].filter { !$0.isHidden }.reduce(NSRect.null) { $0.union($1.frame) }
    }
}
