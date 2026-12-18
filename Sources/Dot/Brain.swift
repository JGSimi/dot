import AppKit

/// Brain: contexto compartilhado entre todas as sessões. Por baixo, só pastas e arquivos .md em `~/.dot/brain`,
/// ligados por `[[nome-da-nota]]`. Toda sessão nasce com acesso à pasta e com a instrução de usá-la.
enum Brain {
    static let root: URL = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--brain-root"), i + 1 < args.count {  // depuração: outro brain
            return URL(fileURLWithPath: args[i + 1], isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".dot/brain", isDirectory: true)
    }()
    /// Instrução anexada ao prompt de sistema de cada sessão.
    /// Fica ao lado do brain: com `--brain-root`, a instância de teste não troca a instrução das sessões do usuário.
    static let sessionPrompt = root.deletingLastPathComponent().appendingPathComponent("brain-sessao.md")
    static let regions = ["projetos", "decisoes", "aprendizados", "convencoes"]

    /// Nome para mostrar: as pastas ficam sem acento no disco (os links [[...]] das sessões dependem disso),
    /// mas a tela mostra o nome em português certo.
    static func displayName(_ folder: String) -> String {
        let known = ["projetos": "Projetos", "decisoes": "Decisões", "aprendizados": "Aprendizados",
                     "convencoes": "Convenções", "pessoas": "Pessoas"]
        if let k = known[folder.lowercased()] { return k }
        return folder.prefix(1).uppercased() + folder.dropFirst()  // check-ui: ok (só a inicial)
    }

    /// Cria a estrutura na primeira vez e (re)escreve a instrução das sessões. Não mexe no que já existe.
    static func prepare() {
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        for r in regions { try? fm.createDirectory(at: root.appendingPathComponent(r), withIntermediateDirectories: true) }
        let readme = root.appendingPathComponent("README.md")
        if !fm.fileExists(atPath: readme.path) {
            try? """
            Este é o brain do Dot: memória compartilhada por todas as sessões.

            - [[projetos]]: uma nota por projeto (o que é, stack, como rodar, estado atual).
            - [[decisoes]]: decisões tomadas e o motivo.
            - [[aprendizados]]: o que deu errado, o que funcionou, armadilhas.
            - [[convencoes]]: jeito de trabalhar, padrões de código e de texto.

            Uma ideia por nota. O nome do arquivo é o título. Ligue notas com [[nome-da-nota]].
            """.write(to: readme, atomically: true, encoding: .utf8)
        }
        let prompt = """
        # Brain do Dot
        Você roda dentro do Dot. Existe um brain compartilhado por todas as sessões do Dot em \(root.path): \
        pastas com arquivos .md ligados por [[nome-da-nota]]. O usuário vê e edita esse brain como uma galáxia: cada pasta é uma estrela, cada nota um planeta.
        - No começo de uma tarefa, leia \(root.path)/README.md e procure (grep) notas sobre o projeto e o assunto.
        - Quando surgir algo que vale além desta conversa (decisão e motivo, convenção, aprendizado, contexto de projeto), \
        grave ou atualize uma nota curta na pasta certa e ligue às notas relacionadas com [[nome-da-nota]]. Prefira atualizar a duplicar.
        - Uma ideia por nota. O nome do arquivo é o título: curto, em minúsculas, com hífen (ex.: projetos/dot.md). Sem título repetido dentro.
        - Nunca grave segredos, senhas, tokens ou dados pessoais sensíveis.
        """
        try? prompt.write(to: sessionPrompt, atomically: true, encoding: .utf8)
    }

    /// Garante uma nota por projeto aberto (liga cada dot à teia).
    static func ensureProjectNotes(_ dots: [(name: String, path: String)]) {
        let fm = FileManager.default
        for d in dots {
            let url = root.appendingPathComponent("projetos").appendingPathComponent(fileName(d.name) + ".md")
            if fm.fileExists(atPath: url.path) { continue }
            try? "Pasta: \(d.path)\n".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Nome de arquivo seguro, sem barra nem ponto inicial.
    static func fileName(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while t.hasPrefix(".") { t.removeFirst() }
        return t.isEmpty ? "sem-nome" : t
    }

    /// Primeiro nome livre na pasta (`nome`, `nome 2`, `nome 3`…).
    static func freeURL(in folder: URL, base: String, ext: String?) -> URL {
        let fm = FileManager.default
        var n = 1
        while true {
            let name = n == 1 ? base : "\(base) \(n)"
            let url = ext.map { folder.appendingPathComponent(name + "." + $0) } ?? folder.appendingPathComponent(name, isDirectory: true)
            if !fm.fileExists(atPath: url.path) { return url }
            n += 1
        }
    }

    // MARK: - Leitura da teia

    struct Item {
        enum Kind { case root, folder, note }
        let id: String          // caminho relativo ("" = raiz)
        let kind: Kind
        let name: String
        let url: URL
        let region: String      // pasta de primeiro nível ("" para a raiz e notas soltas)
        var preview = ""        // começo do texto (notas)
    }

    /// Paleta fixa e bem distinta: cada pasta de primeiro nível tem sua cor, sempre a mesma.
    static let palette: [NSColor] = [
        NSColor(srgbRed: 0.38, green: 0.62, blue: 1.00, alpha: 1),  // azul
        NSColor(srgbRed: 0.74, green: 0.54, blue: 1.00, alpha: 1),  // violeta
        NSColor(srgbRed: 1.00, green: 0.72, blue: 0.32, alpha: 1),  // âmbar
        NSColor(srgbRed: 0.42, green: 0.82, blue: 0.56, alpha: 1),  // verde
        NSColor(srgbRed: 1.00, green: 0.50, blue: 0.64, alpha: 1),  // rosa
        NSColor(srgbRed: 0.36, green: 0.82, blue: 0.86, alpha: 1),  // ciano
        NSColor(srgbRed: 0.96, green: 0.56, blue: 0.38, alpha: 1),  // laranja
        NSColor(srgbRed: 0.80, green: 0.80, blue: 0.45, alpha: 1),  // oliva
    ]
    static let looseColor = NSColor(white: 0.78, alpha: 1)

    /// Cor de cada região: as padrões em ordem fixa, as outras na sequência, por nome.
    static func colors(for regions: [String]) -> [String: NSColor] {
        var out: [String: NSColor] = ["": looseColor]
        let known = Self.regions + ["pessoas"]
        let ordered = known.filter(regions.contains) + regions.filter { !$0.isEmpty && !known.contains($0) }.sorted()
        for r in ordered {
            let i = known.firstIndex(of: r) ?? (known.count + (ordered.firstIndex(of: r) ?? 0))
            out[r] = palette[i % palette.count]
        }
        return out
    }

    struct Snapshot {
        var items: [Item] = []
        /// (de, para, éLigação): ligação = [[...]] entre notas; o resto é estrutura (pasta → conteúdo).
        var edges: [(String, String, Bool)] = []
    }

    static let linkRegex = try! NSRegularExpression(pattern: "\\[\\[([^\\]\\|#\\n]+)(?:[#|][^\\]\\n]*)?\\]\\]")

    static func scan() -> Snapshot {
        let fm = FileManager.default
        var snap = Snapshot()
        snap.items.append(Item(id: "", kind: .root, name: "Brain", url: root, region: ""))
        let rootPath = root.standardizedFileURL.path
        guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                     options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return snap }
        var notes: [(id: String, url: URL)] = []
        for case let url as URL in en {
            let path = url.standardizedFileURL.path
            guard path.hasPrefix(rootPath + "/") else { continue }
            let rel = String(path.dropFirst(rootPath.count + 1))
            let parent = (rel as NSString).deletingLastPathComponent
            let region = rel.components(separatedBy: "/").count > 1 ? rel.components(separatedBy: "/")[0] : ""
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                snap.items.append(Item(id: rel, kind: .folder, name: url.lastPathComponent, url: url, region: rel.components(separatedBy: "/")[0]))
                snap.edges.append((parent, rel, false))
            } else if url.pathExtension.lowercased() == "md" {
                var item = Item(id: rel, kind: .note, name: url.deletingPathExtension().lastPathComponent, url: url, region: region)
                if let h = try? FileHandle(forReadingFrom: url) {
                    let data = h.readData(ofLength: 600); try? h.close()
                    item.preview = String(decoding: data, as: UTF8.self)
                }
                snap.items.append(item)
                snap.edges.append((parent, rel, false))
                notes.append((rel, url))
            }
        }
        // Resolve [[nome]] pelo nome do arquivo ou pelo caminho, sem diferenciar maiúsculas; [[pasta]] liga à pasta.
        var byName: [String: String] = [:]
        for it in snap.items where it.kind != .root {
            let key = it.name.lowercased()
            if byName[key] == nil || it.kind == .note { byName[key] = it.id }
            let noExt = it.kind == .note ? String(it.id.dropLast(3)).lowercased() : it.id.lowercased()
            byName[noExt] = it.id
        }
        var seen = Set<String>()
        for n in notes {
            guard let text = try? String(contentsOf: n.url, encoding: .utf8) else { continue }
            let ns = text as NSString
            for m in linkRegex.matches(in: text, range: NSRange(location: 0, length: min(ns.length, 400_000))) {
                let target = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces).lowercased()
                let t = target.hasSuffix(".md") ? String(target.dropLast(3)) : target
                guard let id = byName[t], id != n.id else { continue }
                let key = [n.id, id].sorted().joined(separator: "\u{0}")
                if seen.insert(key).inserted { snap.edges.append((n.id, id, true)) }
            }
        }
        return snap
    }
}
