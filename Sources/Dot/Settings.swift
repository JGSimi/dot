import Foundation

enum Settings {
    /// `--store <nome>` (depuração): preferências e sessões salvas num domínio à parte, para testar fechar e reabrir.
    private static let storeName: String? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--store"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }()
    private static let store = storeName.flatMap { UserDefaults(suiteName: $0) } ?? .standard

    /// Uma instância de teste (`--dir`) sem `--store` nunca grava por cima das sessões do usuário.
    private static var keepsWorkspace: Bool { storeName != nil || !isEphemeral }

    /// `~/Developer`, ou a pasta pessoal de quem não tem uma.
    static let defaultDirectory: URL = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let developer = home.appendingPathComponent("Developer", isDirectory: true)
        return FileManager.default.fileExists(atPath: developer.path) ? developer : home
    }()

    static var lastDirectory: URL? {
        get {
            guard let path = store.string(forKey: "lastDirectory") else { return nil }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set { if keepsWorkspace { store.set(newValue?.path, forKey: "lastDirectory") } }
    }

    /// Dots fixos (caminhos): ficam na lateral mesmo com todas as sessões fechadas.
    static var pinnedDots: [String] {
        get { keepsWorkspace ? store.stringArray(forKey: "pinnedDots") ?? [] : [] }
        set { if keepsWorkspace { store.set(newValue, forKey: "pinnedDots") } }
    }

    /// Um único registro por cartão. Duas conversas na mesma pasta nunca disputam o "último" histórico.
    static var openSessions: [SessionLocation] {
        get { sessions(in: store) }
        set { if keepsWorkspace { save(newValue, in: store) } }
    }

    static func sessions(in defaults: UserDefaults) -> [SessionLocation] {
        let locations: [SessionLocation]
        if let data = defaults.data(forKey: "sessionWorkspace"),
           let saved = try? PropertyListDecoder().decode([SessionLocation].self, from: data) {
            locations = saved
        } else {
            let paths = defaults.stringArray(forKey: "openDirectories") ?? []
            let tools = defaults.stringArray(forKey: "openSessionTools") ?? []
            locations = paths.enumerated().map { i, path in
                let tool = tools.indices.contains(i) ? SessionTool(rawValue: tools[i]) : nil
                return SessionLocation(directory: URL(fileURLWithPath: path, isDirectory: true), tool: tool ?? .claude)
            }
        }
        return locations.filter {
            var directory: ObjCBool = false
            return FileManager.default.fileExists(atPath: $0.directory.path, isDirectory: &directory) && directory.boolValue
        }
    }

    static func save(_ locations: [SessionLocation], in defaults: UserDefaults) {
        guard let data = try? PropertyListEncoder().encode(locations) else { return }
        defaults.set(data, forKey: "sessionWorkspace")
    }

    /// Aberto com `--dir`/`--codex-dir`/`--store` (instância de teste): não mexe no que o usuário tem salvo.
    static var isEphemeral: Bool {
        ["--dir", "--codex-dir", "--store"].contains { CommandLine.arguments.contains($0) }
    }

    static func initialSessions() -> [SessionLocation] {
        let args = CommandLine.arguments
        let dirs = args.indices.filter { ["--dir", "--codex-dir"].contains(args[$0]) && $0 + 1 < args.count }
            .map { SessionLocation(directory: URL(fileURLWithPath: (args[$0 + 1] as NSString).expandingTildeInPath, isDirectory: true),
                                   tool: args[$0] == "--codex-dir" ? .codex : .claude) }
        if !dirs.isEmpty { return dirs }
        let restored = openSessions
        return restored.isEmpty ? [SessionLocation(directory: lastDirectory ?? defaultDirectory)] : restored
    }

    static var localhostWidth: CGFloat {
        get { let v = store.double(forKey: "localhostWidth"); return v > 0 ? CGFloat(v) : 560 }
        set { store.set(Double(newValue), forKey: "localhostWidth") }
    }

    static var explorerVisible: Bool {
        get { store.bool(forKey: "explorerVisible") }
        set { store.set(newValue, forKey: "explorerVisible") }
    }

    static var previewWidth: CGFloat {
        get {
            let v = store.double(forKey: "previewWidth")
            return v > 0 ? v : 460
        }
        set { store.set(Double(newValue), forKey: "previewWidth") }
    }

    static var canvasHaptics: Bool {
        get { store.object(forKey: "canvasHaptics") as? Bool ?? true }
        set { store.set(newValue, forKey: "canvasHaptics") }
    }

    static var fontSize: CGFloat {
        get {
            let v = store.double(forKey: "fontSize")
            return v > 0 ? v : 13
        }
        set { store.set(Double(newValue), forKey: "fontSize") }
    }
}
