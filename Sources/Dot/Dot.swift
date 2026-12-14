import AppKit
import SwiftTerm

/// Uma sessão = um terminal rodando o claude numa pasta.
final class Session: NSObject, LocalProcessTerminalViewDelegate {
    let directory: URL
    let terminal: DotTerminalView
    /// Nome fixo da sessão (`claude --name`), o mesmo que as outras sessões veem para mandar mensagem.
    let handle: String
    /// Posição no canvas do modo workflow.
    var canvasFrame: NSRect?
    /// Avisos do Dot esperando o claude ficar livre (prompt vazio e parado) para serem entregues.
    var pendingNotices: [String] = []
    private(set) var title = ""
    var needsAttention = false
    private(set) var exited = false

    var onChange: ((Session) -> Void)?
    var onAttention: ((Session) -> Void)?
    var onExit: ((Session) -> Void)?

    init(directory: URL, handle: String) {
        self.directory = directory
        self.handle = handle
        terminal = DotTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        super.init()
        terminal.baseDirectory = directory
        Theme.apply(to: terminal)
        terminal.optionAsMetaKey = true
        terminal.processDelegate = self
    }

    /// Chamar depois que o terminal já está na tela com o tamanho certo (o PTY nasce com esse tamanho).
    func start() {
        let cmd = Shell.claudeCommand(name: handle)
        terminal.startProcess(executable: cmd.executable, args: cmd.args,
                              environment: Shell.environment(), execName: cmd.execName,
                              currentDirectory: directory.path)
    }

    /// Nome curto para a barra: o título que o claude dá à tarefa, sem o símbolo de status na frente.
    /// Nome da tarefa dado pelo claude; nil enquanto ele ainda não deu um.
    var taskTitle: String? {
        let cleaned = title.drop { !$0.isLetter && !$0.isNumber }.trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty || cleaned == "Claude Code" || cleaned == handle || exited { return nil }
        return cleaned
    }

    /// Sem nome de tarefa ainda: "Nova sessão" (o atalho ⌘N ao lado diferencia uma da outra).
    func displayTitle(fallbackNumber n: Int) -> String {
        taskTitle ?? (exited ? "Shell" : "Nova sessão")
    }

    func stop() {
        guard !exited else { return }
        exited = true
        terminal.terminate()
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        self.title = title
        onChange?(self)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        exited = true
        onExit?(self)
    }

    func bellRang(source: LocalProcessTerminalView, style: BellStyle) { onAttention?(self) }

    func notificationPosted(source: LocalProcessTerminalView, title: String, body: String) { onAttention?(self) }
}

/// Um dot = uma pasta (projeto), com uma ou mais sessões.
@MainActor
final class Dot {
    let directory: URL
    var sessions: [Session] = []
    var current: Session?
    /// Arquivo aberto na pré-visualização deste dot (cada dot lembra o seu).
    var previewURL: URL?

    init(directory: URL) { self.directory = directory }

    /// Contador para nomes de sessão (`dot-1`, `dot-2`…); não reaproveita números.
    var nextHandleNumber = 1

    /// Árvore de arquivos, criada só quando o explorador é aberto neste dot.
    private(set) lazy var tree = FileTree(directory: directory)

    var name: String { directory.lastPathComponent }
    var needsAttention: Bool { sessions.contains { $0.needsAttention } }
    var currentIndex: Int? { sessions.firstIndex { $0 === current } }
}
