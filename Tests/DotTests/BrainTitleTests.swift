import XCTest
@testable import Dot

/// Nome das estrelas: pasta sem acentos no disco, nome com acentos na tela.
final class BrainTitleTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    func testGuessesCommonEndingsWithoutTitle() {
        XCTAssertEqual(Brain.displayName("automacao", root: root), "Automação")
        XCTAssertEqual(Brain.displayName("integracoes-de-pagamento", root: root), "Integrações de pagamento")
        XCTAssertEqual(Brain.displayName("versao", root: root), "Versão")
        XCTAssertEqual(Brain.displayName("decisoes", root: root), "Decisões")
        XCTAssertEqual(Brain.displayName("swift", root: root), "Swift")
        XCTAssertEqual(Brain.displayName("cao", root: root), "Cao")  // palavra curta demais para adivinhar
    }

    func testSessionGivesTheTitleOnceAndScanIgnoresIt() {
        let tools = BrainTools(root: root)
        XCTAssertFalse(tools.call("dot_brain_remember", ["path": "saude/sono.md", "text": "Dormir cedo.", "title": "Saúde"]).isError)
        XCTAssertEqual(Brain.displayName("saude", root: root), "Saúde")
        // Outra sessão não troca o nome já dado.
        XCTAssertFalse(tools.call("dot_brain_remember", ["path": "saude/agua.md", "text": "Beber água.", "title": "Saude e bem-estar"]).isError)
        XCTAssertEqual(Brain.displayName("saude", root: root), "Saúde")
        // O arquivo do nome não vira planeta, e a busca mostra o nome.
        XCTAssertEqual(Brain.scan(root: root).items.filter { $0.kind == .note }.map(\.id).sorted(), ["saude/agua.md", "saude/sono.md"])
        XCTAssertTrue(tools.call("dot_brain_search", [:]).text.contains("saude «Saúde» (2)"))
        // Sem title continua valendo, e title errado é recusado.
        XCTAssertFalse(tools.call("dot_brain_remember", ["path": "ia/modelos.md", "text": "Notas."]).isError)
        XCTAssertTrue(tools.call("dot_brain_remember", ["path": "ia/x.md", "text": "Notas.", "title": 3]).isError)
    }

    func testTitleIsOneCleanLine() {
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("musica"), withIntermediateDirectories: true)
        XCTAssertTrue(Brain.setTitle("  Música\nsegunda linha", for: "musica", root: root))
        XCTAssertEqual(Brain.displayName("musica", root: root), "Música")
        XCTAssertFalse(Brain.setTitle(" \n", for: "musica", root: root))
        XCTAssertFalse(Brain.setTitle("Fora", for: "../fora", root: root))
        XCTAssertEqual(Brain.title(of: String(repeating: "x", count: 3), root: root), nil)
        XCTAssertEqual(Brain.slug("Design de Interface"), "design-de-interface")
        XCTAssertEqual(Brain.slug("Automação & Integrações"), "automacao-integracoes")
        XCTAssertEqual(Brain.slug("  !! "), "sem-nome")
    }
}
