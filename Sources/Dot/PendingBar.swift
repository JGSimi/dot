import AppKit

/// Barra no alto, no centro da janela (canvas, sessão expandida, brain e lousa): o próximo pedido de permissão com
/// "Aceitar" e "Ver", sessões que precisam de você ou terminaram, e o aceite automático.
/// Substitui o antigo botão do canto do canvas, que só levava até a sessão.
@MainActor
final class PendingBar: NSVisualEffectView {
    var onAccept: ((Session) -> Void)?
    var onShow: ((Session) -> Void)?
    var onToggleAuto: (() -> Void)?

    private let dot = CALayer()
    private let label = NSTextField(labelWithString: "")
    private let accept = TextButton(symbol: nil, title: "Aceitar")
    private let show = TextButton(symbol: nil, title: "Ver")
    private let auto = TextButton(symbol: nil, title: "Aceitar sozinho")
    private var target: Session?
    /// Linha entre as ações do pedido e o interruptor do modo: um clique errado não liga o aceite sozinho.
    private let divider = CALayer()

    static let height: CGFloat = 36

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Radius.panel
        layer?.cornerCurve = .continuous
        dot.cornerRadius = Radius.pill(7)
        layer?.addSublayer(dot)
        divider.backgroundColor = NSColor(white: 1, alpha: 0.14).cgColor
        layer?.addSublayer(divider)
        label.font = NSFont.systemFont(ofSize: 12)
        label.textColor = Theme.textPrimary
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        addSubview(label)
        accept.primary = true
        accept.action = { [weak self] in if let s = self?.target { self?.onAccept?(s) } }
        show.action = { [weak self] in if let s = self?.target { self?.onShow?(s) } }
        auto.action = { [weak self] in self?.onToggleAuto?() }
        for b in [accept, show, auto] { addSubview(b) }
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// `canvas`: sessões prontas só aparecem no canvas (na sessão expandida a barra de sessões já mostra).
    func update(sessions: [Session], current: Session?, canvas: Bool, autoAccept: Bool, lastAuto: String?) {
        // A sessão atual primeiro; depois a ordem da lateral.
        let ordered = sessions.filter { $0 === current } + sessions.filter { $0 !== current }
        let acceptable = ordered.filter(\.canAccept)
        let waiting = ordered.filter { $0.activity == .attention }
        let ready = canvas ? ordered.filter { $0.activity == .ready } : []
        target = acceptable.first ?? waiting.first ?? ready.first
        accept.isHidden = acceptable.isEmpty
        show.isHidden = target == nil
        auto.title = autoAccept ? "Aceitando sozinho" : "Aceitar sozinho"
        auto.tint = autoAccept ? Theme.ready : nil
        auto.toolTip = autoAccept
            ? "Aceitando pedidos de permissão sozinho, menos os que apagam, mexem no git, publicam, enviam dados para fora, pedem administrador ou mexem fora do projeto. Clique para desligar (⌥⌘A)."
            : "Aceitar pedidos de permissão sozinho, menos os perigosos e as perguntas (⌥⌘A). Só sessões com Claude."

        var color = Theme.attention
        if let s = acceptable.first, let r = s.request {
            var more = r.extraLines > 0 ? "  +\(r.extraLines) \(r.extraLines == 1 ? "linha" : "linhas")" : ""
            if acceptable.count > 1 { more += "  · mais \(acceptable.count - 1) \(acceptable.count == 2 ? "pedido" : "pedidos")" }
            label.attributedStringValue = line(s.handle, "\(r.toolName): \(r.summary.isEmpty ? r.tool : r.summary)", more)
            label.toolTip = r.command ?? r.path ?? r.url ?? r.tool
            accept.toolTip = "Aceitar o pedido de \(s.handle) (⌥⌘↩)"
        } else if let s = waiting.first {
            let what = s.request?.isQuestion == true ? "tem uma pergunta" : "precisa de você"
            let more = waiting.count > 1 ? "  +\(waiting.count - 1)" : ""
            label.attributedStringValue = line(s.handle, what, more)
            label.toolTip = nil
        } else if let s = ready.first {
            color = Theme.ready
            let text = ready.count == 1 ? "terminou" : "e mais \(ready.count - 1) terminaram"
            label.attributedStringValue = line(s.handle, text, "")
            label.toolTip = nil
        } else if autoAccept {
            color = Theme.ready
            label.attributedStringValue = line(nil, lastAuto.map { "Último aceito: \($0)" } ?? "Nenhum pedido esperando", "")
            label.toolTip = lastAuto
        }
        show.toolTip = target.map { "Ir para \($0.handle) (⇧⌘K)" }
        dot.backgroundColor = color.cgColor
        isHidden = target == nil && !autoAccept
        needsLayout = true
    }

    private func line(_ handle: String?, _ text: String, _ more: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let font = NSFont.systemFont(ofSize: 12)
        if let handle {
            out.append(NSAttributedString(string: handle + "  ", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: Theme.textPrimary]))
        }
        out.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: Theme.textPrimary]))
        if !more.isEmpty {
            out.append(NSAttributedString(string: more, attributes: [.font: font, .foregroundColor: Theme.textSecondary]))
        }
        return out
    }

    /// Largura que o conteúdo pede, até `limit`.
    func fittingWidth(limit: CGFloat) -> CGFloat {
        let text = ceil(label.attributedStringValue.size().width)
        return min(limit, 14 + 7 + 8 + text + 12 + buttonsWidth + 5)
    }

    private var buttonsWidth: CGFloat {
        var w: CGFloat = 0
        for b in [accept, show, auto] where !b.isHidden { b.sizeToFit(); w += b.frame.width + 2 }
        return w + (accept.isHidden && show.isHidden ? 0 : 17)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dot.frame = CGRect(x: 14, y: (h - 7) / 2, width: 7, height: 7)
        CATransaction.commit()
        var x = bounds.width - 5
        for b in [auto, show, accept] where !b.isHidden {
            b.sizeToFit()
            x -= b.frame.width
            b.frame = NSRect(x: x, y: 5, width: b.frame.width, height: 26)
            x -= 2
            if b === auto && !(accept.isHidden && show.isHidden) {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                divider.frame = CGRect(x: x - 7, y: 10, width: 1, height: h - 20)
                CATransaction.commit()
                x -= 17
            }
        }
        divider.isHidden = accept.isHidden && show.isHidden
        label.sizeToFit()
        let lx: CGFloat = 14 + 7 + 8
        label.frame = NSRect(x: lx, y: (h - label.frame.height) / 2, width: max(0, x - 10 - lx), height: label.frame.height)
    }
}
