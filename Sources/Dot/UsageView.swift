import AppKit

/// Anel de uso de uma ferramenta na lateral: o arco é a janela mais perto do limite (5 h ou semana) e o número
/// no meio é o percentual. Passar o mouse diz qual janela é e quando renova; clicar abre os detalhes de todas.
final class UsageTile: HoverView {
    private(set) var report: UsageReport?
    var onClick: ((UsageTile) -> Void)?

    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    private let number = CATextLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        for l in [track, arc] {
            l.fillColor = nil
            l.lineWidth = 2.5
            l.lineCap = .round
            layer?.addSublayer(l)
        }
        track.strokeColor = NSColor(white: 1, alpha: 0.12).cgColor
        number.alignmentMode = .center
        number.font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        number.fontSize = 9
        number.foregroundColor = Theme.textPrimary.cgColor
        layer?.addSublayer(number)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Título e detalhe da etiqueta flutuante.
    var tagText: (String, String?) {
        guard let r = report else { return ("Uso do plano", nil) }
        guard let w = r.peak else { return ("\(r.short) · \(r.error ?? "sem dados")", nil) }
        let title = "\(r.short) · \(Int(w.percent.rounded()))% · \(w.label.prefix(1).lowercased() + w.label.dropFirst())"
        return (title, w.resetsAt.map { UsageDate.resetText($0) })
    }

    func update(_ r: UsageReport) {
        report = r
        let p = r.peak?.percent ?? 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        arc.strokeColor = UsageColors.level(p, base: r.color).cgColor
        arc.strokeEnd = r.peak == nil ? 0 : max(0.02, p / 100)
        number.string = r.peak == nil ? "–" : "\(Int(p.rounded()))"
        number.foregroundColor = (r.error != nil && r.peak == nil ? Theme.textSecondary : Theme.textPrimary).cgColor
        CATransaction.commit()
        let (t, d) = tagText
        setAccessibilityLabel(d.map { "\(t), \($0)" } ?? t)
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let d: CGFloat = 22
        let r = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
        // Começa no topo e anda no sentido horário (a vista é virada: y cresce para baixo).
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: d / 2, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: false)
        for l in [track, arc] { l.frame = bounds; l.path = path }
        number.contentsScale = window?.backingScaleFactor ?? 2
        number.frame = NSRect(x: 0, y: bounds.midY - 6, width: bounds.width, height: 12)
        CATransaction.commit()
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?(self) }
    }
}

/// Detalhes do uso de todas as ferramentas: uma barra por janela de limite, com o quanto falta para renovar.
final class UsagePanel: NSView {
    static let width: CGFloat = 300
    var onRefresh: (() -> Void)?
    private let refreshButton = TextButton(symbol: "arrow.clockwise", title: "Atualizar uso")
    private var rows: [NSView] = []

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        refreshButton.action = { [weak self] in self?.onRefresh?() }
        addSubview(refreshButton)
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func label(_ s: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = Theme.textPrimary) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.isSelectable = false
        return l
    }

    func reload() {
        rows.forEach { $0.removeFromSuperview() }
        rows = []
        let m = UsageMonitor.shared
        let pad: CGFloat = 16, inner = Self.width - pad * 2
        var y: CGFloat = 14

        func place(_ v: NSView, height: CGFloat? = nil, x: CGFloat = pad, width: CGFloat = inner) {
            if let l = v as? NSTextField { l.preferredMaxLayoutWidth = width }
            let h = height ?? (v as? NSTextField)?.sizeThatFits(NSSize(width: width, height: 1000)).height ?? 0
            v.frame = NSRect(x: x, y: y, width: width, height: h)
            addSubview(v); rows.append(v)
        }

        if m.reports.isEmpty {
            let empty = label(m.refreshing ? "Lendo o uso do plano…"
                              : "Nenhuma ferramenta com plano encontrada. O Dot lê o uso do Claude Code e do Codex.",
                              color: Theme.textSecondary)
            place(empty); y += empty.frame.height + 14
        }

        for (i, r) in m.reports.enumerated() {
            if i > 0 {
                let sep = NSView(); sep.wantsLayer = true
                sep.layer?.backgroundColor = NSColor(white: 1, alpha: 0.08).cgColor
                place(sep, height: 1); y += 14
            }
            let name = label(r.name, size: 13, weight: .semibold)
            place(name, width: inner * 0.6)
            if let plan = r.plan {
                let pl = label(plan, color: Theme.textSecondary)
                pl.alignment = .right
                place(pl, x: pad + inner * 0.4, width: inner * 0.6)
            }
            y += name.frame.height + 10

            for w in r.windows {
                let title = label(w.label)
                place(title, width: inner - 50)
                let pct = label("\(Int(w.percent.rounded()))%", weight: .semibold)
                pct.alignment = .right
                place(pct, x: pad + inner - 50, width: 50)
                y += title.frame.height + 5

                let bar = UsageBar(percent: w.percent, color: UsageColors.level(w.percent, base: r.color))
                place(bar, height: 6); y += 6 + 5
                if let reset = w.resetsAt {
                    let rl = label(UsageDate.resetText(reset), size: 11, color: Theme.textSecondary)
                    place(rl); y += rl.frame.height
                }
                y += 12
            }
            if let e = r.error {
                let el = label(e, size: 11, color: UsageColors.warn)
                place(el); y += el.frame.height + 8
            }
            let src = r.fromLocalLog ? "Da última resposta do \(r.short), às \(UsageDate.clock(r.asOf))"
                                     : "Atualizado às \(UsageDate.clock(r.asOf))"
            let sl = label(src, size: 11, color: Theme.textSecondary)
            place(sl); y += sl.frame.height + 14
        }

        refreshButton.title = m.refreshing ? "Atualizando…" : "Atualizar uso"
        refreshButton.sizeToFit()
        refreshButton.frame.origin = NSPoint(x: pad - 4, y: y)
        y += refreshButton.frame.height + 12
        setFrameSize(NSSize(width: Self.width, height: y))
    }
}

/// Barra fina de progresso (pílula).
final class UsageBar: NSView {
    private let fill = CALayer()
    private let percent: Double

    init(percent: Double, color: NSColor) {
        self.percent = percent
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 1, alpha: 0.1).cgColor
        fill.backgroundColor = color.cgColor
        layer?.addSublayer(fill)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.cornerRadius = Radius.pill(bounds.height)
        fill.cornerRadius = Radius.pill(bounds.height)
        let w = percent <= 0 ? 0 : max(bounds.height, bounds.width * percent / 100)
        fill.frame = NSRect(x: 0, y: 0, width: w, height: bounds.height)
        CATransaction.commit()
    }
}

/// Popover com o painel; um por janela, reaproveitado.
final class UsagePopover: NSObject, NSPopoverDelegate {
    private let popover = NSPopover()
    private let panel = UsagePanel()
    private var observer: Any?

    override init() {
        super.init()
        let vc = NSViewController()
        vc.view = panel
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.delegate = self
        panel.onRefresh = { UsageMonitor.shared.refresh() }
        observer = NotificationCenter.default.addObserver(forName: UsageMonitor.didChange, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.popover.isShown else { return }
            self.panel.reload()
            self.popover.contentSize = self.panel.frame.size
        }
    }

    func toggle(from view: NSView) {
        if popover.isShown { popover.close(); return }
        panel.reload()
        popover.contentSize = panel.frame.size
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxX)
    }
}
