import Foundation

/// O que a sessão está fazendo, para a borda do cartão no canvas.
enum SessionActivity: String {
    /// Parada sem nada pendente (ou ainda sem nenhum pedido).
    case idle
    /// O claude está trabalhando num pedido.
    case working
    /// Terminou e espera o usuário (ainda não visto).
    case ready
    /// Pediu permissão, fez uma pergunta ou falhou: precisa do usuário agora.
    case attention
}

/// Estado das sessões vindo dos hooks do Claude Code, sem ler o texto do terminal.
///
/// Cada sessão nasce com `DOT_STATUS_FILE` no ambiente. Os hooks (em `~/.dot/claude/settings.json`, o mesmo
/// arquivo de `ClaudeStatusLine`) chamam `~/.dot/claude/estado.sh <estado>`, que grava o estado nesse arquivo
/// (tmp + mv). O Dot vigia a pasta e pinta a borda. Mensagens entre sessões (SendMessage) caem num arquivo à parte,
/// para acender a ligação. O mesmo script entrega a caixa de entrada da sessão (`SessionInbox`) como contexto.
///
/// A pasta é por processo (`Caches/Dot/estado/<pid>`): outra instância do Dot não mexe na desta.
enum SessionStatus {
    static let script = ClaudeStatusLine.folder.appendingPathComponent("estado.sh")
    static let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Dot/estado", isDirectory: true)
    static let directory = root.appendingPathComponent("\(getpid())", isDirectory: true)

    static func file(for id: String) -> URL { directory.appendingPathComponent(id) }

    // MARK: Pedidos de permissão

    /// Pedido de permissão que a sessão está esperando (gravado pelo hook `permission`), se houver.
    static func request(for id: String) -> PermissionRequest? {
        (try? Data(contentsOf: file(for: id).appendingPathExtension("req"))).flatMap(PermissionRequest.init(json:))
    }

    static func clearRequest(for id: String) {
        try? FileManager.default.removeItem(at: file(for: id).appendingPathExtension("req"))
    }

    /// Bandeira do aceite automático, na pasta desta instância: o hook só aceita sozinho com ela.
    /// Com ponto no nome, a varredura da pasta não a confunde com uma sessão.
    static let autoAcceptFlag = directory.appendingPathComponent("aceitar.auto")

    /// Ligado nesta instância (espelho da bandeira, sem ler o disco).
    @MainActor static private(set) var autoAcceptOn = false

    @MainActor static func setAutoAccept(_ on: Bool) {
        autoAcceptOn = on
        if on { FileManager.default.createFile(atPath: autoAcceptFlag.path, contents: Data()) }
        else { try? FileManager.default.removeItem(at: autoAcceptFlag) }
    }

    /// Depuração: `--status-log <arquivo>` registra cada mudança de estado com o atraso desde o hook.
    static let debugLog: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--status-log"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }()

    static func log(_ line: String) {
        guard let url = debugLog else { return }
        let text = "\(Date().formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: url, atomically: false, encoding: .utf8) }
    }

    /// Script dos hooks (`estado.sh`).
    static var scriptBody: String {
        """
        #!/bin/sh
        # Gerado pelo Dot a cada abertura (não edite). Chamado pelos hooks das sessões do Dot: grava o estado
        # da sessão para a borda do cartão no canvas. Só "inbox" escreve na saída: o Claude Code lê como contexto.
        f="$DOT_STATUS_FILE"
        if [ -z "$f" ] || [ ! -d "$(dirname "$f")" ]; then cat >/dev/null; exit 0; fi
        umask 077
        case "$1" in
          inbox)
            # Mensagens de outras sessões no contexto do próximo passo. Só um lado toma o arquivo (mv): o hook ou o Dot.
            in=$(cat)
            # Passo de um subagente (traz agent_id): a mensagem é da sessão, não dele. Fica para o próximo passo dela.
            case "$in" in *'"agent_id":'*) exit 0 ;; esac
            c="$f.inbox.claim.$$"
            mv "$f.inbox" "$c" 2>/dev/null || exit 0
            body=$(sed '1d' "$c")
            mv -f "$c" "$f.taken-$$"
            [ -n "$body" ] && printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}\\n' "$2" "$body" ;;
          guard)
            # SendMessage para outra sessão do Dot: só pelo dot_send, que confere a conexão que o usuário fez.
            to=$(plutil -extract tool_input.to raw -o - - 2>/dev/null) || exit 0
            to="${to%% \\[*}"
            grep -qxF -- "$to" "$(dirname "$f")/sessoes.lista" 2>/dev/null || exit 0
            printf '%s\\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Sessões do Dot só se falam pelo Dot, que confere a conexão feita pelo usuário. Use a ferramenta dot_peers para ver as conectadas e dot_send para mandar."}}' ;;
          message)
            # Só o destinatário: o texto da mensagem não sai do Claude Code.
            to=$(sed 's/.*"tool_input"://' | grep -o '"to": *"[^"]*"' | head -n 1 | sed 's/.*"\\([^"]*\\)"$/\\1/')
            [ -n "$to" ] && printf '%s' "$to" > "$f.msg.$$" && mv -f "$f.msg.$$" "$f.msg-$$" ;;
          permission)
            # Pedido de permissão. Com o aceite automático ligado (só nesta instância do Dot), o Dot decide antes do
            # diálogo: aceita o que não é perigoso e não diz nada no resto (o diálogo aparece). Nunca recusa.
            in=$(cat)
            d=$(dirname "$f")
            if [ -e "$d/aceitar.auto" ] && [ -x "$DOT_BIN" ] && [ -n "$DOT_PROJECT" ]; then
              out=$(printf '%s' "$in" | "$DOT_BIN" --dot-permission "$DOT_PROJECT" 2>/dev/null)
              if [ -n "$out" ]; then
                printf '%s\n' "$out"
                printf '%s' "$in" > "$f.auto.$$" && mv -f "$f.auto.$$" "$f.auto-$$"
                exit 0
              fi
            fi
            # O pedido fica ao lado do estado: o Dot mostra o que é e oferece "Aceitar".
            printf '%s' "$in" > "$f.req.$$" && mv -f "$f.req.$$" "$f.req"
            printf attention > "$f.$$" && mv -f "$f.$$" "$f" ;;
          end)
            cat >/dev/null; rm -f "$f" "$f.req" ;;
          waiting)
            # Aviso de que o prompt está parado há um tempo: só vale se ninguém disse que terminou.
            cat >/dev/null
            [ "$(cat "$f" 2>/dev/null)" = working ] && printf ready > "$f.$$" && mv -f "$f.$$" "$f" ;;
          attention)
            # Aviso de permissão que chega depois do pedido: o pedido continua valendo.
            cat >/dev/null; printf attention > "$f.$$" && mv -f "$f.$$" "$f" ;;
          *)
            # Qualquer outro estado: o pedido de permissão já foi respondido.
            cat >/dev/null; rm -f "$f.req"; printf '%s' "$1" > "$f.$$" && mv -f "$f.$$" "$f" ;;
        esac
        exit 0

        """
    }

    /// Na abertura do app (antes de `ClaudeStatusLine.prepare()`): pasta limpa e o script dos hooks.
    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Pastas de instâncias que já fecharam (ou desta, se o pid se repetiu): estado velho não fica preso.
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            if let pid = Int32(name), pid != getpid(), kill(pid, 0) == 0 { continue }
            try? fm.removeItem(at: root.appendingPathComponent(name))
        }
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.createDirectory(at: ClaudeStatusLine.folder, withIntermediateDirectories: true)
        try? scriptBody.write(to: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
    }

    /// Hooks a juntar ao `settings.json` das sessões. Somam-se aos do usuário (o Claude Code junta as fontes).
    static func hooks() -> [String: Any] {
        func run(_ arg: String, matcher: String? = nil) -> [[String: Any]] {
            var entry: [String: Any] = ["hooks": [["type": "command", "command": "'\(script.path)' \(arg)", "timeout": 5]]]
            if let matcher { entry["matcher"] = matcher }
            return [entry]
        }
        return [
            "SessionStart": run("idle"),
            // Sessões do Dot só se falam pelo dot_send: SendMessage para uma delas é recusado com o caminho certo.
            "PreToolUse": run("guard", matcher: "SendMessage"),
            // A caixa de entrada vai junto do pedido do usuário, sem turno a mais.
            "UserPromptSubmit": run("working") + run("inbox UserPromptSubmit"),
            // Depois de uma permissão aprovada ou de uma resposta, volta a trabalhar. Mensagens de outras sessões
            // entram no contexto do passo seguinte, sem esperar o turno acabar.
            "PostToolUse": run("working", matcher: "*") + run("message", matcher: "SendMessage") + run("inbox PostToolUse", matcher: "*"),
            "PostToolUseFailure": run("working", matcher: "*") + run("inbox PostToolUseFailure", matcher: "*"),
            // Dispara na hora em que o diálogo aparece (no modo auto, só quando o usuário precisa decidir).
            // Com o aceite automático, o Dot decide aqui; o resto vira "precisa de você" com o pedido ao lado.
            "PermissionRequest": run("permission", matcher: "*"),
            "Notification": run("attention", matcher: "permission_prompt|elicitation_dialog") + run("waiting", matcher: "idle_prompt"),
            "Stop": run("ready"),
            "StopFailure": run("attention"),
            "SessionEnd": run("end"),
        ]
    }
}

/// Vigia a pasta de estado (kqueue na pasta: cada `mv` dos hooks avisa na hora) e entrega a mudança à sessão.
@MainActor
final class SessionStatusWatcher {
    static let shared = SessionStatusWatcher()

    private final class Weak { weak var session: Session?; init(_ s: Session) { session = s } }
    private var sessions: [String: Weak] = [:]
    private var source: DispatchSourceFileSystemObject?
    private var known: [String: SessionActivity] = [:]

    func register(_ s: Session) {
        sessions[s.statusID] = Weak(s)
        start()
        writeHandles()
    }

    /// Nomes das sessões desta instância, para o hook `guard` (com ponto no nome, a varredura ignora o arquivo).
    static var handlesFile: URL { SessionStatus.directory.appendingPathComponent("sessoes.lista") }

    private func writeHandles() {
        let names = sessions.values.compactMap { $0.session?.handle }.sorted()
        let tmp = Self.handlesFile.appendingPathExtension("dot")
        if (try? (names.joined(separator: "\n") + "\n").write(to: tmp, atomically: false, encoding: .utf8)) != nil {
            _ = rename(tmp.path, Self.handlesFile.path)
        }
    }

    /// Sessão fechada ou terminada: some o arquivo, nada de estado velho.
    func unregister(_ s: Session) {
        sessions[s.statusID] = nil
        known[s.statusID] = nil
        try? FileManager.default.removeItem(at: SessionStatus.file(for: s.statusID))
        SessionStatus.clearRequest(for: s.statusID)
        SessionInbox.remove(s.statusID)
        writeHandles()
    }

    private func start() {
        guard source == nil else { return }
        let fd = open(SessionStatus.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scan() } }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    private func scan() {
        let fm = FileManager.default
        let dir = SessionStatus.directory
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        var seen = Set<String>()
        for name in names {
            let url = dir.appendingPathComponent(name)
            if let r = name.range(of: ".taken-") {
                // Um hook entregou a caixa de entrada no contexto: os ids na primeira linha.
                let id = String(name[..<r.lowerBound])
                let ids = SessionInbox.ids(in: (try? String(contentsOf: url, encoding: .utf8)) ?? "")
                try? fm.removeItem(at: url)
                if !ids.isEmpty, let s = sessions[id]?.session { s.onInboxTaken?(s, ids) }
                continue
            }
            if let r = name.range(of: ".auto-") {
                // O aceite automático respondeu um pedido sem diálogo: o pedido, para mostrar o que foi aceito.
                let id = String(name[..<r.lowerBound])
                let request = (try? Data(contentsOf: url)).flatMap(PermissionRequest.init(json:))
                try? fm.removeItem(at: url)
                if let s = sessions[id]?.session {
                    s.autoAcceptedAt = Date()
                    if let request { s.onAutoAccepted?(s, request) }
                }
                continue
            }
            if let r = name.range(of: ".msg-") {
                // Mensagem para outra sessão: um arquivo por envio, lido e apagado.
                let id = String(name[..<r.lowerBound])
                let to = (try? String(contentsOf: url, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                try? fm.removeItem(at: url)
                if !to.isEmpty, let s = sessions[id]?.session { s.onMessage?(s, to) }
                continue
            }
            if name.contains(".") { continue }  // temporário de um hook no meio do mv
            guard let s = sessions[name]?.session else {
                try? fm.removeItem(at: url)  // de uma sessão que já fechou
                continue
            }
            guard let raw = try? String(contentsOf: url, encoding: .utf8),
                  let state = SessionActivity(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            guard s.tool == .claude else { continue }
            seen.insert(name)
            if known[name] != state { known[name] = state; s.setActivity(state) }
            if state == .attention { s.refreshRequest() }
        }
        for id in known.keys where !seen.contains(id) {
            known[id] = nil
            if let s = sessions[id]?.session, s.tool == .claude { s.setActivity(.idle) }
        }
    }

    /// Mudança feita pelo Dot (o usuário viu, apertou Esc): vai para o arquivo, para o próximo hook partir dela.
    func write(_ state: SessionActivity, for id: String) {
        guard sessions[id] != nil else { return }
        let url = SessionStatus.file(for: id)
        if state != .attention { SessionStatus.clearRequest(for: id) }
        if state == .idle {
            try? FileManager.default.removeItem(at: url)
            known[id] = nil
        } else {
            // tmp + rename, como o hook: com ponto no nome, a varredura ignora o temporário.
            let tmp = url.appendingPathExtension("dot")
            if (try? state.rawValue.write(to: tmp, atomically: false, encoding: .utf8)) != nil {
                _ = rename(tmp.path, url.path)
            }
            known[id] = state
        }
    }
}
