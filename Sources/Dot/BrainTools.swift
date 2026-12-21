import Foundation

/// Executa no processo MCP da sessão. Uma busca grande não bloqueia a janela.
struct BrainTools {
    typealias Object = DotMCP.Object
    typealias Reply = SessionBridge.Reply
    let root: URL

    static let schemas: [Object] = [
        schema("search", "Sem query lista estrelas. Com query busca palavras em títulos, pastas e texto, inclusive de outros projetos.",
               ["query": "Termos de busca, sem necessidade de acentos."], []),
        schema("read", "Lê uma memória e suas ligações nos dois sentidos.",
               ["path": "Caminho retornado pela busca, como projetos/dot.md."], ["path"]),
        schema("remember", "Cria a estrela e a nota se necessário ou acrescenta uma descoberta datada. Consulte antes para evitar duplicatas. Nunca grave segredos.",
               ["path": "estrela/nota.md, com nomes curtos e hífens.",
                "text": "Uma memória durável em Markdown, até 8192 bytes. Use [[estrela/nota]] para conectar notas.",
                "title": "Só ao criar estrela: o nome dela em português, com acentos, como Automação. A pasta continua sem acentos."],
               ["path", "text"])
    ]

    private static func schema(_ name: String, _ description: String, _ fields: [String: String], _ required: [String]) -> Object {
        let properties = fields.mapValues { ["type": "string", "description": $0] }
        return ["name": "dot_brain_" + name, "description": description,
                "inputSchema": ["type": "object", "additionalProperties": false, "properties": properties, "required": required] as Object,
                "annotations": ["readOnlyHint": name != "remember", "destructiveHint": false]]
    }

    func call(_ name: String, _ args: Object) -> Reply {
        if name == "dot_brain_search" {
            guard args.isEmpty || (args.count == 1 && args["query"] is String),
                  let query = (args["query"] ?? "") as? String, query.utf8.count <= 512 else { return .failure("Consulta inválida.") }
            return search(query)
        }
        guard let path = args["path"] as? String else { return .failure("Informe path.") }
        if name == "dot_brain_read", args.count == 1 {
            var body: String?
            let snap = Brain.scan(root: root) { item, text in
                if item.id == path { body = text }
            }
            guard let body else { return .failure("Nota não encontrada. Consulte dot_brain_search.") }
            let links = snap.edges.compactMap { a, b, linked in
                linked && (a == path || b == path) ? (a == path ? b : a) : nil
            }.sorted()
            return Reply(text: body + (links.isEmpty ? "" : "\n\nLigações: " + links.joined(separator: ", ")))
        }
        let title = args["title"] as? String
        guard name == "dot_brain_remember", args.count == (args["title"] == nil ? 2 : 3), let text = args["text"] as? String,
              text.utf8.count <= 8192, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              args["title"] == nil || (title.map { $0.utf8.count <= 240 } ?? false) else {
            return .failure("Informe uma memória curta em text.")
        }
        return remember(path, text.trimmingCharacters(in: .whitespacesAndNewlines), title: title)
    }

    private func words(_ s: String) -> Set<String> {
        Set(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    private func search(_ query: String) -> Reply {
        let terms = words(query)
        var matches: [(score: Int, path: String, sample: String)] = []
        var counts: [String: Int] = [:]
        let snap = Brain.scan(root: root) { item, text in
            counts[item.region, default: 0] += 1
            guard !terms.isEmpty else { return }
            let title = terms.intersection(words(item.id))
            let score = title.count * 3 + terms.intersection(words(text)).count
            guard score > 0 else { return }
            let line = text.split(separator: "\n").first { !terms.isDisjoint(with: words(String($0))) }
            matches.append((score, item.id, String((line ?? text[...]).prefix(160))))
        }
        let stars = snap.items.filter { $0.kind == .folder && $0.id == $0.region }.map(\.id).sorted()
        let map = stars.map { star in
            let title = Brain.title(of: star, root: root).map { " «\($0)»" } ?? ""
            return "\(star)\(title) (\(counts[star, default: 0]))"
        }.joined(separator: ", ")
        let hits = matches.sorted { $0.score == $1.score ? $0.path < $1.path : $0.score > $1.score }
            .prefix(20).map { "\($0.path) — \($0.sample)" }
        return Reply(text: (["Estrelas: " + map] + hits).joined(separator: "\n"))
    }

    private func remember(_ path: String, _ text: String, title: String? = nil) -> Reply {
        let parts = path.components(separatedBy: "/")
        guard parts.count == 2, path.hasSuffix(".md"),
              [parts[0], String(parts[1].dropLast(3))].allSatisfy({ part in
                  !part.isEmpty && part.utf8.count <= 240 && part == part.trimmingCharacters(in: .whitespaces)
                      && part.allSatisfy { $0.isLetter || $0.isNumber || "-_ ".contains($0) }
              }) else { return .failure("Use estrela/nota.md sem subpastas ou pontos extras.") }

        // Abre cada componente sem seguir atalhos. O bloqueio coordena os servidores MCP das sessões.
        let base = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard base >= 0 else { return .failure("Brain indisponível.") }
        defer { close(base) }
        guard mkdirat(base, parts[0], 0o700) == 0 || errno == EEXIST else { return .failure("Não foi possível criar a estrela.") }
        let folder = openat(base, parts[0], O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folder >= 0 else { return .failure("Estrela inválida.") }
        defer { close(folder) }
        // O nome com acentos entra uma vez, quando a estrela ainda não tem: uma sessão não troca o nome dado por outra.
        if let title, let line = Brain.cleanTitle(title) {
            let t = openat(folder, Brain.titleFile, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            if t >= 0 { FileHandle(fileDescriptor: t, closeOnDealloc: true).write(Data((line + "\n").utf8)) }
        }
        // A primeira gravação também precisa ser serializada, antes de a nota existir.
        guard flock(folder, LOCK_EX) == 0 else { return .failure("Estrela ocupada. Tente novamente.") }
        let file = openat(folder, parts[1], O_RDWR | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        guard file >= 0 else { return .failure("Não foi possível abrir a nota (erro \(errno)).") }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard flock(file, LOCK_EX) == 0, fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1 else { return .failure("Nota inválida ou ocupada.") }
        do {
            let data = try handle.readToEnd() ?? Data()
            guard let old = String(data: data, encoding: .utf8) else { return .failure("A nota precisa estar em UTF-8.") }
            if ("\n" + old + "\n").contains("\n" + text + "\n") { return Reply(text: "Já registrado em " + path) }
            let prefix = old.isEmpty ? "" : (old.hasSuffix("\n") ? "\n" : "\n\n")
            let date = Date().ISO8601Format()
            try handle.write(contentsOf: Data("\(prefix)<!-- Dot \(date) -->\n\(text)\n".utf8))
            return Reply(text: "Memória registrada em " + path)
        } catch {
            return .failure("Falha ao registrar a memória em " + path)
        }
    }
}
