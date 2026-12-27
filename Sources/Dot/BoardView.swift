import AppKit
import UniformTypeIdentifiers

/// Tela da lousa: o fundo que acompanha a câmera, a superfície de desenho (`BoardCanvas`) e as barras flutuantes.
/// Uma só por janela, viva enquanto o app roda: sair e voltar mantém ferramenta, câmera e o desfazer.
final class BoardView: NSView {
    let canvas: BoardCanvas
    let backdrop = BoardBackdrop()
    let tools: BoardToolbar
    private let corner = BoardPanel()
    private let actions = BoardPanel()
    private let models = TextButton(symbol: nil, title: "Modelos ⌄")
    private let convertShape = TextButton(symbol: nil, title: "Forma ⌄")
    private let organize = TextButton(symbol: nil, title: "Organizar ⌄")
    private let duplicate = TextButton(symbol: nil, title: "Duplicar")
    private let focus = TextButton(symbol: nil, title: "Ver seleção")
    private let minus = HeaderButton(symbol: "minus", label: "Afastar (−)")
    private let zoomLabel = TextButton(symbol: nil, title: "100%")
    private let plus = HeaderButton(symbol: "plus", label: "Aproximar (+)")
    private let fit = HeaderButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Ver tudo (0)")
    private let more = HeaderButton(symbol: "ellipsis", label: "Copiar, exportar ou limpar a lousa")
    private let hint = NSTextField(labelWithString: "Desenhe ou escolha um modelo")
    private let gestures = NSTextField(labelWithString: "P para desenhar · T para escrever · V para selecionar")
    private let nameTag = BoardTag()
    private let notice = BoardTag()
    private var noticeWork: DispatchWorkItem?
    private var faded = false
    private var hintShown = true

    /// Quanto os painéis (arquivos, navegador) cobrem de cada lado na janela estreita: as barras ficam no que sobra.
    var covered: (left: CGFloat, right: CGFloat) = (0, 0) { didSet { if covered != oldValue { needsLayout = true } } }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Onde a lousa fica salva. Instância de teste não toca na do usuário; `--board-file <arquivo>` usa outra.
    static func file(arguments args: [String]) -> URL? {
        if let i = args.firstIndex(of: "--board-file"), i + 1 < args.count {
            return URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath)
        }
        if ["--dir", "--codex-dir", "--store"].contains(where: args.contains) { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dot/lousa.json")
    }

    init(frame: NSRect, file: URL?) {
        canvas = BoardCanvas(file: file)
        tools = BoardToolbar(canvas: canvas)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.canvas.cgColor
        hint.font = .systemFont(ofSize: 17, weight: .medium)
        hint.textColor = Theme.textPrimary
        gestures.font = .systemFont(ofSize: 12)
        gestures.textColor = Theme.textSecondary
        canvas.setAccessibilityLabel("Lousa")
        for v in [backdrop, hint, gestures, canvas, tools, corner, actions, nameTag, notice] as [NSView] { addSubview(v) }
        tools.paper = canvas
        corner.paper = canvas
        actions.paper = canvas
        models.action = { [weak self] in
            guard let self else { return }
            self.pop(self.modelMenu(), from: self.models)
        }
        convertShape.action = { [weak self] in
            guard let self else { return }
            self.pop(self.shapeMenu(), from: self.convertShape)
        }
        organize.action = { [weak self] in
            guard let self else { return }
            self.pop(self.arrangementMenu(), from: self.organize)
        }
        duplicate.toolTip = "Duplicar seleção (D)"
        duplicate.action = { [weak self] in self?.canvas.duplicateSelection() }
        focus.toolTip = "Enquadrar seleção (Z)"
        focus.action = { [weak self] in self?.canvas.focusSelection() }
        for button in [models, convertShape, organize, duplicate, focus] {
            button.action = tools.returningFocus(button.action)
            actions.addSubview(button)
        }
        nameTag.isHidden = true
        notice.isHidden = true

        minus.action = { [weak self] in self?.canvas.zoomOut() }
        plus.action = { [weak self] in self?.canvas.zoomIn() }
        zoomLabel.toolTip = "Voltar a 100%"
        zoomLabel.action = { [weak self] in self?.canvas.resetZoom() }
        fit.action = { [weak self] in self?.canvas.showAll() }
        more.action = { [weak self] in self?.showMore() }
        // Clicou num botão, o teclado volta para o papel: as teclas e ⌘Z são dele.
        for b in [minus, plus, fit, more] { b.action = tools.returningFocus(b.action) }
        zoomLabel.action = tools.returningFocus(zoomLabel.action)
        for v in [minus, zoomLabel, plus, fit, more] as [NSView] { corner.addSubview(v) }
        tools.onTag = { [weak self] button in self?.showTag(button) }
        canvas.onChange = { [weak self] in self?.refresh() }
        canvas.onCamera = { [weak self] in self?.follow() }
        refresh()
        follow()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Estado

    private func refresh() {
        tools.refresh()
        layoutActions(left: covered.left + 14)
        fade(canvas.isDrawing)
        let shows = canvas.isEmpty && !canvas.isDrawing && canvas.editor == nil
        if shows != hintShown {
            hintShown = shows
            hint.alphaValue = shows ? 1 : 0
            gestures.alphaValue = hint.alphaValue
        }
    }

    private func follow() {
        backdrop.look(from: canvas.origin, zoom: canvas.zoom)
        let title = "\(Int((canvas.zoom * 100).rounded()))%"
        if zoomLabel.title != title { zoomLabel.title = title }
    }

    /// Durante o traço as barras quase somem e não pegam o mouse.
    func fade(_ on: Bool) {
        guard on != faded else { return }
        faded = on
        if on { nameTag.isHidden = true }
        animate(on ? 0.12 : 0.22) { for v in [tools, corner, actions] { v.animator().alphaValue = on ? 0.22 : 1 } }
        // O traço acabou em cima de uma barra: a seta volta sem esperar o mouse andar.
        if !on, let window, window.isKeyWindow, let superview,
           let v = hitTest(superview.convert(window.mouseLocationOutsideOfEventStream, from: nil)), v !== canvas { NSCursor.arrow.set() }
    }

    private func animate(_ duration: Double, _ change: () -> Void) {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : duration
            change()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        guard let v, v !== canvas, !v.isDescendant(of: canvas) else { return v }
        let onPanel = v.isDescendant(of: tools) || v.isDescendant(of: corner) || v.isDescendant(of: actions)
        return onPanel && !faded ? v : (superview.map { bounds.contains(convert(point, from: $0)) } ?? false) ? canvas : nil
    }

    // MARK: Tamanho

    override func layout() {
        super.layout()
        backdrop.frame = bounds
        canvas.frame = bounds
        let left = covered.left, right = bounds.width - covered.right, free = right - left
        let size = tools.arrange(width: free - 28)
        // Sem espaço nem para a barra mais estreita (navegador aberto na janela mínima), melhor nenhuma barra do que uma cortada.
        tools.isHidden = size.width > free
        corner.isHidden = tools.isHidden
        tools.frame = NSRect(x: (left + (free - size.width) / 2).rounded(), y: bounds.height - size.height - 14, width: size.width, height: size.height)
        var x: CGFloat = 5
        for (v, w) in [(minus, 26), (zoomLabel, 58), (plus, 26), (fit, 26), (more, 26)] as [(NSView, CGFloat)] {
            v.frame = NSRect(x: x, y: 5, width: w, height: 26)
            x += w + 2
        }
        corner.frame = NSRect(x: right - x - 3 - 14, y: 12, width: x + 3, height: 36)
        layoutActions(left: left + 14)
        hint.sizeToFit(); gestures.sizeToFit()
        let top = ((bounds.height - size.height - 14) / 2 - 24).rounded()
        hint.isHidden = hint.frame.width + 16 > free
        gestures.isHidden = hint.isHidden || gestures.frame.width + 16 > free || top < corner.frame.maxY
        hint.frame.origin = NSPoint(x: (left + (free - hint.frame.width) / 2).rounded(), y: top)
        gestures.frame.origin = NSPoint(x: (left + (free - gestures.frame.width) / 2).rounded(), y: top + hint.frame.height + 6)
        placeNotice()
        nameTag.isHidden = true
        // "Ver tudo" enquadra no que as barras e os painéis deixam livre.
        canvas.insets = NSEdgeInsets(top: corner.frame.maxY + 16, left: left + 40,
                                     bottom: tools.isHidden ? 40 : bounds.height - tools.frame.minY + 16, right: covered.right + 40)
    }

    // MARK: Etiquetas e avisos

    private func showTag(_ button: BoardButton?) {
        guard let button, !faded else { nameTag.isHidden = true; return }
        nameTag.show(button.label, detail: button.shortcut)
        let a = convert(button.bounds, from: button)
        nameTag.frame.origin = NSPoint(x: min(max(covered.left + 8, (a.midX - nameTag.frame.width / 2).rounded()), bounds.width - covered.right - nameTag.frame.width - 8),
                                   y: tools.frame.minY - nameTag.frame.height - 6)
        nameTag.isHidden = false
    }

    private func placeNotice() {
        notice.frame.origin = NSPoint(x: (tools.frame.midX - notice.frame.width / 2).rounded(), y: tools.frame.minY - notice.frame.height - 40)
    }

    private func say(_ text: String) {
        notice.show(text, detail: nil)
        placeNotice()
        notice.isHidden = false
        noticeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.notice.isHidden = true }
        noticeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    // MARK: Ações

    private func layoutActions(left: CGFloat) {
        let count = canvas.selection.count
        var x: CGFloat = 5
        for button in [models, convertShape, organize, duplicate, focus] {
            button.sizeToFit()
            let show: Bool
            switch button {
            case models: show = true
            case convertShape: show = canvas.selectedKind != nil
            case organize: show = count >= 2 && canvas.arrangementCount >= 2
            default: show = count > 0
            }
            button.isHidden = !show || left + x + button.frame.width + 16 > corner.frame.minX
            if button.isHidden { continue }
            button.frame.origin = CGPoint(x: x, y: 5)
            x += button.frame.width + 2
        }
        actions.isHidden = tools.isHidden || models.isHidden
        actions.frame = NSRect(x: left, y: 12, width: x + 3, height: 36)
    }

    private func modelMenu() -> NSMenu {
        let menu = NSMenu()
        for diagram in BoardDiagram.allCases {
            let item = ClosureMenuItem(diagram.rawValue) { [weak self] in
                self?.canvas.insertDiagram(diagram)
                self?.say("Clique duas vezes para editar o texto")
            }
            item.image = diagram.preview
            menu.addItem(item)
        }
        return menu
    }

    private func shapeMenu() -> NSMenu {
        let menu = NSMenu()
        for (kind, title) in [(BoardFigure.Kind.rectangle, "Retângulo"), (.ellipse, "Elipse"), (.diamond, "Losango"), (.triangle, "Triângulo")] {
            let item = ClosureMenuItem(title) { [weak self] in self?.canvas.convertFigure(to: kind) }
            item.state = canvas.selectedKind == kind ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func arrangementMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let count = canvas.arrangementCount
        for mode in BoardArrangement.allCases {
            if mode == .top || mode == .across { menu.addItem(.separator()) }
            let item = ClosureMenuItem(mode.rawValue) { [weak self] in self?.canvas.arrange(mode) }
            item.isEnabled = count >= mode.minimum
            menu.addItem(item)
        }
        return menu
    }

    private func pop(_ menu: NSMenu, from button: NSView) {
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    private func showMore() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ClosureMenuItem("Copiar como imagem") { [weak self] in self?.copyImage() })
        menu.addItem(ClosureMenuItem("Exportar PNG…") { [weak self] in self?.export() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Limpar lousa") { [weak self] in self?.clear() })
        menu.items.forEach { $0.isEnabled = !canvas.isEmpty }
        if actions.isHidden || !canvas.selection.isEmpty {
            menu.insertItem(.separator(), at: 0)
            let insert = NSMenuItem(title: "Inserir modelo", action: nil, keyEquivalent: "")
            insert.submenu = modelMenu()
            menu.insertItem(insert, at: 0)
        }
        if !canvas.selection.isEmpty {
            menu.insertItem(ClosureMenuItem("Ver seleção") { [weak self] in self?.canvas.focusSelection() }, at: 0)
            menu.insertItem(ClosureMenuItem("Duplicar seleção") { [weak self] in self?.canvas.duplicateSelection() }, at: 0)
            if canvas.selectedKind != nil {
                let shape = NSMenuItem(title: "Trocar forma", action: nil, keyEquivalent: "")
                shape.submenu = shapeMenu()
                menu.insertItem(shape, at: 0)
            }
            if canvas.arrangementCount >= 2 {
                let arrange = NSMenuItem(title: "Organizar seleção", action: nil, keyEquivalent: "")
                arrange.submenu = arrangementMenu()
                menu.insertItem(arrange, at: 0)
            }
        }
        pop(menu, from: more)
    }

    private func copyImage() {
        guard let png = png() else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
        say("Imagem copiada")
    }

    private func clear() {
        canvas.clear()
        say("Lousa limpa. ⌘Z traz de volta")
    }

    private func png() -> Data? {
        (canvas.image()?.representations.first as? NSBitmapImageRep)?.representation(using: .png, properties: [:])
    }

    private func export() {
        guard let window, let png = png() else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Lousa \(Date().formatted(.iso8601.year().month().day())).png"
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            do { try png.write(to: url, options: .atomic); self?.say("Imagem salva") } catch { NSAlert(error: error).beginSheetModal(for: window) }
        }
    }
}

// MARK: - Barra

/// Painel flutuante, com a seta comum do mouse por cima do cursor da ferramenta.
class BoardPanel: NSVisualEffectView {
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Radius.panel
        layer?.cornerCurve = .continuous
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self))
        // Um traço claro atrás da barra não pode competir com os botões.
        let shade = Shade(frame: bounds)
        shade.autoresizingMask = [.width, .height]
        shade.wantsLayer = true
        shade.layer?.backgroundColor = Theme.explorer.withAlphaComponent(0.8).cgColor
        shade.layer?.cornerRadius = Radius.panel
        shade.layer?.cornerCurve = .continuous
        addSubview(shade)
    }

    private final class Shade: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
    // Rolar e dar zoom com o mouse em cima de uma barra continua movendo o papel.
    weak var paper: NSView?
    override func scrollWheel(with event: NSEvent) { paper?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { paper?.magnify(with: event) }
    override func smartMagnify(with event: NSEvent) { paper?.smartMagnify(with: event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    // Clique na folga entre os botões não risca a lousa.
    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
}

final class BoardToolbar: BoardPanel {
    static let widths: [CGFloat] = [2, 4, 8]
    var onTag: ((BoardButton?) -> Void)?
    private let canvas: BoardCanvas
    private let toolButtons: [(BoardTool, BoardButton)]
    private let inkButtons: [(BoardInk, BoardButton)]
    private let widthButtons: [(CGFloat, BoardButton)]
    private let undoButton = BoardButton(.icon(.undo), label: "Desfazer", shortcut: "⌘Z")
    private let redoButton = BoardButton(.icon(.redo), label: "Refazer", shortcut: "⇧⌘Z")
    /// A última que risca: escolher uma cor com a borracha na mão volta para ela.
    private var drawing = BoardTool.pen

    init(canvas: BoardCanvas) {
        self.canvas = canvas
        toolButtons = BoardTool.allCases.map { tool in
            let (icon, label, key): (DotPattern, String, String) = switch tool {
            case .pen: (.pen, "Caneta", "P")
            case .marker: (.marker, "Marca-texto", "M")
            case .eraser: (.eraser, "Borracha", "E")
            case .select: (.pointer, "Selecionar", "V")
            case .rectangle: (.rectangle, "Retângulo", "R")
            case .ellipse: (.ellipse, "Elipse", "O")
            case .diamond: (.diamond, "Losango", "L")
            case .triangle: (.triangle, "Triângulo", "G")
            case .wire: (.wire, "Fio", "F")
            case .text: (.text, "Texto", "T")
            }
            return (tool, BoardButton(.icon(icon), label: label, shortcut: key, choice: true))
        }
        inkButtons = BoardInk.allCases.map { ink in
            let label = switch ink {
            case .white: "Branco"
            case .orange: "Laranja"
            case .yellow: "Amarelo"
            case .green: "Verde"
            case .blue: "Azul"
            case .pink: "Rosa"
            }
            return (ink, BoardButton(.dot(13, ink.color), label: label, shortcut: nil, choice: true))
        }
        widthButtons = zip(Self.widths, ["Fina", "Média", "Grossa"]).map {
            ($0, BoardButton(.dot(Self.dot(for: $0), Theme.icon), label: $1, shortcut: "[ ]", choice: true))
        }
        super.init(frame: .zero)
        for (tool, b) in toolButtons { b.action = { [weak self] in self?.canvas.tool = tool } }
        for (ink, b) in inkButtons {
            b.action = { [weak self] in
                guard let self else { return }
                if self.canvas.tool == .eraser { self.canvas.tool = self.drawing }
                self.canvas.pick(ink: ink)
            }
        }
        for (width, b) in widthButtons { b.action = { [weak self] in self?.canvas.pick(width: width) } }
        undoButton.action = { [weak self] in self?.canvas.undo(nil) }
        redoButton.action = { [weak self] in self?.canvas.redo(nil) }
        for b in buttons {
            b.action = returningFocus(b.action)
            b.onHover = { [weak self] view, inside in self?.onTag?(inside ? view as? BoardButton : nil) }
            addSubview(b)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.toolbar)
        setAccessibilityLabel("Ferramentas da lousa")
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    var buttons: [BoardButton] { toolButtons.map(\.1) + inkButtons.map(\.1) + widthButtons.map(\.1) + [undoButton, redoButton] }

    func refresh() {
        if canvas.tool == .pen || canvas.tool == .marker { drawing = canvas.tool }
        for (tool, b) in toolButtons {
            b.isOn = tool == canvas.tool
            // A ferramenta que risca mostra a cor que vai sair dela.
            b.tint = b.isOn && tool.usesInk ? canvas.ink.color : nil
        }
        for (ink, b) in inkButtons { b.isOn = ink == canvas.ink }
        let nearest = Self.nearest(to: canvas.lineWidth)
        for (width, b) in widthButtons {
            b.isOn = width == nearest
            b.dotSize = Self.dot(for: b.isOn ? canvas.lineWidth : width)
        }
        undoButton.isEnabled = canvas.canUndo
        redoButton.isEnabled = canvas.canRedo
    }

    func returningFocus(_ action: (() -> Void)?) -> () -> Void {
        { [weak canvas] in
            action?()
            canvas?.takeFocus()
        }
    }

    /// Ponto que representa a espessura no botão: cresce menos que ela, para a de 24 caber.
    static func dot(for width: CGFloat) -> CGFloat { min(20, max(2.5, 3 * pow(width, 0.6))).rounded() }

    /// As teclas passam por espessuras que não têm botão: acende o mais próximo, com o ponto do tamanho de verdade.
    static func nearest(to width: CGFloat) -> CGFloat { widths.min { abs($0 - width) < abs($1 - width) }! }

    /// Uma linha; sem espaço, duas (ferramentas em cima, cores, espessuras e desfazer embaixo), três ou cinco. Devolve o tamanho.
    func arrange(width limit: CGFloat) -> NSSize {
        let side: CGFloat = 32, small: CGFloat = 26, gap: CGFloat = 14, pad: CGFloat = 5
        typealias Group = (views: [BoardButton], width: CGFloat)
        func kit(_ kinds: [BoardTool]) -> Group { (toolButtons.filter { kinds.contains($0.0) }.map(\.1), side) }
        let hand = kit([.pen, .marker, .eraser, .select]), figures = kit([.rectangle, .ellipse, .diamond, .triangle]), links = kit([.wire, .text])
        let inks: Group = (inkButtons.map(\.1), small)
        let widths: Group = (widthButtons.map(\.1), small), history: Group = ([undoButton, redoButton], side)
        func length(_ row: [Group]) -> CGFloat {
            2 * pad + row.reduce(0) { $0 + CGFloat($1.views.count) * $1.width } + CGFloat(row.count - 1) * gap
        }
        let options = [[[hand, figures, links, inks, widths, history]], [[hand, figures, links], [inks, widths, history]],
                       [[hand, links], [figures, history], [inks, widths]], [[hand], [figures], [links, history], [inks], [widths]]]
        let rows = options.first { $0.allSatisfy { length($0) <= limit } } ?? options[options.count - 1]
        let total = rows.map(length).max() ?? 0
        for (r, row) in rows.enumerated() {
            var x = ((total - length(row)) / 2).rounded() + pad
            for group in row {
                for v in group.views {
                    v.frame = NSRect(x: x, y: pad + CGFloat(r) * (side + 2), width: group.width, height: side)
                    x += group.width
                }
                x += gap
            }
        }
        return NSSize(width: total, height: 2 * pad + CGFloat(rows.count) * side + CGFloat(rows.count - 1) * 2)
    }
}

/// Botão da barra: um desenho em pontos, ou um ponto só (cor e espessura).
final class BoardButton: HoverView {
    enum Face { case icon(DotPattern), dot(CGFloat, NSColor) }
    var action: (() -> Void)?
    let label: String
    let shortcut: String?
    private let face: Face
    private let choice: Bool
    private let icon = DotMatrixLayer()
    private let dot = CALayer()
    /// Diâmetro do ponto (cor ou espessura).
    var dotSize: CGFloat = 0 { didSet { if dotSize != oldValue { needsLayout = true } } }
    var isOn = false { didSet { if isOn != oldValue { refreshHighlight(); needsLayout = true } } }
    var tint: NSColor? { didSet { if tint != oldValue { refreshHighlight() } } }
    var isEnabled = true { didSet { if isEnabled != oldValue { refreshHighlight(); setAccessibilityEnabled(isEnabled) } } }

    /// `choice`: uma opção de um grupo, que fica acesa enquanto escolhida.
    init(_ face: Face, label: String, shortcut: String?, choice: Bool = false) {
        self.face = face
        self.label = label
        self.shortcut = shortcut
        self.choice = choice
        super.init(frame: .zero)
        highlight.cornerRadius = Radius.control
        switch face {
        case .icon(let pattern):
            icon.pitch = 2.1
            icon.show(pattern)
            layer?.addSublayer(icon)
        case .dot(let size, _):
            dotSize = size
            layer?.addSublayer(dot)
        }
        setAccessibilityElement(true)
        setAccessibilityLabel(label)
        setAccessibilityHelp(shortcut)
        setAccessibilityRole(choice ? .radioButton : .button)
        refreshHighlight()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func refreshHighlight() {
        super.refreshHighlight()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        highlight.backgroundColor = NSColor(white: 1, alpha: isOn ? 0.14 : hovering && isEnabled ? 0.07 : 0).cgColor
        let lit = (hovering || isOn) ? Theme.textPrimary : Theme.icon
        icon.color = isEnabled ? tint ?? lit : NSColor(white: 1, alpha: 0.22)
        if case .dot(_, let color) = face { dot.backgroundColor = (color == Theme.icon ? lit : color).cgColor }
        CATransaction.commit()
        if choice { setAccessibilityValue(isOn) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let tile = min(bounds.width, bounds.height)
        highlight.frame = NSRect(x: (bounds.width - tile) / 2, y: (bounds.height - tile) / 2, width: tile, height: tile)
        icon.frame = bounds
        if case .dot = face {
            dot.frame = NSRect(x: bounds.midX - dotSize / 2, y: bounds.midY - dotSize / 2, width: dotSize, height: dotSize)
            dot.cornerRadius = Radius.pill(dotSize)
        }
        CATransaction.commit()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if isEnabled { icon.ripple() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        action?()
        return true
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }
}

/// Etiqueta de nome e atalho, igual às da lateral; também serve de aviso curto.
final class BoardTag: NSView {
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.tag.cgColor
        layer?.cornerRadius = Radius.control
        layer?.cornerCurve = .continuous
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = Theme.textPrimary
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = Theme.textSecondary
        addSubview(title)
        addSubview(detail)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, detail more: String?) {
        title.stringValue = text
        detail.stringValue = more ?? ""
        detail.isHidden = more == nil
        title.sizeToFit(); detail.sizeToFit()
        let h: CGFloat = 26, w = title.frame.width + (more == nil ? 0 : detail.frame.width + 8) + 20
        setFrameSize(NSSize(width: ceil(w), height: h))
        title.frame.origin = NSPoint(x: 10, y: ((h - title.frame.height) / 2).rounded())
        detail.frame.origin = NSPoint(x: title.frame.maxX + 8, y: ((h - detail.frame.height) / 2).rounded())
    }
}
