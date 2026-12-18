import AppKit

// Uso do plano das ferramentas de código (Claude Code, Codex...): quanto já foi gasto de cada janela de limite
// (sessão de 5 h, semana) e quando renova. Cada ferramenta é um `UsageProvider`; só aparece na lateral a que
// estiver instalada nesta máquina. Tudo vem de arquivos locais que as próprias ferramentas escrevem: sem
// credencial e sem rede.

/// Uma janela de limite do plano.
struct UsageWindow {
    let label: String       // "Sessão de 5 h", "Semana", "Semana (Opus)"
    let percent: Double     // 0...100
    let resetsAt: Date?
}

struct UsageReport {
    let id: String
    let name: String        // "Claude Code"
    let short: String       // "Claude"
    let color: NSColor
    var plan: String?
    var windows: [UsageWindow]
    var asOf: Date
    /// Lido de arquivo local (ex.: última sessão do Codex), não pedido ao servidor agora.
    var fromLocalLog = false
    var error: String?
    /// A janela mais perto do limite: é a que a lateral mostra.
    var peak: UsageWindow? { windows.max { $0.percent < $1.percent } }
}

protocol UsageProvider {
    var id: String { get }
    /// Chamado fora da linha principal. nil: a ferramenta não está nesta máquina (some da lateral).
    func fetch(completion: @escaping (UsageReport?) -> Void)
}

/// Junta os provedores, relê a cada 30 segundos e avisa as laterais das janelas.
final class UsageMonitor {
    static let shared = UsageMonitor()
    static let didChange = Notification.Name("DotUsageDidChange")

    private(set) var reports: [UsageReport] = []
    private(set) var refreshing = false
    private let providers: [UsageProvider] = [ClaudeUsageProvider(), CodexUsageProvider()]
    private var timer: Timer?

    private init() {
        if CommandLine.arguments.contains("--usage-demo") {  // depuração: valores fixos, sem ler credenciais
            reports = Self.demo()
            return
        }
        DispatchQueue.main.async { [weak self] in self?.refresh() }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        guard !refreshing, !CommandLine.arguments.contains("--usage-demo") else { return }
        refreshing = true
        NotificationCenter.default.post(name: Self.didChange, object: nil)
        let group = DispatchGroup()
        var results: [String: UsageReport] = [:]
        let lock = NSLock()
        for p in providers {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                p.fetch { r in
                    lock.lock(); if let r { results[p.id] = r }; lock.unlock()
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self else { return }
            let previous = Dictionary(uniqueKeysWithValues: self.reports.map { ($0.id, $0) })
            self.reports = self.providers.compactMap { p in
                guard var r = results[p.id] else { return nil }
                // Falha passageira: mantém os últimos números e mostra o aviso.
                if r.windows.isEmpty, let old = previous[p.id], !old.windows.isEmpty {
                    r.windows = old.windows
                    r.asOf = old.asOf
                    r.plan = r.plan ?? old.plan
                }
                return r
            }
            self.refreshing = false
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    private static func demo() -> [UsageReport] {
        let now = Date()
        return [
            UsageReport(id: "claude", name: "Claude Code", short: "Claude", color: Theme.caret, plan: nil,
                        windows: [UsageWindow(label: "Sessão de 5 h", percent: 42, resetsAt: now.addingTimeInterval(8_000)),
                                  UsageWindow(label: "Semana", percent: 18, resetsAt: now.addingTimeInterval(300_000))],
                        asOf: now.addingTimeInterval(-120), fromLocalLog: true),
            UsageReport(id: "codex", name: "Codex", short: "Codex", color: UsageColors.codex, plan: "Plus",
                        windows: [UsageWindow(label: "Sessão de 5 h", percent: 86, resetsAt: now.addingTimeInterval(3_000)),
                                  UsageWindow(label: "Semana", percent: 31, resetsAt: now.addingTimeInterval(400_000))],
                        asOf: now.addingTimeInterval(-900), fromLocalLog: true),
        ]
    }
}

enum UsageColors {
    static let codex = NSColor(srgbRed: 0.38, green: 0.69, blue: 0.94, alpha: 1)
    static let warn = NSColor(srgbRed: 1.0, green: 0.78, blue: 0.2, alpha: 1)
    static let danger = NSColor(srgbRed: 0.96, green: 0.42, blue: 0.42, alpha: 1)

    /// Cor do anel: a do provedor até 80%, amarelo até 95%, vermelho acima.
    static func level(_ percent: Double, base: NSColor) -> NSColor {
        percent >= 95 ? danger : (percent >= 80 ? warn : base)
    }
}

// MARK: - Claude Code

/// O Claude Code entrega os limites do plano (`rate_limits`) ao comando da linha de status, depois de cada resposta
/// (só em planos Pro/Max). O Dot inicia toda sessão com `--settings ~/.dot/claude/settings.json`, que aponta a linha
/// de status para `~/.dot/claude/statusline.sh`: o script guarda o JSON em ~/Library/Caches/Dot/uso/claude.json e
/// repassa a entrada à linha de status que o usuário já tinha (em ~/.claude/settings.json), que continua aparecendo.
/// Sem credencial e sem rede.
enum ClaudeStatusLine {
    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".dot/claude", isDirectory: true)
    static let settings = folder.appendingPathComponent("settings.json")
    static let script = folder.appendingPathComponent("statusline.sh")
    static let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Dot/uso/claude.json")

    static var configDir: URL {
        ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }

    /// O histórico desta conversa existe em disco (em qualquer pasta de projeto do Claude Code).
    static func hasConversation(_ id: UUID, in config: URL = configDir) -> Bool {
        let projects = config.appendingPathComponent("projects", isDirectory: true)
        let file = id.uuidString.lowercased() + ".jsonl"
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects.path)) ?? []
        return folders.contains { FileManager.default.fileExists(atPath: projects.path + "/" + $0 + "/" + file) }
    }

    /// Na abertura do app: escreve o script e as configurações das sessões. Refaz sempre, para seguir
    /// mudanças na linha de status do usuário.
    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var line: [String: Any] = [:]
        if let data = try? Data(contentsOf: configDir.appendingPathComponent("settings.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let user = json["statusLine"] as? [String: Any] {
            line = user
        }
        let userCommand = (line["type"] as? String ?? "command") == "command" ? line["command"] as? String : nil
        let quoted = userCommand.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let body = """
        #!/bin/sh
        # Gerado pelo Dot a cada abertura (não edite). Guarda os limites do plano que o Claude Code entrega à
        # linha de status, para o anel da lateral, e repassa a entrada à linha de status do usuário, se houver.
        in=$(cat)
        case "$in" in
          *'"rate_limits"'*)
            d="$HOME/Library/Caches/Dot/uso"
            umask 077
            mkdir -p "$d" && printf '%s' "$in" > "$d/claude.json.$$" && mv -f "$d/claude.json.$$" "$d/claude.json" ;;
        esac
        \(quoted.map { "printf '%s' \"$in\" | /bin/sh -c \($0)" } ?? "exit 0")

        """
        try? body.write(to: script, atomically: true, encoding: .utf8)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        line["type"] = "command"
        line["command"] = script.path
        // As ferramentas da conexão só alcançam sessões que o usuário conectou no canvas: conectar já é o consentimento.
        let permissions = ["allow": DotMCP.tools.compactMap { $0["name"] as? String }.map { "mcp__dot__" + $0 }]
        let config: [String: Any] = ["statusLine": line, "hooks": SessionStatus.hooks(), "permissions": permissions]
        if let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted]) {
            try? data.write(to: settings, options: .atomic)
        }
    }
}

struct ClaudeUsageProvider: UsageProvider {
    let id = "claude"

    func fetch(completion: @escaping (UsageReport?) -> Void) {
        // Sem Claude Code na máquina, some da lateral.
        guard FileManager.default.fileExists(atPath: ClaudeStatusLine.configDir.path) else { completion(nil); return }
        var report = UsageReport(id: id, name: "Claude Code", short: "Claude", color: Theme.caret, plan: nil,
                                 windows: [], asOf: Date(), fromLocalLog: true)
        let url = ClaudeStatusLine.cache
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = json["rate_limits"] as? [String: Any] else {
            report.error = "Aparece depois da primeira resposta do Claude numa sessão do Dot (planos Pro e Max)."
            completion(report); return
        }
        report.asOf = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        let now = Date()
        report.windows = [("five_hour", "Sessão de 5 h"), ("seven_day", "Semana")].compactMap { key, label in
            guard let w = limits[key] as? [String: Any], let used = (w["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
            let reset = (w["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? UsageDate.parse(w["resets_at"])
            // A janela já renovou desde a última resposta: o uso dela voltou a zero.
            if let r = reset, r < now { return UsageWindow(label: label, percent: 0, resetsAt: nil) }
            return UsageWindow(label: label, percent: min(max(used, 0), 100), resetsAt: reset)
        }
        if report.windows.isEmpty { report.error = "O Claude Code não informou limites nesta conta." }
        completion(report)
    }
}

// MARK: - Codex

/// O Codex grava os limites do plano em cada sessão (`token_count` → `rate_limits` nos .jsonl de
/// $CODEX_HOME/sessions). Lê o mais recente: nada de rede nem de credencial. O número é o da última resposta do Codex.
struct CodexUsageProvider: UsageProvider {
    let id = "codex"

    func fetch(completion: @escaping (UsageReport?) -> Void) {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let sessions = home.appendingPathComponent("sessions")
        guard FileManager.default.fileExists(atPath: sessions.path) else { completion(nil); return }
        var report = UsageReport(id: id, name: "Codex", short: "Codex", color: UsageColors.codex, plan: nil,
                                 windows: [], asOf: Date(), fromLocalLog: true)
        guard let (limits, at) = Self.latestLimits(in: sessions) else {
            report.error = "Ainda sem números: aparecem depois da primeira resposta do Codex."
            completion(report); return
        }
        report.asOf = at
        if let plan = limits["plan_type"] as? String, !plan.isEmpty { report.plan = plan.prefix(1).capitalized + plan.dropFirst() }
        let now = Date()
        report.windows = ["primary", "secondary"].compactMap { key in
            guard let w = limits[key] as? [String: Any], let used = (w["used_percent"] as? NSNumber)?.doubleValue else { return nil }
            let minutes = (w["window_minutes"] as? NSNumber)?.intValue
            var reset: Date?
            if let r = (w["resets_at"] as? NSNumber)?.doubleValue { reset = Date(timeIntervalSince1970: r) }
            else if let r = UsageDate.parse(w["resets_at"]) { reset = r }
            else if let s = (w["resets_in_seconds"] as? NSNumber)?.doubleValue { reset = at.addingTimeInterval(s) }
            // A janela já renovou desde a última resposta: o uso dela voltou a zero.
            if let r = reset, r < now { return UsageWindow(label: Self.label(minutes, key: key), percent: 0, resetsAt: nil) }
            return UsageWindow(label: Self.label(minutes, key: key), percent: min(max(used, 0), 100), resetsAt: reset)
        }
        if report.windows.isEmpty { report.error = "O Codex não informou limites nesta conta." }
        completion(report)
    }

    private static func label(_ minutes: Int?, key: String) -> String {
        guard let m = minutes, m > 0 else { return key == "primary" ? "Sessão de 5 h" : "Semana" }
        if m == 10_080 { return "Semana" }
        if m % 1_440 == 0 { return m == 1_440 ? "Dia" : "\(m / 1_440) dias" }
        if m % 60 == 0 { return "Sessão de \(m / 60) h" }
        return "\(m) min"
    }

    /// Os .jsonl mais novos primeiro; de cada um, a última linha com `rate_limits` preenchido.
    private static func latestLimits(in dir: URL) -> ([String: Any], Date)? {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys) else { return nil }
        var files: [(URL, Date)] = []
        for case let u as URL in e where u.pathExtension == "jsonl" {
            let v = try? u.resourceValues(forKeys: Set(keys))
            files.append((u, v?.contentModificationDate ?? .distantPast))
        }
        for (url, mtime) in files.sorted(by: { $0.1 > $1.1 }).prefix(6) {
            guard let text = tail(of: url, bytes: 512 * 1024) else { continue }
            for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let limits = find("rate_limits", in: obj) as? [String: Any], (limits["primary"] is [String: Any] || limits["secondary"] is [String: Any])
                else { continue }
                return (limits, UsageDate.parse(obj["timestamp"]) ?? mtime)
            }
        }
        return nil
    }

    private static func tail(of url: URL, bytes: Int) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > UInt64(bytes) ? size - UInt64(bytes) : 0)
        guard let data = try? h.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static func find(_ key: String, in obj: Any) -> Any? {
        if let d = obj as? [String: Any] {
            if let v = d[key], !(v is NSNull) { return v }
            for v in d.values { if let f = find(key, in: v) { return f } }
        }
        return nil
    }
}

// MARK: - Datas

enum UsageDate {
    /// ISO 8601 com ou sem fração de segundo (o servidor manda microssegundos, que o formatador não lê).
    static func parse(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        let trimmed = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: trimmed)
    }

    /// "em 2 h 13 min", "amanhã às 09:00", "sex. às 09:00".
    static func resetText(_ date: Date, now: Date = Date()) -> String {
        let secs = date.timeIntervalSince(now)
        if secs <= 60 { return "Renova agora" }
        let cal = Calendar.current
        let time = date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        if secs < 6 * 3600 {
            let h = Int(secs) / 3600, m = (Int(secs) % 3600) / 60
            return "Renova em " + (h > 0 ? "\(h) h \(m) min" : "\(m) min") + " (\(time))"
        }
        if cal.isDateInToday(date) { return "Renova hoje às \(time)" }
        if cal.isDateInTomorrow(date) { return "Renova amanhã às \(time)" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "pt_BR")
        f.dateFormat = secs < 6 * 86_400 ? "EEE" : "d 'de' MMM"
        return "Renova \(f.string(from: date)) às \(time)"
    }

    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
}
