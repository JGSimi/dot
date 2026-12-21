import AppKit
import SwiftTerm

/// Uma sessão = um terminal rodando o Claude ou o Codex numa pasta.
final class Session: NSObject, LocalProcessTerminalViewDelegate {
    let directory: URL
    private(set) var tool: SessionTool
    private(set) var conversation: UUID?
    private(set) var picker = false
    private var clientPID: pid_t?
    private(set) var openedFromShell = false
    /// Falso quando o Claude ou o Codex fechou e ficou só o shell (ou outro programa na frente).
    private(set) var clientRunning = true
    private var monitor: DispatchSourceTimer?
    private static let processQueue = DispatchQueue(label: "dev.joao.dot.session", qos: .utility)
    var onIdentity: ((Session, Bool) -> Void)?
    let terminal: DotTerminalView
    /// Nome fixo da sessão (`claude --name`), o mesmo que as outras sessões veem para mandar mensagem.
    let handle: String
    /// Posição no canvas do modo workflow.
    var canvasFrame: NSRect?
    let bridge = SessionBridge()
    /// Avisos e mensagens ainda não entregues (`SessionLinks.swift`).
    var pendingNotices: [Notice] = []
    private var nextDelivery: TimeInterval = 0
    private(set) var title = ""
    var needsAttention = false
    private(set) var exited = false
    /// Fixa: fechar encerra o processo, mas o cartão fica e reabre a mesma conversa.
    var pinned = false
    /// Fechada e guardada, sem processo. Reabrir troca por uma sessão nova no mesmo lugar.
    private(set) var asleep = false
    private var savedTitle: String?
    /// Pedido para reabrir (`true` = conversa nova em vez da guardada).
    var onWake: ((Session, Bool) -> Void)?
    /// Id do arquivo de estado (`SessionStatus`); novo a cada sessão, então estado de outra não se mistura.
    let statusID = UUID().uuidString
    /// Claude e Codex sinalizam mudanças de estado pela sequência OSC 7501.
    private var terminalStatus: TerminalOscObservation?
    private(set) var activity: SessionActivity = .idle

    var onChange: ((Session) -> Void)?
    var onAttention: ((Session) -> Void)?
    var onExit: ((Session) -> Void)?
    var onActivity: ((Session) -> Void)?
    /// Esta sessão mandou mensagem (SendMessage) para a sessão com este nome.
    var onMessage: ((Session, String) -> Void)?
    /// O cliente fechou ou voltou (`clientRunning`).
    var onClientChange: ((Session) -> Void)?
    /// O aceite automático aceitou este pedido sem diálogo.
    var onAutoAccepted: ((Session, PermissionRequest) -> Void)?
    /// Um hook entregou no contexto da sessão estes avisos da caixa de entrada.
    var onInboxTaken: ((Session, [UUID]) -> Void)?

    init(directory: URL, handle: String, tool: SessionTool = .claude) {
        self.tool = tool
        self.directory = directory
        self.handle = handle
        terminal = DotTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        super.init()
        terminal.baseDirectory = directory
        Theme.apply(to: terminal)
        terminal.optionAsMetaKey = true
        terminal.processDelegate = self
        terminal.onKeyDown = { [weak self] event in self?.userKey(event) }
        terminalStatus = terminal.observeOscEvents(codes: [7501]) { [weak self] event in
            let state = String(decoding: event.payload, as: UTF8.self).split(separator: ":").first
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.exited else { return }
                switch state {
                case "state=idle": self.setActivity(self.activity == .working ? .ready : .idle)
                // O Claude iniciado pelo shell pode terminar sem um hook Stop ou outro idle.
                case "state=done": self.setActivity(.ready)
                case "state=working", "state=running", "state=busy": self.setActivity(.working)
                case "state=waiting", "state=blocked", "state=attention": self.terminalAttention()
                case "state=clear": self.setActivity(.idle)
                default: break
                }
            }
        }
    }

    /// Chamar depois que o terminal já está na tela com o tamanho certo (o PTY nasce com esse tamanho).
    func start(conversation: UUID? = nil, picker: Bool = false) {
        let conversation = resumable(conversation)
        self.conversation = conversation
        self.picker = picker
        let cmd = Shell.sessionCommand(tool: tool, name: handle, port: bridge.name, conversation: conversation, picker: picker)
        SessionStatusWatcher.shared.register(self)
        let env = Shell.environment() + ["DOT_STATUS_FILE=\(SessionStatus.file(for: statusID).path)",
                                         "DOT_BIN=\(Bundle.main.executableURL!.path)", "DOT_PROJECT=\(directory.path)"]
        terminal.startProcess(executable: cmd.executable, args: cmd.args,
                              environment: env, execName: cmd.execName,
                              currentDirectory: directory.path)
        let pid = terminal.process.shellPid
        guard pid > 0 else { return }
        let timer = DispatchSource.makeTimerSource(queue: Self.processQueue)
        timer.schedule(deadline: .now() + .milliseconds(250), repeating: .milliseconds(900), leeway: .milliseconds(150))
        final class Seen { var client = false }
        let seen = Seen()  // só mexido na fila do timer
        timer.setEventHandler { [weak self] in
            guard let client = SessionProcess.foreground(shell: pid) else {
                // Avisa uma vez quando o cliente sai da frente; antes do primeiro, o shell ainda está abrindo.
                if seen.client { seen.client = false; DispatchQueue.main.async { [weak self] in self?.clientLeft() } }
                return
            }
            seen.client = true
            DispatchQueue.main.async { [weak self] in self?.observe(client) }
        }
        monitor = timer
        timer.resume()
    }

    /// Conversa do Claude que nunca recebeu mensagem não fica em disco: retomar daria erro e deixaria só o shell.
    private func resumable(_ id: UUID?) -> UUID? {
        guard let id, tool != .claude || ClaudeStatusLine.hasConversation(id) else { return nil }
        return id
    }

    /// Em vez de `start`: a sessão fica no lugar, sem processo, com a conversa guardada para reabrir.
    func sleep(conversation: UUID?) {
        self.conversation = resumable(conversation)
        asleep = true
        exited = true
        clientRunning = false
        let view = SleepView(session: self)
        view.frame = terminal.bounds
        view.autoresizingMask = [.width, .height]
        terminal.addSubview(view)
    }

    /// Reabrir troca esta sessão por outra: espera o clique ou a tecla terminar, para não chegar ao terminal novo.
    func requestWake(fresh: Bool) {
        DispatchQueue.main.async { [self] in onWake?(self, fresh) }
    }

    /// O que salvar para reabrir esta sessão no mesmo lugar, com a mesma conversa.
    func location(selected: Bool) -> SessionLocation {
        SessionLocation(directory: directory, tool: tool, conversation: conversation, handle: handle, frame: canvasFrame,
                        selected: selected, picker: picker, pinned: pinned ? true : nil, asleep: asleep ? true : nil,
                        title: cleanTitle ?? savedTitle)
    }

    /// Estado que vem da lista salva, antes de iniciar.
    func restore(_ location: SessionLocation) {
        pinned = location.pinned == true
        savedTitle = location.title
    }

    func observe(_ client: SessionProcess) {
        guard !exited else { return }
        if !clientRunning {
            clientRunning = true
            onClientChange?(self)
        }
        let changed = tool != client.tool
        let replaced = changed || (clientPID != nil && clientPID != client.pid)
        clientPID = client.pid
        if replaced {
            savedTitle = nil
            openedFromShell = true
            tool = client.tool
            conversation = nil
            picker = true
            setActivity(.idle)
        }
        guard replaced || (client.conversation != nil && conversation != client.conversation) else { return }
        if let id = client.conversation {
            conversation = id
            picker = false
        }
        onIdentity?(self, replaced)
    }

    /// O Claude ou o Codex saiu da frente do terminal (fechou, ou o usuário abriu outro programa).
    func clientLeft() {
        guard !exited, clientRunning else { return }
        clientRunning = false
        setActivity(.idle)
        onClientChange?(self)
    }

    /// Nome da tarefa para mostrar; numa sessão fechada e guardada, o último que ela teve.
    var taskTitle: String? { asleep ? savedTitle : exited ? nil : cleanTitle }

    /// Título do terminal sem o símbolo de status nem o título padrão do cliente.
    private var cleanTitle: String? {
        let cleaned = title.drop { !$0.isLetter && !$0.isNumber }.trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty || (tool == .codex && cleaned == directory.lastPathComponent) || cleaned == "Claude Code" || cleaned == "Codex" || cleaned == "OpenAI Codex" || cleaned == handle { return nil }
        return cleaned
    }

    func stop() {
        monitor?.cancel()
        bridge.close()
        SessionStatusWatcher.shared.unregister(self)
        guard !exited else { return }
        exited = true
        terminal.terminate()
    }

    // MARK: - Estado

    /// Livre para receber texto digitado: parada, com a caixa de entrada vazia e sem diálogo na tela.
    func promptFree(now: TimeInterval) -> Bool {
        !exited && now >= nextDelivery && activity != .working && activity != .attention && terminal.isIdlePrompt(for: tool)
    }

    /// Prompt livre e vazio: tudo o que está na fila entra digitado, num turno só.
    /// Avisos de contexto sozinhos nunca gastam um turno: esperam o próximo passo ou uma mensagem de verdade.
    /// Quem chama já tomou de volta a caixa de entrada dos hooks (`SessionInbox.reclaim`).
    /// Sem os hooks do Dot (Codex, cliente aberto à mão), o aviso de contexto só chega digitado: vai sozinho quando o
    /// prompt está livre. Com os hooks, nunca gasta um turno: espera uma mensagem ou o próximo passo.
    func takeTypedBatch(now: TimeInterval) -> [Notice]? {
        let ready = pendingNotices.filter { $0.stagedAt == nil }
        guard !ready.isEmpty, ready.contains(where: { $0.kind != .context }) || !receivesContext, promptFree(now: now) else { return nil }
        nextDelivery = now + 1
        pendingNotices.removeAll { $0.stagedAt == nil }
        return ready
    }

    /// `persist`: a mudança veio do Dot (não de um hook) e vai para o arquivo, para o próximo hook partir dela.
    func setActivity(_ new: SessionActivity, persist: Bool = false, reason: String = "") {
        guard new != activity else { return }
        if SessionStatus.debugLog != nil {  // depuração: quando o Dot soube da mudança
            let mtime = (try? SessionStatus.file(for: statusID).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let delay = mtime.map { String(format: "%.0f ms depois do arquivo", Date().timeIntervalSince($0) * 1000) } ?? "sem arquivo"
            SessionStatus.log("\(handle): \(activity.rawValue) -> \(new.rawValue) (\(delay))\(persist ? " pelo Dot: \(reason)" : "")")
        }
        activity = new
        activityChanges += 1
        request = new == .attention && tool == .claude ? SessionStatus.request(for: statusID) : nil
        if persist && tool == .claude { SessionStatusWatcher.shared.write(new, for: statusID) }
        onActivity?(self)
    }

    // MARK: - Pedidos de permissão

    private var activityChanges = 0
    /// Quando o aceite automático aceitou um pedido desta sessão pela última vez.
    var autoAcceptedAt = Date.distantPast

    /// O aviso do terminal chega antes do hook. Com o aceite automático ligado, espera o hook decidir: o pedido aceito
    /// sozinho não pisca "precisa de você". Sem resposta do hook (cliente aberto à mão), vira "precisa de você".
    private func terminalAttention() {
        guard tool == .claude, SessionStatus.autoAcceptOn else { setActivity(.attention); return }
        let asked = Date().addingTimeInterval(-0.05)
        let changes = activityChanges
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            // Qualquer mudança no meio (hook, Esc, Enter) já disse o que houve.
            guard let self, !self.exited, self.activity != .attention, self.activityChanges == changes else { return }
            let mtime = (try? SessionStatus.file(for: self.statusID).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if self.autoAcceptedAt >= asked || (mtime ?? .distantPast) >= asked { return }
            self.setActivity(.attention)
        }
    }

    /// Pedido de permissão na tela (gravado pelo hook), enquanto a sessão precisa do usuário.
    private(set) var request: PermissionRequest?

    /// O hook gravou (ou trocou) o pedido depois que o estado já era "precisa de você" (o aviso do terminal chega antes).
    func refreshRequest() {
        guard activity == .attention, tool == .claude else { return }
        let new = SessionStatus.request(for: statusID)
        guard new != request else { return }
        request = new
        onActivity?(self)
    }

    /// Um "sim" resolve: pedido de ferramenta, não pergunta nem plano.
    var canAccept: Bool { !exited && request.map { !$0.isQuestion } == true }

    /// Responde "Sim" no diálogo de permissão do Claude Code, como se o usuário apertasse 1. Só se o diálogo na tela
    /// é o do pedido mostrado; senão devolve falso (quem chama leva o usuário até a sessão).
    func acceptPermission() -> Bool {
        guard canAccept, let request, Self.dialogShows(request, screen: terminal.screenText(maxLines: 40) ?? "") else { return false }
        terminal.send(txt: "1")
        setActivity(.working, persist: true, reason: "Aceitar")
        return true
    }

    /// O diálogo de permissão do Claude Code ("Do you want…", "❯ 1. Yes") está na tela, com o comando ou arquivo pedido.
    nonisolated static func dialogShows(_ request: PermissionRequest, screen: String) -> Bool {
        let flat = screen.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.contains("1. Yes"), flat.contains("Do you want") else { return false }
        // Sem comando nem arquivo (ferramenta MCP): o nome da ação tem de estar no diálogo.
        let summary = request.summary.isEmpty ? (request.tool.components(separatedBy: "__").last ?? request.tool) : request.summary
        let wanted = summary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return !wanted.isEmpty && flat.contains(String(wanted.prefix(24)))
    }

    /// O usuário viu a sessão (focou o cartão ou a janela voltou para ela): "pronta" vira "parada".
    func acknowledge() {
        if activity == .ready { setActivity(.idle, persist: true, reason: "foco") }
    }

    /// Esc e respostas a diálogos também podem mudar o estado da sessão.
    private func userKey(_ event: NSEvent) {
        terminal.noteInput()
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let esc = event.keyCode == 53 && mods.isEmpty
        let enter = (event.keyCode == 36 || event.keyCode == 76) && mods.isEmpty
        if asleep {
            if enter { requestWake(fresh: false) }
            return
        }
        switch activity {
        case .ready: setActivity(.idle, persist: true, reason: "tecla")
        case .working where esc: setActivity(.idle, persist: true, reason: "Esc")
        case .attention where esc: setActivity(.idle, persist: true, reason: "Esc")
        // Respondeu ao diálogo: aprovado, o PostToolUse confirma; negado, o aviso de prompt parado devolve "pronta".
        case .attention where enter: setActivity(.working, persist: true, reason: "Enter")
        default: break
        }
    }

    // MARK: - LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard title != self.title else { return }
        let previous = taskTitle
        self.title = title
        // A animação do cliente muda o prefixo a cada quadro.
        if taskTitle != previous { onChange?(self) }
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        exited = true
        monitor?.cancel()
        bridge.close()
        SessionStatusWatcher.shared.unregister(self)
        setActivity(.idle)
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

    /// Fixo: continua na lateral com as sessões fechadas (a última fica guardada em vez de sumir).
    var pinned = false

    init(directory: URL) { self.directory = directory }

    /// Sessões sem projeto rodam na pasta pessoal, num dot só delas.
    nonisolated static let home = FileManager.default.homeDirectoryForCurrentUser
    nonisolated static func isGlobal(_ directory: URL) -> Bool { directory.standardizedFileURL.path == home.standardizedFileURL.path }
    nonisolated static func name(for directory: URL) -> String { isGlobal(directory) ? "Global" : directory.lastPathComponent }
    var isGlobal: Bool { Self.isGlobal(directory) }

    /// Dono de um arquivo ou servidor. A pasta pessoal contém todos os projetos: o dot global só responde por ela mesma.
    nonisolated static func contains(_ path: String, in directory: URL) -> Bool {
        let root = directory.standardizedFileURL.path
        return path == root || (!isGlobal(directory) && path.hasPrefix(root + "/"))
    }

    /// Fechar esta sessão a guarda em vez de tirar do dot.
    func keeps(_ session: Session) -> Bool { session.pinned || (pinned && sessions.count == 1) }
    /// Guardada e já fechada: não há mais o que fechar (para tirar, desafixar antes).
    func canClose(_ session: Session) -> Bool { !session.asleep || !keeps(session) }
    /// Todas as sessões fechadas e guardadas.
    var asleep: Bool { !sessions.isEmpty && sessions.allSatisfy(\.asleep) }

    /// Contador para nomes de sessão (`dot-1`, `dot-2`…); não reaproveita números.
    var nextHandleNumber = 1

    /// Árvore de arquivos, criada só quando o explorador é aberto neste dot.
    private(set) lazy var tree = FileTree(directory: directory)

    var name: String { Self.name(for: directory) }
    var needsAttention: Bool { sessions.contains { $0.needsAttention } }
    var currentIndex: Int? { sessions.firstIndex { $0 === current } }
}
