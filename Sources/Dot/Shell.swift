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

    /// Roda o claude dentro de um shell de login interativo, para que PATH, nvm, brew etc.
    /// resolvam como no terminal. Quando o claude sai, a janela vira um shell na mesma pasta.
    static func claudeCommand(name: String) -> (executable: String, args: [String], execName: String) {
        let shell = userShell
        let loginName = "-" + (shell as NSString).lastPathComponent  // "-zsh" = shell de login
        let safe = name.replacingOccurrences(of: "'", with: "")
        // Linha de status do Dot: guarda os limites do plano para a lateral (veja ClaudeStatusLine).
        let settings = FileManager.default.fileExists(atPath: ClaudeStatusLine.settings.path)
            ? " --settings '\(ClaudeStatusLine.settings.path)'" : ""
        let script = """
        claude --name '\(safe)'\(settings) --add-dir '\(Brain.root.path)' --append-system-prompt "$(cat '\(Brain.sessionPrompt.path)' 2>/dev/null)"
        printf '\\n\\033[2m[claude encerrou. Shell aberto nesta pasta; digite claude para voltar]\\033[0m\\n'
        exec \(shell) -l
        """
        return (shell, ["-i", "-c", script], loginName)
    }

    static func environment() -> [String] {
        var env = ProcessInfo.processInfo.environment
        // Não vazar variáveis de uma sessão Claude Code que tenha lançado o app.
        for key in env.keys where key.hasPrefix("CLAUDE") || key.hasPrefix("CLAUDECODE") {
            env.removeValue(forKey: key)
        }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Dot"
        if env["LANG"] == nil { env["LANG"] = "pt_BR.UTF-8" }
        env["LC_CTYPE"] = env["LC_CTYPE"] ?? "UTF-8"
        return env.map { "\($0.key)=\($0.value)" }
    }
}
