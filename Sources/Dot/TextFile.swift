import Foundation

/// Texto de um arquivo do projeto e as regras para gravar sem estragar nada: as sessões mexem nos mesmos arquivos.
struct TextFile {
    enum ReadOnly: Equatable {
        case tooBig, encoding, permission
        var reason: String {
            switch self {
            case .tooBig: return "Arquivo grande: aqui aparece só o começo, sem edição."
            case .encoding: return "O arquivo não está em UTF-8: gravar daqui mudaria os acentos."
            case .permission: return "Sem permissão para gravar neste arquivo."
            }
        }
    }

    enum SaveResult: Equatable {
        case saved, unchanged
        /// O arquivo mudou no disco desde a última leitura: nada foi gravado.
        case changedOnDisk
        /// O arquivo foi apagado ou movido: nada foi gravado.
        case missing
        case failed
    }

    static let limit = 2_000_000

    /// Atalhos apontam para o arquivo de verdade: gravar por cima do atalho o trocaria por uma cópia.
    let url: URL
    let text: String
    let readOnly: ReadOnly?
    /// O que está no disco, pelo que se sabe: a última leitura ou gravação.
    private(set) var disk: Data
    /// Todas as quebras de linha são CRLF: as digitadas aqui também serão.
    private let crlf: Bool
    private let limit: Int

    /// Nunca lê além do limite (e mais um byte, para saber que passou): um log enorme crescendo não trava o app.
    private static func read(_ url: URL, limit: Int) -> Data? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        do { return try h.read(upToCount: limit + 1) ?? Data() } catch { return nil }
    }

    /// `nil`: não existe ou não é texto.
    init?(_ source: URL, limit: Int = TextFile.limit) {
        url = source.resolvingSymlinksInPath()
        self.limit = limit
        guard let data = Self.read(url, limit: limit) else { return nil }
        guard !data.prefix(8192).contains(0) else { return nil }   // NUL = binário
        let big = data.count > limit
        disk = big ? data.prefix(limit) : data
        let utf8 = String(data: disk, encoding: .utf8)
        guard let s = utf8 ?? String(data: disk, encoding: .isoLatin1) else { return nil }
        text = s
        // Só edita o que volta ao disco byte a byte igual.
        if big { readOnly = .tooBig }
        else if utf8 == nil || Data(s.utf8) != disk { readOnly = .encoding }
        else if !FileManager.default.isWritableFile(atPath: url.path) { readOnly = .permission }
        else { readOnly = nil }
        let lf = disk.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        crlf = lf > 0 && s.components(separatedBy: "\r\n").count - 1 == lf
    }

    /// O disco tem algo diferente da última leitura ou gravação.
    var changedOnDisk: Bool {
        guard let now = Self.read(url, limit: limit) else { return true }
        // Do arquivo grande só o começo aparece: crescer no fim não muda nada aqui.
        return readOnly == .tooBig ? now.count <= limit || now.prefix(limit) != disk : now != disk
    }

    /// Grava se o arquivo ainda for o que foi lido. `force`: a pessoa escolheu a versão dela.
    mutating func save(_ text: String, force: Bool = false) -> SaveResult {
        guard readOnly == nil else { return .failed }
        let s = crlf ? text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\n", with: "\r\n", options: .literal) : text
        let data = Data(s.utf8)
        if !force {
            guard let now = Self.read(url, limit: limit) else {
                return FileManager.default.fileExists(atPath: url.path) ? .failed : .missing
            }
            if now == data { disk = data; return .unchanged }
            guard now == disk else { return .changedOnDisk }
        }
        do { try data.write(to: url, options: .atomic) } catch { return .failed }
        disk = data
        return .saved
    }
}

/// Recuo do arquivo, para Tab e Return no editor.
enum Indent {
    /// O passo que o arquivo usa: tabulação ou 2, 3, 4… espaços (o menor recuo, até 8).
    static func unit(of text: String) -> String {
        var tabs = 0, spaces = 0, smallest = 8
        for line in text.split(whereSeparator: \.isNewline).prefix(2000) {
            if line.first == "\t" { tabs += 1; continue }
            let n = line.prefix { $0 == " " }.count
            guard n > 1, n < line.count else { continue }
            spaces += 1
            smallest = min(smallest, n)
        }
        if tabs > spaces { return "\t" }
        return String(repeating: " ", count: spaces == 0 ? 4 : smallest)
    }

    /// O começo em branco da linha do cursor, só até ele.
    static func leading(in text: NSString, at location: Int) -> String {
        let start = text.lineRange(for: NSRange(location: location, length: 0)).location
        var end = start
        while end < location, [32, 9].contains(text.character(at: end)) { end += 1 }
        return text.substring(with: NSRange(location: start, length: end - start))
    }
}
