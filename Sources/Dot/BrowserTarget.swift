import WebKit

enum BrowserTarget {
    static func isWeb(_ url: URL?) -> Bool {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              !host.contains(where: { $0.isWhitespace }) else { return false }
        return url.port.map { (1...65535).contains($0) } ?? true
    }

    static func parse(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let port = Int(value) { value = "localhost:\(port)" }
        guard !value.isEmpty, !value.contains("\\") else { return nil }
        if !value.contains("://") {
            guard let candidate = URL(string: "http://" + value), isWeb(candidate) else { return nil }
            if LocalServers.isLocal(candidate) { return candidate }
            value = "https://" + value
        }
        guard let url = URL(string: value), isWeb(url) else { return nil }
        return url
    }

    /// A sessão pode mostrar um documento do próprio projeto, inclusive por caminho relativo.
    static func preview(_ text: String, in directory: URL) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 8192, !value.contains("\0") else { return nil }
        if let url = URL(string: value), isWeb(url) { return url }
        if let local = parse(value), LocalServers.isLocal(local) { return local }
        let file: URL
        if value.hasPrefix("file://") {
            guard let url = URL(string: value), url.host?.isEmpty != false else { return nil }
            file = url
        } else {
            guard !value.contains("://") else { return nil }
            file = URL(fileURLWithPath: value, relativeTo: directory)
        }
        let target = file.standardizedFileURL.resolvingSymlinksInPath()
        let root = Dot.isGlobal(directory) ? directory.appendingPathComponent(".dot/artifacts") : directory
        guard Dot.contains(target.path, in: root.resolvingSymlinksInPath()),
              ["html", "htm", "svg", "pdf", "png", "jpg", "jpeg", "webp", "gif"].contains(target.pathExtension.lowercased()),
              (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              FileManager.default.isReadableFile(atPath: target.path) else { return nil }
        return target
    }

    static func display(_ url: URL) -> String { url.isFileURL ? url.lastPathComponent : url.absoluteString }

    @MainActor static func load(_ url: URL, in web: WKWebView) {
        if url.isFileURL { web.loadFileURL(url, allowingReadAccessTo: url) }
        else if isWeb(url) { web.load(URLRequest(url: url)) }
    }

    @MainActor static func policy(_ action: WKNavigationAction, document: URL?) -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if isWeb(url) || (url.isFileURL && url == document) || url.absoluteString == "about:blank" { return .allow }
        if action.targetFrame?.isMainFrame == false && ["data", "blob", "about"].contains(url.scheme) { return .allow }
        return .cancel
    }
}
