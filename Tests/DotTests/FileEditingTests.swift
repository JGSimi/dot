import AppKit
import XCTest
@testable import Dot

final class FileEditingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("dot-arquivos-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func make(_ name: String, _ data: Data) throws -> URL {
        let u = folder.appendingPathComponent(name)
        try data.write(to: u)
        return u
    }
    private func make(_ name: String, _ text: String) throws -> URL { try make(name, Data(text.utf8)) }
    private func read(_ u: URL) -> String { (try? String(contentsOf: u, encoding: .utf8)) ?? "-" }

    // MARK: Gravar sem estragar

    func testSavesOnlyOverWhatWasRead() throws {
        let u = try make("a.md", "um\n")
        var f = try XCTUnwrap(TextFile(u))
        XCTAssertEqual(f.save("dois\n"), .saved)
        XCTAssertEqual(read(u), "dois\n")
        XCTAssertFalse(f.changedOnDisk)
        XCTAssertEqual(f.save("dois\n"), .unchanged)

        try Data("claude\n".utf8).write(to: u)
        XCTAssertTrue(f.changedOnDisk)
        XCTAssertEqual(f.save("três\n"), .changedOnDisk)
        XCTAssertEqual(read(u), "claude\n")
        XCTAssertEqual(f.save("três\n", force: true), .saved)
        XCTAssertEqual(read(u), "três\n")

        try FileManager.default.removeItem(at: u)
        XCTAssertEqual(f.save("quatro\n"), .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
    }

    func testReadOnlyWhenSavingWouldChangeTheRest() throws {
        XCTAssertEqual(TextFile(try make("latin.txt", Data([0x63, 0x61, 0x66, 0xE9])))?.readOnly, .encoding)
        let big = try XCTUnwrap(TextFile(try make("grande.txt", String(repeating: "a", count: 100)), limit: 50))
        XCTAssertEqual(big.readOnly, .tooBig)
        XCTAssertEqual(big.text.count, 50)
        // Log crescendo no fim: o começo, que é o que aparece, não mudou.
        try Data(String(repeating: "a", count: 200).utf8).write(to: big.url)
        XCTAssertFalse(big.changedOnDisk)
        try Data(String(repeating: "b", count: 200).utf8).write(to: big.url)
        XCTAssertTrue(big.changedOnDisk)
        let locked = try make("trancado.txt", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: locked.path)
        XCTAssertEqual(TextFile(locked)?.readOnly, .permission)
        XCTAssertNil(TextFile(try make("binario", Data([1, 0, 2]))))
        XCTAssertNil(TextFile(folder.appendingPathComponent("nao-existe")))
        // Vazio também se edita.
        XCTAssertNil(try XCTUnwrap(TextFile(try make("vazio.md", ""))).readOnly)
        // Com marca de UTF-8 no começo: ou volta byte a byte igual, ou não se edita.
        let bom = try make("bom.txt", Data([0xEF, 0xBB, 0xBF, 0x61]))
        var f = try XCTUnwrap(TextFile(bom))
        if f.readOnly == nil { XCTAssertEqual(f.save(f.text), .unchanged) }
    }

    func testKeepsLineEndingsPermissionsAndLinks() throws {
        let u = try make("win.txt", "um\r\ndois\r\n")
        var f = try XCTUnwrap(TextFile(u))
        XCTAssertEqual(f.save("um\r\nnovo\ndois\r\n"), .saved)
        XCTAssertEqual(try Data(contentsOf: u), Data("um\r\nnovo\r\ndois\r\n".utf8))

        let script = try make("rodar.sh", "echo 1\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let link = folder.appendingPathComponent("AGENTS.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: script)
        var l = try XCTUnwrap(TextFile(link))
        XCTAssertEqual(l.save("echo 2\n"), .saved)
        XCTAssertEqual(read(script), "echo 2\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: script.path)[.posixPermissions] as? Int, 0o755)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType, .typeSymbolicLink)
    }

    // MARK: Editor

    @MainActor private func wait(_ what: String, until done: () -> Bool) {
        let end = Date().addingTimeInterval(4)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(done(), what)
    }

    @MainActor func testEditorSavesFollowsDiskAndAsksOnConflict() throws {
        _ = NSApplication.shared
        let u = try make("nota.md", "# Um\n")
        let v = FileContentView(frame: NSRect(x: 0, y: 0, width: 816, height: 600))
        v.show(u)
        XCTAssertEqual(v.testText, "# Um\n")

        v.testInsert("oi\n", at: 0)
        wait("salva sozinho") { self.read(u) == "oi\n# Um\n" }
        XCTAssertEqual(v.status, "Salvo")

        try Data("do claude\n".utf8).write(to: u, options: .atomic)
        wait("acompanha o disco") { v.testText == "do claude\n" }
        // E de novo, depois de o arquivo ter sido trocado.
        try Data("do claude 2\n".utf8).write(to: u, options: .atomic)
        wait("segue acompanhando") { v.testText == "do claude 2\n" }

        v.testInsert("meu ", at: 0)
        try Data("outro\n".utf8).write(to: u, options: .atomic)
        XCTAssertFalse(v.flush())
        XCTAssertEqual(read(u), "outro\n")
        XCTAssertEqual(v.testText, "meu do claude 2\n")
        XCTAssertEqual(FileContentView.unsaved, [u])
        // Sair da tela com o conflito aberto não perde a edição nem cobre o disco.
        v.stop()
        XCTAssertEqual(FileContentView.unsaved, [u])
        v.show(u)
        XCTAssertEqual(v.testText, "meu do claude 2\n")
        XCTAssertFalse(v.flush())
        XCTAssertEqual(read(u), "outro\n")
        v.testBanner(keep: true)
        XCTAssertEqual(read(u), "meu do claude 2\n")
        XCTAssertTrue(FileContentView.unsaved.isEmpty)

        try FileManager.default.removeItem(at: u)
        v.testInsert("x", at: 0)
        XCTAssertFalse(v.flush())
        XCTAssertFalse(FileManager.default.fileExists(atPath: u.path))
        v.testBanner(keep: false)
        XCTAssertTrue(FileContentView.unsaved.isEmpty)
        try Data("voltou\n".utf8).write(to: u)
        wait("reaparece") { v.testText == "voltou\n" }
        v.stop()
    }

    /// Acento composto (´ e depois a): o sinal solto não vai para o disco, e a letra pronta vai.
    @MainActor func testAccentBeingTypedIsNotSavedHalfway() throws {
        _ = NSApplication.shared
        let u = try make("acento.md", "**x**\n")
        let v = FileContentView(frame: NSRect(x: 0, y: 0, width: 816, height: 600))
        v.show(u)
        let text = try XCTUnwrap(v.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSTextView }.first)
        text.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(text.hasMarkedText())
        RunLoop.main.run(until: Date().addingTimeInterval(0.9))   // passa do prazo de salvar
        XCTAssertEqual(read(u), "**x**\n")
        XCTAssertTrue(text.hasMarkedText())
        text.insertText("á", replacementRange: NSRange(location: NSNotFound, length: 0))
        wait("salva a letra pronta") { self.read(u) == "á**x**\n" }
        v.stop()
    }

    func testIndent() {
        XCTAssertEqual(Indent.unit(of: "a:\n  b:\n    c: 1\n"), "  ")
        XCTAssertEqual(Indent.unit(of: "func a() {\n\tx\n}\n"), "\t")
        XCTAssertEqual(Indent.unit(of: ""), "    ")
        XCTAssertEqual(Indent.leading(in: "  ab\n", at: 4), "  ")
        XCTAssertEqual(Indent.leading(in: "    ab", at: 2), "  ")
        XCTAssertEqual(Indent.leading(in: "", at: 0), "")
    }

    @MainActor func testLinksOpenOnlySitesAndExistingFiles() throws {
        let u = try make("a.md", ""), other = try make("outro arquivo.md", "")
        XCTAssertEqual(FileContentView.destination(of: "https://x.com/a?b=1", from: u)?.host, "x.com")
        XCTAssertEqual(FileContentView.destination(of: "outro%20arquivo.md#parte", from: u)?.path, other.standardizedFileURL.path)
        XCTAssertNil(FileContentView.destination(of: "nao-existe.md", from: u))
        XCTAssertNil(FileContentView.destination(of: "x-apple.systempreferences:abc", from: u))
        XCTAssertNil(FileContentView.destination(of: "file:///etc/hosts", from: u))
        XCTAssertNil(FileContentView.destination(of: "#titulo", from: u))
    }

    @MainActor func testFolderNameStartsAtTheProject() {
        // A mesma pasta pelos dois caminhos: /var é atalho de /private/var.
        let base = URL(fileURLWithPath: "/private" + folder.standardizedFileURL.path, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("a"), withIntermediateDirectories: true)
        XCTAssertEqual(FileContentView.folderName(of: folder.appendingPathComponent("a/b.md"), base: base), base.lastPathComponent + "/a")
        XCTAssertEqual(FileContentView.folderName(of: URL(fileURLWithPath: "/opt/projeto-2/b.md"), base: base), "/opt/projeto-2")
        XCTAssertEqual(FileContentView.folderName(of: URL(fileURLWithPath: NSHomeDirectory() + "/x/b.md"), base: nil), "~/x")
    }

    // MARK: Markdown

    func testMarkdownMarks() {
        let s = NSTextStorage(string: "## Título\n- **Rota:** veja [mapa](https://exemplo.com/x) e `cod`\n```\n# não **é** título\n```\n")
        MarkdownStyle.apply(to: s)
        var hidden = ""
        s.enumerateAttribute(.markdownMark, in: NSRange(location: 0, length: s.length)) { v, r, _ in
            if v != nil { hidden += (s.string as NSString).substring(with: r) + "|" }
        }
        XCTAssertEqual(hidden, "## |**|**|[|](https://exemplo.com/x)|`|`|")
        let at = (s.string as NSString).range(of: "mapa").location
        XCTAssertEqual(s.attribute(.link, at: at, effectiveRange: nil) as? String, "https://exemplo.com/x")
    }

    // MARK: Lugar no canvas

    func testPlacesFilesBesideTheProjectWithoutCovering() {
        XCTAssertEqual(CanvasStyle.fileSize(viewport: NSSize(width: 1054, height: 720)).height, 576)
        let size = CanvasStyle.fileSize(viewport: NSSize(width: 1600, height: 1000))
        let project = NSRect(x: 4800, y: 4800, width: 856, height: 628)
        XCTAssertGreaterThan(CanvasArrangement.place(size, near: project, avoiding: [project]).x, project.maxX)
        // Outro projeto logo à direita: vai para baixo do próprio, não para longe.
        var taken = [project, project.offsetBy(dx: 960, dy: 0), project.offsetBy(dx: 1920, dy: 0)]
        let below = CanvasArrangement.place(size, near: project, avoiding: taken)
        XCTAssertGreaterThan(below.y, project.maxY)
        XCTAssertLessThan(below.x, project.maxX)
        for _ in 0..<30 {
            let r = NSRect(origin: CanvasArrangement.place(size, near: project, avoiding: taken), size: size)
            XCTAssertFalse(taken.contains { $0.intersects(r) })
            taken.append(r)
        }
    }

    /// `DOT_RENDER=<pasta> swift test --filter testRenderFile`: o cartão com markdown e com código, em PNG.
    @MainActor func testRenderFile() throws {
        guard let out = ProcessInfo.processInfo.environment["DOT_RENDER"] else { throw XCTSkip("sem DOT_RENDER") }
        _ = NSApplication.shared
        let md = """
        # Viagem a Marte
        Uma linha de abertura comprida o bastante para mostrar a quebra no fim da coluna de leitura, sem cortar o texto como no painel estreito.

        ## 1. Antes da partida
        - Combustível: 76 toneladas, conferidas duas vezes pela equipe e uma linha comprida o bastante para quebrar
        - Referência: [manual](https://exemplo.com/manual?id=123456789012345) · [mapa](https://exemplo.com)
        - Arquivo: `missao/rota-da-nave`
        - **Janela de lançamento:** 46 a 72 dias

        > Tudo certo para decolar

        ```
        # código fica como está
        ```
        """
        let code = "import Foundation\n\n// soma\nfunc soma(_ a: Int, b: Int) -> Int {\n    return a + b + 42\n}\n"
        for (name, text) in [("nota.md", md), ("soma.swift", code)] {
            let file = OpenFile(url: try make(name, text), frame: NSRect(x: 0, y: 0, width: 816, height: 560), dot: nil)
            let window = NSWindow(contentRect: file.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = file.card
            file.card.layoutSubtreeIfNeeded()
            let rep = try XCTUnwrap(file.card.bitmapImageRepForCachingDisplay(in: file.card.bounds))
            file.card.cacheDisplay(in: file.card.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out).appendingPathComponent("arquivo-\(name).png"))
            XCTAssertTrue(file.close())
            window.close()
        }
    }
}
