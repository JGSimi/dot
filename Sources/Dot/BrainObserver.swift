import Foundation

/// FSEvents pode entregar várias mudanças durante uma leitura. Mantém no máximo uma leitura
/// em andamento e uma pendente. O editor pode invalidar o resultado ao salvar uma edição local.
final class BrainObserver {
    private let tree: FileTree
    private let queue = DispatchQueue(label: "dot.brain.scan", qos: .userInitiated)
    private let cache = Brain.ScanCache()
    private var reading = false
    private var pending = false
    private var revision = 0
    private let receive: (Brain.Snapshot) -> Void

    init(root: URL, receive: @escaping (Brain.Snapshot) -> Void) {
        tree = FileTree(directory: root)
        self.receive = receive
        tree.onSubtreeChange = { [weak self] in self?.refresh() }
        refresh()
    }

    func invalidate() { revision += 1 }

    private func refresh() {
        if reading { pending = true; return }
        reading = true
        let root = tree.root.url, started = revision
        queue.async { [weak self, cache] in
            let snapshot = Brain.scan(root: root, cache: cache)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                reading = false
                if revision == started { receive(snapshot) }
                if pending { pending = false; refresh() }
            }
        }
    }
}
