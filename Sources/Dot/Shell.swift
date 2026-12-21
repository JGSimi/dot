import Foundation

enum Shell {
    /// Shell de login do usuário (o app GUI não herda o PATH do terminal).
    static var userShell: String {
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell {
            let s = String(cString: sh)
            if !s.isEmpty { return s }
        }
        return "/bin/zsh"
    }

    static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// As opções de MCP são locais ao processo. Não muda as configurações dos clientes.
    static func sessionCommand(tool: SessionTool, name: String, port: String, conversation: UUID? = nil, picker: Bool = false) -> (executable: String, args: [String], execName: String) {
        let shell = userShell
        let loginName = "-" + (shell as NSString).lastPathComponent
        let binary = Bundle.main.executableURL!.path
        let arguments = ["--dot-mcp", port, "--brain-root", Brain.root.path]
        let brain = quote(Brain.root.path)
        let command: String
        switch tool {
        case .claude:
            let config = ["mcpServers": ["dot": ["command": binary, "args": arguments] as [String: Any]]]
            let json = String(decoding: try! JSONSerialization.data(withJSONObject: config), as: UTF8.self)
            let settings = FileManager.default.fileExists(atPath: ClaudeStatusLine.settings.path)
                ? " --settings " + quote(ClaudeStatusLine.settings.path) : ""
            command = """
            claude --name \(quote(name))\(settings) --add-dir \(brain) --append-system-prompt "$(cat \(quote(Brain.sessionPrompt.path)) 2>/dev/null)" --mcp-config \(quote(json))
            """
        case .codex:
            // TOML aceita strings e listas JSON sem barras escapadas.
            func toml<T: Encodable>(_ value: T) -> String {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .withoutEscapingSlashes
                return String(decoding: try! encoder.encode(value), as: UTF8.self)
            }
            // A ponte restringe mensagens às conexões. A Brain é compartilhada mesmo sem conexão.
            let config = "mcp_servers.dot={command=\(toml(binary)),args=\(toml(arguments)),default_tools_approval_mode=\"approve\"}"
            command = "codex --no-daemon --add-dir \(brain) -c \(quote(config))"
        }
        let resume = tool == .claude ? " --resume" : " resume"
        let suffix = conversation.map { resume + " " + $0.uuidString.lowercased() } ?? (picker ? resume : "")
        let script = """
        \(command)\(suffix)
        printf '\\n\\033[2m[\(tool.name) encerrou. Shell aberto nesta pasta.]\\033[0m\\n'
        exec \(quote(shell)) -l
        """
        return (shell, ["-i", "-c", script], loginName)
    }

    static func environment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        // Não vazar variáveis de uma sessão Claude Code que tenha lançado o app.
        for key in env.keys where key.hasPrefix("CLAUDE") || key.hasPrefix("CLAUDECODE") {
            env.removeValue(forKey: key)
        }
        // Dot aberto de dentro de uma sessão do Dot: a variável herdada ganharia da nova (a primeira vence),
        // e os hooks escreveriam o estado na pasta da outra instância.
        for key in env.keys where key.hasPrefix("DOT_") { env.removeValue(forKey: key) }
        env.removeValue(forKey: "CODEX_THREAD_ID")
        env.removeValue(forKey: "SWIFTTERM_FORCE_CVDISPLAYLINK")
        env.removeValue(forKey: "CODEX_INTERNAL_ORIGINATOR_OVERRIDE")
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Dot"
        if env["LANG"] == nil { env["LANG"] = "pt_BR.UTF-8" }
        env["LC_CTYPE"] = env["LC_CTYPE"] ?? "UTF-8"
        return env.map { "\($0.key)=\($0.value)" }
    }
}
