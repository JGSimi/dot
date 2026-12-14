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
    private let dropHighlight = CALayer()

    override func mouseDown(with event: NSEvent) {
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
        if getSelection() != nil { return nil }
        selectAll()
        let all = getSelection()
        selectNone()
        guard let all else { return nil }
        var lines = all.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        while let last = lines.last, last.isEmpty { lines.removeLast() }
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    /// O claude está parado com o prompt vazio? Só então é seguro escrever e apertar Enter:
    /// num diálogo de permissão, com rascunho do usuário ou no shell, o Enter faria outra coisa.
    func isIdleClaudePrompt() -> Bool {
        guard let text = screenText(maxLines: 40) else { return false }
        let lines = text.components(separatedBy: "\n")
        guard let i = lines.lastIndex(where: { $0.hasPrefix("❯") }) else { return false }
        // Caixa do prompt do Claude Code: bordas "───" logo acima e logo abaixo.
        guard i > 0, i + 1 < lines.count, lines[i - 1].contains("───"), lines[i + 1].contains("───") else { return false }
        let typed = lines[i].dropFirst().trimmingCharacters(in: .whitespaces)
        // Vazio, ou só a sugestão cinza que o Claude Code mostra ("Try ...").
        guard typed.isEmpty || typed.hasPrefix("Try \"") else { return false }
        let lower = text.lowercased()
        let dialogs = ["do you want to", "enter to confirm", "esc to cancel", "trust this folder", "esc to interrupt"]
        return !dialogs.contains { lower.contains($0) }
    }

    /// Escreve no prompt como colagem (sem disparar autocompletar) e envia. Use só com `isIdleClaudePrompt()`.
    func submitPrompt(_ text: String) {
        send(txt: "\u{1b}[200~" + text + "\u{1b}[201~")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.send(txt: "\r") }
    }
}
