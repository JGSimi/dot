import AppKit
import AVKit
import Quartz
import UniformTypeIdentifiers

/// O arquivo aberto, para ler e editar: no cartão do canvas e no painel ao lado da sessão.
/// Texto e código se editam aqui e salvam sozinhos; imagem, PDF e vídeo têm visualização própria, que acompanha o zoom do
/// canvas (a do Quick Look sai do lugar); página e documentos, Quick Look; o resto, "Abrir com…".
/// As sessões mexem nos mesmos arquivos: mudança de fora aparece na hora, e nunca é coberta pela edição daqui.
final class FileContentView: NSView, NSTextViewDelegate, NSLayoutManagerDelegate {
    private(set) var url: URL?
    /// Esc no arquivo.
    var onEscape: (() -> Void)?
    /// O estado ("Salvo", "Só leitura") ou o modo mudou.
    var onChange: (() -> Void)?
    /// Link para outro arquivo.
    var onOpenFile: ((URL) -> Void)?

    private(set) var status = ""
    private(set) var statusDetail: String?
    /// Página ou desenho feito de texto (HTML, SVG): dá para ver pronto ou editar o código.
    private(set) var hasSource = false
    private var showsSource = false

    private let scroll = NSScrollView()
    private let text = FileTextView()
    private lazy var ruler = LineNumberRuler(textView: text, scrollView: scroll)
    /// Imagem, PDF, vídeo ou Quick Look do arquivo atual.
    private var viewer: NSView?
    private let unsupported = UnsupportedView()
    private let banner = FileBanner()

    private var file: TextFile?
    private var markdown = false
    private var dirty = false
    private var conflict = false
    private var saveWork: DispatchWorkItem?
    private var styleWork: DispatchWorkItem?
    private var revealed = NSRange(location: 0, length: 0)
    private var watcher: DispatchSourceFileSystemObject?
    private let undo = UndoManager()
    private var startsAtTop = false

    private static let views = NSHashTable<FileContentView>.weakObjects()
    /// Edições que ficaram sem gravar quando o arquivo saiu da tela (só com conflito ou erro): voltam ao reabrir.
    private static var drafts: [URL: String] = [:]

    static func flushAll() { views.allObjects.forEach { $0.flush() } }
    /// Arquivos com alterações que não deu para gravar.
    static var unsaved: [URL] {
        Array(Set(views.allObjects.filter(\.dirty).compactMap(\.url) + drafts.keys))
    }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        Self.views.add(self)
        wantsLayer = true
        clipsToBounds = true

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.documentView = text
        text.owner = self
        text.delegate = self
        text.layoutManager?.delegate = self   // também prende o texto ao TextKit 1, que a régua usa
        text.drawsBackground = false
        text.isRichText = false
        text.allowsUndo = true
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.insertionPointColor = Theme.caret
        text.linkTextAttributes = [.foregroundColor: Theme.folderTint, .cursor: NSCursor.pointingHand]
        text.isVerticallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.verticalRulerView = ruler
        addSubview(scroll)
        unsupported.onOpenWith = { [weak self] view in self?.showOpenWithMenu(from: view) }
        addSubview(unsupported)
        addSubview(banner)
        scroll.isHidden = true
        unsupported.isHidden = true
        banner.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit { watcher?.cancel() }

    override func layout() {
        super.layout()
        let h = banner.isHidden ? 0 : banner.height(forWidth: bounds.width)
        banner.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        let body = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        scroll.frame = body
        unsupported.frame = body
        viewer?.frame = body
        layoutText()
        if startsAtTop, bounds.width > 0 {
            startsAtTop = false
            // A régua ocupa uma margem da área de rolagem: o começo não é o zero.
            scroll.tile()
            let clip = scroll.contentView, far = NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: clip.bounds.size)
            clip.scroll(to: clip.constrainBoundsRect(far).origin)
            scroll.reflectScrolledClipView(clip)
        }
    }

    /// Markdown: coluna de leitura no meio, com a linha quebrando. Código: sem quebrar, rola de lado.
    private func layoutText() {
        let size = scroll.contentSize
        text.minSize = NSSize(width: 0, height: size.height)
        if wraps {
            text.textContainerInset = NSSize(width: max(20, (size.width - 760) / 2), height: 18)
            text.frame.size.width = size.width
        } else {
            text.textContainerInset = NSSize(width: 14, height: 10)
            text.minSize.width = size.width
        }
    }

    private var wraps: Bool { markdown || url?.pathExtension.lowercased() == "txt" }

    private func prepareText() {
        let free = CGFloat.greatestFiniteMagnitude
        let wrap = wraps
        scroll.hasHorizontalScroller = !wrap
        text.isHorizontallyResizable = !wrap
        text.autoresizingMask = wrap ? [.width] : []
        text.textContainer?.widthTracksTextView = wrap
        text.textContainer?.containerSize = NSSize(width: wrap ? max(1, scroll.contentSize.width) : free, height: free)
        scroll.hasVerticalRuler = !wrap
        scroll.rulersVisible = !wrap
        layoutText()
    }

    // MARK: Abrir e fechar

    func show(_ new: URL) {
        stop()
        url = new
        conflict = false
        markdown = MarkdownStyle.extensions.contains(new.pathExtension.lowercased())
        hasSource = Self.sourceExtensions.contains(new.pathExtension.lowercased())
        showsSource = false
        undo.removeAllActions()
        if let draft = Self.drafts.removeValue(forKey: new) {
            showsSource = hasSource
            load()
            if file?.readOnly == nil, file != nil {
                setText(draft)
                dirty = true
                ask("Você tem uma edição deste arquivo que não foi salva.", keep: "Manter a minha versão", drop: "Usar a do disco")
            } else { Self.drafts[new] = draft }
        } else { load() }
        text.setSelectedRange(NSRange(location: 0, length: 0))
        startsAtTop = true
        needsLayout = true
        watch()
    }

    /// Grava o que falta e solta o arquivo.
    func stop() {
        if !flush(), let url { Self.drafts[url] = text.string }
        saveWork?.cancel(); styleWork?.cancel()
        watcher?.cancel()
        watcher = nil
        dropViewer()
        dirty = false
        file = nil
        url = nil
    }

    func toggleSource() {
        guard hasSource, flush() else { return }
        showsSource.toggle()
        load()
        if showsSource { focusText() }
    }

    func focusText() {
        if !scroll.isHidden { window?.makeFirstResponder(text) } else { window?.makeFirstResponder(self) }
    }

    override var acceptsFirstResponder: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with event: NSEvent) { event.keyCode == 53 ? onEscape?() : super.keyDown(with: event) }

    func scrollContent(_ event: NSEvent) { if !scroll.isHidden { scroll.scrollWheel(with: event) } }
    var scrolls: Bool { !scroll.isHidden || (viewer != nil && !(viewer is NSImageView)) }

    private static let sourceExtensions: Set<String> = ["html", "htm", "svg"]
    private static let quickLookTypes: [UTType] = [
        .image, .pdf, .audiovisualContent, .audio, .movie, .rtf, .rtfd, .html, .spreadsheet, .presentation,
        .font, .threeDContent, .usdz, .epub, .webArchive,
    ]
    private static let quickLookIdentifiers = ["openxmlformats", "com.microsoft.", "com.apple.iwork", "com.apple.keynote",
                                               "com.apple.pages", "com.apple.numbers", "org.oasis-open.opendocument"]

    private static func prefersQuickLook(_ url: URL) -> Bool {
        guard let t = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension) else { return false }
        return quickLookTypes.contains { t.conforms(to: $0) } || quickLookIdentifiers.contains { t.identifier.contains($0) }
    }

    private func load() {
        guard let url else { return }
        let exists = FileManager.default.fileExists(atPath: url.path)
        let rich = exists && Self.prefersQuickLook(url) && !showsSource
        // Qualquer coisa que seja texto de verdade, inclusive sem extensão, abre como texto.
        file = exists && !rich ? TextFile(url) : nil
        scroll.isHidden = file == nil
        if !rich { dropViewer() }
        unsupported.isHidden = rich || file != nil
        if let file {
            prepareText()
            text.isEditable = file.readOnly == nil
            let keep = scroll.contentView.bounds.origin
            setText(file.text)
            scroll.contentView.scroll(to: keep)
            scroll.reflectScrolledClipView(scroll.contentView)
        } else if rich {
            showViewer(url)
        } else {
            unsupported.show(url, missing: !exists)
        }
        updateStatus(file?.readOnly == nil ? "" : "Só leitura", detail: file?.readOnly?.reason)
        needsLayout = true
    }

    private func showViewer(_ url: URL) {
        if let ql = viewer as? QLPreviewView { ql.refreshPreviewItem(); return }
        if let pdf = viewer as? PDFView {   // a página em que se estava
            let page = pdf.currentPage.flatMap { pdf.document?.index(for: $0) }
            pdf.document = PDFDocument(url: url)
            if let page, let again = pdf.document?.page(at: page) { pdf.go(to: again) }
            return
        }
        dropViewer()
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
        let v: NSView
        if type?.conforms(to: .image) == true, let image = NSImage(contentsOf: url) {
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyDown
            view.animates = true
            // O tamanho é o do cartão, não o da imagem.
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            v = view
        } else if type?.conforms(to: .pdf) == true, let document = PDFDocument(url: url) {
            let view = PDFView()
            view.autoScales = true
            view.backgroundColor = Theme.background
            view.document = document
            v = view
        } else if type?.conforms(to: .audiovisualContent) == true {
            let view = AVPlayerView()
            view.player = AVPlayer(url: url)
            v = view
        } else {
            let view = QLPreviewView(frame: bounds, style: .normal)!
            view.shouldCloseWithWindow = false
            view.previewItem = url as NSURL
            v = view
        }
        viewer = v
        addSubview(v, positioned: .below, relativeTo: banner)
    }

    private func dropViewer() {
        (viewer as? QLPreviewView)?.close()
        (viewer as? AVPlayerView)?.player?.pause()
        viewer?.removeFromSuperview()
        viewer = nil
    }

    /// Troca o texto todo, com o cursor no mesmo lugar.
    private func setText(_ s: String) {
        let at = text.selectedRange().location
        undo.removeAllActions()
        text.string = s
        restyle()
        text.setSelectedRange(NSRange(location: min(at, (s as NSString).length), length: 0))
        ruler.textChanged()
    }

    private func updateStatus(_ s: String, detail: String? = nil) {
        guard s != status || detail != statusDetail else { onChange?(); return }
        status = s
        statusDetail = detail
        onChange?()
    }

    // MARK: Acompanhar o disco

    /// Editores, sessões e este próprio editor trocam o arquivo inteiro (renomear por cima): o vigia é refeito a cada vez.
    private func watch() {
        watcher?.cancel()
        watcher = nil
        guard let url else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {   // apagado: volta sozinho se o arquivo reaparecer
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.url == url, self.watcher == nil else { return }
                self.watch()
                if self.watcher != nil { self.diskChanged() }
            }
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        src.setEventHandler { [weak self] in
            let replaced = !src.data.intersection([.delete, .rename]).isEmpty
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard let self, self.url == url else { return }
                if replaced, self.watcher === src { self.watch() }
                self.diskChanged()
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        watcher = src
    }

    private func diskChanged() {
        guard let file else { if !dirty { load() }; return }
        guard file.changedOnDisk else { return }   // foi a gravação daqui
        // Com edição pendente, quem decide é a gravação: ela confere o disco e pergunta se preciso.
        if dirty { flush() } else { load() }
    }

    // MARK: Salvar

    func textDidChange(_ notification: Notification) {
        dirty = true
        if !conflict { updateStatus("") }
        // Meio de um acento (´ + a): espera a letra ficar pronta.
        if !text.hasMarkedText() { styleSoon() }
        saveSoon()
    }

    private func saveSoon() {
        saveWork?.cancel()
        guard !conflict else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.text.hasMarkedText() { self.saveSoon() } else { self.flush() }
        }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
    }

    /// Salva já o que estiver pendente. `false`: ficou sem gravar, e a faixa no alto diz por quê.
    @discardableResult
    func flush(force: Bool = false) -> Bool {
        saveWork?.cancel()
        guard dirty else { return true }
        guard !conflict || force, var f = file else { return false }
        let result = f.save(text.string, force: force)
        file = f
        switch result {
        case .saved, .unchanged:
            dirty = false
            hideBanner()
            updateStatus("Salvo")
            return true
        case .changedOnDisk:
            ask("Este arquivo mudou no disco enquanto você editava.", keep: "Manter a minha versão", drop: "Usar a do disco")
        case .missing:
            ask("Este arquivo foi apagado ou movido enquanto você editava.", keep: "Salvar de novo", drop: "Descartar edição")
        case .failed:
            ask("Não deu para salvar este arquivo.", keep: "Tentar de novo", drop: "Descartar edição")
        }
        return false
    }

    private func ask(_ message: String, keep: String, drop: String) {
        conflict = true
        banner.show(message, keep: keep, drop: drop, onKeep: { [weak self] in self?.flush(force: true) }, onDrop: { [weak self] in
            guard let self else { return }
            self.dirty = false
            self.hideBanner()
            self.load()
        })
        banner.isHidden = false
        updateStatus("Não salvo")
        needsLayout = true
    }

    private func hideBanner() {
        conflict = false
        guard !banner.isHidden else { return }
        banner.isHidden = true
        needsLayout = true
    }

    // MARK: Aparência do texto

    private func styleSoon() {
        styleWork?.cancel()
        guard (text.string as NSString).length > 60_000 else { restyle(); return }
        let w = DispatchWorkItem { [weak self] in self?.restyle() }
        styleWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: w)
    }

    private func restyle() {
        guard let storage = text.textStorage else { return }
        revealed = wantedReveal
        if markdown {
            MarkdownStyle.apply(to: storage)
            text.typingAttributes = MarkdownStyle.base
        } else {
            let base: [NSAttributedString.Key: Any] = [.font: Theme.font(size: 12), .foregroundColor: Theme.foreground]
            storage.beginEditing()
            storage.setAttributes(base, range: NSRange(location: 0, length: storage.length))
            CodeColors.apply(to: storage, ext: url?.pathExtension ?? "")
            storage.endEditing()
            text.typingAttributes = base
        }
    }

    /// Os parágrafos do cursor mostram os sinais de markdown, para editar. Sem o teclado aqui, nenhum mostra.
    private var wantedReveal: NSRange {
        guard markdown, text.isEditable, window?.firstResponder === text else { return NSRange(location: 0, length: 0) }
        return (text.string as NSString).paragraphRange(for: text.selectedRange())
    }

    fileprivate func updateReveal() {
        guard markdown, !text.trackingMouse, let lm = text.layoutManager else { return }
        let want = wantedReveal
        guard want != revealed else { return }
        let old = revealed, length = (text.string as NSString).length
        revealed = want
        for r in [old, want] where r.length > 0 && NSMaxRange(r) <= length {
            lm.invalidateGlyphs(forCharacterRange: r, changeInLength: 0, actualCharacterRange: nil)
            lm.invalidateLayout(forCharacterRange: r, actualCharacterRange: nil)
        }
        text.needsDisplay = true
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        // No meio de uma edição o texto e o trecho antigo ainda não combinam: `restyle` cuida.
        if text.textStorage?.editedMask.isEmpty == true { updateReveal() }
    }

    func layoutManager(_ lm: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard markdown, let storage = lm.textStorage else { return 0 }
        var props = Array(UnsafeBufferPointer(start: properties, count: range.length)), hid = false
        for i in 0..<range.length {
            let c = characterIndexes[i]
            guard c < storage.length, !NSLocationInRange(c, revealed),
                  storage.attribute(.markdownMark, at: c, effectiveRange: nil) != nil else { continue }
            props[i] = .null
            hid = true
        }
        guard hid else { return 0 }
        lm.setGlyphs(glyphs, properties: props, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    // MARK: Teclado e links

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func textView(_ textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(cancelOperation(_:)):
            onEscape?()
            return true
        case #selector(insertNewline(_:)):   // a linha nova começa no recuo da atual
            let s = text.string as NSString
            text.insertText("\n" + Indent.leading(in: s, at: text.selectedRange().location), replacementRange: text.selectedRange())
            return true
        case #selector(insertTab(_:)):
            text.insertText(Indent.unit(of: text.string), replacementRange: text.selectedRange())
            return true
        default: return false
        }
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let url, let raw = (link as? URL)?.absoluteString ?? link as? String else { return true }
        if let target = Self.destination(of: raw, from: url) {
            if target.isFileURL { onOpenFile?(target) } else { NSWorkspace.shared.open(target) }
        } else { NSSound.beep() }
        return true
    }

    /// Para onde vai um link do texto: site ou e-mail, ou um arquivo que existe (caminho a partir deste). Outros esquemas não abrem nada.
    static func destination(of raw: String, from file: URL) -> URL? {
        if let u = URL(string: raw), let scheme = u.scheme?.lowercased() {
            return ["http", "https", "mailto"].contains(scheme) ? u : nil
        }
        let path = raw.components(separatedBy: "#")[0]
        guard !path.isEmpty else { return nil }
        let u = URL(fileURLWithPath: path.removingPercentEncoding ?? path, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &folder) && !folder.boolValue ? u : nil
    }

    // MARK: Abrir com…

    func showOpenWithMenu(from anchor: NSView) {
        guard let url else { return }
        flush()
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
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    /// Pasta do arquivo, a partir do projeto quando está nele.
    static func folderName(of url: URL, base: URL?) -> String {
        let folder = url.standardizedFileURL.deletingLastPathComponent().path
        if let root = base?.standardizedFileURL.path, let base, folder == root || folder.hasPrefix(root + "/") {
            return base.lastPathComponent + folder.dropFirst(root.count)
        }
        return folder.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    // MARK: Depuração (`--test-file`)

    var testText: String { text.string }
    func testInsert(_ s: String, at location: Int) { text.insertText(s, replacementRange: NSRange(location: location, length: 0)) }
    func testBanner(keep: Bool) { banner.choose(keep: keep) }
}

/// O texto do arquivo: ⌘S salva já, ⌘F busca, e o foco decide se os sinais de markdown aparecem.
final class FileTextView: NSTextView {
    fileprivate weak var owner: FileContentView?
    fileprivate var trackingMouse = false

    /// Mostrar os sinais durante o clique mexeria a linha sob o mouse e selecionaria texto sem querer.
    override func mouseDown(with event: NSEvent) {
        trackingMouse = true
        super.mouseDown(with: event)
        trackingMouse = false
        owner?.updateReveal()
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.owner?.updateReveal() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        DispatchQueue.main.async { [weak self] in self?.owner?.updateReveal() }
        return ok
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if window?.firstResponder === self, mods == .command {
            switch event.charactersIgnoringModifiers {
            case "s": owner?.flush(); return true
            case "f":
                let item = NSMenuItem()
                item.tag = NSTextFinder.Action.showFindInterface.rawValue
                performTextFinderAction(item)
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Faixa no alto do arquivo quando a edição não pôde ser gravada: diz o motivo e oferece as duas saídas.
final class FileBanner: NSView {
    private let message = NSTextField(wrappingLabelWithString: "")
    private let keepButton = TextButton(symbol: nil, title: "")
    private let dropButton = TextButton(symbol: nil, title: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.tag.cgColor
        message.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        message.textColor = Theme.attention
        addSubview(message); addSubview(keepButton); addSubview(dropButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, keep: String, drop: String, onKeep: @escaping () -> Void, onDrop: @escaping () -> Void) {
        message.stringValue = text
        keepButton.title = keep
        dropButton.title = drop
        keepButton.action = onKeep
        dropButton.action = onDrop
        needsLayout = true
    }

    func choose(keep: Bool) { (keep ? keepButton : dropButton).action?() }

    private func arrange(width: CGFloat) -> CGFloat {
        keepButton.sizeToFit(); dropButton.sizeToFit()
        let buttons = keepButton.frame.width + 6 + dropButton.frame.width
        let side = width - 48 - buttons >= 300
        let tw = max(60, side ? width - 48 - buttons : width - 32)
        message.preferredMaxLayoutWidth = tw
        let th = message.fittingSize.height
        let h = side ? max(26, th) + 16 : th + 8 + 26 + 20
        message.frame = NSRect(x: 16, y: side ? (h - th) / 2 : 10, width: tw, height: th)
        let y = side ? (h - 26) / 2 : h - 10 - 26
        dropButton.frame.origin = NSPoint(x: side ? width - 16 - buttons : 16, y: y)
        keepButton.frame.origin = NSPoint(x: dropButton.frame.maxX + 6, y: y)
        return h
    }

    func height(forWidth w: CGFloat) -> CGFloat { arrange(width: w) }
    override func layout() { super.layout(); _ = arrange(width: bounds.width) }
}
