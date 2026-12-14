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

    /// Pastas das sessões abertas, para reabrir no próximo lançamento.
    static var openDirectories: [URL] {
        get {
            (UserDefaults.standard.stringArray(forKey: "openDirectories") ?? []).compactMap { path in
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return nil }
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        set { UserDefaults.standard.set(newValue.map(\.path), forKey: "openDirectories") }
    }

    /// Sessões da primeira janela: argumento `--dir <pasta>` (ex.: `open Dot.app --args --dir ~/x`),
    /// senão as sessões da última vez, senão ~/Developer.
    static func initialDirectories() -> [URL] {
        let args = CommandLine.arguments
        // Pode repetir: `--dir a --dir a --dir b` abre duas sessões em a e uma em b.
        let dirs = args.indices.filter { args[$0] == "--dir" && $0 + 1 < args.count }
            .map { URL(fileURLWithPath: (args[$0 + 1] as NSString).expandingTildeInPath, isDirectory: true) }
        if !dirs.isEmpty { return dirs }
        let restored = openDirectories
        return restored.isEmpty ? [lastDirectory ?? defaultDirectory] : restored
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

    static var fontSize: CGFloat {
        get {
            let v = UserDefaults.standard.double(forKey: "fontSize")
            return v > 0 ? v : 13
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "fontSize") }
    }
}
