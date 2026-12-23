import Foundation

/// A lousa em disco: JSON com versão. Só com traços sai na versão 1, que o Dot 0.10.0 ainda abre; formas, fios e textos pedem a 2.
/// Os pontos vão como inteiros (1/50 de ponto), cada um pela diferença do anterior.
struct BoardFile {
    static let version = 2
    static let unit: CGFloat = 50

    var camera = BoardCamera()
    var strokes: [BoardStroke] = []

    enum Problem: Error { case newer(Int), broken }

    // MARK: Formato

    private struct Version: Decodable { let v: Int }
    private struct Saved: Decodable {
        struct Stroke: Decodable {
            let k: String, c: BoardInk, w: Double, s: Int?, p: [Int]?
            /// Forma: caixa (x, y, largura, altura). Texto: x, y. Fio: as duas pontas.
            let b: [Int]?, t: String?
            /// Fio: posição na lista (a partir de 1) do elemento preso em cada ponta; 0 = solta.
            let e: [Int]?
        }
        let v: Int, camera: [Double], strokes: [Stroke]
    }

    static func decode(_ data: Data) throws -> BoardFile {
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data), (1...version).contains(saved.v), saved.camera.count == 3 else {
            // Só aqui vale olhar a versão à parte: o caso comum lê o arquivo uma vez.
            if let v = try? JSONDecoder().decode(Version.self, from: data).v, v > version { throw Problem.newer(v) }
            throw Problem.broken
        }
        var file = BoardFile()
        file.camera = BoardCamera(origin: CGPoint(x: saved.camera[0], y: saved.camera[1]),
                                  zoom: BoardCamera.clamp(saved.camera[2]))
        file.strokes = try saved.strokes.enumerated().map { i, s in BoardStroke(id: i + 1, shape: try geometry(s)) }
        // As pontas presas só têm lugar com todas as formas já lidas.
        for (i, s) in saved.strokes.enumerated() where s.k == "wire" {
            let g = file.strokes[i].shape
            guard var w = g.wire, let e = s.e, e.count == 2 else { continue }
            func anchor(_ n: Int) -> BoardStroke? { n > 0 && n <= file.strokes.count && file.strokes[n - 1].shape.isAnchor ? file.strokes[n - 1] : nil }
            let a = anchor(e[0]), b = anchor(e[1])
            w.from.id = a?.id; w.to.id = b?.id
            file.strokes[i] = BoardStroke(id: i + 1, shape: .wire(w, from: a, to: b, ink: g.ink, width: g.width))
        }
        return file
    }

    private static func geometry(_ s: Saved.Stroke) throws -> BoardGeometry {
        guard s.w > 0 else { throw Problem.broken }
        let box = (s.b ?? []).map { CGFloat($0) / unit }
        guard box.allSatisfy({ abs($0) < 1e10 }) else { throw Problem.broken }
        if let kind = BoardFigure.Kind(rawValue: s.k) {
            guard box.count == 4, box[2] > 0, box[3] > 0 else { throw Problem.broken }
            return BoardGeometry(BoardFigure(kind: kind, rect: CGRect(x: box[0], y: box[1], width: box[2], height: box[3]), label: s.t ?? ""), ink: s.c, width: s.w)
        }
        switch s.k {
        case "text":
            guard box.count == 2, let t = s.t, !t.isEmpty else { throw Problem.broken }
            return BoardGeometry(BoardText(origin: CGPoint(x: box[0], y: box[1]), size: s.w, string: t), ink: s.c)
        case "wire":
            guard box.count == 4 else { throw Problem.broken }
            let w = BoardWire(from: .init(id: nil, point: CGPoint(x: box[0], y: box[1])), to: .init(id: nil, point: CGPoint(x: box[2], y: box[3])))
            return .wire(w, from: nil, to: nil, ink: s.c, width: s.w)
        case "pen", "marker":
            guard let p = s.p, !p.isEmpty, p.count % 3 == 0 else { throw Problem.broken }
            var x = 0, y = 0, w = 0
            let points = try stride(from: 0, to: p.count, by: 3).map { k -> BoardPoint in
                // Um número absurdo não pode derrubar o app na soma.
                guard p[k...(k + 2)].allSatisfy({ abs($0) < 1 << 40 }) else { throw Problem.broken }
                x += p[k]; y += p[k + 1]; w += p[k + 2]
                return BoardPoint(x: CGFloat(x) / unit, y: CGFloat(y) / unit, w: CGFloat(w) / 100)
            }
            return BoardGeometry(isMarker: s.k == "marker", ink: s.c, width: s.w, straight: s.s == 1, points: points)
        default: throw Problem.broken
        }
    }

    func encode() -> Data {
        let version = strokes.contains { if case .ink = $0.shape.content { false } else { true } } ? Self.version : 1
        // Um traço sem pontos não vai para o arquivo: a posição dos outros conta sem ele.
        let strokes = strokes.filter { !$0.bounds.isNull }
        let place = Dictionary(uniqueKeysWithValues: strokes.enumerated().map { ($1.id, $0 + 1) })
        var out = Data()
        func text(_ s: String) { out.append(contentsOf: s.utf8) }
        text("{\"v\":\(version),\"camera\":[\(Double(camera.origin.x)),\(Double(camera.origin.y)),\(Double(camera.zoom))],\"strokes\":[")
        for (i, s) in strokes.enumerated() {
            let g = s.shape
            func head(_ kind: String, _ box: [CGFloat]) {
                text("\(i > 0 ? "," : "")\n{\"k\":\"\(kind)\",\"c\":\"\(g.ink.rawValue)\",\"w\":\(Double(g.width)),\"b\":[\(box.map { String(Self.whole($0)) }.joined(separator: ","))]")
            }
            func words(_ t: String) {
                text(",\"t\":")
                out.append((try? JSONEncoder().encode(t)) ?? Data("\"\"".utf8))
            }
            if let f = s.figure {
                head(f.kind.rawValue, [f.rect.minX, f.rect.minY, f.rect.width, f.rect.height])
                if !f.label.isEmpty { words(f.label) }
                text("}")
                continue
            }
            if let t = s.text { head("text", [t.origin.x, t.origin.y]); words(t.string); text("}"); continue }
            if let w = s.wire {
                head("wire", [w.from.point.x, w.from.point.y, w.to.point.x, w.to.point.y])
                text(",\"e\":[\(w.from.id.flatMap { place[$0] } ?? 0),\(w.to.id.flatMap { place[$0] } ?? 0)]}")
                continue
            }
            guard let p = g.points.first else { continue }
            text("\(i > 0 ? "," : "")\n{\"k\":\"\(g.isMarker ? "marker" : "pen")\",\"c\":\"\(g.ink.rawValue)\",\"w\":\(Double(g.width))\(g.straight ? ",\"s\":1" : ""),\"p\":[")
            text("\(Self.whole(p.x + s.offset.dx)),\(Self.whole(p.y + s.offset.dy)),\(Int((p.w * 100).rounded()))")
            out.append(contentsOf: g.encodedDeltas())
            text("]}")
        }
        text("]}\n")
        return out
    }

    private static func whole(_ v: CGFloat) -> Int { Int((v * unit).rounded()) }

    static func deltas(_ p: [BoardPoint]) -> [UInt8] {
        guard var last = p.first.map({ (whole($0.x), whole($0.y), Int(($0.w * 100).rounded())) }) else { return [] }
        var out = ""
        for q in p.dropFirst() {
            let n = (whole(q.x), whole(q.y), Int((q.w * 100).rounded()))
            out += ",\(n.0 - last.0),\(n.1 - last.1),\(n.2 - last.2)"
            last = n
        }
        return Array(out.utf8)
    }
}

/// Lê e grava o arquivo da lousa sem nunca perder o que estava lá.
final class BoardStore {
    let url: URL
    private let queue = DispatchQueue(label: "dot.lousa", qos: .utility)
    // Só na fila.
    private var seen: Stamp?
    private var rescue = false
    /// Cópia feita do arquivo que não deu para abrir.
    private(set) var rescued: URL?

    private struct Stamp: Equatable { let date: Date?, size: Int?, node: Int? }

    init(url: URL) { self.url = url }

    func load() -> BoardFile? {
        queue.sync {
            guard let stamp = stamp() else { return nil }
            seen = stamp
            guard let data = try? Data(contentsOf: url), let file = try? BoardFile.decode(data) else { rescue = true; return nil }
            return file
        }
    }

    func save(_ file: BoardFile, done: @escaping (Bool) -> Void) {
        queue.async { let ok = self.write(file); DispatchQueue.main.async { done(ok) } }
    }
    func saveNow(_ file: BoardFile) -> Bool { queue.sync { write(file) } }
    func wait() { queue.sync {} }

    private func stamp() -> Stamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return Stamp(date: a[.modificationDate] as? Date, size: a[.size] as? Int, node: a[.systemFileNumber] as? Int)
    }

    private func write(_ file: BoardFile) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Não abriu, ou outra janela do Dot gravou no meio: o que está no disco fica guardado ao lado.
            let now = stamp()
            if now != nil, rescue || now != seen {
                let copy = spare()
                try fm.copyItem(at: url, to: copy)
                rescued = copy
                rescue = false
            }
            let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
            defer { try? fm.removeItem(at: temp) }
            guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return false }
            let handle = try FileHandle(forWritingTo: temp)
            try handle.write(contentsOf: file.encode())
            try handle.synchronize()
            try handle.close()
            guard rename(temp.path, url.path) == 0 else { return false }
            seen = stamp()
            return true
        } catch { return false }
    }

    private func spare() -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = url.deletingPathExtension().lastPathComponent + "-copia-" + f.string(from: Date())
        let folder = url.deletingLastPathComponent()
        var n = 1, out = folder.appendingPathComponent(base).appendingPathExtension(url.pathExtension)
        while FileManager.default.fileExists(atPath: out.path) {
            n += 1
            out = folder.appendingPathComponent("\(base)-\(n)").appendingPathExtension(url.pathExtension)
        }
        return out
    }
}
