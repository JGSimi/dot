import Foundation
import CoreServices

/// Nó de arquivo/pasta com filhos carregados sob demanda.
final class FileNode {
    let url: URL
    let isDirectory: Bool
    weak var parent: FileNode?
    private var loaded: [FileNode]?

    /// Pastas que só fazem barulho na árvore (e nos eventos de disco).
    static let ignored: Set<String> = [".git", ".build", "node_modules", ".DS_Store", ".swiftpm", "DerivedData", ".next", "__pycache__", ".venv"]

    init(url: URL, isDirectory: Bool, parent: FileNode?) {
        self.url = url
        self.isDirectory = isDirectory
        self.parent = parent
    }

    var name: String { url.lastPathComponent }

    func children(cache: inout [String: FileNode]) -> [FileNode] {
        if let loaded { return loaded }
        let keys: [URLResourceKey] = [.isDirectoryKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys)) ?? []
        var nodes: [FileNode] = []
        for u in urls where !Self.ignored.contains(u.lastPathComponent) {
            let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let path = u.standardizedFileURL.path
            // Reaproveita o nó já existente para manter pastas abertas depois de recarregar.
            let node = cache[path] ?? FileNode(url: u, isDirectory: isDir, parent: self)
            cache[path] = node
            nodes.append(node)
        }
        nodes.sort {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        loaded = nodes
        return nodes
    }

    func invalidate() { loaded = nil }
}

/// Árvore de uma pasta, vigiada pelo FSEvents: quando o claude cria ou apaga arquivos, a árvore acompanha.
final class FileTree {
    let root: FileNode
    private(set) var cache: [String: FileNode] = [:]
    private var stream: FSEventStreamRef?
    var onChange: (([FileNode]) -> Void)?
    /// A Brain acompanha também as pastas que nunca foram expandidas no explorador.
    var onSubtreeChange: (() -> Void)?

    init(directory: URL) {
        root = FileNode(url: directory, isDirectory: true, parent: nil)
        cache[directory.standardizedFileURL.path] = root
        startWatching()
    }

    deinit {
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    func children(of node: FileNode) -> [FileNode] { node.children(cache: &cache) }

    func relativePath(of node: FileNode) -> String {
        let rootPath = root.url.standardizedFileURL.path
        let p = node.url.standardizedFileURL.path
        return p.hasPrefix(rootPath + "/") ? String(p.dropFirst(rootPath.count + 1)) : p
    }

    private func startWatching() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let tree = Unmanaged<FileTree>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            tree.handle(changedDirectories: list)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(nil, callback, &ctx, [root.url.path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.25, flags) else { return }
        // Na pasta pessoal (sessões sem projeto), ~/Library muda o tempo todo e não interessa à árvore.
        if Dot.isGlobal(root.url) {
            _ = FSEventStreamSetExclusionPaths(s, [root.url.appendingPathComponent("Library").path] as CFArray)
        }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }

    private func handle(changedDirectories paths: [String]) {
        if !paths.isEmpty { onSubtreeChange?() }
        var changed: [FileNode] = []
        for raw in paths {
            let path = URL(fileURLWithPath: raw).standardizedFileURL.path
            if path.split(separator: "/").contains(where: { FileNode.ignored.contains(String($0)) }) { continue }
            // Só importa se a pasta já foi aberta na árvore; senão ela carrega fresca quando abrir.
            guard let node = cache[path], node.isDirectory else { continue }
            node.invalidate()
            if !changed.contains(where: { $0 === node }) { changed.append(node) }
        }
        if !changed.isEmpty { onChange?(changed) }
    }
}
