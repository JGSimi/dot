import XCTest
@testable import Dot

final class BrainToolsTests: XCTestCase {
    private var root: URL!
    private var tools: BrainTools!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        tools = BrainTools(root: root)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    func testWatcherPicksUpChangesInsideAnExistingStar() throws {
        let path = "ideias/voo.md"
        XCTAssertFalse(tools.call("dot_brain_remember", ["path": path, "text": "Um"]).isError)
        let watcher = FileTree(directory: root)
        let changed = expectation(description: "Nova memória na estrela existente")
        watcher.onSubtreeChange = {
            if Brain.scan(root: self.root).items.contains(where: { $0.preview.contains("Dois") }) {
                changed.fulfill()
            }
        }
        XCTAssertFalse(tools.call("dot_brain_remember", ["path": path, "text": "Dois"]).isError)
        withExtendedLifetime(watcher) { wait(for: [changed], timeout: 4) }
    }

    func testCacheResolvesNewLinksAndDropsDeletedNotes() throws {
        let cache = Brain.ScanCache()
        let a = root.appendingPathComponent("a.md"), b = root.appendingPathComponent("b.md")
        try "[[b]]".write(to: a, atomically: true, encoding: .utf8)
        XCTAssertFalse(Brain.scan(root: root, cache: cache).edges.contains { $0.2 })
        try "Azul".write(to: b, atomically: true, encoding: .utf8)
        XCTAssertTrue(Brain.scan(root: root, cache: cache).edges.contains { $0.2 })
        try "Rosa".write(to: b, atomically: true, encoding: .utf8)
        let updated = Brain.scan(root: root, cache: cache)
        XCTAssertEqual(updated.items.first { $0.id == "b.md" }?.preview, "Rosa")
        try FileManager.default.removeItem(at: b)
        XCTAssertFalse(Brain.scan(root: root, cache: cache).edges.contains { $0.2 })
        XCTAssertEqual(cache.entries.count, 1)
    }

    func testStarIdentitySurvivesGrowth() {
        let before = Brain.colors(for: ["projetos", "som"])
        let after = Brain.colors(for: Brain.regions + (0..<60).map { "ideia-\($0)" } + ["som"])
        XCTAssertEqual(before["som"], after["som"])
        XCTAssertEqual(before["projetos"], after["projetos"])
        XCTAssertEqual(Set(after.values).count, after.count)
        XCTAssertEqual(Brain.displayName("design-de-interface"), "Design de interface")
    }

    func testMCPDiscoversNewStarAndConnectsProjects() throws {
        func call(_ action: String, _ args: [String: String]) throws -> String {
            let request: DotMCP.Object = ["method": "tools/call", "id": 1,
                "params": ["name": "dot_brain_" + action, "arguments": args] as DotMCP.Object]
            let response = DotMCP.respond(request, brainRoot: root) { _ in XCTFail(); return .failure("") }
            let result = try XCTUnwrap(response?["result"] as? DotMCP.Object)
            XCTAssertEqual(result["isError"] as? Bool, false)
            return try XCTUnwrap((result["content"] as? [[String: String]])?.first?["text"])
        }
        _ = try call("remember", ["path": "projetos/dot.md", "text": "Terminal"])
        _ = try call("remember", ["path": "musica/ritmo.md", "text": "Animação em [[projetos/dot]]"])
        XCTAssertTrue(try call("search", [:]).contains("musica (1)"))
        XCTAssertTrue(try call("search", ["query": "ANIMACAO"]).contains("musica/ritmo.md"))
        XCTAssertTrue(try call("read", ["path": "projetos/dot.md"]).contains("musica/ritmo.md"))
        XCTAssertTrue(try call("read", ["path": "musica/ritmo.md"]).contains("projetos/dot.md"))
    }

    func testSessionAppendSurvivesEditorSave() throws {
        let path = "design/cores.md"
        let url = root.appendingPathComponent(path)
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "Cor".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertFalse(tools.call("dot_brain_remember", ["path": path, "text": "Azul"]).isError)
        let saved = try Brain.saveEdit("Paleta", replacing: "Cor", at: url)
        XCTAssertTrue(saved.hasPrefix("Paleta"))
        XCTAssertTrue(saved.contains("Azul"))
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), saved)
        XCTAssertThrowsError(try Brain.saveEdit("Outra", replacing: "Cor", at: url))
    }

    func testConcurrentCreationOfFirstPlanet() throws {
        let path = "astronomia/observacoes.md"
        DispatchQueue.concurrentPerform(iterations: 24) { i in
            let response = self.tools.call("dot_brain_remember", ["path": path, "text": "Registro \(i % 6)"])
            XCTAssertFalse(response.isError, response.text)
        }
        let saved = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        for i in 0..<6 { XCTAssertEqual(saved.components(separatedBy: "Registro \(i)\n").count, 2) }
    }

    func testConcurrentAppendPreservesOriginalAndAvoidsDuplicates() throws {
        let path = "design/cores.md"
        let folder = root.appendingPathComponent("design")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let note = root.appendingPathComponent(path)
        try "Texto original".write(to: note, atomically: true, encoding: .utf8)
        DispatchQueue.concurrentPerform(iterations: 40) { i in
            let response = self.tools.call("dot_brain_remember", ["path": path, "text": "Ideia \(i % 10)"])
            XCTAssertFalse(response.isError, response.text)
        }
        let result = try String(contentsOf: note, encoding: .utf8)
        XCTAssertTrue(result.hasPrefix("Texto original\n"))
        for i in 0..<10 { XCTAssertEqual(result.components(separatedBy: "Ideia \(i)\n").count, 2) }
    }

    func testRejectsTraversalSymlinksAndHardLinks() throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("design")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let outside = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: outside) }
        let original = outside.appendingPathComponent("original.md")
        try "Intacto".write(to: original, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: root.appendingPathComponent("atalho"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("link.md"), withDestinationURL: original)
        try fm.linkItem(at: original, to: folder.appendingPathComponent("copia.md"))
        for path in ["../fora.md", "design/../fora.md", "/fora.md", "design/.md", "atalho/original.md", "design/link.md", "design/copia.md"] {
            XCTAssertTrue(tools.call("dot_brain_remember", ["path": path, "text": "Teste"]).isError, path)
        }
        XCTAssertTrue(tools.call("dot_brain_read", ["path": "design/link.md"]).isError)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "Intacto")
    }
}
