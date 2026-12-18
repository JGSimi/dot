import AppKit
import WebKit

/// O que fica no canvas além das sessões: página de localhost ou arquivo. Vivo enquanto o app roda (sair e voltar ao canvas mantém).
class CanvasItem {
    static var open: [CanvasItem] = []
    let url: URL
    var frame: NSRect
    var card: CanvasCard { fatalError("cada tipo tem o seu cartão") }
    init(url: URL, frame: NSRect) { self.url = url; self.frame = frame }
    /// Vai sair do canvas. `false`: ainda não dá, e o cartão mostra o motivo.
    func close() -> Bool { true }
}

/// Página de localhost aberta no canvas.
final class WebPage: CanvasItem {
    static var pages: [WebPage] { open.compactMap { $0 as? WebPage } }
    lazy var web = WebCard(page: self)
    override var card: CanvasCard { web }
    var port: Int? { url.port }
}

/// Base dos cartões do canvas: sessão, página ou arquivo.
class CanvasCard: NSView {
    static let headerHeight: CGFloat = 36
    weak var canvas: WorkflowCanvas?
    var focused = false
    override var isFlipped: Bool { true }
    /// Há o que rolar dentro do cartão.
    var canScroll: Bool { true }
    /// Rolagem com o mouse em qualquer ponto do cartão em foco. `false`: deixa o evento seguir.
    func scrollContent(_ event: NSEvent) -> Bool { false }
    /// Clique no cartão: põe em foco.
    func focusCard() {}
    /// Página e arquivo: entra ou sai do foco, com o teclado.
    func setFocused(_ f: Bool) { focused = f }
    /// O cartão mudou de lugar ou tamanho.
    func frameDidChange() {}
}

/// Cartão com a página do servidor local.
final class WebCard: CanvasCard, WKNavigationDelegate, WKUIDelegate {
    let page: WebPage
    private let container = FlippedView()
    private let header = CardHeader()
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let addressLabel = NSTextField(labelWithString: "")
    private let reloadButton = HeaderButton(symbol: "arrow.clockwise", label: "Recarregar", dotted: false)
    private let externalButton = HeaderButton(symbol: "safari", label: "Abrir no navegador padrão", dotted: false)
    private let closeButton = HeaderButton(symbol: "xmark", label: "Fechar página", dotted: false)
    private let web: WKWebView
    private let stopped = FlippedView()
    private let stoppedText = NSTextField(wrappingLabelWithString: "")
    private let retryButton = TextButton(symbol: "arrow.clockwise", title: "Tentar de novo")
    private let shield = CardShield()
    private let resizer = CardResizer()
    private(set) var isStopped = false
    private var observers: [NSKeyValueObservation] = []

    init(page: WebPage) {
        self.page = page
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WebCard.dataStore
        web = WKWebView(frame: .zero, configuration: config)
        super.init(frame: page.frame)
        wantsLayer = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.3
        layer?.shadowRadius = 14
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.white.cgColor
        container.layer?.cornerRadius = CanvasStyle.cardRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        addSubview(container)

        header.wantsLayer = true
        header.layer?.backgroundColor = Theme.background.cgColor
        header.card = self
        container.addSubview(header)
        icon.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        icon.contentTintColor = NSColor(white: 1, alpha: 0.7)
        titleLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = NSColor(white: 1, alpha: 0.9)
        titleLabel.lineBreakMode = .byTruncatingTail
        addressLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        addressLabel.textColor = Theme.textSecondary
        reloadButton.action = { [weak self] in self?.reload() }
        externalButton.action = { [weak self] in if let self { NSWorkspace.shared.open(self.web.url ?? self.page.url) } }
        closeButton.action = { [weak self] in if let self { self.canvas?.closeItem(self.page) } }
        for v in [icon, titleLabel, addressLabel, reloadButton, externalButton, closeButton] as [NSView] { header.addSubview(v) }

        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        if #available(macOS 13.3, *) { web.isInspectable = true }
        container.addSubview(web)

        stopped.wantsLayer = true
        stopped.layer?.backgroundColor = Theme.background.cgColor
        stoppedText.font = NSFont.systemFont(ofSize: 13)
        stoppedText.textColor = Theme.textPrimary
        retryButton.action = { [weak self] in self?.reload() }
        stopped.addSubview(stoppedText); stopped.addSubview(retryButton)
        stopped.isHidden = true
        container.addSubview(stopped)

        shield.card = self
        container.addSubview(shield)
        resizer.card = self
        container.addSubview(resizer)
        observers = [web.observe(\.title) { [weak self] _, _ in self?.updateHeader() },
                     web.observe(\.url) { [weak self] _, _ in self?.updateHeader() }]
        updateHeader()
        web.load(URLRequest(url: page.url))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func focusCard() { canvas?.focusItem(page) }
    static let dataStore = WKWebsiteDataStore.default()
    override func frameDidChange() { page.frame = frame }
    override var canScroll: Bool { !isStopped }
    /// A página recebe o evento do jeito normal; no cabeçalho, repassado.
    override func scrollContent(_ event: NSEvent) -> Bool {
        guard !web.bounds.contains(web.convert(event.locationInWindow, from: nil)) else { return false }
        web.scrollWheel(with: event)
        return true
    }

    override func setFocused(_ f: Bool) {
        focused = f
        shield.isHidden = f
        container.layer?.borderColor = f ? CanvasStyle.blue.cgColor : NSColor(white: 1, alpha: 0.08).cgColor
        container.layer?.borderWidth = f ? 2 : 1
        layer?.shadowOpacity = f ? 0.5 : 0.3
        if f { window?.makeFirstResponder(web) }
    }

    func reload() {
        isStopped = false
        stopped.isHidden = true
        if web.url == nil { web.load(URLRequest(url: page.url)) } else { web.reload() }
    }

    /// O servidor saiu do ar (ou voltou).
    func setServerRunning(_ running: Bool) {
        if !running, !isStopped { showStopped() }
        if running, isStopped { reload() }
    }

    private func showStopped() {
        isStopped = true
        stoppedText.stringValue = "localhost:\(page.port.map(String.init) ?? "") parou de responder. Quando o servidor voltar, a página recarrega sozinha."
        stopped.isHidden = false
        needsLayout = true
    }

    private func updateHeader() {
        let u = web.url ?? page.url
        let t = web.title ?? ""
        titleLabel.stringValue = t.isEmpty ? "localhost:\(u.port.map(String.init) ?? "")" : t
        var addr = "localhost" + (u.port.map { ":\($0)" } ?? "")
        if u.path.count > 1 { addr += u.path }
        addressLabel.stringValue = t.isEmpty ? "" : addr
        toolTip = nil
        needsLayout = true
    }

    // MARK: Navegação: só endereços locais

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Só a página principal fica no localhost; quadros embutidos (login, pagamento, mapa) carregam normalmente.
        if LocalServers.isLocal(action.request.url) || !(action.targetFrame?.isMainFrame ?? true) { decisionHandler(.allow); return }
        if let u = action.request.url, action.targetFrame?.isMainFrame ?? true { NSWorkspace.shared.open(u) }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = action.request.url {
            if LocalServers.isLocal(u) { webView.load(URLRequest(url: u)) } else { NSWorkspace.shared.open(u) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { updateHeader() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { updateHeader() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { showStopped() }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        container.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: CanvasStyle.cardRadius, cornerHeight: CanvasStyle.cardRadius, transform: nil)
        let w = bounds.width, hh = Self.headerHeight
        header.frame = NSRect(x: 0, y: 0, width: w, height: hh)
        icon.frame = NSRect(x: 12, y: (hh - 14) / 2, width: 14, height: 14)
        closeButton.frame = NSRect(x: w - 32, y: (hh - 26) / 2, width: 26, height: 26)
        externalButton.frame = NSRect(x: w - 60, y: (hh - 26) / 2, width: 26, height: 26)
        reloadButton.frame = NSRect(x: w - 88, y: (hh - 26) / 2, width: 26, height: 26)
        addressLabel.sizeToFit()
        let room = reloadButton.frame.minX - 8 - 32
        let aw = min(addressLabel.frame.width, room * 0.45)
        addressLabel.frame = NSRect(x: reloadButton.frame.minX - 8 - aw, y: (hh - addressLabel.frame.height) / 2, width: aw, height: addressLabel.frame.height)
        titleLabel.sizeToFit()
        titleLabel.frame = NSRect(x: 32, y: (hh - titleLabel.frame.height) / 2,
                                  width: max(0, (aw > 0 ? addressLabel.frame.minX - 10 : reloadButton.frame.minX - 8) - 32), height: titleLabel.frame.height)
        let body = NSRect(x: 0, y: hh, width: w, height: bounds.height - hh)
        web.frame = body
        stopped.frame = body
        shield.frame = body
        let tw = min(w - 48, 380)
        stoppedText.preferredMaxLayoutWidth = tw
        stoppedText.frame = NSRect(x: 24, y: 28, width: tw, height: stoppedText.fittingSize.height)
        retryButton.sizeToFit()
        retryButton.frame.origin = NSPoint(x: 24, y: stoppedText.frame.maxY + 14)
        resizer.frame = NSRect(x: w - 20, y: bounds.height - 20, width: 20, height: 20)
    }
}
