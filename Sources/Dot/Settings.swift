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

    /// Preserva a ordem e a ferramenta mesmo quando várias sessões usam a mesma pasta.
    static var openSessions: [SessionLocation] {
        get {
            let defaults = UserDefaults.standard
            let paths = defaults.stringArray(forKey: "openDirectories") ?? []
            let tools = defaults.stringArray(forKey: "openSessionTools") ?? []
            return paths.enumerated().compactMap { i, path in
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
                let tool = tools.indices.contains(i) ? SessionTool(rawValue: tools[i]) : nil
                return SessionLocation(directory: URL(fileURLWithPath: path, isDirectory: true), tool: tool ?? .claude)
            }
        }
        set {
            UserDefaults.standard.set(newValue.map { $0.directory.path }, forKey: "openDirectories")
            UserDefaults.standard.set(newValue.map { $0.tool.rawValue }, forKey: "openSessionTools")
        }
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
