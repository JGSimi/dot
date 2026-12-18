import AppKit
import WebKit

/// Um servidor ouvindo na máquina que responde HTTP.
struct LocalServer: Equatable {
    let port: Int
    let pid: Int32
    let command: String
    let directory: URL?
    var title: String?
    var url: URL { URL(string: "http://localhost:\(port)/")! }
}

/// Acha servidores locais: `lsof` lista as portas TCP em escuta do usuário; cada uma recebe um GET rápido
/// e só entra quem responde HTTP. A pasta do processo diz de qual projeto ele é.
enum LocalServers {
    private static let ignored: Set<String> = ["ControlCe", "ControlCenter", "rapportd", "Dot", "sharingd", "identitys", "Spotify"]
    private static let queue = DispatchQueue(label: "dot.localhost", qos: .userInitiated)
    /// Resultado do GET por (porta, processo): cada servidor recebe um pedido só, não um a cada varredura.
    private static var probed: [String: (http: Bool, title: String?)] = [:]

    static func scan(completion: @escaping ([LocalServer]) -> Void) {
        queue.async {
            let listen = run("/usr/sbin/lsof", ["-nP", "-a", "-u", "\(getuid())", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
            var found: [Int: (pid: Int32, cmd: String)] = [:]
            var pid: Int32 = 0, cmd = ""
            for line in listen.split(separator: "\n") {
                guard let tag = line.first else { continue }
                let value = String(line.dropFirst())
                switch tag {
                case "p": pid = Int32(value) ?? 0
                case "c": cmd = value
                case "n":
                    guard let colon = value.lastIndex(of: ":"), let port = Int(value[value.index(after: colon)...]) else { continue }
                    if !ignored.contains(cmd), found[port] == nil { found[port] = (pid, cmd) }
                default: break
                }
            }
            // Pasta de cada processo (diz de qual projeto é).
            var dirs: [Int32: URL] = [:]
            let pids = Set(found.values.map(\.pid)).map(String.init).joined(separator: ",")
            if !pids.isEmpty {
                var cur: Int32 = 0
                for line in run("/usr/sbin/lsof", ["-a", "-d", "cwd", "-p", pids, "-Fpn"]).split(separator: "\n") {
                    if line.hasPrefix("p") { cur = Int32(line.dropFirst()) ?? 0 }
                    if line.hasPrefix("n") { dirs[cur] = URL(fileURLWithPath: String(line.dropFirst()), isDirectory: true) }
                }
            }
            // Só fica quem responde HTTP.
            let group = DispatchGroup()
            let lock = NSLock()
            var servers: [LocalServer] = []
            for (port, p) in found {
                if let known = probed["\(port):\(p.pid)"] {
                    if known.http { servers.append(LocalServer(port: port, pid: p.pid, command: p.cmd, directory: dirs[p.pid], title: known.title)) }
                    continue
                }
                group.enter()
                var req = URLRequest(url: URL(string: "http://localhost:\(port)/")!, timeoutInterval: 1.2)
                req.setValue("text/html", forHTTPHeaderField: "Accept")
                URLSession.shared.dataTask(with: req) { data, response, error in
                    defer { group.leave() }
                    let key = "\(port):\(p.pid)"
                    // Só entra o que abre uma página: resposta HTML sem erro (redirecionamento já foi seguido).
                    // Fica de fora porta interna de ferramenta (API em JSON, canal de log, porta auxiliar com 401).
                    guard let http = response as? HTTPURLResponse else {
                        // Sem resposta por tempo esgotado pode ser servidor subindo: tenta de novo na próxima.
                        if (error as NSError?)?.code != NSURLErrorTimedOut { lock.lock(); probed[key] = (false, nil); lock.unlock() }
                        return
                    }
                    let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                    guard http.statusCode < 400, type.contains("html") else {
                        // Erro 5xx pode ser o servidor compilando: pergunta de novo depois.
                        if http.statusCode < 500 { lock.lock(); probed[key] = (false, nil); lock.unlock() }
                        return
                    }
                    let html = data.map { String(decoding: $0.prefix(65_536), as: UTF8.self) } ?? ""
                    let s = LocalServer(port: port, pid: p.pid, command: p.cmd, directory: dirs[p.pid], title: title(in: html))
                    lock.lock(); servers.append(s); probed[key] = (true, s.title); lock.unlock()
                }.resume()
            }
            group.wait()
            // Um processo com várias portas de página aparece uma vez só, na menor porta.
            servers.sort { $0.port < $1.port }
            var seenPids = Set<Int32>()
            servers = servers.filter { seenPids.insert($0.pid).inserted }
            // Porta alta aleatória (49152 ou mais) de um projeto que já tem uma porta normal é interna:
            // é o servidor para onde a ferramenta repassa (vercel dev, netlify dev etc.), mesmo com outro título.
            let normalDirs = Set(servers.filter { $0.port < 49152 }.compactMap { $0.directory?.path })
            servers = servers.filter { $0.port < 49152 || !($0.directory.map { normalDirs.contains($0.path) } ?? false) }
            // Mesma página em duas portas (o `vercel dev` repassa para um servidor numa porta alta): fica a menor.
            var seenPages = Set<String>()
            servers = servers.filter { s in
                guard let t = s.title, let d = s.directory?.path else { return true }
                return seenPages.insert(d + "|" + t).inserted
            }
            DispatchQueue.main.async { completion(servers) }
        }
    }

    private static func title(in html: String) -> String? {
        guard let a = html.range(of: "<title", options: .caseInsensitive),
              let gt = html[a.upperBound...].firstIndex(of: ">"),
              let b = html.range(of: "</title>", options: .caseInsensitive, range: gt..<html.endIndex) else { return nil }
        let t = html[html.index(after: gt)..<b.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    private static func run(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Só endereços desta máquina.
    static func isLocal(_ url: URL?) -> Bool {
        guard let url else { return false }
        if ["about", "data", "blob"].contains(url.scheme ?? "") { return true }
        guard ["http", "https", "ws", "wss"].contains(url.scheme ?? ""), let host = url.host?.lowercased() else { return false }
        return ["localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0"].contains(host) || host.hasSuffix(".localhost")
    }

    /// "3000", "localhost:3000/x", "http://127.0.0.1:8080" → URL local, ou nil.
    static func parse(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespaces)
        if let port = Int(t), port > 0 { t = "localhost:\(port)" }
        if !t.contains("://") { t = "http://" + t }
        let url = URL(string: t)
        return isLocal(url) ? url : nil
    }
}

// MARK: - Painel

/// Painel à direita: lista os servidores locais e mostra o projeto rodando, sem sair do app.
final class LocalhostView: NSView, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    static let minWidth: CGFloat = 380
    var onClose: (() -> Void)?
    var onResize: ((CGFloat) -> Void)?
    /// Pede à sessão atual para subir o projeto.
    var onAskToRun: (() -> Void)?
    var tool: SessionTool? {
        didSet {
            guard tool != oldValue else { return }
            askButton.title = "Pedir ao \(tool?.name ?? "assistente") para iniciar o projeto"
            askButton.isHidden = tool == nil || !scanned || onAskToRun == nil
            needsLayout = true
        }
    }
    /// Projetos abertos, para dizer de qual dot é cada servidor.
    var projects: [(name: String, directory: URL)] = [] { didSet { if oldValue.map(\.directory) != projects.map(\.directory) { rebuildList() } } }
    var currentDirectory: URL? { didSet { if oldValue != currentDirectory { rebuildList() } } }

    private let sky = DotSkyView(style: .localhost)
    private let divider = PreviewDivider()
    private let header = FlippedView()
    private let titleLabel = NSTextField(labelWithString: "Servidores locais")
    private let backButton = HeaderButton(symbol: "chevron.left", label: "Ver servidores")
    private let address = NSTextField()
    private let reloadButton = HeaderButton(symbol: "arrow.clockwise", label: "Recarregar (⌘R)")
    private let externalButton = HeaderButton(symbol: "safari", label: "Abrir no navegador padrão")
    private let closeButton = HeaderButton(symbol: "xmark", label: "Fechar (⌘L)")

    private let listScroll = NSScrollView()
    private let list = FlippedView()
    private let empty = FlippedView()
    private let emptyTitle = NSTextField(labelWithString: "")
    private let emptyText = NSTextField(wrappingLabelWithString: "")
    private let askButton = TextButton(symbol: "play.fill", title: "Iniciar projeto")

    private var web: WKWebView?
    private let failure = FlippedView()
    private let failureText = NSTextField(wrappingLabelWithString: "")
    private let retryButton = TextButton(symbol: "arrow.clockwise", title: "Tentar de novo")
    private let backToListButton = TextButton(symbol: nil, title: "Ver servidores")

    private var servers: [LocalServer] = []
    private var scanned = false
    private var scanning = false
    private var timer: Timer?
    private(set) var current: URL?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.explorer.cgColor

        sky.autoresizingMask = [.width, .height]
        sky.frame = bounds
        addSubview(sky)
        divider.onDrag = { [weak self] dx in self?.onResize?(dx) }
        addSubview(header)
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = NSColor(white: 1, alpha: 0.9)
        header.addSubview(titleLabel)
        backButton.action = { [weak self] in self?.showList() }
        reloadButton.action = { [weak self] in self?.reload() }
        externalButton.action = { [weak self] in if let u = self?.web?.url ?? self?.current { NSWorkspace.shared.open(u) } }
        closeButton.action = { [weak self] in self?.onClose?() }
        address.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        address.textColor = NSColor(white: 1, alpha: 0.85)
        address.backgroundColor = NSColor(white: 1, alpha: 0.06)
        address.drawsBackground = true
        address.isBordered = false
        address.focusRingType = .none
        address.wantsLayer = true
        address.layer?.cornerRadius = Radius.control
        address.layer?.cornerCurve = .continuous
        address.placeholderString = "localhost:3000"
        address.delegate = self
        address.cell?.usesSingleLineMode = true
        address.cell?.isScrollable = true
        for v in [backButton, address, reloadButton, externalButton, closeButton] as [NSView] { header.addSubview(v) }

        listScroll.drawsBackground = false
        listScroll.automaticallyAdjustsContentInsets = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.documentView = list
        addSubview(listScroll)

        emptyTitle.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        emptyTitle.textColor = NSColor(white: 1, alpha: 0.9)
        emptyText.font = NSFont.systemFont(ofSize: 12)
        emptyText.textColor = Theme.textSecondary
        askButton.action = { [weak self] in self?.onAskToRun?() }
        empty.addSubview(emptyTitle); empty.addSubview(emptyText); empty.addSubview(askButton)
        addSubview(empty)

        failureText.font = NSFont.systemFont(ofSize: 13)
        failureText.textColor = NSColor(white: 1, alpha: 0.75)
        retryButton.action = { [weak self] in self?.reload() }
        backToListButton.action = { [weak self] in self?.showList() }
        failure.wantsLayer = true
        failure.layer?.backgroundColor = Theme.explorer.cgColor
        failure.addSubview(failureText); failure.addSubview(retryButton); failure.addSubview(backToListButton)
        failure.isHidden = true
        addSubview(failure)
        addSubview(divider)
        showList()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Ciclo

    /// Painel visível: procura servidores agora e a cada 2,5 s enquanto a lista estiver na tela.
    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            guard let self, self.web == nil || self.web!.isHidden else { return }
            self.refresh()
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func refresh() {
        guard !scanning else { return }
        scanning = true
        LocalServers.scan { [weak self] found in
            guard let self else { return }
            self.scanning = false
            self.scanned = true
            if found != self.servers { self.servers = found; self.rebuildList() } else if self.list.subviews.isEmpty { self.rebuildList() }
        }
    }

    // MARK: Lista

    private func project(for s: LocalServer) -> (name: String, directory: URL)? {
        guard let dir = s.directory?.standardizedFileURL.path else { return nil }
        return projects.filter { Dot.contains(dir, in: $0.directory) }
            .max { $0.directory.path.count < $1.directory.path.count }
    }

    private func rebuildList() {
        list.subviews.forEach { $0.removeFromSuperview() }
        let cur = currentDirectory?.standardizedFileURL.path
        // Agrupado por projeto: o dot atual primeiro, depois os outros dots, depois o resto.
        struct Group { var name: String; var color: NSColor?; var rank: Int; var servers: [LocalServer] }
        var groups: [String: Group] = [:]
        for srv in servers {
            let p = project(for: srv)
            let name = p?.name ?? srv.directory?.lastPathComponent ?? "Outros"
            let rank = p == nil ? 2 : (p!.directory.standardizedFileURL.path == cur ? 0 : 1)
            groups[name, default: Group(name: name, color: p.map { Theme.accent(for: $0.name) }, rank: rank, servers: [])].servers.append(srv)
        }
        let ordered = groups.values.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var y: CGFloat = 4
        let w = max(listScroll.contentSize.width, 200)
        for g in ordered {
            let head = GroupLabel(name: g.name, detail: g.rank == 0 ? "este dot" : nil, color: g.color)
            head.frame = NSRect(x: 16, y: y + 12, width: w - 32, height: 20)
            head.autoresizingMask = [.width]
            list.addSubview(head)
            y += 38
            let titles = g.servers.compactMap(\.title)
            for srv in g.servers.sorted(by: { $0.port < $1.port }) {
                let address = "localhost:\(srv.port)"
                // Título repetido no mesmo projeto não ajuda a escolher: aí o endereço vira o nome.
                let unique = srv.title.map { t in titles.filter { $0 == t }.count == 1 } ?? false
                let title = unique ? srv.title! : address
                let detail = (unique ? [address, srv.command] : [srv.title, srv.command].compactMap { $0 }).joined(separator: " · ")
                let row = ServerRow(title: title, detail: detail, port: srv.port)
                row.action = { [weak self] in self?.open(srv.url) }
                row.frame = NSRect(x: 8, y: y, width: w - 16, height: 52)
                row.autoresizingMask = [.width]
                list.addSubview(row)
                y += 56
            }
        }
        list.frame = NSRect(x: 0, y: 0, width: w, height: max(y + 8, listScroll.contentSize.height))

        if !scanned {
            emptyTitle.stringValue = "Procurando servidores…"
            emptyText.stringValue = ""
            askButton.isHidden = true
        } else {
            emptyTitle.stringValue = "Nenhum servidor rodando agora"
            emptyText.stringValue = "Quando o servidor iniciar, a página vai aparecer aqui. Clique nela para abrir ao lado da sessão."
            askButton.isHidden = onAskToRun == nil || tool == nil
        }
        empty.isHidden = !servers.isEmpty || !(web?.isHidden ?? true)
        needsLayout = true
    }

    private func showList() {
        web?.isHidden = true
        web?.stopLoading()
        failure.isHidden = true
        current = nil
        listScroll.isHidden = false
        refresh()
        rebuildList()
        updateHeader()
    }

    // MARK: Navegador

    func open(_ url: URL) {
        guard LocalServers.isLocal(url) else { NSWorkspace.shared.open(url); return }
        let w = web ?? makeWeb()
        current = url
        failure.isHidden = true
        listScroll.isHidden = true
        empty.isHidden = true
        w.isHidden = false
        w.load(URLRequest(url: url))
        updateHeader()
        needsLayout = true
    }

    private func makeWeb() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WebCard.dataStore
        let w = WKWebView(frame: .zero, configuration: config)
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        if #available(macOS 13.3, *) { w.isInspectable = true }  // botão direito › Inspecionar elemento
        w.setValue(false, forKey: "drawsBackground")
        addSubview(w, positioned: .below, relativeTo: failure)
        web = w
        return w
    }

    func reload() {
        if let w = web, !w.isHidden {
            failure.isHidden = true
            if w.url == nil, let c = current { w.load(URLRequest(url: c)) } else { w.reload() }
        } else {
            refresh()
        }
    }

    private func updateHeader() {
        let browsing = !(web?.isHidden ?? true)
        titleLabel.isHidden = browsing
        sky.isHidden = browsing
        backButton.isHidden = !browsing
        address.isHidden = !browsing
        externalButton.isHidden = !browsing
        if browsing, let u = web?.url ?? current { address.stringValue = Self.display(u) }
        needsLayout = true
    }

    private static func display(_ u: URL) -> String {
        var s = (u.host ?? "localhost") + (u.port.map { ":\($0)" } ?? "")
        let rest = u.path + (u.query.map { "?" + $0 } ?? "")
        if rest != "/" { s += rest }
        return s
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Só endereços locais abrem aqui; o resto vai para o navegador padrão.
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

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { showFailure(error) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { showFailure(error) }

    private func showFailure(_ error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        let where_ = current.map(Self.display) ?? "o endereço"
        failureText.stringValue = "\(where_) não respondeu. Tente de novo ou escolha outro servidor."
        failure.isHidden = false
        needsLayout = true
    }

    // Endereço digitado: só local.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(insertNewline(_:)) {
            if let u = LocalServers.parse(address.stringValue) {
                open(u); window?.makeFirstResponder(web)
            } else {
                NSSound.beep()
                address.stringValue = current.map(Self.display) ?? ""
                failureText.stringValue = "Este painel abre só endereços desta máquina, como localhost:3000."
                failure.isHidden = false
                needsLayout = true
            }
            return true
        }
        if sel == #selector(cancelOperation(_:)) {
            address.stringValue = current.map(Self.display) ?? ""
            window?.makeFirstResponder(web)
            return true
        }
        return false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "r",
           window?.firstResponder is NSView, (window?.firstResponder as? NSView)?.isDescendant(of: self) == true {
            reload(); return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let w = bounds.width, hh: CGFloat = 48
        divider.frame = NSRect(x: 0, y: 0, width: 6, height: bounds.height)
        header.frame = NSRect(x: 0, y: 0, width: w, height: hh)
        closeButton.frame = NSRect(x: w - 36, y: 11, width: 26, height: 26)
        reloadButton.frame = NSRect(x: closeButton.frame.minX - 30, y: 11, width: 26, height: 26)
        if address.isHidden {
            titleLabel.sizeToFit()
            titleLabel.frame.origin = NSPoint(x: 16, y: (hh - titleLabel.frame.height) / 2)
        } else {
            backButton.frame = NSRect(x: 10, y: 11, width: 26, height: 26)
            externalButton.frame = NSRect(x: reloadButton.frame.minX - 30, y: 11, width: 26, height: 26)
            address.frame = NSRect(x: backButton.frame.maxX + 6, y: 13, width: max(60, externalButton.frame.minX - backButton.frame.maxX - 12), height: 22)
        }
        let body = NSRect(x: 0, y: hh, width: w, height: bounds.height - hh)
        listScroll.frame = body
        list.frame.size.width = listScroll.contentSize.width
        web?.frame = body
        failure.frame = body

        let pad: CGFloat = 24, tw = min(w - pad * 2, 360)
        empty.frame = body
        emptyTitle.sizeToFit()
        emptyTitle.frame.origin = NSPoint(x: pad, y: 32)
        emptyText.preferredMaxLayoutWidth = tw
        emptyText.frame = NSRect(x: pad, y: emptyTitle.frame.maxY + 8, width: tw, height: emptyText.fittingSize.height)
        askButton.sizeToFit()
        askButton.frame.origin = NSPoint(x: pad, y: emptyText.frame.maxY + 16)

        failureText.preferredMaxLayoutWidth = tw
        failureText.frame = NSRect(x: pad, y: 32, width: tw, height: failureText.fittingSize.height)
        retryButton.sizeToFit(); backToListButton.sizeToFit()
        retryButton.frame.origin = NSPoint(x: pad, y: failureText.frame.maxY + 16)
        backToListButton.frame.origin = NSPoint(x: retryButton.frame.maxX + 8, y: failureText.frame.maxY + 16)
    }
}

/// Linha de servidor: nome da página (ou endereço), endereço e projeto.
final class ServerRow: HoverView {
    var action: (() -> Void)?

    init(title t: String, detail d: String, port: Int) {
        super.init(frame: .zero)
        highlight.cornerRadius = Radius.row
        let title = NSTextField(labelWithString: t)
        title.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        title.textColor = Theme.textPrimary
        title.lineBreakMode = .byTruncatingTail
        title.frame = NSRect(x: 12, y: 8, width: 10, height: 18)
        addSubview(title)
        let detail = NSTextField(labelWithString: d)
        detail.font = NSFont.systemFont(ofSize: 11)
        detail.textColor = Theme.textSecondary
        detail.lineBreakMode = .byTruncatingTail
        detail.frame = NSRect(x: 12, y: 28, width: 10, height: 16)
        addSubview(detail)
        let chevron = NSImageView(image: .dots("chevron.right", side: 10)!)
        chevron.contentTintColor = Theme.iconMuted
        chevron.autoresizingMask = [.minXMargin]
        addSubview(chevron)
        toolTip = "Abrir localhost:\(port)"
        setAccessibilityLabel("Abrir \(t)")
        setAccessibilityRole(.button)
        self.chevron = chevron
        self.labels = [title, detail]
        refreshHighlight()
    }

    private var chevron: NSImageView?
    private var labels: [NSTextField] = []

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        chevron?.frame = NSRect(x: bounds.width - 26, y: (bounds.height - 14) / 2, width: 14, height: 14)
        for l in labels { l.frame.size.width = bounds.width - 12 - 34 }
    }

    override func refreshHighlight() {
        super.refreshHighlight()
        highlight.backgroundColor = NSColor(white: 1, alpha: hovering ? 0.08 : 0.04).cgColor
    }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
}

/// Nome do projeto acima dos seus servidores.
final class GroupLabel: NSView {
    override var isFlipped: Bool { true }
    init(name: String, detail: String?, color: NSColor?) {
        super.init(frame: .zero)
        let chip = NSView(frame: NSRect(x: 0, y: 5, width: 10, height: 10))
        chip.wantsLayer = true
        chip.layer?.cornerRadius = Radius.chip
        chip.layer?.cornerCurve = .continuous
        chip.layer?.backgroundColor = (color ?? Theme.iconMuted).cgColor
        addSubview(chip)
        let label = NSTextField(labelWithString: name)
        label.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        label.textColor = Theme.textPrimary
        label.sizeToFit()
        label.frame.origin = NSPoint(x: 18, y: (20 - label.frame.height) / 2)
        addSubview(label)
        if let detail {
            let d = NSTextField(labelWithString: detail)
            d.font = NSFont.systemFont(ofSize: 11)
            d.textColor = Theme.textSecondary
            d.sizeToFit()
            d.frame.origin = NSPoint(x: label.frame.maxX + 8, y: (20 - d.frame.height) / 2)
            addSubview(d)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}
