import Foundation

enum Settings {
    static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Developer", isDirectory: true)

    static var lastDirectory: URL? {
        get {
            guard let path = UserDefaults.standard.string(forKey: "lastDirectory") else { return nil }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        set { UserDefaults.standard.set(newValue?.path, forKey: "lastDirectory") }
    }

    /// Um único registro por cartão. Duas conversas na mesma pasta nunca disputam o "último" histórico.
    static var openSessions: [SessionLocation] {
        get { sessions(in: .standard) }
        set { save(newValue, in: .standard) }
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

    /// Aberto com `--dir`/`--codex-dir` (instância de teste): não mexe nas conexões salvas do usuário.
    static var isEphemeral: Bool {
        CommandLine.arguments.contains("--dir") || CommandLine.arguments.contains("--codex-dir")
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
        get { let v = UserDefaults.standard.double(forKey: "localhostWidth"); return v > 0 ? CGFloat(v) : 560 }
        set { UserDefaults.standard.set(Double(newValue), forKey: "localhostWidth") }
    }

    static var explorerVisible: Bool {
        get { UserDefaults.standard.bool(forKey: "explorerVisible") }
        set { UserDefaults.standard.set(newValue, forKey: "explorerVisible") }
    }

    static var previewWidth: CGFloat {
        get {
            let v = UserDefaults.standard.double(forKey: "previewWidth")
            return v > 0 ? v : 460
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "previewWidth") }
    }

    static var canvasHaptics: Bool {
        get { UserDefaults.standard.object(forKey: "canvasHaptics") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "canvasHaptics") }
    }

    static var fontSize: CGFloat {
        get {
            let v = UserDefaults.standard.double(forKey: "fontSize")
            return v > 0 ? v : 13
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "fontSize") }
    }
}
