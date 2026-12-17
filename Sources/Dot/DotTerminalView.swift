import AppKit
import SwiftTerm

/// Terminal da sessão que aceita arquivos arrastados (do explorador ou do Finder):
/// o caminho entra no prompt do claude como menção.
final class DotTerminalView: LocalProcessTerminalView {
    var baseDirectory: URL?
    /// Clique dentro do terminal (no modo workflow, torna esta sessão a atual).
    var onClick: (() -> Void)?
    /// Tecla apertada com este terminal em foco (vem do monitor de teclado: o SwiftTerm manda as teclas direto ao processo).
    var onKeyDown: ((NSEvent) -> Void)?
    private var inputRevision = 0
    func noteInput() { inputRevision &+= 1 }
    private let dropHighlight = CALayer()

    override func mouseDown(with event: NSEvent) {
        noteInput()
        onClick?()
        super.mouseDown(with: event)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
        dropHighlight.borderColor = Theme.caret.withAlphaComponent(0.6).cgColor
        dropHighlight.borderWidth = 1.5
        dropHighlight.cornerRadius = Radius.drop
        dropHighlight.cornerCurve = .continuous
        dropHighlight.isHidden = true
        layer?.addSublayer(dropHighlight)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Zoom do canvas. A camada desenha no tamanho em que o terminal aparece na tela: o texto fica nítido ao afastar
    /// (em vez de um bitmap grande encolhido pela GPU) e o desenho fica mais leve. Ao aproximar, para em 1,5×.
    var canvasZoom: CGFloat = 1 {
        didSet { if canvasZoom != oldValue { applyCanvasZoom() } }
    }

    /// Depuração: `--blurry-zoom` mantém o desenho em tamanho cheio, para comparar.
    private static let sharpZoom = !CommandLine.arguments.contains("--blurry-zoom")

    private func applyCanvasZoom() {
        guard let layer, let window else { return }
        let factor = Self.sharpZoom ? min(max(canvasZoom, 0.2), 1.5) : 1
        let scale = window.backingScaleFactor * factor
        guard abs(layer.contentsScale - scale) > 0.005 else { return }
        layer.contentsScale = scale
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyCanvasZoom()  // o AppKit repõe a escala da tela: volta a do zoom
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyCanvasZoom()
    }

    /// Fora de um cartão do canvas, escala normal (quem adota o terminal no cartão dá o zoom depois).
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        canvasZoom = 1
    }

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    private func showDrop(_ on: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        dropHighlight.frame = bounds.insetBy(dx: 1, dy: 1)
        dropHighlight.isHidden = !on
        CATransaction.commit()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !fileURLs(sender).isEmpty else { return [] }
        showDrop(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { showDrop(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        showDrop(false)
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        noteInput()
        send(txt: urls.map { Mention.text(for: $0, base: baseDirectory) }.joined())
        window?.makeFirstResponder(self)
        return true
    }
}

enum Mention {
    /// "@caminho/relativo " dentro do projeto; caminho completo fora dele. Aspas se tiver espaço.
    static func text(for url: URL, base: URL?) -> String {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let path = url.standardizedFileURL.path
        if let base {
            let root = base.standardizedFileURL.path
            if path.hasPrefix(root + "/") {
                let rel = String(path.dropFirst(root.count + 1)) + (isDir.boolValue ? "/" : "")
                return "@" + quoted(rel) + " "
            }
        }
        return quoted(path) + " "
    }

    private static func quoted(_ s: String) -> String { s.contains(" ") ? "\"\(s)\"" : s }
}

extension DotTerminalView {
    /// Texto atual da tela (com um pouco do histórico), para a sessão conectada "ver" esta.
    /// Não mexe se o usuário estiver com algo selecionado.
    func screenText(maxLines: Int = 160) -> String? {
        guard !selectionActive, maxLines > 0,
              let screen = terminalContentSnapshot(region: .history(maximumScrollbackRows: maxLines)) else { return nil }
        var lines = screen.rows.map { row in
            var line = row.text
            while line.last?.isWhitespace == true { line.removeLast() }
            return line
        }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    /// Só entrega na caixa de entrada ativa, nunca num shell, diálogo ou rascunho.
    func isIdlePrompt(for tool: SessionTool) -> Bool {
        guard !selectionActive, let screen = terminalContentSnapshot(region: .viewport),
              screen.inputState.bracketedPasteMode, screen.liveTopRow == screen.capturedRange.lowerBound else { return false }
        let rows = screen.rows
        let symbol = tool == .codex ? "›" : "❯"
        guard let i = rows.lastIndex(where: { $0.text.hasPrefix(symbol) }),
              i > 0, i + 1 < rows.count, i >= rows.count - 8 else { return false }
        let ruled = rows[i - 1].text.contains("───") && rows[i + 1].text.contains("───")
        if tool == .codex {
            // Em terminais com cor de fundo o Codex usa espaço, sem as duas linhas.
            let plain = rows[i - 1].text.trimmingCharacters(in: .whitespaces).isEmpty
                && rows[i + 1].text.trimmingCharacters(in: .whitespaces).isEmpty
            guard ruled || (plain && rows[i].cells.first?.attribute.style.contains(.bold) == true) else { return false }
        } else if !ruled { return false }
        guard screen.cursorRow == rows[i].absoluteRow, screen.cursorColumn == 2,
              Self.emptyInput(rows[i], tool: tool) else { return false }
        let footer = rows.suffix(from: max(0, i - 3)).map(\.text).joined(separator: " ").lowercased()
        let dialogs = ["do you want to", "enter to confirm", "esc to cancel", "trust this folder", "esc to interrupt",
                       "esc to stop", "tab to queue", "approval required", "enter to select"]
        return !dialogs.contains { footer.contains($0) }
    }

    private static func emptyInput(_ row: TerminalContentRowSnapshot, tool: SessionTool) -> Bool {
        // O separador de "❯ " é U+00A0 no Claude Code. Só vale nessa posição.
        guard row.cells.count > 2, row.cells[1].text == " " ||
                (tool == .claude && row.cells[1].text == "\u{a0}") else { return false }
        let input = row.cells.dropFirst(2)
        let visible = input.filter { !$0.isBlank && $0.text != " " }
        if visible.allSatisfy({ $0.attribute.style.contains(.dim) }) { return true }
        // No tema escuro o Claude também usa cinza explícito, com o primeiro
        // caractere da sugestão sob o cursor invertido. Não liberar texto comum
        // nem um rascunho cujo cursor tenha voltado ao início.
        guard tool == .claude, let first = input.first, input.count >= 5,
              input.prefix(3).map(\.text).joined() == "Try",
              input.dropFirst(3).first?.text.first?.isWhitespace == true else { return false }
        let covered = first.attribute.style.contains(.inverse) ? 1 : 0
        return visible.dropFirst(covered).allSatisfy { cell in
            if cell.attribute.style.contains(.dim) { return true }
            switch cell.attribute.fg {
            case let .trueColor(r, g, b): return r == g && g == b && r < 200
            case let .ansi256(code): return code == 8 || (232...251).contains(code)
            default: return false
            }
        }
    }

    /// Um prompt, sem códigos de controle do remetente. Se o usuário interagir durante a colagem,
    /// deixa a decisão de enviar para ele.
    func submitPrompt(_ text: String) {
        let input = inputRevision
        let clean = text.components(separatedBy: .controlCharacters).joined(separator: " ")
        send(txt: "\u{1b}[200~" + clean + "\u{1b}[201~")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.inputRevision == input,
                  self.terminalInputStateSnapshot()?.bracketedPasteMode == true else { return }
            self.send(txt: "\r")
        }
    }
}
