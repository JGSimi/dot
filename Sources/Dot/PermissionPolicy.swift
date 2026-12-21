import Foundation

/// Pedido de permissão de uma sessão Claude: o JSON que o hook `PermissionRequest` recebe.
struct PermissionRequest: Equatable {
    let tool: String
    let command: String?
    let path: String?
    let url: String?
    let mode: String?
    let cwd: String?
    let description: String?

    init(tool: String, command: String? = nil, path: String? = nil, url: String? = nil, mode: String? = nil,
         cwd: String? = nil, description: String? = nil) {
        self.tool = tool; self.command = command; self.path = path; self.url = url; self.mode = mode
        self.cwd = cwd; self.description = description
    }

    init?(json: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let tool = obj["tool_name"] as? String else { return nil }
        let input = obj["tool_input"] as? [String: Any] ?? [:]
        self.init(tool: tool,
                  command: input["command"] as? String,
                  path: (input["file_path"] ?? input["notebook_path"] ?? input["path"]) as? String,
                  url: input["url"] as? String,
                  mode: obj["permission_mode"] as? String,
                  cwd: obj["cwd"] as? String,
                  description: input["description"] as? String)
    }

    /// Pergunta ao usuário ou plano para aprovar: precisa de resposta, não de um "sim".
    var isQuestion: Bool { tool == "AskUserQuestion" || tool == "ExitPlanMode" }

    /// O que está sendo pedido, numa linha: o comando, o arquivo ou o endereço.
    var summary: String {
        let raw: String
        if let command { raw = command }
        else if let path { raw = (path as NSString).lastPathComponent }
        else if let url { raw = url }
        else { raw = "" }
        return raw.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// Linhas do comando além da primeira (o resumo mostra só a primeira).
    var extraLines: Int { max(0, (command ?? "").split(whereSeparator: \.isNewline).count - 1) }

    /// Nome curto da ferramenta para a tela.
    var toolName: String {
        switch tool {
        case "Bash": return "Comando"
        case "Write": return "Criar arquivo"
        case "Edit", "MultiEdit", "NotebookEdit": return "Editar"
        case "WebFetch": return "Abrir página"
        case "WebSearch": return "Pesquisar"
        default:
            if tool.hasPrefix("mcp__") {
                return tool.split(separator: "_", omittingEmptySubsequences: true).dropFirst(2).joined(separator: " ")
            }
            return tool
        }
    }
}

/// Modo de aceite automático: aceita o que não apaga, não sai do Mac e não mexe fora do projeto.
/// Na dúvida, pergunta: o diálogo de sempre aparece. Nunca recusa sozinho.
enum PermissionPolicy {
    enum Verdict: Equatable {
        case allow
        case ask(String)
    }

    static func decide(_ r: PermissionRequest, project: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Verdict {
        if r.isQuestion { return .ask("precisa da sua resposta") }
        // No modo auto do Claude Code o pedido só chega quando o classificador dele quis o usuário. O João preferiu
        // que o Dot decida também esses (21/12/2026): passam pelas mesmas regras. No modo plano, o usuário decide.
        if r.mode == "plan" { return .ask("o Claude Code está planejando") }
        switch r.tool {
        case "Read", "NotebookRead":
            guard let path = r.path else { return .allow }
            return secret(resolve(path, cwd: r.cwd, project: project)).map { .ask($0) } ?? .allow
        case "Glob", "Grep", "LS", "WebSearch", "WebFetch", "TodoWrite", "Task", "Agent", "Skill",
             "ToolSearch", "BashOutput", "TaskOutput", "KillShell", "TaskStop":
            return .allow
        case "Bash", "Monitor":
            return bash(r.command ?? "", project: project, home: home)
        case "Write", "Edit", "MultiEdit", "NotebookEdit":
            guard let path = r.path else { return .ask("arquivo desconhecido") }
            return file(path, cwd: r.cwd, project: project, home: home)
        default:
            if r.tool.hasPrefix("mcp__dot__") { return .allow }
            if r.tool.hasPrefix("mcp__") {
                if let path = r.path, let why = secret(resolve(path, cwd: r.cwd, project: project)) { return .ask(why) }
                return mcp(r.tool)
            }
            // Ferramenta que o Dot não conhece (mensagens, agendamentos, envio de arquivos): pergunta.
            return .ask("ferramenta que o Dot não conhece")
        }
    }

    // MARK: Arquivos

    private static let secretNames = [".env", ".netrc", ".npmrc", ".pypirc", ".zshrc", ".zprofile", ".zshenv", ".bashrc",
                                      ".bash_profile", ".profile", ".gitconfig", "id_rsa", "id_ed25519", "id_ecdsa",
                                      "authorized_keys", "known_hosts", "credentials"]
    private static let secretFolders: Set<String> = [".ssh", ".gnupg", ".aws", ".kube", ".docker", "Keychains", ".git"]

    static func resolve(_ path: String, cwd: String?, project: URL) -> URL {
        let base = cwd.map { URL(fileURLWithPath: $0) } ?? project
        let expanded = (path as NSString).expandingTildeInPath
        return (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded)).standardizedFileURL
    }

    /// Arquivo de chaves, senhas ou configuração do shell: ler ou mexer pergunta.
    static func secret(_ url: URL) -> String? {
        let name = url.lastPathComponent
        if url.pathComponents.contains(where: secretFolders.contains) { return "arquivo protegido" }
        if secretNames.contains(where: { name == $0 || name.hasPrefix($0 + ".") || name.hasPrefix($0 + "_") })
            || name.hasSuffix(".pem") || name.hasSuffix(".key") || name.hasSuffix(".p12") {
            return "arquivo com segredos ou configuração"
        }
        return nil
    }

    /// Arquivos que dão mais poder ao próprio Claude ou rodam sozinhos (permissões, MCP, hooks, CI).
    static func escalation(_ url: URL) -> String? {
        let p = url.path
        let name = url.lastPathComponent
        if p.contains("/.claude/") && name.hasPrefix("settings") { return "muda as permissões do Claude" }
        if name == ".mcp.json" || name == ".envrc" { return "muda as ferramentas da sessão" }
        if p.contains("/.github/workflows/") || p.contains("/.husky/") || p.contains("/.git/hooks/") { return "muda a automação do repositório" }
        return nil
    }

    private static let temporary = ["/tmp", "/private/tmp", "/private/var/folders", "/var/folders", "/dev/null"]

    static func file(_ path: String, cwd: String?, project: URL, home: URL) -> Verdict {
        let url = resolve(path, cwd: cwd, project: project)
        if let why = secret(url) ?? escalation(url) { return .ask(why) }
        let root = project.standardizedFileURL.path
        let brain = home.appendingPathComponent(".dot/brain").standardizedFileURL.path
        let p = url.path
        if p.hasPrefix(brain + "/") { return .allow }
        if temporary.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) { return .allow }
        if root == home.standardizedFileURL.path {
            // Sem projeto: a pasta pessoal, menos a configuração do Mac e as pastas ocultas.
            let rest = p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : nil
            guard let rest, !rest.hasPrefix("."), !rest.hasPrefix("Library/") else { return .ask("fora das suas pastas") }
            return .allow
        }
        return p == root || p.hasPrefix(root + "/") ? .allow : .ask("fora da pasta do projeto")
    }

    // MARK: Comandos

    /// Cada regra olha o comando inteiro (com `&&`, `|`, `sh -c`): basta uma parte perigosa para perguntar.
    private static let rules: [(String, String)] = [
        // Apagar
        (#"(?<![\w.-])(rm|rmdir|unlink|shred|srm|trash)\s"#, "apaga arquivos"),
        (#"\s-delete\b|-exec\s+rm\b|xargs\s+(\S+\s+)*rm\b"#, "apaga arquivos"),
        (#"(?<![\w.-])(truncate|dd|mkfs[\w.]*|newfs\w*)\s"#, "apaga dados"),
        (#"diskutil\s+(erase|zero|partition|reformat|secureerase|apfs\s+delete)"#, "apaga um disco"),
        // Git irreversível ou que sai do Mac
        (#"git\s+(\S+\s+)*push\b"#, "envia para fora"),
        (#"git\s+(\S+\s+)*reset\s+(\S+\s+)*--hard"#, "descarta mudanças"),
        (#"git\s+(\S+\s+)*clean\b"#, "apaga arquivos"),
        (#"git\s+(\S+\s+)*(checkout|restore)\s+(\S+\s+)*(--\s|\.\s*$|\.\s*[;&|])"#, "descarta mudanças"),
        (#"git\s+(\S+\s+)*restore\s+(?!.*--staged)"#, "descarta mudanças"),
        (#"git\s+(\S+\s+)*branch\s+(\S+\s+)*-[a-z]*d"#, "apaga um branch"),
        (#"git\s+(\S+\s+)*stash\s+(drop|clear)"#, "apaga um stash"),
        (#"git\s+(\S+\s+)*(rebase|filter-branch|filter-repo|update-ref\s+-d|reflog\s+expire|gc\s+--prune)\b"#, "reescreve o histórico"),
        (#"git\s+(\S+\s+)*(tag\s+-d|worktree\s+remove|rm)\b"#, "apaga do git"),
        // Publicar, implantar, mexer em serviço
        // GitHub: só leitura entra sozinha.
        (#"(?<![\w.-])gh\s+api\b.*(\s-x|--method|\s-f(\s|$)|--field|--raw-field|--input)"#, "mexe no GitHub"),
        (#"(?<![\w.-])gh\s+(?!(api|search|browse|status|help|version|auth\s+status)\b|[\w-]+\s+(view|list|ls|status|diff|checks|watch)\b)"#, "mexe no GitHub"),
        (#"(?<![\w.-])(npm|yarn|pnpm|bun|cargo|gem|twine|poetry|dotnet\s+nuget)\s+(\S+\s+)*(publish|push|upload)\b"#, "publica um pacote"),
        // Serviços na nuvem: só leitura e desenvolvimento local entram sozinhos.
        (#"(?<![\w.-])(vercel|netlify|fly|flyctl|firebase|heroku|railway|wrangler|surge|amplify|eb|supabase|neonctl)(\s*($|[;&|])|\s+(?!(dev|build|logs?|ls|list|inspect|whoami|status|help|--version|-v|--help)\b))"#, "mexe num serviço na nuvem"),
        (#"(?<![\w.-])(npm|yarn|pnpm|bun|make|just|task|rake|mix|deno\s+task)\s+(run\s+)?[\w:.-]*(deploy|release|publish|ship)"#, "implanta ou publica"),
        (#"(?<![\w.-])(kubectl|helm)\s+(\S+\s+)*(delete|apply|scale|rollout|uninstall|upgrade|install|drain|replace|patch)\b"#, "mexe num cluster"),
        (#"(?<![\w.-])(terraform|tofu|pulumi|cdk|sam|serverless|sls)\s+(\S+\s+)*(apply|destroy|up|deploy|remove)\b"#, "mexe na infraestrutura"),
        (#"(?<![\w.-])aws\s+[\w-]+\s+(?!(describe|list|get|ls|show|help|wait)[\w-]*)"#, "mexe na AWS"),
        (#"(?<![\w.-])(gcloud|az)\s+[^;&|]*?\b(delete|remove|deploy|create|update|set|add|start|stop|reset|restart|import|run)\b"#, "mexe na nuvem"),
        (#"(?<![\w.-])docker\s+(\S+\s+)*(rm|rmi|prune|push|kill|stop)\b"#, "mexe no Docker"),
        (#"release\.sh|notarytool|altool|(?<![\w.-])fastlane\b"#, "publica o app"),
        // Banco de dados
        (#"\b(drop\s+(table|database|schema|index|view|user|role)|truncate\s+table|delete\s+from|alter\s+table\s+\S+\s+drop)\b"#, "apaga dados do banco"),
        (#"(?<![\w.-])(dropdb|dropuser)\b|flushall|flushdb|migrate\s+(reset|fresh|rollback|deploy)|db\s+(reset|drop|push)|prisma\s+migrate\s+reset|drizzle-kit\s+(push|drop)|--force-reset"#, "apaga dados do banco"),
        (#"\b(update\s+\w+\s+set|insert\s+into|alter\s+table|create\s+table)\b"#, "altera o banco"),
        // Sistema
        (#"(?<![\w.-])(sudo|su|doas)\s"#, "pede administrador"),
        (#"(?<![\w.-])(kill|killall|pkill)(?![\w.-])"#, "encerra processos"),
        (#"(?<![\w.-])(shutdown|reboot|halt|launchctl|csrutil|spctl|tccutil|systemsetup|networksetup|scutil|pmset|nvram|crontab)\b"#, "mexe no sistema"),
        (#"(?<![\w.-])defaults\s+(write|delete)\b"#, "mexe nas preferências do Mac"),
        (#"(?<![\w.-])security\s"#, "mexe nas chaves do Keychain"),
        (#"(?<![\w.-])(chmod|chown|chgrp)\s+(\S+\s+)*-[a-z]*r"#, "muda permissões em massa"),
        (#"(?<![\w.-])(brew|npm|pip3?|pipx|gem|cargo|apt|apt-get|port)\s+(\S+\s+)*(uninstall|remove|autoremove|cleanup)\b"#, "desinstala programas"),
        (#"(?<![\w.-])osascript\b"#, "controla outros apps"),
        (#">\s*/(etc|usr|bin|sbin|system|library|private|dev/(?!null))"#, "grava fora do projeto"),
        // Código de fora e dados para fora
        (#"(curl|wget)\s.*\|\s*(sudo\s+)?(sh|bash|zsh|python3?|ruby|perl|node)\b"#, "roda código baixado"),
        (#"\|\s*(sudo\s+)?(sh|bash|zsh|fish|python3?|node|ruby|perl)(\s*$|\s*[;&|)]|\s+-)"#, "roda código vindo de outro comando"),
        (#"(?<![\w.-])git\s+(\S+\s+)*config\s+(\S+\s+)*--(global|system)"#, "muda a configuração do git"),
        (#"(?<![\w.-])eval\s"#, "roda código montado na hora"),
        (#"(?<![\w.-])(python3?|node|ruby|perl|php|deno|bun|osascript|lua)\s+(\S+\s+)*?(-c|-e|--eval|-p|--print|-)(\s|$)"#, "roda código escrito na hora"),
        (#"(?<![\w.-])(python3?|node|ruby|perl|php|swift)\s*<<"#, "roda código escrito na hora"),
        (#"(?<![\w.-])curl\s.*(\s-x\s*(post|put|patch|delete)|\s--request\s*(post|put|patch|delete)|\s(-d|--data[\w-]*|-f|--form|-t|--upload-file|--json)\s)"#, "envia dados para fora"),
        (#"(?<![\w.-])(scp|sftp|ssh|rsync|nc|ncat|telnet|ftp)\s"#, "conecta a outra máquina"),
        // Segredos
        (#"\.ssh/|id_rsa|id_ed25519|\.aws/credentials|keychains/|\.env\b|\.netrc|printenv|(?<![\w.-])env\s*($|[|;&>])"#, "lê segredos"),
    ]

    private static let compiled: [(NSRegularExpression, String)] = rules.map {
        (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive]), $0.1)
    }

    static func bash(_ command: String, project: URL, home: URL) -> Verdict {
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .ask("comando vazio") }
        let range = NSRange(text.startIndex..., in: text)
        for (regex, reason) in compiled where regex.firstMatch(in: text, range: range) != nil {
            return .ask(reason)
        }
        if let why = bashPaths(text, project: project, home: home) { return .ask(why) }
        return .allow
    }

    /// Comandos que só leem: podem olhar fora do projeto (menos segredos).
    private static let readers: Set<String> = ["cat", "ls", "head", "tail", "grep", "rg", "egrep", "fgrep", "find", "wc",
                                               "file", "stat", "diff", "less", "more", "du", "df", "tree", "which", "type",
                                               "realpath", "dirname", "basename", "readlink", "echo", "printf", "test", "[",
                                               "md5", "shasum", "plutil", "jq", "sort", "uniq", "cut", "awk", "xxd",
                                               "strings", "otool", "lipo", "mdls", "sw_vers", "uname", "pwd", "true", "false",
                                               "sleep", "date", "pgrep", "ps", "lsof", "cd"]

    /// Todo caminho do comando passa pela regra dos arquivos: segredos sempre perguntam; fora do projeto, só lendo.
    /// Depois de `cd` para fora do projeto, os caminhos relativos também contam como fora.
    static func bashPaths(_ text: String, project: URL, home: URL) -> String? {
        var spaced = text
        for redirect in ["2>&1", "1>&2", ">&2", ">&1"] { spaced = spaced.replacingOccurrences(of: redirect, with: " ") }
        spaced = spaced.replacingOccurrences(of: "&>", with: " > ")
        for sep in [";", "&", "|", "(", ")", "`"] { spaced = spaced.replacingOccurrences(of: sep, with: " \(sep) ") }
        spaced = spaced.replacingOccurrences(of: ">", with: " > ").replacingOccurrences(of: "<", with: " < ")
        spaced = spaced.replacingOccurrences(of: "$(", with: " ( ")
        let words = spaced.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'\"")) }
        let separators: Set<String> = [";", "&", "|", "(", ")", "`"]
        var cwd = project.path
        var command = ""
        var redirect = false
        var expectCommand = true
        for w in words {
            if separators.contains(w) { expectCommand = true; redirect = false; continue }
            if w == ">" { redirect = true; continue }
            if w == "<" { continue }
            if expectCommand {
                if w.contains("=") && !w.hasPrefix("-") && !w.contains("/") { continue }  // VAR=valor antes do comando
                if ["sudo", "command", "exec", "xargs", "env", "nohup", "time"].contains(w) { continue }
                command = (w as NSString).lastPathComponent
                expectCommand = false
                continue
            }
            if w.hasPrefix("-") || w.contains("://") { continue }
            let path = w.replacingOccurrences(of: "$HOME", with: home.path)
            let pathLike = path.hasPrefix("/") || path.hasPrefix("~") || path.hasPrefix("..") || path.hasPrefix(".") || path.contains("/")
            guard pathLike else {
                // Nome solto: relativo ao cwd. Fora do projeto, só comandos de leitura.
                if !readers.contains(command), cwd != project.path, !w.isEmpty,
                   case .ask(let why) = file(w, cwd: cwd, project: project, home: home) { return why }
                continue
            }
            let url = resolve(path, cwd: cwd, project: project)
            if let why = secret(url) { return why }
            if command == "cd" { cwd = url.path; continue }
            if redirect || !readers.contains(command), case .ask(let why) = file(url.path, cwd: cwd, project: project, home: home) {
                return why
            }
            redirect = false
        }
        return nil
    }

    // MARK: Ferramentas MCP

    private static let readVerbs = ["get", "list", "search", "read", "fetch", "find", "describe", "view", "lookup",
                                    "browse", "show", "count", "inspect", "explain"]
    private static let riskyWords = ["delete", "remove", "drop", "destroy", "trash", "purge", "erase", "send", "post",
                                     "publish", "deploy", "merge", "buy", "purchase", "pay", "transfer", "revoke",
                                     "reset", "kill", "terminate", "cancel", "share", "write", "update", "create",
                                     "execute", "run", "sql", "upload", "forward", "reply", "invite", "rotate"]

    private static func risky(name: String) -> Bool {
        let words = name.lowercased().split(whereSeparator: { !$0.isLetter })
        return words.contains { w in riskyWords.contains(String(w)) }
    }

    /// Ferramentas de outros serviços: só as de leitura entram sozinhas (há e-mail, banco e pagamento entre elas).
    static func mcp(_ tool: String) -> Verdict {
        let action = tool.components(separatedBy: "__").last?.lowercased() ?? ""
        if risky(name: action) { return .ask("ação num serviço de fora") }
        let words = action.split(whereSeparator: { !$0.isLetter }).map(String.init)
        return words.contains(where: readVerbs.contains) ? .allow : .ask("ação num serviço de fora")
    }

    // MARK: Hook

    /// Saída do hook para aceitar sem diálogo.
    static let allowOutput = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#

    /// `Dot --dot-permission <pasta do projeto>`: lê o JSON do hook na entrada padrão e imprime a saída que aceita,
    /// ou nada (o diálogo aparece). Qualquer erro também não imprime nada.
    static func runHook(project: String) -> Int32 {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard let request = PermissionRequest(json: data),
              decide(request, project: URL(fileURLWithPath: project)) == .allow else { return 0 }
        print(allowOutput)
        return 0
    }
}
