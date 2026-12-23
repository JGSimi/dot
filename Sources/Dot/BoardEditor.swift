import AppKit

/// Campo de texto por cima da lousa enquanto se escreve, na posição, letra e zoom em que o texto vai ficar.
/// Return quebra a linha; Esc, ⌘Return ou clicar fora termina.
final class BoardEditor: NSTextView {
    /// Elemento em edição; nil = texto novo.
    let id: Int?
    /// Onde e como está: a forma dona do texto, ou o texto solto.
    var figure: BoardFigure?
    var text: BoardText?
    var line: CGFloat
    var ink: BoardInk { didSet { if ink != oldValue { restyle() } } }
    var onDone: (() -> Void)?
    private let history = UndoManager()
    private var camera = BoardCamera()

    init(id: Int?, figure: BoardFigure?, text: BoardText?, line: CGFloat, ink: BoardInk) {
        self.id = id; self.figure = figure; self.text = text; self.line = line; self.ink = ink
        let storage = NSTextStorage(), layout = NSLayoutManager(), room = NSTextContainer(size: NSSize(width: 1e6, height: 1e6))
        room.lineFragmentPadding = 0
        room.widthTracksTextView = false
        layout.addTextContainer(room)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: room)
        textContainerInset = .zero
        drawsBackground = false
        isRichText = false
        allowsUndo = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isContinuousSpellCheckingEnabled = false
        focusRingType = .none
        string = figure?.label ?? text?.string ?? ""
        setAccessibilityLabel(figure == nil ? "Texto" : "Texto da forma")
    }
    required init?(coder: NSCoder) { fatalError() }

    private var size: CGFloat { figure == nil ? text?.size ?? 16 : BoardFigure.labelSize(line: line) }

    func follow(_ c: BoardCamera) {
        let zoomed = c.zoom != camera.zoom || font == nil
        camera = c
        if zoomed || typingAttributes[.paragraphStyle] == nil { restyle() } else { place() }
    }

    func restyle() {
        let k = size * camera.zoom, p = NSMutableParagraphStyle()
        p.minimumLineHeight = k * BoardLabel.leading
        p.maximumLineHeight = k * BoardLabel.leading
        p.alignment = figure == nil ? .left : .center
        let look: [NSAttributedString.Key: Any] = [.font: BoardLabel.font(k), .foregroundColor: ink.color, .paragraphStyle: p]
        textStorage?.setAttributes(look, range: NSRange(location: 0, length: textStorage?.length ?? 0))
        typingAttributes = look
        insertionPointColor = ink.color
        place()
    }

    private func place() {
        guard let layout = layoutManager, let room = textContainer else { return }
        let z = camera.zoom, step = size * z * BoardLabel.leading
        let inner = figure?.inner(line: line)
        room.size = NSSize(width: inner.map { max(1, $0.width * z) } ?? 1e6, height: 1e6)
        layout.ensureLayout(for: room)
        var used = layout.usedRect(for: room).size
        used.height = max(used.height, layout.extraLineFragmentRect.maxY, step)
        if let inner {
            let c = camera.view(CGPoint(x: inner.midX, y: inner.midY))
            frame = NSRect(x: c.x - inner.width * z / 2, y: c.y - used.height / 2, width: inner.width * z, height: used.height)
        } else if let text {
            // Folga à direita para o cursor não sumir na beirada.
            frame = NSRect(origin: camera.view(text.origin), size: NSSize(width: used.width + step, height: used.height))
        }
    }

    override func didChangeText() { super.didChangeText(); place() }

    override var undoManager: UndoManager? { history }
    @objc func undo(_ sender: Any?) { history.undo() }
    @objc func redo(_ sender: Any?) { history.redo() }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): history.canUndo
        case #selector(redo(_:)): history.canRedo
        default: super.validateUserInterfaceItem(item)
        }
    }

    override func cancelOperation(_ sender: Any?) { onDone?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76, event.modifierFlags.contains(.command) { onDone?(); return }
        super.keyDown(with: event)
    }
    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        // Depois da troca de foco: tirar a vista no meio dela confundiria a janela.
        if ok { DispatchQueue.main.async { [weak self] in self?.onDone?() } }
        return ok
    }
}
